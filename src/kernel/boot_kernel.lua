-- Luna OS / ERTH Ind.
-- Kernel Bootstrap (initramfs -> RAID/GPT/LunaFS -> VFS -> PID 1 Shell)
-- Verbose diagnostic output for every boot phase.

local dmesg = require("src.core.dmesg")
local errno = require("src.core.errno")
local safe_hal = require("src.hal.safe_hal")
local gate = require("src.security.gate")
local users_mod = require("src.security.users")
local mem_block = require("src.blk.mem_block")
local raid = require("src.blk.raid")
local gpt = require("src.blk.gpt")
local lunafs = require("src.fs.lunafs")
local bootfs = require("src.fs.bootfs")
local vfs_mod = require("src.fs.vfs")
local devfs_mod = require("src.fs.devfs")
local procfs_mod = require("src.fs.procfs")
local sysfs_mod = require("src.fs.sysfs")
local proc_mod = require("src.kernel.proc")
local tty_mod = require("src.kernel.tty")
local fd_mod = require("src.kernel.fd")
local syscalls = require("src.kernel.syscalls")

local kernel = {}

local function read_host_file(hal, path)
    local fh, ec, em = hal.fs.open(path, "r")
    if not fh then return nil, ec, em end
    local data = fh.readAll()
    fh.close()
    return data
end

