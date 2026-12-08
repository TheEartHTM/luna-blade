-- Luna OS / ERTH Ind.
-- systemd: PID 1 service manager, unit parser (/etc/systemd/system/*.service),
-- and per-service privilege isolation (User=, Group=, Capabilities=).

local errno = require("src.core.errno")
local gate = require("src.security.gate")

local systemd_mod = {}
systemd_mod.UNIT_DIR = "/etc/systemd/system"
systemd_mod.WANTS_DIR = "/etc/systemd/system/multi-user.target.wants"

function systemd_mod.parse_unit(text)
    local unit = {
        Unit = {},
        Service = { User = "root", Restart = "no", Type = "simple" },
        Install = {},
    }
    local cur = nil
    for raw in tostring(text or ""):gmatch("[^\r\n]+") do
        local line = raw:gsub("#.*$", ""):match("^%s*(.-)%s*$")
        if line ~= "" then
            local sec = line:match("^%[([%w_]+)%]$")
            if sec then
                cur = sec
                unit[cur] = unit[cur] or {}
            elseif cur then
                local k, v = line:match("^([%w_]+)%s*=%s*(.-)%s*$")
                if k then unit[cur][k] = v end
            end
        end
    end
    return unit
end

local function normalize_name(name)
    name = tostring(name or "")
    if name == "" then return nil end
    if not name:match("%.service$") then name = name .. ".service" end
    return name
end

local function parse_caps(str)
    local caps = {}
    if not str or str == "" then return caps end
    for tok in tostring(str):gmatch("[^%s,]+") do
        if tok == "all" then
            caps[gate.CAP_SYS_ADMIN] = true
            caps[gate.CAP_DAC_OVERRIDE] = true
            caps[gate.CAP_NET_ADMIN] = true
            caps[gate.CAP_KILL] = true
            caps[gate.CAP_SETUID] = true
        elseif gate[tok] then
            caps[gate[tok]] = true
        else
            caps[tok] = true
        end
    end
    return caps
end

function systemd_mod.new(deps)
    local vfs = deps.vfs
    local sched = deps.sched
    local users = deps.users
    local root_cred = deps.root_cred
    local tty = deps.tty
    local journal = deps.journal

    local mgr = {}
    local units = {} -- name -> { name, unit, state, sub, pid, last_code, enabled }

    local function mkdir_p(path)
        local cur = ""
        for seg in path:gmatch("[^/]+") do
            cur = cur .. "/" .. seg
            if not vfs.stat(root_cred, cur) then
                vfs.mkdir(root_cred, cur, 493)
            end
        end
    end

    function mgr.ensure_defaults(cmdline)
        mkdir_p(systemd_mod.UNIT_DIR)
        mkdir_p(systemd_mod.WANTS_DIR)

        local getty_path = systemd_mod.UNIT_DIR .. "/getty@tty0.service"
        if not vfs.stat(root_cred, getty_path) then
            local exec_bin = "/sbin/login"
            if cmdline and (cmdline.single or cmdline.nologin) then
                exec_bin = "/bin/sh"
            elseif not vfs.stat(root_cred, "/sbin/login") then
                exec_bin = "/bin/sh"
            end
            local body = table.concat({
                "[Unit]",
                "Description=Luna TTY0 Getty / Login Console",
                "",
                "[Service]",
                "Type=tty",
                "ExecStart=" .. exec_bin,
                "User=root",
                "Restart=" .. ((exec_bin == "/sbin/login") and "always" or "no"),
                "",
                "[Install]",
                "WantedBy=multi-user.target",
            }, "\n") .. "\n"
            vfs.write_file(root_cred, getty_path, body, { mode = 420 })
            vfs.write_file(root_cred, systemd_mod.WANTS_DIR .. "/getty@tty0.service", "enabled\n", { mode = 420 })
        elseif cmdline and (cmdline.single or cmdline.nologin) then
            -- In single-user rescue mode, temporarily override getty command in memory after reload
            mgr._rescue_single = true
        end

        local net_path = systemd_mod.UNIT_DIR .. "/network.service"
        if not vfs.stat(root_cred, net_path) then
            local body = table.concat({
                "[Unit]",
                "Description=Luna Network Bus Check",
                "",
                "[Service]",
                "Type=oneshot",
                "ExecStart=/bin/sh -c true",
                "User=root",
                "Capabilities=CAP_NET_ADMIN",
                "Restart=no",
                "",
                "[Install]",
                "WantedBy=multi-user.target",
            }, "\n") .. "\n"
            vfs.write_file(root_cred, net_path, body, { mode = 420 })
            vfs.write_file(root_cred, systemd_mod.WANTS_DIR .. "/network.service", "enabled\n", { mode = 420 })
        end
        mgr.reload()
    end

    function mgr.reload()
        local items = vfs.listdir(root_cred, systemd_mod.UNIT_DIR) or {}
        local next_units = {}
        for _, e in ipairs(items) do
            if e.name:match("%.service$") then
                local raw = vfs.read_file(root_cred, systemd_mod.UNIT_DIR .. "/" .. e.name)
                if raw then
                    local parsed = systemd_mod.parse_unit(raw)
                    local prev = units[e.name]
                    local en = vfs.stat(root_cred, systemd_mod.WANTS_DIR .. "/" .. e.name) ~= nil
                    next_units[e.name] = {
                        name = e.name,
                        unit = parsed,
                        state = prev and prev.state or "inactive",
                        sub = prev and prev.sub or "dead",
                        pid = prev and prev.pid or nil,
                        last_code = prev and prev.last_code or 0,
                        enabled = en,
                    }
                end
            end
        end
        units = next_units
        return true
    end

    local function build_service_cred(svc)
        local uname = svc.User or "root"
        local u = users and users.get_user(vfs, root_cred, uname)
        local uid = u and u.uid or (uname == "root" and 0 or 1000)
        local gid = u and u.gid or uid
        local caps = {}
        if svc.Capabilities and svc.Capabilities ~= "" then
            caps = parse_caps(svc.Capabilities)
        elseif uid == 0 then
            caps = parse_caps("all")
        end
        return gate.new_cred({
            uid = uid,
            euid = uid,
            gid = gid,
            egid = gid,
            groups = { gid },
            caps = caps,
            cwd = (u and u.home) or (uid == 0 and "/root" or "/"),
        })
    end

    local function parse_exec(exec_str)
        local parts = {}
        local i, n = 1, #exec_str
        while i <= n do
            while i <= n and exec_str:sub(i, i):match("%s") do i = i + 1 end
            if i > n then break end
            local q = exec_str:sub(i, i)
            if q == '"' or q == "'" then
                i = i + 1
                local s = i
                while i <= n and exec_str:sub(i, i) ~= q do i = i + 1 end
                parts[#parts + 1] = exec_str:sub(s, i - 1)
                i = i + 1
            else
                local s = i
                while i <= n and not exec_str:sub(i, i):match("%s") do i = i + 1 end
                parts[#parts + 1] = exec_str:sub(s, i - 1)
            end
        end
        return parts
    end

    function mgr.start(raw_name, visiting)
        visiting = visiting or {}
        local name = normalize_name(raw_name)
        if not name then return nil, errno.EINVAL, "invalid unit name" end
        if visiting[name] then return true end
        visiting[name] = true
        local entry = units[name]
        if not entry then
            mgr.reload()
            entry = units[name]
        end
        if not entry then return nil, errno.ENOENT, "Unit " .. name .. " not found" end
        if entry.state == "active" and entry.pid then
            local p = sched.get(entry.pid)
            if p and p.state ~= "zombie" then
                return true, entry
            end
        end

        -- Resolve Requires= and After= dependencies
        for _, field in ipairs({ "Requires", "After" }) do
            local deps_str = entry.unit.Unit and entry.unit.Unit[field]
            if deps_str and deps_str ~= "" then
                for dep_u in deps_str:gmatch("[^%s,]+") do
                    local dname = normalize_name(dep_u)
                    if dname and units[dname] and units[dname].state ~= "active" then
                        local dok, dec, dem = mgr.start(dname, visiting)
                        if not dok and field == "Requires" then
                            return nil, dec, dem
                        end
                    end
                end
            end
        end

        local svc = entry.unit.Service
        local exec_line = svc.ExecStart or ""
        if name == "getty@tty0.service" and mgr._rescue_single then
            exec_line = "/bin/sh"
        end
        local argv = parse_exec(exec_line)
        if #argv == 0 then return nil, errno.EINVAL, "missing ExecStart in " .. name end

        local bin_path = argv[1]
        local code, rec, rem = vfs.read_file(root_cred, bin_path)
        if not code then return nil, rec or errno.ENOENT, rem or ("cannot read " .. bin_path) end

        local args = {}
        for i = 2, #argv do args[#args + 1] = argv[i] end
        local svc_cred = build_service_cred(svc)

        local env_vars = {}
        if svc.Environment and svc.Environment ~= "" then
            for kv in svc.Environment:gmatch("%S+") do
                local ek, ev = kv:match("^([^=]+)=(.*)$")
                if ek then env_vars[ek] = ev end
            end
        end

        local spawn_opts = {
            name = name,
            code = code,
            args = args,
            cred = svc_cred,
            cwd = svc.WorkingDirectory or svc_cred.cwd,
            env_vars = env_vars,
        }
        local pid_ref = { pid = 0 }
        if svc.Type == "tty" and tty then
            local fd_mod = require("src.kernel.fd")
            local fds = fd_mod.new_table()
            fds.alloc(tty.as_fd_stdin(), 0)
            fds.alloc(tty.as_fd_stdout(), 1)
            fds.alloc(tty.as_fd_stdout(), 2)
            spawn_opts.fds = fds
            spawn_opts.foreground = true
            spawn_opts.cwd = svc.WorkingDirectory or "/root"
            spawn_opts.env_vars.USER = svc.User or "root"
            spawn_opts.env_vars.HOME = "/root"
            spawn_opts.env_vars.SHELL = "/bin/sh"
        elseif journal then
            local fd_mod = require("src.kernel.fd")
            local fds = fd_mod.new_table()
            fds.alloc({ kind = "dev_null", can_read = true, read = function() return "" end }, 0)
            fds.alloc(journal.as_fd_writer(name, "INFO", pid_ref), 1)
            fds.alloc(journal.as_fd_writer(name, "ERR", pid_ref), 2)
            spawn_opts.fds = fds
        end

        local pid, sec, sem = sched.spawn(spawn_opts)
        if not pid then return nil, sec, sem end
        pid_ref.pid = pid
        entry.pid = pid
        entry.state = "active"
        entry.sub = (svc.Type == "oneshot") and "exited" or "running"
        entry.manual_stop = false
        if journal then journal.append(name, "INFO", "Started " .. name .. " (pid " .. pid .. ")", pid) end
        return true, entry
    end

    function mgr.stop(raw_name)
        local name = normalize_name(raw_name)
        local entry = name and units[name]
        if not entry then return nil, errno.ENOENT, "Unit " .. tostring(raw_name) .. " not found" end
        entry.manual_stop = true
        local svc = entry.unit.Service
        if svc.ExecStop and svc.ExecStop ~= "" then
            local argv = parse_exec(svc.ExecStop)
            if #argv > 0 then
                local code = vfs.read_file(root_cred, argv[1])
                if code then
                    local args = {}
                    for i = 2, #argv do args[#args + 1] = argv[i] end
                    sched.spawn({ name = name .. ":stop", code = code, args = args, cred = build_service_cred(svc) })
                end
            end
        end
        if entry.pid then
            sched.signal(entry.pid, "SIGTERM", root_cred)
        end
        entry.state = "inactive"
        entry.sub = "dead"
        entry.pid = nil
        if journal then journal.append(name, "INFO", "Stopped " .. name, 0) end
        return true, entry
    end

    function mgr.restart(raw_name)
        mgr.stop(raw_name)
        return mgr.start(raw_name)
    end

    function mgr.enable(raw_name)
        local name = normalize_name(raw_name)
        local entry = name and units[name]
        if not entry then return nil, errno.ENOENT, "Unit " .. tostring(raw_name) .. " not found" end
        mkdir_p(systemd_mod.WANTS_DIR)
        vfs.write_file(root_cred, systemd_mod.WANTS_DIR .. "/" .. name, "enabled\n", { mode = 420 })
        entry.enabled = true
        return true, entry
    end

    function mgr.disable(raw_name)
        local name = normalize_name(raw_name)
        local entry = name and units[name]
        if not entry then return nil, errno.ENOENT, "Unit " .. tostring(raw_name) .. " not found" end
        vfs.unlink(root_cred, systemd_mod.WANTS_DIR .. "/" .. name)
        entry.enabled = false
        return true, entry
    end

    function mgr.list()
        mgr.poll()
        local out = {}
        for _, e in pairs(units) do
            out[#out + 1] = {
                name = e.name,
                load = "loaded",
                active = e.state,
                sub = e.sub,
                pid = e.pid,
                enabled = e.enabled,
                user = e.unit.Service.User or "root",
                caps = e.unit.Service.Capabilities or (e.unit.Service.User == "root" and "all" or "none"),
                exec = e.unit.Service.ExecStart or "",
                description = e.unit.Unit.Description or e.name,
            }
        end
        table.sort(out, function(a, b) return a.name < b.name end)
        return out
    end

    function mgr.status(raw_name)
        mgr.poll()
        local name = normalize_name(raw_name)
        local e = name and units[name]
        if not e then return nil, errno.ENOENT, "Unit " .. tostring(raw_name) .. " not found" end
        return {
            name = e.name,
            load = "loaded",
            active = e.state,
            sub = e.sub,
            pid = e.pid,
            enabled = e.enabled,
            user = e.unit.Service.User or "root",
            caps = e.unit.Service.Capabilities or (e.unit.Service.User == "root" and "all" or "none"),
            exec = e.unit.Service.ExecStart or "",
            restart = e.unit.Service.Restart or "no",
            description = e.unit.Unit.Description or e.name,
            last_code = e.last_code,
        }
    end

    function mgr.poll()
        for _, e in pairs(units) do
            if e.pid and e.state == "active" then
                local p = sched.get(e.pid)
                if not p or p.state == "zombie" then
                    local code = p and p.exit_code or 0
                    e.last_code = code
                    local restart = (e.name == "getty@tty0.service" and mgr._rescue_single) and "no" or (e.unit.Service.Restart or "no")
                    if not e.manual_stop and (restart == "always" or (restart == "on-failure" and code ~= 0)) then
                        e.pid = nil
                        e.state = "inactive"
                        mgr.start(e.name)
                    elseif e.unit.Service.Type == "oneshot" and code == 0 then
                        e.sub = "exited"
                        e.pid = nil
                    else
                        e.state = (code ~= 0) and "failed" or "inactive"
                        e.sub = (code ~= 0) and "failed" or "dead"
                        e.pid = nil
                    end
                end
            end
        end
    end

    function mgr.pid1_main()
        -- Start all enabled units on boot
        local list = {}
        for _, e in pairs(units) do
            if e.enabled then list[#list + 1] = e.name end
        end
        table.sort(list)
        for _, name in ipairs(list) do
            if name ~= "getty@tty0.service" then
                mgr.start(name)
            end
        end
        -- Start getty@tty0 last (or any interactive console)
        if units["getty@tty0.service"] and units["getty@tty0.service"].enabled then
            mgr.start("getty@tty0.service")
        end

        while true do
            mgr.poll()
            local g = units["getty@tty0.service"]
            local g_restart = (g and not mgr._rescue_single) and (g.unit.Service.Restart or "no") or "no"
            if g and not g.pid and g.state ~= "active" and g_restart == "no" then
                break
            end
            if g and g.pid then
                coroutine.yield("waitpid", g.pid)
            else
                coroutine.yield("yield")
            end
        end
        return 0
    end

    return mgr
end

return systemd_mod
