local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local list = sys.call("proc_ps")
outln("PID   PPID  UID   STATE    NAME")
for _, p in ipairs(list) do
    outln(("%-5d %-5d %-5d %-8s %s"):format(p.pid, p.ppid, p.uid, p.state, p.name))
end
return 0
