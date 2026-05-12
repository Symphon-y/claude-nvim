# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Development

No build step — this is a pure Lua Neovim plugin. Load it via your plugin manager pointing at this directory.

Reload the plugin without restarting Neovim:
```
:ClaudeReload
```

View protocol traffic and diagnostics:
```
:ClaudeLog        " opens log file in a new tab
:ClaudeLogClear   " truncates the log
```

Log file lives at `stdpath('cache')/claude-nvim/claude-nvim.log`.

## Architecture

The plugin connects Neovim to the Claude Code CLI by acting as an IDE bridge — the same WebSocket protocol that VS Code uses.

### Startup flow (`ClaudeStart`)

1. **`ide/init.lua`** starts a WebSocket server on a random localhost port and generates a UUID auth token.
2. **`ide/lockfile.lua`** writes `~/.claude/ide/<port>.lock` — a JSON file containing the port, auth token, PID, and workspace folders. The Claude CLI polls this directory to discover running IDE servers.
3. **`panel.lua`** opens a vertical terminal split running the `claude` CLI, passing `CLAUDE_CODE_SSE_PORT` and `ENABLE_IDE_INTEGRATION=true` so the CLI connects back to Neovim's WebSocket server.
4. **`watch.lua`** attaches `libuv` `fs_event` watchers to every loaded file buffer for live sync.

### Module map

| Module | Role |
|--------|------|
| `plugin/claude-nvim.lua` | Entry point; registers `:Claude*` user commands |
| `lua/claude-nvim/init.lua` | Orchestrates start/stop/toggle/status |
| `lua/claude-nvim/config.lua` | Config defaults (`cli`, `panel`, `system_prompt`, `log_level`) |
| `lua/claude-nvim/panel.lua` | Terminal split that runs the `claude` CLI process |
| `lua/claude-nvim/watch.lua` | libuv file watchers; reloads buffers on external edits |
| `lua/claude-nvim/ide/server.lua` | Hand-rolled RFC 6455 WebSocket server (no external deps) |
| `lua/claude-nvim/ide/protocol.lua` | JSON-RPC 2.0 dispatcher; routes `tools/call`, handles cancellation |
| `lua/claude-nvim/ide/handlers.lua` | Tool implementations Claude calls into Neovim |
| `lua/claude-nvim/ide/selection.lua` | Streams cursor/visual selection to Claude via `selection_changed` notifications |
| `lua/claude-nvim/ide/lockfile.lua` | Writes/removes `~/.claude/ide/<port>.lock` for CLI discovery |
| `lua/claude-nvim/ide/sha1.lua` | SHA-1 for WebSocket handshake accept key |
| `lua/claude-nvim/log.lua` | Append-only file logger |

### IDE tools (handlers.lua)

These are the MCP tools Claude can call into Neovim:

- `openFile` — opens a file in the editor, optionally seeking to an anchor string
- `getOpenEditors` — lists loaded, listed buffers with URI, filetype, dirty state
- `getWorkspaceFolders` — returns `vim.fn.getcwd()` as the workspace root
- `getCurrentSelection` / `getLatestSelection` — returns active visual selection or cursor position
- `getDiagnostics` — returns LSP diagnostics for a URI or all open buffers
- `checkDocumentDirty` / `saveDocument` — buffer modified check and `:write`
- `close_tab` — deletes a buffer by name

Adding a new tool requires: (1) a handler function on `M`, (2) a schema entry in `SCHEMAS` — the schema is what causes the CLI to register and route the tool.

### Live buffer sync + file tree watching (watch.lua)

Two independent watchers run while claude-nvim is active:

**Per-buffer watcher** — `uv.new_fs_event()` per loaded buffer. On a file change event, a 50 ms debounce fires `silent! edit!`, preserving cursor/scroll via `winsaveview`. Dirty buffers are warned rather than clobbered. Atomic-replace writes invalidate the inode, so a rename event triggers a watcher re-attach.

**Directory watcher** — a single `uv.new_fs_event({ recursive = true })` on `vim.fn.getcwd()`. Fires only on `rename` events (file/folder creation or deletion, not content edits). After a 150 ms debounce it calls plugin-specific refresh APIs for any open file tree buffers: nvim-tree (`nvim-tree.api.tree.reload`), neo-tree (`neo-tree.sources.manager.refresh`), mini.files (`mini.files.refresh`), and oil.nvim (`edit!` per buffer). User-supplied `config.file_tree.refresh_callbacks` run after the built-ins. Controlled by `config.file_tree.enabled` (default `true`).

> **Linux note:** `{ recursive = true }` has no effect on Linux — inotify does not support recursive directory watches via libuv. Only direct children of CWD are detected. macOS (FSEvents) and Windows (ReadDirectoryChangesW) have full recursive support.

### WebSocket server (server.lua)

Single-client server. The handshake validates `X-Claude-Code-Ide-Authorization` against the UUID token before upgrading. Handles text frames (JSON-RPC messages), ping/pong, and close frames. No third-party dependencies — SHA-1 and base64 are implemented inline or via `vim.base64` (Neovim ≥ 0.10).
