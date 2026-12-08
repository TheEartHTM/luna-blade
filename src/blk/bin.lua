-- Luna OS / ERTH Ind.
-- Binary little-endian encoding/decoding & IEEE 802.3 CRC32
-- Compatible with CC:Tweaked (Cobalt Lua 5.1 + bit32), LuaJIT (bit), and Lua 5.3/5.4.

local bin = {}
local unpack_fn = table.unpack or unpack

local b_band, b_bor, b_bxor, b_rshift, b_lshift

if type(bit32) == "table" then
    b_band = bit32.band
    b_bor = bit32.bor
    b_bxor = bit32.bxor
    b_rshift = bit32.rshift
    b_lshift = bit32.lshift
elseif type(bit) == "table" then
    b_band = bit.band
    b_bor = bit.bor
    b_bxor = bit.bxor
    b_rshift = bit.rshift
    b_lshift = bit.lshift
else
    local ok, b = pcall(require, "bit")
    if ok and type(b) == "table" then
        b_band, b_bor, b_bxor, b_rshift, b_lshift = b.band, b.bor, b.bxor, b.rshift, b.lshift
    else
        -- Pure Lua arithmetic fallback (32-bit unsigned)
        local function to32(x) return x % 4294967296 end
        b_band = function(a, b)
            local res, p = 0, 1
            a, b = to32(a), to32(b)
            for _ = 1, 32 do
                if (a % 2 == 1) and (b % 2 == 1) then res = res + p end
                a = math.floor(a / 2)
                b = math.floor(b / 2)
                p = p * 2
            end
            return res
        end
        b_bxor = function(a, b)
            local res, p = 0, 1
            a, b = to32(a), to32(b)
            for _ = 1, 32 do
                if (a % 2) ~= (b % 2) then res = res + p end
                a = math.floor(a / 2)
                b = math.floor(b / 2)
                p = p * 2
            end
            return res
        end
        b_bor = function(a, b)
            local res, p = 0, 1
            a, b = to32(a), to32(b)
            for _ = 1, 32 do
                if (a % 2 == 1) or (b % 2 == 1) then res = res + p end
                a = math.floor(a / 2)
                b = math.floor(b / 2)
                p = p * 2
            end
            return res
        end
        b_rshift = function(a, n) return math.floor(to32(a) / (2 ^ n)) end
        b_lshift = function(a, n) return to32(to32(a) * (2 ^ n)) end
    end
end

function bin.u16le(n)
    n = math.floor(n or 0) % 65536
    return string.char(n % 256, math.floor(n / 256) % 256)
end

function bin.read_u16le(s, off)
    local b1, b2 = s:byte(off, off + 1)
    return b1 + b2 * 256
end

function bin.u32le(n)
    n = math.floor(n or 0) % 4294967296
    local b1 = n % 256
    local b2 = math.floor(n / 256) % 256
    local b3 = math.floor(n / 65536) % 256
    local b4 = math.floor(n / 16777216) % 256
    return string.char(b1, b2, b3, b4)
end

function bin.read_u32le(s, off)
    local b1, b2, b3, b4 = s:byte(off, off + 3)
    return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

function bin.u64le(n)
    n = math.floor(n or 0)
    local lo = n % 4294967296
    local hi = math.floor(n / 4294967296) % 4294967296
    return bin.u32le(lo) .. bin.u32le(hi)
end

function bin.read_u64le(s, off)
    local lo = bin.read_u32le(s, off)
    local hi = bin.read_u32le(s, off + 4)
    return lo + hi * 4294967296
end

function bin.pad_right(s, len, ch)
    s = tostring(s or "")
    if #s >= len then return s:sub(1, len) end
    return s .. string.rep(ch or "\0", len - #s)
end

-- IEEE 802.3 CRC32
local crc_table
local function init_crc()
    crc_table = {}
    for i = 0, 255 do
        local c = i
        for _ = 1, 8 do
            if b_band(c, 1) ~= 0 then
                c = b_bxor(b_rshift(c, 1), 0xEDB88320)
            else
                c = b_rshift(c, 1)
            end
        end
        crc_table[i] = c % 4294967296
    end
end

function bin.crc32(data)
    if not crc_table then init_crc() end
    local c = 0xFFFFFFFF
    for i = 1, #data do
        local b = data:byte(i)
        local idx = b_band(b_bxor(c, b), 0xFF)
        c = b_bxor(b_rshift(c, 8), crc_table[idx])
    end
    return b_bxor(c, 0xFFFFFFFF) % 4294967296
end

-- Generate deterministic or pseudo-random 16-byte GUID (stored as 16 raw bytes)
function bin.new_guid(seed_fn)
    local bytes = {}
    for i = 1, 16 do
        bytes[i] = math.random(0, 255)
    end
    -- Version 4 UUID bits
    bytes[7] = b_bor(b_band(bytes[7], 0x0F), 0x40)
    bytes[9] = b_bor(b_band(bytes[9], 0x3F), 0x80)
    return string.char(unpack_fn(bytes))
end

-- Convert standard UUID string "XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX" <-> 16-byte GPT mixed-endian raw
function bin.guid_from_str(str)
    local hex = str:gsub("-", "")
    if #hex ~= 32 then return nil end
    local raw = {}
    for i = 1, 32, 2 do
        raw[#raw + 1] = tonumber(hex:sub(i, i + 1), 16)
    end
    -- GPT stores first 3 groups in little-endian
    local ordered = {
        raw[4], raw[3], raw[2], raw[1],
        raw[6], raw[5],
        raw[8], raw[7],
        raw[9], raw[10], raw[11], raw[12], raw[13], raw[14], raw[15], raw[16],
    }
    return string.char(unpack_fn(ordered))
end

function bin.guid_to_str(raw16)
    if type(raw16) ~= "string" or #raw16 < 16 then return "00000000-0000-0000-0000-000000000000" end
    local b = { raw16:byte(1, 16) }
    return ("%02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X"):format(
        b[4], b[3], b[2], b[1],
        b[6], b[5],
        b[8], b[7],
        b[9], b[10],
        b[11], b[12], b[13], b[14], b[15], b[16]
    )
end

return bin
