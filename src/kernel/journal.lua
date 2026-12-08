-- Luna OS / ERTH Ind.
-- journald: In-memory ring-buffer log collector for systemd units & kernel events

local journal_mod = {}

function journal_mod.new(hal, max_entries)
    max_entries = max_entries or 256
    local entries = {}
    local j = {}

    local function now()
        if hal and hal.os and hal.os.clock then
            return hal.os.clock() or 0
        end
        return os.clock()
    end

    function j.append(unit_name, level, msg, pid)
        for line in tostring(msg or ""):gmatch("[^\r\n]+") do
            entries[#entries + 1] = {
                ts = now(),
                unit = tostring(unit_name or "kernel"),
                level = tostring(level or "INFO"),
                pid = pid or 0,
                msg = line,
            }
            if #entries > max_entries then
                table.remove(entries, 1)
            end
        end
    end

    function j.as_fd_writer(unit_name, level, pid_ref)
        return {
            kind = "journal_out",
            can_read = false,
            can_write = true,
            write = function(_, data)
                data = tostring(data or "")
                j.append(unit_name, level or "INFO", data, pid_ref and pid_ref.pid or 0)
                return #data
            end,
        }
    end

    function j.query(unit_filter, limit)
        local out = {}
        local u = unit_filter and tostring(unit_filter)
        if u and u ~= "" and not u:match("%.service$") then u = u .. ".service" end
        for _, e in ipairs(entries) do
            if not u or u == "" or e.unit == u or e.unit:find(unit_filter, 1, true) then
                out[#out + 1] = e
            end
        end
        limit = tonumber(limit)
        if limit and limit > 0 and #out > limit then
            local sliced = {}
            for i = #out - limit + 1, #out do
                sliced[#sliced + 1] = out[i]
            end
            return sliced
        end
        return out
    end

    return j
end

return journal_mod
