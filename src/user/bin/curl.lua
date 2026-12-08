local args = { ... }
local function out(s) sys.call("fd_write", 1, tostring(s or "")) end
local function outln(s) sys.call("fd_write", 1, tostring(s or "") .. "\n") end
local function errln(s) sys.call("fd_write", 2, tostring(s or "") .. "\n") end

local method = nil
local headers = {}
local body = nil
local out_file = nil
local remote_name = false
local include_hdrs = false
local head_only = false
local silent = false
local fail_http = false
local verbose = false
local url = nil

local i = 1
while i <= #args do
    local a = args[i]
    if a == "-h" or a == "--help" then
        outln("usage: curl [options] <url>")
        outln("  -X, --request <METHOD>   HTTP method (GET, POST, HEAD, ...)")
        outln("  -H, --header <H: V>      Add request header")
        outln("  -d, --data <DATA>        Send POST body data")
        outln("  -o, --output <FILE>      Write body to file")
        outln("  -O, --remote-name        Write output to filename of URL")
        outln("  -i, --include            Include response headers in output")
        outln("  -I, --head               Show response headers only (HEAD)")
        outln("  -f, --fail               Fail silently on HTTP errors (>= 400)")
        outln("  -s, --silent             Silent mode")
        outln("  -v, --verbose            Verbose request/response details")
        return 0
    elseif (a == "-X" or a == "--request") and args[i + 1] then
        method = args[i + 1]:upper()
        i = i + 2
    elseif (a == "-H" or a == "--header") and args[i + 1] then
        local k, v = args[i + 1]:match("^%s*([^:]+):%s*(.*)$")
        if k then headers[k] = v end
        i = i + 2
    elseif (a == "-d" or a == "--data") and args[i + 1] then
        body = args[i + 1]
        if not method then method = "POST" end
        i = i + 2
    elseif (a == "-o" or a == "--output") and args[i + 1] then
        out_file = args[i + 1]
        i = i + 2
    elseif a == "-O" or a == "--remote-name" then
        remote_name = true
        i = i + 1
    elseif a == "-i" or a == "--include" then
        include_hdrs = true
        i = i + 1
    elseif a == "-I" or a == "--head" then
        head_only = true
        if not method then method = "HEAD" end
        i = i + 1
    elseif a == "-s" or a == "--silent" then
        silent = true
        i = i + 1
    elseif a == "-f" or a == "--fail" then
        fail_http = true
        i = i + 1
    elseif a == "-v" or a == "--verbose" then
        verbose = true
        i = i + 1
    elseif a:sub(1, 1) == "-" and #a > 1 then
        for j = 2, #a do
            local f = a:sub(j, j)
            if f == "i" then include_hdrs = true
            elseif f == "I" then head_only = true; if not method then method = "HEAD" end
            elseif f == "O" then remote_name = true
            elseif f == "s" then silent = true
            elseif f == "f" then fail_http = true
            elseif f == "v" then verbose = true
            end
        end
        i = i + 1
    else
        url = a
        i = i + 1
    end
end

if not url then
    errln("curl: try 'curl --help' for more information")
    return 1
end

method = method or "GET"
if verbose then
    errln(("> %s %s"):format(method, url))
    for k, v in pairs(headers) do errln(("> %s: %s"):format(k, v)) end
end

local res, ec, em = sys.call("net_http_request", {
    url = url,
    method = method,
    headers = next(headers) and headers or nil,
    body = body,
})
if not res then
    if not silent then errln("curl: " .. tostring(em or ec)) end
    return 1
end

if verbose then
    errln(("< HTTP/1.1 %s"):format(tostring(res.status or 200)))
    for k, v in pairs(res.headers or {}) do errln(("< %s: %s"):format(k, tostring(v))) end
end

if fail_http and (tonumber(res.status) or 200) >= 400 then
    if not silent then errln(("curl: (22) The requested URL returned error: %s"):format(tostring(res.status))) end
    return 22
end

if include_hdrs or head_only then
    outln(("HTTP/1.1 %s"):format(tostring(res.status or 200)))
    for k, v in pairs(res.headers or {}) do
        outln(("%s: %s"):format(k, tostring(v)))
    end
    outln("")
end

if not head_only then
    if remote_name and not out_file then
        local fname = url:match("^https?://[^/]+.*/([^/?#]+)") or "index.html"
        out_file = fname
    end
    if out_file then
        local ok, wec, wem = sys.call("vfs_write_file", out_file, res.body or "", { mode = 420 })
        if not ok then
            if not silent then errln("curl: write failed: " .. tostring(wem or wec)) end
            return 1
        end
    else
        out(res.body or "")
    end
end
return 0
