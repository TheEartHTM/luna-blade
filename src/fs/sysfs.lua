-- Luna OS / ERTH Ind.
-- SysFS: Hardware & block device attribute filesystem mounted at /sys
-- Exposes /sys/power/voltage, /sys/power/state, and /sys/block/<dev>/size

local fmt = require("src.fs.lunafs_format")
local errno = require("src.core.errno")

local sysfs = {}

function sysfs.new(ctx)
    local hal = ctx.hal
    local block_devs = ctx.block_devs or {}

    local fs = {
        kind = "sysfs",
        readonly = true,
        sb = { root_ino = 1 },
    }

    -- Static layout:
    -- 1: /sys
    -- 2: /sys/power
    -- 3: /sys/power/voltage
    -- 4: /sys/power/state
    -- 5: /sys/block
    -- 100 + idx*2: /sys/block/<dev>, +1: /sys/block/<dev>/size

    local function read_power()
        local volts, state = 0, "unknown"
        if hal and hal.cee then
            local ok_v, v = pcall(hal.cee.getPowerVoltage)
            local ok_b, bi = pcall(hal.cee.busInfo)
            local ok_s, st = pcall(hal.cee.getSupplyState)
            volts = math.max(ok_v and tonumber(v) or 0, (ok_b and type(bi) == "table" and tonumber(bi.volts)) or 0)
            if ok_s and st then state = tostring(st) end
        end
        return volts, state
    end

    local function read_ino(ino)
        if ino == 3 then
            local v = read_power()
            return ("%.1f\n"):format(v)
        elseif ino == 4 then
            local _, st = read_power()
            return st .. "\n"
        elseif ino >= 100 and (ino - 100) % 2 == 1 then
            local idx = math.floor((ino - 100) / 2) + 1
            local d = block_devs[idx]
            if d then return tostring(d.sector_count or 0) .. "\n" end
        end
        return nil
    end

    function fs.stat(ino)
        if ino == 1 or ino == 2 or ino == 5 or (ino >= 100 and (ino - 100) % 2 == 0 and block_devs[math.floor((ino - 100) / 2) + 1]) then
            return { ino = ino, kind = fmt.TYPE_DIR, mode = 365, uid = 0, gid = 0, size = 0, links = 2 }
        end
        local data = read_ino(ino)
        if not data then return nil, errno.ENOENT, "no such sysfs node" end
        return { ino = ino, kind = fmt.TYPE_FILE, mode = 292, uid = 0, gid = 0, size = #data, links = 1 }
    end

    function fs.lookup(dir_ino, name)
        if dir_ino == 1 then
            if name == "power" then return 2, fmt.TYPE_DIR end
            if name == "block" then return 5, fmt.TYPE_DIR end
        elseif dir_ino == 2 then
            if name == "voltage" then return 3, fmt.TYPE_FILE end
            if name == "state" then return 4, fmt.TYPE_FILE end
        elseif dir_ino == 5 then
            for i, d in ipairs(block_devs) do
                if d.name == name then return 100 + (i - 1) * 2, fmt.TYPE_DIR end
            end
        elseif dir_ino >= 100 and (dir_ino - 100) % 2 == 0 then
            if name == "size" then return dir_ino + 1, fmt.TYPE_FILE end
        end
        return nil, errno.ENOENT, "no such sysfs node"
    end

    function fs.listdir(dir_ino)
        if dir_ino == 1 then
            return {
                { ino = 1, kind = fmt.TYPE_DIR, name = "." },
                { ino = 1, kind = fmt.TYPE_DIR, name = ".." },
                { ino = 5, kind = fmt.TYPE_DIR, name = "block" },
                { ino = 2, kind = fmt.TYPE_DIR, name = "power" },
            }
        elseif dir_ino == 2 then
            return {
                { ino = 2, kind = fmt.TYPE_DIR, name = "." },
                { ino = 1, kind = fmt.TYPE_DIR, name = ".." },
                { ino = 4, kind = fmt.TYPE_FILE, name = "state" },
                { ino = 3, kind = fmt.TYPE_FILE, name = "voltage" },
            }
        elseif dir_ino == 5 then
            local list = {
                { ino = 5, kind = fmt.TYPE_DIR, name = "." },
                { ino = 1, kind = fmt.TYPE_DIR, name = ".." },
            }
            for i, d in ipairs(block_devs) do
                list[#list + 1] = { ino = 100 + (i - 1) * 2, kind = fmt.TYPE_DIR, name = d.name }
            end
            return list
        elseif dir_ino >= 100 and (dir_ino - 100) % 2 == 0 then
            return {
                { ino = dir_ino, kind = fmt.TYPE_DIR, name = "." },
                { ino = 5, kind = fmt.TYPE_DIR, name = ".." },
                { ino = dir_ino + 1, kind = fmt.TYPE_FILE, name = "size" },
            }
        end
        return nil, errno.ENOTDIR, "not a directory"
    end

    function fs.read_data(ino, offset, length)
        local data = read_ino(ino)
        if not data then return nil, errno.ENOENT, "no such sysfs file" end
        offset = (offset or 0) + 1
        if offset > #data then return "" end
        return length and data:sub(offset, offset + length - 1) or data:sub(offset)
    end

    return fs
end

return sysfs
