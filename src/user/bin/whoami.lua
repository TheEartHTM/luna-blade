local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local me = sys.call("auth_whoami")
outln(me and me.user or tostring(sys.geteuid()))
return 0
