-- LunaGRUB Configuration & Kernel Cmdline Parser
-- ERTH Ind. | Parses /boot/grub/grub.cfg

local grub_cfg = {}

local function trim(s)
    return (tostring(s or ""):gsub("^%s*(.-)%s*$", "%1"))
end

function grub_cfg.parse_cmdline(str)
    local opts = {}
    local raw = trim(str)
    for tok in raw:gmatch("%S+") do
        local k, v = tok:match("^([^=]+)=(.+)$")
        if k then
            opts[k] = v
        else
            opts[tok] = true
        end
    end
    return opts, raw
end

function grub_cfg.parse(text)
    local cfg = {
        timeout = 3,
        default = 0,
        entries = {},
    }
    if type(text) ~= "string" then
        return cfg
    end

    local cur_entry = nil
    for raw_line in text:gmatch("[^\r\n]+") do
        -- Strip comments outside quotes (simple prefix/inline # handling)
        local line = trim(raw_line:gsub("#.*$", ""))
        if line ~= "" then
            if cur_entry then
                if line == "}" then
                    cfg.entries[#cfg.entries + 1] = cur_entry
                    cur_entry = nil
                else
                    local cmd, rest = line:match("^(%S+)%s*(.*)$")
                    if cmd == "linux" then
                        local kpath, args = rest:match("^(%S+)%s*(.*)$")
                        cur_entry.kernel = kpath or "/src/kernel/boot_kernel.lua"
                        cur_entry.cmdline = trim(args)
                    elseif cmd == "chainloader" then
                        cur_entry.chainloader = trim(rest)
                        cur_entry.kernel = nil
                    elseif cmd == "initrd" then
                        cur_entry.initrd = trim(rest)
                    end
                end
            else
                local sk, sv = line:match("^set%s+([%w_]+)%s*=%s*(.+)$")
                if sk then
                    sv = sv:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
                    if sk == "timeout" then
                        cfg.timeout = tonumber(sv) or cfg.timeout
                    elseif sk == "default" then
                        cfg.default = tonumber(sv) or cfg.default
                    end
                else
                    local title = line:match('^menuentry%s+"([^"]+)"%s*{')
                        or line:match("^menuentry%s+'([^']+)'%s*{")
                    if title then
                        cur_entry = {
                            title = title,
                            kernel = "/src/kernel/boot_kernel.lua",
                            cmdline = "",
                        }
                    end
                end
            end
        end
    end

    return cfg
end

local PROBE_SKIP = {
    rom = true, boot = true, src = true, etc = true, tmp = true,
    var = true, usr = true, bin = true, sbin = true, lib = true,
    dev = true, proc = true, sys = true, root = true, home = true,
}

local function fs_exists(raw_fs, path)
    if not raw_fs then return false end
    if raw_fs.exists then return raw_fs.exists(path) end
    if raw_fs.open then
        local fh = raw_fs.open(path, "r")
        if fh then fh.close() return true end
    end
    return false
end

local function fs_is_dir(raw_fs, path)
    if raw_fs and raw_fs.isDir then return raw_fs.isDir(path) end
    return raw_fs and raw_fs.list and raw_fs.list(path) ~= nil
end

local function fs_read(raw_fs, path)
    if not (raw_fs and raw_fs.open) then return nil end
    local fh = raw_fs.open(path, "r")
    if not fh then return nil end
    local data = fh.readAll()
    fh.close()
    return data
end

local function resolve_mount_path(raw_fs, mount, p)
    if not p or p == "" then return p end
    if p:sub(1, 1) == "/" then
        if fs_exists(raw_fs, p) or p:sub(1, #mount + 1) == mount .. "/" then return p end
        return (mount == "/" and "" or mount) .. p
    end
    return (mount == "/" and "" or mount) .. "/" .. p
end

local BOOT_NAMES = { "boot.lua", "startup.lua", "startup", "init.lua", "kernel.lua", "boot_kernel.lua" }

local function norm_seen_key(p, boot_root)
    if not p then return nil end
    p = tostring(p):gsub("^/+", "/")
    if boot_root and p:sub(1, #boot_root + 1) == boot_root .. "/" then
        return p:sub(#boot_root + 1)
    end
    return p
end

local function add_seen(seen, p, boot_root)
    if not p then return end
    seen[p] = true
    local nk = norm_seen_key(p, boot_root)
    if nk then seen[nk] = true end
end

local function is_seen(seen, p, boot_root)
    if not p then return false end
    if seen[p] then return true end
    local nk = norm_seen_key(p, boot_root)
    return nk ~= nil and seen[nk] == true
end

-- Scan memory modules (/mem*) up to 2 levels deep for boot/startup files or grub.cfg.
function grub_cfg.probe(raw_fs, boot_root, entries)
    entries = entries or {}
    if not (raw_fs and raw_fs.list) then return entries end
    boot_root = tostring(boot_root or "/mem"):gsub("/$", "")
    if boot_root == "" then boot_root = "/" end

    local seen = {}
    for _, e in ipairs(entries) do
        add_seen(seen, e.chainloader, boot_root)
        add_seen(seen, e.kernel, boot_root)
    end

    local mounts = {}
    local ok, top = pcall(raw_fs.list, "/")
    if ok and type(top) == "table" then
        table.sort(top)
        for _, name in ipairs(top) do
            if name:match("^mem%d*$") then
                local full = "/" .. name
                if full ~= boot_root and fs_is_dir(raw_fs, full) then
                    mounts[#mounts + 1] = full
                end
            end
        end
    end

    local function try_add_dir(dir_path)
        for _, cand in ipairs(BOOT_NAMES) do
            local full = dir_path .. "/" .. cand
            if fs_exists(raw_fs, full) and not fs_is_dir(raw_fs, full) then
                if not is_seen(seen, full, boot_root) then
                    add_seen(seen, full, boot_root)
                    entries[#entries + 1] = {
                        title = ("External OS (%s)"):format(full),
                        chainloader = full,
                        cmdline = "",
                        probed = true,
                    }
                end
                return true
            end
        end
        return false
    end

    for _, m in ipairs(mounts) do
        local sub_cfg = m .. "/boot/grub/grub.cfg"
        local cfg_text = fs_read(raw_fs, sub_cfg)
        if cfg_text then
            local parsed = grub_cfg.parse(cfg_text)
            for _, pe in ipairs(parsed.entries) do
                if pe.chainloader then
                    pe.chainloader = resolve_mount_path(raw_fs, m, pe.chainloader)
                elseif pe.kernel then
                    pe.kernel = resolve_mount_path(raw_fs, m, pe.kernel)
                end
                local key = pe.chainloader or pe.kernel
                if key and not is_seen(seen, key, boot_root) then
                    add_seen(seen, key, boot_root)
                    pe.probed = true
                    entries[#entries + 1] = pe
                end
            end
        elseif not try_add_dir(m) then
            -- Level 2: scan immediate subdirectories of /mem*
            local ok_m, items = pcall(raw_fs.list, m)
            if ok_m and type(items) == "table" then
                table.sort(items)
                for _, sub in ipairs(items) do
                    local sub_path = m .. "/" .. sub
                    if fs_is_dir(raw_fs, sub_path) then
                        try_add_dir(sub_path)
                    end
                end
            end
        end
    end
    return entries
end

return grub_cfg
