local args = { ... }
local function out(s) sys.call("fd_write", 1, tostring(s or "")) end
local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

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

local function print_text(txt)
    if not flags.n then out(txt) return end
    local ln_no = 1
    for line in (txt .. "\n"):gmatch("(.-)\n") do
        if ln_no == 1 and line == "" and txt == "" then break end
        outln(("%6d  %s"):format(ln_no, line))
        ln_no = ln_no + 1
    end
end

if #pos == 0 then print_text(read_stdin()) return 0 end
for _, f in ipairs(pos) do
    local data, ec, em = sys.call("vfs_read_file", f)
    if not data then errln(("cat: %s: %s"):format(f, tostring(em or ec))) return 1 end
    print_text(data)
end
return 0
