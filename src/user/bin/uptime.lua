local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local t = tonumber(sys.call("sys_clock")) or 0
local procs = sys.call("proc_ps") or {}
local mins = math.floor(t / 60)
local secs = t - mins * 60
outln(("up %d min, %.1f sec, %d processes"):format(mins, secs, #procs))
return 0
