-- Luna OS / ERTH Ind.
-- User & Group Database (/etc/passwd, /etc/shadow, /etc/group)
-- Passwords are stored exclusively as salted SHA-256 hashes in 0600 root-only /etc/shadow.

local sha256 = require("src.security.sha256")
local errno = require("src.core.errno")
local dmesg = require("src.core.dmesg")

local users = {}

local function parse_passwd(text)
    local map, list = {}, {}
    for line in tostring(text or ""):gmatch("[^\r\n]+") do
        local name, pw, uid, gid, gecos, home, sh = line:match("^([^:]+):([^:]*):(%d+):(%d+):([^:]*):([^:]*):([^:]*)$")
        if name then
            local rec = {
                name = name,
                pw = pw,
                uid = tonumber(uid),
                gid = tonumber(gid),
                gecos = gecos,
                home = home,
                shell = sh,
            }
            map[name] = rec
            list[#list + 1] = rec
        end
    end
    return map, list
end

local function encode_passwd(list)
    local out = {}
    for _, r in ipairs(list) do
        out[#out + 1] = ("%s:%s:%d:%d:%s:%s:%s"):format(
            r.name, r.pw or "x", r.uid, r.gid, r.gecos or "", r.home or "/", r.shell or "/bin/sh"
        )
    end
    return table.concat(out, "\n") .. "\n"
end

local function parse_shadow(text)
    local map, list = {}, {}
    for line in tostring(text or ""):gmatch("[^\r\n]+") do
        local name, hash, extra = line:match("^([^:]+):([^:]+):?(.*)$")
        if name then
            local rec = { name = name, hash = hash, extra = extra or "" }
            map[name] = rec
            list[#list + 1] = rec
        end
    end
    return map, list
end

local function encode_shadow(list)
    local out = {}
    for _, r in ipairs(list) do
        out[#out + 1] = ("%s:%s:%s"):format(r.name, r.hash, r.extra or "0")
    end
    return table.concat(out, "\n") .. "\n"
end

local function parse_group(text)
    local map, list = {}, {}
    for line in tostring(text or ""):gmatch("[^\r\n]+") do
        local name, pw, gid, members = line:match("^([^:]+):([^:]*):(%d+):?(.*)$")
        if name then
            local mem_set, mem_list = {}, {}
            for m in tostring(members or ""):gmatch("[^,]+") do
                mem_set[m] = true
                mem_list[#mem_list + 1] = m
            end
            local rec = { name = name, pw = pw, gid = tonumber(gid), members = mem_set, member_list = mem_list }
            map[name] = rec
            list[#list + 1] = rec
        end
    end
    return map, list
end

local function encode_group(list)
    local out = {}
    for _, r in ipairs(list) do
        out[#out + 1] = ("%s:%s:%d:%s"):format(
            r.name, r.pw or "x", r.gid, table.concat(r.member_list or {}, ",")
        )
    end
    return table.concat(out, "\n") .. "\n"
end

-- Seed /etc/passwd, /etc/shadow (0600), and /etc/group if missing.
function users.ensure_defaults(vfs, root_cred)
    if vfs.stat(root_cred, "/etc/passwd") and vfs.stat(root_cred, "/etc/shadow") then
        return true
    end

    local passwd_data = table.concat({
        "root:x:0:0:root:/root:/bin/sh",
        "earth:x:1000:1000:Earth:/home/earth:/bin/sh",
    }, "\n") .. "\n"

    local shadow_data = table.concat({
        "root:" .. sha256.hash_password("root") .. ":0",
        "earth:" .. sha256.hash_password("earth") .. ":0",
    }, "\n") .. "\n"

    local group_data = table.concat({
        "root:x:0:root",
        "wheel:x:10:root,earth",
        "earth:x:1000:earth",
    }, "\n") .. "\n"

    vfs.write_file(root_cred, "/etc/passwd", passwd_data, { mode = 420 }) -- 0644
    vfs.write_file(root_cred, "/etc/shadow", shadow_data, { mode = 384 }) -- 0600 root only!
    vfs.write_file(root_cred, "/etc/group", group_data, { mode = 420 })   -- 0644
    vfs.chown(root_cred, "/home/earth", 1000, 1000)
    dmesg.info("auth", "Initialized /etc/passwd, /etc/shadow (0600), /etc/group")
    return true
end

function users.get_user(vfs, root_cred, username)
    local raw_pw = vfs.read_file(root_cred, "/etc/passwd")
    if not raw_pw then return nil, errno.ENOENT end
    local map = parse_passwd(raw_pw)
    return map[username]
end

function users.get_groups_for(vfs, root_cred, username)
    local raw_gr = vfs.read_file(root_cred, "/etc/group")
    if not raw_gr then return {} end
    local _, list = parse_group(raw_gr)
    local gids, names = {}, {}
    for _, g in ipairs(list) do
        if g.members[username] then
            gids[#gids + 1] = g.gid
            names[g.name] = true
        end
    end
    return gids, names
end

function users.authenticate(vfs, root_cred, username, password)
    local u = users.get_user(vfs, root_cred, username)
    if not u then
        dmesg.sec("auth", "Login failed: unknown user " .. tostring(username))
        return nil, errno.EACCES, "authentication failed"
    end
    local raw_sh = vfs.read_file(root_cred, "/etc/shadow")
    if not raw_sh then return nil, errno.EIO, "missing /etc/shadow" end
    local sh_map = parse_shadow(raw_sh)
    local sh = sh_map[username]
    if not sh or not sha256.verify_password(password, sh.hash) then
        dmesg.sec("auth", "Login failed: bad password for " .. tostring(username))
        return nil, errno.EACCES, "authentication failed"
    end
    local gids, gnames = users.get_groups_for(vfs, root_cred, username)
    return u, gids, gnames
end

function users.set_password(vfs, root_cred, username, new_password)
    local raw_sh, ec, em = vfs.read_file(root_cred, "/etc/shadow")
    if not raw_sh then return nil, ec, em end
    local sh_map, sh_list = parse_shadow(raw_sh)
    local rec = sh_map[username]
    if not rec then return nil, errno.ENOENT, "no such user" end
    rec.hash = sha256.hash_password(new_password)
    local ok, wec, wem = vfs.write_file(root_cred, "/etc/shadow", encode_shadow(sh_list), { mode = 384 })
    if not ok then return nil, wec, wem end
    dmesg.sec("auth", "Password updated for " .. username)
    return true
end

function users.useradd(vfs, root_cred, username, password, opts)
    opts = opts or {}
    if type(username) ~= "string" or not username:match("^[%a_][%w_%-]*$") then
        return nil, errno.EINVAL, "invalid username"
    end
    local raw_pw = vfs.read_file(root_cred, "/etc/passwd") or ""
    local pw_map, pw_list = parse_passwd(raw_pw)
    if pw_map[username] then
        return nil, errno.EEXIST, "user already exists"
    end

    local next_uid = 1000
    for _, u in ipairs(pw_list) do
        if u.uid >= next_uid then next_uid = u.uid + 1 end
    end
    local uid = opts.uid or next_uid
    local gid = opts.gid or uid
    local home = opts.home or ("/home/" .. username)

    pw_list[#pw_list + 1] = {
        name = username,
        pw = "x",
        uid = uid,
        gid = gid,
        gecos = username,
        home = home,
        shell = "/bin/sh",
    }
    vfs.write_file(root_cred, "/etc/passwd", encode_passwd(pw_list), { mode = 420 })

    local raw_sh = vfs.read_file(root_cred, "/etc/shadow") or ""
    local _, sh_list = parse_shadow(raw_sh)
    sh_list[#sh_list + 1] = {
        name = username,
        hash = sha256.hash_password(password or ""),
        extra = "0",
    }
    vfs.write_file(root_cred, "/etc/shadow", encode_shadow(sh_list), { mode = 384 })

    local raw_gr = vfs.read_file(root_cred, "/etc/group") or ""
    local _, gr_list = parse_group(raw_gr)
    gr_list[#gr_list + 1] = {
        name = username,
        pw = "x",
        gid = gid,
        member_list = { username },
    }
    vfs.write_file(root_cred, "/etc/group", encode_group(gr_list), { mode = 420 })

    vfs.mkdir(root_cred, home, 493)
    vfs.chown(root_cred, home, uid, gid)
    dmesg.sec("auth", ("Created user %s (uid=%d, gid=%d)"):format(username, uid, gid))
    return true
end

return users
