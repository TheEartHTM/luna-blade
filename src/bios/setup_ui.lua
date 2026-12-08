-- LunaBIOS Extended Setup UI (/boot/bios_setup.lua on mem*)
-- Loaded by Stage 0 BootROM when user presses DEL/F2 and a memory module is present.

local ctx = ...
if type(ctx) ~= "table" then return end

local cmos = ctx.cmos
local hw = ctx.hw
local save_cmos = ctx.save_cmos
local G = ctx.raw_env or _G
local term, os, keys = G.term, G.os, G.keys or {}

local fields = { "boot", "delay", "min_v", "mem_wait", "fast", "boot_id" }
local idx = 1

local function col(fg, bg)
    if term and term.isColor and term.isColor() then
        if fg then term.setTextColor(fg) end
        if bg then term.setBackgroundColor(bg) end
    end
end

while true do
    col(1, 32768)
    term.clear()
    term.setCursorPos(1, 1)
    col(16)
    print("LunaBIOS Setup Utility - ERTH Ind.")
    col(256)
    print(("PWR: %s %.1fV | Storage: %d mod"):format(hw.power.state, hw.power.volts, #hw.storage))
    print("Up/Down: Select | Enter: Edit | Q: Save & Exit")
    print(string.rep("-", 48))

    for i, k in ipairs(fields) do
        col(i == idx and 16 or 1)
        print((i == idx and "> " or "  ") .. k .. " = " .. tostring(cmos[k]))
    end

    print("")
    col(2048)
    print("Detected Memory Modules (mem*):")
    col(256)
    for _, s in ipairs(hw.storage) do
        print(("  id=%-3d bay=%-2s /%-6s %d/%d B"):format(
            s.id or -1, tostring(s.bay), tostring(s.path), s.used or 0, s.capacity or 0
        ))
    end

    local ev, p1 = os.pullEvent("key")
    if ev == "key" then
        if p1 == (keys.up or 265) then
            idx = idx > 1 and (idx - 1) or #fields
        elseif p1 == (keys.down or 264) then
            idx = idx < #fields and (idx + 1) or 1
        elseif p1 == (keys.q or 81) then
            save_cmos()
            return true
        elseif p1 == (keys.enter or 257) then
            local k = fields[idx]
            col(16)
            G.write("New " .. k .. ": ")
            col(1)
            local val = G.read()
            if type(val) == "string" and val ~= "" then
                if type(cmos[k]) == "number" then
                    cmos[k] = tonumber(val) or cmos[k]
                else
                    cmos[k] = val
                end
                save_cmos()
            end
        end
    end
end
