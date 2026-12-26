-- Conjure client for Ska: evaluates .ska buffers through `ska nrepl-server`.
-- <localleader>ee / er / eb / ef as in Clojure, cs/cS/cr to start/stop/restart.
--
-- * A Ska server that is already listening on the project's .nrepl-port is shared (with a
--   session of its own); otherwise one is started in the project root and stopped on exit.
-- * `ska nrepl-server` always writes .nrepl-port, so nothing is started while a different
--   nREPL server (e.g. Clojure) is using that file.
-- * The server handles one request at a time per connection, so it can't be interrupted;
--   a runaway evaluation is stopped by restarting (cr).

local config = require 'conjure.config'
local client = require 'conjure.client'
local log = require 'conjure.log'
local mapping = require 'conjure.mapping'
local nrepl = require 'conjure.remote.nrepl'

local M = {}

M['buf-suffix'] = '.ska'
M['comment-prefix'] = '// '

config.merge { client = { ska = { nrepl = { command = { 'ska', 'nrepl-server' }, auto_start = true } } } }
if config['get-in'] { 'mapping', 'enable_defaults' } then
  config.merge { client = { ska = { nrepl = { mapping = { start = 'cs', stop = 'cS', restart = 'cr' } } } } }
end

local cfg = config['get-in-fn'] { 'client', 'ska', 'nrepl' }

-- link: { conn, proc, ready, closed, pending } of the current server; replaced on every
-- start, so late callbacks of an old link can tell that they are stale.
local state = client['new-state'](function() return { link = nil } end)

local function split(text) return vim.split((text:gsub('\n+$', '')), '\n', { plain = true }) end
local function comment(line) return M['comment-prefix'] .. line end
local function display_status(status) log.append({ comment('ska nrepl (' .. status .. ')') }, { ['break?'] = true }) end

local function project_root()
  local name = vim.api.nvim_buf_get_name(0)
  return vim.fs.root(0, { 'ska.ska', '.git' }) or (name ~= '' and vim.fs.dirname(name)) or vim.fn.getcwd()
end

-- Connection lifecycle ------------------------------------------------------------

local function close(link)
  if link.closed then return end
  link.closed = true
  if link.conn then link.conn.destroy() end
  if link.proc then link.proc:kill 'sigterm' end
  if state 'link' == link then state().link = nil end
end

local function fail(link, reason)
  if link.closed then return end
  close(link)
  display_status(reason)
end

-- Connects and checks that the server is Ska; on_other(reason) runs if it isn't usable.
local function connect(link, host, port, on_other)
  local conn
  local function give_up(reason)
    if link.closed then return end
    if link.ready then return fail(link, 'disconnected') end
    if conn then conn.destroy() end
    link.conn = nil
    on_other(reason)
  end
  local ok, err = pcall(function()
    conn = nrepl.connect {
      host = host,
      port = port,
      ['on-failure'] = function() give_up 'unreachable' end,
      ['on-error'] = function(e) give_up(e and tostring(e) or 'closed') end,
      ['on-message'] = function() end,
      ['side-effect-callback'] = function() end,
      ['default-callback'] = function() end,
      ['on-success'] = function()
        conn.send({ op = 'describe' }, function(desc)
          if link.closed or not desc.status.done then return end
          if not (desc.versions and desc.versions.ska) then return give_up 'foreign' end
          conn.send({ op = 'clone' }, function(msg)
            if link.closed or not msg['new-session'] then return end
            conn.session = msg['new-session']
            link.ready = true
            display_status('connected to ' .. host .. ':' .. port)
            for _, go in ipairs(link.pending) do
              go()
            end
            link.pending = {}
          end)
        end)
      end,
    }
  end)
  if not ok then return on_other(tostring(err)) end
  link.conn = conn
end

local function spawn(link, root)
  local banner = ''
  local ok, proc = pcall(
    vim.system,
    cfg { 'command' },
    {
      cwd = root,
      text = true,
      stdout = client['schedule-wrap'](function(_, data)
        if link.closed or link.conn or not data then return end
        banner = banner .. data
        local port = banner:match 'started on port (%d+)'
        if port then connect(link, '127.0.0.1', tonumber(port), function(reason) fail(link, 'connection failed: ' .. reason) end) end
      end),
    },
    client['schedule-wrap'](function(res)
      if link.closed then return end
      link.proc = nil
      if res.stderr and res.stderr ~= '' then log.append(vim.tbl_map(comment, split(res.stderr))) end
      fail(link, 'server exited with code ' .. res.code)
    end)
  )
  if not ok then return fail(link, 'could not start: ' .. tostring(proc)) end
  link.proc = proc
  display_status('starting in ' .. root)
end

local function new_link()
  local link = { ready = false, closed = false, pending = {} }
  state().link = link
  return link
end

