-- Type of the expression under the cursor, shown at the end of the line.
--
-- When the cursor rests (CursorHold), the expression under it is found with
-- tree-sitter and Metals is asked for its type with a range hover (the same request
-- as require('metals').type_of_range()). The expression is the innermost one at the
-- cursor, widened so that on "xs.map(f)" the cursor on "map" gives the type of the
-- whole call and on "xs" the type of xs. <leader>tt toggles it, and in visual mode K
-- shows the type of exactly the selection.
local M = {}

local ns = vim.api.nvim_create_namespace 'scala-expr-type'
local enabled = true
local request_id = 0

-- Nodes that are not expressions; on these nothing is shown.
local skip = {
  compilation_unit = true, template_body = true, package_clause = true, import_declaration = true,
  comment = true, block_comment = true, type_identifier = true, generic_type = true,
  function_type = true, tuple_type = true, parameters = true, class_parameters = true,
  modifiers = true, extends_clause = true, indented_block = true, block = true,
  object_definition = true, class_definition = true, trait_definition = true,
  enum_definition = true, function_definition = true, val_definition = true,
  var_definition = true, given_definition = true, extension_definition = true,
}

local function child_is(parent, field, node)
  local c = parent:field(field)[1]
  return c ~= nil and c:id() == node:id()
end

-- The innermost named node at the cursor. vim.treesitter.get_node looks up a
-- zero-width range, which Scala's grammar answers with the root at the start of a
-- line; a one-character range finds the token.
local function node_at_cursor(bufnr)
  local ok, parser = pcall(vim.treesitter.get_parser, bufnr, 'scala')
  if not ok or not parser then return nil end
  local tree = parser:parse()[1]
  if not tree then return nil end
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  return tree:root():named_descendant_for_range(row - 1, col, row - 1, col + 1)
end

local function expression_at_cursor(bufnr)
  local node = node_at_cursor(bufnr)
  if not node then return nil end
  -- "xs.map": on "map", take the whole field access.
  local parent = node:parent()
  if parent and parent:type() == 'field_expression' and child_is(parent, 'field', node) then
    node = parent
    parent = node:parent()
  end
  -- "f(x)" / "xs.map(g)": on the function part, take the call (its result type).
  while parent and (parent:type() == 'call_expression' or parent:type() == 'generic_function')
    and child_is(parent, 'function', node) do
    node = parent
    parent = node:parent()
  end
  -- The name of a definition is fine (Metals reports the defined symbol); other
  -- non-expression nodes are skipped.
  if skip[node:type()] then return nil end
  return node
end

-- First code block of the hover: the expression type for a range hover, else the
-- symbol signature.
local function type_from_hover(result)
  local contents = result and result.contents
  if not contents then return nil end
  local value = type(contents) == 'table' and (contents.value or contents[1] and (contents[1].value or contents[1])) or contents
  if type(value) ~= 'string' then return nil end
  local code = value:match '```scala\n(.-)\n```'
  if not code then return nil end
  return (code:gsub('%s*\n%s*', ' '))
end

local function clear(bufnr) vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1) end

local function show(bufnr)
  clear(bufnr)
  if not enabled or vim.api.nvim_get_mode().mode ~= 'n' then return end
  local client = vim.lsp.get_clients({ bufnr = bufnr, name = 'metals' })[1]
  if not client then return end
  local node = expression_at_cursor(bufnr)
  if not node then return end

  local sr, sc, er, ec = node:range()
  local function utf16(row, col)
    local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ''
    return vim.str_utfindex(line, 'utf-16', math.min(col, #line), false)
  end
  local params = {
    textDocument = vim.lsp.util.make_text_document_params(bufnr),
    range = { start = { line = sr, character = utf16(sr, sc) }, ['end'] = { line = er, character = utf16(er, ec) } },
  }
  request_id = request_id + 1
  local id = request_id
  local cursor_row = vim.api.nvim_win_get_cursor(0)[1] - 1
  client:request('textDocument/hover', params, function(err, result)
    if err or id ~= request_id or not vim.api.nvim_buf_is_valid(bufnr) then return end
    local ty = type_from_hover(result)
    if not ty then return end
    local text = vim.treesitter.get_node_text(node, bufnr)
    local label = (sr == er and #text <= 40) and (text .. ': ' .. ty) or ty
    if #label > 120 then label = label:sub(1, 117) .. '...' end
    clear(bufnr)
    vim.api.nvim_buf_set_extmark(bufnr, ns, cursor_row, 0, {
      virt_text = { { '  ' .. label, 'LspInlayHint' } },
      virt_text_pos = 'eol',
    })
  end, bufnr)
end

---@param bufnr integer
function M.attach(bufnr)
  local group = vim.api.nvim_create_augroup('scala-expr-type-' .. bufnr, { clear = true })
  vim.api.nvim_create_autocmd('CursorHold', { group = group, buffer = bufnr, callback = function() show(bufnr) end })
  vim.api.nvim_create_autocmd({ 'CursorMoved', 'InsertEnter', 'BufLeave' }, {
    group = group,
    buffer = bufnr,
    callback = function()
      request_id = request_id + 1
      clear(bufnr)
    end,
  })
  vim.keymap.set('n', '<leader>tt', function()
    enabled = not enabled
    if enabled then show(bufnr) else clear(bufnr) end
    vim.notify('Expression types ' .. (enabled and 'on' or 'off'))
  end, { buffer = bufnr, desc = '[T]oggle expression [T]ypes' })
  vim.keymap.set('x', 'K', function() require('metals').type_of_range() end, { buffer = bufnr, desc = 'Type of selection' })
end

-- For tests.
M._expression_at_cursor = expression_at_cursor
M._show = show
M._ns = ns

return M
