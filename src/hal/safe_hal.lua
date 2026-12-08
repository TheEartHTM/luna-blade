-- Luna OS / ERTH Industries
-- Safe HAL: wraps all CC:Tweaked and CC:CE (cee_addon) native APIs and dynamic peripheral handles
-- so that no native LuaException can crash the kernel or bypass error normalization.

local errno = require("src.core.errno")
local dmesg = require("src.core.dmesg")

local unpack_fn = table.unpack or unpack
local pack_fn = table.pack or function(...)
    return { n = select("#", ...), ... }
end

local safe_hal = {}

local function is_fatal_vm_error(msg)
    local low = tostring(msg or ""):lower()
    return low == "terminated"
        or low:match(":%d+: terminated$") ~= nil
        or low:find("too long without yielding", 1, true) ~= nil
        or low:find("hardabort", 1, true) ~= nil
end

local function is_array_of_handles(tbl)
    if type(tbl) ~= "table" then
        return false
    end
    local count = #tbl
    if count == 0 then
        return false
    end
    for i = 1, count do
        if type(tbl[i]) ~= "table" then
            return false
        end
    end
    return true
end

local function has_callable_methods(tbl)
    if type(tbl) ~= "table" then
        return false
    end
    for _, v in pairs(tbl) do
        if type(v) == "function" then
            return true
        end
    end
    return false
end

local wrap_value

-- Wrap a single native function with xpcall/pcall and errno mapping.
-- Preserves all multiple return values on success; returns (nil, errno, msg) on failure.
function safe_hal.wrap_fn(fn, label, opts)
    opts = opts or {}
    if type(fn) ~= "function" then
        return fn
    end

    return function(...)
        local res = pack_fn(pcall(fn, ...))
        local ok = res[1]
        if not ok then
            local raw_err = res[2]
            if not opts.catch_vm_abort and is_fatal_vm_error(raw_err) then
                error(raw_err, 0)
            end
            local code, msg = errno.from_native(raw_err)
            dmesg.err("hal", ("%s failed [%s]: %s"):format(label or "native", errno.name(code), msg))
            return nil, code, msg
        end

        -- Handle CC:Tweaked convention where (nil, "error string") is returned without throwing
        if res.n >= 2 and res[2] == nil and type(res[3]) == "string" then
            local code, msg = errno.from_native(res[3])
            dmesg.warn("hal", ("%s returned nil [%s]: %s"):format(label or "native", errno.name(code), msg))
            return nil, code, msg
        end

        if opts.wrap_handles then
            for i = 2, res.n do
                res[i] = wrap_value(res[i], (label or "handle") .. "#" .. tostring(i - 1), opts, {})
            end
        end

        return unpack_fn(res, 2, res.n)
    end
end

wrap_value = function(val, label, opts, seen)
    if type(val) ~= "table" then
        return val
    end
    if seen[val] then
        return seen[val]
    end

    if has_callable_methods(val) then
        local proxy = {}
        seen[val] = proxy
        for k, v in pairs(val) do
            if type(v) == "function" then
                proxy[k] = safe_hal.wrap_fn(v, label .. "." .. tostring(k), opts)
            elseif type(v) == "table" then
                proxy[k] = wrap_value(v, label .. "." .. tostring(k), opts, seen)
            else
                proxy[k] = v
            end
        end
        return proxy
    end

    if is_array_of_handles(val) then
        local out = {}
        seen[val] = out
        for i = 1, #val do
            out[i] = wrap_value(val[i], label .. "[" .. tostring(i) .. "]", opts, seen)
        end
        return out
    end

    return val
end

function safe_hal.wrap_table(tbl, name, opts)
    if type(tbl) ~= "table" then
        return nil
    end
    opts = opts or { wrap_handles = true }
    return wrap_value(tbl, name or "api", opts, {})
end

-- Build a complete HAL bundle by capturing and wrapping all host APIs from raw_env (default _G).
function safe_hal.init(raw_env, opts)
    raw_env = raw_env or _G
    opts = opts or { wrap_handles = true }

    if raw_env.os and type(raw_env.os.clock) == "function" then
        dmesg.set_clock(raw_env.os.clock)
    end

    local hal = {
        _raw = {},
        capabilities = {},
    }

    local api_names = {
        "cee",
        "fs",
        "peripheral",
        "term",
        "os",
        "redstone",
        "rs",
        "http",
        "rednet",
        "settings",
        "pocket",
        "commands",
    }

    for _, name in ipairs(api_names) do
        local raw_api = raw_env[name]
        if type(raw_api) == "table" then
            hal._raw[name] = raw_api
            hal[name] = safe_hal.wrap_table(raw_api, name, opts)
            hal.capabilities[name] = true
        else
            hal.capabilities[name] = false
        end
    end

    -- Detect whether debug.sethook exists in host VM (for scheduler / sandbox awareness)
    hal.capabilities.debug = type(raw_env.debug) == "table"
    hal.capabilities.debug_sethook = hal.capabilities.debug and type(raw_env.debug.sethook) == "function"
    hal.capabilities.string_pack = type(raw_env.string) == "table" and type(raw_env.string.pack) == "function"

    function hal.call(subsystem, method, ...)
        local sub = hal[subsystem]
        if type(sub) ~= "table" or type(sub[method]) ~= "function" then
            return nil, errno.ENOSYS, ("HAL subsystem/method unavailable: %s.%s"):format(tostring(subsystem), tostring(method))
        end
        return sub[method](...)
    end

    dmesg.info("hal", "Safe HAL initialized")
    return hal
end

return safe_hal
