-- Users, SHA-256 Password Hashing, /etc/shadow, and Login Test Suite
-- Run with: luajit tests/test_users.lua

package.path = "./?.lua;./?/init.lua;" .. package.path

local sha256 = require("src.security.sha256")
local users = require("src.security.users")
local mem_block = require("src.blk.mem_block")
local lunafs = require("src.fs.lunafs")
local vfs_mod = require("src.fs.vfs")
local gate = require("src.security.gate")
local errno = require("src.core.errno")
local boot_kernel = require("src.kernel.boot_kernel")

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

-- 1. FIPS 180-4 SHA-256 standard vector & salted hashing
test("SHA-256 matches FIPS 180-4 test vector and verifies salted hashes", function()
    assert_eq(
        sha256.digest_hex("abc"),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        "SHA-256('abc')"
    )
    local h1 = sha256.hash_password("hunter2", "somesalt", 32)
    local h2 = sha256.hash_password("hunter2", "othersalt", 32)
    assert_true(h1 ~= h2, "different salts produce different hashes")
    assert_true(sha256.verify_password("hunter2", h1), "correct password verifies")
    assert_true(not sha256.verify_password("wrong", h1), "wrong password rejected")
end)

-- 2. /etc/shadow is 0600 root-only and useradd/passwd work
test("users DB protects /etc/shadow (0600) and supports useradd/passwd", function()
    local blk = mem_block.new_ram_disk("root", 512)
    assert(lunafs.mkfs(blk))
    local fs = assert(lunafs.mount(blk))
    local vfs = vfs_mod.new()
    assert(vfs.mount("/", fs))

    local root = gate.new_cred({ pid = 1, uid = 0, gid = 0, cwd = "/" })
    local earth = gate.new_cred({ pid = 2, uid = 1000, gid = 1000, cwd = "/" })

    assert(vfs.mkdir(root, "/etc", 493))
    assert(vfs.mkdir(root, "/home", 493))
    assert(vfs.mkdir(root, "/home/earth", 493))
    assert(users.ensure_defaults(vfs, root))

    -- Unprivileged user cannot read /etc/shadow
    local sh_data, sh_err = vfs.read_file(earth, "/etc/shadow")
    assert_eq(sh_data, nil)
    assert_eq(sh_err, errno.EACCES, "/etc/shadow denied to uid=1000")

    -- Create new user and verify login
    assert_true(users.useradd(vfs, root, "alice", "secret123"))
    assert_true(users.authenticate(vfs, root, "alice", "secret123") ~= nil)
    assert_eq(users.authenticate(vfs, root, "alice", "badpass"), nil)

    assert_true(users.set_password(vfs, root, "alice", "newpass456"))
    assert_eq(users.authenticate(vfs, root, "alice", "secret123"), nil)
    assert_true(users.authenticate(vfs, root, "alice", "newpass456") ~= nil)
end)

-- 3. End-to-End /sbin/login -> wrong pass -> earth login -> sudo -> shadow denied for earth
test("E2E /sbin/login authenticates earth, denies /etc/shadow, and allows wheel sudo", function()
    local function read_host(path)
        local fh = assert(io.open(path, "rb"))
        local d = fh:read("*a")
        fh:close()
        return d
    end

    local host_files = {
        ["/mem/src/user/shell.lua"] = read_host("src/user/shell.lua"),
        ["/mem/src/user/login.lua"] = read_host("src/user/login.lua"),
        ["/mem/src/user/bin/whoami.lua"] = read_host("src/user/bin/whoami.lua"),
        ["/mem/src/user/bin/cat.lua"] = read_host("src/user/bin/cat.lua"),
        ["/mem/src/user/bin/sudo.lua"] = read_host("src/user/bin/sudo.lua"),
        ["/mem/src/user/bin/id.lua"] = read_host("src/user/bin/id.lua"),
        ["/mem/src/user/bin/passwd.lua"] = read_host("src/user/bin/passwd.lua"),
        ["/mem/src/user/bin/useradd.lua"] = read_host("src/user/bin/useradd.lua"),
        ["/mem/src/user/bin/su.lua"] = read_host("src/user/bin/su.lua"),
    }

    local inputs = {
        "earth",
        "wrongpass",
        "earth",
        "earth",
        "whoami",
        "cat /etc/shadow",
        "sudo id",
        "earth",
        "exit",
    }

    local events = {}
    for _, line in ipairs(inputs) do
        for i = 1, #line do
            events[#events + 1] = { "char", line:sub(i, i) }
        end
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
        cmdline = { root = "ram0", rw = true },
        cmdline_raw = "root=ram0 rw",
        hw = { power = { ok = true, volts = 24.0 }, storage = { { id = 67, path = "mem", capacity = 1000000, online = true } } },
        raw_env = fake_env,
    }, { max_ticks = 10000 })

    local out = table.concat(screen_buf, "\n")
    assert_true(out:find("Login incorrect", 1, true) ~= nil, "bad password rejected")
    assert_true(out:find("[earth@luna-blade /home/earth]$", 1, true) ~= nil, "earth logged into home dir with $ prompt")
    assert_true(out:find("cat: /etc/shadow:", 1, true) ~= nil, "earth cannot read /etc/shadow")
    assert_true(out:find("uid=0(root)", 1, true) ~= nil, "sudo escalated to uid=0(root)")
end)

print(("\nUsers & Auth Results: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
    os.exit(1)
end
