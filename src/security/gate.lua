-- Luna OS / ERTH Industries
-- Security Gate (Reference Monitor) and Userspace Sandbox
-- Enforces credential checks, capability validation, and complete hiding of CraftOS paths (rom/cee/mem*).

local errno = require("src.core.errno")
local dmesg = require("src.core.dmesg")

local gate = {}

gate.CAP_SYS_ADMIN   = "CAP_SYS_ADMIN"
gate.CAP_SYS_RAWIO   = "CAP_SYS_RAWIO"
gate.CAP_POWER_CTRL  = "CAP_POWER_CTRL"
gate.CAP_DAC_OVERRIDE = "CAP_DAC_OVERRIDE"
gate.CAP_NET_ADMIN   = "CAP_NET_ADMIN"
gate.CAP_KILL        = "CAP_KILL"
gate.CAP_SETUID      = "CAP_SETUID"

gate.R_OK = 4
gate.W_OK = 2
gate.X_OK = 1

local FORBIDDEN_HOST_NAMES = {
    rom = true,
    cee = true,
}

function gate.new_cred(opts)
    opts = opts or {}
    local caps = {}
    if type(opts.caps) == "table" then
        for k, v in pairs(opts.caps) do
            if type(k) == "number" then
                caps[v] = true
            elseif v then
                caps[k] = true
            end
        end
    end
    return {
        pid = opts.pid or 1,
        ppid = opts.ppid or 0,
        uid = opts.uid or 0,
        euid = opts.euid or opts.uid or 0,
        gid = opts.gid or 0,
        egid = opts.egid or opts.gid or 0,
        groups = opts.groups or {},
        cwd = opts.cwd or "/",
        umask = opts.umask or 0x12, -- 022 octal
        caps = caps,
    }
end

function gate.has_cap(cred, cap)
    if not cred then
        return false
    end
    if cred.euid == 0 then
        return true
    end
    return cred.caps and cred.caps[cap] == true
end

local function in_group(cred, gid)
    if cred.egid == gid then
        return true
    end
    for _, g in ipairs(cred.groups or {}) do
        if g == gid then
            return true
        end
    end
    return false
end

-- Check UNIX DAC bits (mode is standard rwxrwxrwx integer, e.g. 0755 = 493, 0600 = 384).
function gate.check_dac(cred, meta, want_mask)
    if not cred or not meta then
        return false
    end
    if cred.euid == 0 or gate.has_cap(cred, gate.CAP_DAC_OVERRIDE) then
        -- Root still requires at least one execute bit for X_OK on regular files
        if want_mask == gate.X_OK and meta.kind == "file" then
            local mode = meta.mode or 0
            local any_x = (math.floor(mode / 64) % 2 == 1)
                or (math.floor(mode / 8) % 2 == 1)
                or (mode % 2 == 1)
            return any_x
        end
        return true
    end

    local mode = meta.mode or 0
    local perm_bits
    if cred.euid == (meta.uid or 0) then
        perm_bits = math.floor(mode / 64) % 8
    elseif in_group(cred, meta.gid or 0) then
        perm_bits = math.floor(mode / 8) % 8
    else
        perm_bits = mode % 8
    end

    -- Check all requested bits (4=R, 2=W, 1=X)
    local r_need = math.floor(want_mask / 4) % 2
    local w_need = math.floor(want_mask / 2) % 2
    local x_need = want_mask % 2

    local r_have = math.floor(perm_bits / 4) % 2
    local w_have = math.floor(perm_bits / 2) % 2
    local x_have = perm_bits % 2

    return (r_need == 0 or r_have == 1)
        and (w_need == 0 or w_have == 1)
        and (x_need == 0 or x_have == 1)
end

