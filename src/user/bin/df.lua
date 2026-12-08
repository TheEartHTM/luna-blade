local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end

local blk = sys.call("vfs_read_file", "/proc/blk") or ""
outln("Filesystem      Size      Used     Avail  Use%  Mounted on")
local total_kb = 0
for line in blk:gmatch("[^\r\n]+") do
    local kb = tonumber(line:match("(%d+)%s*KB"))
    if line:match("md0p1") and kb then total_kb = kb end
end
if total_kb > 0 then
    outln(("%-14s %5dK    %5s     %5s  %3s   /"):format("/dev/md0p1", total_kb, "N/A", "N/A", "-"))
else
    outln(("%-14s %5s    %5s     %5s  %3s   /"):format("lunafs", "-", "-", "-", "-"))
end
outln(("%-14s %5s    %5s     %5s  %3s   /boot"):format("/mem", "-", "-", "-", "-"))
outln(("%-14s %5s    %5s     %5s  %3s   /dev"):format("devfs", "0", "0", "0", "0%"))
return 0
