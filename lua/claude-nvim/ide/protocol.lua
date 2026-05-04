-- JSON-RPC 2.0 routing for the Claude Code IDE bridge.
--
-- Inbound shapes from the CLI:
--   { jsonrpc, id, method = "tools/call", params = { name, arguments } }
--   { jsonrpc, method, params }                              -- notification
--
-- Outbound (we initiate):
--   { jsonrpc, method = "selection_changed"|"at_mentioned", params }
--
-- Tool responses always wrap output as { content = { { type="text", text="..." } } }.
--
-- Async handlers: if a handler returns nil, it's responsible for calling
-- ctx.respond(result) or ctx.respond_error(message) itself, possibly later.
-- Handlers that return a value get auto-responded synchronously.
--
-- Cancellation: handlers can register cleanup via ctx.on_cancel(fn). When the
-- client sends notifications/cancelled for the request id, the callback fires
-- and any subsequent ctx.respond() is a no-op.

local M = {}
local handlers = require('claude-nvim.ide.handlers')
local log = require('claude-nvim.log')

-- id -> { cancel_cbs = { fn, ... } }
M._pending = {}

local function send_result(client, id, result)
  local payload = vim.json.encode({ jsonrpc = '2.0', id = id, result = result })
  log.debug('--> ' .. payload)
  client.send_text(payload)
end

local function send_error(client, id, code, message)
  local payload = vim.json.encode({
    jsonrpc = '2.0', id = id, error = { code = code, message = message },
  })
  log.debug('--> ' .. payload)
  client.send_text(payload)
end

function M.dispatch(client, payload)
  log.debug('<-- ' .. payload)
  local ok, msg = pcall(vim.json.decode, payload)
  if not ok then
    log.warn('failed to decode payload: ' .. tostring(msg))
    return
  end

  if msg.method == 'notifications/cancelled' then
    local id = msg.params and msg.params.requestId
    local pending = id ~= nil and M._pending[id] or nil
    if pending then
      log.info('cancellation received for request ' .. tostring(id))
      M._pending[id] = nil
      for _, cb in ipairs(pending.cancel_cbs) do pcall(cb) end
    end
    return
  end

  if msg.method == 'tools/call' then
    local name = msg.params and msg.params.name
    local args = msg.params and msg.params.arguments or {}
    local handler = handlers[name]
    local pending = { cancel_cbs = {} }
    M._pending[msg.id] = pending

    local function clear_pending()
      M._pending[msg.id] = nil
    end

    local ctx = {
      client = client,
      respond = function(result)
        if M._pending[msg.id] == nil then return end  -- cancelled
        clear_pending()
        send_result(client, msg.id, result)
      end,
      respond_error = function(message)
        if M._pending[msg.id] == nil then return end
        clear_pending()
        send_error(client, msg.id, -32603, message)
      end,
      on_cancel = function(cb)
        table.insert(pending.cancel_cbs, cb)
      end,
    }
    if not handler then
      log.warn('unknown tool: ' .. tostring(name))
      ctx.respond_error('Unknown tool: ' .. tostring(name))
      return
    end
    local handler_ok, result = pcall(handler, args, ctx)
    if not handler_ok then
      log.error(('handler %s threw: %s'):format(name, tostring(result)))
      ctx.respond_error(tostring(result))
      return
    end
    if result ~= nil then ctx.respond(result) end
    -- nil result => async: handler will call ctx.respond later.
  elseif msg.method == 'initialize' then
    send_result(client, msg.id, {
      protocolVersion = '2025-03-26',
      capabilities = { tools = vim.empty_dict() },
      serverInfo = { name = 'claude-nvim', version = '0.1.0' },
    })
  elseif msg.method == 'tools/list' then
    send_result(client, msg.id, { tools = handlers.list() })
  elseif msg.method == 'notifications/initialized' then
    log.info('client initialized')
  end
end

function M.notify(client, method, params)
  if not client then return end
  local payload = vim.json.encode({ jsonrpc = '2.0', method = method, params = params })
  log.debug('--> ' .. payload)
  client.send_text(payload)
end

return M
