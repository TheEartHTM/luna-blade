-- Luna OS / ERTH Ind.
-- GUID Partition Table (GPT) Formatter, Parser & Partition Block Wrapper
-- Follows UEFI GPT layout: Protective MBR (LBA 0), Primary Header (LBA 1),
-- 128 Entries (LBA 2..33), Backup Entries & Backup Header at end of disk.

local bin = require("src.blk.bin")
local errno = require("src.core.errno")
local dmesg = require("src.core.dmesg")

local gpt = {}

gpt.MAGIC = "EFI PART"
gpt.REVISION = 0x00010000
gpt.HEADER_SIZE = 92
gpt.NUM_ENTRIES = 128
gpt.ENTRY_SIZE = 128
gpt.TABLE_SECTORS = (gpt.NUM_ENTRIES * gpt.ENTRY_SIZE) / 512 -- 32 sectors
gpt.FIRST_USABLE_LBA = 2 + gpt.TABLE_SECTORS -- 34

gpt.TYPE_UNUSED     = "00000000-0000-0000-0000-000000000000"
gpt.TYPE_BIOS_BOOT  = "21686148-6449-6E6F-744E-656564454649"
gpt.TYPE_EFI_SYSTEM = "C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
gpt.TYPE_LINUX_FS   = "0FC63DAF-8483-4772-8E79-3D69D8477DE4"
gpt.TYPE_LINUX_RAID = "A19D880F-05FC-4D3B-A006-743F0F84911E"
gpt.TYPE_LINUX_SWAP = "0657FD6D-A4AB-43C4-84E5-0933C84B4F4F"

local ZERO_16 = string.rep("\0", 16)

local function encode_protective_mbr(total_sectors)
    local size_lba = math.min(total_sectors - 1, 0xFFFFFFFF)
    -- 446 bytes bootstrap code (zeroed) + 16-byte partition entry #1 (0xEE protective)
    local p1 = string.char(0x00, 0x00, 0x02, 0x00, 0xEE, 0xFF, 0xFF, 0xFF)
        .. bin.u32le(1)
        .. bin.u32le(size_lba)
    local mbr = string.rep("\0", 446)
        .. p1
        .. string.rep("\0", 48)
        .. string.char(0x55, 0xAA)
    return mbr
end

