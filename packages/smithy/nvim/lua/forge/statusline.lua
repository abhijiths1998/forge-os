-- The status line's settings (lualine), in Forge's colours. A function, so
-- the theme watcher (forge.themewatch) can build them again with new ones.
local M = {}

function M.opts()
  local p = require("forge.palette").get()
  local function mode(c) return { a = { fg = p.bg, bg = c, gui = "bold" }, b = { fg = p.fg, bg = p.bg_hl },
    c = { fg = p.fg, bg = "NONE" } } end
  return {
    options = {
      theme = {
        normal = mode(p.accent), insert = mode(p.green), visual = mode(p.magenta),
        replace = mode(p.red), command = mode(p.yellow), inactive = mode(p.border),
      },
      component_separators = "",
      section_separators = { left = "", right = "" },
      globalstatus = true,
    },
  }
end

return M
