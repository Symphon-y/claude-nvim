-- File logger for protocol traffic + diagnostics. Always on (small overhead);
-- view with :ClaudeLog.
local M = {}

local function path()
  local cache = vim.fn.stdpath('cache') .. '/claude-nvim'
  vim.fn.mkdir(cache, 'p')
  return cache .. '/claude-nvim.log'
end

local function write(level, msg)
  local f = io.open(path(), 'a')
  if not f then return end
  f:write(string.format('[%s] [%s] %s\n', os.date('%Y-%m-%d %H:%M:%S'), level, msg))
  f:close()
end

function M.debug(msg) write('DEBUG', msg) end
function M.info(msg)  write('INFO',  msg) end
function M.warn(msg)  write('WARN',  msg) end
function M.error(msg) write('ERROR', msg) end

function M.path() return path() end

function M.clear()
  local f = io.open(path(), 'w')
  if f then f:close() end
end

return M
