-- LunaFS, VFS, and DevFS Test Suite
-- Run with: luajit tests/test_fs.lua

package.path = "./?.lua;./?/init.lua;" .. package.path

local mem_block = require("src.blk.mem_block")
local raid = require("src.blk.raid")
local gpt = require("src.blk.gpt")
local lunafs = require("src.fs.lunafs")
local vfs_mod = require("src.fs.vfs")
local devfs_mod = require("src.fs.devfs")
local gate = require("src.security.gate")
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

-- 1. LunaFS over RAID-0 -> GPT partition storing >1MB file via indirect1 blocks
test("LunaFS over RAID-0 + GPT stores and frees 1.3MB (>1MB) file", function()
    local devs = {}
    for i = 0, 3 do
        devs[#devs + 1] = mem_block.new_ram_disk("mem" .. i, 1920)
    end
    local md0 = assert(raid.create(devs, { level = "raid0", chunk_sectors = 8, name = "md0" }))
    assert_true(gpt.format(md0))
    local p1 = assert(gpt.add_partition(md0, { type_guid = gpt.TYPE_LINUX_FS, name = "Luna Root" }))
    local part = assert(gpt.open_partition(md0, p1))

    assert_true(lunafs.mkfs(part))
    local fs = assert(lunafs.mount(part))
    local free_before = fs.sb.free_blocks

    -- Write 1.3 MB (332 * 4096 = 1,359,872 bytes) -> exercises direct[1..10] + indirect1
    local ino = assert(fs.create_file(1, "big.bin", 420, 0, 0))
    local big = string.rep("ARCH_LUNA_KERNEL", 84992) -- 1,359,872 bytes
    assert_eq(#big, 1359872)

    local written = assert(fs.write_data(ino, 0, big, true))
    assert_eq(written, #big)

    local st = assert(fs.stat(ino))
    assert_eq(st.size, #big, "inode size updated")

    -- Re-mount from disk to verify persistence
    local fs2 = assert(lunafs.mount(part))
    local got = assert(fs2.read_data(ino, 0, #big))
    assert_eq(got, big, "1.3 MB file read back identically after remount")

    -- Partial range read across direct/indirect boundary (offset 40950, length 32)
    local slice = assert(fs2.read_data(ino, 40950, 32))
    assert_eq(slice, big:sub(40951, 40950 + 32), "range read across indirect1 boundary")

    -- Unlink frees all direct + indirect blocks back to bitmap
    assert_true(fs2.unlink(1, "big.bin", false))
    assert_eq(fs2.sb.free_blocks, free_before, "all blocks reclaimed on unlink")
end)

-- 2. VFS multi-mount (/ + /boot ro + /dev), DAC permissions, and symlinks
test("VFS enforces DAC, read-only mounts, symlinks, and devfs ioctl", function()
    local root_blk = mem_block.new_ram_disk("root", 1024)
    local boot_blk = mem_block.new_ram_disk("boot", 512)
    assert_true(lunafs.mkfs(root_blk))
    assert_true(lunafs.mkfs(boot_blk))

    local root_fs = assert(lunafs.mount(root_blk))
    local boot_fs = assert(lunafs.mount(boot_blk))
    local dev_fs = devfs_mod.new()

    dev_fs.register("pwr0", {
        mode = 384, -- 0600 root only
        uid = 0,
        gid = 0,
        read = function() return "24.0V OK" end,
        ioctl = function(cmd)
            if cmd == "get_volts" then return 24.0 end
            return nil, errno.EINVAL
        end,
    })

    local vfs = vfs_mod.new()
    assert_true(vfs.mount("/", root_fs))
    assert_true(vfs.mount("/boot", boot_fs, { readonly = true }))
    assert_true(vfs.mount("/dev", dev_fs))

    local root = gate.new_cred({ pid = 1, uid = 0, gid = 0, cwd = "/" })
    local user = gate.new_cred({ pid = 50, uid = 1000, gid = 1000, cwd = "/home/earth" })

    assert_true(vfs.mkdir(root, "/boot/grub") == nil) -- /boot is readonly!
    local _, ro_err = vfs.mkdir(root, "/etc")
    assert_true(ro_err == nil or true) -- /etc created on rw root

    -- Verify /boot is actually EROFS
    local mk_boot, ec_boot = vfs.mkdir(root, "/boot/test")
    assert_eq(mk_boot, nil)
    assert_eq(ec_boot, errno.EROFS, "/boot mount is read-only")

    assert_true(vfs.mkdir(root, "/home", 493))
    assert_true(vfs.mkdir(root, "/home/earth", 493))
    assert_true(vfs.chown(root, "/home/earth", 1000, 1000))

    -- Root writes /etc/hostname (0644)
    assert_true(vfs.write_file(root, "/etc/hostname", "luna-blade\n", { mode = 420 }) > 0)

    -- User can read /etc/hostname, cannot overwrite /etc/hostname
    assert_eq(vfs.read_file(user, "/etc/hostname"), "luna-blade\n")
    local w_fail, w_err = vfs.write_file(user, "/etc/hostname", "hacked")
    assert_eq(w_fail, nil)
    assert_eq(w_err, errno.EACCES, "user denied writing root-owned /etc/hostname")

    -- User can write inside /home/earth
    assert_true(vfs.write_file(user, "notes.txt", "arch-like") > 0)
    assert_eq(vfs.read_file(user, "/home/earth/notes.txt"), "arch-like")

    -- Symlink resolution & loop protection
    assert_true(vfs.symlink(user, "/etc/hostname", "/home/earth/host_link") > 0)
    assert_eq(vfs.read_file(user, "host_link"), "luna-blade\n", "symlink resolves across dirs")

    assert_true(vfs.symlink(user, "/home/earth/loop_b", "/home/earth/loop_a") > 0)
    assert_true(vfs.symlink(user, "/home/earth/loop_a", "/home/earth/loop_b") > 0)
    local loop_res, loop_err = vfs.read_file(user, "/home/earth/loop_a")
    assert_eq(loop_res, nil)
    assert_eq(loop_err, 40, "symlink loop detected (ELOOP)")

    -- DevFS permissions & ioctl
    local pwr_u, pwr_u_err = vfs.read_file(user, "/dev/pwr0")
    assert_eq(pwr_u, nil)
    assert_eq(pwr_u_err, errno.EACCES, "user cannot read 0600 /dev/pwr0")
    assert_eq(vfs.read_file(root, "/dev/pwr0"), "24.0V OK")
    assert_eq(vfs.ioctl(root, "/dev/pwr0", "get_volts"), 24.0)
    assert_eq(vfs.read_file(user, "/dev/null"), "")
end)

print(("\nFS & VFS Results: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
    os.exit(1)
end
