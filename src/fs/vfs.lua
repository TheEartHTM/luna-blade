-- Luna OS / ERTH Ind.
-- Kernel Virtual File System (VFS)
-- Unifies LunaFS mounts, devfs, procfs, DAC permission checks, and symlink resolution.

local fmt = require("src.fs.lunafs_format")
local gate = require("src.security.gate")
local errno = require("src.core.errno")
local dmesg = require("src.core.dmesg")

local vfs = {}

local ELOOP = 40
local MAX_SYMLINK_DEPTH = 8

local function kind_str(k)
    if k == fmt.TYPE_DIR then return "dir"
    elseif k == fmt.TYPE_LINK then return "symlink"
    elseif k == fmt.TYPE_FILE then return "file"
    end
    return "device"
end

function vfs.new()
    local mounts = {} -- list of { path = "/...", fs = fs_impl, readonly = bool }
    local instance = {}

    local function sort_mounts()
        table.sort(mounts, function(a, b)
            return #a.path > #b.path
        end)
    end

    function instance.mount(path, fs_impl, opts)
        opts = opts or {}
        local norm, ec = gate.normalize_path(path, "/")
        if not norm then return nil, ec, "invalid mount path" end
        for _, m in ipairs(mounts) do
            if m.path == norm then
                return nil, errno.EBUSY, "mount point already busy"
            end
        end
        mounts[#mounts + 1] = {
            path = norm,
            fs = fs_impl,
            readonly = opts.readonly == true or fs_impl.readonly == true,
        }
        sort_mounts()
        dmesg.info("vfs", ("Mounted %s at %s%s"):format(
            fs_impl.kind or "fs", norm, (opts.readonly and " (ro)" or "")
        ))
        return true
    end

    function instance.umount(path)
        local norm, ec = gate.normalize_path(path, "/")
        if not norm then return nil, ec end
        for i, m in ipairs(mounts) do
            if m.path == norm then
                table.remove(mounts, i)
                return true
            end
        end
        return nil, errno.EINVAL, "not mounted"
    end

    local function find_mount_for(norm_path)
        for _, m in ipairs(mounts) do
            if m.path == "/" then
                return m
            elseif norm_path == m.path or norm_path:sub(1, #m.path + 1) == (m.path .. "/") then
                return m
            end
        end
        return nil
    end

    local function root_of(mnt)
        return (mnt.fs.sb and mnt.fs.sb.root_ino) or 1
    end

    -- Resolve a normalized path to (mount, ino, stat_tbl, parent_mount, parent_ino, leaf_name).
    local function resolve(cred, raw_path, follow_last_link, depth)
        depth = depth or 0
        if depth > MAX_SYMLINK_DEPTH then
            return nil, ELOOP, "too many symbolic links"
        end

        local norm, ec = gate.normalize_path(raw_path, cred.cwd)
        if not norm then return nil, ec, "invalid path" end

        local root_mnt = find_mount_for("/")
        if not root_mnt then
            return nil, errno.ENODEV, "no root filesystem mounted"
        end

        if norm == "/" then
            local st, sec, sem = root_mnt.fs.stat(root_of(root_mnt))
            if not st then return nil, sec, sem end
            return root_mnt, root_of(root_mnt), st, root_mnt, root_of(root_mnt), "/"
        end

        local cur_mnt = root_mnt
        local cur_ino = root_of(root_mnt)
        local cur_path = ""
        local parts = {}
        for seg in norm:gmatch("[^/]+") do
            parts[#parts + 1] = seg
        end

        local parent_mnt, parent_ino, leaf_name = cur_mnt, cur_ino, "/"
        for i, seg in ipairs(parts) do
            local st, sec, sem = cur_mnt.fs.stat(cur_ino)
            if not st then return nil, sec, sem end
            if st.kind ~= fmt.TYPE_DIR then
                return nil, errno.ENOTDIR, "not a directory"
            end
            if not gate.check_dac(cred, { kind = "dir", uid = st.uid, gid = st.gid, mode = st.mode }, gate.X_OK) then
                return nil, errno.EACCES, "search permission denied"
            end

            parent_mnt = cur_mnt
            parent_ino = cur_ino
            leaf_name = seg

            local next_path = cur_path .. "/" .. seg
            local exact_mnt = find_mount_for(next_path)
            if exact_mnt and exact_mnt.path == next_path then
                cur_mnt = exact_mnt
                cur_ino = root_of(exact_mnt)
            else
                local child_ino, lec, lem = cur_mnt.fs.lookup(cur_ino, seg)
                if not child_ino then
                    if i == #parts then
                        return nil, errno.ENOENT, "no such file or directory", parent_mnt, parent_ino, leaf_name
                    end
                    return nil, lec or errno.ENOENT, lem or "no such file or directory"
                end
                cur_ino = child_ino

                -- Follow symlink if intermediate component or follow_last_link is true
                local cst = cur_mnt.fs.stat(cur_ino)
                if cst and cst.kind == fmt.TYPE_LINK and (i < #parts or follow_last_link) then
                    local target = cur_mnt.fs.read_data(cur_ino, 0, cst.size)
                    if not target then return nil, errno.EIO, "cannot read symlink" end
                    local rest = {}
                    for j = i + 1, #parts do rest[#rest + 1] = parts[j] end
                    local next_target
                    if target:sub(1, 1) == "/" then
                        next_target = target
                    else
                        next_target = (cur_path == "" and "/" or cur_path .. "/") .. target
                    end
                    if #rest > 0 then
                        next_target = next_target .. "/" .. table.concat(rest, "/")
                    end
                    return resolve(cred, next_target, follow_last_link, depth + 1)
                end
            end
            cur_path = next_path
        end

        local final_st, fec, fem = cur_mnt.fs.stat(cur_ino)
        if not final_st then return nil, fec, fem end
        return cur_mnt, cur_ino, final_st, parent_mnt, parent_ino, leaf_name
    end

    function instance.stat(cred, path, follow)
        if follow == nil then follow = true end
        local mnt, ino, st = resolve(cred, path, follow)
        if not mnt then return nil, ino, st end
        return {
            ino = ino,
            kind = kind_str(st.kind),
            mode = st.mode,
            uid = st.uid,
            gid = st.gid,
            size = st.size,
            links = st.links,
            dev = mnt.path,
        }
    end

    function instance.listdir(cred, path)
        local mnt, ino, st = resolve(cred, path, true)
        if not mnt then return nil, ino, st end
        if st.kind ~= fmt.TYPE_DIR then
            return nil, errno.ENOTDIR, "not a directory"
        end
        if not gate.check_dac(cred, { kind = "dir", uid = st.uid, gid = st.gid, mode = st.mode }, gate.R_OK) then
            return nil, errno.EACCES, "permission denied"
        end
        return mnt.fs.listdir(ino)
    end

    function instance.mkdir(cred, path, mode)
        local mnt, ino, st, pmnt, pino, leaf = resolve(cred, path, true)
        if mnt then return nil, errno.EEXIST, "file exists" end
        if ino ~= errno.ENOENT or not pmnt then return nil, ino, st end
        if pmnt.readonly then return nil, errno.EROFS, "read-only filesystem" end

        local pst = pmnt.fs.stat(pino)
        if not pst or not gate.check_dac(cred, { kind = "dir", uid = pst.uid, gid = pst.gid, mode = pst.mode }, gate.W_OK + gate.X_OK) then
            return nil, errno.EACCES, "permission denied"
        end
        return pmnt.fs.mkdir(pino, leaf, mode or 493, cred.euid, cred.egid)
    end

    function instance.read_file(cred, path, offset, length)
        local mnt, ino, st = resolve(cred, path, true)
        if not mnt then return nil, ino, st end
        if st.kind == fmt.TYPE_DIR then
            return nil, errno.EISDIR, "is a directory"
        end
        if not gate.check_dac(cred, { kind = kind_str(st.kind), uid = st.uid, gid = st.gid, mode = st.mode }, gate.R_OK) then
            return nil, errno.EACCES, "permission denied"
        end
        return mnt.fs.read_data(ino, offset or 0, length)
    end

    function instance.write_file(cred, path, data, opts)
        opts = opts or {}
        if type(data) ~= "string" then return nil, errno.EINVAL, "data must be string" end
        local mnt, ino, st, pmnt, pino, leaf = resolve(cred, path, true)
        if not mnt then
            if ino ~= errno.ENOENT or not pmnt or opts.create == false then
                return nil, ino, st
            end
            if pmnt.readonly then return nil, errno.EROFS, "read-only filesystem" end
            local pst = pmnt.fs.stat(pino)
            if not pst or not gate.check_dac(cred, { kind = "dir", uid = pst.uid, gid = pst.gid, mode = pst.mode }, gate.W_OK + gate.X_OK) then
                return nil, errno.EACCES, "permission denied"
            end
            if type(pmnt.fs.create_file) ~= "function" then
                return nil, errno.EROFS, "cannot create node on " .. tostring(pmnt.fs.kind)
            end
            local new_ino, cec, cem = pmnt.fs.create_file(pino, leaf, opts.mode or 420, cred.euid, cred.egid)
            if not new_ino then return nil, cec, cem end
            return pmnt.fs.write_data(new_ino, 0, data, true)
        end

        if mnt.readonly then return nil, errno.EROFS, "read-only filesystem" end
        if st.kind == fmt.TYPE_DIR then return nil, errno.EISDIR, "is a directory" end
        if not gate.check_dac(cred, { kind = kind_str(st.kind), uid = st.uid, gid = st.gid, mode = st.mode }, gate.W_OK) then
            return nil, errno.EACCES, "permission denied"
        end
        local off = opts.append and st.size or (opts.offset or 0)
        local trunc = opts.truncate ~= false and not opts.append and (opts.offset == nil)
        return mnt.fs.write_data(ino, off, data, trunc)
    end

    function instance.unlink(cred, path)
        local mnt, ino, st, pmnt, pino, leaf = resolve(cred, path, false)
        if not mnt then return nil, ino, st end
        if pmnt.readonly then return nil, errno.EROFS, "read-only filesystem" end
        local pst = pmnt.fs.stat(pino)
        if not pst or not gate.check_dac(cred, { kind = "dir", uid = pst.uid, gid = pst.gid, mode = pst.mode }, gate.W_OK + gate.X_OK) then
            return nil, errno.EACCES, "permission denied"
        end
        return pmnt.fs.unlink(pino, leaf, false)
    end

    function instance.rmdir(cred, path)
        local mnt, ino, st, pmnt, pino, leaf = resolve(cred, path, false)
        if not mnt then return nil, ino, st end
        if pmnt.readonly then return nil, errno.EROFS, "read-only filesystem" end
        local pst = pmnt.fs.stat(pino)
        if not pst or not gate.check_dac(cred, { kind = "dir", uid = pst.uid, gid = pst.gid, mode = pst.mode }, gate.W_OK + gate.X_OK) then
            return nil, errno.EACCES, "permission denied"
        end
        return pmnt.fs.unlink(pino, leaf, true)
    end

    function instance.symlink(cred, target, link_path)
        local mnt, ino, st, pmnt, pino, leaf = resolve(cred, link_path, false)
        if mnt then return nil, errno.EEXIST, "file exists" end
        if ino ~= errno.ENOENT or not pmnt then return nil, ino, st end
        if pmnt.readonly then return nil, errno.EROFS, "read-only filesystem" end
        local pst = pmnt.fs.stat(pino)
        if not pst or not gate.check_dac(cred, { kind = "dir", uid = pst.uid, gid = pst.gid, mode = pst.mode }, gate.W_OK + gate.X_OK) then
            return nil, errno.EACCES, "permission denied"
        end
        return pmnt.fs.create_symlink(pino, leaf, target, cred.euid, cred.egid)
    end

    function instance.chmod(cred, path, mode)
        local mnt, ino, st = resolve(cred, path, true)
        if not mnt then return nil, ino, st end
        if mnt.readonly then return nil, errno.EROFS, "read-only filesystem" end
        if cred.euid ~= 0 and cred.euid ~= st.uid then
            return nil, errno.EPERM, "only owner or root can chmod"
        end
        return mnt.fs.chmod(ino, mode)
    end

    function instance.chown(cred, path, uid, gid)
        local mnt, ino, st = resolve(cred, path, true)
        if not mnt then return nil, ino, st end
        if mnt.readonly then return nil, errno.EROFS, "read-only filesystem" end
        if cred.euid ~= 0 then
            return nil, errno.EPERM, "only root can chown"
        end
        return mnt.fs.chown(ino, uid, gid)
    end

    function instance.ioctl(cred, path, cmd, arg)
        local mnt, ino, st = resolve(cred, path, true)
        if not mnt then return nil, ino, st end
        if type(mnt.fs.ioctl) ~= "function" then
            return nil, errno.ENOSYS, "ioctl not supported"
        end
        return mnt.fs.ioctl(ino, cmd, arg, cred)
    end

    return instance
end

return vfs
