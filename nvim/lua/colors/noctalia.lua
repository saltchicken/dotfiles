-- Noctalia · Solarized Teal
-- Palette source: ~/.config/noctalia/palettes/SolarizedTeal.json

local c = {
  bg        = "#1E2229",
  fg        = "#e9e2cb",
  primary   = "#16A085",
  secondary = "#259185",
  tertiary  = "#44853A",
  error     = "#FF2731",
  surface   = "#2a3040",
  hover     = "#2a3545",
  outline   = "#465a61",

  -- syntax / terminal
  black   = "#002731",
  red     = "#bd3612",
  green   = "#728905",
  yellow  = "#a57705",
  blue    = "#2075c7",
  magenta = "#c61b6e",
  cyan    = "#259185",
  white   = "#e9e2cb",

  bblack   = "#465a61",
  bred     = "#d01b24",
  bgreen   = "#16D885",
  byellow  = "#52676f",
  bblue    = "#5856b9",
  bmagenta = "#708183",
  bcyan    = "#81908f",
  bwhite   = "#fcf4dc",
}

vim.g.colors_name = "noctalia"

-- terminal ANSI (matches kitty/themes/noctalia.conf)
vim.g.terminal_ansi_colors = {
  c.black, c.red, c.green, c.yellow,
  c.blue, c.magenta, c.cyan, c.white,
  c.bblack, c.bred, c.bgreen, c.byellow,
  c.bblue, c.bmagenta, c.bcyan, c.bwhite,
}

local function hl(group, opts)
  vim.api.nvim_set_hl(0, group, opts)
end

-- ── base ──────────────────────────────────────────────────────
hl("Normal",       { bg = c.bg, fg = c.fg })
hl("LineNr",       { fg = c.outline })
hl("CursorLineNr", { fg = c.primary })
hl("Visual",       { bg = c.hover })
hl("CursorLine",   { bg = c.surface })
hl("Cursor",       { bg = c.tertiary, fg = c.bg })
hl("CursorIM",     { bg = c.tertiary, fg = c.bg })
hl("EndOfBuffer",  { bg = c.bg })
hl("Whitespace",   { fg = c.outline })
hl("ColorColumn",  { bg = c.surface })

-- ── syntax ────────────────────────────────────────────────────
hl("Comment",      { fg = c.outline, italic = true })
hl("Constant",     { fg = c.cyan })
hl("String",       { fg = c.green })
hl("Number",       { fg = c.yellow })
hl("Boolean",      { fg = c.magenta })
hl("Float",        { fg = c.yellow })
hl("Function",     { fg = c.primary })
hl("Identifier",   { fg = c.blue })
hl("Keyword",      { fg = c.magenta })
hl("Statement",    { fg = c.magenta })
hl("Type",         { fg = c.secondary })
hl("Special",      { fg = c.tertiary })
hl("SpecialKey",   { fg = c.outline })
hl("PreProc",      { fg = c.tertiary })
hl("Macro",        { fg = c.tertiary })
hl("Operator",     { fg = c.fg })
hl("Tag",          { fg = c.blue })
hl("Delimiter",    { fg = c.outline })

-- ── diagnostics / LSP ─────────────────────────────────────────
hl("DiagnosticError",   { fg = c.error })
hl("DiagnosticWarn",    { fg = c.yellow })
hl("DiagnosticInfo",    { fg = c.blue })
hl("DiagnosticHint",    { fg = c.cyan })
hl("DiagnosticUnderlineError", { underline = true, sp = c.error })
hl("DiagnosticUnderlineWarn",  { underline = true, sp = c.yellow })
hl("DiagnosticUnderlineInfo",  { underline = true, sp = c.blue })
hl("DiagnosticUnderlineHint",  { underline = true, sp = c.cyan })

-- ── search / diff ─────────────────────────────────────────────
hl("Search",       { bg = c.surface, fg = c.primary })
hl("IncSearch",    { bg = c.primary, fg = c.bg })
hl("DiffAdd",      { bg = "#1a3a2a" })
hl("DiffDelete",   { bg = "#3a1a1a" })
hl("DiffChange",   { bg = c.surface })
hl("DiffText",     { bg = c.hover })

-- ── UI ────────────────────────────────────────────────────────
hl("StatusLine",    { bg = c.surface, fg = c.fg })
hl("StatusLineNC",  { bg = c.bg,      fg = c.outline })
hl("TabLine",       { bg = c.bg,      fg = c.outline })
hl("TabLineSel",    { bg = c.primary, fg = c.bg })
hl("TabLineFill",   { bg = c.bg })
hl("NormalFloat",   { bg = c.surface })
hl("FloatBorder",   { bg = c.surface, fg = c.outline })
hl("Pmenu",         { bg = c.surface })
hl("PmenuSel",      { bg = c.hover })
hl("PmenuSbar",     { bg = c.bg })
hl("PmenuThumb",    { bg = c.primary })
hl("Folded",        { bg = c.surface, fg = c.outline })
hl("FoldColumn",    { bg = c.bg,      fg = c.outline })
hl("SignColumn",    { bg = c.bg })
hl("VertSplit",     { bg = c.bg,      fg = c.outline })
hl("WinSeparator",  { bg = c.bg,      fg = c.outline })
hl("ErrorMsg",      { fg = c.error })
hl("WarningMsg",    { fg = c.yellow })
hl("Todo",          { fg = c.error, bold = true })
hl("Directory",     { fg = c.primary })
hl("Title",         { fg = c.primary, bold = true })
