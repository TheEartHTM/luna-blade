-- Luna OS /sbin/login (ERTH Ind.)
-- Prompts for username and masked password, authenticates via kernel auth_login.

local hostname = sys.call("vfs_read_file", "/etc/hostname") or "luna"
hostname = hostname:gsub("[\r\n]+$", "")

while true do
    sys.call("fd_write", 1, "\n" .. hostname .. " login: ")
    local user = sys.call("fd_read", 0, 128)
    if not user then break end
    user = user:match("^%s*(.-)%s*$")
    if user ~= "" then
        local pass = sys.call("fd_read", 0, { prompt = "Password: ", mask = "*" })
        if not pass then break end
        local sh_pid, _, err = sys.call("auth_login", user, pass)
        if sh_pid then
            sys.call("proc_waitpid", sh_pid)
        else
            sys.call("fd_write", 2, "Login incorrect\n")
        end
    end
end
return 0
