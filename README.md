# claude-nvim

A Neovim plugin that connects the [Claude Code CLI](https://claude.ai/code) to Neovim using the same IDE bridge protocol as the VS Code extension.

Claude sees your open buffers, cursor position, active selection, and LSP diagnostics — and file edits it makes are automatically synced back into Neovim without restarting anything.

## How it works

`claude-nvim` starts a local WebSocket server (RFC 6455) and writes a lockfile to `~/.claude/ide/<port>.lock`. The Claude CLI polls that directory to discover running IDE servers and connects back, registering a set of Neovim-native tools it can call:

- Open files and navigate to specific lines or anchor strings
- Read the cursor position and active visual selection (streamed automatically)
- Query LSP diagnostics
- Check buffer dirty state and save documents
- List open buffers

When Claude edits a file you have open, the buffer reloads automatically. If the buffer has unsaved changes, it warns instead of clobbering.

No external Lua dependencies — SHA-1 and base64 are implemented inline (Neovim ≥ 0.10 provides `vim.base64`).

## Requirements

- Neovim ≥ 0.10
- [Claude Code CLI](https://claude.ai/code) installed and on `$PATH`

## Installation

Using [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  'travis-r-redden/claude-nvim',
  opts = {},
}
```

Using [packer.nvim](https://github.com/wbthomason/packer.nvim):

```lua
use {
  'travis-r-redden/claude-nvim',
  config = function()
    require('claude-nvim').setup()
  end,
}
```

## Configuration

All fields are optional — defaults shown:

```lua
require('claude-nvim').setup({
  -- Path to the claude CLI binary
  cli = 'claude',

  -- Terminal panel layout
  panel = {
    direction = 'right',  -- 'right' | 'left' | 'above' | 'below'
    size = 0.4,           -- fraction of the window
  },

  -- Text appended to Claude's system prompt so it knows it's inside Neovim.
  -- Set to false or '' to disable.
  system_prompt = [[...]],

  -- File tree integration: refresh nvim-tree / neo-tree / mini.files / oil.nvim
  -- when files are created or deleted in the working directory.
  file_tree = {
    enabled = true,
    debounce_ms = 150,
    -- Extra callbacks to run after built-in refreshes:
    -- refresh_callbacks = { function() ... end },
    refresh_callbacks = {},
  },
})
```

## Commands

| Command | Description |
|---------|-------------|
| `:ClaudeStart` | Start the IDE server and open the Claude panel |
| `:ClaudeStop` | Stop the server and close the panel |
| `:ClaudeToggle` | Toggle start/stop |
| `:ClaudeStatus` | Show port, lockfile path, connection state, and log path |
| `:ClaudeLog` | Open the log file in a new tab |
| `:ClaudeLogClear` | Truncate the log file |
| `:ClaudeReload` | Hot-reload the plugin without restarting Neovim |

## Suggested keymap

```lua
vim.keymap.set('n', '<leader>cc', '<cmd>ClaudeToggle<cr>', { desc = 'Toggle Claude' })
```

## File tree refresh

On file create/delete events in the working directory, `claude-nvim` refreshes any open file tree buffer. Supported out of the box: **nvim-tree**, **neo-tree**, **mini.files**, **oil.nvim**. Add your own via `refresh_callbacks`.

> **Linux note:** `libuv` does not support recursive directory watches on Linux (inotify limitation). Only direct children of `cwd` are detected. macOS and Windows have full recursive support.

## Diagnostics

```
:ClaudeLog        " opens log file in a new tab
:ClaudeLogClear   " truncates the log
```

Log file lives at `stdpath('cache')/claude-nvim/claude-nvim.log`.
