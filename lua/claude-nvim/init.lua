-- claude-nvim: entry point exposing setup/start/stop/toggle/status.
local M = {}

function M.setup(opts)
  require('claude-nvim.config').merge(opts)
end

function M.start()
  if M._state then
    vim.notify('claude-nvim: already running', vim.log.levels.WARN)
    return
  end
  local ide = require('claude-nvim.ide')
  local panel = require('claude-nvim.panel')
  local info = ide.start()
  panel.open(info)
  require('claude-nvim.watch').attach()
  M._state = info
  vim.notify(('claude-nvim: started on port %d'):format(info.port), vim.log.levels.INFO)
end

function M.stop()
  if not M._state then return end
  pcall(function() require('claude-nvim.watch').detach() end)
  pcall(function() require('claude-nvim.panel').close() end)
  pcall(function() require('claude-nvim.ide').stop() end)
  M._state = nil
  vim.notify('claude-nvim: stopped', vim.log.levels.INFO)
end

function M.toggle()
  if M._state then M.stop() else M.start() end
end

function M.status()
  if not M._state then
    vim.notify('claude-nvim: not running', vim.log.levels.INFO)
    return
  end
  local lines = {
    ('port: %d'):format(M._state.port),
    ('lockfile: %s'):format(M._state.lock_path),
    ('client connected: %s'):format(tostring(require('claude-nvim.ide').is_connected())),
    ('log: %s'):format(require('claude-nvim.log').path()),
  }
  vim.notify(table.concat(lines, '\n'), vim.log.levels.INFO)
end

function M.open_log()
  vim.cmd.tabnew(vim.fn.fnameescape(require('claude-nvim.log').path()))
end

return M
