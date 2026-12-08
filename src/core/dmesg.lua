-- Luna OS / ERTH Industries
-- Kernel ring buffer (dmesg) for hardware faults, HAL exceptions, and security audits

local dmesg = {}

local MAX_ENTRIES = 256
local ring = {}
local head = 0
local seq = 0
local clock_fn = nil

function dmesg.set_clock(fn)
    clock_fn = fn
end

local function now()
    if clock_fn then
        local ok, v = pcall(clock_fn)
        if ok and type(v) == "number" then
            return v
        end
    end
    return seq * 0.05
end

function dmesg.log(level, facility, message)
    seq = seq + 1
    head = (head % MAX_ENTRIES) + 1
    ring[head] = {
        seq = seq,
        time = now(),
        level = level or "INFO",
        facility = facility or "kern",
        message = tostring(message or ""),
    }
end

function dmesg.info(facility, message)
    dmesg.log("INFO", facility, message)
end

function dmesg.warn(facility, message)
    dmesg.log("WARN", facility, message)
end

function dmesg.err(facility, message)
    dmesg.log("ERR", facility, message)
end

function dmesg.sec(facility, message)
    dmesg.log("SEC", facility, message)
end

function dmesg.read_all()
    local out = {}
    local count = #ring
    if count == 0 then
        return out
    end
    if count < MAX_ENTRIES then
        for i = 1, count do
            out[i] = ring[i]
        end
        return out
    end
    -- Ring is full: oldest is head + 1
    local idx = 1
    for i = head + 1, MAX_ENTRIES do
        out[idx] = ring[i]
        idx = idx + 1
    end
    for i = 1, head do
        out[idx] = ring[i]
        idx = idx + 1
    end
    return out
end

function dmesg.tail(n)
    local all = dmesg.read_all()
    local count = #all
    n = n or 20
    if n >= count then
        return all
    end
    local out = {}
    local start = count - n + 1
    for i = start, count do
        out[#out + 1] = all[i]
    end
    return out
end

function dmesg.clear()
    ring = {}
    head = 0
end

return dmesg