M.start = function()
  if state 'link' then
    display_status 'already running'
    return
  end
  local root = project_root()
  local link = new_link()
  local ok, lines = pcall(vim.fn.readfile, root .. '/.nrepl-port')
  local port = ok and tonumber(lines[1])
  if not port then return spawn(link, root) end
  connect(link, '127.0.0.1', port, function(reason)
    -- Nothing listens there any more: a stale file, which the new server replaces.
    if reason == 'unreachable' then return spawn(link, root) end
    fail(link, root .. '/.nrepl-port belongs to another nREPL server, not starting')
  end)
end

M.stop = function()
  local link = state 'link'
  if not link then return end
  close(link)
  display_status 'stopped'
end

M.restart = function()
  local link = state 'link'
  local proc = link and link.proc
  M.stop()
  -- Let the old server remove its .nrepl-port before the new one looks for it.
  if proc then proc:wait(2000) end
  M.start()
end

-- :ConjureConnect [host] port
M.connect = function(opts)
  if not tonumber(opts.port) then return display_status 'usage: :ConjureConnect [host] port' end
  M.stop()
  local link = new_link()
  connect(link, opts.host or '127.0.0.1', tonumber(opts.port), function(reason) fail(link, 'connection failed: ' .. reason) end)
end

-- Evaluation ----------------------------------------------------------------------

-- Sends msg once connected and calls cb with all replies.
local function request(msg, cb)
  local link = state 'link'
  if not link then
    log.append { comment('No Ska server running, start one with ' .. config['get-in'] { 'mapping', 'prefix' } .. (cfg { 'mapping', 'start' } or 'cs')) }
    return
  end
  local function go() link.conn.send(msg, nrepl['with-all-msgs-fn'](cb)) end
  if link.ready then
    go()
  else
    table.insert(link.pending, go)
  end
end

local function show_result(opts)
  return function(msgs)
    local lines, value, err = {}, nil, nil
    for _, msg in ipairs(msgs) do
      if msg.out then
        for _, l in ipairs(split(msg.out)) do
          table.insert(lines, comment('(out) ' .. l))
        end
      end
      if msg.err then
        err = err or split(msg.err)[1]
        for _, l in ipairs(split(msg.err)) do
          table.insert(lines, comment('(err) ' .. l))
        end
      end
      if msg.ex then err = err or msg.ex end
      if msg.value then
        value = msg.value
        vim.list_extend(lines, split(msg.value))
      end
    end
    log.append(lines)
    if opts['on-result'] then opts['on-result'](value or ('error: ' .. (err or 'no result'))) end
  end
end

M['eval-str'] = function(opts)
  local code = opts.code or ''
  local start = opts.range and opts.range.start
  if start then
    -- The server ignores line/column, so pad the code to its place in the file: errors
    -- then point at the right line, and indented bodies keep their relative indentation.
    code = ('\n'):rep(start[1] - 1) .. (' '):rep(start[2]) .. code
  end
  request({ op = 'eval', code = code, file = opts['file-path'] }, show_result(opts))
end

M['eval-file'] = function(opts)
  local ok, lines = pcall(vim.fn.readfile, opts['file-path'])
  if not ok then
    log.append { comment('Could not read ' .. tostring(opts['file-path'])) }
    return
  end
  request({
    op = 'load-file',
    file = table.concat(lines, '\n'),
    ['file-path'] = opts['file-path'],
    ['file-name'] = vim.fs.basename(opts['file-path']),
  }, show_result(opts))
end

M['doc-str'] = function(opts)
  request({ op = 'info', sym = opts.code }, function(msgs)
    local doc = msgs[1] and msgs[1].doc
    log.append(doc and split(doc) or { comment('No information for ' .. opts.code) })
    if doc and opts['on-result'] then opts['on-result'](doc) end
  end)
end

M['def-str'] = function() vim.lsp.buf.definition() end

-- Forms: a statement or definition directly in the file or in an object/class body.
local statement_parents = { compilation_unit = true, template_body = true }
local skip = { comment = true, block_comment = true }

M['form-node?'] = function(node)
  local parent = node:parent()
  return parent ~= nil and statement_parents[parent:type()] == true and not skip[node:type()]
end

-- Hooks ---------------------------------------------------------------------------

M['on-load'] = function()
  if cfg { 'auto_start' } then M.start() end
end

M['on-exit'] = function() M.stop() end

M['on-filetype'] = function()
  mapping.buf('SkaStart', cfg { 'mapping', 'start' }, M.start, { desc = 'Start the Ska nREPL server' })
  mapping.buf('SkaStop', cfg { 'mapping', 'stop' }, M.stop, { desc = 'Stop the Ska nREPL server' })
  mapping.buf('SkaRestart', cfg { 'mapping', 'restart' }, M.restart, { desc = 'Restart the Ska nREPL server' })
  -- Leave K to the LSP hover, which needs no evaluation (:ConjureDocWord still works).
  if vim.fn.maparg('K', 'n', false, true).buffer == 1 then pcall(vim.keymap.del, 'n', 'K', { buffer = 0 }) end
end

return M
