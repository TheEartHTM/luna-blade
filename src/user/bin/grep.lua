local args = { ... }
local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local flags, pos, stop = {}, {}, false
for _, a in ipairs(args) do
    if not stop and a == "--" then stop = true
    elseif not stop and a:sub(1, 1) == "-" and #a > 1 then
        for j = 2, #a do flags[a:sub(j, j)] = true end
    else pos[#pos + 1] = a end
end
local pat = pos[1]
if not pat then errln("usage: grep [-invc] <pattern> [file]") return 1 end

local function read_stdin()
    local chunks = {}
    while true do
        local c = sys.call("fd_read", 0, 4096)
        if not c or c == "" then break end
        chunks[#chunks + 1] = c
    end
    return table.concat(chunks)
end

local data
if pos[2] then
    local d, ec, em = sys.call("vfs_read_file", pos[2])
    if not d then errln("grep: " .. tostring(em or ec)) return 1 end
    data = d
else
    data = read_stdin()
end

local needle = flags.i and pat:lower() or pat
local count, lno = 0, 0
for ln in data:gmatch("[^\r\n]+") do
    lno = lno + 1
    local hay = flags.i and ln:lower() or ln
    local matched = (hay:find(needle, 1, true) ~= nil)
    if flags.v then matched = not matched end
    if matched then
        count = count + 1
        if not flags.c then outln(flags.n and (lno .. ":" .. ln) or ln) end
    end
end
if flags.c then outln(tostring(count)) end
return (count > 0) and 0 or 1
