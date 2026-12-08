local args = { ... }
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end
local secs = tonumber(args[1])
if not secs or secs < 0 then errln("usage: sleep <seconds>") return 1 end
sys.call("proc_sleep", secs)
return 0
