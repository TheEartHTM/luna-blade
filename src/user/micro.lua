-- micro - Terminal Text Editor for Luna OS (ERTH Ind.)
-- Runs in isolated userspace via sys.call() over VFS and raw TTY syscalls.

local args = { ... }
local target_path = args[1]

local w, h = sys.call("tty_size")
w = tonumber(w) or 51
h = tonumber(h) or 19
local view_h = math.max(4, h - 2)

local lines = { "" }
local cx, cy = 1, 1
local scroll_x, scroll_y = 0, 0
local dirty = false
local quit_warned = false
local clipboard = ""
local status_msg = "^S Save  ^Q Quit  ^K Cut  ^V Paste  ^F Find"
local status_col = 256
local ctrl_held = false

if target_path and target_path ~= "" then
    local st = sys.call("vfs_stat", target_path)
    if st then
        if st.kind == "dir" then
            sys.call("fd_write", 2, "micro: " .. target_path .. " is a directory\n")
            return 1
        end
        local data, ec, em = sys.call("vfs_read_file", target_path)
        if not data then
            sys.call("fd_write", 2, "micro: " .. tostring(em or ec) .. "\n")
            return 1
        end
        lines = {}
        for ln in (data .. "\n"):gmatch("([^\r\n]*)\n") do
            lines[#lines + 1] = ln
        end
        if #lines > 1 and lines[#lines] == "" and data:sub(-1) ~= "\n" then
            table.remove(lines)
        end
        if #lines == 0 then lines[1] = "" end
        status_msg = ("Opened %s (%d lines)"):format(target_path, #lines)
    else
        status_msg = ("New file: %s"):format(target_path)
    end
else
    status_msg = "New buffer (use ^S after naming or pass filename)"
end

local function clamp_cursor()
    if cy < 1 then cy = 1 end
    if cy > #lines then cy = #lines end
    local len = #lines[cy]
    if cx < 1 then cx = 1 end
    if cx > len + 1 then cx = len + 1 end
end

local function gutter_width()
    return math.max(3, #tostring(#lines)) + 1
end

local function ensure_visible()
    local gw = gutter_width()
    local text_w = math.max(8, w - gw)
    if cy - 1 < scroll_y then
        scroll_y = cy - 1
    elseif cy > scroll_y + view_h then
        scroll_y = cy - view_h
    end
    if cx - 1 < scroll_x then
        scroll_x = cx - 1
    elseif cx > scroll_x + text_w then
        scroll_x = cx - text_w
    end
end

local function pad_line(s, len)
    if #s >= len then return s:sub(1, len) end
    return s .. (" "):rep(len - #s)
end

local function render()
    ensure_visible()
    local gw = gutter_width()
    local text_w = math.max(8, w - gw)

    sys.call("tty_set_blink", false)
    for row = 1, view_h do
        local l_idx = scroll_y + row
        if l_idx <= #lines then
            local num_str = ("%" .. (gw - 1) .. "d "):format(l_idx)
            sys.call("tty_write_at", 1, row, num_str, l_idx == cy and 2048 or 128, 32768)
            local slice = lines[l_idx]:sub(scroll_x + 1, scroll_x + text_w)
            sys.call("tty_write_at", gw + 1, row, pad_line(slice, text_w), 1, 32768)
        else
            sys.call("tty_write_at", 1, row, pad_line("~", w), 128, 32768)
        end
    end

    -- Status bar (row h - 1)
    local fname = target_path or "[unnamed]"
    if dirty then fname = fname .. " [+]" end
    local pos_info = ("Ln %d, Col %d"):format(cy, cx)
    local bar_pad = math.max(1, w - #fname - #pos_info)
    local bar = (fname .. (" "):rep(bar_pad) .. pos_info):sub(1, w)
    sys.call("tty_write_at", 1, h - 1, pad_line(bar, w), 32768, 2048)

    -- Message / Shortcut bar (row h)
    sys.call("tty_write_at", 1, h, pad_line(status_msg, w), status_col, 32768)

    -- Position hardware cursor
    local screen_x = gw + (cx - scroll_x)
    local screen_y = cy - scroll_y
    sys.call("tty_set_cursor", screen_x, screen_y)
    sys.call("tty_set_color", 1, 32768)
    sys.call("tty_set_blink", true)
end

local function save_file()
    if not target_path or target_path == "" then
        status_msg = "No filename! Pass path: micro <file>"
        status_col = 16384
        return false
    end
    local content = table.concat(lines, "\n")
    local written, ec, em = sys.call("vfs_write_file", target_path, content)
    if not written then
        status_msg = ("Save failed: %s"):format(tostring(em or ec))
        status_col = 16384
        return false
    end
    dirty = false
    quit_warned = false
    status_msg = ("Saved %s (%d B)"):format(target_path, written)
    status_col = 32
    return true
end

local function prompt_find()
    sys.call("tty_write_at", 1, h, pad_line("Find: ", w), 2048, 32768)
    sys.call("tty_set_cursor", 7, h)
    local q = ""
    while true do
        local ev, p1 = sys.call("tty_read_event")
        if ev == "char" and type(p1) == "string" then
            q = q .. p1
            sys.call("tty_write_at", 7, h, pad_line(q, w - 6), 1, 32768)
            sys.call("tty_set_cursor", math.min(w, 7 + #q), h)
        elseif ev == "key" then
            if p1 == 257 or p1 == 335 then -- Enter
                break
            elseif p1 == 259 and #q > 0 then -- Backspace
                q = q:sub(1, #q - 1)
                sys.call("tty_write_at", 7, h, pad_line(q, w - 6), 1, 32768)
                sys.call("tty_set_cursor", math.min(w, 7 + #q), h)
            elseif p1 == 256 then -- Escape
                status_msg = "Find cancelled"
                status_col = 256
                return
            end
        end
    end
    if q == "" then return end
    for pass = 0, #lines - 1 do
        local idx = ((cy - 1 + pass) % #lines) + 1
        local start_col = (pass == 0) and (cx + 1) or 1
        local found = lines[idx]:find(q, start_col, true)
        if found then
            cy = idx
            cx = found
            status_msg = ("Found '%s' at Ln %d"):format(q, idx)
            status_col = 32
            return
        end
    end
    status_msg = ("Not found: '%s'"):format(q)
    status_col = 16384
end

local function insert_text(s)
    local ln = lines[cy]
    lines[cy] = ln:sub(1, cx - 1) .. s .. ln:sub(cx)
    cx = cx + #s
    dirty = true
    quit_warned = false
end

local function is_ctrl(k)
    return k == 341 or k == 345 or k == 29 or k == 157
end

sys.call("sys_clear")
render()

while true do
    local ev, p1, p2, p3 = sys.call("tty_read_event")
    if ev == "key" then
        if is_ctrl(p1) then
            ctrl_held = true
        elseif ctrl_held and p1 == 83 then -- Ctrl+S
            save_file()
        elseif ctrl_held and p1 == 81 then -- Ctrl+Q
            if dirty and not quit_warned then
                quit_warned = true
                status_msg = "Unsaved! Press ^Q again to quit or ^S to save"
                status_col = 16
            else
                break
            end
        elseif ctrl_held and p1 == 75 then -- Ctrl+K (cut line)
            clipboard = lines[cy]
            if #lines == 1 then
                lines[1] = ""
            else
                table.remove(lines, cy)
            end
            clamp_cursor()
            dirty = true
            quit_warned = false
            status_msg = "Cut line"
            status_col = 256
        elseif ctrl_held and (p1 == 86 or p1 == 85) then -- Ctrl+V / Ctrl+U (paste line)
            if clipboard ~= "" then
                table.insert(lines, cy + 1, clipboard)
                cy = cy + 1
                cx = 1
                dirty = true
                quit_warned = false
                status_msg = "Pasted line"
                status_col = 256
            end
        elseif ctrl_held and p1 == 70 then -- Ctrl+F (find)
            prompt_find()
        elseif p1 == 265 then -- Up
            cy = cy - 1; clamp_cursor()
        elseif p1 == 264 then -- Down
            cy = cy + 1; clamp_cursor()
        elseif p1 == 263 then -- Left
            if cx > 1 then
                cx = cx - 1
            elseif cy > 1 then
                cy = cy - 1
                cx = #lines[cy] + 1
            end
        elseif p1 == 262 then -- Right
            if cx <= #lines[cy] then
                cx = cx + 1
            elseif cy < #lines then
                cy = cy + 1
                cx = 1
            end
        elseif p1 == 268 then -- Home
            cx = 1
        elseif p1 == 269 then -- End
            cx = #lines[cy] + 1
        elseif p1 == 266 then -- PageUp
            cy = math.max(1, cy - view_h); clamp_cursor()
        elseif p1 == 267 then -- PageDown
            cy = math.min(#lines, cy + view_h); clamp_cursor()
        elseif p1 == 258 then -- Tab
            insert_text("    ")
        elseif p1 == 257 or p1 == 335 then -- Enter with auto-indent
            local ln = lines[cy]
            local indent = ln:match("^(%s*)") or ""
            local rest = ln:sub(cx)
            lines[cy] = ln:sub(1, cx - 1)
            table.insert(lines, cy + 1, indent .. rest)
            cy = cy + 1
            cx = #indent + 1
            dirty = true
            quit_warned = false
        elseif p1 == 259 then -- Backspace
            if cx > 1 then
                local ln = lines[cy]
                lines[cy] = ln:sub(1, cx - 2) .. ln:sub(cx)
                cx = cx - 1
                dirty = true
                quit_warned = false
            elseif cy > 1 then
                local prev_len = #lines[cy - 1]
                lines[cy - 1] = lines[cy - 1] .. lines[cy]
                table.remove(lines, cy)
                cy = cy - 1
                cx = prev_len + 1
                dirty = true
                quit_warned = false
            end
        elseif p1 == 261 then -- Delete
            local ln = lines[cy]
            if cx <= #ln then
                lines[cy] = ln:sub(1, cx - 1) .. ln:sub(cx + 1)
                dirty = true
                quit_warned = false
            elseif cy < #lines then
                lines[cy] = ln .. lines[cy + 1]
                table.remove(lines, cy + 1)
                dirty = true
                quit_warned = false
            end
        end
    elseif ev == "key_up" then
        if is_ctrl(p1) then
            ctrl_held = false
        end
    elseif ev == "char" and type(p1) == "string" and not ctrl_held then
        insert_text(p1)
    elseif ev == "mouse_click" and type(p2) == "number" and type(p3) == "number" then
        if p3 >= 1 and p3 <= view_h then
            local target_y = scroll_y + p3
            if target_y <= #lines then
                cy = target_y
                cx = math.max(1, (p2 - gutter_width()) + scroll_x)
                clamp_cursor()
            end
        end
    elseif ev == "mouse_scroll" and type(p1) == "number" then
        scroll_y = math.max(0, math.min(math.max(0, #lines - view_h), scroll_y + p1))
    end
    render()
end

sys.call("tty_set_blink", false)
sys.call("tty_set_color", 1, 32768)
sys.call("sys_clear")
return 0
