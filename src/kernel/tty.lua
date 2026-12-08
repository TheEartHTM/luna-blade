-- Luna OS / ERTH Ind.
-- TTY Console Driver (/dev/tty0) over Safe HAL term + coroutine event yield

local tty_mod = {}

function tty_mod.new(hal)
    local term = hal and hal.term
    local w, h = 51, 19
    if term and term.getSize then
        local tw, th = term.getSize()
        if type(tw) == "number" and tw > 0 then w = tw end
        if type(th) == "number" and th > 0 then h = th end
    end

    local is_color = term and term.isColor and term.isColor() == true
    local history = {}

    local tty = {}

    function tty.get_size()
        return w, h
    end

    function tty.set_cursor(x, y)
        if term and term.setCursorPos then
            term.setCursorPos(x, y)
        end
    end

    function tty.set_blink(on)
        if term and term.setCursorBlink then
            term.setCursorBlink(on == true)
        end
    end

    function tty.set_color(fg, bg)
        if is_color and term then
            if fg and term.setTextColor then term.setTextColor(fg) end
            if bg and term.setBackgroundColor then term.setBackgroundColor(bg) end
        end
    end

    function tty.write_at(x, y, text, fg, bg)
        if not term then return end
        tty.set_color(fg, bg)
        term.setCursorPos(x, y)
        term.write(tostring(text or ""))
    end

    function tty.read_event()
        return coroutine.yield("event")
    end

    function tty.clear()
        if term then
            if is_color and term.setBackgroundColor then
                term.setBackgroundColor(32768)
            end
            term.clear()
            term.setCursorPos(1, 1)
        end
    end

    local function newline()
        if not term then return end
        local cx, cy = term.getCursorPos()
        cx, cy = cx or 1, cy or 1
        if cy >= h then
            term.scroll(1)
            term.setCursorPos(1, h)
        else
            term.setCursorPos(1, cy + 1)
        end
    end

    function tty.write(text)
        text = tostring(text or "")
        if not term then return #text end
        local i = 1
        local n = #text
        while i <= n do
            local nl = text:find("\n", i, true)
            local seg = nl and text:sub(i, nl - 1) or text:sub(i)
            -- Wrap long lines cleanly to terminal width
            while #seg > 0 do
                local cx, cy = term.getCursorPos()
                cx, cy = cx or 1, cy or 1
                local avail = math.max(1, w - cx + 1)
                if #seg <= avail then
                    term.write(seg)
                    seg = ""
                else
                    term.write(seg:sub(1, avail))
                    seg = seg:sub(avail + 1)
                    newline()
                end
            end
            if nl then
                newline()
                i = nl + 1
            else
                break
            end
        end
        return #text
    end

    function tty.read_line(prompt, opts)
        opts = opts or {}
        local mask = opts.mask
        if prompt and #prompt > 0 then
            tty.write(prompt)
        end
        if not term then
            local ev, line = coroutine.yield("event", "line")
            return tostring(line or "")
        end

        local sx, sy = term.getCursorPos()
        sx, sy = sx or 1, sy or 1
        local buf = ""
        local pos = 1
        local hist_idx = #history + 1
        local ctrl_held = false

        local function redraw()
            term.setCursorPos(sx, sy)
            local avail = math.max(1, w - sx + 1)
            local display = mask and string.rep(mask, #buf) or buf
            local start_off = 1
            if pos > avail then
                start_off = pos - avail + 1
            end
            local shown = display:sub(start_off, start_off + avail - 1)
            term.write(shown .. (" "):rep(math.max(0, avail - #shown)))
            local cur_x = math.min(w, sx + (pos - start_off))
            term.setCursorPos(cur_x, sy)
            if term.setCursorBlink then term.setCursorBlink(true) end
        end

        redraw()
        while true do
            local ev, p1 = coroutine.yield("event")
            if ev == "key" and (p1 == 29 or p1 == 341 or p1 == 345) then
                ctrl_held = true
            elseif ev == "key_up" and (p1 == 29 or p1 == 341 or p1 == 345) then
                ctrl_held = false
            elseif ctrl_held and ev == "key" and (p1 == 67 or p1 == 46) then
                if term.setCursorBlink then term.setCursorBlink(false) end
                term.write("^C")
                newline()
                return ""
            elseif ev == "char" and type(p1) == "string" then
                buf = buf:sub(1, pos - 1) .. p1 .. buf:sub(pos)
                pos = pos + #p1
                redraw()
            elseif ev == "paste" and type(p1) == "string" then
                local ins = p1:gsub("[\r\n]+", " ")
                buf = buf:sub(1, pos - 1) .. ins .. buf:sub(pos)
                pos = pos + #ins
                redraw()
            elseif ev == "key" then
                if p1 == 257 or p1 == 335 then -- Enter / KP Enter
                    if term.setCursorBlink then term.setCursorBlink(false) end
                    newline()
                    if not mask and #buf > 0 and history[#history] ~= buf then
                        history[#history + 1] = buf
                    end
                    return buf
                elseif p1 == 258 and not mask and type(opts.complete) == "function" then -- Tab
                    local new_buf, new_pos, matches = opts.complete(buf, pos)
                    if type(matches) == "table" and #matches > 1 then
                        newline()
                        tty.write(table.concat(matches, "  ") .. "\n")
                        if prompt and #prompt > 0 then tty.write(prompt) end
                        sx, sy = term.getCursorPos()
                        sx, sy = sx or 1, sy or 1
                    end
                    if type(new_buf) == "string" then
                        buf = new_buf
                        pos = tonumber(new_pos) or (#buf + 1)
                    end
                    redraw()
                elseif p1 == 259 then -- Backspace
                    if pos > 1 then
                        buf = buf:sub(1, pos - 2) .. buf:sub(pos)
                        pos = pos - 1
                        redraw()
                    end
                elseif p1 == 261 then -- Delete
                    if pos <= #buf then
                        buf = buf:sub(1, pos - 1) .. buf:sub(pos + 1)
                        redraw()
                    end
                elseif p1 == 263 then -- Left
                    if pos > 1 then pos = pos - 1; redraw() end
                elseif p1 == 262 then -- Right
                    if pos <= #buf then pos = pos + 1; redraw() end
                elseif p1 == 268 then -- Home
                    pos = 1; redraw()
                elseif p1 == 269 then -- End
                    pos = #buf + 1; redraw()
                elseif p1 == 265 and not mask then -- Up (history)
                    if hist_idx > 1 then
                        hist_idx = hist_idx - 1
                        buf = history[hist_idx] or ""
                        pos = #buf + 1
                        redraw()
                    end
                elseif p1 == 264 and not mask then -- Down (history)
                    if hist_idx <= #history then
                        hist_idx = hist_idx + 1
                        buf = history[hist_idx] or ""
                        pos = #buf + 1
                        redraw()
                    end
                end
            elseif ev == "line" and type(p1) == "string" then
                newline()
                return p1
            end
        end
    end

    function tty.as_fd_stdin()
        return {
            kind = "tty_in",
            can_read = true,
            can_write = false,
            read = function(_, mode)
                if type(mode) == "table" then
                    return tty.read_line(mode.prompt or "", mode)
                end
                return tty.read_line(type(mode) == "string" and mode or "")
            end,
        }
    end

    function tty.as_fd_stdout()
        return {
            kind = "tty_out",
            can_read = false,
            can_write = true,
            write = function(_, data)
                return tty.write(data)
            end,
        }
    end

    return tty
end

return tty_mod
