" Noctalia · Solarized Teal — Vimscript shim → lua/colors/noctalia.lua
if has("nvim-0.8")
  lua require("colors.noctalia")
else
  echoerr "Noctalia requires Neovim 0.8+"
endif
