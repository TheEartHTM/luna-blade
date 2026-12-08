local args = { ... }
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local sig = 15
local pid_idx = 1
if args[1] and args[1]:sub(1, 1) == "-" then
    sig = tonumber(args[1]:sub(2)) or 15
    pid_idx = 2
end
local pid = tonumber(args[pid_idx])
if not pid then errln("usage: kill [-9|-15] <pid>") return 1 end
local ok, ec, em = sys.call("proc_kill", pid, sig)
if not ok then errln("kill: " .. tostring(em or ec)) return 1 end
return 0
