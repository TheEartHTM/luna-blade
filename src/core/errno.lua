-- Luna OS / ERTH Industries
-- POSIX-like error numbers and native CC:Tweaked / CC:CE exception mapper

local errno = {}

errno.EPERM      = 1   -- Operation not permitted
errno.ENOENT     = 2   -- No such file or directory
errno.ESRCH      = 3   -- No such process
errno.EINTR      = 4   -- Interrupted system call
errno.EIO        = 5   -- I/O error (power loss, bus fault, hardware error)
errno.ENXIO      = 6   -- No such device or address (invalid pin / detached)
errno.E2BIG      = 7   -- Argument list too long
errno.ENOEXEC    = 8   -- Exec format error
errno.EBADF      = 9   -- Bad file descriptor
errno.EAGAIN     = 11  -- Resource temporarily unavailable
errno.ENOMEM     = 12  -- Out of memory
errno.EACCES     = 13  -- Permission denied
errno.EFAULT     = 14  -- Bad address / unhandled native fault
errno.EBUSY      = 16  -- Device or resource busy (e.g. mem spinning up)
errno.EEXIST     = 17  -- File exists
errno.ENODEV     = 19  -- No such device
errno.ENOTDIR    = 20  -- Not a directory
errno.EISDIR     = 21  -- Is a directory
errno.EINVAL     = 22  -- Invalid argument
errno.ENOSPC     = 28  -- No space left on device (1MB mem limit / 4KB BIOS)
errno.EROFS      = 30  -- Read-only file system
errno.EPIPE      = 32  -- Broken pipe
errno.ENOSYS     = 38  -- Function not implemented
errno.ENOTEMPTY  = 39  -- Directory not empty
errno.ETIMEDOUT  = 110 -- Connection or hardware timed out

errno.NAMES = {
    [1]   = "EPERM",
    [2]   = "ENOENT",
    [3]   = "ESRCH",
    [4]   = "EINTR",
    [5]   = "EIO",
    [6]   = "ENXIO",
    [7]   = "E2BIG",
    [8]   = "ENOEXEC",
    [9]   = "EBADF",
    [11]  = "EAGAIN",
    [12]  = "ENOMEM",
    [13]  = "EACCES",
    [14]  = "EFAULT",
    [16]  = "EBUSY",
    [17]  = "EEXIST",
    [19]  = "ENODEV",
    [20]  = "ENOTDIR",
    [21]  = "EISDIR",
    [22]  = "EINVAL",
    [28]  = "ENOSPC",
    [30]  = "EROFS",
    [32]  = "EPIPE",
    [38]  = "ENOSYS",
    [39]  = "ENOTEMPTY",
    [110] = "ETIMEDOUT",
}

function errno.name(code)
    return errno.NAMES[code] or ("E" .. tostring(code))
end

-- Map native LuaException messages from CC:Tweaked and CC:CE (cee_addon) to errno.
function errno.from_native(err)
    local msg = tostring(err or "unknown error")
    local low = msg:lower()

    if low:find("not powered", 1, true)
        or low:find("unpowered", 1, true)
        or low:find("supply tripped", 1, true)
        or low:find("bus is not powered", 1, true) then
        return errno.EIO, msg
    end

    if low:find("no longer reachable", 1, true)
        or low:find("detached", 1, true)
        or low:find("no such peripheral", 1, true)
        or low:find("not present", 1, true)
        or low:find("no monitor", 1, true)
        or low:find("no speaker", 1, true) then
        return errno.ENODEV, msg
    end

    if low:find("invalid pin", 1, true)
        or low:find("data pin", 1, true)
        or low:find("no such hub", 1, true)
        or low:find("no such storage", 1, true)
        or low:find("unknown storage", 1, true) then
        return errno.ENXIO, msg
    end

    if low:find("busy", 1, true)
        or low:find("claimed", 1, true)
        or low:find("in use", 1, true) then
        return errno.EBUSY, msg
    end

    if low:find("out of space", 1, true)
        or low:find("not enough space", 1, true)
        or low:find("too large", 1, true) then
        return errno.ENOSPC, msg
    end

    if low:find("read only", 1, true)
        or low:find("read%-only") then
        return errno.EROFS, msg
    end

    if low:find("access denied", 1, true)
        or low:find("permission", 1, true)
        or low:find("unauthorised", 1, true)
        or low:find("unauthorized", 1, true) then
        return errno.EACCES, msg
    end

    if low:find("no such file", 1, true)
        or low:find("does not exist", 1, true)
        or low:find("not found", 1, true) then
        return errno.ENOENT, msg
    end

    if low:find("already exists", 1, true)
        or low:find("file exists", 1, true) then
        return errno.EEXIST, msg
    end

    if low:find("not a directory", 1, true) then
        return errno.ENOTDIR, msg
    end

    if low:find("is a directory", 1, true) then
        return errno.EISDIR, msg
    end

    if low:find("bad argument", 1, true)
        or low:find("expected", 1, true)
        or low:find("invalid", 1, true)
        or low:find("out of range", 1, true) then
        return errno.EINVAL, msg
    end

    if low:find("timed out", 1, true)
        or low:find("timeout", 1, true) then
        return errno.ETIMEDOUT, msg
    end

    return errno.EFAULT, msg
end

return errno
