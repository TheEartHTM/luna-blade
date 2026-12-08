-- dust Package Manager & Local Repo (-L) Test Suite
-- Run with: luajit tests/test_dust.lua

package.path = "./?.lua;./?/init.lua;" .. package.path

local boot_kernel = require("src.kernel.boot_kernel")
local alpm = require("src.pkg.alpm")
local archive = require("src.pkg.archive")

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

test("dust -L -Sy, -Ss, -S (with SHA-256 & deps), -Ql, -Qo, run installed pkg, -R", function()
    -- Load real built repo artifacts from repo_dist/core/ and repo_dist/extra/
    local repo_files = {
        ["http://127.0.0.1:8787/core/core.db"] = read_host("repo_dist/core/core.db"),
        ["http://127.0.0.1:8787/core/core.files"] = read_host("repo_dist/core/core.files"),
        ["http://127.0.0.1:8787/core/luna-bios-1.0-1.dust.pkg"] = read_host("repo_dist/core/luna-bios-1.0-1.dust.pkg"),
        ["http://127.0.0.1:8787/core/luna-grub-1.0-1.dust.pkg"] = read_host("repo_dist/core/luna-grub-1.0-1.dust.pkg"),
        ["http://127.0.0.1:8787/core/luna-kernel-1.0-4.dust.pkg"] = read_host("repo_dist/core/luna-kernel-1.0-4.dust.pkg"),
        ["http://127.0.0.1:8787/core/luna-bash-1.0-1.dust.pkg"] = read_host("repo_dist/core/luna-bash-1.0-1.dust.pkg"),
        ["http://127.0.0.1:8787/core/luna-coreutils-1.0-1.dust.pkg"] = read_host("repo_dist/core/luna-coreutils-1.0-1.dust.pkg"),
        ["http://127.0.0.1:8787/core/luna-shadow-1.0-1.dust.pkg"] = read_host("repo_dist/core/luna-shadow-1.0-1.dust.pkg"),
        ["http://127.0.0.1:8787/core/luna-systemd-1.0-1.dust.pkg"] = read_host("repo_dist/core/luna-systemd-1.0-1.dust.pkg"),
        ["http://127.0.0.1:8787/core/luna-micro-1.0-1.dust.pkg"] = read_host("repo_dist/core/luna-micro-1.0-1.dust.pkg"),
        ["http://127.0.0.1:8787/core/dust-1.0-1.dust.pkg"] = read_host("repo_dist/core/dust-1.0-1.dust.pkg"),
        ["http://127.0.0.1:8787/core/lunainstall-1.0-1.dust.pkg"] = read_host("repo_dist/core/lunainstall-1.0-1.dust.pkg"),
        ["http://127.0.0.1:8787/core/luna-base-1.0-4.dust.pkg"] = read_host("repo_dist/core/luna-base-1.0-4.dust.pkg"),
        ["http://127.0.0.1:8787/extra/extra.db"] = read_host("repo_dist/extra/extra.db"),
        ["http://127.0.0.1:8787/extra/extra.files"] = read_host("repo_dist/extra/extra.files"),
        ["http://127.0.0.1:8787/extra/luna-tests-1.0-1.dust.pkg"] = read_host("repo_dist/extra/luna-tests-1.0-1.dust.pkg"),
    }

    local host_files = {
        ["/mem/src/user/shell.lua"] = read_host("src/user/shell.lua"),
        ["/mem/src/user/login.lua"] = read_host("src/user/login.lua"),
        ["/mem/src/user/micro.lua"] = read_host("src/user/micro.lua"),
        ["/mem/src/user/dust.lua"] = read_host("src/user/dust.lua"),
        ["/mem/src/user/bin/ls.lua"] = read_host("src/user/bin/ls.lua"),
        ["/mem/src/user/bin/curl.lua"] = read_host("src/user/bin/curl.lua"),
        ["/mem/src/core/errno.lua"] = read_host("src/core/errno.lua"),
        ["/mem/src/blk/bin.lua"] = read_host("src/blk/bin.lua"),
        ["/mem/src/security/sha256.lua"] = read_host("src/security/sha256.lua"),
        ["/mem/src/pkg/desc.lua"] = read_host("src/pkg/desc.lua"),
        ["/mem/src/pkg/archive.lua"] = read_host("src/pkg/archive.lua"),
        ["/mem/src/pkg/alpm.lua"] = read_host("src/pkg/alpm.lua"),
    }

    local host_dirs = { ["/mem"] = true, ["/mem/boot"] = true }
    local function ensure_dir(p)
        local cur = ""
        for seg in tostring(p):gmatch("[^/]+") do
            cur = cur .. "/" .. seg
            host_dirs[cur] = true
        end
    end
    for p in pairs(host_files) do
        local d = p:match("^(.*)/[^/]+$")
        if d then ensure_dir(d) end
    end

    local cmds = {
        "dust -L -Sy",
        "dust -L -Fy",
        "dust -F ls.lua",
        "dust -Si luna-base",
        "dust -Ss luna-tests",
        "dust -L -S luna-tests",
        "y", -- interactive [Y/n] confirm!
        "dust -L -Scc --noconfirm",
        "dust -L -S --noconfirm luna-kernel",
        "dust -Qi luna-tests",
        "dust -Q",
        "dust -Qo /usr/share/luna-tests/test_grub.lua",
        "dust -Qo /boot/kernel/src/kernel/boot_kernel.lua",
        "which dust",
        "which ls",
        "curl -I http://127.0.0.1:8787/core/core.db",
        "curl -s -o /tmp/dl_extra.db http://127.0.0.1:8787/extra/extra.db",
        "curl -f -s http://127.0.0.1:8787/missing || echo curl_fail_ok",
        "mkdir /tmp",
        "echo 'echo hi_sh_$1' > /tmp/hi.sh",
        "/tmp/hi.sh world",
        "dust -L -Scc --noconfirm",
        "dust -R --noconfirm luna-tests",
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
            queueEvent = function(ev, p1, p2, p3) table.insert(events, 1, { ev, p1, p2, p3 }) end,
            pullEvent = function()
                t = t + 0.01
                local ev = table.remove(events, 1)
                if ev then return (table.unpack or unpack)(ev) end
                return "key", 257
            end,
        },
        http = {
            get = function(url)
                -- Simulate real CraftOS http.get yielding for "http_success" / "http_failure"
                local blob = repo_files[url]
                table.insert(events, 1, blob and { "http_success", url } or { "http_failure", url, "404 Not Found" })
                local ev, got_url = coroutine.yield()
                if ev ~= "http_success" or got_url ~= url or not blob then
                    return nil, "404 Not Found"
                end
                return {
                    readAll = function() return blob end,
                    close = function() end,
                }
            end,
        },
        fs = {
            exists = function(p) return host_files[p] ~= nil or host_dirs[p] ~= nil end,
            isDir = function(p) return host_dirs[p] == true end,
            list = function(p)
                local prefix = p:gsub("/$", "") .. "/"
                local seen, out = {}, {}
                for k in pairs(host_files) do
                    if k:sub(1, #prefix) == prefix then
                        local name = k:sub(#prefix + 1):match("^([^/]+)")
                        if name and not seen[name] then seen[name] = true; out[#out + 1] = name end
                    end
                end
                for k in pairs(host_dirs) do
                    if k:sub(1, #prefix) == prefix then
                        local name = k:sub(#prefix + 1):match("^([^/]+)")
                        if name and not seen[name] then seen[name] = true; out[#out + 1] = name end
                    end
                end
                return out
            end,
            makeDir = function(p) ensure_dir(p) end,
            open = function(p, mode)
                if mode == "wb" or mode == "w" then
                    local d = p:match("^(.*)/[^/]+$")
                    if d then ensure_dir(d) end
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
    }, { max_ticks = 80000 })

    local out = table.concat(screen_buf, "\n")
    assert_true(out:find("Proceed with installation? [Y/n]", 1, true) ~= nil, "asked Y/n confirmation")
    assert_true(out:find("Total Download Size:", 1, true) ~= nil, "printed download size")
    assert_true(out:find("11 pkgs [##########] 100%", 1, true) ~= nil, "dust -L -Sy synced core.db")
    assert_true(out:find("1 pkgs [##########] 100%", 1, true) ~= nil, "dust -L -Sy synced extra.db")
    assert_true(out:find("core/luna-coreutils", 1, true) ~= nil, "dust -F found ls.lua in core.files")
    assert_true(out:find("Licenses", 1, true) ~= nil and out:find("Depends On", 1, true) ~= nil, "dust -Si/-Qi printed full metadata")
    assert_true(out:find("Explicitly installed", 1, true) ~= nil, "dust -Qi showed Install Reason")
    local out_flat = out:gsub("\n", "")
    assert_true(out_flat:find("luna-kernel", 1, true) ~= nil, "installed luna-kernel")
    assert_true(out:find("installing", 1, true) ~= nil and out:find("luna-tests", 1, true) ~= nil, "installed luna-tests")
    assert_true(out_flat:find("Kernel 1.0-4 staged in /boot", 1, true) ~= nil, "post_install hook ran")
    assert_true(host_files["/mem/boot/grub/boot.lua"] ~= nil, "luna-kernel wrote /mem/boot/grub/boot.lua")
    assert_true(host_files["/mem/boot/kernel/src/kernel/boot_kernel.lua"] ~= nil, "luna-kernel wrote /mem/boot/kernel/src/kernel/boot_kernel.lua")
    assert_true(out_flat:find("/usr/share/luna-tests/test_grub.lua is owned by luna-tests 1.0-1", 1, true) ~= nil, "dust -Qo verified")
    assert_true(out_flat:find("/boot/kernel/src/kernel/boot_kernel.lua is owned by luna-kernel 1.0-4", 1, true) ~= nil, "dust -Qo kernel verified")
    assert_true(out:find("/bin/dust.lua", 1, true) ~= nil, "which dust found /bin/dust.lua")
    assert_true(out:find("/bin/ls.lua", 1, true) ~= nil, "which ls found /bin/ls.lua")
    assert_true(out:find("HTTP/1.1 200", 1, true) ~= nil, "curl -I printed HTTP/1.1 200")
    assert_true(out:find("curl_fail_ok", 1, true) ~= nil, "curl -f returned non-zero on 404")
    assert_true(out:find("hi_sh_world", 1, true) ~= nil, "executed .sh script with $1")
    assert_true(out:find("Removed", 1, true) ~= nil and out:find("cached packages", 1, true) ~= nil, "dust -Sc cleaned cache")
    assert_true(out:find("removing", 1, true) ~= nil and out:find("luna-tests", 1, true) ~= nil, "removed luna-tests")
end)

test("dust vercmp, cache, hooks, and upgrade (-Su)", function()
    assert_true(alpm.vercmp("1.0-2", "1.0-1") > 0, "1.0-2 > 1.0-1")
    assert_true(alpm.vercmp("1.10-1", "1.2-1") > 0, "1.10-1 > 1.2-1")
    assert_true(alpm.vercmp("1.0a", "1.0") > 0, "1.0a > 1.0")
    assert_true(alpm.vercmp("2:1.0-1", "1:9.9-9") > 0, "epoch takes precedence")

    local sha256 = require("src.security.sha256")
    local desc = require("src.pkg.desc")
    local vfs_files = {}
    local hook_logs = {}
    local io_api = {
        read_file = function(p) return vfs_files[p] end,
        write_file = function(p, d) vfs_files[p] = d; return true end,
        mkdir = function() return true end,
        listdir = function(p)
            local prefix = p:gsub("/$", "") .. "/"
            local seen, out = {}, {}
            for k in pairs(vfs_files) do
                if k:sub(1, #prefix) == prefix then
                    local name = k:sub(#prefix + 1):match("^([^/]+)")
                    if name and not seen[name] then
                        seen[name] = true
                        out[#out + 1] = { name = name, kind = k:sub(#prefix + 1):find("/", 1, true) and 2 or 1 }
                    end
                end
            end
            return out
        end,
        unlink = function(p) vfs_files[p] = nil; return true end,
        rmdir = function() return true end,
        stat = function(p) return vfs_files[p] and { kind = 1, size = #vfs_files[p] } or nil end,
        http_get = nil,
        log = function(s) hook_logs[#hook_logs + 1] = s end,
    }
    local hook_src = [[return {
        post_install = function(v) print("hook:inst:" .. v) end,
        post_upgrade = function(nv, ov) print("hook:upg:" .. ov .. "->" .. nv) end,
    }]]
    local pkg1 = archive.pack({
        { path = ".INSTALL", mode = 420, data = hook_src },
        { path = "boot/kernel/ver.txt", mode = 420, data = "v1" },
    })
    local pkg2 = archive.pack({
        { path = ".INSTALL", mode = 420, data = hook_src },
        { path = "boot/kernel/ver.txt", mode = 420, data = "v2" },
    })
    local function make_db(ver, blob, fname)
        local d = desc.encode({
            FILENAME = fname, NAME = "luna-kernel", VERSION = ver,
            DESC = "Kernel", CSIZE = tostring(#blob), ISIZE = "2",
            SHA256SUM = sha256.digest_hex(blob),
        }, { "FILENAME", "NAME", "VERSION", "DESC", "CSIZE", "ISIZE", "SHA256SUM" })
        return archive.pack({ { path = "luna-kernel-" .. ver .. "/desc", mode = 420, data = d } })
    end
    local remote = {
        ["http://local/core.db"] = make_db("1.0-1", pkg1, "luna-kernel-1.0-1.dust.pkg"),
        ["http://local/luna-kernel-1.0-1.dust.pkg"] = pkg1,
        ["http://local/luna-kernel-1.0-2.dust.pkg"] = pkg2,
    }
    io_api.http_get = function(u) return remote[u] end
    local eng = alpm.new(io_api)
    local repos = { { name = "core", server = "http://local" } }
    assert_true(eng.sync("core", "http://local") == 1, "sync v1")
    local ok1, v1 = eng.install(repos, "luna-kernel")
    assert_true(ok1 and v1 == "1.0-1" and vfs_files["/boot/kernel/ver.txt"] == "v1", "installed v1")
    assert_true(vfs_files["/var/cache/dust/pkg/luna-kernel-1.0-1.dust.pkg"] ~= nil, "cached v1 pkg")
    assert_true(hook_logs[1] == "hook:inst:1.0-1", "post_install hook fired")
    remote["http://local/core.db"] = make_db("1.0-2", pkg2, "luna-kernel-1.0-2.dust.pkg")
    assert_true(eng.sync("core", "http://local") == 1, "sync v2")
    local upg = eng.upgrade(repos)
    assert_true(#upg == 1 and upg[1].new_ver == "1.0-2", "upgraded to 1.0-2")
    assert_true(vfs_files["/boot/kernel/ver.txt"] == "v2", "file updated to v2")
    assert_true(hook_logs[2] == "hook:upg:1.0-1->1.0-2", "post_upgrade hook fired")
    local cnt = eng.clean_cache(true)
    assert_true(cnt == 2, "clean_cache removed 2 cached packages")
end)

test("dust %BACKUP% (.pacnew/.pacsave) and file conflict detection", function()
    local sha256 = require("src.security.sha256")
    local desc = require("src.pkg.desc")
    local vfs_files = { ["/etc/my.cfg"] = "user_custom=1\n" }
    local logs = {}
    local io_api = {
        read_file = function(p) return vfs_files[p] end,
        write_file = function(p, d) vfs_files[p] = d; return true end,
        mkdir = function() return true end,
        listdir = function(p)
            local prefix = p:gsub("/$", "") .. "/"
            local seen, out = {}, {}
            for k in pairs(vfs_files) do
                if k:sub(1, #prefix) == prefix then
                    local name = k:sub(#prefix + 1):match("^([^/]+)")
                    if name and not seen[name] then
                        seen[name] = true
                        out[#out + 1] = { name = name, kind = k:sub(#prefix + 1):find("/", 1, true) and 2 or 1 }
                    end
                end
            end
            return out
        end,
        unlink = function(p) vfs_files[p] = nil; return true end,
        rmdir = function() return true end,
        stat = function(p) return vfs_files[p] and { kind = 1, size = #vfs_files[p] } or nil end,
        log = function(s) logs[#logs + 1] = s end,
        http_get = nil,
    }
    local p_cfg = archive.pack({ { path = "etc/my.cfg", mode = 420, data = "default=1\n" } })
    local p_clash = archive.pack({ { path = "etc/my.cfg", mode = 420, data = "other\n" } })
    local function make_db()
        local d1 = desc.encode({
            FILENAME = "cfg-1.0-1.dust.pkg", NAME = "cfg", VERSION = "1.0-1",
            DESC = "cfg", CSIZE = tostring(#p_cfg), ISIZE = "10",
            SHA256SUM = sha256.digest_hex(p_cfg), BACKUP = { "etc/my.cfg" },
        }, { "FILENAME", "NAME", "VERSION", "DESC", "CSIZE", "ISIZE", "SHA256SUM", "BACKUP" })
        local d2 = desc.encode({
            FILENAME = "clash-1.0-1.dust.pkg", NAME = "clash", VERSION = "1.0-1",
            DESC = "clash", CSIZE = tostring(#p_clash), ISIZE = "6",
            SHA256SUM = sha256.digest_hex(p_clash),
        }, { "FILENAME", "NAME", "VERSION", "DESC", "CSIZE", "ISIZE", "SHA256SUM" })
        return archive.pack({
            { path = "cfg-1.0-1/desc", mode = 420, data = d1 },
            { path = "clash-1.0-1/desc", mode = 420, data = d2 },
        })
    end
    local remote = {
        ["http://local/core/core.db"] = make_db(),
        ["http://local/core/cfg-1.0-1.dust.pkg"] = p_cfg,
        ["http://local/core/clash-1.0-1.dust.pkg"] = p_clash,
    }
    io_api.http_get = function(u) return remote[u] end
    local eng = alpm.new(io_api)
    local repos = { { name = "core", server = "http://local/core" } }
    assert_true(eng.sync("core", "http://local/core") == 2, "synced 2")
    assert_true(eng.install(repos, "cfg"), "installed cfg")
    assert_true(vfs_files["/etc/my.cfg"] == "user_custom=1\n", "preserved user config")
    assert_true(vfs_files["/etc/my.cfg.pacnew"] == "default=1\n", "wrote .pacnew")
    local ok_c, _, em_c = eng.install(repos, "clash")
    assert_true(not ok_c and tostring(em_c):find("conflicting files", 1, true) ~= nil, "detected file conflict")
    assert_true(eng.remove("cfg"), "removed cfg")
    assert_true(vfs_files["/etc/my.cfg.pacsave"] == "user_custom=1\n", "wrote .pacsave on remove")
end)

print(("\ndust Results: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
    os.exit(1)
end
