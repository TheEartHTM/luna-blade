local args = { ... }
local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local me = sys.call("auth_whoami")
local target = args[1] or (me and me.user)
local old_p = ""
if me and me.euid ~= 0 then
    old_p = sys.call("fd_read", 0, { prompt = "Current password: ", mask = "*" }) or ""
end
local new_p = sys.call("fd_read", 0, { prompt = "New password: ", mask = "*" }) or ""
local conf_p = sys.call("fd_read", 0, { prompt = "Retype new password: ", mask = "*" }) or ""
if new_p ~= conf_p then
    errln("passwd: passwords do not match")
    return 1
end
local ok, ec, em = sys.call("auth_passwd", target, old_p, new_p)
if not ok then errln("passwd: " .. tostring(em or ec)) return 1 end
outln("passwd: password updated successfully")
return 0
