--[[
* friends - a small non-blocking HTTP/HTTPS client.
*
* The game calls our code once per frame, so nothing here may wait on the
* network. A request is a little state machine: connect -> TLS handshake ->
* send -> receive. Each call to req:step() moves it forward as far as it can
* and returns true when finished. Uncached DNS and local certificate setup
* still use frame time. Reuse the parsed trust store when possible.
*
* Uses the LuaSocket + LuaSec copies that ship with Ashita v4 (socket, socket.ssl).
* Works outside the game too (plain LuaSocket/LuaSec), which is how it's tested.
--]]

local socket = require('socket');

local ssl = nil;
do
    local ok, mod = pcall(require, 'socket.ssl'); -- Ashita's layout
    if (not ok) then ok, mod = pcall(require, 'ssl'); end -- standard LuaSec layout
    if (ok) then ssl = mod; end
end

local http = {};
http.has_tls = (ssl ~= nil);

local MAX_RESPONSE = 1024 * 1024;
local dns_cache = {};

local function now()
    return socket.gettime();
end

-- Passing a params table to LuaSec rebuilds the full CA store inside the
-- render callback. Keep one context, never a connection or peer certificate.
-- Check the bundle contents so a replaced/deleted file takes effect immediately.
local cached_tls;
local function client_context(host, port, path)
    local params = {
        mode = 'client', protocol = 'any',
        options = { 'all', 'no_sslv2', 'no_sslv3', 'no_tlsv1' },
        verify = { 'peer', 'fail_if_no_peer_cert' }, cafile = path,
    };
    if (type(ssl.newcontext) ~= 'function') then return params; end
    local file, err = io.open(path, 'rb');
    if (not file) then cached_tls = nil; return nil, err or 'cannot open CA bundle'; end
    local pem = file:read('*a');
    file:close();
    if (not pem or #pem == 0) then cached_tls = nil; return nil, 'empty or unreadable CA bundle'; end
    local c = cached_tls;
    if (c and c.host == host and c.port == port and c.path == path and c.pem == pem) then
        return c.context, nil, true;
    end
    cached_tls = nil;
    local context, why = ssl.newcontext(params);
    if (not context) then return nil, why; end
    cached_tls = { host = host, port = port, path = path, pem = pem, context = context };
    return context;
end

function http.parse_url(url)
    if (type(url) ~= 'string') then return nil, 'bad url'; end
    local scheme, rest = url:match('^(https?)://(.+)$');
    if (scheme == nil) then return nil, 'bad url'; end
    local hostport, path = rest:match('^([^/]+)(/.*)$');
    if (hostport == nil) then hostport, path = rest, '/'; end
    local host, port = hostport:match('^([^:]+):(%d+)$');
    if (host == nil) then
        host = hostport;
        port = (scheme == 'https') and 443 or 80;
    end
    return { scheme = scheme, host = host:lower(), port = tonumber(port), path = path };
end

-- DNS lookups block, so cache them for 10 minutes (they take a few ms).
local function resolve(host, cached_only)
    if (host:match('^%d+%.%d+%.%d+%.%d+$')) then return host; end
    local hit = dns_cache[host];
    if (hit ~= nil and now() - hit.t < (hit.ip and 600 or 15)) then return hit.ip, hit.err; end
    -- Unload must not wait for the system resolver. Also coalesce failed
    -- lookups from sync and verification requests during an outage.
    if (cached_only) then return nil, 'dns: no fresh cached address'; end
    local ip, err = socket.dns.toip(host);
    if (ip == nil) then
        local message = 'dns: ' .. tostring(err);
        dns_cache[host] = { err = message, t = now() };
        return nil, message;
    end
    dns_cache[host] = { ip = ip, t = now() };
    return ip;
end

function http.dechunk(s)
    local out, pos = {}, 1;
    while (true) do
        local line_end = s:find('\r\n', pos, true);
        if (line_end == nil) then return nil, 'incomplete chunk'; end
        local size = tonumber(s:sub(pos, line_end - 1):match('^%s*(%x+)') or '', 16);
        if (size == nil) then return nil, 'bad chunk size'; end
        if (size == 0) then return table.concat(out); end
        local first = line_end + 2;
        local last = first + size - 1;
        if (#s < last + 2) then return nil, 'incomplete chunk'; end
        table.insert(out, s:sub(first, last));
        pos = last + 3;
    end
end

-- Returns status, headers, body  or  nil, nil, nil, err
function http.parse_response(raw)
    local head_end = raw:find('\r\n\r\n', 1, true);
    if (head_end == nil) then return nil, nil, nil, 'incomplete headers'; end
    local head = raw:sub(1, head_end - 1);
    local body = raw:sub(head_end + 4);
    local status = tonumber(head:match('^HTTP/%d%.?%d? (%d%d%d)') or '');
    if (status == nil) then return nil, nil, nil, 'bad status line'; end
    local headers = {};
    for line in (head .. '\r\n'):gmatch('([^\r\n]*)\r\n') do
        local k, v = line:match('^([^:]+):%s*(.-)%s*$');
        if (k ~= nil) then headers[k:lower()] = v; end
    end
    if ((headers['transfer-encoding'] or ''):lower():find('chunked', 1, true)) then
        local decoded, err = http.dechunk(body);
        if (decoded == nil) then return nil, nil, nil, err; end
        body = decoded;
    elseif (headers['content-length'] ~= nil) then
        local n = tonumber(headers['content-length']);
        if (n == nil or #body < n) then return nil, nil, nil, 'truncated body'; end
        body = body:sub(1, n);
    end
    return status, headers, body;
end

-- "*.example.com" matches "a.example.com" (one label only), exact names match exactly.
function http.host_matches(pattern, host)
    if (type(pattern) ~= 'string') then return false; end
    pattern, host = pattern:lower(), host:lower();
    if (pattern == host) then return true; end
    local suffix = pattern:match('^%*%.(.+)$');
    if (suffix == nil) then return false; end
    local first, rest = host:match('^([^%.]+)%.(.+)$');
    return first ~= nil and rest == suffix;
end

-- Checks the server certificate's names (subjectAltName, then CN) against the host.
function http.cert_matches_host(conn, host)
    local ok, cert = pcall(function () return conn:getpeercertificate(); end);
    if (not ok or cert == nil) then return false; end
    local names = {};
    local okx, exts = pcall(function () return cert:extensions(); end);
    if (okx and type(exts) == 'table') then
        for _, ext in pairs(exts) do
            if (type(ext) == 'table' and type(ext.dNSName) == 'table') then
                for _, n in ipairs(ext.dNSName) do table.insert(names, n); end
            end
        end
    end
    if (#names == 0) then
        local oks, subject = pcall(function () return cert:subject(); end);
        if (oks and type(subject) == 'table') then
            for _, e in ipairs(subject) do
                if (e.name == 'commonName' or e.oid == '2.5.4.3') then table.insert(names, e.value); end
            end
        end
    end
    for _, n in ipairs(names) do
        if (http.host_matches(n, host)) then return true; end
    end
    return false;
end

local Request = {};
Request.__index = Request;

--[[
* opts: url, method, body, headers (table), timeout (seconds), cafile (the
*       certificates to trust; required for https), user_agent
--]]
function http.new(opts)
    local self = setmetatable({ opts = opts, state = 'start', buf = {}, received = 0, sent = 0 }, Request);
    self.deadline = now() + (opts.timeout or 15);
    local u, err = http.parse_url(opts.url);
    if (u == nil) then self:fail(err); return self; end
    if (u.scheme == 'https' and ssl == nil) then self:fail('https is not available (LuaSec missing)'); return self; end
    -- Without a certificate list there's no way to tell the real server from an impostor,
    -- so don't connect at all rather than connect unchecked.
    if (u.scheme == 'https' and opts.cafile == nil) then self:fail('tls: no certificate list (cacert.pem) to check the server with'); return self; end
    self.u = u;

    local body = opts.body or '';
    local method = opts.method or 'GET';
    local default_port = (u.scheme == 'https') and 443 or 80;
    local lines = {
        ('%s %s HTTP/1.1'):format(method, u.path),
        'Host: ' .. u.host .. ((u.port ~= default_port) and (':' .. u.port) or ''),
        'User-Agent: ' .. (opts.user_agent or 'ashita-friends'),
        'Accept: application/json',
        'Connection: close',
    };
    if (#body > 0 or method == 'POST') then
        table.insert(lines, 'Content-Type: application/json');
        table.insert(lines, 'Content-Length: ' .. #body);
    end
    for k, v in pairs(opts.headers or {}) do
        table.insert(lines, k .. ': ' .. v);
    end
    self.payload = table.concat(lines, '\r\n') .. '\r\n\r\n' .. body;
    return self;
end

function Request:close()
    if (self.conn ~= nil) then pcall(function () self.conn:close(); end); end
    if (self.sock ~= nil and self.sock ~= self.conn) then pcall(function () self.sock:close(); end); end
    self.conn, self.sock = nil, nil;
end

function Request:fail(err)
    self.done, self.ok, self.err = true, false, err;
    self:close();
end

function Request:cancel()
    if (not self.done) then self:fail('cancelled'); end
end

-- True once the buffered bytes hold a full response (server may keep the socket open).
function Request:complete()
    local raw = table.concat(self.buf);
    local head_end = raw:find('\r\n\r\n', 1, true);
    if (head_end == nil) then return false; end
    local head = '\n' .. raw:sub(1, head_end - 1):lower();
    local body = raw:sub(head_end + 4);
    local cl = tonumber(head:match('\ncontent%-length:%s*(%d+)') or '');
    if (cl ~= nil) then return #body >= cl; end
    if (head:find('\ntransfer%-encoding:[^\n]*chunked')) then return http.dechunk(body) ~= nil; end
    return false;
end

function Request:finish()
    local status, headers, body, err = http.parse_response(table.concat(self.buf));
    if (status == nil) then return self:fail(err); end
    self.done, self.ok, self.status, self.headers, self.body = true, true, status, headers, body;
    self:close();
end

local function waiting(err)
    return err == 'timeout' or err == 'wantread' or err == 'wantwrite';
end

function Request:advance()
    for _ = 1, 8 do
        local st = self.state;
        if (st == 'start') then
            local start = now();
            local ip, err = resolve(self.u.host, self.opts.cached_dns_only);
            self.dns_ms = (now() - start) * 1000;
            if (ip == nil) then return self:fail(err); end
            self.sock = socket.tcp();
            self.sock:settimeout(0);
            local res, cerr = self.sock:connect(ip, self.u.port);
            if (res == 1) then
                self.state = 'connected';
            elseif (cerr == 'timeout' or cerr == 'Operation already in progress') then
                self.state = 'connecting';
            else
                return self:fail('connect: ' .. tostring(cerr));
            end
        elseif (st == 'connecting') then
            local _, writable = socket.select(nil, { self.sock }, 0);
            if (writable == nil or #writable == 0) then return; end
            if (self.sock:getpeername() == nil) then return self:fail('connect: refused'); end
            self.state = 'connected';
        elseif (st == 'connected') then
            if (self.u.scheme == 'https') then
                local start = now();
                local context, why, reused = client_context(self.u.host, self.u.port, self.opts.cafile);
                if (not context) then return self:fail('tls: ' .. tostring(why)); end
                local conn, werr = ssl.wrap(self.sock, context);
                self.tls_ms, self.reused_tls = (now() - start) * 1000, reused == true;
                if (conn == nil) then return self:fail('tls: ' .. tostring(werr)); end
                self.conn = conn;
                pcall(function () conn:sni(self.u.host); end);
                conn:settimeout(0);
                self.state = 'handshake';
            else
                self.conn = self.sock;
                self.state = 'send';
            end
        elseif (st == 'handshake') then
            local ok, herr = self.conn:dohandshake();
            if (ok) then
                if (not http.cert_matches_host(self.conn, self.u.host)) then
                    return self:fail('tls: certificate is not for ' .. self.u.host);
                end
                self.state = 'send';
            elseif (waiting(herr)) then
                return;
            else
                return self:fail('tls: ' .. tostring(herr));
            end
        elseif (st == 'send') then
            local last, serr, partial = self.conn:send(self.payload, self.sent + 1);
            if (last ~= nil) then
                self.sent = last;
            else
                if (partial ~= nil and partial > self.sent) then self.sent = partial; end
                if (not waiting(serr)) then return self:fail('send: ' .. tostring(serr)); end
            end
            if (self.sent < #self.payload) then return; end
            self.state = 'recv';
        elseif (st == 'recv') then
            while (true) do
                local chunk, rerr, partial = self.conn:receive(8192);
                local data = chunk or partial;
                if (data ~= nil and #data > 0) then
                    table.insert(self.buf, data);
                    self.received = self.received + #data;
                    if (self.received > MAX_RESPONSE) then return self:fail('response too large'); end
                end
                if (chunk == nil) then
                    if (waiting(rerr)) then
                        if (self:complete()) then return self:finish(); end
                        return;
                    end
                    -- Peer closed. Some servers skip the TLS close_notify, which newer
                    -- OpenSSL reports as "unexpected eof"; that's fine once we have the
                    -- whole response (finish() still rejects a truncated body).
                    local e = tostring(rerr);
                    if (e == 'closed' or e:find('eof') or self:complete()) then return self:finish(); end
                    return self:fail('recv: ' .. e);
                end
            end
        else
            return;
        end
    end
end

-- Moves the request forward without blocking. Returns true when finished.
function Request:step()
    if (self.done) then return true; end
    if (now() > self.deadline) then
        self:fail('timed out');
        return true;
    end
    local start = now();
    local ok, err = pcall(self.advance, self);
    self.peak_ms = math.max(self.peak_ms or 0, (now() - start) * 1000);
    if (not ok) then self:fail(tostring(err)); end
    return self.done == true;
end

-- For shutdown only (e.g. "I'm going offline" on unload): runs a request to completion.
function http.run_blocking(opts, max_seconds)
    local req = http.new(opts);
    local stop = now() + (max_seconds or 3);
    while (not req:step()) do
        if (now() > stop) then
            req:fail('timed out');
            break;
        end
        socket.sleep(0.01);
    end
    return req;
end

return http;
