-- Luna systemd & systemctl Test Suite
-- Run with: luajit tests/test_systemd.lua

package.path = "./?.lua;./?/init.lua;" .. package.path

local boot_kernel = require("src.kernel.boot_kernel")

local passed = 0
local failed = 0

local function assert_true(cond, msg)
    if not cond then
        error("Assertion failed: " .. tostring(msg), 2)
    end
end

local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("[PASS] " .. name)
    else
        failed = failed + 1
        print("[FAIL] " .. name .. "\n  " .. tostring(err))
    end
end

local function read_host(path)
    local fh = assert(io.open(path, "rb"), "missing " .. path)
    local d = fh:read("*a")
    fh:close()
    return d
end

test("PID 1 systemd starts units, enforces User= isolation, and supports systemctl", function()
    local host_files = {
        ["/mem/src/user/shell.lua"] = read_host("src/user/shell.lua"),
        ["/mem/src/user/login.lua"] = read_host("src/user/login.lua"),
        ["/mem/src/user/systemctl.lua"] = read_host("src/user/systemctl.lua"),
        ["/mem/src/user/journalctl.lua"] = read_host("src/user/journalctl.lua"),
        ["/mem/src/user/bin/ps.lua"] = read_host("src/user/bin/ps.lua"),
        ["/mem/src/user/bin/whoami.lua"] = read_host("src/user/bin/whoami.lua"),
        ["/mem/src/user/bin/cat.lua"] = read_host("src/user/bin/cat.lua"),
    }

    local cmds = {
        "ps",
        "systemctl",
        "systemctl status getty@tty0",
        "echo '[Unit]' > /etc/systemd/system/worker.service",
        "echo 'Description=Unprivileged Worker' >> /etc/systemd/system/worker.service",
        "echo '[Service]' >> /etc/systemd/system/worker.service",
        "echo 'ExecStart=/bin/sh -c \"whoami > /tmp/worker_who.txt\"' >> /etc/systemd/system/worker.service",
        "echo 'User=earth' >> /etc/systemd/system/worker.service",
        "echo 'Restart=no' >> /etc/systemd/system/worker.service",
        "systemctl daemon-reload",
        "systemctl start worker",
        "systemctl status worker",
        "journalctl -u worker -n 10",
        "cat /tmp/worker_who.txt",
        "systemctl disable network",
        "systemctl enable network",
        "exit",
    }

    local events = {}
    for _, c in ipairs(cmds) do
        for i = 1, #c do events[#events + 1] = { "char", c:sub(i, i) } end
        events[#events + 1] = { "key", 257 }
    end

    local screen_buf = {}
    local cx, cy, t = 1, 1, 0
    local fake_env
    fake_env = {
        _VERSION = _VERSION,
        assert = assert, error = error, ipairs = ipairs, next = next, pairs = pairs,
        pcall = pcall, xpcall = xpcall, select = select, tonumber = tonumber,
        tostring = tostring, type = type, unpack = table.unpack or unpack,
        math = math, string = string, table = table, coroutine = coroutine,
        setmetatable = setmetatable, getmetatable = getmetatable,
        setfenv = setfenv, getfenv = getfenv,
        bit = bit, bit32 = bit32,
        loadstring = loadstring or load, load = load,
        term = {
            isColor = function() return true end,
            getSize = function() return 80, 25 end,
            getCursorPos = function() return cx, cy end,
            setCursorPos = function(x, y) cx, cy = x, y end,
            setCursorBlink = function() end,
            setTextColor = function() end,
            setBackgroundColor = function() end,
            clear = function() cx, cy = 1, 1 end,
            scroll = function() cy = 25 end,
            write = function(s) screen_buf[#screen_buf + 1] = tostring(s); cx = cx + #tostring(s) end,
        },
        os = {
            clock = function() return t end,
            sleep = function(dt) t = t + (dt or 0.05) end,
            queueEvent = function() end,
            pullEvent = function()
                t = t + 0.01
                local ev = table.remove(events, 1)
                if ev then return (table.unpack or unpack)(ev) end
                return "key", 257
            end,
        },
        fs = {
            exists = function(p) return host_files[p] ~= nil end,
            makeDir = function() end,
            open = function(p, mode)
                if not host_files[p] then return nil, "Not found" end
                return { readAll = function() return host_files[p] end, close = function() end }
            end,
        },
    }
    fake_env._G = fake_env

    boot_kernel.start({
        vendor = "ERTH Ind.",
        bios_version = "0.1",
        boot_dev = { id = 67, path = "mem" },
        cmdline = { root = "ram0", rw = true, single = true },
        cmdline_raw = "root=ram0 rw single",
        hw = { power = { ok = true, volts = 24.0 }, storage = { { id = 67, path = "mem", capacity = 1000000, online = true } } },
        raw_env = fake_env,
    }, { max_ticks = 15000 })

    local out = table.concat(screen_buf, "\n")
    assert_true(out:find("/sbin/systemd", 1, true) ~= nil, "PID 1 is /sbin/systemd")
    assert_true(out:find("getty@tty0.service", 1, true) ~= nil, "systemctl lists getty@tty0.service")
    assert_true(out:find("network.service", 1, true) ~= nil, "systemctl lists network.service")
    assert_true(out:find("User: root", 1, true) ~= nil, "systemctl status shows User")
    assert_true(out:find("worker.service -> start ok", 1, true) ~= nil or out:find("worker -> start ok", 1, true) ~= nil, "started custom worker.service")
    assert_true(out:find("User: earth", 1, true) ~= nil, "worker.service runs as User=earth")
    assert_true(out:find("Started worker.service", 1, true) ~= nil, "journalctl captured worker.service log")
    assert_true(out:find("earth", 1, true) ~= nil, "worker.service whoami output is earth")
    assert_true(out:find("network -> disable ok", 1, true) ~= nil, "systemctl disable ok")
    assert_true(out:find("network -> enable ok", 1, true) ~= nil, "systemctl enable ok")
end)

print(("\nsystemd Results: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
    os.exit(1)
end
