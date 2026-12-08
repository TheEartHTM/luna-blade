-- Luna OS / ERTH Ind.
-- dust Package Engine (libalpm-style sync/local/files databases, vercmp,
-- groups, provides, conflicts, file-conflict checks, %BACKUP% .pacnew/.pacsave,
-- install reason & orphan removal, SHA-256 cache, and .INSTALL hooks).

local desc = require("src.pkg.desc")
local archive = require("src.pkg.archive")
local sha256 = require("src.security.sha256")
local errno = require("src.core.errno")

local alpm = {}

alpm.SYNC_DIR = "/var/lib/dust/sync"
alpm.LOCAL_DIR = "/var/lib/dust/local"
alpm.CACHE_DIR = "/var/cache/dust/pkg"

local function split_evr(v)
    local s = tostring(v or "0")
    local epoch, rest = s:match("^(%d+):(.+)$")
    epoch = tonumber(epoch) or 0
    rest = rest or s
    local ver, rel = rest:match("^(.+)%-([^%-]+)$")
    if not ver then ver = rest end
    return epoch, ver, rel
end

local function cmp_segments(a, b)
    if a == b then return 0 end
    local i, j, na, nb = 1, 1, #a, #b
    while i <= na or j <= nb do
        while i <= na and not a:sub(i, i):match("[%w]") do i = i + 1 end
        while j <= nb and not b:sub(j, j):match("[%w]") do j = j + 1 end
        if i > na and j > nb then return 0 end
        if i > na then return -1 end
        if j > nb then return 1 end
        local is_num_a = a:sub(i, i):match("%d") ~= nil
        local is_num_b = b:sub(j, j):match("%d") ~= nil
        local sa, sb
        if is_num_a then
            sa = a:match("^%d+", i); i = i + #sa
        else
            sa = a:match("^%a+", i); i = i + #sa
        end
        if is_num_b then
            sb = b:match("^%d+", j); j = j + #sb
        else
            sb = b:match("^%a+", j); j = j + #sb
        end
        if is_num_a ~= is_num_b then
            return is_num_a and 1 or -1
        elseif is_num_a then
            local x, y = tonumber(sa), tonumber(sb)
            if x ~= y then return x < y and -1 or 1 end
        else
            if sa ~= sb then return sa < sb and -1 or 1 end
        end
    end
    return 0
end

function alpm.vercmp(a, b)
    if a == b then return 0 end
    local ea, va, ra = split_evr(a)
    local eb, vb, rb = split_evr(b)
    if ea ~= eb then return ea < eb and -1 or 1 end
    local cv = cmp_segments(va, vb)
    if cv ~= 0 then return cv end
    if ra == rb then return 0 end
    if not ra then return -1 end
    if not rb then return 1 end
    return cmp_segments(ra, rb)
end

