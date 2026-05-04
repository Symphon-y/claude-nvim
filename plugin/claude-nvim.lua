if vim.g.loaded_claude_nvim then return end
vim.g.loaded_claude_nvim = true

vim.api.nvim_create_user_command('ClaudeStart',  function() require('claude-nvim').start() end, {})
vim.api.nvim_create_user_command('ClaudeStop',   function() require('claude-nvim').stop() end, {})
vim.api.nvim_create_user_command('ClaudeToggle', function() require('claude-nvim').toggle() end, {})
vim.api.nvim_create_user_command('ClaudeStatus', function() require('claude-nvim').status() end, {})
vim.api.nvim_create_user_command('ClaudeLog',    function() require('claude-nvim').open_log() end, {})
vim.api.nvim_create_user_command('ClaudeLogClear', function() require('claude-nvim.log').clear() end, {})
vim.api.nvim_create_user_command('ClaudeReload', function()
  pcall(function() require('claude-nvim').stop() end)
  for k in pairs(package.loaded) do
    if k == 'claude-nvim' or k:match('^claude%-nvim%.') then
      package.loaded[k] = nil
    end
  end
  vim.notify('claude-nvim: reloaded', vim.log.levels.INFO)
end, {})
