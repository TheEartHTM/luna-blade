local args = { ... }
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local flags, pos, stop = {}, {}, false
for _, a in ipairs(args) do
    if not stop and a == "--" then stop = true
    elseif not stop and a:sub(1, 1) == "-" and #a > 1 then
        for j = 2, #a do flags[a:sub(j, j)] = true end
    else pos[#pos + 1] = a end
end
if #pos < 2 then errln("usage: cp [-r] <src...> <dst>") return 1 end

local function join(dir, name) return (dir == "/" and "" or dir) .. "/" .. name end
local function basename(p) return p:match("([^/]+)$") or p end

local function copy_item(src, dst)
    local st, ec, em = sys.call("vfs_stat", src)
    if not st then errln("cp: " .. src .. ": " .. tostring(em or ec)) return false end
    local st_dst = sys.call("vfs_stat", dst)
    local target = (st_dst and st_dst.kind == "dir") and join(dst, basename(src)) or dst
    if st.kind == "dir" then
        if not (flags.r or flags.R) then errln("cp: -r not specified; omitting directory '" .. src .. "'") return false end
        if not sys.call("vfs_stat", target) then
            local ok, ec2, em2 = sys.call("vfs_mkdir", target, st.mode)
            if not ok then errln("cp: " .. tostring(em2 or ec2)) return false end
        end
        local items = sys.call("vfs_listdir", src) or {}
        for _, e in ipairs(items) do
            if e.name ~= "." and e.name ~= ".." then
                if not copy_item(join(src, e.name), join(target, e.name)) then return false end
            end
        end
        return true
    end
    local data, ec3, em3 = sys.call("vfs_read_file", src)
    if not data then errln("cp: " .. tostring(em3 or ec3)) return false end
    local ok, ec4, em4 = sys.call("vfs_write_file", target, data, { mode = st.mode })
    if not ok then errln("cp: " .. tostring(em4 or ec4)) return false end
    return true
end

local dst = pos[#pos]
local ok_all = true
for i = 1, #pos - 1 do
    if not copy_item(pos[i], dst) then ok_all = false end
end
return ok_all and 0 or 1
