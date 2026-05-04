-- Minimal WebSocket server (RFC 6455) for the Claude Code IDE bridge.
-- Server-side only; expects a single client; text frames carrying JSON.
local M = {}
local uv = vim.uv or vim.loop
local bit = require('bit')
local band, bor, bxor, lshift, rshift = bit.band, bit.bor, bit.bxor, bit.lshift, bit.rshift
local sha1 = require('claude-nvim.ide.sha1')

local WS_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'

-- ---------- HTTP request parsing ----------

local function parse_http_request(buf)
  local header_end = buf:find('\r\n\r\n', 1, true)
  if not header_end then return nil end
  local head = buf:sub(1, header_end - 1)
  local lines = vim.split(head, '\r\n', { plain = true })
  local request_line = lines[1]
  local headers = {}
  for i = 2, #lines do
    local k, v = lines[i]:match('^([^:]+):%s*(.+)$')
    if k then headers[k:lower()] = v end
  end
  return {
    request = request_line,
    headers = headers,
    body_start = header_end + 4,
  }
end

-- ---------- Frame encoding (server → client, no mask) ----------

local function encode_frame(payload, opcode)
  opcode = opcode or 0x1  -- text
  local len = #payload
  local header
  local first_byte = string.char(bor(0x80, opcode))  -- FIN=1
  if len < 126 then
    header = first_byte .. string.char(len)
  elseif len < 0x10000 then
    header = first_byte .. string.char(126) ..
      string.char(band(rshift(len, 8), 0xff), band(len, 0xff))
  else
    -- 64-bit length: assume top 32 bits are zero
    header = first_byte .. string.char(127) ..
      '\x00\x00\x00\x00' ..
      string.char(
        band(rshift(len, 24), 0xff),
        band(rshift(len, 16), 0xff),
        band(rshift(len, 8), 0xff),
        band(len, 0xff)
      )
  end
  return header .. payload
end

-- ---------- Frame decoding (client → server, masked) ----------
-- Returns (frame, consumed_bytes) or (nil, 0) if incomplete.

local function decode_frame(buf)
  if #buf < 2 then return nil, 0 end
  local b1, b2 = buf:byte(1, 2)
  local fin = band(b1, 0x80) ~= 0
  local opcode = band(b1, 0x0f)
  local masked = band(b2, 0x80) ~= 0
  local len = band(b2, 0x7f)
  local pos = 3

  if len == 126 then
    if #buf < pos + 1 then return nil, 0 end
    local l1, l2 = buf:byte(pos, pos + 1)
    len = l1 * 0x100 + l2
    pos = pos + 2
  elseif len == 127 then
    if #buf < pos + 7 then return nil, 0 end
    -- assume top 32 bits zero
    local l5, l6, l7, l8 = buf:byte(pos + 4, pos + 7)
    len = l5 * 0x1000000 + l6 * 0x10000 + l7 * 0x100 + l8
    pos = pos + 8
  end

  local mask
  if masked then
    if #buf < pos + 3 then return nil, 0 end
    mask = { buf:byte(pos, pos + 3) }
    pos = pos + 4
  end

  if #buf < pos + len - 1 then return nil, 0 end
  local payload = buf:sub(pos, pos + len - 1)
  if masked then
    local out = {}
    for i = 1, len do
      out[i] = string.char(bxor(payload:byte(i), mask[((i - 1) % 4) + 1]))
    end
    payload = table.concat(out)
  end

  return { fin = fin, opcode = opcode, payload = payload }, pos + len - 1
end

-- ---------- Base64 encode (server → client accept key) ----------

local function base64(data)
  if vim.base64 and vim.base64.encode then return vim.base64.encode(data) end
  -- Fallback (nvim < 0.10)
  local b64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  return ((data:gsub('.', function(x)
    local r, b = '', x:byte()
    for i = 8, 1, -1 do r = r .. (b % 2^i - b % 2^(i-1) > 0 and '1' or '0') end
    return r
  end) .. '0000'):gsub('%d%d%d?%d?%d?%d?', function(x)
    if #x < 6 then return '' end
    local c = 0
    for i = 1, 6 do c = c + (x:sub(i, i) == '1' and 2^(6-i) or 0) end
    return b64:sub(c + 1, c + 1)
  end) .. ({'', '==', '='})[#data % 3 + 1])
end

local function compute_accept_key(client_key)
  return base64(sha1.sha1(client_key .. WS_GUID))
end

-- ---------- Public API ----------

local function make_client(handle)
  local client = { handle = handle, _closed = false }
  function client.send_text(text)
    if client._closed then return end
    handle:write(encode_frame(text, 0x1))
  end
  function client.send_close()
    if client._closed then return end
    client._closed = true
    pcall(function() handle:write(encode_frame('', 0x8)) end)
    pcall(function() handle:close() end)
  end
  return client
end

--- Start a WebSocket server on a random localhost port.
-- @param opts table { auth_token, on_connect(client), on_message(client, text), on_disconnect(client) }
-- @return table { port, stop() }
function M.start(opts)
  assert(opts and opts.auth_token, 'auth_token required')
  local server = uv.new_tcp()
  server:bind('127.0.0.1', 0)
  local port = server:getsockname().port

  server:listen(1, function(err)
    if err then return end
    local handle = uv.new_tcp()
    server:accept(handle)

    local buf = ''
    local client
    local upgraded = false

    handle:read_start(function(read_err, chunk)
      if read_err or not chunk then
        if client and not client._closed then
          client._closed = true
          if opts.on_disconnect then vim.schedule(function() opts.on_disconnect(client) end) end
        end
        pcall(function() handle:close() end)
        return
      end
      buf = buf .. chunk

      if not upgraded then
        local req = parse_http_request(buf)
        if not req then return end

        local hdrs = req.headers
        local got_token = hdrs['x-claude-code-ide-authorization']
        if got_token ~= opts.auth_token then
          handle:write('HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n\r\n')
          handle:close()
          return
        end

        local key = hdrs['sec-websocket-key']
        if not key then
          handle:write('HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n')
          handle:close()
          return
        end

        local accept = compute_accept_key(key)
        local response = table.concat({
          'HTTP/1.1 101 Switching Protocols',
          'Upgrade: websocket',
          'Connection: Upgrade',
          'Sec-WebSocket-Accept: ' .. accept,
          '', '',
        }, '\r\n')
        handle:write(response)

        upgraded = true
        buf = buf:sub(req.body_start)
        client = make_client(handle)
        if opts.on_connect then vim.schedule(function() opts.on_connect(client) end) end
      end

      while upgraded and #buf > 0 do
        local frame, consumed = decode_frame(buf)
        if not frame then break end
        buf = buf:sub(consumed + 1)
        if frame.opcode == 0x1 or frame.opcode == 0x2 then
          if opts.on_message then
            local payload = frame.payload
            vim.schedule(function() opts.on_message(client, payload) end)
          end
        elseif frame.opcode == 0x8 then
          client.send_close()
          if opts.on_disconnect then vim.schedule(function() opts.on_disconnect(client) end) end
        elseif frame.opcode == 0x9 then
          handle:write(encode_frame(frame.payload, 0xA))
        end
      end
    end)
  end)

  return {
    port = port,
    stop = function()
      pcall(function() server:close() end)
    end,
  }
end

return M
