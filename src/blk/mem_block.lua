-- Luna OS / ERTH Ind.
-- Block Device Driver for CC:CE Memory Modules (mem*)
-- Exposes sparse 512-byte sectors backed by 16KB bank files in /<mem>/.blk/ via Safe HAL.

local errno = require("src.core.errno")
local dmesg = require("src.core.dmesg")

local mem_block = {}

mem_block.SECTOR_SIZE = 512
mem_block.SECTORS_PER_BANK = 32 -- 16 KB per bank file
mem_block.BANK_BYTES = mem_block.SECTOR_SIZE * mem_block.SECTORS_PER_BANK
-- 1920 sectors = 983,040 bytes (< 1,000,000 byte CEEMemoryModule limit, leaving FS headroom)
mem_block.DEFAULT_SECTORS = 1920

local ZERO_SECTOR = string.rep("\0", mem_block.SECTOR_SIZE)
local ZERO_BANK = string.rep("\0", mem_block.BANK_BYTES)

-- Create a block device backed by a mounted CC:CE memory module via Safe HAL.
function mem_block.open_mem(hal, storage_entry, dev_name)
    if not hal or not hal.fs then
        return nil, errno.ENOSYS, "HAL fs subsystem unavailable"
    end
    if type(storage_entry) ~= "table" or type(storage_entry.path) ~= "string" or storage_entry.path == "" then
        return nil, errno.EINVAL, "invalid storage descriptor"
    end

    local mount_path = "/" .. storage_entry.path:gsub("^/", "")
    local blk_dir = mount_path .. "/.blk"
    local cap = tonumber(storage_entry.capacity) or 1000000
    -- Reserve ~16KB for CraftOS directory/file overhead on the 1MB mount
    local max_bytes = math.max(0, cap - 16384)
    local sector_count = math.floor(max_bytes / mem_block.SECTOR_SIZE)
    if sector_count > mem_block.DEFAULT_SECTORS and cap == 1000000 then
        sector_count = mem_block.DEFAULT_SECTORS
    end

    local dev = {
        name = dev_name or storage_entry.path,
        kind = "mem_block",
        storage_id = storage_entry.id or -1,
        mount_path = mount_path,
        sector_size = mem_block.SECTOR_SIZE,
        sector_count = sector_count,
    }

    local function bank_path(bank_idx)
        return ("%s/b%04d.bin"):format(blk_dir, bank_idx)
    end

    local function read_bank(bank_idx)
        local p = bank_path(bank_idx)
        local ok_ex, ex = pcall(function() return hal.fs.exists(p) end)
        if not ok_ex or not ex then
            return ZERO_BANK
        end
        local fh, err_c, err_m = hal.fs.open(p, "rb")
        if not fh then
            if err_c == errno.ENOENT then
                return ZERO_BANK
            end
            return nil, err_c, err_m
        end
        local data, r_err, r_msg = fh.readAll()
        fh.close()
        if not data then
            return nil, r_err or errno.EIO, r_msg
        end
        if #data < mem_block.BANK_BYTES then
            data = data .. string.rep("\0", mem_block.BANK_BYTES - #data)
        elseif #data > mem_block.BANK_BYTES then
            data = data:sub(1, mem_block.BANK_BYTES)
        end
        return data
    end

    local function write_bank(bank_idx, bank_data)
        hal.fs.makeDir(blk_dir)
        local p = bank_path(bank_idx)
        local fh, err_c, err_m = hal.fs.open(p, "wb")
        if not fh then
            return nil, err_c, err_m
        end
        local w_ok, w_err, w_msg = fh.write(bank_data)
        fh.close()
        if w_ok == nil and w_err then
            return nil, w_err, w_msg
        end
        return true
    end

    function dev.read_sectors(lba, count)
        count = count or 1
        if type(lba) ~= "number" or type(count) ~= "number" or lba < 0 or count < 0 or (lba + count) > dev.sector_count then
            return nil, errno.EINVAL, "LBA out of range"
        end
        if count == 0 then return "" end

        local chunks = {}
        local cur = lba
        local rem = count
        while rem > 0 do
            local bank_idx = math.floor(cur / mem_block.SECTORS_PER_BANK)
            local sec_in_bank = cur % mem_block.SECTORS_PER_BANK
            local take = math.min(rem, mem_block.SECTORS_PER_BANK - sec_in_bank)
            local bank, err_c, err_m = read_bank(bank_idx)
            if not bank then
                return nil, err_c, err_m
            end
            local off = sec_in_bank * mem_block.SECTOR_SIZE + 1
            chunks[#chunks + 1] = bank:sub(off, off + take * mem_block.SECTOR_SIZE - 1)
            cur = cur + take
            rem = rem - take
        end
        return table.concat(chunks)
    end

    function dev.write_sectors(lba, data)
        if type(lba) ~= "number" or type(data) ~= "string" then
            return nil, errno.EINVAL, "invalid arguments"
        end
        if #data == 0 then return true end
        if (#data % mem_block.SECTOR_SIZE) ~= 0 then
            return nil, errno.EINVAL, "write size must be sector-aligned (512B)"
        end
        local count = #data / mem_block.SECTOR_SIZE
        if lba < 0 or (lba + count) > dev.sector_count then
            return nil, errno.EINVAL, "LBA out of range"
        end

        local cur = lba
        local data_off = 1
        local rem = count
        while rem > 0 do
            local bank_idx = math.floor(cur / mem_block.SECTORS_PER_BANK)
            local sec_in_bank = cur % mem_block.SECTORS_PER_BANK
            local take = math.min(rem, mem_block.SECTORS_PER_BANK - sec_in_bank)
            local byte_len = take * mem_block.SECTOR_SIZE

            local bank, err_c, err_m = read_bank(bank_idx)
            if not bank then
                return nil, err_c, err_m
            end

            local off = sec_in_bank * mem_block.SECTOR_SIZE
            local slice = data:sub(data_off, data_off + byte_len - 1)
            local updated = bank:sub(1, off) .. slice .. bank:sub(off + byte_len + 1)

            local ok, w_err, w_msg = write_bank(bank_idx, updated)
            if not ok then
                dmesg.err("blk", ("write fault on %s lba=%d [%s]: %s"):format(dev.name, cur, errno.name(w_err), tostring(w_msg)))
                return nil, w_err, w_msg
            end

            cur = cur + take
            data_off = data_off + byte_len
            rem = rem - take
        end
        return true
    end

    return dev
end

-- Create an in-memory sparse 512-byte sector device (for unit tests and initramfs ramdisks).
function mem_block.new_ram_disk(name, sector_count)
    sector_count = sector_count or mem_block.DEFAULT_SECTORS
    local sectors = {}
    local dev = {
        name = name or "ram0",
        kind = "ram_block",
        storage_id = -1,
        sector_size = mem_block.SECTOR_SIZE,
        sector_count = sector_count,
    }

    function dev.read_sectors(lba, count)
        count = count or 1
        if type(lba) ~= "number" or type(count) ~= "number" or lba < 0 or count < 0 or (lba + count) > dev.sector_count then
            return nil, errno.EINVAL, "LBA out of range"
        end
        if count == 0 then return "" end
        local out = {}
        for i = 0, count - 1 do
            out[#out + 1] = sectors[lba + i] or ZERO_SECTOR
        end
        return table.concat(out)
    end

    function dev.write_sectors(lba, data)
        if type(lba) ~= "number" or type(data) ~= "string" then
            return nil, errno.EINVAL, "invalid arguments"
        end
        if #data == 0 then return true end
        if (#data % mem_block.SECTOR_SIZE) ~= 0 then
            return nil, errno.EINVAL, "write size must be sector-aligned (512B)"
        end
        local count = #data / mem_block.SECTOR_SIZE
        if lba < 0 or (lba + count) > dev.sector_count then
            return nil, errno.EINVAL, "LBA out of range"
        end
        for i = 0, count - 1 do
            local off = i * mem_block.SECTOR_SIZE + 1
            sectors[lba + i] = data:sub(off, off + mem_block.SECTOR_SIZE - 1)
        end
        return true
    end

    return dev
end

return mem_block
