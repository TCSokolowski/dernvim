-- Conjure client for Scala: a long-running Scala 3 REPL (scala-cli) driven over stdio,
-- with the project's compiled classes on the classpath. Gives Scala the Clojure loop:
-- <localleader>ee evaluates the definition/statement under the cursor, er the top-level
-- one, eb/ef the buffer/file, and the result shows inline and in the log.
--
-- How it differs from a line-by-line REPL session:
-- * Every evaluation is written to a temp file and sent as ":load <file>". The REPL then
--   compiles the chunk as one unit: blank lines inside an object and ".method" chains on
--   the next line work, and each evaluation produces exactly one prompt.
-- * "package x" lines are dropped, so evaluating a whole source file (ef, or er on the
--   object) redefines its objects in the session, shadowing the compiled versions.
-- * When an object you wildcard-imported (import Day03.* or import aoc.Day03.*) is
--   redefined, "import Day03.*" is re-run, so unqualified calls pick up the new code.
-- * The classpath comes from the Bloop config Metals keeps in .bloop/ (the Metals
--   classes dir when present, so the REPL sees what Metals last compiled on save). A
--   restart (cr) reloads compiled classes; redefining by evaluation needs no restart.
-- * Ctrl-C can't interrupt the REPL over a pipe (SIGINT ends it), so a runaway
--   evaluation is stopped by restarting (cr).

local config = require 'conjure.config'
local client = require 'conjure.client'
local log = require 'conjure.log'
local mapping = require 'conjure.mapping'
local stdio = require 'conjure.remote.stdio'

local M = {}

M['buf-suffix'] = '.scala'
M['comment-prefix'] = '// '

config.merge {
  client = {
    scala = {
      stdio = {
        -- nil: derive "scala-cli repl ..." from the project's .bloop config.
        command = nil,
        -- No trailing space: the prompt can arrive split as "scala>" + " ".
        prompt_pattern = 'scala>',
        java_opts = { '-Xss512m' },
        -- Compiler/REPL options; the cap keeps a huge value (the whole input) out of the log.
        repl_opts = { '-color:never', '-Vrepl-max-print-characters:2000' },
        auto_start = true,
      },
    },
  },
}

if config['get-in'] { 'mapping', 'enable_defaults' } then
  config.merge { client = { scala = { stdio = { mapping = { start = 'cs', stop = 'cS', restart = 'cr' } } } } }
end

local cfg = config['get-in-fn'] { 'client', 'scala', 'stdio' }

local state = client['new-state'](function()
  return { repl = nil, ready = false, pending = {}, imports = {}, root = nil }
end)

local function comment(s) return M['comment-prefix'] .. s end

local function append(lines, opts) log.append(lines, opts) end

-- Project discovery ---------------------------------------------------------------

local root_markers = { '.bloop', 'build.sbt', 'build.sc', 'build.mill' }

local function project_root()
  return vim.fs.root(0, root_markers) or vim.fn.getcwd()
end

local function read_json(path)
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok then return nil end
  local ok2, data = pcall(vim.json.decode, table.concat(lines, '\n'))
  return ok2 and data or nil
end

-- The main (non-test) Bloop project of root, or nil.
local function bloop_project(root)
  local dir = root .. '/.bloop'
  if vim.fn.isdirectory(dir) == 0 then return nil end
  local files = vim.fn.glob(dir .. '/*.json', false, true)
  table.sort(files)
  for _, f in ipairs(files) do
    if not f:match '%-test%.json$' and not f:match 'bloop%.settings%.json$' then
      local data = read_json(f)
      if data and data.project and data.project.scala then return data.project end
    end
  end
  return nil
end

-- Metals compiles into its own copy of the classes dir; prefer it, it is the freshest.
local function classes_dir(project)
  local metals = vim.fn.glob(project.out .. '/bloop-bsp-clients-classes/classes-Metals-*', false, true)
  if #metals > 0 then return metals[1] end
  return project.classesDir
end

local function command(root)
  local cmd = cfg { 'command' }
  if cmd then return cmd end
  local args = { 'scala-cli', 'repl' }
  for _, o in ipairs(cfg { 'repl_opts' } or {}) do
    vim.list_extend(args, { '-O', o })
  end
  for _, o in ipairs(cfg { 'java_opts' } or {}) do
    vim.list_extend(args, { '--java-opt', o })
  end
  local project = bloop_project(root)
  if project then
    local cp = { classes_dir(project) }
    vim.list_extend(cp, project.classpath or {})
    vim.list_extend(args, { '-S', project.scala.version, '--classpath', table.concat(cp, ':') })
  end
  -- Run from the project root so relative paths (inputs/...) resolve as in sbt run.
  local quoted = vim.tbl_map(vim.fn.shellescape, args)
  return { 'sh', '-c', 'cd ' .. vim.fn.shellescape(root) .. ' && exec ' .. table.concat(quoted, ' ') }
end

-- Code preparation ----------------------------------------------------------------

