local function out(s) sys.call("fd_write", 1, tostring(s or "")) end
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end
local data, ec, em = sys.call("vfs_read_file", "/proc/blk")
if not data then errln("lsblk: " .. tostring(em or ec)) return 1 end
out(data)
return 0
