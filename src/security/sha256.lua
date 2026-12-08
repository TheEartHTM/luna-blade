-- Luna OS / ERTH Ind.
-- Pure Lua FIPS 180-4 SHA-256 & Salted Password Hashing
-- Compatible with CC:Tweaked (bit32) and LuaJIT (bit).

local sha256 = {}

local b_band, b_bxor, b_bnot, b_rshift, b_lshift

if type(bit32) == "table" then
    b_band, b_bxor, b_bnot, b_rshift, b_lshift = bit32.band, bit32.bxor, bit32.bnot, bit32.rshift, bit32.lshift
elseif type(bit) == "table" then
    b_band, b_bxor, b_bnot, b_rshift, b_lshift = bit.band, bit.bxor, bit.bnot, bit.rshift, bit.lshift
else
    local ok, b = pcall(require, "bit")
    if ok and type(b) == "table" then
        b_band, b_bxor, b_bnot, b_rshift, b_lshift = b.band, b.bxor, b.bnot, b.rshift, b.lshift
    else
        error("SHA-256 requires bit32 or bit library")
    end
end

local function ror(x, n)
    return (b_rshift(x, n) + b_lshift(x, 32 - n)) % 4294967296
end

local K = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local H_INIT = {
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
}

function sha256.digest_hex(msg)
    msg = tostring(msg or "")
    local bit_len = #msg * 8
    msg = msg .. "\128"
    while (#msg % 64) ~= 56 do
        msg = msg .. "\0"
    end
    -- Append 64-bit big-endian bit length
    local hi = math.floor(bit_len / 4294967296)
    local lo = bit_len % 4294967296
    local len_bytes = string.char(
        math.floor(hi / 16777216) % 256, math.floor(hi / 65536) % 256, math.floor(hi / 256) % 256, hi % 256,
        math.floor(lo / 16777216) % 256, math.floor(lo / 65536) % 256, math.floor(lo / 256) % 256, lo % 256
    )
    msg = msg .. len_bytes

    local h = { H_INIT[1], H_INIT[2], H_INIT[3], H_INIT[4], H_INIT[5], H_INIT[6], H_INIT[7], H_INIT[8] }
    local w = {}

    for chunk_start = 1, #msg, 64 do
        for i = 0, 15 do
            local off = chunk_start + i * 4
            local b1, b2, b3, b4 = msg:byte(off, off + 3)
            w[i] = ((b1 * 256 + b2) * 256 + b3) * 256 + b4
        end
        for i = 16, 63 do
            local s0 = b_bxor(ror(w[i - 15], 7), ror(w[i - 15], 18), b_rshift(w[i - 15], 3)) % 4294967296
            local s1 = b_bxor(ror(w[i - 2], 17), ror(w[i - 2], 19), b_rshift(w[i - 2], 10)) % 4294967296
            w[i] = (w[i - 16] + s0 + w[i - 7] + s1) % 4294967296
        end

        local a, b, c, d, e, f, g, hh = h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8]
        for i = 0, 63 do
            local S1 = b_bxor(ror(e, 6), ror(e, 11), ror(e, 25)) % 4294967296
            local ch = b_bxor(b_band(e, f), b_band(b_bnot(e), g)) % 4294967296
            local temp1 = (hh + S1 + ch + K[i + 1] + w[i]) % 4294967296
            local S0 = b_bxor(ror(a, 2), ror(a, 13), ror(a, 22)) % 4294967296
            local maj = b_bxor(b_band(a, b), b_band(a, c), b_band(b, c)) % 4294967296
            local temp2 = (S0 + maj) % 4294967296

            hh = g; g = f; f = e
            e = (d + temp1) % 4294967296
            d = c; c = b; b = a
            a = (temp1 + temp2) % 4294967296
        end

        h[1] = (h[1] + a) % 4294967296
        h[2] = (h[2] + b) % 4294967296
        h[3] = (h[3] + c) % 4294967296
        h[4] = (h[4] + d) % 4294967296
        h[5] = (h[5] + e) % 4294967296
        h[6] = (h[6] + f) % 4294967296
        h[7] = (h[7] + g) % 4294967296
        h[8] = (h[8] + hh) % 4294967296
    end

    return ("%08x%08x%08x%08x%08x%08x%08x%08x"):format(h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8])
end

function sha256.gen_salt(len)
    len = len or 8
    local chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    local out = {}
    for i = 1, len do
        local idx = math.random(1, #chars)
        out[i] = chars:sub(idx, idx)
    end
    return table.concat(out)
end

-- Key-stretched salted hash: "$luna$<rounds>$<salt>$<hex>"
function sha256.hash_password(password, salt, rounds)
    salt = salt or sha256.gen_salt(8)
    rounds = rounds or 32
    local cur = salt .. ":" .. tostring(password or "")
    for _ = 1, rounds do
        cur = sha256.digest_hex(cur .. ":" .. salt)
    end
    return ("$luna$%d$%s$%s"):format(rounds, salt, cur)
end

-- Constant-time-style string comparison
local function const_eq(a, b)
    if #a ~= #b then return false end
    local diff = 0
    for i = 1, #a do
        if a:byte(i) ~= b:byte(i) then diff = diff + 1 end
    end
    return diff == 0
end

function sha256.verify_password(password, stored)
    if type(stored) ~= "string" then return false end
    if stored == "*" or stored == "!" then return false end
    local rounds, salt, expected = stored:match("^%$luna%$(%d+)%$([^$]+)%$([%da-f]+)$")
    if not rounds then return false end
    local computed = sha256.hash_password(password, salt, tonumber(rounds))
    return const_eq(computed, stored)
end

return sha256