-- Normalize a Luna VFS path safely. Prevents traversal above '/' and rejects host escape tricks.
function gate.normalize_path(path, cwd)
    if type(path) ~= "string" or path == "" then
        return nil, errno.EINVAL
    end
    if path:find("\0", 1, true) then
        return nil, errno.EINVAL
    end

    local full = path
    if path:sub(1, 1) ~= "/" then
        local base = cwd or "/"
        if base:sub(-1) ~= "/" then
            base = base .. "/"
        end
        full = base .. path
    end

    local parts = {}
    for seg in full:gmatch("[^/]+") do
        if seg == ".." then
            if #parts > 0 then
                table.remove(parts)
            end
        elseif seg ~= "." and seg ~= "" then
            parts[#parts + 1] = seg
        end
    end

    return "/" .. table.concat(parts, "/")
end

-- Validate that a number passed into hardware/HAL is finite and not NaN.
function gate.is_valid_number(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

function gate.new_router()
    local handlers = {}
    local policies = {}

    local router = {}

    function router.register(op, policy_fn, handler_fn)
        policies[op] = policy_fn
        handlers[op] = handler_fn
    end

    function router.dispatch(cred, op, ...)
        if type(cred) ~= "table" then
            dmesg.sec("gate", "Missing credentials for syscall: " .. tostring(op))
            return nil, errno.EPERM, "invalid process credentials"
        end
        if type(op) ~= "string" then
            return nil, errno.EINVAL, "invalid syscall name"
        end

        local handler = handlers[op]
        if not handler then
            dmesg.warn("gate", ("pid=%d unknown syscall %s"):format(cred.pid or -1, op))
            return nil, errno.ENOSYS, "syscall not implemented"
        end

        local policy = policies[op]
        if policy then
            local allowed, err_code, err_msg = policy(cred, ...)
            if not allowed then
                local code = err_code or errno.EACCES
                dmesg.sec("gate", ("DENY pid=%d uid=%d op=%s [%s]: %s"):format(
                    cred.pid or -1, cred.euid or -1, op, errno.name(code), tostring(err_msg or "denied")
                ))
                return nil, code, err_msg or "permission denied"
            end
        end

        local ok, r1, r2, r3, r4 = pcall(handler, cred, ...)
        if not ok then
            local code, msg = errno.from_native(r1)
            dmesg.err("gate", ("syscall fault op=%s [%s]: %s"):format(op, errno.name(code), msg))
            return nil, code, msg
        end
        return r1, r2, r3, r4
    end

    return router
end

-- Helper to bind a chunk's environment across Lua 5.1/LuaJIT (setfenv) and Lua 5.2+/5.4 (load with env).
local function compile_in_env(code, chunkname, env)
    if type(code) ~= "string" then
        return nil, "code must be a string"
    end
    -- Reject precompiled Lua bytecode to prevent bytecode-verifier escapes
    if code:sub(1, 1) == "\27" then
        return nil, "binary bytecode loading is forbidden"
    end

    if setfenv then
        local fn, err = (loadstring or load)(code, chunkname or "=(luna)")
        if not fn then
            return nil, err
        end
        setfenv(fn, env)
        return fn
    else
        return load(code, chunkname or "=(luna)", "t", env)
    end
end

-- Build a completely isolated userspace environment for a process.
-- Hides CraftOS globals (fs, cee, peripheral, shell, multishell, redstone, http, debug, rom, mem*).
function gate.create_process_env(cred, syscall_fn, raw_env)
    raw_env = raw_env or _G
    local env = {}
    env._G = env
    env._VERSION = raw_env._VERSION or _VERSION

    -- Pure safe Lua primitives only
    local safe_globals = {
        "assert", "error", "ipairs", "next", "pairs", "pcall", "xpcall",
        "select", "tonumber", "tostring", "type", "unpack",
    }
    for _, k in ipairs(safe_globals) do
        if raw_env[k] ~= nil then
            env[k] = raw_env[k]
        end
    end

    local function shallow_copy(src, blacklist)
        if type(src) ~= "table" then
            return nil
        end
        local dst = {}
        for k, v in pairs(src) do
            if not (blacklist and blacklist[k]) then
                dst[k] = v
            end
        end
        return dst
    end

    env.math = shallow_copy(raw_env.math)
    env.string = shallow_copy(raw_env.string, { dump = true }) -- forbid string.dump to avoid bytecode tampering
    env.table = shallow_copy(raw_env.table)
    env.bit32 = shallow_copy(raw_env.bit32)
    env.bit = shallow_copy(raw_env.bit)
    env.coroutine = shallow_copy(raw_env.coroutine)

    -- Userspace syscall bridge bound strictly to this process's cred inside closure
    env.sys = {
        call = function(op, ...)
            return syscall_fn(cred, op, ...)
        end,
        getpid = function()
            return cred.pid
        end,
        getuid = function()
            return cred.uid
        end,
        geteuid = function()
            return cred.euid
        end,
        getcwd = function()
            return cred.cwd
        end,
    }

    -- Restricted OS subset (no os.run, os.loadAPI, os.shutdown, os.reboot bypassing kernel)
    env.os = {
        clock = function()
            return syscall_fn(cred, "sys_clock")
        end,
        time = function(spec)
            return syscall_fn(cred, "sys_time", spec)
        end,
        exit = function(code)
            return syscall_fn(cred, "proc_exit", code or 0)
        end,
        getenv = function(name)
            return syscall_fn(cred, "proc_getenv", name)
        end,
        sleep = function(secs)
            return syscall_fn(cred, "proc_sleep", secs)
        end,
    }

    -- Safe load/loadstring bound exclusively to `env`
    local function safe_load(code, chunkname)
        return compile_in_env(code, chunkname, env)
    end
    env.load = safe_load
    env.loadstring = safe_load

    env.loadfile = function(path)
        local norm, err_c = gate.normalize_path(path, cred.cwd)
        if not norm then
            return nil, errno.name(err_c)
        end
        local data, read_err = syscall_fn(cred, "vfs_read_file", norm)
        if not data then
            return nil, tostring(read_err or "cannot open file")
        end
        return compile_in_env(data, "@" .. norm, env)
    end

    env.dofile = function(path)
        local fn, err = env.loadfile(path)
        if not fn then
            error(err, 2)
        end
        return fn()
    end

    local mod_cache = {}
    env.require = function(mod)
        if mod_cache[mod] ~= nil then return mod_cache[mod] end
        local rel = tostring(mod):gsub("%.", "/") .. ".lua"
        local fn, err = env.loadfile("/lib/" .. rel)
        if not fn then
            fn, err = env.loadfile("/usr/lib/" .. rel)
        end
        if not fn then
            error("require '" .. tostring(mod) .. "': " .. tostring(err), 2)
        end
        local res = fn(mod)
        if res == nil then res = true end
        mod_cache[mod] = res
        return res
    end

    -- Explicitly keep host APIs hidden (even from accidental global lookup)
    for host_name, _ in pairs(FORBIDDEN_HOST_NAMES) do
        env[host_name] = nil
    end

    return env
end

return gate
