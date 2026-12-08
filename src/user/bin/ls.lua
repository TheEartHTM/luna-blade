local args = { ... }
local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local flags, pos, stop = {}, {}, false
for _, a in ipairs(args) do
    if not stop and a == "--" then stop = true
    elseif not stop and a:sub(1, 1) == "-" and #a > 1 then
        for j = 2, #a do flags[a:sub(j, j)] = true end
    else pos[#pos + 1] = a end
end
if #pos == 0 then pos = { sys.getcwd() } end

local function fmt_mode(kind, m)
    local t = (kind == 2 or kind == "dir") and "d" or ((kind == 3 or kind == "symlink") and "l" or "-")
    local mode = tonumber(m) or ((t == "d") and 493 or 420)
    local function tri(sh)
        local v = math.floor(mode / (2 ^ sh)) % 8
        return ((math.floor(v / 4) % 2 == 1) and "r" or "-")
            .. ((math.floor(v / 2) % 2 == 1) and "w" or "-")
            .. ((v % 2 == 1) and "x" or "-")
    end
    return t .. tri(6) .. tri(3) .. tri(0)
end

local function fmt_human(bytes)
    local n = tonumber(bytes) or 0
    if n >= 1048576 then return ("%.1fM"):format(n / 1048576) end
    if n >= 1024 then return ("%.1fK"):format(n / 1024) end
    return tostring(n) .. "B"
end

local function list_dir(target, show_hdr)
    local st_t = sys.call("vfs_stat", target)
    if st_t and st_t.kind == "file" then
        if flags.l then
            local sz = flags.h and fmt_human(st_t.size) or tostring(st_t.size or 0)
            outln(("%s %4d %4d %7s %s"):format(fmt_mode("file", st_t.mode), st_t.uid or 0, st_t.gid or 0, sz, target))
        else
            outln(target)
        end
        return true
    end
    local list, ec, em = sys.call("vfs_listdir", target)
    if not list then errln("ls: " .. tostring(em or ec)) return false end
    if show_hdr then outln(target .. ":") end
    local entries, subdirs = {}, {}
    for _, e in ipairs(list) do
        local is_dot = (e.name == "." or e.name == "..")
        local hidden = e.name:sub(1, 1) == "."
        if flags.a or (flags.A and not is_dot) or (not hidden) then
            entries[#entries + 1] = e
            if flags.R and e.kind == 2 and not is_dot then
                subdirs[#subdirs + 1] = (target == "/" and "" or target) .. "/" .. e.name
            end
        end
    end
    table.sort(entries, function(a, b) return a.name < b.name end)
    if flags.l then
        for _, e in ipairs(entries) do
            local full = (target == "/" and "" or target) .. "/" .. e.name
            local st = sys.call("vfs_stat", full) or {}
            local sz = flags.h and fmt_human(st.size or e.size) or tostring(st.size or e.size or 0)
            local disp = (e.kind == 2) and (e.name .. "/") or e.name
            outln(("%s %4d %4d %7s %s"):format(fmt_mode(e.kind, st.mode), st.uid or 0, st.gid or 0, sz, disp))
        end
    else
        local names = {}
        for _, e in ipairs(entries) do
            names[#names + 1] = (e.kind == 2) and (e.name .. "/") or e.name
        end
        if flags["1"] then
            for _, nm in ipairs(names) do outln(nm) end
        else
            outln(table.concat(names, "  "))
        end
    end
    if flags.R then
        table.sort(subdirs)
        for _, sd in ipairs(subdirs) do outln("") list_dir(sd, true) end
    end
    return true
end

local ok_all = true
for idx, t in ipairs(pos) do
    if not list_dir(t, #pos > 1 or flags.R) then ok_all = false end
    if idx < #pos then outln("") end
end
return ok_all and 0 or 1
