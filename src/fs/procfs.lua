-- Luna OS / ERTH Ind.
-- ProcFS: Dynamic virtual filesystem mounted at /proc
-- Exposes /proc/uptime, /proc/meminfo, /proc/cmdline, /proc/blk, and /proc/<pid>/status

local fmt = require("src.fs.lunafs_format")
local errno = require("src.core.errno")

local procfs = {}

function procfs.new(ctx)
    local sched = ctx.sched
    local hal = ctx.hal
    local boot_info = ctx.boot_info or {}
    local start_clock = (hal and hal.os and hal.os.clock and hal.os.clock()) or os.clock()
    local cmdline_text = tostring(ctx.cmdline_raw or "") .. "\n"
    local blk_text = tostring(ctx.blk_text or "")

    local fs = {
        kind = "procfs",
        readonly = true,
        sb = { root_ino = 1 },
    }

    -- Static inode IDs: 1=/proc, 2=uptime, 3=meminfo, 4=cmdline, 5=blk; >=1000 dynamic per-PID
    local STATIC = { uptime = 2, meminfo = 3, cmdline = 4, blk = 5 }

    local function read_static(ino)
        if ino == 2 then
            local now = (hal and hal.os and hal.os.clock and hal.os.clock()) or os.clock()
            return ("%.2f\n"):format(math.max(0, now - start_clock))
        elseif ino == 3 then
            local total_kb = 0
            local mods = (boot_info.hw and boot_info.hw.storage) or {}
            for _, s in ipairs(mods) do
                total_kb = total_kb + math.floor((tonumber(s.capacity) or 0) / 1024)
            end
            local lua_kb = math.floor(collectgarbage("count"))
            return ("MemTotal:     %8d kB\nMemModules:   %8d\nLuaHeap:      %8d kB\n"):format(total_kb, #mods, lua_kb)
        elseif ino == 4 then
            return cmdline_text
        elseif ino == 5 then
            return blk_text
        end
        return nil
    end

    -- Encode PID dir as 1000 + pid*4, status as +1, cmdline as +2
    function fs.stat(ino)
        if ino == 1 then
            return { ino = 1, kind = fmt.TYPE_DIR, mode = 365, uid = 0, gid = 0, size = 0, links = 2 }
        elseif ino >= 2 and ino <= 5 then
            local data = read_static(ino) or ""
            return { ino = ino, kind = fmt.TYPE_FILE, mode = 292, uid = 0, gid = 0, size = #data, links = 1 }
        elseif ino >= 1000 then
            local pid = math.floor((ino - 1000) / 4)
            local sub = (ino - 1000) % 4
            local p = sched and sched.get(pid)
            if not p then return nil, errno.ENOENT, "no such process" end
            if sub == 0 then
                return { ino = ino, kind = fmt.TYPE_DIR, mode = 365, uid = p.cred.uid, gid = p.cred.gid, size = 0, links = 2 }
            else
                local txt = fs.read_data(ino) or ""
                return { ino = ino, kind = fmt.TYPE_FILE, mode = 292, uid = p.cred.uid, gid = p.cred.gid, size = #txt, links = 1 }
            end
        end
        return nil, errno.ENOENT, "no such proc entry"
    end

    function fs.lookup(dir_ino, name)
        if dir_ino == 1 then
            if STATIC[name] then return STATIC[name], fmt.TYPE_FILE end
            local pid = tonumber(name)
            if pid and sched and sched.get(pid) then
                return 1000 + pid * 4, fmt.TYPE_DIR
            end
            return nil, errno.ENOENT, "no such proc entry"
        elseif dir_ino >= 1000 and (dir_ino - 1000) % 4 == 0 then
            local pid = math.floor((dir_ino - 1000) / 4)
            if not (sched and sched.get(pid)) then return nil, errno.ENOENT, "no such process" end
            if name == "status" then return dir_ino + 1, fmt.TYPE_FILE end
            if name == "cmdline" then return dir_ino + 2, fmt.TYPE_FILE end
            return nil, errno.ENOENT, "no such file"
        end
        return nil, errno.ENOTDIR, "not a directory"
    end

    function fs.listdir(dir_ino)
        if dir_ino == 1 then
            local list = {
                { ino = 1, kind = fmt.TYPE_DIR, name = "." },
                { ino = 1, kind = fmt.TYPE_DIR, name = ".." },
            }
            for name, ino in pairs(STATIC) do
                list[#list + 1] = { ino = ino, kind = fmt.TYPE_FILE, name = name }
            end
            if sched then
                for _, p in ipairs(sched.list()) do
                    list[#list + 1] = { ino = 1000 + p.pid * 4, kind = fmt.TYPE_DIR, name = tostring(p.pid) }
                end
            end
            table.sort(list, function(a, b) return a.name < b.name end)
            return list
        elseif dir_ino >= 1000 and (dir_ino - 1000) % 4 == 0 then
            return {
                { ino = dir_ino, kind = fmt.TYPE_DIR, name = "." },
                { ino = 1, kind = fmt.TYPE_DIR, name = ".." },
                { ino = dir_ino + 1, kind = fmt.TYPE_FILE, name = "status" },
                { ino = dir_ino + 2, kind = fmt.TYPE_FILE, name = "cmdline" },
            }
        end
        return nil, errno.ENOTDIR, "not a directory"
    end

    function fs.read_data(ino, offset, length)
        local data
        if ino >= 2 and ino <= 5 then
            data = read_static(ino)
        elseif ino >= 1000 then
            local pid = math.floor((ino - 1000) / 4)
            local sub = (ino - 1000) % 4
            local p = sched and sched.get(pid)
            if not p then return nil, errno.ENOENT, "no such process" end
            if sub == 1 then
                data = ("Name:\t%s\nState:\t%s\nPid:\t%d\nPPid:\t%d\nUid:\t%d\n"):format(
                    p.name, p.state, p.pid, p.ppid, p.uid or 0
                )
            elseif sub == 2 then
                data = tostring(p.name) .. "\n"
            end
        end
        if not data then return nil, errno.ENOENT, "no such proc file" end
        offset = (offset or 0) + 1
        if offset > #data then return "" end
        return length and data:sub(offset, offset + length - 1) or data:sub(offset)
    end

    return fs
end

return procfs
