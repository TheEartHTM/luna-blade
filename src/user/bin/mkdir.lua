local args = { ... }
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local flags, pos, stop = {}, {}, false
for _, a in ipairs(args) do
    if not stop and a == "--" then stop = true
    elseif not stop and a:sub(1, 1) == "-" and #a > 1 then
        for j = 2, #a do flags[a:sub(j, j)] = true end
    else pos[#pos + 1] = a end
end
if #pos == 0 then errln("usage: mkdir [-p] <dir...>") return 1 end

local function resolve_rel(p)
    if p:sub(1, 1) == "/" then return p end
    local cwd = sys.getcwd()
    return (cwd == "/" and "" or cwd) .. "/" .. p
end

for _, dir in ipairs(pos) do
    if flags.p then
        local cur = ""
        for seg in resolve_rel(dir):gmatch("[^/]+") do
            cur = cur .. "/" .. seg
            if not sys.call("vfs_stat", cur) then
                local ok, ec, em = sys.call("vfs_mkdir", cur)
                if not ok then errln("mkdir: " .. tostring(em or ec)) return 1 end
            end
        end
    else
        local ok, ec, em = sys.call("vfs_mkdir", dir)
        if not ok then errln("mkdir: " .. tostring(em or ec)) return 1 end
    end
end
return 0
