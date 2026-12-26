" Vim syntax file for Formulang (.fl)
if exists('b:current_syntax')
  finish
endif

" Keywords (always take precedence over syn match outside regions)
syn keyword formulangConditional if then else case of
syn keyword formulangKeyword let in type alias rec default safe recover
syn keyword formulangInclude import exposing
syn keyword formulangBoolean True False
syn keyword formulangBuiltinType Int Nat BNat Bool String F64 LNum List Option Result Map Set Unit

" Operators & delimiters (defined before comments so -- and {- win)
syn match formulangTierSep ";"
syn match formulangOperator "->\||>\|<|\|==\|/=\|<=\|>=\|&&\|||\|::\|++\|//\|\.\.\|[+\-*/%<>=|\\:]"
syn match formulangDelimiter "[(),\[\]{}]"

" Numbers (float after int so 3.14 wins over 3)
syn match formulangNumber "\<\d\+\>"
syn match formulangFloat "\<\d\+\.\d\+\>"

" Constructors / Types, then qualified module paths and functions (later matches win)
syn match formulangType "\<[A-Z][A-Za-z0-9_]*\>"
syn match formulangModule "\<[A-Z][A-Za-z0-9_]*\%(\.[A-Z][A-Za-z0-9_]*\)*\ze\." nextgroup=formulangQualDot
syn match formulangQualDot "\." contained nextgroup=formulangQualFunc
syn match formulangQualFunc "[a-z_][A-Za-z0-9_]*" contained

" Function type signatures: `name : ...` or `rec name : ...`
syn match formulangFuncDecl "^\s*\%(rec\s\+\)\?\zs[a-z_][A-Za-z0-9_]*\ze\s*:"

" Strings & escapes
syn match formulangEscape contained "\\\%([ntr\\\"]\|u[0-9A-Fa-f]\{4\}\)"
syn region formulangString start=+"+ skip=+\\"+ end=+"+ contains=formulangEscape,@Spell

" Comments: -- line comments and nestable {- ... -} block comments (defined last to beat operators)
syn keyword formulangTodo contained TODO FIXME XXX NOTE
syn match formulangLineComment "--.*$" contains=formulangTodo,@Spell
syn region formulangBlockComment start="{-" end="-}" contains=formulangBlockComment,formulangTodo,@Spell

" Highlight links
hi def link formulangTodo Todo
hi def link formulangLineComment Comment
hi def link formulangBlockComment Comment
hi def link formulangConditional Conditional
hi def link formulangKeyword Keyword
hi def link formulangInclude Include
hi def link formulangBoolean Boolean
hi def link formulangBuiltinType Type
hi def link formulangType Type
hi def link formulangModule Structure
hi def link formulangQualDot Delimiter
hi def link formulangQualFunc Function
hi def link formulangFuncDecl Function
hi def link formulangNumber Number
hi def link formulangFloat Float
hi def link formulangString String
hi def link formulangEscape SpecialChar
hi def link formulangTierSep Special
hi def link formulangOperator Operator
hi def link formulangDelimiter Delimiter

let b:current_syntax = 'formulang'
