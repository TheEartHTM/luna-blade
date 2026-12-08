local args = { ... }
local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local uname = args[1]
if not uname then errln("usage: useradd <username> [password]") return 1 end
local pass = args[2]
if not pass then
    pass = sys.call("fd_read", 0, { prompt = "Password for " .. uname .. ": ", mask = "*" }) or ""
end
local ok, ec, em = sys.call("auth_useradd", uname, pass)
if not ok then errln("useradd: " .. tostring(em or ec)) return 1 end
outln("Created user " .. uname)
return 0
