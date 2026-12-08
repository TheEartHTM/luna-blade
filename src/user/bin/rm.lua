local args = { ... }
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local flags, pos, stop = {}, {}, false
for _, a in ipairs(args) do
    if not stop and a == "--" then stop = true
    elseif not stop and a:sub(1, 1) == "-" and #a > 1 then
        for j = 2, #a do flags[a:sub(j, j)] = true end
    else pos[#pos + 1] = a end
end
if #pos == 0 then errln("usage: rm [-rf] <path...>") return 1 end

local function resolve_rel(p)
    if p:sub(1, 1) == "/" then return p end
    local cwd = sys.getcwd()
    return (cwd == "/" and "" or cwd) .. "/" .. p
end

local function rm_recursive(path, force)
    local st = sys.call("vfs_stat", path)
    if not st then
        if force then return true end
        return nil, "no such file or directory"
    end
    if st.kind == "dir" then
        local items = sys.call("vfs_listdir", path) or {}
        for _, e in ipairs(items) do
            if e.name ~= "." and e.name ~= ".." then
                local child = (path == "/" and "" or path) .. "/" .. e.name
                local ok, em = rm_recursive(child, force)
                if not ok then return nil, em end
            end
        end
        local ok, ec, em = sys.call("vfs_rmdir", path)
        if not ok then return nil, em or ec end
        return true
    else
        local ok, ec, em = sys.call("vfs_unlink", path)
        if not ok then return nil, em or ec end
        return true
    end
end

for _, target in ipairs(pos) do
    if flags.r or flags.R then
        local ok, em = rm_recursive(resolve_rel(target), flags.f)
        if not ok then errln("rm: " .. tostring(em)) return 1 end
    else
        local ok, ec, em = sys.call("vfs_unlink", target)
        if not ok and not flags.f then errln("rm: " .. tostring(em or ec)) return 1 end
    end
end
return 0
