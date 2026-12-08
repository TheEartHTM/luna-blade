local args = { ... }
local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local u = sys.call("sys_uname")
if args[1] == "-a" then
    outln(("%s %s %s %s (%s)"):format(u.sysname, u.nodename, u.release, u.machine, u.vendor))
else
    outln(u.sysname)
end
return 0
