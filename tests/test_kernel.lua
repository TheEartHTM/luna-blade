-- Luna Kernel Test Suite (FD, Pipes, Process Scheduler, Signals, Syscalls)
-- Run with: luajit tests/test_kernel.lua

package.path = "./?.lua;./?/init.lua;" .. package.path

local mem_block = require("src.blk.mem_block")
local lunafs = require("src.fs.lunafs")
local vfs_mod = require("src.fs.vfs")
local devfs_mod = require("src.fs.devfs")
local gate = require("src.security.gate")
local safe_hal = require("src.hal.safe_hal")
local proc_mod = require("src.kernel.proc")
local fd_mod = require("src.kernel.fd")
local syscalls = require("src.kernel.syscalls")
local errno = require("src.core.errno")
local dmesg = require("src.core.dmesg")

local passed = 0
local failed = 0

local function assert_eq(actual, expected, msg)
    if actual ~= expected then
        error(("Assertion failed: %s (expected=%s, actual=%s)"):format(
            msg or "", tostring(expected), tostring(actual)
        ), 2)
    end
end

local function assert_true(cond, msg)
    if not cond then
        error("Assertion failed (expected true): " .. tostring(msg), 2)
    end
end

local function test(name, fn)
    dmesg.clear()
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("[PASS] " .. name)
    else
        failed = failed + 1
        print("[FAIL] " .. name .. "\n  " .. tostring(err))
    end
end

