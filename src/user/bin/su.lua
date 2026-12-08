local args = { ... }
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local target = args[1] or "root"
local me = sys.call("auth_whoami")
local pass = ""
if me and me.euid ~= 0 then
    pass = sys.call("fd_read", 0, { prompt = "Password: ", mask = "*" }) or ""
end
local pid, ec, em = sys.call("auth_su", target, pass)
if not pid then errln("su: " .. tostring(em or ec)) return 1 end
return sys.call("proc_waitpid", pid) or 0
