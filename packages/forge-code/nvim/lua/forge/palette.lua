-- Colours from ~/.config/forge/theme.json (the Theming Kit's file). Keys used:
-- dark (bool), accent ("#rrggbb"), tintHue (0-360, "classic" only) and
-- terminalPalette ("accent", the default: the terminal's colours from the
-- accent; "classic": the earlier fixed ones). A missing or broken file gives
-- the Forge Glass dark defaults.

local M = {}

local function hex_to_rgb(h)
  h = h:gsub("^#", "")
  return tonumber(h:sub(1, 2), 16), tonumber(h:sub(3, 4), 16), tonumber(h:sub(5, 6), 16)
end

local function rgb_to_hex(r, g, b)
  return string.format("#%02x%02x%02x", math.floor(r + 0.5), math.floor(g + 0.5), math.floor(b + 0.5))
end

local function hsl(h, s, l)
  h, s, l = (h % 360) / 360, s / 100, l / 100
  local function f(p, q, t)
    if t < 0 then t = t + 1 end
    if t > 1 then t = t - 1 end
    if t < 1 / 6 then return p + (q - p) * 6 * t end
    if t < 1 / 2 then return q end
    if t < 2 / 3 then return p + (q - p) * (2 / 3 - t) * 6 end
    return p
  end
  local q = l < 0.5 and l * (1 + s) or l + s - l * s
  local p = 2 * l - q
  return rgb_to_hex(f(p, q, h + 1 / 3) * 255, f(p, q, h) * 255, f(p, q, h - 1 / 3) * 255)
end

--- Mix colour `a` into `b`; t = 0 gives b, t = 1 gives a.
local function mix(a, b, t)
  local ar, ag, ab = hex_to_rgb(a)
  local br, bg, bb = hex_to_rgb(b)
  return rgb_to_hex(br + (ar - br) * t, bg + (ag - bg) * t, bb + (ab - bb) * t)
end

-- --- The terminal palette from the accent (docs/terminal-palette.md) -------
-- The same as Forge Terminal (theme.c) and forge-theme-sync; the three are
-- kept in step by apps/forge-terminal/tests/palette-vectors.json.

local function byte(v)
  return math.min(255, math.max(0, math.floor(v * 255 + 0.5)))
end

-- HSL (degrees, percent, percent) to 8-bit r, g, b, as CSS does it.
local function hsl_bytes(h, s, l)
  s, l = s / 100, l / 100
  if s == 0 then return byte(l), byte(l), byte(l) end
  local q = l < 0.5 and l * (1 + s) or l + s - l * s
  local p = 2 * l - q
  local function ch(t)
    if t < 0 then t = t + 1 end
    if t > 1 then t = t - 1 end
    if t < 1 / 6 then return p + (q - p) * 6 * t end
    if t < 1 / 2 then return q end
    if t < 2 / 3 then return p + (q - p) * (2 / 3 - t) * 6 end
    return p
  end
  local k = h / 360
  return byte(ch(k + 1 / 3)), byte(ch(k)), byte(ch(k - 1 / 3))
end

local function luminance(r, g, b)
  local function lin(v)
    v = v / 255
    return v <= 0.04045 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4
  end
  return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
end

local function contrast(a, b)
  local la, lb = luminance(a[1], a[2], a[3]), luminance(b[1], b[2], b[3])
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05)
end

