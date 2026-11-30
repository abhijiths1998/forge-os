-- Follows ~/.config/forge/theme.json while Forge Code runs: when the Theming
-- Kit (or `forge theme`) changes the accent or light/dark, the colours, the
-- :terminal palette and the status line change with Forge Terminal's.
-- Watches the folder, as the file is replaced rather than written in place.
local M = {}

local function reload()
  vim.cmd.colorscheme("forge")
  if package.loaded["lualine"] then
    require("lualine").setup(require("forge.statusline").opts())
  end
end

function M.start()
  local uv = vim.uv or vim.loop
  local dir = (vim.env.XDG_CONFIG_HOME or (vim.env.HOME or "") .. "/.config") .. "/forge"
  local watcher = uv.new_fs_event()
  if not watcher or vim.fn.isdirectory(dir) == 0 then return end
  local timer = uv.new_timer()
  watcher:start(dir, {}, function(err, name)
    if err or name ~= "theme.json" then return end
    -- A save can come as several events: act once they settle.
    timer:stop()
    timer:start(150, 0, vim.schedule_wrap(reload))
  end)
end

return M
