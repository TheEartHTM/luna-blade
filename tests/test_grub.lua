-- LunaGRUB Test Suite
-- Run with: luajit tests/test_grub.lua

package.path = "./?.lua;./?/init.lua;" .. package.path

local grub_cfg = require("src.boot.grub_cfg")
local grub_ui = require("src.boot.grub_ui")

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

test("grub_cfg parses timeout, default, menuentries, and cmdline", function()
    local fh = assert(io.open("src/boot/grub.cfg", "rb"))
    local text = fh:read("*a")
    fh:close()

    local cfg = grub_cfg.parse(text)
    assert_eq(cfg.timeout, 3)
    assert_eq(cfg.default, 0)
    assert_eq(#cfg.entries, 3)
    assert_eq(cfg.entries[1].title, "Luna OS (Normal)")
    assert_eq(cfg.entries[3].title, "Luna OS Rescue (RAM Root / Single-User)")

    local opts, raw = grub_cfg.parse_cmdline(cfg.entries[2].cmdline)
    assert_eq(opts.root, "/dev/md0p1")
    assert_eq(opts.rw, true)
    assert_eq(opts.loglevel, "debug")
    assert_eq(opts.init, "/sbin/init")
    assert_true(#raw > 0)
end)

test("grub_ui supports Down+Enter selection and 'e' cmdline editor", function()
    local cfg = grub_cfg.parse([[
set timeout=5
set default=0
menuentry "First" {
    linux /boot/k.lua root=/dev/md0p1 rw
}
menuentry "Second" {
    linux /boot/k.lua root=ram0 single
}
]])

    local events = {
        { "key", 264 }, -- Down -> Second
        { "key", 69 },  -- 'e' -> edit cmdline
        { "key", 257 }, -- Enter -> boot Second
    }

    local mock_env = {
        print = function() end,
        write = function() end,
        read = function() return "root=ram0 single debug=1" end,
        term = {
            isColor = function() return true end,
            getSize = function() return 51, 19 end,
            clear = function() end,
            setCursorPos = function() end,
            setTextColor = function() end,
            setBackgroundColor = function() end,
            write = function() end,
        },
        os = {
            startTimer = function() return 1 end,
            pullEvent = function()
                local ev = table.remove(events, 1)
                if ev then return (table.unpack or unpack)(ev) end
                return "key", 257
            end,
        },
    }

    local sel = grub_ui.select(mock_env, cfg, "/mem")
    assert_eq(sel.title, "Second")
    assert_eq(sel.cmdline, "root=ram0 single debug=1")
end)

test("grub_cfg supports chainloader and os-prober discovers external OSes", function()
    local cfg = grub_cfg.parse([[
menuentry "Luna OS" {
    linux /src/kernel/boot_kernel.lua root=/dev/md0p1 rw
}
menuentry "CraftOS" {
    chainloader /rom/programs/shell.lua
}
menuentry "AlreadyConfigured" {
    chainloader /mem4/boot.lua
}
]])
    assert_eq(cfg.entries[2].chainloader, "/rom/programs/shell.lua")
    assert_eq(cfg.entries[2].kernel, nil)

    local mock_files = {
        ["/startup.lua"] = "-- Stage 0 BIOS on computer root",
        ["/cee/computer.lua"] = "-- CEE internal file, must be ignored",
        ["/mem2/boot/grub/grub.cfg"] = [[
menuentry "CustomBSD" {
    linux /bsd_kernel.lua verbose=1
}
]],
        ["/mem2/bsd_kernel.lua"] = "return 'bsd_ok'",
        ["/mem3/os/startup.lua"] = "print('MEM3_LVL2')",
        ["/mem4/boot.lua"] = "print('ALREADY_IN_CFG')",
    }
    local mock_dirs = {
        ["/"] = { "mem", "mem2", "mem3", "mem4", "cee", "rom", "startup.lua" },
        ["/mem"] = {},
        ["/mem2"] = { "boot", "bsd_kernel.lua" },
        ["/mem3"] = { "os", "blk_0" },
        ["/mem3/os"] = { "startup.lua" },
        ["/mem4"] = { "boot.lua" },
        ["/cee"] = { "computer.lua" },
        ["/rom"] = {},
    }
    local mock_fs = {
        list = function(p) return mock_dirs[p] end,
        isDir = function(p) return mock_dirs[p] ~= nil end,
        exists = function(p) return mock_files[p] ~= nil end,
        open = function(p)
            if not mock_files[p] then return nil, "not found" end
            return { readAll = function() return mock_files[p] end, close = function() end }
        end,
    }

    grub_cfg.probe(mock_fs, "/mem", cfg.entries)
    assert_eq(#cfg.entries, 5)
    assert_eq(cfg.entries[4].title, "CustomBSD")
    assert_eq(cfg.entries[4].kernel, "/mem2/bsd_kernel.lua")
    assert_eq(cfg.entries[5].title, "External OS (/mem3/os/startup.lua)")
    assert_eq(cfg.entries[5].chainloader, "/mem3/os/startup.lua")
end)

test("stage1 chainloads external OS without drawing ERTH Ind. banner", function()
    local printed = {}
    local function read_host(p)
        local fh = assert(io.open(p, "rb"))
        local d = fh:read("*a")
        fh:close()
        return d
    end
    local files = {
        ["/mem/src/boot/grub_cfg.lua"] = read_host("src/boot/grub_cfg.lua"),
        ["/mem/src/boot/grub_ui.lua"] = read_host("src/boot/grub_ui.lua"),
        ["/mem/boot/grub/grub.cfg"] = [[
set timeout=0
set default=0
menuentry "OtherOS" {
    chainloader /disk/startup.lua
}
]],
        ["/disk/startup.lua"] = "print('CHAINLOAD_OK')",
    }
    local fake_env
    fake_env = {
        _VERSION = _VERSION,
        assert = assert, error = error, ipairs = ipairs, pairs = pairs, pcall = pcall,
        tostring = tostring, tonumber = tonumber, type = type,
        table = table, string = string, math = math,
        loadstring = loadstring or load, load = load,
        setfenv = setfenv, getfenv = getfenv,
        print = function(...) printed[#printed + 1] = tostring((...)) end,
        write = function(s) printed[#printed + 1] = tostring(s) end,
        term = {
            isColor = function() return true end,
            getSize = function() return 51, 19 end,
            clear = function() printed = {} end,
            setCursorPos = function() end,
            setTextColor = function() end,
            setBackgroundColor = function() end,
            write = function(s) printed[#printed + 1] = tostring(s) end,
        },
        os = {
            sleep = function() end,
            startTimer = function() return 1 end,
            pullEvent = function() return "key", 257 end,
        },
        fs = {
            list = function() return {} end,
            isDir = function() return false end,
            exists = function(p) return files[p] ~= nil end,
            open = function(p)
                if not files[p] then return nil, "not found" end
                return { readAll = function() return files[p] end, close = function() end }
            end,
        },
    }
    fake_env._G = fake_env

    local st1 = assert((loadstring or load)(read_host("src/boot/stage1.lua"), "@stage1.lua"))
    st1({
        boot_dev = { id = 67, path = "mem" },
        skip_grub = true,
        raw_env = fake_env,
        hw = { storage = {}, power = { volts = 24.0 } },
    })

    local out = table.concat(printed, "\n")
    assert_true(out:find("CHAINLOAD_OK", 1, true) ~= nil, "external OS ran")
    assert_true(out:find("ERTH", 1, true) == nil, "ERTH Ind. banner not shown for external OS")
end)

print(("\nGRUB Results: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
    os.exit(1)
end