function kernel.start(boot_info, ui)
    ui = ui or {}
    local hook = ui.hook or function() end
    local unit = ui.unit or function() end
    local info = ui.info or function() end

    local function fail_boot(step, ec, em)
        unit("FAILED", 16384, ("%s [%s]: %s"):format(step, errno.name(ec or errno.EIO), tostring(em or "fault")))
        info("dmesg tail:")
        for _, e in ipairs(dmesg.tail(6)) do
            info(("  [%s/%s] %s"):format(e.level, e.facility, e.message))
        end
        return false, em
    end

    local raw_env = boot_info.raw_env or _G
    local term = raw_env.term
    local out = raw_env.print or print
    if ui.show_banner ~= false and term and term.clear then
        local is_c = term.isColor and term.isColor()
        local w = 51
        if term.getSize then
            local tw = term.getSize()
            if type(tw) == "number" and tw > 0 then w = tw end
        end
        if is_c and term.setBackgroundColor then term.setBackgroundColor(32768) end
        term.clear()
        term.setCursorPos(1, 1)
        if is_c and term.setTextColor then term.setTextColor(2048) end
        for _, line in ipairs({
            " ___________ _____ _   _   _____          _ ",
            "|  ___| ___ \\_   _| | | | |_   _|        | |",
            "| |__ | |_/ / | | | |_| |   | | _ __   __| |",
            "|  __||    /  | | |  _  |   | || '_ \\ / _` |",
            "| |___| |\\ \\  | | | | | |  _| || | | | (_| |",
            "\\____/\\_| \\_| \\_/ \\_| |_/  \\___/_| |_|\\__,_|",
        }) do
            out(line)
        end
        if is_c and term.setTextColor then term.setTextColor(256) end
        out(("-"):rep(w))
        if is_c and term.setTextColor then term.setTextColor(1) end
    end

    local cmdline = boot_info.cmdline or {}
    local cmdline_raw = boot_info.cmdline_raw or "root=/dev/md0p1 rw"
    if ui.show_banner ~= false then
        local mem_cnt = #(boot_info.hw and boot_info.hw.storage or {})
        local pwr_v = (boot_info.hw and boot_info.hw.power and boot_info.hw.power.volts) or 0
        local title = (boot_info.grub_entry and boot_info.grub_entry.title) or "Luna OS"
        hook(("Booting %s (PWR %.1fV, %d mem)"):format(tostring(title), pwr_v, mem_cnt))
        if cmdline_raw ~= "" then info("cmdline: " .. cmdline_raw) end
        hook("running early hook [hal/security]")
    end
    local hal = safe_hal.init(raw_env, { wrap_handles = true })
    local tty = tty_mod.new(hal)
    local router = gate.new_router()
    local sched = proc_mod.new_scheduler(hal, router, raw_env)

    -- 1. Hardware, Power & VM Capabilities
    local wrapped_cnt = 0
    for _, v in pairs(hal.capabilities) do if v then wrapped_cnt = wrapped_cnt + 1 end end
    info(("hal: wrapped %d APIs | sethook=%s"):format(wrapped_cnt, tostring(hal.capabilities.debug_sethook)))

    if hal.cee and hal.cee.busInfo then
        local bi = hal.cee.busInfo()
        if type(bi) == "table" then
            info(("bus: %.1fV load=%.1f/%.1fW free=%.1fW"):format(
                bi.volts or 0, bi.load or 0, bi.capacity or 0, bi.headroom or 0
            ))
        end
    end
    unit("  OK  ", 32, "Started Safe HAL & Security Gate.")

    -- 2. Block Devices & RAID
    hook("running hook [block/raid]")
    local boot_id = boot_info.boot_dev and boot_info.boot_dev.id
    local data_devs = {}
    for _, s in ipairs((boot_info.hw and boot_info.hw.storage) or {}) do
        if s.id == boot_id then
            info(("blk: /%s (id=%s bay=%s) -> /boot"):format(tostring(s.path), tostring(s.id), tostring(s.bay)))
        else
            local bdev, bec, bem = mem_block.open_mem(hal, s, "mem" .. tostring(#data_devs))
            if bdev then
                data_devs[#data_devs + 1] = bdev
            else
                unit(" WARN ", 16, ("Skip %s: %s"):format(tostring(s.path), tostring(bem or bec)))
            end
        end
    end

    local root_blk, md0
    local blk_report = { "NAME    TYPE   SIZE      MOUNT" }
    if boot_info.boot_dev then
        local bcap = math.floor((tonumber(boot_info.boot_dev.capacity) or 1000000) / 1000)
        blk_report[#blk_report + 1] = ("%-7s disk   %4d KB   /boot"):format("boot0", bcap)
    end

    if cmdline.root == "ram0" then
        root_blk = mem_block.new_ram_disk("ram0", 2048)
        blk_report[#blk_report + 1] = "ram0    disk   1024 KB   /"
        unit(" WARN ", 16, "Rescue mode: using 512KB RAM root.")
    elseif #data_devs >= 1 then
        info(("blk: %d data disks (%d KB raw)"):format(#data_devs, #data_devs * 960))
        local arrays = raid.scan(data_devs)
        md0 = arrays[1]
        if not md0 then
            info("raid: no array found, formatting...")
            if #data_devs >= 2 then
                local r_ok, r_ec, r_em = raid.create(data_devs, { level = "raid0", chunk_sectors = 8, name = "md0" })
                if not r_ok then return fail_boot("raid.create", r_ec, r_em) end
                md0 = r_ok
            else
                md0 = data_devs[1]
            end
            local g_ok, g_ec, g_em = gpt.format(md0)
            if not g_ok then return fail_boot("gpt.format", g_ec, g_em) end
            local p_ok, p_ec, p_em = gpt.add_partition(md0, { type_guid = gpt.TYPE_LINUX_FS, name = "Luna Root" })
            if not p_ok then return fail_boot("gpt.add_partition", p_ec, p_em) end
        else
            info(("raid: %s %s (%d/%d disks)"):format(md0.name, md0.level_name, md0.total_disks, md0.total_disks))
        end

        local tbl, tec, tem = gpt.read(md0)
        if not tbl or not tbl.partitions[1] then
            return fail_boot("gpt.read", tec or errno.ENOENT, tem or "no partitions")
        end
        if tbl.source == "backup" then
            unit(" WARN ", 16, "GPT primary corrupt, using backup.")
        else
            info(("gpt: %s (%d part, %s)"):format(md0.name, #tbl.partitions, tbl.header.disk_guid:sub(1, 8)))
        end

        local pblk, pec, pem = gpt.open_partition(md0, tbl.partitions[1])
        if not pblk then return fail_boot("gpt.open_partition", pec, pem) end
        root_blk = pblk

        for _, d in ipairs(data_devs) do
            blk_report[#blk_report + 1] = ("%-7s disk   %4d KB"):format(d.name, math.floor(d.sector_count / 2))
        end
        if md0.kind == "raid_block" then
            blk_report[#blk_report + 1] = ("%-7s %-6s %4d KB"):format(md0.name, md0.level_name, math.floor(md0.sector_count / 2))
        end
        blk_report[#blk_report + 1] = ("%-7s part   %4d KB   /"):format(root_blk.name, math.floor(root_blk.sector_count / 2))
        unit("  OK  ", 32, ("Assembled %s (%d KB)."):format(root_blk.name, math.floor(root_blk.sector_count / 2)))
    else
        root_blk = mem_block.new_ram_disk("ram0", 2048)
        blk_report[#blk_report + 1] = "ram0    disk   1024 KB   /"
        unit(" WARN ", 16, "No data mem*, using 512KB RAM root.")
    end

    -- 3. LunaFS & VFS Mounts
    hook("running hook [lunafs]")
    local root_fs, mec, mem = lunafs.mount(root_blk)
    if not root_fs then
        info("lunafs: formatting partition...")
        local mok, m_ec, m_em = lunafs.mkfs(root_blk)
        if not mok then return fail_boot("lunafs.mkfs", m_ec, m_em) end
        root_fs, mec, mem = lunafs.mount(root_blk)
        if not root_fs then return fail_boot("lunafs.mount", mec, mem) end
    end
    info(("lunafs: %d/%d blocks free (%d inodes)"):format(
        root_fs.sb.free_blocks, root_fs.sb.total_blocks, root_fs.sb.inode_count
    ))

    local vfs = vfs_mod.new()
    local vok, vec, vem = vfs.mount("/", root_fs)
    if not vok then return fail_boot("vfs.mount /", vec, vem) end

    local devfs = devfs_mod.new()
    devfs.register("tty0", {
        mode = 438,
        read = function() return tty.read_line() end,
        write = function(_, data) return tty.write(data) end,
    })
    devfs.register("pwr0", {
        mode = 384,
        read = function()
            if not hal.cee then return nil, errno.ENODEV end
            local _, hp = hal.cee.hasPower()
            local v1 = tonumber(hal.cee.getPowerVoltage()) or 0
            local bi = hal.cee.busInfo and hal.cee.busInfo() or nil
            local v = math.max(v1, type(bi) == "table" and tonumber(bi.volts) or 0)
            return ("PWR %s %.1fV\n"):format(hp and "ON" or "OFF", v)
        end,
    })
    for _, d in ipairs(data_devs) do
        devfs.register(d.name, {
            mode = 384,
            size = d.sector_count * 512,
            read = function(off, len)
                local lba = math.floor((off or 0) / 512)
                local cnt = math.max(1, math.ceil((len or 512) / 512))
                return d.read_sectors(lba, cnt)
            end,
        })
    end
    local dok, dec, dem = vfs.mount("/dev", devfs)
    if not dok then return fail_boot("vfs.mount /dev", dec, dem) end

    local boot_root_name = tostring((boot_info.boot_dev and boot_info.boot_dev.path) or "")
    if boot_root_name ~= "" and hal.fs and hal.fs.exists and hal.fs.exists("/" .. boot_root_name:gsub("^/", "") .. "/boot") then
        local bfs = bootfs.new(hal, boot_root_name)
        vfs.mount("/boot", bfs)
    end
    unit("  OK  ", 32, "Mounted Root VFS (LunaFS), /boot & /dev.")

    -- 4. Root Tree & Syscalls & PID 1
    local root_cred = gate.new_cred({ pid = 1, uid = 0, gid = 0, cwd = "/" })
    local dirs = { "/bin", "/boot", "/etc", "/home", "/home/earth", "/lib", "/proc", "/root", "/sbin", "/sys", "/tmp", "/usr", "/var" }
    for _, d in ipairs(dirs) do
        vfs.mkdir(root_cred, d, d == "/tmp" and 511 or 493)
    end

    if not vfs.stat(root_cred, "/etc/hostname") then
        vfs.write_file(root_cred, "/etc/hostname", "luna-blade\n", { mode = 420 })
    end
    if not vfs.stat(root_cred, "/etc/os-release") then
        vfs.write_file(root_cred, "/etc/os-release", 'NAME="Luna"\nPRETTY_NAME="Luna OS (ERTH Ind.)"\nID=luna\n', { mode = 420 })
    end

    local procfs = procfs_mod.new({
        sched = sched,
        hal = hal,
        boot_info = boot_info,
        cmdline_raw = cmdline_raw,
        blk_text = table.concat(blk_report, "\n") .. "\n",
    })
    vfs.mount("/proc", procfs)

    local sysfs = sysfs_mod.new({
        hal = hal,
        block_devs = block_devs,
    })
    vfs.mount("/sys", sysfs)

    local boot_root = "/" .. tostring((boot_info.boot_dev and boot_info.boot_dev.path) or "mem"):gsub("^/", "")
    local function read_seed(rel)
        if boot_info.ram_files and boot_info.ram_files[rel] then
            return boot_info.ram_files[rel]
        end
        local data, c, m = read_host_file(hal, boot_root .. "/boot/kernel/" .. rel)
        if data then return data, c, m end
        return read_host_file(hal, boot_root .. "/" .. rel)
    end

    local function seed_if_missing(dst, rel, mode)
        if vfs.stat(root_cred, dst) then return true end
        local data, c, m = read_seed(rel)
        if not data then return nil, c, m end
        return vfs.write_file(root_cred, dst, data, { mode = mode })
    end

    if not vfs.stat(root_cred, "/bin/sh") then
        local shell_code, sec_c, sec_m = read_seed("src/user/shell.lua")
        if not shell_code then return fail_boot("load /bin/sh", sec_c, sec_m) end
        vfs.write_file(root_cred, "/bin/sh", shell_code, { mode = 493 })
    end

    seed_if_missing("/sbin/login", "src/user/login.lua", 493)
    seed_if_missing("/bin/micro.lua", "src/user/micro.lua", 493)
    seed_if_missing("/bin/dust.lua", "src/user/dust.lua", 493)
    seed_if_missing("/bin/systemctl.lua", "src/user/systemctl.lua", 493)
    seed_if_missing("/bin/journalctl.lua", "src/user/journalctl.lua", 493)
    do
        local bin_dir = boot_root .. "/src/user/bin"
        local blist = hal.fs.list and hal.fs.list(bin_dir)
        if not blist or #blist == 0 then
            blist = hal.fs.list and hal.fs.list(boot_root .. "/boot/kernel/src/user/bin")
        end
        if type(blist) ~= "table" or #blist == 0 then
            blist = {
                "ls.lua", "cat.lua", "cp.lua", "mv.lua", "ln.lua", "rm.lua",
                "mkdir.lua", "touch.lua", "chmod.lua", "chown.lua", "grep.lua",
                "wc.lua", "head.lua", "tail.lua", "df.lua", "free.lua", "uptime.lua",
                "sleep.lua", "uname.lua", "hostname.lua", "ps.lua", "kill.lua",
                "dmesg.lua", "lsblk.lua", "power.lua", "curl.lua", "lunainstall.lua",
                "whoami.lua", "id.lua", "passwd.lua", "useradd.lua", "su.lua", "sudo.lua",
            }
        end
        for _, fname in ipairs(blist) do
            if fname:sub(-4) == ".lua" then
                seed_if_missing("/bin/" .. fname, "src/user/bin/" .. fname, 493)
            end
        end
    end

    if not vfs.stat(root_cred, "/etc/dust.conf") then
        vfs.write_file(root_cred, "/etc/dust.conf", table.concat({
            "[options]",
            "LocalServer = http://127.0.0.1:8787",
            "",
            "[core]",
            "Server = https://raw.githubusercontent.com/TheEartHTM/luna-blade/main/repo_dist/core",
            "",
            "[extra]",
            "Server = https://raw.githubusercontent.com/TheEartHTM/luna-blade/main/repo_dist/extra",
        }, "\n") .. "\n", { mode = 420 })
    end

    -- Expose shared Lua libraries into VFS /lib/src/... for userspace require()
    local lib_mods = {
        "core/errno.lua",
        "blk/bin.lua",
        "security/sha256.lua",
        "pkg/desc.lua",
        "pkg/archive.lua",
        "pkg/alpm.lua",
    }
    vfs.mkdir(root_cred, "/lib/src", 493)
    for _, rel in ipairs(lib_mods) do
        local sub = rel:match("^([^/]+)/")
        if sub then vfs.mkdir(root_cred, "/lib/src/" .. sub, 493) end
        seed_if_missing("/lib/src/" .. rel, "src/" .. rel, 420)
    end

    users_mod.ensure_defaults(vfs, root_cred)
    local journal_mod = require("src.kernel.journal")
    local journal = journal_mod.new(hal)
    local systemd_mod = require("src.kernel.systemd")
    local systemd = systemd_mod.new({
        vfs = vfs,
        sched = sched,
        users = users_mod,
        root_cred = root_cred,
        tty = tty,
        journal = journal,
    })
    systemd.ensure_defaults(cmdline)

    syscalls.register_all(router, {
        vfs = vfs,
        sched = sched,
        hal = hal,
        tty = tty,
        devfs = devfs,
        root_cred = root_cred,
        systemd = systemd,
        journal = journal,
        boot_info = boot_info,
    })
    unit("  OK  ", 32, "Registered Kernel Syscalls, Auth & systemd.")

    local pid1, sp_ec, sp_em = sched.spawn({
        name = "/sbin/systemd",
        fn = systemd.pid1_main,
        cred = root_cred,
        cwd = "/",
        env_vars = { USER = "root", HOME = "/root", SHELL = "/bin/sh" },
    })
    if not pid1 then return fail_boot("spawn PID 1", sp_ec, sp_em) end

    unit("  OK  ", 32, "Reached target Multi-User System.")
    if cmdline.loglevel == "debug" then
        info("loglevel=debug: recent dmesg:")
        for _, e in ipairs(dmesg.tail(5)) do
            info(("  [%s/%s] %s"):format(e.level, e.facility, e.message))
        end
    end
    dmesg.info("init", "PID 1 (/sbin/systemd) started")
    sched.run(ui.max_ticks)
    return true
end

return kernel
