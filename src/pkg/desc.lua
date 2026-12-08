-- Luna OS / ERTH Ind.
-- Pacman-style %KEY% section parser/serializer (desc, files, .PKGINFO)

local desc = {}

function desc.parse(text)
    local out = {}
    local cur_key = nil
    for line in tostring(text or ""):gmatch("[^\r\n]+") do
        local sec = line:match("^%%([%w_]+)%%$")
        if sec then
            cur_key = sec
            out[cur_key] = out[cur_key] or {}
        elseif cur_key then
            local val = line:match("^%s*(.-)%s*$")
            if val ~= "" then
                out[cur_key][#out[cur_key] + 1] = val
            end
        end
    end
    return out
end

function desc.get(tbl, key)
    local arr = tbl and tbl[key]
    return arr and arr[1] or nil
end

function desc.get_list(tbl, key)
    return (tbl and tbl[key]) or {}
end

function desc.encode(tbl, key_order)
    local keys = key_order
    if not keys then
        keys = {}
        for k in pairs(tbl) do keys[#keys + 1] = k end
        table.sort(keys)
    end
    local out = {}
    for _, k in ipairs(keys) do
        local v = tbl[k]
        if v ~= nil then
            out[#out + 1] = "%" .. k .. "%"
            if type(v) == "table" then
                for _, item in ipairs(v) do
                    out[#out + 1] = tostring(item)
                end
            else
                out[#out + 1] = tostring(v)
            end
            out[#out + 1] = ""
        end
    end
    return table.concat(out, "\n") .. "\n"
end

function desc.parse_pkginfo(text)
    local info = { depends = {} }
    for line in tostring(text or ""):gmatch("[^\r\n]+") do
        if not line:match("^%s*#") then
            local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
            if k then
                if k == "depend" then
                    info.depends[#info.depends + 1] = v
                else
                    info[k] = v
                end
            end
        end
    end
    return info
end

return desc
