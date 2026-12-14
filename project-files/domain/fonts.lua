-- 字号工具：任意字号走 ctx.fonts:size（用户选的字体），没有 TTF 时退回系统字体。
-- 字体对象由宿主管理，只在本会话的模块表里缓存，不放进 ctx.state。
local M = {}
local STEPS = {34, 30, 26, 24, 22, 20, 18, 16, 14}
local cache = {}

function M.get(ctx, px, sample)
  local key = tostring(px) .. "|" .. tostring(sample or "")
  local font = cache[key]
  if font then return font end
  font = ctx.fonts.size and ctx.fonts:size(px, sample)
  if not font or not font.px then
    font = px >= 28 and ctx.fonts.large or ctx.fonts.medium
  end
  cache[key] = font
  return font
end

function M.measure(ctx, text, px)
  return M.get(ctx, px):measure(tostring(text))
end

-- 一行放不下就沿字号阶梯往下试，最后在最小字号上逐字截断。
function M.fit(ctx, text, px, max_w)
  text = tostring(text)
  local font = M.get(ctx, px)
  if font:measure(text) <= max_w then return text, font end
  for _, size in ipairs(STEPS) do
    if size < px then
      local smaller = M.get(ctx, size)
      if smaller:measure(text) <= max_w then return text, smaller end
    end
  end
  local small = M.get(ctx, STEPS[#STEPS])
  local budget = max_w - small:measure("...")
  local out, total = {}, 0
  if budget > 0 then
    for _, code in utf8.codes(text) do
      local ch = utf8.char(code)
      local w = small:measure(ch)
      if total + w > budget then break end
      out[#out + 1] = ch
      total = total + w
    end
  end
  return table.concat(out) .. "...", small
end

function M.reset()
  cache = {}
end

return M
