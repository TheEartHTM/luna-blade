-- LunaBoot Stage 1 / LunaGRUB Loader
-- ERTH Ind. | Reads /boot/grub/grub.cfg, shows boot menu, passes cmdline to Kernel.

local boot_info = ...
if type(boot_info) ~= "table" then
    boot_info = _G._LUNA_BOOT or { raw_env = _G, hw = { storage = {} }, cmos = {} }
end

local raw_env = boot_info.raw_env or _G
local raw_fs = raw_env.fs
local boot_root = "/" .. tostring((boot_info.boot_dev and boot_info.boot_dev.path) or "mem"):gsub("^/", "")

local loaded = {}
local krequire
local function build_mod_env()
    local env = setmetatable({
        require = krequire,
        _LUNA_BOOT = boot_info,
    }, { __index = raw_env })
    env._G = raw_env
    return env
end

krequire = function(mod)
    if loaded[mod] ~= nil then return loaded[mod] end
    local rel = mod:gsub("%.", "/") .. ".lua"
    local candidates = {
        boot_root .. "/boot/kernel/" .. rel,
        boot_root .. "/" .. rel,
    }
    local fh, open_err, full
    for _, path in ipairs(candidates) do
        full = path
        fh, open_err = raw_fs.open(path, "r")
        if fh then break end
    end
    if not fh then
        error(("krequire: cannot open %s (%s)"):format(full, tostring(open_err)), 2)
    end
    local code = fh.readAll()
    fh.close()
    local fn, load_err = (raw_env.loadstring or raw_env.load)(code, "@" .. full)
    if not fn then
        error(("krequire: compile error in %s: %s"):format(full, tostring(load_err)), 2)
    end
    local sf = raw_env.setfenv or setfenv
    if sf then sf(fn, build_mod_env()) end
    local res = fn(mod)
    if res == nil then res = true end
    loaded[mod] = res
    return res
end

local grub_cfg = krequire("src.boot.grub_cfg")
local grub_ui = krequire("src.boot.grub_ui")

local cfg_path = boot_root .. "/boot/grub/grub.cfg"
local cfg_text
if raw_fs and raw_fs.open then
    local fh = raw_fs.open(cfg_path, "r")
    if fh then
        cfg_text = fh.readAll()
        fh.close()
    end
end

local function show_extended_post()
    local t = raw_env.term
    local o = raw_env.os
    if not (t and t.write) then return end
    local ic = t.isColor and t.isColor()
    local function col(c) if ic and t.setTextColor then t.setTextColor(c) end end
    local pr = raw_env.print or print
    local pause = (o and o.sleep) and function(sec) o.sleep(sec) end or function() end

    col(128) pr("----------------------------------------")
    pause(0.08)
    local st = (boot_info.hw and boot_info.hw.storage) or {}
    local total_kb = 0
    for i, s in ipairs(st) do
        local kb = math.floor((tonumber(s.capacity) or 0) / 1024)
        total_kb = total_kb + kb
        col(1) t.write(("  MEM%-2d    : %4d KB "):format(i - 1, kb))
        col(32) pr("[ONLINE]")
        pause(0.06)
    end
    col(1) pr(("  Total Mem: %d KB (%d modules)"):format(total_kb, #st))
    pause(0.1)
    col(512) pr("  Booting LunaGRUB...")
    pause(0.8)
end

if not boot_info.skip_grub then
    show_extended_post()
end

local cfg = grub_cfg.parse(cfg_text)
grub_cfg.probe(raw_fs, boot_root, cfg.entries)
local selected = (not boot_info.skip_grub) and grub_ui.select(raw_env, cfg, boot_root)
    or (cfg.entries[1] or { title = "Luna Default", kernel = "/src/kernel/boot_kernel.lua", cmdline = "root=/dev/md0p1 rw" })

local cmdline_opts, cmdline_raw = grub_cfg.parse_cmdline(selected.cmdline)
boot_info.cmdline = cmdline_opts
boot_info.cmdline_raw = cmdline_raw
boot_info.grub_entry = selected

local term = raw_env.term
local os_api = raw_env.os
local is_color = term and term.isColor and term.isColor()
local w = 51
if term and term.getSize then
    local tw = term.getSize()
    if type(tw) == "number" and tw > 0 then w = tw end
end

local function set_col(c)
    if is_color and term and term.setTextColor then
        term.setTextColor(c)
    end
end

local out = raw_env.print or print
local write_fn = raw_env.write or (term and term.write) or function(s) out(s) end

local function hook(msg)
    set_col(1)
    out(":: " .. msg)
    if os_api and os_api.sleep then os_api.sleep(0.04) end
end

local function unit(status, col, msg)
    set_col(256)
    write_fn("[")
    set_col(col or 32)
    write_fn(status)
    set_col(256)
    write_fn("] ")
    set_col(1)
    out(msg)
    if os_api and os_api.sleep then os_api.sleep(0.04) end
end

local function info(msg)
    set_col(256)
    out("   " .. msg)
    set_col(1)
    if os_api and os_api.sleep then os_api.sleep(0.02) end
end

local function is_luna_entry(entry)
    if entry.chainloader then return false end
    local k = tostring(entry.kernel or "")
    return k == "" or k:match("boot_kernel%.lua$") ~= nil
end

if is_luna_entry(selected) then
    local kernel = krequire("src.kernel.boot_kernel")
    return kernel.start(boot_info, {
        hook = hook,
        unit = unit,
        info = info,
        show_banner = true,
        max_ticks = boot_info.max_ticks,
    })
end

if term then
    if is_color and term.setBackgroundColor then term.setBackgroundColor(32768) end
    if is_color and term.setTextColor then term.setTextColor(1) end
    term.clear()
    term.setCursorPos(1, 1)
end

local target = selected.chainloader or selected.kernel
local fh, open_err
local tried = target
for _, cand in ipairs({ target, boot_root .. "/" .. tostring(target):gsub("^/", "") }) do
    if raw_fs and raw_fs.open then
        fh, open_err = raw_fs.open(cand, "r")
        if fh then
            tried = cand
            break
        end
    end
end
if not fh then
    error(("LunaGRUB: cannot open %s (%s)"):format(tostring(tried), tostring(open_err)), 0)
end
local code = fh.readAll()
fh.close()

local fn, load_err = (raw_env.loadstring or raw_env.load)(code, "@" .. tried)
if not fn then
    error(("LunaGRUB: compile error in %s: %s"):format(tried, tostring(load_err)), 0)
end
local sf = raw_env.setfenv or setfenv
if selected.chainloader then
    if sf then sf(fn, raw_env) end
    return fn()
else
    if sf then sf(fn, build_mod_env()) end
    return fn(boot_info, cmdline_opts)
end
