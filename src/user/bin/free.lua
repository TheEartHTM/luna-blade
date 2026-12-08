local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end

local p = sys.call("pwr_status") or {}
local procs = sys.call("proc_ps") or {}
outln("Luna System Resources:")
outln(("  Processes : %d running/sleeping"):format(#procs))
if p.bus then
    outln(("  Power Bus : %.1fW used / %.1fW cap (%.1fW free)"):format(
        p.bus.load or 0, p.bus.capacity or 0, p.bus.headroom or 0
    ))
end
return 0