local function make_kernel_env()
    local t = 0
    local ev_q = {}
    local vm_yields = 0
    local fake_host = {
        _VERSION = _VERSION,
        assert = assert, error = error, ipairs = ipairs, next = next, pairs = pairs,
        pcall = pcall, xpcall = xpcall, select = select, tonumber = tonumber,
        tostring = tostring, type = type, unpack = table.unpack or unpack,
        math = math, string = string, table = table, coroutine = coroutine,
        os = {
            clock = function() return t end,
            sleep = function(dt) t = t + (dt or 0.05); vm_yields = vm_yields + 1 end,
            queueEvent = function(ev, ...) ev_q[#ev_q + 1] = { ev, ... } end,
            pullEvent = function()
                vm_yields = vm_yields + 1
                t = t + 0.05
                local e = table.remove(ev_q, 1)
                if e then return (table.unpack or unpack)(e) end
                return "luna_tick"
            end,
        },
    }

    local hal = safe_hal.init(fake_host, { wrap_handles = true })
    local router = gate.new_router()
    local sched = proc_mod.new_scheduler(hal, router, fake_host)

    local blk = mem_block.new_ram_disk("root", 512)
    assert(lunafs.mkfs(blk))
    local root_fs = assert(lunafs.mount(blk))
    local vfs = vfs_mod.new()
    assert(vfs.mount("/", root_fs))
    assert(vfs.mount("/dev", devfs_mod.new()))

    local root_cred = gate.new_cred({ pid = 1, uid = 0, gid = 0, cwd = "/" })
    assert(vfs.mkdir(root_cred, "/tmp", 511)) -- 0777

    syscalls.register_all(router, { vfs = vfs, sched = sched, hal = hal })

    return {
        hal = hal,
        router = router,
        sched = sched,
        vfs = vfs,
        root_cred = root_cred,
        get_vm_yields = function() return vm_yields end,
    }
end

-- 1. UNIX Pipe + dup2 between two isolated userspace processes
test("UNIX pipe transfers stream between producer and consumer processes", function()
    local k = make_kernel_env()

    local init_code = [[
        local u = sys.call("sys_uname")
        assert(u.sysname == "Luna" and u.vendor == "ERTH Ind.")

        local r_fd, w_fd = sys.call("pipe")
        assert(r_fd ~= nil and w_fd ~= nil)

        -- Producer writes to pipe via stdout (fd 1)
        local p_fds_w = w_fd
        local prod_pid = sys.call("proc_spawn", {
            name = "producer",
            code = [=[
                local fd = ...
                sys.call("fd_write", fd, "hello ")
                sys.call("proc_sleep", 0.25)
                sys.call("fd_write", fd, "from luna pipe!")
                sys.call("fd_close", fd)
                return 0
            ]=],
            args = { w_fd },
        })
        -- Close parent's write end so consumer receives EOF when producer exits
        sys.call("fd_close", w_fd)

        local cons_pid = sys.call("proc_spawn", {
            name = "consumer",
            code = [=[
                local fd = ...
                local chunks = {}
                while true do
                    local d = sys.call("fd_read", fd, 8)
                    if not d or d == "" then break end
                    chunks[#chunks + 1] = d
                end
                sys.call("fd_close", fd)
                local out_fd = sys.call("fd_open", "/tmp/pipe.txt", "w")
                sys.call("fd_write", out_fd, table.concat(chunks))
                sys.call("fd_close", out_fd)
                return 0
            ]=],
            args = { r_fd },
        })
        sys.call("fd_close", r_fd)

        local c1 = sys.call("proc_waitpid", prod_pid)
        local c2 = sys.call("proc_waitpid", cons_pid)
        assert(c1 == 0 and c2 == 0)
        return 0
    ]]

    local pid1 = assert(k.sched.spawn({
        name = "init",
        code = init_code,
        cred = k.root_cred,
    }))
    assert_eq(pid1, 1)

    k.sched.run(500)
    local content = assert(k.vfs.read_file(k.root_cred, "/tmp/pipe.txt"))
    assert_eq(content, "hello from luna pipe!", "pipe transferred full stream cleanly")
    assert_true(k.get_vm_yields() > 0, "scheduler periodically yielded to host VM")
end)

-- 2. Signal & PID 1 protection + unprivileged kill denied
test("Process signals enforce PID 1 protection and uid checks", function()
    local k = make_kernel_env()

    local init_code = [[
        local sleeper = sys.call("proc_spawn", {
            name = "sleeper",
            code = "while true do sys.call('proc_sleep', 0.1) end",
        })
        -- Unprivileged process cannot kill root sleeper or PID 1
        local unpriv = sys.call("proc_spawn", {
            name = "unpriv",
            cred = nil, -- inherits root if not overridden in kernel; test kernel-level cred below
            code = "return 0",
        })
        sys.call("proc_waitpid", unpriv)

        -- Killing PID 1 is forbidden even for root
        local k1, err1 = sys.call("proc_kill", 1, 9)
        assert(k1 == nil and err1 == 1) -- EPERM

        -- Root kills sleeper
        local k2 = sys.call("proc_kill", sleeper, 15) -- SIGTERM
        assert(k2 == true)
        local ec = sys.call("proc_waitpid", sleeper)
        assert(ec == 128 + 15)
        return 0
    ]]

    assert(k.sched.spawn({ name = "init", code = init_code, cred = k.root_cred }))

    -- Verify scheduler-level unprivileged kill denial while PID 1 is alive
    local user_cred = gate.new_cred({ pid = 99, uid = 1000, gid = 1000 })
    local _, ec = k.sched.kill(user_cred, 1, proc_mod.SIGKILL)
    assert_eq(ec, errno.EPERM, "unprivileged user cannot kill PID 1")

    k.sched.run(500)
end)

-- 3. fd_dup2 & isolated process cannot access host fs/cee
test("fd_dup2 redirects stdout to VFS file and sandbox hides CraftOS", function()
    local k = make_kernel_env()
    local init_code = [[
        local fd = sys.call("fd_open", "/tmp/redir.log", "w")
        local d = sys.call("fd_dup2", fd, 1)
        assert(d == 1)
        sys.call("fd_close", fd)
        sys.call("fd_write", 1, "redirected line")
        sys.call("fd_close", 1)
        assert(fs == nil and cee == nil and rom == nil)
        return 0
    ]]
    assert(k.sched.spawn({ name = "init", code = init_code, cred = k.root_cred }))
    k.sched.run(200)
    assert_eq(k.vfs.read_file(k.root_cred, "/tmp/redir.log"), "redirected line")
end)

print(("\nKernel Results: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
    os.exit(1)
end
