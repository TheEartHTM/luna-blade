local args = { ... }
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local sym, pos = false, {}
for _, a in ipairs(args) do
    if a == "-s" then sym = true else pos[#pos + 1] = a end
end
if not sym or #pos ~= 2 then errln("usage: ln -s <target> <link_path>") return 1 end
local ok, ec, em = sys.call("vfs_symlink", pos[1], pos[2])
if not ok then errln("ln: " .. tostring(em or ec)) return 1 end
return 0