-- Remove the common indentation; a form from inside an object starts mid-line, so
-- its first line gets its original column back first.
local function dedent(code, start_col)
  local lines = vim.split(code, '\n', { plain = true })
  if start_col and start_col > 0 then lines[1] = string.rep(' ', start_col) .. lines[1] end
  local min
  for _, l in ipairs(lines) do
    if l:match '%S' then
      local ind = #l:match '^%s*'
      if not min or ind < min then min = ind end
    end
  end
  if min and min > 0 then
    for i, l in ipairs(lines) do lines[i] = l:sub(min + 1) end
  end
  return lines
end

local function prepare(code, start_col)
  local lines = dedent(code, start_col)
  -- A member evaluated on its own lands at the top level, where access modifiers are
  -- not allowed (and override has nothing to override).
  while true do
    local stripped = lines[1]:gsub('^private%[[%w_]*%]%s+', ''):gsub('^protected%[[%w_]*%]%s+', '')
      :gsub('^private%s+', ''):gsub('^protected%s+', ''):gsub('^override%s+', '')
    if stripped == lines[1] then break end
    lines[1] = stripped
  end
  for i, l in ipairs(lines) do
    -- Keep the line (blank) so error line numbers still match the source.
    if l:match '^%s*package%s+[%w_%.]+%s*$' then lines[i] = '' end
  end
  return lines
end

local function wildcard_imports(lines)
  local names = {}
  for _, l in ipairs(lines) do
    local path = l:match '^%s*import%s+([%w_%.]+)%.%*%s*$'
    if path then
      local last = path:match '([%w_]+)$'
      if last and last:match '^%u' then table.insert(names, last) end
    end
  end
  return names
end

-- Output handling -----------------------------------------------------------------

local noise = { 'Unable to create a system terminal', 'WARNING: A restricted method', 'WARNING: java.lang.System', 'WARNING: Use %-%-enable%-native%-access', 'WARNING: Restricted methods' }

local function output_lines(msgs)
  local text = {}
  for _, m in ipairs(msgs) do
    local chunk = m.out or m.err
    if chunk then table.insert(text, chunk) end
  end
  local lines = {}
  for _, l in ipairs(vim.split(table.concat(text), '\n', { plain = true })) do
    local is_noise = false
    for _, pat in ipairs(noise) do
      if l:find(pat) then is_noise = true end
    end
    if not is_noise then table.insert(lines, l) end
  end
  while #lines > 0 and not lines[#lines]:match '%S' do table.remove(lines) end
  while #lines > 0 and not lines[1]:match '%S' do table.remove(lines, 1) end
  return lines
end

local function is_code_line(l)
  return l:match '^val ' or l:match '^var ' or l:match '^lazy val ' or l:match '^def ' or l:match '^type ' or l:match '^// '
end

local function is_error_start(l)
  return l:match '^%-%- ' or l:match '^[%w_%.$]+Exception' or l:match '^[%w_%.$]+Error[:%s]' or l:match '^[%w_%.$]+Error$'
end

-- Value lines stay Scala in the (Scala-highlighted) log; errors and other output get
-- commented. A value printed over several lines stays together.
local function log_lines(lines)
  local out = {}
  local in_value = false
  for _, l in ipairs(lines) do
    if is_code_line(l) then
      in_value = not l:match '^// '
      table.insert(out, l)
    elseif in_value and not is_error_start(l) then
      table.insert(out, l)
    else
      in_value = false
      table.insert(out, comment(l))
    end
  end
  return out
end

local function error_summary(lines)
  for i, l in ipairs(lines) do
    if l:match '^%-%- %[E%d+%]' or l:match '^%-%- Error' then
      -- The message follows the line with the ^^^ marker.
      for j = i + 1, #lines do
        if lines[j]:match '^%s*|%s*%^' then
          local msg = lines[j + 1] and lines[j + 1]:match '^%s*|%s*(.-)%s*$'
          if msg and msg ~= '' then return 'error: ' .. msg end
        end
      end
      return 'error: ' .. l
    end
    if l:match '^[%w_%.$]+Exception' or l:match '^[%w_%.$]+Error[:%s]' or l:match '^[%w_%.$]+Error$' then
      return l
    end
  end
  return nil
end

