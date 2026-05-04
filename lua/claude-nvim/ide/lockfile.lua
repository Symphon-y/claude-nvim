local M = {}
local uv = vim.uv or vim.loop
local config = require('claude-nvim.config')

local function lock_dir()
  return vim.fn.expand('~/.claude/ide')
end

function M.write(port, auth_token)
  vim.fn.mkdir(lock_dir(), 'p')
  local path = lock_dir() .. '/' .. tostring(port) .. '.lock'
  local payload = {
    pid = uv.os_getpid(),
    workspaceFolders = { vim.fn.getcwd() },
    ideName = config.values.ide_name,
    transport = 'ws',
    authToken = auth_token,
  }
  local f, err = io.open(path, 'w')
  if not f then error('claude-nvim: cannot write lockfile ' .. path .. ': ' .. tostring(err)) end
  f:write(vim.json.encode(payload))
  f:close()
  return path
end

function M.remove(path)
  pcall(os.remove, path)
end

return M
