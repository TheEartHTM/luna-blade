-- End-to-End Integration Test: Boot Kernel -> RAID-0 + GPT + LunaFS -> Luna Shell (pipes & redirects)
-- Run with: luajit tests/test_shell.lua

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

test("Full kernel boot mounts RAID-0+GPT+LunaFS and runs interactive Shell with pipes", function()
    local host_files = {
        ["/mem/src/user/shell.lua"] = read_host("src/user/shell.lua"),
    }
    local bin_list = {
        "ls.lua", "cat.lua", "cp.lua", "mv.lua", "ln.lua", "rm.lua",
        "mkdir.lua", "touch.lua", "chmod.lua", "chown.lua", "grep.lua",
        "wc.lua", "head.lua", "tail.lua", "df.lua", "free.lua", "uptime.lua",
        "sleep.lua", "uname.lua", "hostname.lua", "ps.lua", "kill.lua",
        "dmesg.lua", "lsblk.lua", "power.lua", "curl.lua",
        "whoami.lua", "id.lua", "passwd.lua", "useradd.lua", "su.lua", "sudo.lua",
    }
    for _, fn in ipairs(bin_list) do
        host_files["/mem/src/user/bin/" .. fn] = read_host("src/user/bin/" .. fn)
    end

    local cmds = {
        "uname -a",
        "ls /",
        "lsblk",
        "echo alpha beta gamma | grep beta > /tmp/piped.txt",
        "cat /tmp/piped.txt",
        "cp /tmp/piped.txt /tmp/copied.txt",
        "mv /tmp/copied.txt /tmp/moved.txt",
        "ln -s /tmp/moved.txt /tmp/link.txt",
        "cat /tmp/link.txt",
        "echo glob: /tmp/*.txt",
        "echo -e 'l1\nl2\nl3' > /tmp/lines.txt",
        "head -n 1 /tmp/lines.txt",
        "tail -n 1 /tmp/lines.txt",
        "chmod +x /tmp/lines.txt",
        "df",
        "free",
        "uptime",
        "curl --help",
        "FOO=luna",
        "if [ -f /bin/sh ]; then echo ok_$FOO; else echo bad; fi",
        "for x in a b; do echo item=$x; done",
        "false || echo or_ok",
        "true && echo sub=$(echo yes)",
        "greet() { echo hi_$1; }; greet dev",
        "mkdir -p /root/mybin/sub",
        "echo '#!/bin/sh\necho custom_path_$1' > /root/mybin/hello",
        "export PATH=/root/mybin:/bin:/sbin",
        "which hello",
        "hello world",
        "ls -lah /root/mybin",
        "rm -rf /root/mybin",
        "hostname mybox",
        "uname -a",
        "cat /proc/meminfo",
        "cat /proc/1/status",
        "cat /sys/power/voltage",
        "cat < /etc/hostname",
        "ls /nonexistent 2> /tmp/err.txt",
        "cat /tmp/err.txt",
        "power",
    }

    -- Convert command strings into char + Enter key events for /dev/tty0
    local events = {}
    for _, cmd in ipairs(cmds) do
        for i = 1, #cmd do
            events[#events + 1] = { "char", cmd:sub(i, i) }
        end
        events[#events + 1] = { "key", 257 } -- Enter
    end
    -- Test Tab completion: "cat /tmp/pip" + Tab + Enter
    for _, ch in ipairs({ "c", "a", "t", " ", "/", "t", "m", "p", "/", "p", "i", "p" }) do
        events[#events + 1] = { "char", ch }
    end
    events[#events + 1] = { "key", 258 } -- Tab -> /tmp/piped.txt
    events[#events + 1] = { "key", 257 } -- Enter
    -- Test Left/Right line editing: "echo a_c" -> Left, Left, 'b' -> "echo ab_c"
    for _, ch in ipairs({ "e", "c", "h", "o", " ", "a", "_", "c" }) do
        events[#events + 1] = { "char", ch }
    end
    events[#events + 1] = { "key", 263 } -- Left
    events[#events + 1] = { "key", 263 } -- Left
    events[#events + 1] = { "char", "b" }
    events[#events + 1] = { "key", 257 } -- Enter
    -- Test Ctrl+C cancels line
    for _, ch in ipairs({ "e", "c", "h", "o", " ", "N", "O", "P", "E" }) do
        events[#events + 1] = { "char", ch }
    end
    events[#events + 1] = { "key", 29 } -- Ctrl down
    events[#events + 1] = { "key", 67 } -- C
    events[#events + 1] = { "key_up", 29 } -- Ctrl up
    for _, ch in ipairs({ "e", "x", "i", "t" }) do
        events[#events + 1] = { "char", ch }
    end
    events[#events + 1] = { "key", 257 } -- Enter

    table.insert(events, 1, { "key", 257 })
    table.insert(events, 1, { "paste", "echo pasted_ok" })

    local screen_buf = {}
    local cx, cy = 1, 1
    local t = 0

    local fake_env
    fake_env = {
        _VERSION = _VERSION,
        assert = assert, error = error, ipairs = ipairs, next = next, pairs = pairs,
        pcall = pcall, xpcall = xpcall, select = select, tonumber = tonumber,
        tostring = tostring, type = type, unpack = table.unpack or unpack,
        math = math, string = string, table = table, coroutine = coroutine,
        setmetatable = setmetatable, getmetatable = getmetatable,
        setfenv = setfenv, getfenv = getfenv,
        loadstring = loadstring or load, load = load,
        term = {
            isColor = function() return true end,
            getSize = function() return 51, 19 end,
            getCursorPos = function() return cx, cy end,
            setCursorPos = function(x, y) cx, cy = x, y end,
            setCursorBlink = function() end,
            setTextColor = function() end,
            setBackgroundColor = function() end,
            clear = function() screen_buf = {}; cx, cy = 1, 1 end,
            scroll = function() cy = 19 end,
            write = function(s)
                screen_buf[#screen_buf + 1] = tostring(s)
                cx = cx + #tostring(s)
            end,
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
        cee = {
            hasPower = function() return true end,
            getPowerVoltage = function() return 0 end,
            busInfo = function() return { volts = 24.0, load = 35, capacity = 500, headroom = 465 } end,
        },
        fs = {
            exists = function(p) return host_files[p] ~= nil end,
            makeDir = function() end,
            open = function(p, mode)
                if mode == "wb" or mode == "w" then
                    return {
                        write = function(s) host_files[p] = s end,
                        close = function() end,
                    }
                end
                if not host_files[p] then return nil, "Not found" end
                return {
                    readAll = function() return host_files[p] end,
                    close = function() end,
                }
            end,
        },
    }
    fake_env._G = fake_env

    local boot_info = {
        vendor = "ERTH Ind.",
        bios_version = "0.1",
        boot_dev = { id = 67, path = "mem" },
        cmdline = { root = "/dev/md0p1", rw = true, single = true },
        cmdline_raw = "root=/dev/md0p1 rw single",
        hw = {
            power = { ok = true, volts = 24.0, state = "ok" },
            storage = {
                { id = 67, path = "mem", capacity = 1000000, online = true },
                { id = 68, path = "mem2", capacity = 1000000, online = true },
                { id = 69, path = "mem3", capacity = 1000000, online = true },
                { id = 70, path = "mem4", capacity = 1000000, online = true },
            },
        },
        raw_env = fake_env,
    }

    assert_true(boot_kernel.start(boot_info, { max_ticks = 6000 }))

    local output = table.concat(screen_buf, "\n")
    assert_true(output:find("pasted_ok", 1, true) ~= nil, "tty paste event worked")
    assert_true(output:find("Luna luna-blade 0.1.0-luna", 1, true) ~= nil, "uname -a output present")
    assert_true(output:find("bin/", 1, true) ~= nil and output:find("etc/", 1, true) ~= nil, "ls / shows Luna root")
    assert_true(output:find("rom", 1, true) == nil, "rom is completely hidden")
    assert_true(output:find("md0", 1, true) ~= nil and output:find("raid0", 1, true) ~= nil, "lsblk shows RAID-0 md0")
    assert_true(output:find("boot0", 1, true) ~= nil and output:find("/boot", 1, true) ~= nil, "lsblk shows boot0 -> /boot")
    assert_true(output:find("alpha beta gamma", 1, true) ~= nil, "pipe + grep + redirect + cat worked")
    assert_true(output:find("ok_luna", 1, true) ~= nil, "vars + [ -f ] + if/then/fi worked")
    assert_true(output:find("item=a", 1, true) ~= nil and output:find("item=b", 1, true) ~= nil, "for/do/done loop worked")
    assert_true(output:find("or_ok", 1, true) ~= nil, "false || worked")
    assert_true(output:find("sub=yes", 1, true) ~= nil, "$(...) command substitution worked")
    assert_true(output:find("hi_dev", 1, true) ~= nil, "bash function worked")
    assert_true(output:find("/root/mybin/hello", 1, true) ~= nil, "which found script in custom PATH")
    assert_true(output:find("custom_path_world", 1, true) ~= nil, "executed custom script via PATH")
    assert_true(output:find("drwxr-xr-x", 1, true) ~= nil or output:find("sub/", 1, true) ~= nil, "ls -lah worked")
    assert_true(output:find("Luna mybox 0.1.0-luna", 1, true) ~= nil, "hostname + uname -a synced")
    assert_true(output:find("[root@mybox", 1, true) ~= nil, "shell prompt reflects /etc/hostname")
    assert_true(output:find("MemTotal:", 1, true) ~= nil and output:find("Pid:\t1", 1, true) ~= nil, "live procfs works")
    assert_true(output:find("24.0", 1, true) ~= nil, "live sysfs /sys/power/voltage works")
    assert_true(output:find("ls:", 1, true) ~= nil, "2> stderr redirect worked")
    assert_true(output:find("Voltage: 24.0V", 1, true) ~= nil, "power command reports 24.0V")
    assert_true(output:find("/tmp/moved.txt", 1, true) ~= nil and output:find("glob:", 1, true) ~= nil, "cp/mv/ln/globbing worked")
    assert_true(output:find("Filesystem", 1, true) ~= nil and output:find("Luna System Resources", 1, true) ~= nil, "df and free worked")
    assert_true(output:find("up ", 1, true) ~= nil, "uptime worked")
    assert_true(output:find("usage: curl", 1, true) ~= nil, "curl --help worked")
    assert_true(output:find("ab_c", 1, true) ~= nil, "Left/Right arrow line editing worked")
    assert_true(output:find("^C", 1, true) ~= nil and output:find("\nNOPE", 1, true) == nil, "Ctrl+C canceled partial line")
end)

print(("\nShell E2E Results: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
    os.exit(1)
end