--- The 16 ANSI colours, background and foreground for an accent.
--- Returns { background = "#..", foreground = "#..", ansi = { [1..16] } }.
function M.ansi(accent, dark)
  local r, g, b = hex_to_rgb(accent)
  r, g, b = r / 255, g / 255, b / 255
  local hi, lo = math.max(r, g, b), math.min(r, g, b)
  local H, S = 0, 0
  if hi ~= lo then
    local d, l = hi - lo, (hi + lo) / 2
    S = (l > 0.5 and d / (2 - hi - lo) or d / (hi + lo)) * 100
    if hi == r then
      H = (g - b) / d + (g < b and 6 or 0)
    elseif hi == g then
      H = (b - r) / d + 2
    else
      H = (r - g) / d + 4
    end
    H = H * 60
  end
  local k = S < 10 and 0 or 1
  local function toward(base)
    if k == 0 then return base end
    local d = (H - base + 540) % 360 - 180
    return (base + math.max(-25, math.min(25, d / 2))) % 360
  end

  local bg, fg, start, white
  if dark then
    bg, fg = { H, 23 * k, 13.7 }, { H, 30 * k, 93 }
    start = { { H, 20 * k, 22 }, { 355, 80, 70 }, { 140, 50, 66 }, { 40, 80, 70 },
      { toward(222), 85, 74 }, { toward(295), 65, 76 }, { toward(185), 60, 68 },
      { H, 18 * k, 82 }, { H, 14 * k, 46 } }
    white = { H, 30 * k, 97 }
  else
    bg, fg = { H, 30 * k, 96 }, { H, 25 * k, 18 }
    start = { { H, 25 * k, 20 }, { 355, 70, 44 }, { 140, 55, 30 }, { 38, 85, 34 },
      { toward(222), 70, 46 }, { toward(295), 50, 44 }, { toward(185), 75, 30 },
      { H, 15 * k, 40 }, { H, 12 * k, 56 } }
    white = { H, 30 * k, 99 }
  end
  local exempt = dark and 0 or 15
  local back = { hsl_bytes(bg[1], bg[2], bg[3]) }
  -- i is the ANSI index (0-15); moves the lightness away from the
  -- background until the colour reads.
  local function readable(i, c)
    local target = i == exempt and 0 or (i == 8 and 3.0 or 4.5)
    local h, s, l = c[1], c[2], c[3]
    local steps = 0
    while steps < 100 and contrast({ hsl_bytes(h, s, l) }, back) < target do
      l = dark and math.min(100, l + 1) or math.max(0, l - 1)
      steps = steps + 1
    end
    return { h, s, l }
  end

  local out = {}
  for i = 0, 8 do out[i] = readable(i, start[i + 1]) end
  -- The bright colours start from the normal ones' final lightness.
  for i = 1, 6 do
    local c = out[i]
    out[i + 8] = readable(i + 8, { c[1], c[2], dark and math.min(95, c[3] + 8) or math.max(5, c[3] - 6) })
  end
  out[15] = readable(15, white)

  local function hexed(c) return string.format("#%02x%02x%02x", hsl_bytes(c[1], c[2], c[3])) end
  local ansi = {}
  for i = 0, 15 do ansi[i + 1] = hexed(out[i]) end
  return { background = hexed(bg), foreground = hexed(fg), ansi = ansi, hue = H, tint = k }
end

local function read_theme()
  local path = (vim.env.XDG_CONFIG_HOME or (vim.env.HOME or "") .. "/.config") .. "/forge/theme.json"
  local f = io.open(path, "r")
  if not f then return {} end
  local text = f:read("*a")
  f:close()
  local ok, data = pcall(vim.json.decode, text)
  return (ok and type(data) == "table") and data or {}
end

function M.get()
  local t = read_theme()
  local dark = t.dark ~= false
  local accent = (type(t.accent) == "string" and t.accent:match("^#%x%x%x%x%x%x$")) or "#7F8EF5"
  local hue = tonumber(t.tintHue) or 232

  local p = { dark = dark, accent = accent:lower(), hue = hue }
  if dark then
    p.bg = hsl(hue, 23, 13.7) -- #1b1d2b at the default hue
    p.bg_alt = hsl(hue, 23, 17)
    p.bg_hl = hsl(hue, 23, 22)
    p.border = hsl(hue, 20, 32)
    p.fg = "#f4f5fb"
    p.comment = mix(p.fg, p.bg, 0.42)
    p.red, p.orange, p.yellow = hsl(355, 85, 72), hsl(25, 85, 70), hsl(45, 80, 72)
    p.green, p.cyan, p.magenta = hsl(140, 55, 68), hsl(185, 65, 68), hsl(300, 60, 76)
  else
    p.bg = hsl(hue, 30, 96)
    p.bg_alt = hsl(hue, 30, 92)
    p.bg_hl = hsl(hue, 30, 86)
    p.border = hsl(hue, 20, 70)
    p.fg = hsl(hue, 25, 18)
    p.comment = mix(p.fg, p.bg, 0.5)
    p.red, p.orange, p.yellow = hsl(355, 70, 45), hsl(22, 80, 42), hsl(42, 80, 34)
    p.green, p.cyan, p.magenta = hsl(140, 50, 30), hsl(190, 70, 30), hsl(300, 45, 42)
  end
  if t.terminalPalette ~= "classic" then
    -- The terminal's colours (Forge Terminal and the prompt make the same),
    -- and surfaces tinted toward the accent like its background.
    local a = M.ansi(p.accent, dark)
    local h, k = a.hue, a.tint
    p.ansi = a.ansi
    p.bg, p.fg = a.background, a.foreground
    if dark then
      p.bg_alt, p.bg_hl, p.border = hsl(h, 23 * k, 17), hsl(h, 23 * k, 22), hsl(h, 20 * k, 32)
      p.comment = mix(p.fg, p.bg, 0.42)
    else
      p.bg_alt, p.bg_hl, p.border = hsl(h, 30 * k, 92), hsl(h, 30 * k, 86), hsl(h, 20 * k, 70)
      p.comment = mix(p.fg, p.bg, 0.5)
    end
    p.red, p.green, p.yellow = a.ansi[2], a.ansi[3], a.ansi[4]
    p.magenta, p.cyan = a.ansi[6], a.ansi[7]
  end
  p.sel = mix(p.accent, p.bg, 0.28)
  return p
end

M.mix = mix
return M
