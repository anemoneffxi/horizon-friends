-- Tests for fl_http.lua with plain LuaSocket + LuaSec under LuaJIT.
-- Run: luajit tests/test_http.lua <https_port> <http_port>
package.path = arg[0]:gsub('[^/]+$', '') .. '../addon/friends/?.lua;' .. package.path;

local http = require('fl_http');
local socket = require('socket');
local HTTPS, PLAIN = tonumber(arg[1]), tonumber(arg[2]);
local CA = arg[0]:gsub('[^/]+$', '') .. 'tls/ca.pem';
local passed, failed = 0, 0;

local function check(name, cond, detail)
    if (cond) then
        passed = passed + 1;
        print('ok   ' .. name);
    else
        failed = failed + 1;
        print('FAIL ' .. name .. (detail and (' :: ' .. tostring(detail)) or ''));
    end
end

-- Drive a request like the game would: one step per "frame", tracking the slowest step.
local function drive(opts)
    local req = http.new(opts);
    local worst, steps = 0, 0;
    while (true) do
        local t0 = socket.gettime();
        local done = req:step();
        worst = math.max(worst, socket.gettime() - t0);
        steps = steps + 1;
        if (done) then break; end
        socket.sleep(0.005);
    end
    return req, worst, steps;
end

-- No real DNS requests: a failed lookup is shared briefly, then retried.
do
    local lookup, clock = socket.dns.toip, socket.gettime;
    local calls, when = 0, 100;
    socket.gettime = function () return when; end
    socket.dns.toip = function () calls = calls + 1; return nil, 'unavailable'; end
    local opts = { url = 'http://offline.test/', cached_dns_only = true };
    local req = http.new(opts);
    check('shutdown avoids uncached DNS', req:step() and not req.ok and calls == 0);
    opts.cached_dns_only = false;
    http.new(opts):step();
    http.new(opts):step();
    check('failed DNS cached briefly', calls == 1);
    when = when + 16;
    http.new(opts):step();
    check('failed DNS retried', calls == 2);
    socket.dns.toip, socket.gettime = lookup, clock;
end

-- Pure parsing helpers.
check('parse_url https default port', http.parse_url('https://a.b.dev/v1/sync').port == 443);
check('parse_url explicit port + path', (function ()
    local u = http.parse_url('http://127.0.0.1:8787/v1/x');
    return u.host == '127.0.0.1' and u.port == 8787 and u.path == '/v1/x';
end)());
check('parse_url root path', http.parse_url('https://x.dev').path == '/');
check('parse_url rejects junk', http.parse_url('ftp://x') == nil);
check('dechunk', http.dechunk('4\r\nWiki\r\n6\r\npedia \r\nE\r\nin \r\n\r\nchunks.\r\n0\r\n\r\n') == 'Wikipedia in \r\n\r\nchunks.');
check('dechunk incomplete', http.dechunk('4\r\nWi') == nil);
check('host_matches exact', http.host_matches('relay.test', 'RELAY.test'));
check('host_matches wildcard one label', http.host_matches('*.wild.test', 'a.wild.test'));
check('host_matches wildcard not two labels', not http.host_matches('*.wild.test', 'b.c.wild.test'));
check('host_matches wildcard not bare', not http.host_matches('*.wild.test', 'wild.test'));
local st, hd, bd = http.parse_response('HTTP/1.1 429 Too Many\r\nContent-Length: 2\r\nX-A: b\r\n\r\n{}extra');
check('parse_response status/headers/body', st == 429 and hd['x-a'] == 'b' and bd == '{}');

-- Plain HTTP.
local req, worst = drive({ url = ('http://127.0.0.1:%d/json'):format(PLAIN), timeout = 5 });
check('http GET content-length', req.ok and req.status == 200 and req.body:find('"items"') ~= nil, req.err);
check('http steps never block', worst < 0.05, worst);

req = drive({ url = ('http://127.0.0.1:%d/echo'):format(PLAIN), method = 'POST', body = '{"hi":"there"}', timeout = 5, user_agent = 'friends-test/1' });
check('http POST echo', req.ok and req.body:find('"hi": "there"') ~= nil and req.body:find('friends%-test/1') ~= nil, req.err or req.body);

req = drive({ url = ('http://127.0.0.1:%d/chunked'):format(PLAIN), timeout = 5 });
check('http chunked body', req.ok and req.body:find('"chunked": true') ~= nil, req.err);

