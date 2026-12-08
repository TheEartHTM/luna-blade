local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local me = sys.call("auth_whoami")
if not me then return 1 end
outln(("uid=%d(%s) gid=%d groups=%s"):format(
    me.uid, me.user, me.gid, table.concat(me.groups or {}, ",")
))
return 0
