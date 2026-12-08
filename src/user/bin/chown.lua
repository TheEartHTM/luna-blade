local args = { ... }
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

if #args < 2 then errln("usage: chown <uid>[:<gid>] <path>") return 1 end
local u_str, g_str = args[1]:match("^([^:]+):?(.*)$")
local uid = tonumber(u_str)
local gid = (g_str and g_str ~= "") and tonumber(g_str) or nil
if not uid then errln("chown: invalid uid") return 1 end
if not gid then
    local st = sys.call("vfs_stat", args[2])
    gid = (st and st.gid) or uid
end
local ok, ec, em = sys.call("vfs_chown", args[2], uid, gid)
if not ok then errln("chown: " .. tostring(em or ec)) return 1 end
return 0
