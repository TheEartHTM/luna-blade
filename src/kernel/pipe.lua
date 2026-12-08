-- Luna OS / ERTH Ind.
-- UNIX Pipes (anonymous unidirectional byte streams between processes)

local errno = require("src.core.errno")

local pipe_mod = {}

function pipe_mod.create(max_buf)
    max_buf = max_buf or 65536
    local buf = ""
    local read_open = true
    local write_open = true

    local r_desc = {
        kind = "pipe_read",
        can_read = true,
        can_write = false,
        read = function(_, n)
            while #buf == 0 do
                if not write_open then
                    return "" -- EOF
                end
                coroutine.yield("pipe_read")
            end
            n = n or #buf
            local chunk = buf:sub(1, n)
            buf = buf:sub(n + 1)
            return chunk
        end,
        on_close = function()
            read_open = false
        end,
    }

    local w_desc = {
        kind = "pipe_write",
        can_read = false,
        can_write = true,
        write = function(_, data)
            data = tostring(data or "")
            if not read_open then
                return nil, errno.EPIPE, "broken pipe"
            end
            while #buf >= max_buf do
                if not read_open then
                    return nil, errno.EPIPE, "broken pipe"
                end
                coroutine.yield("pipe_write")
            end
            buf = buf .. data
            return #data
        end,
        on_close = function()
            write_open = false
        end,
    }

    return r_desc, w_desc
end

return pipe_mod
