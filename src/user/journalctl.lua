-- journalctl - Query Luna systemd journal logs
-- Usage: journalctl [-u <unit>] [-n <lines>]

local args = { ... }
local unit_filter = nil
local limit = 50

local i = 1
while i <= #args do
    local a = args[i]
    if a == "-u" then
        unit_filter = args[i + 1]
        i = i + 2
    elseif a == "-n" then
        limit = tonumber(args[i + 1]) or 50
        i = i + 2
    else
        unit_filter = a
        i = i + 1
    end
end

local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local rows, ec, em = sys.call("journal_read", unit_filter, limit)
if not rows then
    errln("journalctl: " .. tostring(em or ec))
    return 1
end
if #rows == 0 then
    outln("-- No entries --")
    return 0
end
for _, r in ipairs(rows) do
    outln(("[%7.2f] %s[%s]: %s"):format(r.ts or 0, r.unit or "?", r.level or "INFO", r.msg or ""))
end
return 0
