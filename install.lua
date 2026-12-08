-- lunaiso - Network Live Installer Bootstrap for Luna OS
-- Usage in CraftOS: wget run https://raw.githubusercontent.com/TheEartHTM/luna-blade/main/install.lua

local args = { ... }
local BASE_URL = "https://raw.githubusercontent.com/TheEartHTM/luna-blade/main"
if args[1] and args[1]:match("^https?://") then
    BASE_URL = args[1]:gsub("/$", "")
end

if not http or not http.get then
    error("lunaiso: HTTP API is disabled in CraftOS config", 0)
end

term.setBackgroundColor(colors and colors.black or 32768)
term.setTextColor(colors and colors.lightBlue or 2048)
term.clear()
term.setCursorPos(1, 1)
print("LunaISO Live Bootstrap (ERTH Ind.)")
term.setTextColor(colors and colors.white or 1)
print("Source: " .. BASE_URL)
print("")

local FILES = {
    "src/core/errno.lua",
    "src/core/dmesg.lua",
    "src/hal/safe_hal.lua",
    "src/security/gate.lua",
    "src/security/sha256.lua",
    "src/security/users.lua",
    "src/blk/bin.lua",
    "src/blk/mem_block.lua",
    "src/blk/raid.lua",
    "src/blk/gpt.lua",
    "src/fs/lunafs_format.lua",
    "src/fs/lunafs.lua",
    "src/fs/bootfs.lua",
    "src/fs/vfs.lua",
    "src/fs/devfs.lua",
    "src/fs/procfs.lua",
    "src/fs/sysfs.lua",
    "src/kernel/pipe.lua",
    "src/kernel/proc.lua",
    "src/kernel/tty.lua",
    "src/kernel/fd.lua",
    "src/kernel/journal.lua",
    "src/kernel/systemd.lua",
    "src/kernel/syscalls.lua",
    "src/kernel/boot_kernel.lua",
    "src/pkg/desc.lua",
    "src/pkg/archive.lua",
    "src/pkg/alpm.lua",
    "src/user/shell.lua",
    "src/user/login.lua",
    "src/user/dust.lua",
    "src/user/micro.lua",
    "src/user/systemctl.lua",
    "src/user/journalctl.lua",
    "src/user/bin/ls.lua",
    "src/user/bin/cat.lua",
    "src/user/bin/cp.lua",
    "src/user/bin/mv.lua",
    "src/user/bin/ln.lua",
    "src/user/bin/rm.lua",
    "src/user/bin/mkdir.lua",
    "src/user/bin/touch.lua",
    "src/user/bin/chmod.lua",
    "src/user/bin/chown.lua",
    "src/user/bin/grep.lua",
    "src/user/bin/wc.lua",
    "src/user/bin/head.lua",
    "src/user/bin/tail.lua",
    "src/user/bin/df.lua",
    "src/user/bin/free.lua",
    "src/user/bin/uptime.lua",
    "src/user/bin/sleep.lua",
    "src/user/bin/uname.lua",
    "src/user/bin/hostname.lua",
    "src/user/bin/ps.lua",
    "src/user/bin/kill.lua",
    "src/user/bin/dmesg.lua",
    "src/user/bin/lsblk.lua",
    "src/user/bin/power.lua",
    "src/user/bin/curl.lua",
    "src/user/bin/lunainstall.lua",
    "src/user/bin/whoami.lua",
    "src/user/bin/id.lua",
    "src/user/bin/passwd.lua",
    "src/user/bin/useradd.lua",
    "src/user/bin/su.lua",
    "src/user/bin/sudo.lua",
}

local ram_files = {}
local total = #FILES
for idx, rel in ipairs(FILES) do
    local url = BASE_URL .. "/" .. rel
    local resp, err = http.get(url, nil, true)
    if not resp then
        error(("lunaiso: failed to fetch %s (%s)"):format(url, tostring(err)), 0)
    end
    ram_files[rel] = resp.readAll()
    resp.close()
    if idx % 10 == 0 or idx == total then
        print(("  Fetching lunaiso [%d/%d]"):format(idx, total))
    end
end

local raw_env = _G
local loaded = {}
local krequire
local function build_env()
    local env = setmetatable({ require = krequire }, { __index = raw_env })
    env._G = raw_env
    return env
end

krequire = function(mod)
    if loaded[mod] ~= nil then return loaded[mod] end
    local rel = mod:gsub("%.", "/") .. ".lua"
    local code = ram_files[rel]
    if not code then error("lunaiso: missing module " .. rel, 2) end
    local fn, lerr = (loadstring or load)(code, "@" .. rel)
    if not fn then error("lunaiso: compile error in " .. rel .. ": " .. tostring(lerr), 2) end
    local sf = raw_env.setfenv or setfenv
    if sf then sf(fn, build_env()) end
    local res = fn(mod)
    if res == nil then res = true end
    loaded[mod] = res
    return res
end

local storage = {}
if fs and fs.list then
    local top = fs.list("/")
    table.sort(top)
    for _, name in ipairs(top) do
        if name:match("^mem%d*$") and fs.isDir("/" .. name) then
            local ok_c, cap = pcall(function() return cee and cee.getMemoryCapacity and cee.getMemoryCapacity(name) end)
            storage[#storage + 1] = { path = name, capacity = (ok_c and cap) or 1048576, online = true }
        end
    end
end

local boot_dev = storage[1] or { path = "mem", capacity = 1048576, online = true }
local ok_v, binfo = pcall(function() return cee and cee.busInfo and cee.busInfo() end)
local volts = (ok_v and type(binfo) == "table" and binfo.volts) or 24.0

print("\nStarting lunaiso RAM environment...")
print("Type 'lunainstall' to install Luna OS to memory modules.")
os.sleep(0.5)

local kernel = krequire("src.kernel.boot_kernel")
return kernel.start({
    vendor = "ERTH Ind.",
    bios_version = "lunaiso",
    boot_dev = boot_dev,
    cmdline = { root = "ram0", rw = true, single = true, lunaiso = true },
    cmdline_raw = "root=ram0 rw single lunaiso=1",
    grub_entry = { title = "LunaISO Live (RAM)" },
    skip_grub = true,
    ram_files = ram_files,
    hw = {
        power = { ok = true, volts = volts },
        storage = storage,
    },
    raw_env = raw_env,
}, { show_banner = true })
