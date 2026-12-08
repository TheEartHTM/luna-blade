local args = { ... }
local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local n = 10
local file
local i = 1
while i <= #args do
    if args[i] == "-n" and args[i + 1] then
        n = tonumber(args[i + 1]) or 10
        i = i + 2
    elseif args[i]:match("^%-%d+$") then
        n = tonumber(args[i]:sub(2)) or 10
        i = i + 1
    else
        file = args[i]
        i = i + 1
    end
end

local data
if file then
    local d, ec, em = sys.call("vfs_read_file", file)
    if not d then errln("tail: " .. tostring(em or ec)) return 1 end
    data = d
else
    local chunks = {}
    while true do
        local c = sys.call("fd_read", 0, 4096)
        if not c or c == "" then break end
        chunks[#chunks + 1] = c
    end
    data = table.concat(chunks)
end

local lines = {}
for ln in data:gmatch("[^\r\n]+") do lines[#lines + 1] = ln end
local start = math.max(1, #lines - n + 1)
for idx = start, #lines do outln(lines[idx]) end
return 0
