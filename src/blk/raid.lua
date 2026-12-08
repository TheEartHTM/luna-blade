-- Luna OS / ERTH Ind.
-- RAID Controller (RAID-0, RAID-1, JBOD) over 512-byte block devices.
-- Stores a 512-byte LUNARAID superblock in the LAST sector of each member disk (like mdadm v1.0),
-- allowing RAID arrays to coexist cleanly with GPT/MBR at the start of disks.

local bin = require("src.blk.bin")
local errno = require("src.core.errno")
local dmesg = require("src.core.dmesg")

local raid = {}

raid.MAGIC = "LUNARAID"
raid.VERSION = 1
raid.LEVEL_0 = 0
raid.LEVEL_1 = 1
raid.LEVEL_JBOD = 2 -- linear concat

local LEVEL_NAMES = {
    [0] = "raid0",
    [1] = "raid1",
    [2] = "jbod",
    ["raid0"] = 0,
    ["raid1"] = 1,
    ["jbod"] = 2,
    ["linear"] = 2,
}

-- Superblock layout (512 bytes total, CRC32 over bytes 1..60):
--  1..8   : Magic "LUNARAID" (8B)
--  9..12  : Version u32le (4B)
-- 13..28  : Array UUID (16B)
-- 29..32  : Level u32le (0=raid0, 1=raid1, 2=jbod)
-- 33..36  : Chunk sectors u32le (default 8 = 4KB)
-- 37..40  : Disk index u32le (0 .. total_disks-1)
-- 41..44  : Total disks u32le
-- 45..52  : Data sectors per disk u64le (dev.sector_count - 1)
-- 53..60  : Reserved (8B)
-- 61..64  : Header CRC32 over bytes 1..60 (4B)
-- 65..512 : Zero padding
local function encode_superblock(sb)
    local body = raid.MAGIC
        .. bin.u32le(raid.VERSION)
        .. bin.pad_right(sb.array_uuid, 16, "\0")
        .. bin.u32le(sb.level)
        .. bin.u32le(sb.chunk_sectors)
        .. bin.u32le(sb.disk_index)
        .. bin.u32le(sb.total_disks)
        .. bin.u64le(sb.data_sectors)
        .. string.rep("\0", 8)
    local crc = bin.crc32(body)
    return bin.pad_right(body .. bin.u32le(crc), 512, "\0")
end

local function decode_superblock(sector)
    if type(sector) ~= "string" or #sector < 512 then
        return nil, "invalid sector size"
    end
    if sector:sub(1, 8) ~= raid.MAGIC then
        return nil, "no magic"
    end
    local ver = bin.read_u32le(sector, 9)
    if ver ~= raid.VERSION then
        return nil, "unsupported superblock version"
    end
    local expected_crc = bin.read_u32le(sector, 61)
    local actual_crc = bin.crc32(sector:sub(1, 60))
    if expected_crc ~= actual_crc then
        return nil, "superblock CRC mismatch"
    end
    return {
        version = ver,
        array_uuid = sector:sub(13, 28),
        array_uuid_str = bin.guid_to_str(sector:sub(13, 28)),
        level = bin.read_u32le(sector, 29),
        chunk_sectors = bin.read_u32le(sector, 33),
        disk_index = bin.read_u32le(sector, 37),
        total_disks = bin.read_u32le(sector, 41),
        data_sectors = bin.read_u64le(sector, 45),
    }
end

