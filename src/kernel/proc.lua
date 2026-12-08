-- Luna OS / ERTH Ind.
-- Process Manager & Cooperative/Quantum Coroutine Scheduler
-- Prevents CC:Tweaked 7-second "Too long without yielding" aborts via periodic VM yields.

local fd_mod = require("src.kernel.fd")
local gate = require("src.security.gate")
local errno = require("src.core.errno")
local dmesg = require("src.core.dmesg")

local proc_mod = {}

proc_mod.SIGINT  = 2
proc_mod.SIGKILL = 9
proc_mod.SIGTERM = 15

function proc_mod.new_scheduler(hal, router, raw_env)
    raw_env = raw_env or _G
    local procs = {}
    local order = {}
    local next_pid = 1
    local current_proc = nil
    local foreground_pid = 1

    local running = true
    local sched = {}

    function sched.stop()
        running = false
    end

    local function clock_now()
        if hal and hal.os and hal.os.clock then
            local v = hal.os.clock()
            if type(v) == "number" then return v end
        end
        return os.clock()
    end

    function sched.current()
        return current_proc
    end

    function sched.set_foreground(pid)
        foreground_pid = pid
    end

    function sched.get_foreground()
        return foreground_pid
    end

    function sched.list()
        local out = {}
        for _, pid in ipairs(order) do
            local p = procs[pid]
            if p then
                out[#out + 1] = {
                    pid = p.pid,
                    ppid = p.ppid,
                    uid = p.cred.uid,
                    name = p.name,
                    state = p.state,
                    exit_code = p.exit_code,
                }
            end
        end
        return out
    end

    function sched.get(pid)
        return procs[pid]
    end

    local function finish_proc(p, code)
        if p.state == "zombie" then return end
        p.state = "zombie"
        p.exit_code = code or 0
        if p.fds then
            p.fds.close_all()
        end
        -- Wake any parent waiting on this pid
        for _, other in pairs(procs) do
            if other.state == "waiting" and other.wait_reason == "waitpid" and other.wait_arg == p.pid then
                other.state = "ready"
                other.wait_reason = nil
                other.resume_args = { p.exit_code }
            end
        end
        if foreground_pid == p.pid and p.ppid and procs[p.ppid] then
            foreground_pid = p.ppid
        end
    end

    function sched.spawn(opts)
        opts = opts or {}
        local pid = next_pid
        next_pid = next_pid + 1

        local parent = current_proc
        local ppid = opts.ppid or (parent and parent.pid) or 0
        local cred = opts.cred or gate.new_cred({
            pid = pid,
            ppid = ppid,
            uid = parent and parent.cred.uid or 0,
            euid = parent and parent.cred.euid or 0,
            gid = parent and parent.cred.gid or 0,
            egid = parent and parent.cred.egid or 0,
            cwd = opts.cwd or (parent and parent.cred.cwd) or "/",
            caps = parent and parent.cred.caps or nil,
        })
        cred.pid = pid
        cred.ppid = ppid

        local fds = opts.fds or (parent and parent.fds and parent.fds.clone()) or fd_mod.new_table()
        local env_vars = {}
        if parent and parent.env_vars then
            for k, v in pairs(parent.env_vars) do env_vars[k] = v end
        end
        if type(opts.env_vars) == "table" then
            for k, v in pairs(opts.env_vars) do env_vars[k] = v end
        end

        local proc_env = gate.create_process_env(cred, router.dispatch, raw_env)
        local entry_fn = opts.fn
        if type(opts.code) == "string" then
            local compiled, cerr = proc_env.loadstring(opts.code, "@" .. (opts.name or "proc"))
            if not compiled then
                fds.close_all()
                return nil, errno.ENOEXEC, cerr
            end
            entry_fn = compiled
        elseif type(entry_fn) == "function" then
            local sf = raw_env.setfenv or setfenv
            if sf and not opts.raw_kernel then
                sf(entry_fn, proc_env)
            end
        else
            fds.close_all()
            return nil, errno.EINVAL, "spawn requires fn or code"
        end

        local co = coroutine.create(function(...)
            local ok, res = pcall(entry_fn, ...)
            if not ok then
                dmesg.warn("proc", ("pid=%d (%s) fault: %s"):format(pid, tostring(opts.name), tostring(res)))
                return 1
            end
            return tonumber(res) or 0
        end)

        local p = {
            pid = pid,
            ppid = ppid,
            name = opts.name or ("proc" .. pid),
            cred = cred,
            fds = fds,
            env = proc_env,
            env_vars = env_vars,
            co = co,
            state = "ready",
            args = opts.args or {},
            started = false,
        }

        procs[pid] = p
        order[#order + 1] = pid
        if opts.foreground then
            foreground_pid = pid
        end
        return pid
    end

    function sched.kill(sender_cred, target_pid, sig)
        sig = sig or proc_mod.SIGTERM
        local target = procs[target_pid]
        if not target or target.state == "zombie" then
            return nil, errno.ESRCH, "no such process"
        end
        if target_pid == 1 and (sig == proc_mod.SIGKILL or sig == proc_mod.SIGTERM) then
            return nil, errno.EPERM, "cannot kill init (PID 1)"
        end
        if sender_cred.euid ~= 0
            and not gate.has_cap(sender_cred, gate.CAP_KILL)
            and sender_cred.uid ~= target.cred.uid then
            return nil, errno.EPERM, "permission denied"
        end

        if sig == proc_mod.SIGKILL or sig == proc_mod.SIGTERM or sig == proc_mod.SIGINT then
            finish_proc(target, 128 + sig)
            return true
        end
        return nil, errno.EINVAL, "unsupported signal"
    end

    function sched.reap(pid)
        local p = procs[pid]
        if not p then return nil, errno.ESRCH end
        if p.state ~= "zombie" then return nil, errno.EAGAIN end
        local code = p.exit_code
        procs[pid] = nil
        for i, v in ipairs(order) do
            if v == pid then table.remove(order, i) break end
        end
        return code
    end

    local function vm_yield_tick()
        if hal and hal.os and hal.os.queueEvent and hal.os.pullEvent then
            hal.os.queueEvent("luna_tick")
            local ev, p1, p2, p3 = hal.os.pullEvent()
            if ev and ev ~= "luna_tick" then
                return { ev, p1, p2, p3 }
            end
        elseif hal and hal.os and hal.os.sleep then
            hal.os.sleep(0.05)
        end
        return nil
    end

    -- Run scheduler loop until PID 1 exits or max_ticks reached (for tests).
    function sched.run(max_ticks)
        local ticks = 0
        local last_vm_yield = clock_now()
        local ctrl_held = false

        while running and procs[1] and procs[1].state ~= "zombie" do
            ticks = ticks + 1
            if max_ticks and ticks > max_ticks then break end

            local now = clock_now()
            local any_ran = false
            local waiting_for_event = false

            for _, pid in ipairs(order) do
                local p = procs[pid]
                if p and p.state == "waiting" then
                    if p.wait_reason == "sleep" and now >= (p.wait_arg or 0) then
                        p.state = "ready"
                        p.wait_reason = nil
                    elseif p.wait_reason == "pipe_read" or p.wait_reason == "pipe_write" then
                        p.state = "ready"
                        p.wait_reason = nil
                    elseif p.wait_reason == "event" then
                        waiting_for_event = true
                    end
                end

                if p and p.state == "ready" then
                    any_ran = true
                    p.state = "running"
                    current_proc = p

                    local ok, y1, y2
                    if not p.started then
                        p.started = true
                        local unpack_fn = table.unpack or unpack
                        ok, y1, y2 = coroutine.resume(p.co, unpack_fn(p.args))
                    elseif p.resume_args then
                        local unpack_fn = table.unpack or unpack
                        local ra = p.resume_args
                        p.resume_args = nil
                        ok, y1, y2 = coroutine.resume(p.co, unpack_fn(ra))
                    else
                        ok, y1, y2 = coroutine.resume(p.co)
                    end
                    current_proc = nil

                    if not ok then
                        finish_proc(p, 1)
                    elseif coroutine.status(p.co) == "dead" then
                        finish_proc(p, tonumber(y1) or 0)
                    else
                        p.state = "waiting"
                        p.wait_reason = y1
                        if y1 == "sleep" then
                            p.wait_arg = clock_now() + (tonumber(y2) or 0)
                        elseif y1 == "waitpid" then
                            local child = procs[y2]
                            if not child or child.state == "zombie" then
                                p.state = "ready"
                                p.wait_reason = nil
                                p.resume_args = { child and child.exit_code or 0 }
                            else
                                p.wait_arg = y2
                                if foreground_pid == p.pid then
                                    foreground_pid = y2
                                end
                            end
                        elseif y1 == "event" then
                            p.wait_arg = y2
                            waiting_for_event = true
                        elseif y1 == "yield" or y1 == "pipe_read" or y1 == "pipe_write" then
                            -- Cooperative yield: immediately ready next tick
                            p.state = "ready"
                            p.wait_reason = nil
                        else
                            -- CraftOS os.pullEvent(filter) yield inside host APIs (e.g. http.get)
                            p.wait_reason = "event"
                            p.wait_arg = y1
                            waiting_for_event = true
                        end
                    end
                end
            end

            -- Deliver host events or yield periodically to avoid 7-second Cobalt timeout
            local need_yield = (not any_ran and waiting_for_event) or ((clock_now() - last_vm_yield) >= 0.2) or (ticks % 64 == 0)
            if need_yield then
                local ev_pack
                if not any_ran and waiting_for_event and hal and hal.os and hal.os.pullEvent then
                    local ev, p1, p2, p3 = hal.os.pullEvent()
                    if ev then ev_pack = { ev, p1, p2, p3 } end
                else
                    ev_pack = vm_yield_tick()
                end
                last_vm_yield = clock_now()

                if ev_pack then
                    if ev_pack[1] == "key" and (ev_pack[2] == 29 or ev_pack[2] == 341 or ev_pack[2] == 345) then
                        ctrl_held = true
                    elseif ev_pack[1] == "key_up" and (ev_pack[2] == 29 or ev_pack[2] == 341 or ev_pack[2] == 345) then
                        ctrl_held = false
                    end
                    local fg = procs[foreground_pid]
                    if ctrl_held and ev_pack[1] == "key" and (ev_pack[2] == 67 or ev_pack[2] == 46) then
                        if fg and not (fg.state == "waiting" and fg.wait_reason == "event") and fg.pid > 2 then
                            sched.signal(fg.pid, "SIGINT", { euid = 0, pid = 0 })
                        end
                    end
                    local target = fg
                    if not (target and target.state == "waiting" and target.wait_reason == "event") then
                        for i = #order, 1, -1 do
                            local cand = procs[order[i]]
                            if cand and cand.state == "waiting" and cand.wait_reason == "event" then
                                target = cand
                                break
                            end
                        end
                    end
                    if target and target.state == "waiting" and target.wait_reason == "event" then
                        if not target.wait_arg or target.wait_arg == ev_pack[1] then
                            target.state = "ready"
                            target.wait_reason = nil
                            target.resume_args = ev_pack
                        end
                    end
                end
            end
        end
    end

    return sched
end

return proc_mod
