-- systemctl - Control the Luna systemd service manager
-- Usage: systemctl [list-units|status <unit>|start <unit>|stop <unit>|restart <unit>|enable <unit>|disable <unit>|daemon-reload]

local args = { ... }
local cmd = args[1] or "list-units"
local unit = args[2]

local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

if cmd == "list-units" or cmd == "list" then
    local list, ec, em = sys.call("svc_ctl", "list")
    if not list then errln("systemctl: " .. tostring(em or ec)) return 1 end
    outln(("%-22s %-8s %-8s %-8s %-6s %s"):format("UNIT", "LOAD", "ACTIVE", "SUB", "USER", "DESCRIPTION"))
    for _, u in ipairs(list) do
        outln(("%-22s %-8s %-8s %-8s %-6s %s"):format(
            u.name, u.load, u.active, u.sub, u.user, u.description
        ))
    end
    return 0
elseif cmd == "status" then
    if not unit then errln("usage: systemctl status <unit>") return 1 end
    local s, ec, em = sys.call("svc_ctl", "status", unit)
    if not s then errln("systemctl: " .. tostring(em or ec)) return 1 end
    local dot = (s.active == "active") and "*" or "o"
    outln(("%s %s - %s"):format(dot, s.name, s.description))
    outln(("   Loaded: %s (%s)"):format(s.load, s.enabled and "enabled" or "disabled"))
    outln(("   Active: %s (%s)%s"):format(s.active, s.sub, s.pid and (" PID: " .. s.pid) or ""))
    outln(("     User: %s | Caps: %s | Restart: %s"):format(s.user, s.caps, s.restart))
    outln(("     Exec: %s"):format(s.exec))
    return 0
elseif cmd == "start" or cmd == "stop" or cmd == "restart" or cmd == "enable" or cmd == "disable" then
    if not unit then errln("usage: systemctl " .. cmd .. " <unit>") return 1 end
    local ok, ec, em = sys.call("svc_ctl", cmd, unit)
    if not ok then errln("systemctl: " .. tostring(em or ec)) return 1 end
    outln(("systemctl: %s -> %s ok"):format(unit, cmd))
    return 0
elseif cmd == "daemon-reload" then
    local ok, ec, em = sys.call("svc_ctl", "daemon-reload")
    if not ok then errln("systemctl: " .. tostring(em or ec)) return 1 end
    outln("systemctl: units reloaded")
    return 0
else
    errln("Unknown command: " .. tostring(cmd))
    errln("usage: systemctl [list-units|status|start|stop|restart|enable|disable|daemon-reload] [unit]")
    return 1
end
