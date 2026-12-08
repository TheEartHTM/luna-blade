local args = { ... }
local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

if args[1] then
    local name = tostring(args[1]):gsub("[\r\n]+$", "")
    if name == "" then errln("hostname: invalid name") return 1 end
    local ok, ec, em = sys.call("vfs_write_file", "/etc/hostname", name .. "\n", { mode = 420 })
    if not ok then errln("hostname: " .. tostring(em or ec)) return 1 end
    return 0
end
local h = sys.call("vfs_read_file", "/etc/hostname") or "luna-blade"
outln((h:gsub("[\r\n]+$", "")))
return 0
