-- dust - Pacman-style Package Manager for Luna OS (ERTH Ind.)
-- Operations: -S (-Sy, -Su, -Syu, -Si, -Ss, -Sc, -Scc), -R (-Rs),
--             -Q (-Qi, -Ql, -Qo, -Qe, -Qdt), -F (-Fy), -L, --noconfirm

local alpm_mod = require("src.pkg.alpm")

local args = { ... }

local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local use_local = false
local no_confirm = false
local flags = {}
local targets = {}

for _, a in ipairs(args) do
    if a == "-L" or a == "--local" then
        use_local = true
    elseif a == "--noconfirm" then
        no_confirm = true
    elseif a:sub(1, 1) == "-" then
        local f = a:sub(2)
        if f:find("L", 1, true) then
            use_local = true
            f = f:gsub("L", "")
        end
        if f ~= "" then flags[#flags + 1] = f end
    else
        targets[#targets + 1] = a
    end
end

local mode = table.concat(flags)
if mode == "" then
    outln("usage: dust [-L] [--noconfirm] <operation> [targets]")
    outln("  -Sy / -Syu / -S / -Si / -Ss / -Sc / -Scc")
    outln("  -R / -Rs  |  -Q / -Qi / -Ql / -Qo / -Qe / -Qdt  |  -Fy / -F")
    return 0
end

local function confirm(prompt)
    sys.call("fd_write", 1, prompt)
    if no_confirm then
        outln("y")
        return true
    end
    local ans = sys.call("fd_read", 0, 64)
    if not ans then return false end
    ans = ans:match("^%s*(.-)%s*$"):lower()
    return ans == "" or ans == "y" or ans == "yes"
end

local function fmt_kib(bytes)
    return ("%.2f KiB"):format((tonumber(bytes) or 0) / 1024)
end

local function join_or_none(arr)
    return (arr and #arr > 0) and table.concat(arr, "  ") or "None"
end

local function print_pkg_info(p, is_local)
    if not is_local then outln("Repository      : " .. tostring(p.repo or "core")) end
    outln("Name            : " .. p.name)
    outln("Version         : " .. p.version)
    outln("Description     : " .. p.desc_text)
    outln("URL             : " .. (p.url ~= "" and p.url or "None"))
    outln("Licenses        : " .. (p.license ~= "" and p.license or "None"))
    outln("Groups          : " .. join_or_none(p.groups))
    outln("Provides        : " .. join_or_none(p.provides))
    outln("Depends On      : " .. join_or_none(p.depends))
    if p.optdepends and #p.optdepends > 0 then
        outln("Optional Deps   : " .. p.optdepends[1])
        for i = 2, #p.optdepends do outln("                  " .. p.optdepends[i]) end
    else
        outln("Optional Deps   : None")
    end
    if is_local then
        outln("Required By     : " .. join_or_none(p.required_by))
    end
    outln("Conflicts With  : " .. join_or_none(p.conflicts))
    if not is_local then outln("Download Size   : " .. fmt_kib(p.csize)) end
    outln("Installed Size  : " .. fmt_kib(p.isize))
    outln("Packager        : " .. (p.packager ~= "" and p.packager or "Unknown"))
    outln("Build Date      : " .. (p.builddate ~= "" and p.builddate or "Unknown"))
    if is_local then
        outln("Install Date    : " .. (p.installdate ~= "" and p.installdate or "Unknown"))
        outln("Install Reason  : " .. ((p.reason == 1) and "Installed as a dependency" or "Explicitly installed"))
    else
        outln("SHA-256 Sum     : " .. tostring(p.sha256 or "None"))
    end
end

local conf_raw = sys.call("vfs_read_file", "/etc/dust.conf") or ""
local conf = alpm_mod.parse_conf(conf_raw)
local override_url = use_local and conf.local_server or nil

local io_api = {
    read_file = function(p) return sys.call("vfs_read_file", p) end,
    write_file = function(p, d, m) return sys.call("vfs_write_file", p, d, { mode = m }) end,
    mkdir = function(p, m) return sys.call("vfs_mkdir", p, m) end,
    listdir = function(p) return sys.call("vfs_listdir", p) end,
    unlink = function(p) return sys.call("vfs_unlink", p) end,
    rmdir = function(p) return sys.call("vfs_rmdir", p) end,
    stat = function(p) return sys.call("vfs_stat", p) end,
    http_get = function(url) return sys.call("net_http_get", url) end,
    clock = function() return sys.call("sys_clock") or 0 end,
    log = outln,
}

local engine = alpm_mod.new(io_api)

local function sync_repos(with_files)
    outln(":: Synchronizing package databases...")
    for _, r in ipairs(conf.repos) do
        local url = engine.repo_url(r, override_url)
        local cnt, ec, em = engine.sync(r.name, url, with_files)
        if not cnt then
            errln(("error: failed to sync '%s' from %s (%s)"):format(r.name, tostring(url), tostring(em or ec)))
            return false
        end
        outln((" %-12s %3d pkgs [##########] 100%%"):format(r.name, cnt))
    end
    return true
end

if mode:find("S", 1, true) then
    if mode:find("y", 1, true) then
        if not sync_repos(false) then return 1 end
    end

    if mode:find("c", 1, true) then
        local _, cc_count = mode:gsub("c", "")
        local clean_all = (cc_count >= 2)
        outln("Cache directory: " .. alpm_mod.CACHE_DIR)
        local msg = clean_all
            and ":: Do you want to remove ALL files from cache? [Y/n] "
            or ":: Do you want to remove all other packages from cache? [Y/n] "
        if confirm(msg) then
            local cnt, bytes = engine.clean_cache(clean_all)
            outln(("Removed %d cached packages (%s)"):format(cnt, fmt_kib(bytes)))
        end
        return 0
    end

    if mode:find("i", 1, true) then
        if #targets == 0 then errln("usage: dust -Si <pkg>") return 1 end
        for _, pkg in ipairs(targets) do
            local p = engine.info_sync(conf.repos, pkg)
            if not p then errln("error: package '" .. pkg .. "' was not found") return 1 end
            print_pkg_info(p, false)
            outln("")
        end
        return 0
    end

    if mode:find("s", 1, true) then
        local hits = engine.search(conf.repos, targets[1] or "")
        local inst = engine.list_installed()
        for _, p in ipairs(hits) do
            local tag = inst[p.name] and " [installed]" or ""
            outln(("%s/%s %s%s\n    %s"):format(p.repo, p.name, p.version, tag, p.desc_text))
        end
        return 0
    end

    local tx_plan = {}
    local seen_tx = {}
    local function add_plan(items)
        for _, item in ipairs(items) do
            if not seen_tx[item.name] then
                seen_tx[item.name] = true
                tx_plan[#tx_plan + 1] = item
            end
        end
    end

    if mode:find("u", 1, true) then
        outln(":: Starting full system upgrade...")
        local u_plan, ec_or_warn, em = engine.plan_upgrade(conf.repos)
        if not u_plan then
            errln(("error: %s (%s)"):format(tostring(em or ec_or_warn), tostring(ec_or_warn)))
            return 1
        end
        if type(ec_or_warn) == "table" then
            for _, w in ipairs(ec_or_warn) do outln("warning: " .. w) end
        end
        add_plan(u_plan)
    end

    if #targets > 0 then
        outln(":: Resolving dependencies...")
        local i_plan, ec, em = engine.plan_install(conf.repos, targets)
        if not i_plan then
            errln(("error: %s (%s)"):format(tostring(em or ec), tostring(ec)))
            return 1
        end
        add_plan(i_plan)
    end

    if (mode:find("u", 1, true) or #targets > 0) and #tx_plan == 0 then
        outln(" there is nothing to do")
        return 0
    end

    if #tx_plan > 0 then
        outln(":: Looking for conflicting packages...")
        local names, dl_total, inst_total = {}, 0, 0
        for _, item in ipairs(tx_plan) do
            names[#names + 1] = item.name .. "-" .. item.new_ver
            dl_total = dl_total + (item.dl_size or 0)
            inst_total = inst_total + (item.isize or 0)
        end
        outln(("Packages (%d) %s"):format(#tx_plan, table.concat(names, "  ")))
        outln("Total Download Size:  " .. fmt_kib(dl_total))
        outln("Total Installed Size: " .. fmt_kib(inst_total))
        if not confirm(":: Proceed with installation? [Y/n] ") then
            return 0
        end
        outln(":: Retrieving packages & checking SHA-256...")
        local opt_notes = {}
        for i, item in ipairs(tx_plan) do
            local ok, ver_or_ec, note_or_em, opts = engine.install_item(conf.repos, item, override_url)
            if not ok then
                errln(("error: %s (%s)"):format(tostring(note_or_em or ver_or_ec), tostring(ver_or_ec)))
                return 1
            end
            local verb = item.action == "upgrade" and "upgrading" or (item.action == "reinstall" and "reinstalling" or "installing")
            outln(("(%d/%d) %-12s %-12s [##########] 100%%"):format(i, #tx_plan, verb, item.name))
            if opts and #opts > 0 and not item.prev then
                opt_notes[#opt_notes + 1] = { name = item.name, opts = opts }
            end
        end
        for _, n in ipairs(opt_notes) do
            outln("Optional dependencies for " .. n.name)
            for _, od in ipairs(n.opts) do outln("    " .. od) end
        end
    end
elseif mode:find("R", 1, true) then
    if #targets == 0 then errln("error: no targets specified") return 1 end
    local recursive = mode:find("s", 1, true) ~= nil
    outln(":: Checking dependencies...")
    local r_plan, ec, em = engine.plan_remove(targets, recursive)
    if not r_plan then
        errln(("error: %s"):format(tostring(em or ec)))
        return 1
    end
    local names = {}
    for _, item in ipairs(r_plan) do names[#names + 1] = item.name .. "-" .. item.version end
    outln(("Packages (%d) %s"):format(#r_plan, table.concat(names, "  ")))
    if not confirm(":: Do you want to remove these packages? [Y/n] ") then
        return 0
    end
    outln(":: Processing package changes...")
    for i, item in ipairs(r_plan) do
        local ok, ver_or_ec, em2 = engine.remove(item.name, recursive)
        if not ok then
            errln(("error: %s"):format(tostring(em2 or ver_or_ec)))
            return 1
        end
        outln(("(%d/%d) removing %-14s [##########] 100%%"):format(i, #r_plan, item.name))
    end
elseif mode:find("F", 1, true) then
    if mode:find("y", 1, true) then
        if not sync_repos(true) then return 1 end
    end
    if #targets > 0 then
        local hits = engine.find_file(conf.repos, targets[1])
        for _, h in ipairs(hits) do
            outln(("%s/%s %s"):format(h.repo, h.pkg, h.file))
        end
    end
elseif mode:find("Q", 1, true) then
    if mode:find("i", 1, true) then
        local pkg = targets[1]
        if not pkg then errln("usage: dust -Qi <pkg>") return 1 end
        local p = engine.info_local(pkg)
        if not p then errln("error: package '" .. pkg .. "' was not found") return 1 end
        print_pkg_info(p, true)
    elseif mode:find("l", 1, true) then
        local pkg = targets[1]
        if not pkg then errln("usage: dust -Ql <pkg>") return 1 end
        local inst = engine.list_installed()
        if not inst[pkg] then errln("error: package '" .. pkg .. "' not found") return 1 end
        for _, f in ipairs(inst[pkg].files) do outln(pkg .. " /" .. f) end
    elseif mode:find("o", 1, true) then
        local p = targets[1]
        if not p then errln("usage: dust -Qo <path>") return 1 end
        local owner, ec, em = engine.query_owner(p)
        if not owner then errln(tostring(em or ec)) return 1 end
        outln(("%s is owned by %s %s"):format(p, owner.name, owner.version))
    elseif mode:find("d", 1, true) and mode:find("t", 1, true) then
        local orphans = engine.list_orphans()
        for _, p in ipairs(orphans) do outln(p.name .. " " .. p.version) end
    else
        local inst = engine.list_installed()
        local only_explicit = mode:find("e", 1, true) ~= nil
        local names = {}
        for k, p in pairs(inst) do
            if not only_explicit or (p.reason or 0) == 0 then
                names[#names + 1] = k
            end
        end
        table.sort(names)
        for _, k in ipairs(names) do outln(k .. " " .. inst[k].version) end
    end
else
    errln("dust: unknown operation -" .. mode)
    return 1
end

return 0
