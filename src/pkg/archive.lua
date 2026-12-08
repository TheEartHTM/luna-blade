-- Luna OS / ERTH Ind.
-- DUSTPKG1 Archive Format (used for <repo>.db and <pkg>.dust.pkg)
-- Layout:
--   "DUSTPKG1" (8B)
--   count u32le (4B)
--   For each entry:
--     path_len u16le (2B) | mode u16le (2B) | data_len u32le (4B) | path | data

local bin = require("src.blk.bin")
local errno = require("src.core.errno")

local archive = {}
archive.MAGIC = "DUSTPKG1"

function archive.pack(entries)
    local parts = { archive.MAGIC, bin.u32le(#entries) }
    for _, e in ipairs(entries) do
        local path = tostring(e.path):gsub("^/", "")
        local data = tostring(e.data or "")
        local mode = tonumber(e.mode) or 420 -- 0644
        parts[#parts + 1] = bin.u16le(#path)
        parts[#parts + 1] = bin.u16le(mode)
        parts[#parts + 1] = bin.u32le(#data)
        parts[#parts + 1] = path
        parts[#parts + 1] = data
    end
    return table.concat(parts)
end

function archive.unpack(blob)
    if type(blob) ~= "string" or #blob < 12 or blob:sub(1, 8) ~= archive.MAGIC then
        return nil, errno.EINVAL, "invalid DUSTPKG1 archive"
    end
    local count = bin.read_u32le(blob, 9)
    local pos = 13
    local entries = {}
    for _ = 1, count do
        if pos + 7 > #blob then
            return nil, errno.EIO, "truncated archive header"
        end
        local plen = bin.read_u16le(blob, pos)
        local mode = bin.read_u16le(blob, pos + 2)
        local dlen = bin.read_u32le(blob, pos + 4)
        pos = pos + 8
        if pos + plen + dlen - 1 > #blob then
            return nil, errno.EIO, "truncated archive entry"
        end
        local path = blob:sub(pos, pos + plen - 1)
        pos = pos + plen
        local data = blob:sub(pos, pos + dlen - 1)
        pos = pos + dlen
        entries[#entries + 1] = { path = path, mode = mode, data = data }
    end
    return entries
end

return archive
