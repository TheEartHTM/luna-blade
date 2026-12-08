local args = { ... }
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end
if #args == 0 then errln("usage: touch <file...>") return 1 end
for _, f in ipairs(args) do
    if not sys.call("vfs_stat", f) then
        local ok, ec, em = sys.call("vfs_write_file", f, "")
        if not ok then errln("touch: " .. tostring(em or ec)) return 1 end
    end
end
return 0
