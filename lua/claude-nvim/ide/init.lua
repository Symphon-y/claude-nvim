local M = {}
local lockfile = require('claude-nvim.ide.lockfile')
local server = require('claude-nvim.ide.server')
local protocol = require('claude-nvim.ide.protocol')
local selection = require('claude-nvim.ide.selection')

local function uuid_v4()
  math.randomseed(os.time() + (vim.uv or vim.loop).hrtime() % 1e9)
  local template = 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'
  return (template:gsub('[xy]', function(c)
    local v = (c == 'x') and math.random(0, 0xf) or math.random(8, 0xb)
    return string.format('%x', v)
  end))
end

function M.start()
  local auth_token = uuid_v4()
  local s = server.start({
    auth_token = auth_token,
    on_connect = function(client)
      M._client = client
      selection.attach(client)
      vim.notify('claude-nvim: CLI connected', vim.log.levels.INFO)
    end,
    on_disconnect = function()
      M._client = nil
      selection.detach()
    end,
    on_message = function(client, payload)
      protocol.dispatch(client, payload)
    end,
  })
  M._server = s

  local lock_path = lockfile.write(s.port, auth_token)
  M._lock_path = lock_path

  return {
    port = s.port,
    auth_token = auth_token,
    lock_path = lock_path,
  }
end

function M.stop()
  if M._client then pcall(M._client.send_close); M._client = nil end
  selection.detach()
  if M._lock_path then lockfile.remove(M._lock_path); M._lock_path = nil end
  if M._server then M._server.stop(); M._server = nil end
end

function M.is_connected()
  return M._client ~= nil
end

function M.client()
  return M._client
end

return M