local function assemble_array(name, meta, members)
    local level = meta.level
    local total_disks = meta.total_disks
    local chunk_sectors = math.max(1, meta.chunk_sectors)

    -- Compute usable data_sectors uniformly across members
    local min_data = meta.data_sectors
    for _, m in pairs(members) do
        if (m.sector_count - 1) < min_data then
            min_data = m.sector_count - 1
        end
    end

    local total_sectors
    if level == raid.LEVEL_1 then
        total_sectors = min_data
    elseif level == raid.LEVEL_0 then
        local stripes = math.floor(min_data / chunk_sectors)
        total_sectors = stripes * chunk_sectors * total_disks
    else -- JBOD
        total_sectors = 0
        for i = 0, total_disks - 1 do
            local m = members[i]
            if not m then return nil, errno.ENODEV, "missing JBOD member " .. i end
            total_sectors = total_sectors + (m.sector_count - 1)
        end
    end

    local md = {
        name = name,
        kind = "raid_block",
        level = level,
        level_name = LEVEL_NAMES[level] or "unknown",
        array_uuid = meta.array_uuid,
        array_uuid_str = meta.array_uuid_str,
        chunk_sectors = chunk_sectors,
        total_disks = total_disks,
        members = members,
        sector_size = 512,
        sector_count = total_sectors,
    }

    local function map_lba(lba)
        if level == raid.LEVEL_0 then
            local chunk_id = math.floor(lba / chunk_sectors)
            local off = lba % chunk_sectors
            local disk_idx = chunk_id % total_disks
            local row = math.floor(chunk_id / total_disks)
            return disk_idx, row * chunk_sectors + off
        elseif level == raid.LEVEL_JBOD then
            local cur = lba
            for i = 0, total_disks - 1 do
                local cap = members[i].sector_count - 1
                if cur < cap then
                    return i, cur
                end
                cur = cur - cap
            end
        end
        return nil, nil
    end

    function md.read_sectors(lba, count)
        count = count or 1
        if type(lba) ~= "number" or type(count) ~= "number" or lba < 0 or count < 0 or (lba + count) > md.sector_count then
            return nil, errno.EINVAL, "RAID LBA out of range"
        end
        if count == 0 then return "" end

        if level == raid.LEVEL_1 then
            local last_err, last_msg = errno.ENODEV, "no live mirror"
            for i = 0, total_disks - 1 do
                local m = members[i]
                if m then
                    local data, err_c, err_m = m.read_sectors(lba, count)
                    if data then return data end
                    last_err, last_msg = err_c, err_m
                    dmesg.warn("raid", ("%s mirror %d read fault: %s"):format(name, i, tostring(err_m)))
                end
            end
            return nil, last_err, last_msg
        end

        -- RAID-0 or JBOD: read contiguous runs per member disk for performance
        local out = {}
        local cur = lba
        local rem = count
        while rem > 0 do
            local d_idx, p_lba = map_lba(cur)
            local m = members[d_idx]
            if not m then
                return nil, errno.ENODEV, "RAID member offline: " .. tostring(d_idx)
            end
            local run = 1
            if level == raid.LEVEL_0 then
                local off_in_chunk = cur % chunk_sectors
                run = math.min(rem, chunk_sectors - off_in_chunk)
            else
                local cap = m.sector_count - 1
                run = math.min(rem, cap - p_lba)
            end
            local data, err_c, err_m = m.read_sectors(p_lba, run)
            if not data then
                return nil, err_c, err_m
            end
            out[#out + 1] = data
            cur = cur + run
            rem = rem - run
        end
        return table.concat(out)
    end

    function md.write_sectors(lba, data)
        if type(lba) ~= "number" or type(data) ~= "string" then
            return nil, errno.EINVAL, "invalid arguments"
        end
        if #data == 0 then return true end
        if (#data % 512) ~= 0 then
            return nil, errno.EINVAL, "write size must be sector-aligned (512B)"
        end
        local count = #data / 512
        if lba < 0 or (lba + count) > md.sector_count then
            return nil, errno.EINVAL, "RAID LBA out of range"
        end

        if level == raid.LEVEL_1 then
            local wrote_any = false
            local last_err, last_msg = errno.EIO, "all mirrors failed"
            for i = 0, total_disks - 1 do
                local m = members[i]
                if m then
                    local ok, err_c, err_m = m.write_sectors(lba, data)
                    if ok then
                        wrote_any = true
                    else
                        last_err, last_msg = err_c, err_m
                        dmesg.warn("raid", ("%s mirror %d write fault: %s"):format(name, i, tostring(err_m)))
                    end
                end
            end
            if not wrote_any then return nil, last_err, last_msg end
            return true
        end

        local cur = lba
        local data_off = 1
        local rem = count
        while rem > 0 do
            local d_idx, p_lba = map_lba(cur)
            local m = members[d_idx]
            if not m then
                return nil, errno.ENODEV, "RAID member offline: " .. tostring(d_idx)
            end
            local run
            if level == raid.LEVEL_0 then
                local off_in_chunk = cur % chunk_sectors
                run = math.min(rem, chunk_sectors - off_in_chunk)
            else
                local cap = m.sector_count - 1
                run = math.min(rem, cap - p_lba)
            end
            local byte_len = run * 512
            local slice = data:sub(data_off, data_off + byte_len - 1)
            local ok, err_c, err_m = m.write_sectors(p_lba, slice)
            if not ok then
                return nil, err_c, err_m
            end
            cur = cur + run
            data_off = data_off + byte_len
            rem = rem - run
        end
        return true
    end

    return md
end

-- Create a new RAID array across the given block devices and write LUNARAID superblocks.
function raid.create(devs, opts)
    opts = opts or {}
    if type(devs) ~= "table" or #devs < 1 then
        return nil, errno.EINVAL, "need at least 1 device"
    end

    local level_num = LEVEL_NAMES[opts.level] or tonumber(opts.level)
    if level_num == nil or not LEVEL_NAMES[level_num] then
        return nil, errno.EINVAL, "invalid RAID level"
    end
    if level_num == raid.LEVEL_1 and #devs < 2 then
        return nil, errno.EINVAL, "RAID-1 requires at least 2 devices"
    end

    local chunk_sectors = opts.chunk_sectors or 8 -- 4 KB stripe default
    local array_uuid = opts.array_uuid or bin.new_guid()
    local total_disks = #devs
    local members = {}
    local first_sb

    for i, dev in ipairs(devs) do
        local idx = i - 1
        local sb = {
            array_uuid = array_uuid,
            array_uuid_str = bin.guid_to_str(array_uuid),
            level = level_num,
            chunk_sectors = chunk_sectors,
            disk_index = idx,
            total_disks = total_disks,
            data_sectors = dev.sector_count - 1,
        }
        if not first_sb then first_sb = sb end
        local raw_sb = encode_superblock(sb)
        local ok, err_c, err_m = dev.write_sectors(dev.sector_count - 1, raw_sb)
        if not ok then
            return nil, err_c, err_m
        end
        members[idx] = dev
    end

    local md, err_c, err_m = assemble_array(opts.name or "md0", first_sb, members)
    if md then
        dmesg.info("raid", ("Created %s (%s, %d disks, %d sectors = %d KB)"):format(
            md.name, md.level_name, total_disks, md.sector_count, math.floor(md.sector_count / 2)
        ))
    end
    return md, err_c, err_m
end

-- Scan physical block devices for LUNARAID superblocks and assemble all healthy arrays.
function raid.scan(phys_devs)
    local groups = {}
    local order = {}

    for _, dev in ipairs(phys_devs or {}) do
        if dev.sector_count >= 2 then
            local sec = dev.read_sectors(dev.sector_count - 1, 1)
            if sec then
                local sb = decode_superblock(sec)
                if sb then
                    local key = sb.array_uuid_str
                    if not groups[key] then
                        groups[key] = { meta = sb, members = {} }
                        order[#order + 1] = key
                    end
                    groups[key].members[sb.disk_index] = dev
                end
            end
        end
    end

    local arrays = {}
    local md_idx = 0
    for _, key in ipairs(order) do
        local g = groups[key]
        local present = 0
        for i = 0, g.meta.total_disks - 1 do
            if g.members[i] then present = present + 1 end
        end

        local healthy = (g.meta.level == raid.LEVEL_1 and present >= 1)
            or (present == g.meta.total_disks)

        if healthy then
            local name = "md" .. tostring(md_idx)
            local md = assemble_array(name, g.meta, g.members)
            if md then
                arrays[#arrays + 1] = md
                md_idx = md_idx + 1
                dmesg.info("raid", ("Assembled %s (%s, %d/%d disks, %d KB)"):format(
                    name, md.level_name, present, g.meta.total_disks, math.floor(md.sector_count / 2)
                ))
            end
        else
            dmesg.err("raid", ("Degraded %s array %s (%d/%d disks present), skipping"):format(
                LEVEL_NAMES[g.meta.level] or "?", key, present, g.meta.total_disks
            ))
        end
    end

    return arrays
end

return raid
