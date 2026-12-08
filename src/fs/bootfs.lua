-- Luna OS / ERTH Ind.
-- BootFS: Safely mounts ONLY the /boot directory of the CC:CE boot module at /boot in VFS.
-- Prevents any traversal outside /<boot_dev>/boot while exposing grub/grub.cfg and bios_setup.lua.

local fmt = require("src.fs.lunafs_format")
local errno = require("src.core.errno")

local bootfs = {}

function bootfs.new(hal, boot_dev_path, opts)
    opts = opts or {}
    local base = "/" .. tostring(boot_dev_path or "mem"):gsub("^/", "") .. "/boot"

    local fs = {
        kind = "bootfs",
        readonly = opts.readonly == true,
        sb = { root_ino = 1 },
    }

    -- Map VFS inode numbers <-> relative paths under <boot_dev>/boot
    local ino_to_rel = { [1] = "" }
    local rel_to_ino = { [""] = 1 }
    local next_ino = 2

    local function intern(rel)
        local existing = rel_to_ino[rel]
        if existing then return existing end
        local id = next_ino
        next_ino = next_ino + 1
        ino_to_rel[id] = rel
        rel_to_ino[rel] = id
        return id
    end

    local function host_path(rel)
        if rel == "" then return base end
        return base .. "/" .. rel
    end

    function fs.stat(ino)
        local rel = ino_to_rel[ino]
        if rel == nil then return nil, errno.ENOENT, "no such file" end
        local hp = host_path(rel)
        if not hal.fs.exists(hp) then return nil, errno.ENOENT, "no such file" end
        local is_dir = hal.fs.isDir(hp)
        local sz = (not is_dir and hal.fs.getSize and hal.fs.getSize(hp)) or 0
        return {
            ino = ino,
            kind = is_dir and fmt.TYPE_DIR or fmt.TYPE_FILE,
            mode = is_dir and 493 or 420, -- 0755 dir, 0644 file (root-only write)
            uid = 0,
            gid = 0,
            size = tonumber(sz) or 0,
            links = is_dir and 2 or 1,
        }
    end

    function fs.lookup(dir_ino, name)
        local rel = ino_to_rel[dir_ino]
        if rel == nil then return nil, errno.ENOENT end
        if type(name) ~= "string" or name == "" or name == "." or name == ".." or name:find("/", 1, true) then
            return nil, errno.EINVAL
        end
        local child_rel = (rel == "" and name) or (rel .. "/" .. name)
        local hp = host_path(child_rel)
        if not hal.fs.exists(hp) then return nil, errno.ENOENT, "not found" end
        local is_dir = hal.fs.isDir(hp)
        return intern(child_rel), is_dir and fmt.TYPE_DIR or fmt.TYPE_FILE
    end

    function fs.listdir(dir_ino)
        local rel = ino_to_rel[dir_ino]
        if rel == nil then return nil, errno.ENOENT end
        local hp = host_path(rel)
        if not hal.fs.isDir(hp) then return nil, errno.ENOTDIR end
        local items = hal.fs.list(hp)
        if type(items) ~= "table" then return nil, errno.EIO end

        local list = {
            { ino = dir_ino, kind = fmt.TYPE_DIR, name = "." },
            { ino = 1, kind = fmt.TYPE_DIR, name = ".." },
        }
        for _, name in ipairs(items) do
            local child_rel = (rel == "" and name) or (rel .. "/" .. name)
            local is_dir = hal.fs.isDir(host_path(child_rel))
            list[#list + 1] = {
                ino = intern(child_rel),
                kind = is_dir and fmt.TYPE_DIR or fmt.TYPE_FILE,
                name = name,
            }
        end
        return list
    end

    function fs.read_data(ino, offset, length)
        local rel = ino_to_rel[ino]
        if rel == nil then return nil, errno.ENOENT end
        local fh, ec, em = hal.fs.open(host_path(rel), "rb")
        if not fh then return nil, ec or errno.EIO, em end
        local data = fh.readAll() or ""
        fh.close()
        offset = offset or 0
        if offset >= #data then return "" end
        local max_r = #data - offset
        length = math.min(length or max_r, max_r)
        return data:sub(offset + 1, offset + length)
    end

    function fs.write_data(ino, offset, data, truncate)
        if fs.readonly then return nil, errno.EROFS, "read-only filesystem" end
        local rel = ino_to_rel[ino]
        if rel == nil then return nil, errno.ENOENT end
        local hp = host_path(rel)
        local prev = ""
        if not truncate and hal.fs.exists(hp) then
            local rf = hal.fs.open(hp, "rb")
            if rf then prev = rf.readAll() or ""; rf.close() end
        end
        offset = offset or 0
        local merged
        if truncate or offset == 0 and #data >= #prev then
            merged = data
        else
            local pad = offset > #prev and string.rep("\0", offset - #prev) or ""
            merged = prev:sub(1, offset) .. pad .. data .. prev:sub(offset + #data + 1)
        end
        local fh, ec, em = hal.fs.open(hp, "wb")
        if not fh then return nil, ec or errno.EIO, em end
        fh.write(merged)
        fh.close()
        return #data
    end

    function fs.mkdir(parent_ino, name)
        if fs.readonly then return nil, errno.EROFS end
        local rel = ino_to_rel[parent_ino]
        if rel == nil then return nil, errno.ENOENT end
        local child_rel = (rel == "" and name) or (rel .. "/" .. name)
        hal.fs.makeDir(host_path(child_rel))
        return intern(child_rel)
    end

    function fs.create_file(parent_ino, name)
        if fs.readonly then return nil, errno.EROFS end
        local rel = ino_to_rel[parent_ino]
        if rel == nil then return nil, errno.ENOENT end
        local child_rel = (rel == "" and name) or (rel .. "/" .. name)
        local fh, ec, em = hal.fs.open(host_path(child_rel), "wb")
        if not fh then return nil, ec, em end
        fh.close()
        return intern(child_rel)
    end

    return fs
end

return bootfs