-- Encode UTF-16LE partition name (36 UTF-16 code units = 72 bytes) from ASCII string
local function encode_name_utf16(name)
    name = tostring(name or ""):sub(1, 36)
    local out = {}
    for i = 1, #name do
        out[#out + 1] = name:sub(i, i) .. "\0"
    end
    return bin.pad_right(table.concat(out), 72, "\0")
end

local function decode_name_utf16(raw72)
    local out = {}
    for i = 1, 71, 2 do
        local lo, hi = raw72:byte(i, i + 1)
        if lo == 0 and hi == 0 then break end
        if hi == 0 and lo >= 32 and lo < 127 then
            out[#out + 1] = string.char(lo)
        else
            out[#out + 1] = "?"
        end
    end
    return table.concat(out)
end

local function encode_entry(e)
    if not e or e.type_guid == gpt.TYPE_UNUSED then
        return string.rep("\0", gpt.ENTRY_SIZE)
    end
    local t_raw = bin.guid_from_str(e.type_guid) or ZERO_16
    local p_raw = e.part_guid_raw or bin.guid_from_str(e.part_guid) or bin.new_guid()
    return t_raw
        .. p_raw
        .. bin.u64le(e.first_lba)
        .. bin.u64le(e.last_lba)
        .. bin.u64le(e.attrs or 0)
        .. encode_name_utf16(e.name)
end

local function decode_entry(raw128, index)
    local t_raw = raw128:sub(1, 16)
    if t_raw == ZERO_16 then return nil end
    local p_raw = raw128:sub(17, 32)
    return {
        index = index,
        type_guid = bin.guid_to_str(t_raw),
        part_guid = bin.guid_to_str(p_raw),
        part_guid_raw = p_raw,
        first_lba = bin.read_u64le(raw128, 33),
        last_lba = bin.read_u64le(raw128, 41),
        attrs = bin.read_u64le(raw128, 49),
        name = decode_name_utf16(raw128:sub(57, 128)),
    }
end

local function build_header(hdr)
    -- Build 92-byte header with zeroed CRC32 at offset 17..20, then compute CRC32
    local pre = gpt.MAGIC
        .. bin.u32le(gpt.REVISION)
        .. bin.u32le(gpt.HEADER_SIZE)
        .. bin.u32le(0) -- placeholder CRC32
        .. bin.u32le(0) -- reserved
        .. bin.u64le(hdr.my_lba)
        .. bin.u64le(hdr.alt_lba)
        .. bin.u64le(hdr.first_usable_lba)
        .. bin.u64le(hdr.last_usable_lba)
        .. bin.pad_right(hdr.disk_guid_raw, 16, "\0")
        .. bin.u64le(hdr.part_entry_lba)
        .. bin.u32le(gpt.NUM_ENTRIES)
        .. bin.u32le(gpt.ENTRY_SIZE)
        .. bin.u32le(hdr.part_entry_crc32)

    local h_crc = bin.crc32(pre)
    local final92 = pre:sub(1, 16) .. bin.u32le(h_crc) .. pre:sub(21, 92)
    return bin.pad_right(final92, 512, "\0")
end

local function parse_header(sec)
    if type(sec) ~= "string" or #sec < 512 then
        return nil, "invalid sector"
    end
    if sec:sub(1, 8) ~= gpt.MAGIC then
        return nil, "no EFI PART signature"
    end
    local h_size = bin.read_u32le(sec, 13)
    if h_size < 92 or h_size > 512 then
        return nil, "invalid header size"
    end
    local expected_crc = bin.read_u32le(sec, 17)
    local zeroed = sec:sub(1, 16) .. "\0\0\0\0" .. sec:sub(21, h_size)
    local actual_crc = bin.crc32(zeroed)
    if expected_crc ~= actual_crc then
        return nil, "header CRC32 mismatch"
    end
    local disk_guid_raw = sec:sub(57, 72)
    return {
        revision = bin.read_u32le(sec, 9),
        header_size = h_size,
        my_lba = bin.read_u64le(sec, 25),
        alt_lba = bin.read_u64le(sec, 33),
        first_usable_lba = bin.read_u64le(sec, 41),
        last_usable_lba = bin.read_u64le(sec, 49),
        disk_guid_raw = disk_guid_raw,
        disk_guid = bin.guid_to_str(disk_guid_raw),
        part_entry_lba = bin.read_u64le(sec, 73),
        num_part_entries = bin.read_u32le(sec, 81),
        part_entry_size = bin.read_u32le(sec, 85),
        part_entry_crc32 = bin.read_u32le(sec, 89),
    }
end

local function write_gpt_tables(blk, disk_guid_raw, entries)
    local total = blk.sector_count
    local first_usable = gpt.FIRST_USABLE_LBA
    local last_usable = total - 1 - gpt.TABLE_SECTORS - 1 -- leave 32 sectors for backup entries + 1 for backup header

    local raw_entries = {}
    for i = 1, gpt.NUM_ENTRIES do
        raw_entries[i] = encode_entry(entries[i])
    end
    local table_blob = table.concat(raw_entries)
    local table_crc = bin.crc32(table_blob)

    local primary_hdr = build_header({
        my_lba = 1,
        alt_lba = total - 1,
        first_usable_lba = first_usable,
        last_usable_lba = last_usable,
        disk_guid_raw = disk_guid_raw,
        part_entry_lba = 2,
        part_entry_crc32 = table_crc,
    })

    local backup_entries_lba = last_usable + 1
    local backup_hdr = build_header({
        my_lba = total - 1,
        alt_lba = 1,
        first_usable_lba = first_usable,
        last_usable_lba = last_usable,
        disk_guid_raw = disk_guid_raw,
        part_entry_lba = backup_entries_lba,
        part_entry_crc32 = table_crc,
    })

    local ok, err_c, err_m = blk.write_sectors(0, encode_protective_mbr(total))
    if not ok then return nil, err_c, err_m end

    ok, err_c, err_m = blk.write_sectors(1, primary_hdr)
    if not ok then return nil, err_c, err_m end

    ok, err_c, err_m = blk.write_sectors(2, table_blob)
    if not ok then return nil, err_c, err_m end

    ok, err_c, err_m = blk.write_sectors(backup_entries_lba, table_blob)
    if not ok then return nil, err_c, err_m end

    ok, err_c, err_m = blk.write_sectors(total - 1, backup_hdr)
    if not ok then return nil, err_c, err_m end

    return true
end

-- Format a block device with a fresh empty GPT (Protective MBR + Primary/Backup GPT).
function gpt.format(blk, disk_guid_str)
    if not blk or (blk.sector_count or 0) < (gpt.FIRST_USABLE_LBA + gpt.TABLE_SECTORS + 2) then
        return nil, errno.ENOSPC, "device too small for GPT"
    end
    local disk_guid_raw = disk_guid_str and bin.guid_from_str(disk_guid_str) or bin.new_guid()
    local ok, err_c, err_m = write_gpt_tables(blk, disk_guid_raw, {})
    if ok then
        dmesg.info("gpt", ("Formatted %s with GPT (guid=%s, usable=%d..%d)"):format(
            blk.name, bin.guid_to_str(disk_guid_raw), gpt.FIRST_USABLE_LBA, blk.sector_count - gpt.TABLE_SECTORS - 2
        ))
    end
    return ok, err_c, err_m
end

local function try_read_at(blk, hdr_lba)
    local sec, err_c, err_m = blk.read_sectors(hdr_lba, 1)
    if not sec then return nil, err_c, err_m end

    local hdr, perr = parse_header(sec)
    if not hdr then return nil, errno.EINVAL, perr end

    local table_sectors = math.ceil((hdr.num_part_entries * hdr.part_entry_size) / 512)
    local blob, terr_c, terr_m = blk.read_sectors(hdr.part_entry_lba, table_sectors)
    if not blob then return nil, terr_c, terr_m end

    local expected_bytes = hdr.num_part_entries * hdr.part_entry_size
    blob = blob:sub(1, expected_bytes)
    if bin.crc32(blob) ~= hdr.part_entry_crc32 then
        return nil, errno.EIO, "partition table CRC32 mismatch"
    end

    local parts = {}
    local slots = {}
    for i = 1, hdr.num_part_entries do
        local off = (i - 1) * hdr.part_entry_size + 1
        local entry = decode_entry(blob:sub(off, off + hdr.part_entry_size - 1), i)
        if entry then
            parts[#parts + 1] = entry
            slots[i] = entry
        end
    end

    return {
        header = hdr,
        partitions = parts,
        _slots = slots,
    }
end

-- Read GPT from block device (automatically falls back to Backup GPT if Primary is corrupt).
function gpt.read(blk)
    if not blk or (blk.sector_count or 0) < 4 then
        return nil, errno.EINVAL, "invalid block device"
    end

    local res, err_c, err_m = try_read_at(blk, 1)
    if res then
        res.source = "primary"
        return res
    end

    dmesg.warn("gpt", ("Primary GPT fault on %s (%s), trying backup"):format(blk.name, tostring(err_m)))
    local bres, berr_c, berr_m = try_read_at(blk, blk.sector_count - 1)
    if bres then
        bres.source = "backup"
        return bres
    end

    return nil, err_c or berr_c, err_m or berr_m
end

-- Add a partition to an existing GPT-formatted block device.
function gpt.add_partition(blk, opts)
    opts = opts or {}
    local tbl, err_c, err_m = gpt.read(blk)
    if not tbl then
        return nil, err_c, err_m
    end

    local hdr = tbl.header
    local first_usable = hdr.first_usable_lba
    local last_usable = hdr.last_usable_lba

    -- Find free slot
    local slot_idx
    for i = 1, gpt.NUM_ENTRIES do
        if not tbl._slots[i] then
            slot_idx = i
            break
        end
    end
    if not slot_idx then
        return nil, errno.ENOSPC, "no free GPT partition slots"
    end

    -- Sort existing partitions by first_lba to locate free ranges
    local used = {}
    for _, p in ipairs(tbl.partitions) do
        used[#used + 1] = p
    end
    table.sort(used, function(a, b) return a.first_lba < b.first_lba end)

    local start_lba = opts.start_lba
    local end_lba = opts.end_lba

    if not start_lba then
        local cursor = first_usable
        local need = opts.size_sectors
        for _, p in ipairs(used) do
            if p.first_lba > cursor then
                local gap = p.first_lba - cursor
                if not need or gap >= need then
                    start_lba = cursor
                    end_lba = need and (cursor + need - 1) or (p.first_lba - 1)
                    break
                end
            end
            if p.last_lba + 1 > cursor then
                cursor = p.last_lba + 1
            end
        end
        if not start_lba and cursor <= last_usable then
            local gap = last_usable - cursor + 1
            if not need or gap >= need then
                start_lba = cursor
                end_lba = need and (cursor + need - 1) or last_usable
            end
        end
    elseif not end_lba and opts.size_sectors then
        end_lba = start_lba + opts.size_sectors - 1
    end

    if not start_lba or not end_lba or start_lba < first_usable or end_lba > last_usable or start_lba > end_lba then
        return nil, errno.ENOSPC, "insufficient contiguous space for partition"
    end

    for _, p in ipairs(used) do
        if not (end_lba < p.first_lba or start_lba > p.last_lba) then
            return nil, errno.EEXIST, "partition overlaps existing partition " .. p.name
        end
    end

    local part_guid_raw = opts.part_guid and bin.guid_from_str(opts.part_guid) or bin.new_guid()
    local entry = {
        index = slot_idx,
        type_guid = opts.type_guid or gpt.TYPE_LINUX_FS,
        part_guid = bin.guid_to_str(part_guid_raw),
        part_guid_raw = part_guid_raw,
        first_lba = start_lba,
        last_lba = end_lba,
        attrs = opts.attrs or 0,
        name = opts.name or ("part" .. slot_idx),
    }

    tbl._slots[slot_idx] = entry
    local ok, w_err, w_msg = write_gpt_tables(blk, hdr.disk_guid_raw, tbl._slots)
    if not ok then
        return nil, w_err, w_msg
    end

    dmesg.info("gpt", ("Added %sp%d '%s' (%d..%d, %d KB)"):format(
        blk.name, slot_idx, entry.name, start_lba, end_lba, math.floor((end_lba - start_lba + 1) / 2)
    ))
    return entry
end

-- Wrap a GPT partition as a standalone 512B-sector block device (e.g. /dev/md0p1).
function gpt.open_partition(blk, entry)
    if not blk or type(entry) ~= "table" then
        return nil, errno.EINVAL, "invalid partition descriptor"
    end
    local base_lba = entry.first_lba
    local count_lba = entry.last_lba - entry.first_lba + 1

    local pdev = {
        name = ("%sp%d"):format(blk.name, entry.index or 1),
        kind = "gpt_partition",
        parent = blk.name,
        part_entry = entry,
        sector_size = 512,
        sector_count = count_lba,
    }

    function pdev.read_sectors(lba, count)
        count = count or 1
        if type(lba) ~= "number" or type(count) ~= "number" or lba < 0 or count < 0 or (lba + count) > count_lba then
            return nil, errno.EINVAL, "partition LBA out of range"
        end
        return blk.read_sectors(base_lba + lba, count)
    end

    function pdev.write_sectors(lba, data)
        if type(lba) ~= "number" or type(data) ~= "string" then
            return nil, errno.EINVAL, "invalid arguments"
        end
        if #data == 0 then return true end
        if (#data % 512) ~= 0 then
            return nil, errno.EINVAL, "write size must be sector-aligned (512B)"
        end
        local count = #data / 512
        if lba < 0 or (lba + count) > count_lba then
            return nil, errno.EINVAL, "partition LBA out of range"
        end
        return blk.write_sectors(base_lba + lba, data)
    end

    return pdev
end

return gpt
