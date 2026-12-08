-- Luna OS / ERTH Ind.
-- Per-process File Descriptor (FD) Table
-- Manages stdin(0), stdout(1), stderr(2), VFS files, pipes, and dup2/close.

local errno = require("src.core.errno")

local fd_mod = {}

function fd_mod.new_table()
    local slots = {}
    local tbl = {}

    function tbl.alloc(desc, fixed_fd)
        if type(desc) ~= "table" then
            return nil, errno.EINVAL, "invalid descriptor"
        end
        desc.refs = (desc.refs or 0) + 1
        if fixed_fd ~= nil then
            if fixed_fd < 0 then return nil, errno.EBADF end
            if slots[fixed_fd] then tbl.close(fixed_fd) end
            slots[fixed_fd] = desc
            return fixed_fd
        end
        local idx = 0
        while slots[idx] ~= nil do
            idx = idx + 1
        end
        slots[idx] = desc
        return idx
    end

    function tbl.get(fd)
        local d = slots[fd]
        if not d then
            return nil, errno.EBADF, "bad file descriptor"
        end
        return d
    end

    function tbl.dup2(old_fd, new_fd)
        if new_fd < 0 then return nil, errno.EBADF end
        local d = slots[old_fd]
        if not d then return nil, errno.EBADF, "bad file descriptor" end
        if old_fd == new_fd then return new_fd end
        if slots[new_fd] then tbl.close(new_fd) end
        d.refs = (d.refs or 1) + 1
        slots[new_fd] = d
        return new_fd
    end

    function tbl.close(fd)
        local d = slots[fd]
        if not d then
            return nil, errno.EBADF, "bad file descriptor"
        end
        slots[fd] = nil
        d.refs = (d.refs or 1) - 1
        if d.refs <= 0 and type(d.on_close) == "function" then
            pcall(d.on_close, d)
        end
        return true
    end

    function tbl.close_all()
        local fds = {}
        for k in pairs(slots) do fds[#fds + 1] = k end
        for _, k in ipairs(fds) do tbl.close(k) end
    end

    function tbl.clone()
        local copy = fd_mod.new_table()
        for k, d in pairs(slots) do
            copy.alloc(d, k)
        end
        return copy
    end

    return tbl
end

return fd_mod
