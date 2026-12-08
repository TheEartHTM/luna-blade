-- Luna OS / ERTH Ind.
-- Kernel Syscall Registration over Security Gate
-- Every userspace operation (VFS, FD, Pipes, Processes, Hardware) enters here.

local pipe_mod = require("src.kernel.pipe")
local gate = require("src.security.gate")
local users_mod = require("src.security.users")
local errno = require("src.core.errno")
local dmesg = require("src.core.dmesg")

local syscalls = {}

function syscalls.register_all(router, ctx)
    local vfs = ctx.vfs
    local sched = ctx.sched
    local hal = ctx.hal
    local kernel_root_cred = ctx.root_cred or gate.new_cred({ pid = 0, uid = 0, gid = 0, cwd = "/" })

    local function cur_proc(cred)
        local p = sched.current()
        if not p or (p.cred ~= cred and p.ppid ~= cred.pid) then
            return nil, errno.EPERM, "invalid process context"
        end
        return p
    end

    -- System info & clock
    router.register("sys_clock", nil, function()
        if hal and hal.os and hal.os.clock then
            return hal.os.clock() or 0
        end
        return os.clock()
    end)

    router.register("sys_uname", nil, function()
        local h = vfs.read_file(kernel_root_cred, "/etc/hostname")
        local nodename = (h and h:gsub("[\r\n]+$", "") ~= "" and h:gsub("[\r\n]+$", "")) or "luna-blade"
        return {
            sysname = "Luna",
            nodename = nodename,
            release = "0.1.0-luna",
            machine = "cc-cobalt",
            vendor = (ctx.boot_info and ctx.boot_info.vendor) or "ERTH Ind.",
        }
    end)

    router.register("sys_yield", nil, function()
        coroutine.yield("yield")
        return true
    end)

    router.register("sys_dmesg", nil, function(_, n)
        return dmesg.tail(n or 32)
    end)

    router.register("sys_clear", nil, function()
        if ctx.tty then ctx.tty.clear() end
        return true
    end)

    router.register("tty_size", nil, function()
        if ctx.tty then return ctx.tty.get_size() end
        return 51, 19
    end)

    router.register("tty_set_cursor", nil, function(_, x, y)
        if ctx.tty then ctx.tty.set_cursor(x, y) end
        return true
    end)

    router.register("tty_set_blink", nil, function(_, on)
        if ctx.tty then ctx.tty.set_blink(on) end
        return true
    end)

    router.register("tty_set_color", nil, function(_, fg, bg)
        if ctx.tty then ctx.tty.set_color(fg, bg) end
        return true
    end)

    router.register("tty_write_at", nil, function(_, x, y, text, fg, bg)
        if ctx.tty then ctx.tty.write_at(x, y, text, fg, bg) end
        return true
    end)

    router.register("tty_read_event", nil, function()
        if ctx.tty then return ctx.tty.read_event() end
        return coroutine.yield("event")
    end)

    router.register("sys_poweroff", function(cred)
        if not gate.has_cap(cred, gate.CAP_POWER_CTRL) then
            return false, errno.EPERM, "CAP_POWER_CTRL required"
        end
        return true
    end, function()
        if hal and hal.os and hal.os.shutdown then hal.os.shutdown() end
        if sched and sched.stop then sched.stop() end
        return true
    end)

    router.register("sys_reboot", function(cred)
        if not gate.has_cap(cred, gate.CAP_POWER_CTRL) then
            return false, errno.EPERM, "CAP_POWER_CTRL required"
        end
        return true
    end, function()
        if hal and hal.os and hal.os.reboot then hal.os.reboot() end
        if sched and sched.stop then sched.stop() end
        return true
    end)

    -- VFS syscalls (DAC checked inside vfs)
    router.register("vfs_stat", nil, function(cred, path, follow)
        return vfs.stat(cred, path, follow)
    end)
    router.register("vfs_listdir", nil, function(cred, path)
        return vfs.listdir(cred, path)
    end)
    router.register("vfs_mkdir", nil, function(cred, path, mode)
        return vfs.mkdir(cred, path, mode)
    end)
    router.register("vfs_read_file", nil, function(cred, path, off, len)
        return vfs.read_file(cred, path, off, len)
    end)
    router.register("vfs_write_file", nil, function(cred, path, data, opts)
        return vfs.write_file(cred, path, data, opts)
    end)
    router.register("vfs_unlink", nil, function(cred, path)
        return vfs.unlink(cred, path)
    end)
    router.register("vfs_rmdir", nil, function(cred, path)
        return vfs.rmdir(cred, path)
    end)
    router.register("vfs_symlink", nil, function(cred, target, link_path)
        return vfs.symlink(cred, target, link_path)
    end)
    router.register("vfs_chmod", nil, function(cred, path, mode)
        return vfs.chmod(cred, path, mode)
    end)
    router.register("vfs_chown", nil, function(cred, path, uid, gid)
        return vfs.chown(cred, path, uid, gid)
    end)
    router.register("vfs_ioctl", nil, function(cred, path, cmd, arg)
        return vfs.ioctl(cred, path, cmd, arg)
    end)

    -- File Descriptors & Pipes
    router.register("fd_open", nil, function(cred, path, flags, mode)
        local p, ec, em = cur_proc(cred)
        if not p then return nil, ec, em end
        flags = flags or "r"
        local want_w = flags:find("w", 1, true) or flags:find("a", 1, true)
        local want_r = flags:find("r", 1, true) or not want_w

        -- Verify existence/permissions via VFS
        local st, sec, sem = vfs.stat(cred, path, true)
        if not st then
            if sec == errno.ENOENT and want_w then
                local wok, wec, wem = vfs.write_file(cred, path, "", { mode = mode or 420 })
                if not wok then return nil, wec, wem end
                st = vfs.stat(cred, path, true)
            else
                return nil, sec, sem
            end
        end
        if st.kind == "dir" then return nil, errno.EISDIR, "is a directory" end

        local pos = (flags:find("a", 1, true) and st.size) or 0
        if flags == "w" then
            local tok, tec, tem = vfs.write_file(cred, path, "", { truncate = true })
            if not tok then return nil, tec, tem end
        end

        local desc = {
            kind = "vfs_file",
            path = path,
            can_read = want_r and true or false,
            can_write = want_w and true or false,
            read = function(_, n)
                local data, rec, rem = vfs.read_file(cred, path, pos, n)
                if not data then return nil, rec, rem end
                pos = pos + #data
                return data
            end,
            write = function(_, data)
                local written, wec, wem = vfs.write_file(cred, path, data, { offset = pos, truncate = false })
                if not written then return nil, wec, wem end
                pos = pos + written
                return written
            end,
        }
        return p.fds.alloc(desc)
    end)

    router.register("fd_read", nil, function(cred, fd, n)
        local p, ec, em = cur_proc(cred)
        if not p then return nil, ec, em end
        local d, gec, gem = p.fds.get(fd)
        if not d then return nil, gec, gem end
        if not d.can_read or type(d.read) ~= "function" then
            return nil, errno.EBADF, "fd not readable"
        end
        return d.read(d, n)
    end)

    router.register("fd_write", nil, function(cred, fd, data)
        local p, ec, em = cur_proc(cred)
        if not p then return nil, ec, em end
        local d, gec, gem = p.fds.get(fd)
        if not d then return nil, gec, gem end
        if not d.can_write or type(d.write) ~= "function" then
            return nil, errno.EBADF, "fd not writable"
        end
        return d.write(d, data)
    end)

    router.register("fd_close", nil, function(cred, fd)
        local p, ec, em = cur_proc(cred)
        if not p then return nil, ec, em end
        return p.fds.close(fd)
    end)

    router.register("fd_dup2", nil, function(cred, old_fd, new_fd)
        local p, ec, em = cur_proc(cred)
        if not p then return nil, ec, em end
        return p.fds.dup2(old_fd, new_fd)
    end)

    router.register("pipe", nil, function(cred)
        local p, ec, em = cur_proc(cred)
        if not p then return nil, ec, em end
        local r_desc, w_desc = pipe_mod.create()
        local r_fd = p.fds.alloc(r_desc)
        local w_fd = p.fds.alloc(w_desc)
        return r_fd, w_fd
    end)

    -- Process management
    router.register("proc_spawn", nil, function(cred, opts)
        local p, ec, em = cur_proc(cred)
        if not p then return nil, ec, em end
        opts = opts or {}
        if opts.cred and cred.euid ~= 0 and not gate.has_cap(cred, gate.CAP_SETUID) then
            return nil, errno.EPERM, "CAP_SETUID required to override credentials"
        end
        if opts.path and not opts.code then
            local code, rec, rem = vfs.read_file(cred, opts.path)
            if not code then return nil, rec, rem end
            opts.code = code
            opts.name = opts.name or opts.path
        end
        return sched.spawn(opts)
    end)

    router.register("proc_waitpid", nil, function(cred, pid)
        local p, ec, em = cur_proc(cred)
        if not p then return nil, ec, em end
        local child = sched.get(pid)
        if not child then return nil, errno.ESRCH, "no such process" end
        if child.state ~= "zombie" then
            coroutine.yield("waitpid", pid)
        end
        return sched.reap(pid)
    end)

    router.register("proc_kill", nil, function(cred, pid, sig)
        return sched.kill(cred, pid, sig)
    end)

    router.register("proc_ps", nil, function()
        return sched.list()
    end)

    router.register("proc_sleep", nil, function(_, secs)
        coroutine.yield("sleep", tonumber(secs) or 0)
        return true
    end)

    router.register("proc_chdir", nil, function(cred, path)
        local st, ec, em = vfs.stat(cred, path, true)
        if not st then return nil, ec, em end
        if st.kind ~= "dir" then return nil, errno.ENOTDIR, "not a directory" end
        local norm = gate.normalize_path(path, cred.cwd)
        cred.cwd = norm
        return norm
    end)

    router.register("proc_getenv", nil, function(cred, key)
        local p = sched.current()
        if not p or p.cred ~= cred then return nil end
        return p.env_vars[key]
    end)

    router.register("proc_setenv", nil, function(cred, key, val)
        local p, ec, em = cur_proc(cred)
        if not p then return nil, ec, em end
        p.env_vars[key] = val
        return true
    end)

    -- Hardware / Power control (strict capability check)
    router.register("pwr_status", function(cred)
        if not gate.has_cap(cred, gate.CAP_POWER_CTRL) then
            return false, errno.EPERM, "CAP_POWER_CTRL required"
        end
        return true
    end, function()
        if not hal or not hal.cee then return nil, errno.ENODEV, "no CEE device" end
        local _, hp = hal.cee.hasPower()
        local v1 = hal.cee.getPowerVoltage() or 0
        local bi = hal.cee.busInfo and hal.cee.busInfo() or nil
        local volts = math.max(tonumber(v1) or 0, type(bi) == "table" and tonumber(bi.volts) or 0)
        return { has_power = hp == true or volts > 0, volts = volts, bus = bi }
    end)

    -- Network HTTP GET (binary mode via Safe HAL, restricted to root/CAP_NET_ADMIN)
    router.register("net_http_get", function(cred)
        if cred.euid ~= 0 and not gate.has_cap(cred, gate.CAP_NET_ADMIN) then
            return false, errno.EPERM, "CAP_NET_ADMIN or root required"
        end
        return true
    end, function(_, url)
        if type(url) ~= "string" or not (url:match("^https?://")) then
            return nil, errno.EINVAL, "invalid http(s) URL"
        end
        if not hal or not hal.http or not hal.http.get then
            return nil, errno.ENOSYS, "HTTP API disabled or unavailable"
        end
        local resp, ec, em = hal.http.get(url, nil, true) -- binary = true
        if not resp then
            return nil, ec or errno.EIO, em or "HTTP request failed"
        end
        local data = resp.readAll()
        resp.close()
        return data
    end)

    -- Extended HTTP request (GET/POST/HEAD/headers/status) for curl
    router.register("net_http_request", function(cred)
        if cred.euid ~= 0 and not gate.has_cap(cred, gate.CAP_NET_ADMIN) then
            return false, errno.EPERM, "CAP_NET_ADMIN or root required"
        end
        return true
    end, function(_, opts)
        if type(opts) ~= "table" or type(opts.url) ~= "string" or not opts.url:match("^https?://") then
            return nil, errno.EINVAL, "invalid http(s) URL"
        end
        if not hal or not hal.http then
            return nil, errno.ENOSYS, "HTTP API disabled or unavailable"
        end
        local method = tostring(opts.method or "GET"):upper()
        local headers = type(opts.headers) == "table" and opts.headers or nil
        local body = opts.body and tostring(opts.body) or nil
        local resp, ec, em
        if (method == "POST" or body ~= nil) and hal.http.post then
            resp, ec, em = hal.http.post(opts.url, body or "", headers, true)
        elseif hal.http.get and (method == "GET" or method == "HEAD" or not hal.http.request) then
            resp, ec, em = hal.http.get(opts.url, headers, true)
        elseif hal.http.request then
            resp, ec, em = hal.http.request({
                url = opts.url,
                method = method,
                body = body,
                headers = headers,
                binary = true,
            })
        else
            return nil, errno.ENOSYS, "HTTP method unsupported"
        end
        if not resp then
            return nil, ec or errno.EIO, em or "HTTP request failed"
        end
        local status = resp.getResponseCode and resp.getResponseCode() or 200
        local rheaders = resp.getResponseHeaders and resp.getResponseHeaders() or {}
        local data = (method == "HEAD") and "" or (resp.readAll() or "")
        resp.close()
        return { status = status, headers = rheaders, body = data }
    end)

    -- Authentication & User Management (kernel-mediated /etc/shadow access)
    router.register("auth_whoami", nil, function(cred)
        local p = sched.current()
        local c = (p and p.cred) or cred
        local uname = (p and p.env_vars and p.env_vars.USER) or (c.euid == 0 and "root" or tostring(c.euid))
        return {
            uid = c.uid,
            euid = c.euid,
            gid = c.gid,
            egid = c.egid,
            groups = c.groups or {},
            user = uname,
        }
    end)

    local function spawn_user_shell(parent_proc, u, gids, extra_vars)
        local sh_code, rec, rem = vfs.read_file(kernel_root_cred, u.shell or "/bin/sh")
        if not sh_code then return nil, rec, rem end
        local ucred = gate.new_cred({
            uid = u.uid,
            euid = u.uid,
            gid = u.gid,
            egid = u.gid,
            groups = gids,
            cwd = u.home or "/",
        })
        local vars = { USER = u.name, HOME = u.home or "/", SHELL = u.shell or "/bin/sh" }
        if type(extra_vars) == "table" then
            for k, v in pairs(extra_vars) do vars[k] = v end
        end
        return sched.spawn({
            name = u.shell or "/bin/sh",
            code = sh_code,
            cred = ucred,
            fds = parent_proc.fds.clone(),
            cwd = u.home or "/",
            env_vars = vars,
            foreground = true,
        })
    end

    router.register("auth_login", function(cred)
        if cred.euid ~= 0 and not gate.has_cap(cred, gate.CAP_SETUID) then
            return false, errno.EPERM, "CAP_SETUID required"
        end
        return true
    end, function(cred, username, password)
        local p, ec, em = cur_proc(cred)
        if not p then return nil, ec, em end
        local u, gids_or_ec, gnames_or_em = users_mod.authenticate(vfs, kernel_root_cred, username, password)
        if not u then return nil, gids_or_ec, gnames_or_em end
        dmesg.sec("auth", ("User '%s' logged in (uid=%d)"):format(u.name, u.uid))
        return spawn_user_shell(p, u, gids_or_ec)
    end)

    router.register("auth_su", nil, function(cred, target_user, password)
        local p, ec, em = cur_proc(cred)
        if not p then return nil, ec, em end
        target_user = target_user or "root"
        local u, gids
        if cred.euid == 0 then
            u = users_mod.get_user(vfs, kernel_root_cred, target_user)
            if not u then return nil, errno.ENOENT, "unknown user" end
            gids = users_mod.get_groups_for(vfs, kernel_root_cred, target_user)
        else
            local ec2, em2
            u, gids, em2 = users_mod.authenticate(vfs, kernel_root_cred, target_user, password)
            if not u then return nil, gids, em2 end
        end
        dmesg.sec("auth", ("su: uid=%d -> %s (uid=%d)"):format(cred.uid, u.name, u.uid))
        return spawn_user_shell(p, u, gids)
    end)

    router.register("auth_sudo", nil, function(cred, password, cmd_line)
        local p, ec, em = cur_proc(cred)
        if not p then return nil, ec, em end
        local cur_name = (p.env_vars and p.env_vars.USER) or (cred.uid == 0 and "root" or nil)
        if cred.euid ~= 0 then
            if not cur_name then return nil, errno.EPERM, "cannot resolve user" end
            local u, _, gnames = users_mod.authenticate(vfs, kernel_root_cred, cur_name, password)
            if not u then return nil, errno.EACCES, "incorrect password" end
            if not (gnames and gnames.wheel) then
                dmesg.sec("auth", ("sudo denied for %s (not in wheel)"):format(cur_name))
                return nil, errno.EPERM, cur_name .. " is not in the wheel group"
            end
        end
        local sh_code, rec, rem = vfs.read_file(kernel_root_cred, "/bin/sh")
        if not sh_code then return nil, rec, rem end
        local r_u = users_mod.get_user(vfs, kernel_root_cred, "root")
        local r_cred = gate.new_cred({ uid = 0, euid = 0, gid = 0, egid = 0, cwd = cred.cwd })
        return sched.spawn({
            name = "sudo",
            code = sh_code,
            args = { "-c", tostring(cmd_line or "") },
            cred = r_cred,
            fds = p.fds.clone(),
            cwd = cred.cwd,
            env_vars = { USER = "root", HOME = r_u and r_u.home or "/root", SUDO_USER = cur_name },
            foreground = true,
        })
    end)

    router.register("auth_passwd", nil, function(cred, target_user, old_pass, new_pass)
        local p, ec, em = cur_proc(cred)
        if not p then return nil, ec, em end
        local cur_name = (p.env_vars and p.env_vars.USER) or (cred.uid == 0 and "root" or nil)
        target_user = target_user or cur_name
        if not target_user then return nil, errno.EINVAL, "missing username" end
        if cred.euid ~= 0 then
            if target_user ~= cur_name then
                return nil, errno.EPERM, "cannot change password for another user"
            end
            local u = users_mod.authenticate(vfs, kernel_root_cred, target_user, old_pass)
            if not u then return nil, errno.EACCES, "incorrect current password" end
        end
        return users_mod.set_password(vfs, kernel_root_cred, target_user, new_pass)
    end)

    router.register("auth_useradd", function(cred)
        if cred.euid ~= 0 then return false, errno.EPERM, "root required" end
        return true
    end, function(_, username, password)
        return users_mod.useradd(vfs, kernel_root_cred, username, password)
    end)

    router.register("svc_ctl", nil, function(cred, action, unit_name)
        local svc = ctx.systemd
        if not svc then return nil, errno.ENOSYS, "systemd not running" end
        if action == "list" then return svc.list() end
        if action == "status" then return svc.status(unit_name) end
        if cred.euid ~= 0 and not gate.has_cap(cred, gate.CAP_SYS_ADMIN) then
            return nil, errno.EPERM, "CAP_SYS_ADMIN or root required"
        end
        if action == "start" then return svc.start(unit_name) end
        if action == "stop" then return svc.stop(unit_name) end
        if action == "restart" then return svc.restart(unit_name) end
        if action == "enable" then return svc.enable(unit_name) end
        if action == "disable" then return svc.disable(unit_name) end
        if action == "daemon-reload" then return svc.reload() end
        return nil, errno.EINVAL, "unknown svc_ctl action: " .. tostring(action)
    end)

    router.register("journal_read", nil, function(_, unit_filter, limit)
        if not ctx.journal then return nil, errno.ENOSYS, "journald not active" end
        return ctx.journal.query(unit_filter, limit)
    end)

    router.register("sys_install_stage0", function(cred)
        if cred.euid ~= 0 and not gate.has_cap(cred, gate.CAP_SYS_ADMIN) then
            return false, errno.EPERM, "CAP_SYS_ADMIN or root required"
        end
        return true
    end, function(_, src_vfs_path)
        local p = type(src_vfs_path) == "string" and src_vfs_path or "/boot/stage0.lua"
        local code, ec, em = vfs.read_file(kernel_root_cred, p)
        if not code then return nil, ec or errno.ENOENT, em or "stage0 not found" end
        if not hal or not hal.fs or not hal.fs.open then
            return nil, errno.ENOSYS, "host fs unavailable"
        end
        local fh, fec, fem = hal.fs.open("/startup.lua", "w")
        if not fh then return nil, fec or errno.EIO, fem or "cannot write /startup.lua" end
        fh.write(code)
        fh.close()
        return true
    end)
end

return syscalls