-- HTTPS with certificate + hostname verification.
req, worst = drive({ url = ('https://relay.test:%d/json'):format(HTTPS), timeout = 5, cafile = CA });
check('https verified GET', req.ok and req.status == 200 and #req.body > 20000, req.err);
check('https steps never block', worst < 0.05, worst);

-- Context reuse must not bypass trust changes, even when the path stays the same.
do
    local ssl = package.loaded['socket.ssl'] or require('ssl');
    local path = os.tmpname();
    local src = assert(io.open(CA, 'rb'));
    local pem = src:read('*a'); src:close();
    local function replace(contents)
        local f = assert(io.open(path, 'wb'));
        assert(f:write(contents)); assert(f:close());
    end
    local function fetch()
        return drive({ url = ('https://relay.test:%d/json'):format(HTTPS), timeout = 5, cafile = path });
    end
    replace(pem);
    local first, second = fetch(), fetch();
    check('first handshake verifies with a new context', first.ok and not first.reused_tls);
    check('repeat connection reuses verified context when supported',
        second.ok and second.reused_tls == (type(ssl.newcontext) == 'function'));
    check('HTTP timing available', second.peak_ms ~= nil and second.dns_ms ~= nil and second.tls_ms ~= nil);
    replace('not a certificate');
    check('a damaged CA file is rejected even after a good request', not fetch().ok);
    replace(pem);
    check('a repaired CA file works again', fetch().ok);
    os.remove(path);
    check('a removed CA file cannot be bypassed by the cache', not fetch().ok);
end

req = drive({ url = ('https://a.wild.test:%d/chunked'):format(HTTPS), timeout = 5, cafile = CA });
check('https wildcard SAN accepted', req.ok and req.body:find('"chunked": true') ~= nil, req.err);

req = drive({ url = ('https://wrong.test:%d/json'):format(HTTPS), timeout = 5, cafile = CA });
check('https wrong host rejected', not req.ok and tostring(req.err):find('not for wrong.test') ~= nil, req.err);

req = drive({ url = ('https://b.c.wild.test:%d/json'):format(HTTPS), timeout = 5, cafile = CA });
check('https two-label wildcard rejected', not req.ok, req.err);

req = drive({ url = ('https://relay.test:%d/json'):format(HTTPS), timeout = 5, cafile = '/etc/ssl/certs/ca-certificates.crt' });
check('https untrusted CA rejected', not req.ok and tostring(req.err):find('^tls') ~= nil, req.err);

-- No certificate list: refuse to connect at all (never fall back to unchecked TLS).
req = drive({ url = ('https://relay.test:%d/json'):format(HTTPS), timeout = 5 });
check('https without cafile is refused', not req.ok and tostring(req.err):find('cacert') ~= nil, req.err);
req = drive({ url = ('https://wrong.test:%d/json'):format(HTTPS), timeout = 5 });
check('...even for a server that would answer', not req.ok and req.status == nil, req.err);

req = drive({ url = ('https://relay.test:%d/echo'):format(HTTPS), method = 'POST', body = ('{"big":"%s"}'):format(('y'):rep(6000)), timeout = 5, cafile = CA });
check('https POST larger body', req.ok and req.body:find('yyyy') ~= nil, req.err);

-- Failures.
local t0 = socket.gettime();
req, worst = drive({ url = ('http://127.0.0.1:%d/slow'):format(PLAIN), timeout = 1 });
check('timeout fires', not req.ok and req.err == 'timed out' and socket.gettime() - t0 < 2, req.err);
check('waiting on a slow server never blocks', worst < 0.05, worst);

req = drive({ url = 'http://127.0.0.1:9/nothing', timeout = 3 });
check('connection refused reported', not req.ok, req.err);

req = drive({ url = 'https://no-such-host.invalid/x', timeout = 3, cafile = CA });
check('dns failure reported', not req.ok and tostring(req.err):find('^dns') ~= nil, req.err);

local b = http.run_blocking({ url = ('http://127.0.0.1:%d/json'):format(PLAIN), timeout = 5 }, 3);
check('run_blocking', b.ok and b.status == 200, b.err);

print(('\n%d passed, %d failed'):format(passed, failed));
os.exit(failed == 0 and 0 or 1);
