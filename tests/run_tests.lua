-- Host test suite for Luna OS Stage 0 BIOS, Safe HAL, and Security Gate
-- Run with: luajit tests/run_tests.lua

package.path = "./?.lua;./?/init.lua;" .. package.path

local errno = require("src.core.errno")
local dmesg = require("src.core.dmesg")
local safe_hal = require("src.hal.safe_hal")
local gate = require("src.security.gate")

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

-- 1. Safe HAL exception interception and errno mapping
test("Safe HAL catches native CEE exceptions and maps to errno", function()
    local fake_env = {
        os = { clock = function() return 12.5 end },
        cee = {
            hasPower = function() return false end,
            getPowerVoltage = function() error("Not powered") end,
            setSignalVoltage = function() error("Data pin cannot be driven") end,
            getStorage = function() error("Unknown storage 99") end,
        },
        fs = {
            open = function() return nil, "Out of space" end,
        },
        term = {
            getSize = function() return 51, 19 end,
        },
    }

    local hal = safe_hal.init(fake_env, { wrap_handles = true })

    local ok_hp = hal.cee.hasPower()
    assert_eq(ok_hp, false, "hasPower returns false cleanly")

    local v, code, msg = hal.cee.getPowerVoltage()
    assert_eq(v, nil, "getPowerVoltage returns nil on fault")
    assert_eq(code, errno.EIO, "Not powered maps to EIO")
    assert_true(msg:find("Not powered", 1, true) ~= nil, "preserves message")

    local _, code2 = hal.cee.setSignalVoltage(1, 5.0)
    assert_eq(code2, errno.ENXIO, "Data pin maps to ENXIO")

    local _, code3 = hal.cee.getStorage(99)
    assert_eq(code3, errno.ENXIO, "Unknown storage maps to ENXIO")

    local fh, code4 = hal.fs.open("/mem/bigfile", "w")
    assert_eq(fh, nil, "fs.open nil return normalized")
    assert_eq(code4, errno.ENOSPC, "Out of space maps to ENOSPC")

    local w, h = hal.term.getSize()
    assert_eq(w, 51, "multi-return width preserved")
    assert_eq(h, 19, "multi-return height preserved")

    local logs = dmesg.read_all()
    assert_true(#logs >= 4, "dmesg recorded HAL errors")
end)

-- 2. Recursive handle wrapping on dynamic peripherals
test("Safe HAL recursively wraps returned monitor/peripheral handles", function()
    local detached = false
    local fake_env = {
        cee = {
            getMonitors = function()
                return {
                    getCount = function() return 1 end,
                    write = function(txt)
                        if detached then
                            error("this screen is no longer reachable")
                        end
                        return true
                    end,
                }
            end,
        },
        peripheral = {
            wrap = function(name)
                return {
                    getBusVoltage = function()
                        error("supply tripped")
                    end,
                }
            end,
        },
    }

    local hal = safe_hal.init(fake_env, { wrap_handles = true })
    local mon = hal.cee.getMonitors()
    assert_eq(mon.getCount(), 1, "monitor handle method works")
    assert_eq(mon.write("hello"), true, "monitor write works before detach")

    detached = true
    local res, code = mon.write("after detach")
    assert_eq(res, nil, "detached monitor write returns nil instead of crashing")
    assert_eq(code, errno.ENODEV, "no longer reachable maps to ENODEV")

    local psu = hal.peripheral.wrap("cee_power_supply_0")
    local pv, pcode = psu.getBusVoltage()
    assert_eq(pv, nil, "wrapped peripheral fault returns nil")
    assert_eq(pcode, errno.EIO, "supply tripped maps to EIO")
end)

-- 3. Fatal VM abort signals must NOT be swallowed by Safe HAL
test("Safe HAL propagates Terminated signal by default", function()
    local fake_env = {
        os = {
            pullEvent = function() error("Terminated") end,
        },
    }
    local hal = safe_hal.init(fake_env, { wrap_handles = true })
    local ok, err = pcall(hal.os.pullEvent)
    assert_eq(ok, false, "Terminated propagates")
    assert_true(tostring(err):find("Terminated", 1, true) ~= nil, "exact Terminated message")
end)

-- 4. Security Gate DAC, Capabilities, Path Sanitization, and Sandbox Isolation
test("Security Gate enforces capabilities, DAC, and hides CraftOS globals", function()
    local router = gate.new_router()

    router.register("pwr_trip", function(cred)
        if not gate.has_cap(cred, gate.CAP_POWER_CTRL) then
            return false, errno.EPERM, "CAP_POWER_CTRL required"
        end
        return true
    end, function()
        return true
    end)

    router.register("vfs_read_file", nil, function(cred, path)
        local norm, c = gate.normalize_path(path, cred.cwd)
        if not norm then return nil, c end
        -- Only Luna files exist; /rom, /cee, /mem0 are invisible
        if norm == "/etc/hostname" then
            return "luna-blade"
        end
        return nil, errno.ENOENT, "no such file"
    end)

    local user_cred = gate.new_cred({ pid = 42, uid = 1000, gid = 1000, cwd = "/home/earth" })
    local root_cred = gate.new_cred({ pid = 1, uid = 0, gid = 0, cwd = "/" })

    local r1, c1 = router.dispatch(user_cred, "pwr_trip")
    assert_eq(r1, nil, "unprivileged user denied pwr_trip")
    assert_eq(c1, errno.EPERM, "denied with EPERM")

    local r2 = router.dispatch(root_cred, "pwr_trip")
    assert_eq(r2, true, "root allowed pwr_trip")

    -- Check path traversal & hiding CraftOS
    local pnorm = gate.normalize_path("../../../../rom/bios.lua", "/home/earth")
    assert_eq(pnorm, "/rom/bios.lua", "normalized to VFS root")
    local fdata, fc = router.dispatch(user_cred, "vfs_read_file", "../../rom/bios.lua")
    assert_eq(fdata, nil, "CraftOS /rom/bios.lua is hidden in VFS")
    assert_eq(fc, errno.ENOENT, "returns ENOENT")

    -- Sandbox isolation test
    local raw_host = {
        _VERSION = _VERSION,
        assert = assert, error = error, ipairs = ipairs, next = next, pairs = pairs,
        pcall = pcall, xpcall = xpcall, select = select, tonumber = tonumber,
        tostring = tostring, type = type, unpack = unpack,
        math = math, string = string, table = table, coroutine = coroutine,
        fs = { list = function() return { "rom", "cee", "mem", "startup.lua" } end },
        cee = { listStorage = function() return {} end },
        rom = { secret = true },
    }
    local user_env = gate.create_process_env(user_cred, router.dispatch, raw_host)

    assert_eq(user_env.fs, nil, "native fs hidden")
    assert_eq(user_env.cee, nil, "native cee hidden")
    assert_eq(user_env.rom, nil, "native rom hidden")
    assert_eq(user_env.peripheral, nil, "native peripheral hidden")
    assert_eq(user_env.debug, nil, "debug hidden")

    -- loadstring inside sandbox cannot see host fs/cee or load bytecode
    local fn = user_env.loadstring([[
        return {
            has_fs = (fs ~= nil),
            has_cee = (cee ~= nil),
            has_rom = (rom ~= nil),
            pwr = { sys.call("pwr_trip") },
            host = sys.call("vfs_read_file", "/etc/hostname"),
        }
    ]])
    local out = fn()
    assert_eq(out.has_fs, false, "sandboxed chunk cannot see fs")
    assert_eq(out.has_cee, false, "sandboxed chunk cannot see cee")
    assert_eq(out.has_rom, false, "sandboxed chunk cannot see rom")
    assert_eq(out.pwr[1], nil, "sandboxed chunk blocked from pwr_trip")
    assert_eq(out.pwr[2], errno.EPERM, "sandboxed chunk gets EPERM")
    assert_eq(out.host, "luna-blade", "sandboxed chunk reads Luna VFS")

    local bc_fn, bc_err = user_env.loadstring("\27LuaQ...")
    assert_eq(bc_fn, nil, "binary bytecode loading rejected")
    assert_true(bc_err ~= nil, "bytecode error returned")

    -- Check DAC permission logic
    local dev_meta = { kind = "file", uid = 0, gid = 0, mode = 384 } -- 0600
    assert_eq(gate.check_dac(user_cred, dev_meta, gate.R_OK), false, "user cannot read 0600 root file")
    assert_eq(gate.check_dac(root_cred, dev_meta, gate.R_OK), true, "root can read 0600 file")
end)

-- 5. Stage 0 BIOS end-to-end simulation (minified build <= 4096 bytes!)
test("Minified Stage 0 BIOS runs POST, waits for spinning mem0, and boots Stage 1", function()
    local f = io.open("dist/blade/startup.lua", "rb")
    assert_true(f ~= nil, "dist/blade/startup.lua exists (run tools/build_bios.py)")
    local code = f:read("*a")
    f:close()
    assert_true(#code <= 3840, "startup.lua fits within 3840 bytes (actual=" .. #code .. ")")

    local t = 0
    local mem_polls = 0
    local vfs_files = {
        ["/mem/boot/grub/boot.lua"] = [[
            local boot_info = ...
            _G._TEST_STAGE1_RECEIVED = boot_info
        ]],
    }
    local events = {
        { "timer", 1 }, -- skip setup delay cleanly
    }

    local mock_env
    mock_env = {
        _VERSION = _VERSION,
        unpack = table.unpack or unpack,
        table = table, string = string, math = math, pairs = pairs, ipairs = ipairs,
        type = type, tostring = tostring, tonumber = tonumber, pcall = pcall, error = error,
        loadstring = function(code, name)
            local fn, err = (loadstring or load)(code, name)
            if fn and setfenv then setfenv(fn, mock_env) end
            return fn, err
        end,
        load = function(code, name)
            local fn, err = (loadstring or load)(code, name)
            if fn and setfenv then setfenv(fn, mock_env) end
            return fn, err
        end,
        print = function() end,
        write = function() end,
        read = function() return "" end,
        keys = { delete = 261, f2 = 291, up = 265, down = 264, enter = 257, q = 81, r = 82, s = 83 },
        term = {
            isColor = function() return true end,
            getSize = function() return 51, 19 end,
            getCursorPos = function() return 1, 5 end,
            write = function() end,
            setTextColor = function() end,
            setBackgroundColor = function() end,
            clear = function() end,
            setCursorPos = function() end,
        },
        os = {
            clock = function() return t end,
            sleep = function(dt) t = t + (dt or 0.05) end,
            startTimer = function() return 1 end,
            pullEvent = function()
                local ev = table.remove(events, 1)
                if ev then return (table.unpack or unpack)(ev) end
                return "key", 81
            end,
            shutdown = function() end,
        },
        peripheral = {
            getNames = function() return { "cee_power_supply_0" } end,
            getType = function() return "cee_power_supply" end,
        },
        cee = {
            setScreenButtonMode = function() end,
            hasPower = function() return true end,
            getPowerVoltage = function() return 24.0 end,
            getSupplyState = function() return "OK" end,
            busInfo = function() return { capacity = 500, load = 40, demand = 40, headroom = 460, volts = 24 } end,
            listHubs = function() return {} end,
            fabricPeers = function() return {} end,
            getSpeakers = function()
                return { playNote = function() error("speaker detached") end } -- test fault tolerance!
            end,
            listStorage = function()
                mem_polls = mem_polls + 1
                -- Simulate CEEMemoryModule spin-up: busy on 1st poll, online on 2nd
                if mem_polls == 1 then
                    return { { id = 7, kind = "module", bay = 1, online = false, busy = true, capacity = 1000000, used = 0, path = "" } }
                end
                return { { id = 7, kind = "module", bay = 1, online = true, busy = false, capacity = 1000000, used = 1024, path = "mem" } }
            end,
        },
        fs = {
            exists = function(p) return vfs_files[p] ~= nil end,
            open = function(p, mode)
                if mode == "w" then
                    return {
                        write = function(s) vfs_files[p] = (vfs_files[p] or "") .. s end,
                        close = function() end,
                    }
                end
                if not vfs_files[p] then return nil, "Not found" end
                return {
                    readAll = function() return vfs_files[p] end,
                    close = function() end,
                }
            end,
            list = function() return {} end,
        },
    }
    mock_env._G = mock_env

    local fn, lerr = (loadstring or load)(code, "@dist/blade/startup.lua")
    assert_true(fn ~= nil, "minified BIOS compiles: " .. tostring(lerr))
    if setfenv then setfenv(fn, mock_env) end
    fn()

    assert_true(mem_polls >= 2, "POST waited for busy memory module to come online")
    assert_true(mock_env._TEST_STAGE1_RECEIVED ~= nil, "Stage 1 received BOOT_INFO")
    assert_eq(mock_env._TEST_STAGE1_RECEIVED.vendor, "ERTH Ind.", "vendor matches")
    assert_eq(mock_env._TEST_STAGE1_RECEIVED.boot_dev.id, 7, "booted from mem storageId=7")
    assert_eq(mock_env._TEST_STAGE1_RECEIVED.hw.power.volts, 24.0, "power telemetry captured")
end)

-- 6. Stage 0 BIOS handles 0 memory modules and power failure gracefully without crashing
test("Minified Stage 0 BIOS handles 0 memory modules and unpowered state gracefully", function()
    local f = io.open("dist/blade/startup.lua", "rb")
    assert_true(f ~= nil, "dist/blade/startup.lua exists")
    local code = f:read("*a")
    f:close()

    local t = 100
    local shutdown_called = false
    local events = {
        { "timer", 1 },
        { "key", 81 }, -- 'Q' to shutdown
    }
    local mock_env = {
        _VERSION = _VERSION,
        table = table, string = string, math = math, pairs = pairs, ipairs = ipairs,
        type = type, tostring = tostring, tonumber = tonumber, pcall = pcall, error = error,
        loadstring = loadstring or load, load = load,
        print = function() end,
        write = function() end,
        read = function() return "" end,
        term = {
            isColor = function() return false end,
            clear = function() end,
            setCursorPos = function() end,
        },
        os = {
            clock = function() return t end,
            sleep = function(dt) t = t + (dt or 0.05) end,
            startTimer = function() return 1 end,
            pullEvent = function()
                local ev = table.remove(events, 1)
                if ev then return (table.unpack or unpack)(ev) end
                return "key", 81
            end,
            shutdown = function() shutdown_called = true end,
        },
        cee = {
            hasPower = function() return false end,
            getPowerVoltage = function() error("Not powered") end,
            getSupplyState = function() error("Supply tripped") end,
            listStorage = function() return {} end,
            getSpeakers = function() error("No speaker") end,
        },
        fs = {
            exists = function() return false end,
            open = function() return nil, "Not found" end,
        },
    }
    mock_env._G = mock_env

    local fn = (loadstring or load)(code, "@dist/blade/startup.lua")
    if setfenv then setfenv(fn, mock_env) end
    fn()

    assert_eq(shutdown_called, true, "BIOS halted cleanly and honored [Q] shutdown")
end)

-- 7. Full Stage 0 -> real src/boot/stage1.lua handoff (verifies krequire without CraftOS package/require)
test("Stage 0 boots real src/boot/stage1.lua with Safe HAL and Security Gate", function()
    local function read_host(path)
        local fh = assert(io.open(path, "rb"), "missing " .. path)
        local data = fh:read("*a")
        fh:close()
        return data
    end

    local vfs_files = {
        ["/mem/boot/grub/boot.lua"] = read_host("src/boot/stage1.lua"),
        ["/mem/boot/grub/grub.cfg"] = read_host("src/boot/grub.cfg"),
        ["/mem/src/boot/grub_cfg.lua"] = read_host("src/boot/grub_cfg.lua"),
        ["/mem/src/boot/grub_ui.lua"] = read_host("src/boot/grub_ui.lua"),
        ["/mem/src/core/dmesg.lua"] = read_host("src/core/dmesg.lua"),
        ["/mem/src/core/errno.lua"] = read_host("src/core/errno.lua"),
        ["/mem/src/hal/safe_hal.lua"] = read_host("src/hal/safe_hal.lua"),
        ["/mem/src/security/gate.lua"] = read_host("src/security/gate.lua"),
        ["/mem/src/security/sha256.lua"] = read_host("src/security/sha256.lua"),
        ["/mem/src/security/users.lua"] = read_host("src/security/users.lua"),
        ["/mem/src/blk/bin.lua"] = read_host("src/blk/bin.lua"),
        ["/mem/src/blk/mem_block.lua"] = read_host("src/blk/mem_block.lua"),
        ["/mem/src/blk/raid.lua"] = read_host("src/blk/raid.lua"),
        ["/mem/src/blk/gpt.lua"] = read_host("src/blk/gpt.lua"),
        ["/mem/src/fs/lunafs_format.lua"] = read_host("src/fs/lunafs_format.lua"),
        ["/mem/src/fs/lunafs.lua"] = read_host("src/fs/lunafs.lua"),
        ["/mem/src/fs/bootfs.lua"] = read_host("src/fs/bootfs.lua"),
        ["/mem/src/fs/vfs.lua"] = read_host("src/fs/vfs.lua"),
        ["/mem/src/fs/devfs.lua"] = read_host("src/fs/devfs.lua"),
        ["/mem/src/fs/procfs.lua"] = read_host("src/fs/procfs.lua"),
        ["/mem/src/fs/sysfs.lua"] = read_host("src/fs/sysfs.lua"),
        ["/mem/src/kernel/fd.lua"] = read_host("src/kernel/fd.lua"),
        ["/mem/src/kernel/pipe.lua"] = read_host("src/kernel/pipe.lua"),
        ["/mem/src/kernel/proc.lua"] = read_host("src/kernel/proc.lua"),
        ["/mem/src/kernel/tty.lua"] = read_host("src/kernel/tty.lua"),
        ["/mem/src/kernel/syscalls.lua"] = read_host("src/kernel/syscalls.lua"),
        ["/mem/src/kernel/journal.lua"] = read_host("src/kernel/journal.lua"),
        ["/mem/src/kernel/systemd.lua"] = read_host("src/kernel/systemd.lua"),
        ["/mem/src/kernel/boot_kernel.lua"] = read_host("src/kernel/boot_kernel.lua"),
        ["/mem/src/user/login.lua"] = read_host("src/user/login.lua"),
        ["/mem/src/user/shell.lua"] = read_host("src/user/shell.lua"),
        ["/mem/src/user/systemctl.lua"] = read_host("src/user/systemctl.lua"),
        ["/mem/src/user/journalctl.lua"] = read_host("src/user/journalctl.lua"),
    }

    local t = 0
    local events = {
        { "timer", 1 }, -- skip BIOS setup prompt
        { "key", 257 }, -- Enter in LunaGRUB menu
        { "char", "r" }, { "char", "o" }, { "char", "o" }, { "char", "t" }, { "key", 257 }, -- login: root
        { "char", "r" }, { "char", "o" }, { "char", "o" }, { "char", "t" }, { "key", 257 }, -- password: root
        { "char", "p" }, { "char", "o" }, { "char", "w" }, { "char", "e" }, { "char", "r" }, { "char", "o" }, { "char", "f" }, { "char", "f" }, { "key", 257 }, -- poweroff
    }
    local printed = {}
    local cx, cy = 1, 1
    local shutdown_called = false

    local mock_env
    mock_env = {
        _VERSION = _VERSION,
        unpack = table.unpack or unpack,
        table = table, string = string, math = math, pairs = pairs, ipairs = ipairs,
        type = type, tostring = tostring, tonumber = tonumber, pcall = pcall, xpcall = xpcall,
        error = error, select = select, assert = assert, next = next, coroutine = coroutine,
        setmetatable = setmetatable, getmetatable = getmetatable,
        setfenv = setfenv, getfenv = getfenv,
        bit = bit, bit32 = bit32,
        loadstring = function(code, name)
            local fn, err = (loadstring or load)(code, name)
            if fn and setfenv then setfenv(fn, mock_env) end
            return fn, err
        end,
        load = function(code, name)
            local fn, err = (loadstring or load)(code, name)
            if fn and setfenv then setfenv(fn, mock_env) end
            return fn, err
        end,
        print = function(...)
            local parts = {}
            for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
            printed[#printed + 1] = table.concat(parts, "\t")
        end,
        write = function(s) printed[#printed + 1] = tostring(s) end,
        read = function() return "" end,
        term = {
            isColor = function() return true end,
            getSize = function() return 51, 19 end,
            getCursorPos = function() return cx, cy end,
            write = function(s) printed[#printed + 1] = tostring(s); cx = cx + #tostring(s) end,
            setTextColor = function() end,
            setBackgroundColor = function() end,
            setCursorBlink = function() end,
            clear = function() cx, cy = 1, 1 end,
            scroll = function() cy = 19 end,
            setCursorPos = function(x, y) cx, cy = x, y end,
        },
        os = {
            clock = function() return t end,
            sleep = function(dt) t = t + (dt or 0.05) end,
            queueEvent = function() end,
            startTimer = function() return 1 end,
            pullEvent = function()
                local ev = table.remove(events, 1)
                if ev then return (table.unpack or unpack)(ev) end
                return "key", 257
            end,
            shutdown = function() shutdown_called = true end,
        },
        cee = {
            hasPower = function() return true end,
            getPowerVoltage = function() return 24.0 end,
            getSupplyState = function() return "OK" end,
            listStorage = function()
                return { { id = 67, kind = "module", bay = 0, online = true, busy = false, capacity = 1000000, used = 0, path = "mem" } }
            end,
            getSpeakers = function() return nil end,
        },
        fs = {
            exists = function(p) return vfs_files[p] ~= nil end,
            makeDir = function() end,
            open = function(p, mode)
                if mode == "w" or mode == "wb" then
                    return {
                        write = function(s) vfs_files[p] = (vfs_files[p] or "") .. s end,
                        close = function() end,
                    }
                end
                if not vfs_files[p] then return nil, "Not found" end
                return {
                    readAll = function() return vfs_files[p] end,
                    close = function() end,
                }
            end,
        },
    }
    mock_env._G = mock_env

    local bios_code = read_host("dist/blade/startup.lua")
    local fn, lerr = (loadstring or load)(bios_code, "@dist/blade/startup.lua")
    assert_true(fn ~= nil, "BIOS compiles: " .. tostring(lerr))
    if setfenv then setfenv(fn, mock_env) end
    fn()

    local joined = table.concat(printed, "\n")
    assert_true(joined:find("Booting Luna OS", 1, true) ~= nil, "GRUB selected entry printed; got:\n" .. joined)
    assert_true(joined:find("Reached target Multi-User System.", 1, true) ~= nil, "Kernel reached multi-user target")
    assert_true(joined:find("Luna Shell (ERTH Ind.)", 1, true) ~= nil, "Shell prompt started")
end)

print(("\nResults: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
    os.exit(1)
end
