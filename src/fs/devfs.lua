-- Luna OS / ERTH Ind.
-- DevFS: Virtual device filesystem mounted at /dev
-- Provides /dev/null, /dev/zero, and dynamic block/hardware device nodes (/dev/mem0, /dev/md0, /dev/pwr0).

local fmt = require("src.fs.lunafs_format")
local errno = require("src.core.errno")

local devfs = {}

function devfs.new()
    local fs = {
        kind = "devfs",
        readonly = false,
        sb = { root_ino = 1 },
    }

    local nodes = {}
    local by_name = {}
    local next_ino = 2

    -- Inode 1 is the /dev directory itself
    nodes[1] = {
        ino = 1,
        kind = fmt.TYPE_DIR,
        mode = 493, -- 0755
        uid = 0,
        gid = 0,
        size = 0,
        links = 2,
    }

    function fs.register(name, spec)
        spec = spec or {}
        local ino = by_name[name]
        if not ino then
            ino = next_ino
            next_ino = next_ino + 1
            by_name[name] = ino
        end
        nodes[ino] = {
            ino = ino,
            name = name,
            kind = fmt.TYPE_FILE, -- character/block device behaves as file node in VFS DAC
            mode = spec.mode or 384, -- 0600 root-only by default
            uid = spec.uid or 0,
            gid = spec.gid or 0,
            size = spec.size or 0,
            links = 1,
            read = spec.read,
            write = spec.write,
            ioctl = spec.ioctl,
        }
        return ino
    end

    -- Built-in standard UNIX devices
    fs.register("null", {
        mode = 438, -- 0666
        read = function() return "" end,
        write = function(_, data) return #data end,
    })

    fs.register("zero", {
        mode = 438, -- 0666
        read = function(_, len) return string.rep("\0", len or 512) end,
        write = function(_, data) return #data end,
    })

    function fs.stat(ino)
        local n = nodes[ino]
        if not n then return nil, errno.ENOENT, "no such device" end
        return n
    end

    function fs.lookup(dir_ino, name)
        if dir_ino ~= 1 then return nil, errno.ENOTDIR, "not a directory" end
        local ino = by_name[name]
        if not ino then return nil, errno.ENOENT, "no such device" end
        return ino, fmt.TYPE_FILE
    end

    function fs.listdir(dir_ino)
        if dir_ino ~= 1 then return nil, errno.ENOTDIR, "not a directory" end
        local list = {
            { ino = 1, kind = fmt.TYPE_DIR, name = "." },
            { ino = 1, kind = fmt.TYPE_DIR, name = ".." },
        }
        for name, ino in pairs(by_name) do
            list[#list + 1] = { ino = ino, kind = fmt.TYPE_FILE, name = name }
        end
        table.sort(list, function(a, b) return a.name < b.name end)
        return list
    end

    function fs.read_data(ino, offset, length)
        local n = nodes[ino]
        if not n then return nil, errno.ENOENT, "no such device" end
        if type(n.read) ~= "function" then return nil, errno.ENOSYS, "read not supported" end
        return n.read(offset or 0, length)
    end

    function fs.write_data(ino, offset, data)
        local n = nodes[ino]
        if not n then return nil, errno.ENOENT, "no such device" end
        if type(n.write) ~= "function" then return nil, errno.ENOSYS, "write not supported" end
        return n.write(offset or 0, data)
    end

    function fs.ioctl(ino, cmd, arg, cred)
        local n = nodes[ino]
        if not n then return nil, errno.ENOENT, "no such device" end
        if type(n.ioctl) ~= "function" then return nil, errno.ENOSYS, "ioctl not supported" end
        return n.ioctl(cmd, arg, cred)
    end

    function fs.chmod(ino, mode)
        local n = nodes[ino]
        if not n then return nil, errno.ENOENT end
        n.mode = mode
        return true
    end

    function fs.chown(ino, uid, gid)
        local n = nodes[ino]
        if not n then return nil, errno.ENOENT end
        if uid then n.uid = uid end
        if gid then n.gid = gid end
        return true
    end

    return fs
end

return devfs
