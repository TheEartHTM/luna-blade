local args = { ... }
local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end

local flags, pos, stop = {}, {}, false
for _, a in ipairs(args) do
    if not stop and a == "--" then stop = true
    elseif not stop and a:sub(1, 1) == "-" and #a > 1 then
        for j = 2, #a do flags[a:sub(j, j)] = true end
    else pos[#pos + 1] = a end
end

local function read_stdin()
    local chunks = {}
    while true do
        local c = sys.call("fd_read", 0, 4096)
        if not c or c == "" then break end
        chunks[#chunks + 1] = c
    end
    return table.concat(chunks)
end

local data = pos[1] and sys.call("vfs_read_file", pos[1]) or read_stdin()
if not data then return 1 end
local lines, words = 0, 0
for _ in data:gmatch("\n") do lines = lines + 1 end
for _ in data:gmatch("%S+") do words = words + 1 end
local bytes = #data
if not (flags.l or flags.w or flags.c) then
    outln(("%d lines, %d words, %d bytes"):format(lines, words, bytes))
else
    local res = {}
    if flags.l then res[#res + 1] = tostring(lines) end
    if flags.w then res[#res + 1] = tostring(words) end
    if flags.c then res[#res + 1] = tostring(bytes) end
    outln(table.concat(res, " "))
end
return 0
