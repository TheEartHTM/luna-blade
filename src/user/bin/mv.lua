local args = { ... }
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local pos = {}
for _, a in ipairs(args) do
    if a:sub(1, 1) ~= "-" or a == "-" then pos[#pos + 1] = a end
end
if #pos < 2 then errln("usage: mv <src...> <dst>") return 1 end

local function join(dir, name) return (dir == "/" and "" or dir) .. "/" .. name end
local function basename(p) return p:match("([^/]+)$") or p end

local function move_item(src, dst)
    local st, ec, em = sys.call("vfs_stat", src)
    if not st then errln("mv: " .. src .. ": " .. tostring(em or ec)) return false end
    local st_dst = sys.call("vfs_stat", dst)
    local target = (st_dst and st_dst.kind == "dir") and join(dst, basename(src)) or dst
    if st.kind == "dir" then
        if not sys.call("vfs_stat", target) then
            local ok, ec2, em2 = sys.call("vfs_mkdir", target, st.mode)
            if not ok then errln("mv: " .. tostring(em2 or ec2)) return false end
        end
        local items = sys.call("vfs_listdir", src) or {}
        for _, e in ipairs(items) do
            if e.name ~= "." and e.name ~= ".." then
                if not move_item(join(src, e.name), join(target, e.name)) then return false end
            end
        end
        local ok, ec3, em3 = sys.call("vfs_rmdir", src)
        if not ok then errln("mv: " .. tostring(em3 or ec3)) return false end
        return true
    end
    local data, ec4, em4 = sys.call("vfs_read_file", src)
    if not data then errln("mv: " .. tostring(em4 or ec4)) return false end
    local ok, ec5, em5 = sys.call("vfs_write_file", target, data, { mode = st.mode })
    if not ok then errln("mv: " .. tostring(em5 or ec5)) return false end
    local ok2, ec6, em6 = sys.call("vfs_unlink", src)
    if not ok2 then errln("mv: " .. tostring(em6 or ec6)) return false end
    return true
end

local dst = pos[#pos]
local ok_all = true
for i = 1, #pos - 1 do
    if not move_item(pos[i], dst) then ok_all = false end
end
return ok_all and 0 or 1
