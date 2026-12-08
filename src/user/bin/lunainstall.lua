-- lunainstall - Interactive Arch-style installer for Luna OS
-- Usage: lunainstall [--yes] [--local] [--hostname=NAME] [--root-pass=PASS] [--user=NAME] [--pass=PASS]

local args = { ... }
local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

if sys.geteuid() ~= 0 then
    errln("lunainstall: must be run as root (try 'sudo lunainstall')")
    return 1
end

local opts = {
    yes = false,
    use_local = false,
    hostname = nil,
    root_pass = nil,
    username = nil,
    user_pass = nil,
}

for _, a in ipairs(args) do
    if a == "--yes" or a == "-y" then opts.yes = true
    elseif a == "--local" or a == "-L" then opts.use_local = true
    elseif a:match("^%-%-hostname=(.+)$") then opts.hostname = a:match("^%-%-hostname=(.+)$")
    elseif a:match("^%-%-root%-pass=(.*)$") then opts.root_pass = a:match("^%-%-root%-pass=(.*)$")
    elseif a:match("^%-%-user=(.*)$") then opts.username = a:match("^%-%-user=(.*)$")
    elseif a:match("^%-%-pass=(.*)$") then opts.user_pass = a:match("^%-%-pass=(.*)$")
    elseif a == "-h" or a == "--help" then
        outln("usage: lunainstall [--yes] [--local] [--hostname=NAME] [--root-pass=P] [--user=U] [--pass=P]")
        return 0
    end
end

local function ask(prompt, default, mask)
    local line = sys.call("fd_read", 0, { prompt = prompt, mask = mask })
    if not line or line == "" then return default end
    return line
end

outln("=== Luna OS Installer (ERTH Ind.) ===")
local blk = sys.call("vfs_read_file", "/proc/blk")
if blk then
    outln("\nDetected storage:")
    outln(blk)
end
local pwr = sys.call("pwr_status")
if pwr then
    outln(("Power: %s (%.1fV)"):format(pwr.has_power and "ON" or "OFF", pwr.volts or 0))
end
outln("")

local hostname = opts.hostname
if not hostname then
    hostname = opts.yes and "luna-blade" or ask("Hostname [luna-blade]: ", "luna-blade")
end

local root_pass = opts.root_pass
if not root_pass then
    root_pass = opts.yes and "root" or ask("Root password [root]: ", "root", "*")
end

local username = opts.username
if username == nil then
    username = opts.yes and "earth" or ask("Create user (blank to skip) [earth]: ", "earth")
end

local user_pass = opts.user_pass
if username ~= "" and not user_pass then
    user_pass = opts.yes and username or ask("Password for " .. username .. " [" .. username .. "]: ", username, "*")
end

if not opts.yes and not opts.use_local then
    local ans = ask("Use local repo (127.0.0.1:8787) instead of GitHub? [y/N]: ", "n")
    opts.use_local = (ans:lower() == "y" or ans:lower() == "yes")
end

outln("\nInstallation summary:")
outln("  Hostname : " .. hostname)
outln("  User     : " .. (username ~= "" and username or "(none)"))
outln("  Repo     : " .. (opts.use_local and "Local (http://127.0.0.1:8787)" or "GitHub (TheEartHTM/luna-blade)"))

if not opts.yes then
    local go = ask("\nProceed with installation? [Y/n]: ", "y")
    if go:lower() ~= "y" and go:lower() ~= "yes" then
        outln("Installation aborted.")
        return 1
    end
end

local dust_fn, derr = loadfile("/bin/dust.lua")
if not dust_fn then
    errln("lunainstall: missing /bin/dust.lua: " .. tostring(derr))
    return 1
end

local function run_dust(...)
    local rc = dust_fn(...)
    return tonumber(rc) or 0
end

outln("\n:: Configuring /etc/dust.conf...")
local conf_text = table.concat({
    "[options]",
    "LocalServer = http://127.0.0.1:8787",
    "",
    "[core]",
    "Server = https://raw.githubusercontent.com/TheEartHTM/luna-blade/main/repo_dist/core",
    "",
    "[extra]",
    "Server = https://raw.githubusercontent.com/TheEartHTM/luna-blade/main/repo_dist/extra",
}, "\n") .. "\n"
sys.call("vfs_write_file", "/etc/dust.conf", conf_text, { mode = 420 })

outln(":: Syncing package databases...")
local sy_rc = opts.use_local and run_dust("-L", "-Sy") or run_dust("-Sy")
if sy_rc ~= 0 then
    errln("lunainstall: failed to sync repositories")
    return 1
end

outln(":: Installing base system (base)...")
local s_rc = opts.use_local and run_dust("-L", "-S", "--noconfirm", "base") or run_dust("-S", "--noconfirm", "base")
if s_rc ~= 0 then
    errln("lunainstall: base installation failed")
    return 1
end

outln(":: Applying system configuration...")
sys.call("vfs_write_file", "/etc/hostname", hostname .. "\n", { mode = 420 })
sys.call("auth_passwd", "root", "", root_pass)
if username ~= "" then
    sys.call("auth_useradd", username, user_pass or username)
end

outln(":: Installing BIOS Stage 0 to /startup.lua...")
local ok_s0, sec, sem = sys.call("sys_install_stage0", "/boot/stage0.lua")
if not ok_s0 then
    outln("   [WARN] Could not write /startup.lua automatically: " .. tostring(sem or sec))
end

outln("\nLuna OS installation complete!")
outln("Run 'reboot' (or restart the computer) to boot into your installed system.")
return 0