function alpm.parse_conf(text)
    local conf = {
        repos = {},
        local_server = "http://127.0.0.1:8787",
    }
    local cur_section = nil
    for raw in tostring(text or ""):gmatch("[^\r\n]+") do
        local line = raw:gsub("#.*$", ""):match("^%s*(.-)%s*$")
        if line ~= "" then
            local sec = line:match("^%[([%w_%-]+)%]$")
            if sec then
                cur_section = sec
                if sec ~= "options" then
                    conf.repos[#conf.repos + 1] = { name = sec }
                end
            else
                local k, v = line:match("^([%w_]+)%s*=%s*(.+)$")
                if k then
                    if cur_section == "options" or not cur_section then
                        if k == "LocalServer" then conf.local_server = v end
                    else
                        local r = conf.repos[#conf.repos]
                        if k == "Server" then r.server = v end
                    end
                end
            end
        end
    end
    if #conf.repos == 0 then
        local base = conf.local_server:gsub("/$", "")
        conf.repos[1] = { name = "core", server = base .. "/core" }
        conf.repos[2] = { name = "extra", server = base .. "/extra" }
    end
    return conf
end

local function parse_pkg_desc(raw, extra)
    local d = desc.parse(raw)
    local name = desc.get(d, "NAME")
    if not name then return nil end
    local tbl = {
        name = name,
        version = desc.get(d, "VERSION") or "0",
        desc_text = desc.get(d, "DESC") or "",
        filename = desc.get(d, "FILENAME"),
        csize = tonumber(desc.get(d, "CSIZE")) or 0,
        isize = tonumber(desc.get(d, "ISIZE")) or 0,
        sha256 = desc.get(d, "SHA256SUM"),
        url = desc.get(d, "URL") or "",
        license = desc.get(d, "LICENSE") or "",
        builddate = desc.get(d, "BUILDDATE") or "",
        packager = desc.get(d, "PACKAGER") or "",
        groups = desc.get_list(d, "GROUPS"),
        depends = desc.get_list(d, "DEPENDS"),
        optdepends = desc.get_list(d, "OPTDEPENDS"),
        conflicts = desc.get_list(d, "CONFLICTS"),
        provides = desc.get_list(d, "PROVIDES"),
        replaces = desc.get_list(d, "REPLACES"),
        backup = desc.get_list(d, "BACKUP"),
        reason = tonumber(desc.get(d, "REASON")) or 0,
        installdate = desc.get(d, "INSTALLDATE") or "",
        raw_desc = raw,
    }
    if extra then
        for k, v in pairs(extra) do tbl[k] = v end
    end
    return tbl
end

function alpm.new(io_api)
    local engine = {}

    local function mkdir_p(path)
        local cur = ""
        for seg in path:gmatch("[^/]+") do
            cur = cur .. "/" .. seg
            if not io_api.stat(cur) then
                io_api.mkdir(cur, 493)
            end
        end
    end

    local function ensure_dirs(repo)
        mkdir_p(alpm.SYNC_DIR .. "/" .. (repo or "core"))
        mkdir_p(alpm.LOCAL_DIR)
    end

    local function repo_base_url(r, override_server)
        if override_server then
            return override_server:gsub("/$", "") .. "/" .. r.name
        end
        return (r.server or ""):gsub("/$", "")
    end

    function engine.repo_url(r, override_server)
        return repo_base_url(r, override_server)
    end

    function engine.sync(repo, server_url, sync_files_db)
        ensure_dirs(repo)
        local base = server_url:gsub("/$", "")
        local db_url = base .. "/" .. repo .. ".db"
        local blob, ec, em = io_api.http_get(db_url)
        if not blob then return nil, ec or errno.EIO, em or ("failed to fetch " .. db_url) end

        local entries, aec, aem = archive.unpack(blob)
        if not entries then return nil, aec, aem end

        local repo_dir = alpm.SYNC_DIR .. "/" .. repo
        local old_items = io_api.listdir(repo_dir)
        if old_items then
            for _, old in ipairs(old_items) do
                if old.name ~= "." and old.name ~= ".." then
                    local od = repo_dir .. "/" .. old.name
                    io_api.unlink(od .. "/desc")
                    io_api.unlink(od .. "/files")
                    io_api.rmdir(od)
                end
            end
        end
        local synced = 0
        for _, e in ipairs(entries) do
            local dir, fname = e.path:match("^([^/]+)/([^/]+)$")
            if dir and fname == "desc" then
                mkdir_p(repo_dir .. "/" .. dir)
                io_api.write_file(repo_dir .. "/" .. dir .. "/desc", e.data, 420)
                synced = synced + 1
            end
        end

        if sync_files_db then
            local f_blob = io_api.http_get(base .. "/" .. repo .. ".files")
            if f_blob then
                local f_entries = archive.unpack(f_blob)
                if f_entries then
                    for _, e in ipairs(f_entries) do
                        local dir, fname = e.path:match("^([^/]+)/([^/]+)$")
                        if dir and fname == "files" then
                            mkdir_p(repo_dir .. "/" .. dir)
                            io_api.write_file(repo_dir .. "/" .. dir .. "/files", e.data, 420)
                        end
                    end
                end
            end
        end

        return synced
    end

    local function list_sync_packages(repo)
        local dir = alpm.SYNC_DIR .. "/" .. repo
        local items = io_api.listdir(dir)
        if not items then return {} end
        local pkgs = {}
        for _, e in ipairs(items) do
            if e.name ~= "." and e.name ~= ".." then
                local raw = io_api.read_file(dir .. "/" .. e.name .. "/desc")
                if raw then
                    local p = parse_pkg_desc(raw, { repo = repo, dir_name = e.name })
                    if p then pkgs[p.name] = p end
                end
            end
        end
        return pkgs
    end

    function engine.list_installed()
        local items = io_api.listdir(alpm.LOCAL_DIR)
        if not items then return {} end
        local out = {}
        for _, e in ipairs(items) do
            if e.name ~= "." and e.name ~= ".." then
                local raw = io_api.read_file(alpm.LOCAL_DIR .. "/" .. e.name .. "/desc")
                if raw then
                    local fraw = io_api.read_file(alpm.LOCAL_DIR .. "/" .. e.name .. "/files")
                    local ftbl = fraw and desc.get_list(desc.parse(fraw), "FILES") or {}
                    local p = parse_pkg_desc(raw, { dir_name = e.name, files = ftbl })
                    if p then out[p.name] = p end
                end
            end
        end
        return out
    end

    function engine.search(repos, query)
        local hits = {}
        local q = tostring(query or ""):lower()
        for _, r in ipairs(repos) do
            local pkgs = list_sync_packages(r.name)
            for _, p in pairs(pkgs) do
                if q == "" or p.name:lower():find(q, 1, true) or p.desc_text:lower():find(q, 1, true) then
                    hits[#hits + 1] = p
                end
            end
        end
        table.sort(hits, function(a, b) return a.name < b.name end)
        return hits
    end

    function engine.find_file(repos, query)
        local q = tostring(query or ""):lower():gsub("^/", "")
        local hits = {}
        for _, r in ipairs(repos) do
            local dir = alpm.SYNC_DIR .. "/" .. r.name
            local items = io_api.listdir(dir) or {}
            for _, e in ipairs(items) do
                if e.name ~= "." and e.name ~= ".." then
                    local fraw = io_api.read_file(dir .. "/" .. e.name .. "/files")
                    if fraw then
                        local flist = desc.get_list(desc.parse(fraw), "FILES")
                        for _, fp in ipairs(flist) do
                            if fp:lower():find(q, 1, true) then
                                hits[#hits + 1] = { repo = r.name, pkg = e.name, file = "/" .. fp }
                            end
                        end
                    end
                end
            end
        end
        table.sort(hits, function(a, b) return a.pkg < b.pkg end)
        return hits
    end

    local function build_sync_map(repos)
        local sync_map, provides_map, groups_map = {}, {}, {}
        for _, r in ipairs(repos) do
            local pkgs = list_sync_packages(r.name)
            for name, p in pairs(pkgs) do
                if not sync_map[name] then
                    p._repo = r
                    sync_map[name] = p
                    for _, prov in ipairs(p.provides or {}) do
                        if not provides_map[prov] then provides_map[prov] = p end
                    end
                    for _, grp in ipairs(p.groups or {}) do
                        groups_map[grp] = groups_map[grp] or {}
                        groups_map[grp][#groups_map[grp] + 1] = name
                    end
                end
            end
        end
        for _, g_list in pairs(groups_map) do table.sort(g_list) end
        return sync_map, provides_map, groups_map
    end

    function engine.info_sync(repos, pkg_name)
        local sync_map, provides_map = build_sync_map(repos)
        return sync_map[pkg_name] or provides_map[pkg_name]
    end

    function engine.info_local(pkg_name)
        local installed = engine.list_installed()
        local p = installed[pkg_name]
        if not p then return nil end
        local req_by = {}
        for other_name, other in pairs(installed) do
            if other_name ~= pkg_name then
                for _, dep in ipairs(other.depends or {}) do
                    if dep == pkg_name then req_by[#req_by + 1] = other_name end
                end
            end
        end
        table.sort(req_by)
        p.required_by = req_by
        return p
    end

    local function run_hook(script_text, hook_name, new_ver, old_ver)
        if type(script_text) ~= "string" or script_text == "" then return end
        local log_fn = io_api.log or print
        local env = {
            print = function(...)
                local parts = {}
                for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
                log_fn(table.concat(parts, "\t"))
            end,
            pairs = pairs, ipairs = ipairs, tonumber = tonumber, tostring = tostring,
            type = type, math = math, string = string, table = table,
        }
        local loader = loadstring or load
        local fn
        if setfenv then
            fn = loader(script_text, "=.INSTALL")
            if fn then setfenv(fn, env) end
        else
            fn = load(script_text, "=.INSTALL", "t", env)
        end
        if not fn then return end
        local ok, hooks = pcall(fn)
        if ok and type(hooks) == "table" and type(hooks[hook_name]) == "function" then
            pcall(hooks[hook_name], new_ver, old_ver, env.print)
        end
    end

    local function is_cached_valid(target)
        local cpath = alpm.CACHE_DIR .. "/" .. target.filename
        local cached = io_api.read_file(cpath)
        if not cached then return nil end
        if target.sha256 and target.sha256 ~= "" and sha256.digest_hex(cached) ~= target.sha256 then
            return nil
        end
        return cached
    end

    local function fetch_pkg(target, override_server, target_repo)
        local cached = is_cached_valid(target)
        if cached then return cached, true end
        local base_url = repo_base_url(target_repo, override_server)
        local pkg_url = base_url .. "/" .. target.filename
        local pkg_blob, hec, hem = io_api.http_get(pkg_url)
        if not pkg_blob then
            return nil, hec or errno.EIO, hem or ("download failed: " .. pkg_url)
        end
        if target.sha256 and target.sha256 ~= "" then
            local actual = sha256.digest_hex(pkg_blob)
            if actual ~= target.sha256 then
                return nil, errno.EIO, ("SHA256 mismatch for %s (got %s)"):format(target.name, actual:sub(1, 12))
            end
        end
        mkdir_p(alpm.CACHE_DIR)
        io_api.write_file(alpm.CACHE_DIR .. "/" .. target.filename, pkg_blob, 420)
        return pkg_blob, false
    end

    function engine.plan_install(repos, pkg_names)
        local installed = engine.list_installed()
        local sync_map, provides_map, groups_map = build_sync_map(repos)
        local plan, visiting, seen = {}, {}, {}

        local function visit(raw_name, is_dep)
            if groups_map[raw_name] and not is_dep then
                for _, member in ipairs(groups_map[raw_name]) do
                    local ok, ec, em = visit(member, false)
                    if not ok then return nil, ec, em end
                end
                return true
            end
            local target = sync_map[raw_name] or provides_map[raw_name]
            local name = target and target.name or raw_name
            if seen[name] or visiting[name] then return true end
            visiting[name] = true
            local prev = installed[name]
            if not target then
                if prev and is_dep then seen[name] = true; visiting[name] = nil; return true end
                return nil, errno.ENOENT, "target not found: " .. raw_name .. " (run dust -Sy)"
            end
            if is_dep and prev and alpm.vercmp(prev.version, target.version) >= 0 then
                seen[name] = true; visiting[name] = nil; return true
            end
            for _, dep in ipairs(target.depends or {}) do
                local ok, ec, em = visit(dep, true)
                if not ok then return nil, ec, em end
            end
            visiting[name] = nil
            seen[name] = true

            -- Check %CONFLICTS% against installed packages not being replaced
            for _, c_name in ipairs(target.conflicts or {}) do
                if c_name ~= name and installed[c_name] then
                    return nil, errno.EEXIST, name .. " and " .. c_name .. " are in conflict"
                end
            end
            for inst_name, inst_p in pairs(installed) do
                if inst_name ~= name then
                    for _, c_name in ipairs(inst_p.conflicts or {}) do
                        if c_name == name then
                            return nil, errno.EEXIST, name .. " and " .. inst_name .. " are in conflict"
                        end
                    end
                end
            end

            local action = "install"
            if prev then
                action = (alpm.vercmp(target.version, prev.version) == 0) and "reinstall" or "upgrade"
            end
            plan[#plan + 1] = {
                name = name, target = target, repo = target._repo,
                prev = prev, action = action, is_dep = is_dep,
                old_ver = prev and prev.version or nil, new_ver = target.version,
                csize = target.csize or 0, isize = target.isize or 0,
                dl_size = is_cached_valid(target) and 0 or (target.csize or 0),
            }
            return true
        end

        for _, n in ipairs(pkg_names) do
            local ok, ec, em = visit(n, false)
            if not ok then return nil, ec, em end
        end
        return plan
    end

    function engine.plan_upgrade(repos)
        local installed = engine.list_installed()
        local sync_map = build_sync_map(repos)
        local names, warnings = {}, {}
        for name, info in pairs(installed) do
            local sp = sync_map[name]
            if sp then
                local cmp = alpm.vercmp(sp.version, info.version)
                if cmp > 0 then
                    names[#names + 1] = name
                elseif cmp < 0 then
                    warnings[#warnings + 1] = ("%s: local (%s) is newer than %s (%s)"):format(name, info.version, sp.repo, sp.version)
                end
            end
        end
        table.sort(names)
        if #names == 0 then return {}, warnings end
        local plan, ec, em = engine.plan_install(repos, names)
        if not plan then return nil, ec, em end
        return plan, warnings
    end

    function engine.list_orphans()
        local installed = engine.list_installed()
        local required = {}
        for _, p in pairs(installed) do
            for _, d in ipairs(p.depends or {}) do required[d] = true end
        end
        local orphans = {}
        for name, p in pairs(installed) do
            if (p.reason or 0) == 1 and not required[name] then
                orphans[#orphans + 1] = p
            end
        end
        table.sort(orphans, function(a, b) return a.name < b.name end)
        return orphans
    end

    function engine.plan_remove(pkg_names, recursive)
        local installed = engine.list_installed()
        local rm_set = {}
        local order = {}
        for _, n in ipairs(pkg_names) do
            if not installed[n] then return nil, errno.ENOENT, "package not installed: " .. n end
            if not rm_set[n] then
                rm_set[n] = true
                order[#order + 1] = n
            end
        end

        if recursive then
            local changed = true
            while changed do
                changed = false
                for _, n in ipairs(order) do
                    local p = installed[n]
                    for _, dep in ipairs(p.depends or {}) do
                        local dp = installed[dep]
                        if dp and (dp.reason or 0) == 1 and not rm_set[dep] then
                            local still_needed = false
                            for other_name, other in pairs(installed) do
                                if not rm_set[other_name] then
                                    for _, od in ipairs(other.depends or {}) do
                                        if od == dep then still_needed = true; break end
                                    end
                                end
                                if still_needed then break end
                            end
                            if not still_needed then
                                rm_set[dep] = true
                                order[#order + 1] = dep
                                changed = true
                            end
                        end
                    end
                end
            end
        end

        for other_name, other in pairs(installed) do
            if not rm_set[other_name] then
                for _, dep in ipairs(other.depends or {}) do
                    if rm_set[dep] then
                        return nil, errno.EBUSY, dep .. " is required by " .. other_name
                    end
                end
            end
        end

        local plan = {}
        for _, n in ipairs(order) do
            local t = installed[n]
            plan[#plan + 1] = { name = n, target = t, version = t.version }
        end
        return plan
    end

    function engine.clean_cache(clean_all)
        local items = io_api.listdir(alpm.CACHE_DIR)
        if not items then return 0, 0 end
        local keep = {}
        if not clean_all then
            for _, p in pairs(engine.list_installed()) do
                keep[p.name .. "-" .. p.version .. ".dust.pkg"] = true
            end
        end
        local count, bytes = 0, 0
        for _, e in ipairs(items) do
            if e.name ~= "." and e.name ~= ".." and not keep[e.name] then
                local p = alpm.CACHE_DIR .. "/" .. e.name
                local st = io_api.stat(p)
                bytes = bytes + (st and tonumber(st.size) or 0)
                io_api.unlink(p)
                count = count + 1
            end
        end
        return count, bytes
    end

    local function install_single(repos, pkg_name, override_server, is_dep)
        local installed = engine.list_installed()
        local prev = installed[pkg_name]
        local sync_map, provides_map = build_sync_map(repos)
        local target = sync_map[pkg_name] or provides_map[pkg_name]
        if not target then
            if prev then return true, "already installed (local)" end
            return nil, errno.ENOENT, "target not found: " .. pkg_name .. " (run dust -Sy)"
        end
        pkg_name = target.name
        prev = installed[pkg_name]
        if prev and is_dep and alpm.vercmp(prev.version, target.version) == 0 then
            return true, "already up to date (" .. prev.version .. ")"
        end

        local pkg_blob, hec, hem = fetch_pkg(target, override_server, target._repo)
        if not pkg_blob then return nil, hec, hem end

        local entries, aec, aem = archive.unpack(pkg_blob)
        if not entries then return nil, aec, aem end

        -- File conflict check against other installed packages
        local owner_map = {}
        for other_name, other in pairs(installed) do
            if other_name ~= pkg_name then
                for _, rel in ipairs(other.files or {}) do
                    owner_map[rel] = other_name
                end
            end
        end
        for _, e in ipairs(entries) do
            if e.path ~= ".PKGINFO" and e.path ~= ".INSTALL" then
                local rel = e.path:gsub("^/", "")
                if owner_map[rel] then
                    return nil, errno.EEXIST, ("conflicting files: /%s exists in filesystem (owned by %s)"):format(rel, owner_map[rel])
                end
            end
        end

        local backup_set = {}
        for _, b in ipairs(target.backup or {}) do backup_set[b:gsub("^/", "")] = true end

        local install_script
        for _, e in ipairs(entries) do
            if e.path == ".INSTALL" then install_script = e.data break end
        end
        if install_script then
            run_hook(install_script, prev and "pre_upgrade" or "pre_install", target.version, prev and prev.version)
        end

        local installed_files, installed_set = {}, {}
        local log_fn = io_api.log or function() end
        for _, e in ipairs(entries) do
            if e.path ~= ".PKGINFO" and e.path ~= ".INSTALL" then
                local rel = e.path:gsub("^/", "")
                local dst = "/" .. rel
                local parent = dst:match("^(.*)/[^/]+$")
                if parent and parent ~= "" then mkdir_p(parent) end

                if backup_set[rel] and io_api.stat(dst) then
                    local cur = io_api.read_file(dst)
                    if cur ~= nil and cur ~= e.data then
                        local pacnew = dst .. ".pacnew"
                        io_api.write_file(pacnew, e.data, e.mode or 420)
                        log_fn("warning: " .. dst .. " installed as " .. pacnew)
                    end
                else
                    local wok, wec, wem = io_api.write_file(dst, e.data, e.mode or 420)
                    if not wok then return nil, wec, wem end
                end
                installed_files[#installed_files + 1] = rel
                installed_set[rel] = true
            end
        end

        if prev then
            local old_dir = alpm.LOCAL_DIR .. "/" .. prev.dir_name
            for _, rel in ipairs(prev.files or {}) do
                if not installed_set[rel] then
                    io_api.unlink("/" .. rel:gsub("^/", ""))
                end
            end
            if prev.dir_name ~= target.dir_name then
                io_api.unlink(old_dir .. "/desc")
                io_api.unlink(old_dir .. "/files")
                io_api.unlink(old_dir .. "/install")
                io_api.rmdir(old_dir)
            end
        end

        local reason = prev and (prev.reason or 0) or (is_dep and 1 or 0)
        local install_ts = tostring(io_api.clock and math.floor(io_api.clock()) or os.time())
        local local_desc = target.raw_desc
            .. "\n%REASON%\n" .. tostring(reason) .. "\n"
            .. "\n%INSTALLDATE%\n" .. install_ts .. "\n"

        local ldir = alpm.LOCAL_DIR .. "/" .. target.dir_name
        mkdir_p(ldir)
        io_api.write_file(ldir .. "/desc", local_desc, 420)
        io_api.write_file(ldir .. "/files", desc.encode({ FILES = installed_files }, { "FILES" }), 420)
        if install_script then
            io_api.write_file(ldir .. "/install", install_script, 420)
            run_hook(install_script, prev and "post_upgrade" or "post_install", target.version, prev and prev.version)
        else
            io_api.unlink(ldir .. "/install")
        end
        return true, target.version, prev and ("upgraded from " .. prev.version) or nil, target.optdepends
    end

    function engine.install(repos, pkg_name, override_server, visiting)
        local plan, ec, em = engine.plan_install(repos, { pkg_name })
        if not plan then return nil, ec, em end
        for _, item in ipairs(plan) do
            local ok, v, note, opts = install_single(repos, item.name, override_server, item.is_dep)
            if not ok then return nil, v, note end
            if item.name == pkg_name then return true, v, note, opts end
        end
        return true, pkg_name
    end

    function engine.install_item(repos, item, override_server)
        return install_single(repos, item.name, override_server, item.is_dep)
    end

    function engine.upgrade(repos, override_server)
        local plan, ec, em = engine.plan_upgrade(repos)
        if not plan then return nil, ec, em end
        local upgraded = {}
        for _, item in ipairs(plan) do
            local ok, v, note = install_single(repos, item.name, override_server, item.is_dep)
            if not ok then return nil, v, note end
            upgraded[#upgraded + 1] = item
        end
        return upgraded
    end

    function engine.remove(pkg_name, skip_dep_check)
        local installed = engine.list_installed()
        local target = installed[pkg_name]
        if not target then
            return nil, errno.ENOENT, "package not installed: " .. pkg_name
        end

        if not skip_dep_check then
            for other_name, other in pairs(installed) do
                if other_name ~= pkg_name then
                    for _, dep in ipairs(other.depends or {}) do
                        if dep == pkg_name then
                            return nil, errno.EBUSY, pkg_name .. " is required by " .. other_name
                        end
                    end
                end
            end
        end

        local ldir = alpm.LOCAL_DIR .. "/" .. target.dir_name
        local install_script = io_api.read_file(ldir .. "/install")
        if install_script then
            run_hook(install_script, "pre_remove", target.version)
        end

        local backup_set = {}
        for _, b in ipairs(target.backup or {}) do backup_set[b:gsub("^/", "")] = true end
        local log_fn = io_api.log or function() end

        for _, rel in ipairs(target.files or {}) do
            local dst = "/" .. rel
            if backup_set[rel] and io_api.stat(dst) then
                local data = io_api.read_file(dst)
                if data then
                    io_api.write_file(dst .. ".pacsave", data, 420)
                    log_fn("warning: " .. dst .. " saved as " .. dst .. ".pacsave")
                end
            end
            io_api.unlink(dst)
        end
        io_api.unlink(ldir .. "/desc")
        io_api.unlink(ldir .. "/files")
        io_api.unlink(ldir .. "/install")
        io_api.rmdir(ldir)
        if install_script then
            run_hook(install_script, "post_remove", target.version)
        end
        return true, target.version
    end

    function engine.query_owner(path)
        local rel = tostring(path or ""):gsub("^/", "")
        local installed = engine.list_installed()
        for _, p in pairs(installed) do
            for _, f in ipairs(p.files or {}) do
                if f == rel then return p end
            end
        end
        return nil, errno.ENOENT, "no package owns " .. path
    end

    return engine
end

return alpm
