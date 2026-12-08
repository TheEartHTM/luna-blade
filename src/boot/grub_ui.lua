-- LunaGRUB Interactive Boot Menu & Cmdline Editor
-- ERTH Ind. | Supports Up/Down selection, Enter boot, 'e' cmdline edit, 'c' rescue CLI.

local grub_ui = {}

local function get_size(term)
    local w, h = 51, 19
    if term and term.getSize then
        local tw, th = term.getSize()
        if type(tw) == "number" and tw > 0 then w = tw end
        if type(th) == "number" and th > 0 then h = th end
    end
    return w, h
end

local function set_colors(term, is_c, fg, bg)
    if not is_c or not term then return end
    if fg and term.setTextColor then term.setTextColor(fg) end
    if bg and term.setBackgroundColor then term.setBackgroundColor(bg) end
end

local function edit_cmdline(raw_env, entry)
    local term = raw_env.term
    local is_c = term and term.isColor and term.isColor()
    set_colors(term, is_c, 1, 32768)
    if term then term.clear() term.setCursorPos(1, 1) end

    set_colors(term, is_c, 2048, 32768)
    raw_env.print("LunaGRUB Cmdline Editor - " .. tostring(entry.title))
    set_colors(term, is_c, 256, 32768)
    raw_env.print("Current: " .. tostring(entry.cmdline))
    raw_env.print("Enter new cmdline (blank = keep current):")
    set_colors(term, is_c, 1, 32768)
    raw_env.write("linux> ")
    local ok, line = pcall(raw_env.read)
    if ok and type(line) == "string" and line ~= "" then
        entry.cmdline = line
    end
end

local function rescue_cli(raw_env, boot_root)
    local term, fs, os_api = raw_env.term, raw_env.fs, raw_env.os
    local is_c = term and term.isColor and term.isColor()
    set_colors(term, is_c, 1, 32768)
    if term then term.clear() term.setCursorPos(1, 1) end
    raw_env.print("LunaGRUB rescue shell (ls, cat, boot, reboot, halt)")

    while true do
        raw_env.write("grub> ")
        local ok, ln = pcall(raw_env.read)
        if not ok or type(ln) ~= "string" then return nil end
        local cmd, arg = ln:match("^%s*(%S+)%s*(.-)%s*$")
        if cmd == "boot" or cmd == "exit" then
            return nil
        elseif cmd == "reboot" then
            if os_api and os_api.reboot then os_api.reboot() end
            return nil
        elseif cmd == "halt" then
            if os_api and os_api.shutdown then os_api.shutdown() end
            return nil
        elseif cmd == "ls" then
            local p = (arg ~= "" and arg) or boot_root
            if fs and fs.list then
                local ok_l, items = pcall(fs.list, p)
                if ok_l and type(items) == "table" then
                    raw_env.print(table.concat(items, "  "))
                else
                    raw_env.print("error: cannot list " .. p)
                end
            end
        elseif cmd == "cat" and arg ~= "" then
            if fs and fs.open then
                local fh = fs.open(arg, "r")
                if fh then
                    raw_env.print(fh.readAll())
                    fh.close()
                else
                    raw_env.print("error: cannot open " .. arg)
                end
            end
        elseif cmd and cmd ~= "" then
            raw_env.print("unknown command: " .. cmd)
        end
    end
end

function grub_ui.select(raw_env, cfg, boot_root)
    local entries = cfg.entries or {}
    if #entries == 0 then
        return { title = "Luna Default", kernel = "/src/kernel/boot_kernel.lua", cmdline = "root=/dev/md0p1 rw" }
    end

    local idx = math.min(#entries, math.max(1, (cfg.default or 0) + 1))
    local timeout = tonumber(cfg.timeout) or 3
    if timeout <= 0 then
        return entries[idx]
    end

    local term, os_api = raw_env.term, raw_env.os
    if not os_api or not os_api.pullEvent or not os_api.startTimer then
        return entries[idx]
    end

    local w, h = get_size(term)
    local is_c = term and term.isColor and term.isColor()
    local countdown = math.floor(timeout)

    local function render()
        if not term then return end
        set_colors(term, is_c, 1, 32768)
        term.clear()
        term.setCursorPos(1, 1)

        set_colors(term, is_c, 2048, 32768)
        local title = "LunaGRUB v0.2  (ERTH Ind.)"
        local pad = math.max(0, math.floor((w - #title) / 2))
        raw_env.print((" "):rep(pad) .. title)

        set_colors(term, is_c, 256, 32768)
        raw_env.print("+" .. ("-"):rep(w - 2) .. "+")

        local box_rows = math.max(4, h - 8)
        for r = 1, box_rows do
            local e = entries[r]
            if e then
                local label = " " .. e.title
                if #label > (w - 4) then label = label:sub(1, w - 4) end
                local line = label .. (" "):rep(math.max(0, w - 2 - #label))
                term.write("|")
                if r == idx then
                    set_colors(term, is_c, 32768, 2048) -- inverted lightBlue highlight
                else
                    set_colors(term, is_c, 1, 32768)
                end
                term.write(line)
                set_colors(term, is_c, 256, 32768)
                raw_env.print("|")
            else
                raw_env.print("|" .. (" "):rep(w - 2) .. "|")
            end
        end

        raw_env.print("+" .. ("-"):rep(w - 2) .. "+")
        set_colors(term, is_c, 1, 32768)
        raw_env.print("Up/Dn: Select  Enter: Boot  e: Edit  c: CLI")
        if countdown then
            set_colors(term, is_c, 256, 32768)
            raw_env.print(("Auto-booting in %ds..."):format(countdown))
        end
        set_colors(term, is_c, 1, 32768)
    end

    render()
    local tid = os_api.startTimer(1)

    while true do
        local ev, p1 = os_api.pullEvent()
        if ev == "timer" and p1 == tid and countdown then
            countdown = countdown - 1
            if countdown <= 0 then
                return entries[idx]
            end
            render()
            tid = os_api.startTimer(1)
        elseif ev == "key" then
            countdown = nil -- cancel auto-boot on any key press
            if p1 == 265 then -- Up
                idx = idx > 1 and (idx - 1) or #entries
                render()
            elseif p1 == 264 then -- Down
                idx = idx < #entries and (idx + 1) or 1
                render()
            elseif p1 == 257 or p1 == 335 then -- Enter
                return entries[idx]
            elseif p1 == 69 then -- 'e' edit cmdline
                edit_cmdline(raw_env, entries[idx])
                render()
            elseif p1 == 67 then -- 'c' rescue CLI
                rescue_cli(raw_env, boot_root)
                render()
            end
        end
    end
end

return grub_ui
