-- 文字与图标：文字走设备字体，图标沿用模板里 1 位点阵图（Lucide，ISC）。
local Fonts = require("domain.fonts")
local Icons = require("domain.icon_data")
local M = {}

local function runs(g, data, ox, oy, color)
  for i = 1, #data, 4 do
    g:rect(ox + data[i], oy + data[i + 1], data[i + 2], data[i + 3],
      {fill = true, color = color})
  end
end

function M.font(ctx, px)
  return Fonts.get(ctx, px)
end

function M.width(ctx, text, size)
  return Fonts.measure(ctx, text, size or 18)
end

function M.fit(ctx, text, size, width)
  return Fonts.fit(ctx, text, size, width)
end

function M.preload(ctx, sizes)
  for _, size in ipairs(sizes) do Fonts.get(ctx, size) end
end

-- align: left|center|right，valign: top|middle|bottom
function M.text(ctx, g, x, y, str, size, color, align, max_width, valign)
  str = tostring(str or "")
  local px = size or 18
  local font = Fonts.get(ctx, px)
  if max_width and max_width > 0 and font:measure(str) > max_width then
    str, font = Fonts.fit(ctx, str, px, max_width)
  end
  if str == "" then return end
  g:text(math.floor(x + 0.5), math.floor(y + 0.5), str, {
    font = font, color = color or 15,
    align = align or "left", valign = valign or "top",
  })
end

-- 图标点阵只有 18/20/22/24 四档。
function M.icon(ctx, g, name, x, y, size, color)
  local data = (Icons[size] or Icons[24])[name]
  if not data then return end
  runs(g, data, math.floor(x + 0.5), math.floor(y + 0.5), color or 15)
end

function M.dispose()
  Fonts.reset()
end

return M
