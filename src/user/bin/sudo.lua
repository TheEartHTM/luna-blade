local args = { ... }
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

if #args < 1 then errln("usage: sudo <cmd...>") return 1 end
local me = sys.call("auth_whoami")
local pass = ""
if me and me.euid ~= 0 then
    pass = sys.call("fd_read", 0, { prompt = "[sudo] password for " .. me.user .. ": ", mask = "*" }) or ""
end
local pid, ec, em = sys.call("auth_sudo", pass, table.concat(args, " "))
if not pid then errln("sudo: " .. tostring(em or ec)) return 1 end
return sys.call("proc_waitpid", pid) or 0
