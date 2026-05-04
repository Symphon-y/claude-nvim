-- Pure-Lua SHA-1, used only for the WebSocket Sec-WebSocket-Accept handshake.
-- Runs once per client connect; performance is irrelevant.
local bit = require('bit')
local band, bor, bxor, bnot = bit.band, bit.bor, bit.bxor, bit.bnot
local rshift, rol = bit.rshift, bit.rol

local M = {}

local function u32_to_bytes(n)
  return string.char(
    band(rshift(n, 24), 0xff),
    band(rshift(n, 16), 0xff),
    band(rshift(n, 8), 0xff),
    band(n, 0xff)
  )
end

local function bytes_to_u32(s, i)
  local b1, b2, b3, b4 = s:byte(i, i + 3)
  return b1 * 0x1000000 + b2 * 0x10000 + b3 * 0x100 + b4
end

function M.sha1(msg)
  local bit_len = #msg * 8
  msg = msg .. '\x80'
  while #msg % 64 ~= 56 do msg = msg .. '\x00' end
  msg = msg .. '\x00\x00\x00\x00' .. u32_to_bytes(bit_len)

  local h0, h1, h2, h3, h4 = 0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0

  for chunk_start = 1, #msg, 64 do
    local w = {}
    for j = 0, 15 do
      w[j] = bytes_to_u32(msg, chunk_start + j * 4)
    end
    for j = 16, 79 do
      w[j] = rol(bxor(w[j-3], w[j-8], w[j-14], w[j-16]), 1)
    end

    local a, b, c, d, e = h0, h1, h2, h3, h4
    for j = 0, 79 do
      local f, k
      if j < 20 then
        f = bor(band(b, c), band(bnot(b), d))
        k = 0x5A827999
      elseif j < 40 then
        f = bxor(b, c, d)
        k = 0x6ED9EBA1
      elseif j < 60 then
        f = bor(band(b, c), band(b, d), band(c, d))
        k = 0x8F1BBCDC
      else
        f = bxor(b, c, d)
        k = 0xCA62C1D6
      end
      local temp = (rol(a, 5) + f + e + k + w[j]) % 0x100000000
      e = d
      d = c
      c = rol(b, 30)
      b = a
      a = temp
    end

    h0 = (h0 + a) % 0x100000000
    h1 = (h1 + b) % 0x100000000
    h2 = (h2 + c) % 0x100000000
    h3 = (h3 + d) % 0x100000000
    h4 = (h4 + e) % 0x100000000
  end

  return u32_to_bytes(h0) .. u32_to_bytes(h1) .. u32_to_bytes(h2) .. u32_to_bytes(h3) .. u32_to_bytes(h4)
end

return M
