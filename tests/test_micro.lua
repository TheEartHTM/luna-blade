-- micro Text Editor Test Suite
-- Run with: luajit tests/test_micro.lua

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
    local fh = assert(io.open(path, "rb"))
    local d = fh:read("*a")
    fh:close()
    return d
end

test("micro creates, edits, saves (^S), warns on unsaved (^Q), and writes to VFS", function()
    local host_files = {
        ["/mem/src/user/shell.lua"] = read_host("src/user/shell.lua"),
        ["/mem/src/user/login.lua"] = read_host("src/user/login.lua"),
        ["/mem/src/user/micro.lua"] = read_host("src/user/micro.lua"),
    }

    local events = {}
    local function type_str(s)
        for i = 1, #s do events[#events + 1] = { "char", s:sub(i, i) } end
    end
    local function press_key(k) events[#events + 1] = { "key", k } end
    local function release_key(k) events[#events + 1] = { "key_up", k } end

    -- 1. Launch micro /tmp/hello.txt
    type_str("micro /tmp/hello.txt") press_key(257)
    -- 2. Type two lines with Enter
    type_str("hello luna") press_key(257)
    type_str("erth ind")
    -- 3. Try Ctrl+Q once (should warn, NOT exit)
    press_key(341) press_key(81) release_key(341)
    -- 4. Save with Ctrl+S
    press_key(341) press_key(83) release_key(341)
    -- 5. Quit with Ctrl+Q
    press_key(341) press_key(81) release_key(341)
    -- 6. Verify file via cat and exit shell
    type_str("cat /tmp/hello.txt") press_key(257)
    type_str("exit") press_key(257)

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
        loadstring = loadstring or load, load = load,
        term = {
            isColor = function() return true end,
            getSize = function() return 51, 19 end,
            getCursorPos = function() return cx, cy end,
            setCursorPos = function(x, y) cx, cy = x, y end,
            setCursorBlink = function() end,
            setTextColor = function() end,
            setBackgroundColor = function() end,
            clear = function() cx, cy = 1, 1 end,
            scroll = function() cy = 19 end,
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
                if mode == "wb" or mode == "w" then
                    return { write = function(s) host_files[p] = s end, close = function() end }
                end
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
    }, { max_ticks = 6000 })

    local out = table.concat(screen_buf, "\n")
    assert_true(out:find("Unsaved! Press ^Q again", 1, true) ~= nil, "warned on first ^Q with unsaved changes")
    assert_true(out:find("Saved /tmp/hello.txt", 1, true) ~= nil, "saved file on ^S")
    assert_true(out:find("hello luna", 1, true) ~= nil and out:find("erth ind", 1, true) ~= nil, "cat read back saved lines")
end)

print(("\nmicro Results: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
    os.exit(1)
end
