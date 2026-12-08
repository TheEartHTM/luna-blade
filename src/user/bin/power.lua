local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end
local p, ec, em = sys.call("pwr_status")
if not p then errln("power: " .. tostring(em or ec)) return 1 end
outln(("Power: %s | Voltage: %.1fV"):format(p.has_power and "ON" or "OFF", p.volts or 0))
if p.bus then
    outln(("Bus: load=%.1fW / cap=%.1fW (headroom=%.1fW)"):format(
        p.bus.load or 0, p.bus.capacity or 0, p.bus.headroom or 0
    ))
end
return 0
