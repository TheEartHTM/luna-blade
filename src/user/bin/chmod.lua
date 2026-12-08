local args = { ... }
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local spec, path = args[1], args[2]
if not spec or not path then errln("usage: chmod <octal|mode> <path>") return 1 end

local mode = tonumber(spec, 8)
if not mode then
    local st, ec, em = sys.call("vfs_stat", path)
    if not st then errln("chmod: " .. tostring(em or ec)) return 1 end
    mode = tonumber(st.mode) or 420
    local who, op, perms = spec:match("^([ugoa]*)([+-=])([rwx]+)$")
    if not who then errln("chmod: invalid mode '" .. spec .. "'") return 1 end
    if who == "" then who = "a" end
    local bits = 0
    if perms:find("r", 1, true) then bits = bits + 4 end
    if perms:find("w", 1, true) then bits = bits + 2 end
    if perms:find("x", 1, true) then bits = bits + 1 end
    local function apply_tri(cur, b, operation)
        local r = math.floor(cur / 4) % 2
        local w = math.floor(cur / 2) % 2
        local x = cur % 2
        local br = math.floor(b / 4) % 2
        local bw = math.floor(b / 2) % 2
        local bx = b % 2
        if operation == "=" then
            return b
        elseif operation == "+" then
            r = (r == 1 or br == 1) and 1 or 0
            w = (w == 1 or bw == 1) and 1 or 0
            x = (x == 1 or bx == 1) and 1 or 0
            return r * 4 + w * 2 + x
        else
            r = (r == 1 and br == 0) and 1 or 0
            w = (w == 1 and bw == 0) and 1 or 0
            x = (x == 1 and bx == 0) and 1 or 0
            return r * 4 + w * 2 + x
        end
    end
    local u = math.floor(mode / 64) % 8
    local g = math.floor(mode / 8) % 8
    local o = mode % 8
    if who:find("a", 1, true) or who:find("u", 1, true) then u = apply_tri(u, bits, op) end
    if who:find("a", 1, true) or who:find("g", 1, true) then g = apply_tri(g, bits, op) end
    if who:find("a", 1, true) or who:find("o", 1, true) then o = apply_tri(o, bits, op) end
    mode = u * 64 + g * 8 + o
end

local ok, ec, em = sys.call("vfs_chmod", path, mode)
if not ok then errln("chmod: " .. tostring(em or ec)) return 1 end
return 0