-- The last value, shown inline: "val res3: Int = 7" -> "7: Int", "val q: Int = 3" -> "q: Int = 3".
local function result_summary(lines)
  local err = error_summary(lines)
  if err then return err end
  for i = #lines, 1, -1 do
    local l = lines[i]
    if is_code_line(l) then
      local more = lines[i + 1] and ' …' or ''
      local ty, v = l:match '^val res%d+: (.-) = (.*)$'
      if ty then return v .. more .. ': ' .. ty end
      return (l:gsub('^val ', '')) .. more
    end
  end
  return lines[#lines]
end

-- REPL lifecycle ------------------------------------------------------------------

local function with_repl_or_warn(f)
  local repl = state 'repl'
  if repl then return f(repl) end
  append { comment 'No REPL running, start one with ' .. config['get-in'] { 'mapping', 'prefix' } .. (cfg { 'mapping', 'start' } or 'cs') }
end

-- Sends a REPL line once the startup prompt has been seen (input sent earlier is lost).
local function send(repl, line, cb)
  local function go() repl.send(line .. '\n', cb, { ['batch?'] = true }) end
  if state 'ready' then
    go()
  else
    table.insert(state 'pending', go)
  end
end

local function display_status(status)
  append({ comment('scala repl (' .. (status or 'no status') .. ')') }, { ['break?'] = true })
end

M['eval-str'] = function(opts)
  with_repl_or_warn(function(repl)
    local start_col = opts.range and opts.range.start and opts.range.start[2] or 0
    local lines = prepare(opts.code or '', start_col)
    local path = vim.fn.tempname() .. '.sc'
    vim.fn.writefile(lines, path)
    for _, name in ipairs(wildcard_imports(lines)) do
      state('imports')[name] = true
    end
    send(repl, ':load ' .. path, function(msgs)
      local out = output_lines(msgs)
      vim.fn.delete(path)
      if #out == 0 then out = { '// ok' } end
      append(log_lines(out))
      if opts['on-result'] then opts['on-result'](result_summary(out)) end
      -- Redefined objects that were wildcard-imported: import them again.
      for _, l in ipairs(out) do
        local name = l:match '^// defined object ([%w_]+)'
        if name and state('imports')[name] then
          send(repl, 'import ' .. name .. '.*', function(m)
            local o = output_lines(m)
            if #o > 0 then append(log_lines(o)) end
          end)
        end
      end
    end)
  end)
end

M['eval-file'] = function(opts)
  local ok, lines = pcall(vim.fn.readfile, opts['file-path'])
  if not ok then
    append { comment('Could not read ' .. tostring(opts['file-path'])) }
    return
  end
  M['eval-str'](vim.tbl_extend('force', opts, { code = table.concat(lines, '\n') }))
end

M.stop = function()
  local repl = state 'repl'
  if repl then
    repl.destroy()
    display_status 'stopped'
    local s = state()
    s.repl, s.ready, s.pending, s.imports = nil, false, {}, {}
  end
end

M.start = function()
  if state 'repl' then
    append({
      comment "Can't start, REPL is already running.",
      comment('Stop it with ' .. config['get-in'] { 'mapping', 'prefix' } .. (cfg { 'mapping', 'stop' } or 'cS')),
    }, { ['break?'] = true })
    return
  end
  local root = project_root()
  local cmd = command(root)
  local s = state()
  s.ready, s.pending, s.imports, s.root = false, {}, {}, root
  s.repl = stdio.start {
    ['prompt-pattern'] = cfg { 'prompt_pattern' },
    cmd = cmd,
    ['on-success'] = function() display_status('starting in ' .. root) end,
    ['on-error'] = function(err) display_status(err) end,
    ['on-exit'] = function(code, signal)
      if type(code) == 'number' and code > 0 then append { comment('process exited with code ' .. code) } end
      if type(signal) == 'number' and signal > 0 then append { comment('process exited with signal ' .. signal) } end
      M.stop()
    end,
    -- Output nobody is waiting for: the startup banner (its prompt means "ready") and
    -- anything printed late.
    ['on-stray-output'] = function(msg)
      local lines = output_lines { msg }
      if #lines > 0 then append(vim.tbl_map(comment, lines)) end
      if msg['done?'] and not state 'ready' then
        state().ready = true
        display_status 'ready'
        local pending = state 'pending'
        state().pending = {}
        for _, go in ipairs(pending) do go() end
      end
    end,
  }
end

M.restart = function()
  M.stop()
  M.start()
end

-- Forms ---------------------------------------------------------------------------

-- A "form" is a statement or definition directly in a file or an object/class body:
-- in a worksheet that's the statement on the cursor's line, in a source file the def
-- or val the cursor is in (er widens it to the whole object).
local statement_parents = { compilation_unit = true, template_body = true }
local skip = { comment = true, block_comment = true, package_clause = true }

M['form-node?'] = function(node)
  local parent = node:parent()
  return parent ~= nil and statement_parents[parent:type()] == true and not skip[node:type()]
end

-- Hooks -----------------------------------------------------------------------------

M['on-load'] = function()
  if cfg { 'auto_start' } then M.start() end
end

M['on-exit'] = function() M.stop() end

M['on-filetype'] = function()
  mapping.buf('ScalaStart', cfg { 'mapping', 'start' }, M.start, { desc = 'Start the Scala REPL' })
  mapping.buf('ScalaStop', cfg { 'mapping', 'stop' }, M.stop, { desc = 'Stop the Scala REPL' })
  mapping.buf('ScalaRestart', cfg { 'mapping', 'restart' }, M.restart, { desc = 'Restart the Scala REPL (reloads compiled classes)' })
end

return M
