-- Luna Shell (/bin/sh) - ERTH Ind.
-- Runs strictly in isolated userspace via sys.call() (no CraftOS fs/cee/rom access).

local function out(s)
    sys.call("fd_write", 1, tostring(s or ""))
end

local function outln(s)
    out(tostring(s or "") .. "\n")
end

local function errln(s)
    sys.call("fd_write", 2, tostring(s or "") .. "\n")
end

local function read_all_fd(fd)
    local chunks = {}
    while true do
        local d = sys.call("fd_read", fd, 4096)
        if not d or d == "" then break end
        chunks[#chunks + 1] = d
    end
    return table.concat(chunks)
end

local sh_state = {
    vars = {
        PATH = "/bin:/sbin",
        SHELL = "/bin/sh",
        HOME = "/root",
        USER = "root",
        ["?"] = "0",
    },
    pos_args = {},
    script_name = "/bin/sh",
    aliases = {},
    funcs = {},
    last_status = 0,
}

do
    local me = sys.call("auth_whoami")
    if me and me.user then
        sh_state.vars.USER = me.user
        sh_state.vars.HOME = (me.user == "root") and "/root" or ("/home/" .. me.user)
    end
end

local eval_line_or_block
local run_pipeline
local exec_stage_fn

local function eval_capture(cmd_str)
    local rfd, wfd = sys.call("pipe")
    if not rfd then return "" end
    local pid = sys.call("proc_spawn", {
        name = "subshell",
        fn = function()
            sys.call("fd_dup2", wfd, 1)
            return eval_line_or_block(cmd_str)
        end,
    })
    if pid then sys.call("proc_waitpid", pid) end
    sys.call("fd_close", wfd)
    local out_str = read_all_fd(rfd)
    sys.call("fd_close", rfd)
    return (out_str:gsub("[\r\n]+$", ""))
end

local function expand_raw_str(s)
    local out = {}
    local i, n = 1, #s
    while i <= n do
        local ch = s:sub(i, i)
        if ch == "\\" and i < n then
            out[#out + 1] = s:sub(i + 1, i + 1)
            i = i + 2
        elseif ch == "`" then
            local j = s:find("`", i + 1, true)
            if j then
                out[#out + 1] = eval_capture(s:sub(i + 1, j - 1))
                i = j + 1
            else
                out[#out + 1] = ch
                i = i + 1
            end
        elseif ch == "$" then
            local nxt = s:sub(i + 1, i + 1)
            if nxt == "(" then
                local depth, j = 1, i + 2
                while j <= n and depth > 0 do
                    local c = s:sub(j, j)
                    if c == "(" then depth = depth + 1
                    elseif c == ")" then depth = depth - 1 end
                    j = j + 1
                end
                out[#out + 1] = eval_capture(s:sub(i + 2, j - 2))
                i = j
            elseif nxt == "{" then
                local j = s:find("}", i + 2, true)
                if j then
                    local key = s:sub(i + 2, j - 1)
                    if key == "?" then
                        out[#out + 1] = tostring(sh_state.last_status or 0)
                    elseif key == "#" then
                        out[#out + 1] = tostring(#sh_state.pos_args)
                    elseif key == "@" or key == "*" then
                        out[#out + 1] = table.concat(sh_state.pos_args, " ")
                    elseif key == "0" then
                        out[#out + 1] = tostring(sh_state.script_name)
                    elseif key:match("^%d+$") then
                        out[#out + 1] = tostring(sh_state.pos_args[tonumber(key)] or "")
                    elseif key == "PWD" then
                        out[#out + 1] = sys.getcwd()
                    else
                        out[#out + 1] = tostring(sh_state.vars[key] or "")
                    end
                    i = j + 1
                else
                    out[#out + 1] = ch
                    i = i + 1
                end
            elseif nxt == "?" then
                out[#out + 1] = tostring(sh_state.last_status or 0)
                i = i + 2
            elseif nxt == "#" then
                out[#out + 1] = tostring(#sh_state.pos_args)
                i = i + 2
            elseif nxt == "@" or nxt == "*" then
                out[#out + 1] = table.concat(sh_state.pos_args, " ")
                i = i + 2
            elseif nxt:match("%d") then
                local d = s:match("^%d+", i + 1)
                local idx = tonumber(d)
                if idx == 0 then
                    out[#out + 1] = tostring(sh_state.script_name)
                else
                    out[#out + 1] = tostring(sh_state.pos_args[idx] or "")
                end
                i = i + 1 + #d
            elseif nxt:match("[%a_]") then
                local name = s:match("^[%a_][%w_]*", i + 1)
                if name == "PWD" then
                    out[#out + 1] = sys.getcwd()
                else
                    out[#out + 1] = tostring(sh_state.vars[name] or "")
                end
                i = i + 1 + #name
            else
                out[#out + 1] = "$"
                i = i + 1
            end
        else
            out[#out + 1] = ch
            i = i + 1
        end
    end
    return table.concat(out)
end

-- Parse a single command line into pipeline stages:
-- { { argv = {...}, out_file = "...", append = bool }, ... }
local function parse_pipeline(line)
    local stages = {}
    local cur_tokens = {}
    local i = 1
    local n = #line

    local function push_stage()
        if #cur_tokens > 0 then
            stages[#stages + 1] = { tokens = cur_tokens }
            cur_tokens = {}
        end
    end

    while i <= n do
        local ch = line:sub(i, i)
        if ch == " " or ch == "\t" then
            i = i + 1
        elseif ch == "|" then
            push_stage()
            i = i + 1
        elseif ch == "<" then
            cur_tokens[#cur_tokens + 1] = { val = "<", op = true }
            i = i + 1
        elseif line:sub(i, i + 1) == "2>" then
            if line:sub(i + 2, i + 2) == ">" then
                cur_tokens[#cur_tokens + 1] = { val = "2>>", op = true }
                i = i + 3
            else
                cur_tokens[#cur_tokens + 1] = { val = "2>", op = true }
                i = i + 2
            end
        elseif ch == ">" then
            if line:sub(i + 1, i + 1) == ">" then
                cur_tokens[#cur_tokens + 1] = { val = ">>", op = true }
                i = i + 2
            else
                cur_tokens[#cur_tokens + 1] = { val = ">", op = true }
                i = i + 1
            end
        elseif ch == '"' or ch == "'" then
            local q = ch
            i = i + 1
            local buf = {}
            while i <= n and line:sub(i, i) ~= q do
                if q == '"' and line:sub(i, i) == "\\" and i < n then
                    buf[#buf + 1] = line:sub(i, i + 1)
                    i = i + 2
                else
                    buf[#buf + 1] = line:sub(i, i)
                    i = i + 1
                end
            end
            i = i + 1
            local raw = table.concat(buf)
            cur_tokens[#cur_tokens + 1] = { val = (q == "'") and raw or expand_raw_str(raw), quoted = q }
        else
            local buf = {}
            while i <= n do
                local c = line:sub(i, i)
                if c == " " or c == "\t" or c == "|" or c == ">" or c == "<" then break end
                if c == "$" and line:sub(i + 1, i + 1) == "(" then
                    local depth, j = 1, i + 2
                    while j <= n and depth > 0 do
                        local cc = line:sub(j, j)
                        if cc == "(" then depth = depth + 1
                        elseif cc == ")" then depth = depth - 1 end
                        j = j + 1
                    end
                    buf[#buf + 1] = line:sub(i, j - 1)
                    i = j
                elseif c == "\\" and i < n then
                    buf[#buf + 1] = line:sub(i, i + 1)
                    i = i + 2
                else
                    buf[#buf + 1] = c
                    i = i + 1
                end
            end
            local raw = table.concat(buf)
            if raw == "~" then
                raw = sh_state.vars.HOME or "/root"
            elseif raw:sub(1, 2) == "~/" then
                raw = (sh_state.vars.HOME or "/root") .. raw:sub(2)
            else
                raw = expand_raw_str(raw)
            end
            cur_tokens[#cur_tokens + 1] = { val = raw }
        end
    end
    push_stage()

    -- Expand alias for first token of each stage
    for _, st in ipairs(stages) do
        local first = st.tokens[1]
        if first and not first.op and not first.quoted and sh_state.aliases[first.val] then
            local al_stages = parse_pipeline(sh_state.aliases[first.val])
            if al_stages[1] and #al_stages[1].tokens > 0 then
                local merged = {}
                for _, t in ipairs(al_stages[1].tokens) do merged[#merged + 1] = t end
                for k = 2, #st.tokens do merged[#merged + 1] = st.tokens[k] end
                st.tokens = merged
            end
        end
    end

    -- Expand unquoted globs (* and ?)
    local function expand_glob(pat)
        local dir_part, base_pat = pat:match("^(.-)([^/]+)$")
        if not base_pat or not base_pat:find("[*?]") then return { pat } end
        local search_dir
        if dir_part == "" then
            search_dir = sys.getcwd()
        elseif dir_part == "/" then
            search_dir = "/"
        elseif dir_part:sub(1, 1) == "/" then
            search_dir = dir_part:gsub("/$", "")
        else
            local cwd = sys.getcwd()
            search_dir = (cwd == "/" and "" or cwd) .. "/" .. dir_part:gsub("/$", "")
        end
        local items = sys.call("vfs_listdir", search_dir)
        if not items then return { pat } end
        local lua_pat = "^" .. base_pat:gsub("([().%+-^$%%[%]])", "%%%1"):gsub("%*", ".*"):gsub("%?", ".") .. "$"
        local show_dot = (base_pat:sub(1, 1) == ".")
        local matches = {}
        for _, e in ipairs(items) do
            if e.name ~= "." and e.name ~= ".." and (show_dot or e.name:sub(1, 1) ~= ".") then
                if e.name:match(lua_pat) then
                    matches[#matches + 1] = dir_part .. e.name
                end
            end
        end
        if #matches == 0 then return { pat } end
        table.sort(matches)
        return matches
    end

    -- Extract > / >> redirects per stage
    for _, st in ipairs(stages) do
        local argv = {}
        local j = 1
        while j <= #st.tokens do
            local tok = st.tokens[j]
            if tok.op and (tok.val == ">" or tok.val == ">>") then
                local nxt = st.tokens[j + 1]
                st.out_file = nxt and nxt.val or nil
                st.append = (tok.val == ">>")
                j = j + 2
            elseif tok.op and tok.val == "<" then
                local nxt = st.tokens[j + 1]
                st.in_file = nxt and nxt.val or nil
                j = j + 2
            elseif tok.op and (tok.val == "2>" or tok.val == "2>>") then
                local nxt = st.tokens[j + 1]
                st.err_file = nxt and nxt.val or nil
                st.err_append = (tok.val == "2>>")
                j = j + 2
            elseif not tok.quoted and tok.val:find("[*?]") then
                for _, m in ipairs(expand_glob(tok.val)) do argv[#argv + 1] = m end
                j = j + 1
            else
                argv[#argv + 1] = tok.val
                j = j + 1
            end
        end
        st.argv = argv
    end
    return stages
end

local builtins = {}
local run_pipeline
local exec_stage_fn

local function resolve_rel(path)
    if not path or path == "" then return path end
    if path:sub(1, 1) == "/" then return path end
    local clean = path:gsub("^%./", "")
    local cwd = sys.getcwd()
    return (cwd == "/" and "" or cwd) .. "/" .. clean
end

local function expand_sh_vars(line, script_path, sargs)
    local all = table.concat(sargs, " ")
    local out = line:gsub("%$@", all):gsub("%$%*", all):gsub("%$#", tostring(#sargs)):gsub("%$0", script_path)
    out = out:gsub("%$(%d+)", function(n)
        return sargs[tonumber(n)] or ""
    end)
    return out
end

local function run_sh_script(script_path, sargs)
    local p = resolve_rel(script_path)
    local src, ec, em = sys.call("vfs_read_file", p)
    if not src then
        errln("sh: " .. tostring(script_path) .. ": " .. tostring(em or ec))
        return 1
    end
    local prev_args, prev_name = sh_state.pos_args, sh_state.script_name
    sh_state.pos_args = sargs or {}
    sh_state.script_name = p
    local code = eval_line_or_block(src)
    sh_state.pos_args, sh_state.script_name = prev_args, prev_name
    return tonumber(code) or 0
end

builtins["true"] = function() return 0 end
builtins["false"] = function() return 1 end
builtins[":"] = function() return 0 end

builtins.export = function(argv)
    if #argv == 1 then
        local keys = {}
        for k in pairs(sh_state.vars) do if k ~= "?" then keys[#keys + 1] = k end end
        table.sort(keys)
        for _, k in ipairs(keys) do outln("declare -x " .. k .. "=\"" .. tostring(sh_state.vars[k]) .. "\"") end
        return 0
    end
    for i = 2, #argv do
        local k, v = argv[i]:match("^([%a_][%w_]*)=(.*)$")
        if k then sh_state.vars[k] = v end
    end
    return 0
end

builtins["local"] = builtins.export

builtins.unset = function(argv)
    for i = 2, #argv do sh_state.vars[argv[i]] = nil end
    return 0
end

builtins.env = function()
    local keys = {}
    for k in pairs(sh_state.vars) do if k ~= "?" then keys[#keys + 1] = k end end
    table.sort(keys)
    for _, k in ipairs(keys) do outln(k .. "=" .. tostring(sh_state.vars[k])) end
    return 0
end

builtins.alias = function(argv)
    if #argv == 1 then
        for k, v in pairs(sh_state.aliases) do outln("alias " .. k .. "='" .. v .. "'") end
        return 0
    end
    for i = 2, #argv do
        local k, v = argv[i]:match("^([^=]+)=(.*)$")
        if k then
            sh_state.aliases[k] = v
        elseif sh_state.aliases[argv[i]] then
            outln("alias " .. argv[i] .. "='" .. sh_state.aliases[argv[i]] .. "'")
        else
            errln("alias: " .. argv[i] .. ": not found")
            return 1
        end
    end
    return 0
end

builtins.unalias = function(argv)
    for i = 2, #argv do sh_state.aliases[argv[i]] = nil end
    return 0
end

builtins.read = function(argv)
    local line = sys.call("fd_read", 0, 1024)
    if not line then return 1 end
    line = line:gsub("[\r\n]+$", "")
    local var = argv[2] or "REPLY"
    sh_state.vars[var] = line
    return 0
end

local function eval_test_expr(args)
    if #args == 0 then return false end
    local function eval_primary(idx)
        local tok = args[idx]
        if tok == "!" then
            local ok, nxt = eval_primary(idx + 1)
            return not ok, nxt
        end
        if tok == "-e" or tok == "-f" or tok == "-d" or tok == "-L" or tok == "-s" then
            local p = resolve_rel(args[idx + 1] or "")
            local st = p ~= "" and sys.call("vfs_stat", p) or nil
            if tok == "-e" then return st ~= nil, idx + 2 end
            if tok == "-f" then return st ~= nil and st.kind == "file", idx + 2 end
            if tok == "-d" then return st ~= nil and st.kind == "dir", idx + 2 end
            if tok == "-L" then return st ~= nil and st.kind == "symlink", idx + 2 end
            if tok == "-s" then return st ~= nil and (tonumber(st.size) or 0) > 0, idx + 2 end
        elseif tok == "-z" then
            return (args[idx + 1] or "") == "", idx + 2
        elseif tok == "-n" then
            return (args[idx + 1] or "") ~= "", idx + 2
        end
        local op = args[idx + 1]
        if op == "=" or op == "==" or op == "!=" or op == "-eq" or op == "-ne" or op == "-lt" or op == "-le" or op == "-gt" or op == "-ge" then
            local a, b = args[idx] or "", args[idx + 2] or ""
            local res = false
            if op == "=" or op == "==" then res = (a == b)
            elseif op == "!=" then res = (a ~= b)
            else
                local na, nb = tonumber(a), tonumber(b)
                if na and nb then
                    if op == "-eq" then res = (na == nb)
                    elseif op == "-ne" then res = (na ~= nb)
                    elseif op == "-lt" then res = (na < nb)
                    elseif op == "-le" then res = (na <= nb)
                    elseif op == "-gt" then res = (na > nb)
                    elseif op == "-ge" then res = (na >= nb) end
                end
            end
            return res, idx + 3
        end
        return (tok ~= nil and tok ~= ""), idx + 1
    end

    local res, i = eval_primary(1)
    while i <= #args do
        local logic = args[i]
        if logic == "-a" or logic == "&&" then
            local r2, nxt = eval_primary(i + 1)
            res = res and r2
            i = nxt
        elseif logic == "-o" or logic == "||" then
            local r2, nxt = eval_primary(i + 1)
            res = res or r2
            i = nxt
        else
            break
        end
    end
    return res
end

builtins.test = function(argv)
    local args = {}
    for i = 2, #argv do args[#args + 1] = argv[i] end
    return eval_test_expr(args) and 0 or 1
end

builtins["["] = function(argv)
    if argv[#argv] ~= "]" then errln("[: missing ']'") return 2 end
    local args = {}
    for i = 2, #argv - 1 do args[#args + 1] = argv[i] end
    return eval_test_expr(args) and 0 or 1
end

builtins["[["] = function(argv)
    if argv[#argv] ~= "]]" then errln("[[: missing ']]'") return 2 end
    local args = {}
    for i = 2, #argv - 1 do args[#args + 1] = argv[i] end
    return eval_test_expr(args) and 0 or 1
end

builtins.help = function()
    outln("Luna Shell builtins:")
    outln("  ls, cd, pwd, cat, echo, grep, wc, mkdir, rm, touch, chmod")
    outln("  micro, which, sh, test, [, export, alias, env, whoami, id")
    outln("  passwd, useradd, su, sudo, uname, ps, kill, dmesg, lsblk, systemctl")
    outln("  power, clear, exit")
    outln("Supports PATH, pipes (|), redirects (> / >>), and bash scripts.")
    return 0
end

local function find_in_path(cmd)
    if not cmd or cmd == "" then return nil end
    if cmd:find("/", 1, true) then
        local p = resolve_rel(cmd)
        local st = sys.call("vfs_stat", p)
        if st and st.kind == "file" then return p end
        return nil
    end
    local path_env = sh_state.vars.PATH or "/bin:/sbin"
    for dir in path_env:gmatch("[^:]+") do
        local base = dir:gsub("/$", "")
        for _, cand in ipairs({ base .. "/" .. cmd, base .. "/" .. cmd .. ".lua", base .. "/" .. cmd .. ".sh" }) do
            local st = sys.call("vfs_stat", cand)
            if st and st.kind == "file" then return cand end
        end
    end
    return nil
end

builtins.which = function(argv)
    local cmd = argv[2]
    if not cmd then errln("usage: which <command>") return 1 end
    if builtins[cmd] then
        outln(cmd .. ": shell built-in command")
        return 0
    end
    local found = find_in_path(cmd)
    if found then
        outln(found)
        return 0
    end
    errln("which: no " .. cmd .. " in (" .. (sh_state.vars.PATH or "/bin:/sbin") .. ")")
    return 1
end

builtins.sh = function(argv)
    if argv[2] == "-c" and type(argv[3]) == "string" then
        return tonumber(eval_line_or_block(argv[3])) or 0
    end
    if not argv[2] then errln("usage: sh <script.sh> [args...]") return 1 end
    local upk = table.unpack or unpack
    return run_sh_script(argv[2], { upk(argv, 3) })
end

builtins.pwd = function()
    outln(sys.getcwd())
    return 0
end

builtins.clear = function()
    sys.call("sys_clear")
    return 0
end

builtins.echo = function(argv)
    local no_nl, esc = false, false
    local idx = 2
    while idx <= #argv and argv[idx]:match("^%-[ne]+$") do
        if argv[idx]:find("n", 1, true) then no_nl = true end
        if argv[idx]:find("e", 1, true) then esc = true end
        idx = idx + 1
    end
    local parts = {}
    for i = idx, #argv do parts[#parts + 1] = argv[i] end
    local text = table.concat(parts, " ")
    if esc then
        text = text:gsub("\\n", "\n"):gsub("\\t", "\t"):gsub("\\r", "\r"):gsub("\\\\", "\\")
    end
    if no_nl then out(text) else outln(text) end
    return 0
end

builtins.lua = function(argv)
    if not argv[2] then errln("usage: lua <script.lua>") return 1 end
    local fn, err = loadfile(argv[2])
    if not fn then errln("lua: " .. tostring(err)) return 1 end
    local upk = table.unpack or unpack
    local ok, r = pcall(fn, upk(argv, 3))
    if not ok then errln("lua runtime: " .. tostring(r)) return 1 end
    return tonumber(r) or 0
end

exec_stage_fn = function(argv)
    local cmd = argv[1]
    if not cmd then return 0 end
    local ak, av = cmd:match("^([%a_][%w_]*)=(.*)$")
    if ak and #argv == 1 then
        sh_state.vars[ak] = av
        return 0
    end
    if sh_state.funcs[cmd] then
        local upk = table.unpack or unpack
        local prev_args = sh_state.pos_args
        sh_state.pos_args = { upk(argv, 2) }
        local code, sig = eval_line_or_block(sh_state.funcs[cmd])
        sh_state.pos_args = prev_args
        if sig == "return" then return tonumber(code) or 0 end
        return tonumber(code) or 0, sig
    end
    if builtins[cmd] then
        return builtins[cmd](argv)
    end
    local upk = table.unpack or unpack
    local found = find_in_path(cmd)
    if found then
        if found:sub(-3) == ".sh" then
            return run_sh_script(found, { upk(argv, 2) })
        end
        local head = sys.call("vfs_read_file", found)
        if type(head) == "string" and head:sub(1, 2) == "#!" then
            return run_sh_script(found, { upk(argv, 2) })
        end
        return builtins.lua({ "lua", found, upk(argv, 2) })
    end
    errln(cmd .. ": command not found")
    return 127
end

local in_proc_builtins = {
    export = true, ["local"] = true, unset = true, alias = true, unalias = true,
    read = true, test = true, ["["] = true, ["[["] = true, ["true"] = true,
    ["false"] = true, [":"] = true, echo = true, pwd = true, which = true,
}

run_pipeline = function(stages, bg)
    if #stages == 0 then return 0 end

    -- Single stage without pipe: state-mutating builtins & control commands run in shell process directly
    if #stages == 1 and not bg then
        local argv = stages[1].argv
        local cmd = argv[1]
        if cmd == "cd" then
            local target = argv[2] or sh_state.vars.HOME or "/root"
            local res, ec, em = sys.call("proc_chdir", target)
            if not res then errln("cd: " .. tostring(em or ec)) return 1 end
            return 0
        elseif cmd == "exit" then
            return tonumber(argv[2]) or sh_state.last_status, "exit"
        elseif cmd == "return" then
            return tonumber(argv[2]) or sh_state.last_status, "return"
        elseif cmd == "break" then
            return 0, "break"
        elseif cmd == "continue" then
            return 0, "continue"
        elseif cmd == "poweroff" then
            sys.call("sys_poweroff")
            return nil, "exit"
        elseif cmd == "reboot" then
            sys.call("sys_reboot")
            return nil, "exit"
        elseif not stages[1].out_file and not stages[1].in_file and not stages[1].err_file
            and (in_proc_builtins[cmd] or sh_state.funcs[cmd] or (cmd and cmd:match("^[%a_][%w_]*=") and #argv == 1)) then
            return exec_stage_fn(argv)
        end
    end

    -- Spawn each pipeline stage with connected pipes and optional file redirects
    local pids = {}
    local prev_r = nil

    for idx, st in ipairs(stages) do
        local is_last = (idx == #stages)
        local next_r, next_w
        if not is_last then
            next_r, next_w = sys.call("pipe")
        end

        local in_fd = prev_r
        if idx == 1 and st.in_file then
            local f, ec, em = sys.call("fd_open", st.in_file, "r")
            if not f then
                errln(("redirect < %s: %s"):format(st.in_file, tostring(em or ec)))
                if prev_r then sys.call("fd_close", prev_r) end
                if next_r then sys.call("fd_close", next_r) end
                if next_w then sys.call("fd_close", next_w) end
                return 1
            end
            in_fd = f
        end

        local out_fd = next_w
        if is_last and st.out_file then
            local fmode = st.append and "a" or "w"
            local f, ec, em = sys.call("fd_open", st.out_file, fmode)
            if not f then
                errln(("redirect %s: %s"):format(st.out_file, tostring(em or ec)))
                if prev_r then sys.call("fd_close", prev_r) end
                if in_fd and in_fd ~= prev_r then sys.call("fd_close", in_fd) end
                if next_r then sys.call("fd_close", next_r) end
                if next_w then sys.call("fd_close", next_w) end
                return 1
            end
            out_fd = f
        end

        local err_fd = nil
        if st.err_file then
            local emode = st.err_append and "a" or "w"
            local f, ec, em = sys.call("fd_open", st.err_file, emode)
            if not f then
                errln(("redirect 2> %s: %s"):format(st.err_file, tostring(em or ec)))
                if prev_r then sys.call("fd_close", prev_r) end
                if in_fd and in_fd ~= prev_r then sys.call("fd_close", in_fd) end
                if out_fd and out_fd ~= next_w then sys.call("fd_close", out_fd) end
                if next_r then sys.call("fd_close", next_r) end
                if next_w then sys.call("fd_close", next_w) end
                return 1
            end
            err_fd = f
        end

        local argv = st.argv
        local pid = sys.call("proc_spawn", {
            name = argv[1] or "sh_cmd",
            fn = function()
                if in_fd then sys.call("fd_dup2", in_fd, 0) sys.call("fd_close", in_fd) end
                if out_fd then sys.call("fd_dup2", out_fd, 1) sys.call("fd_close", out_fd) end
                if err_fd then sys.call("fd_dup2", err_fd, 2) sys.call("fd_close", err_fd) end
                if next_r then sys.call("fd_close", next_r) end
                return exec_stage_fn(argv)
            end,
        })
        pids[#pids + 1] = pid

        if prev_r then sys.call("fd_close", prev_r) end
        if in_fd and in_fd ~= prev_r then sys.call("fd_close", in_fd) end
        if next_w then sys.call("fd_close", next_w) end
        if is_last and st.out_file and out_fd then sys.call("fd_close", out_fd) end
        if err_fd then sys.call("fd_close", err_fd) end
        prev_r = next_r
    end

    if bg then
        outln("[bg] pid " .. tostring(pids[#pids]))
        return 0
    end

    local last_code = 0
    for _, pid in ipairs(pids) do
        last_code = sys.call("proc_waitpid", pid)
    end
    return last_code
end

local function eval_and_or(cmd_line)
    local parts, ops = {}, {}
    local i, n, start = 1, #cmd_line, 1
    local q, pdepth = nil, 0
    while i <= n do
        local c = cmd_line:sub(i, i)
        if c == "\\" and q ~= "'" and i < n then
            i = i + 2
        elseif c == "'" or c == '"' then
            if q == c then q = nil elseif not q then q = c end
            i = i + 1
        elseif not q then
            if c == "(" then pdepth = pdepth + 1; i = i + 1
            elseif c == ")" and pdepth > 0 then pdepth = pdepth - 1; i = i + 1
            elseif pdepth == 0 and (cmd_line:sub(i, i + 1) == "&&" or cmd_line:sub(i, i + 1) == "||") then
                parts[#parts + 1] = cmd_line:sub(start, i - 1)
                ops[#ops + 1] = cmd_line:sub(i, i + 1)
                i = i + 2
                start = i
            else
                i = i + 1
            end
        else
            i = i + 1
        end
    end
    parts[#parts + 1] = cmd_line:sub(start)

    local code, sig = 0, nil
    for idx, part in ipairs(parts) do
        local trimmed = part:match("^%s*(.-)%s*$")
        local run_it = true
        if idx > 1 then
            local op = ops[idx - 1]
            if op == "&&" and code ~= 0 then run_it = false
            elseif op == "||" and code == 0 then run_it = false end
        end
        if run_it and trimmed ~= "" then
            local bg = false
            if trimmed:match("%s+&$") or trimmed:match("^[^&]+&$") then
                bg = true
                trimmed = trimmed:gsub("%s*&$", "")
            end
            code, sig = run_pipeline(parse_pipeline(trimmed), bg)
            code = tonumber(code) or 0
            sh_state.last_status = code
            sh_state.vars["?"] = tostring(code)
            if sig then return code, sig end
        end
    end
    return code, sig
end

local function split_statements(text)
    local stmts = {}
    local i, n, start = 1, #text, 1
    local q, pdepth = nil, 0
    while i <= n do
        local c = text:sub(i, i)
        if c == "\\" and q ~= "'" and i < n then
            i = i + 2
        elseif c == "'" or c == '"' then
            if q == c then q = nil elseif not q then q = c end
            i = i + 1
        elseif not q then
            if c == "#" and (i == start or text:sub(i - 1, i - 1):match("[%s;]")) then
                local line_part = text:sub(start, i - 1):match("^%s*(.-)%s*$")
                if line_part ~= "" then stmts[#stmts + 1] = line_part end
                local nl = text:find("\n", i, true)
                i = nl and (nl + 1) or (n + 1)
                start = i
            elseif c == "(" then pdepth = pdepth + 1; i = i + 1
            elseif c == ")" and pdepth > 0 then pdepth = pdepth - 1; i = i + 1
            elseif pdepth == 0 and (c == "\n" or c == "\r" or c == ";") then
                local s = text:sub(start, i - 1):match("^%s*(.-)%s*$")
                if s ~= "" then stmts[#stmts + 1] = s end
                i = i + 1
                start = i
            else
                i = i + 1
            end
        else
            i = i + 1
        end
    end
    local tail = text:sub(start):match("^%s*(.-)%s*$")
    if tail ~= "" then stmts[#stmts + 1] = tail end
    return stmts
end

local function find_block_end(stmts, idx, open_kw, close_kw)
    local depth = 1
    local i = idx
    while i <= #stmts do
        local s = stmts[i]
        local first = s:match("^(%S+)")
        if first == open_kw then depth = depth + 1
        elseif first == close_kw then
            depth = depth - 1
            if depth == 0 then return i end
        end
        i = i + 1
    end
    return #stmts + 1
end

local function eval_stmts(stmts, i_start, i_end)
    local i = i_start
    local code, sig = 0, nil
    while i <= i_end do
        local s = stmts[i]
        -- Function definition: name() { ... } or function name { ... }
        local fn_name, rest_fn = s:match("^([%a_][%w_]*)%s*%(%)%s*%{?(.*)$")
        if not fn_name then fn_name, rest_fn = s:match("^function%s+([%a_][%w_]*)%s*%{?(.*)$") end
        if fn_name and (s:find("{", 1, true) or (stmts[i + 1] and stmts[i + 1]:sub(1, 1) == "{")) then
            local body = {}
            local cur = rest_fn:match("^%s*(.-)%s*$"):gsub("^{%s*", "")
            i = i + 1
            local depth = 1
            if cur ~= "" then
                if cur:match("%}$") then
                    local inner = cur:gsub("%s*%}$", "")
                    if inner ~= "" then body[#body + 1] = inner end
                    depth = 0
                else
                    body[#body + 1] = cur
                end
            end
            while depth > 0 and i <= i_end do
                local line = stmts[i]
                if line == "{" then depth = depth + 1
                elseif line == "}" then depth = depth - 1
                elseif line:match("%}$") and depth == 1 then
                    local inner = line:gsub("%s*%}$", "")
                    if inner ~= "" then body[#body + 1] = inner end
                    depth = 0
                else
                    body[#body + 1] = line
                end
                i = i + 1
            end
            sh_state.funcs[fn_name] = table.concat(body, "\n")
        elseif s:match("^if%s+") then
            local fi_idx = find_block_end(stmts, i + 1, "if", "fi")
            -- Collect branches: { cond_stmts = {...}, body_stmts = {...} }
            local branches = {}
            local cur_cond = { (s:gsub("^if%s+", "")) }
            local cur_body = nil
            local j = i + 1
            local depth = 0
            while j < fi_idx do
                local sj = stmts[j]
                local kw = sj:match("^(%S+)")
                if kw == "if" then depth = depth + 1
                elseif kw == "fi" then depth = depth - 1 end
                if depth == 0 and kw == "then" and not cur_body then
                    cur_body = {}
                    local after = sj:match("^then%s+(.+)$")
                    if after then cur_body[#cur_body + 1] = after end
                elseif depth == 0 and (kw == "elif" or kw == "else") then
                    branches[#branches + 1] = { cond = cur_cond, body = cur_body or {} }
                    if kw == "elif" then
                        cur_cond = { (sj:gsub("^elif%s+", "")) }
                        cur_body = nil
                    else
                        cur_cond = nil
                        cur_body = {}
                        local after = sj:match("^else%s+(.+)$")
                        if after then cur_body[#cur_body + 1] = after end
                    end
                elseif cur_body then
                    cur_body[#cur_body + 1] = sj
                else
                    cur_cond[#cur_cond + 1] = sj
                end
                j = j + 1
            end
            branches[#branches + 1] = { cond = cur_cond, body = cur_body or {} }
            for _, br in ipairs(branches) do
                local take = true
                if br.cond then
                    local c_code = eval_stmts(br.cond, 1, #br.cond)
                    take = (c_code == 0)
                end
                if take then
                    code, sig = eval_stmts(br.body, 1, #br.body)
                    break
                end
            end
            if sig then return code, sig end
            i = fi_idx + 1
        elseif s:match("^while%s+") then
            local done_idx = find_block_end(stmts, i + 1, "while", "done")
            local cond_stmts = { (s:gsub("^while%s+", "")) }
            local body_stmts = {}
            local j = i + 1
            local in_body, depth = false, 0
            while j < done_idx do
                local sj = stmts[j]
                local kw = sj:match("^(%S+)")
                if kw == "while" or kw == "for" then depth = depth + 1
                elseif kw == "done" then depth = depth - 1 end
                if depth == 0 and not in_body and kw == "do" then
                    in_body = true
                    local after = sj:match("^do%s+(.+)$")
                    if after then body_stmts[#body_stmts + 1] = after end
                elseif in_body then
                    body_stmts[#body_stmts + 1] = sj
                else
                    cond_stmts[#cond_stmts + 1] = sj
                end
                j = j + 1
            end
            while true do
                local c_code = eval_stmts(cond_stmts, 1, #cond_stmts)
                if c_code ~= 0 then break end
                local b_code, b_sig = eval_stmts(body_stmts, 1, #body_stmts)
                code = b_code
                if b_sig == "break" then break
                elseif b_sig == "exit" or b_sig == "return" then return b_code, b_sig end
            end
            i = done_idx + 1
        elseif s:match("^for%s+") then
            local done_idx = find_block_end(stmts, i + 1, "for", "done")
            local var_name, list_raw = s:match("^for%s+([%a_][%w_]*)%s+in%s*(.*)$")
            local body_stmts = {}
            local j = i + 1
            local in_body, depth = false, 0
            while j < done_idx do
                local sj = stmts[j]
                local kw = sj:match("^(%S+)")
                if kw == "while" or kw == "for" then depth = depth + 1
                elseif kw == "done" then depth = depth - 1 end
                if depth == 0 and not in_body and kw == "do" then
                    in_body = true
                    local after = sj:match("^do%s+(.+)$")
                    if after then body_stmts[#body_stmts + 1] = after end
                elseif in_body then
                    body_stmts[#body_stmts + 1] = sj
                end
                j = j + 1
            end
            if var_name then
                local expanded = expand_raw_str(list_raw or "")
                for item in expanded:gmatch("%S+") do
                    sh_state.vars[var_name] = item
                    local b_code, b_sig = eval_stmts(body_stmts, 1, #body_stmts)
                    code = b_code
                    if b_sig == "break" then break
                    elseif b_sig == "exit" or b_sig == "return" then return b_code, b_sig end
                end
            end
            i = done_idx + 1
        else
            code, sig = eval_and_or(s)
            if sig then return code, sig end
            i = i + 1
        end
    end
    return code, sig
end

eval_line_or_block = function(text)
    local stmts = split_statements(text or "")
    if #stmts == 0 then return 0 end
    return eval_stmts(stmts, 1, #stmts)
end

local sh_args = { ... }
if sh_args[1] == "-c" and type(sh_args[2]) == "string" then
    local code = eval_line_or_block(sh_args[2])
    return tonumber(code) or 0
end

local function shell_complete(buf, pos)
    local left = buf:sub(1, pos - 1)
    local right = buf:sub(pos)
    local before_word, word = left:match("^(.*%s)(%S*)$")
    if not before_word then before_word, word = "", left end
    local is_cmd = (before_word == "" or before_word:match("[|;&]%s*$") ~= nil) and not word:find("/", 1, true)

    local seen, matches = {}, {}
    local function add_match(m)
        if not seen[m] then seen[m] = true matches[#matches + 1] = m end
    end

    local dir_part = ""
    if is_cmd then
        for k in pairs(builtins) do
            if k:sub(1, #word) == word then add_match(k) end
        end
        for k in pairs(sh_state.aliases) do
            if k:sub(1, #word) == word then add_match(k) end
        end
        for k in pairs(sh_state.funcs) do
            if k:sub(1, #word) == word then add_match(k) end
        end
        local path_env = sh_state.vars.PATH or "/bin:/sbin"
        for dir in path_env:gmatch("[^:]+") do
            local items = sys.call("vfs_listdir", dir:gsub("/$", "")) or {}
            for _, e in ipairs(items) do
                if e.kind ~= 2 then
                    local name = e.name:gsub("%.lua$", ""):gsub("%.sh$", "")
                    if name:sub(1, #word) == word then add_match(name) end
                end
            end
        end
    else
        local dp, fp = word:match("^(.-)([^/]*)$")
        dir_part = dp or ""
        local file_part = fp or ""
        local search_dir
        if dir_part == "" then
            search_dir = sys.getcwd()
        elseif dir_part == "/" then
            search_dir = "/"
        elseif dir_part:sub(1, 1) == "/" then
            search_dir = dir_part:gsub("/$", "")
        else
            local cwd = sys.getcwd()
            search_dir = (cwd == "/" and "" or cwd) .. "/" .. dir_part:gsub("/$", "")
        end
        local items = sys.call("vfs_listdir", search_dir) or {}
        local show_dot = (file_part:sub(1, 1) == ".")
        for _, e in ipairs(items) do
            if e.name ~= "." and e.name ~= ".." and (show_dot or e.name:sub(1, 1) ~= ".") then
                if e.name:sub(1, #file_part) == file_part then
                    add_match((e.kind == 2) and (e.name .. "/") or e.name)
                end
            end
        end
    end

    if #matches == 0 then return nil end
    table.sort(matches)
    local lcp = matches[1]
    for i = 2, #matches do
        local m = matches[i]
        local k = 0
        while k < #lcp and k < #m and lcp:sub(k + 1, k + 1) == m:sub(k + 1, k + 1) do
            k = k + 1
        end
        lcp = lcp:sub(1, k)
    end

    local suffix = ""
    if #matches == 1 and lcp:sub(-1) ~= "/" then suffix = " " end
    local completed = dir_part .. lcp .. suffix
    local new_buf = before_word .. completed .. right
    local new_pos = #before_word + #completed + 1
    return new_buf, new_pos, matches
end

outln("Luna Shell (ERTH Ind.) - type 'help'")
while true do
    local me = sys.call("auth_whoami") or { user = "root", euid = 0 }
    local host = (sys.call("vfs_read_file", "/etc/hostname") or "luna-blade"):gsub("[\r\n]+$", "")
    if host == "" then host = "luna-blade" end
    local mark = (me.euid == 0) and "#" or "$"
    local prompt = ("[%s@%s %s]%s "):format(me.user, host, sys.getcwd(), mark)
    out(prompt)
    local line = sys.call("fd_read", 0, { complete = shell_complete })
    if not line then break end
    line = line:match("^%s*(.-)%s*$")
    if line ~= "" then
        local _, signal_exit = eval_line_or_block(line)
        if signal_exit == "exit" then break end
    end
end
return 0
