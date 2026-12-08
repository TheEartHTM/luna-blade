local args = { ... }
local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local logs = sys.call("sys_dmesg", tonumber(args[1]) or 16)
for _, e in ipairs(logs) do
    outln(("[%6.2f] [%s/%s] %s"):format(e.time or 0, e.level, e.facility, e.message))
end
return 0
