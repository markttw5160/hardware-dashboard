-- 界面：只显示当前时间与内存使用情况；菜单里保留连接设置与刷新间隔。
local State = require("domain.hw_state")
local G = require("domain.hw_graphics")
local M = {}

local watermark_font

function M.reset() watermark_font = nil end

local function round(n) return math.floor(n + 0.5) end
local function T(ctx, key, params) return ctx.i18n:t(key, params) end

local function pct(used, total)
  if used == nil or total == nil or total <= 0 then return nil end
  return math.max(0, math.min(100, used / total * 100))
end

local function gigabytes(mb)
  if mb == nil then return nil end
  if mb >= 1024 then return string.format("%.1f", mb / 1024) end
  return string.format("%.0f", mb)
end

local function used_text(used, total)
  if used == nil and total == nil then return "--" end
  if used == nil then return "-- / " .. gigabytes(total) .. " GB" end
  if total == nil then return gigabytes(used) .. " GB" end
  return gigabytes(used) .. " / " .. gigabytes(total) .. " GB"
end

local function error_text(ctx, info)
  local map = {
    timeout = "err.timeout", no_network = "err.no_net", no_net = "err.no_net",
    busy = "err.busy", no_sensors = "err.no_sensors", format = "err.format",
  }
  if info.error == "http" then
    return T(ctx, "err.http", {status = tostring(info.status or "")})
  end
  return T(ctx, map[info.error] or "err.request")
end

-- ── 版式 ──────────────────────────────────────────────────────────────

function M.layout(ctx)
  local w, h = ctx.screen.width, ctx.screen.height
  local occ = ctx.screen.occlusion or {}
  local top, right = occ.top or 0, occ.right or 0
  local bottom, left = occ.bottom or 0, occ.left or 0
  local pointer = ctx.input.pointer and true or false
  local wm_h, hint_h = 28, pointer and 0 or 46
  local base = h - bottom                     -- 可画区域下沿
  local wm_top = base - wm_h                  -- 水印在最底下，按键提示在它上面
  local body_bottom = wm_top - hint_h
  local margin = 24
  local x0, x1 = left + margin, w - right - margin
  return {
    w = w, h = h, top = top, left = left, right = right, bottom = bottom,
    pointer = pointer, margin = margin, x0 = x0, x1 = x1, inner = x1 - x0,
    header_h = 60, body_top = top + 68,
    body_bottom = body_bottom, footer_y = body_bottom - 40,
    wm_top = wm_top, wm_h = wm_h, hint_h = hint_h,
    landscape = w > h,
  }
end

-- 时间与内存两块内容：横屏左右并排；竖屏上下堆叠并整体垂直居中。
function M.cells(ctx, l)
  local top, bottom = l.body_top, l.body_bottom - 8
  local height = math.max(120, bottom - top)
  if l.landscape then
    local gap = 34
    local cw = math.floor((l.inner - gap) / 2)
    return {
      {x = l.x0, y = top, w = cw, h = height},
      {x = l.x0 + cw + gap, y = top, w = cw, h = height},
    }
  end
  -- 竖屏：时间用一条紧渍的带子，内存块紧跟在下，两块作为一组居中，
  -- 不在中间留一大片空白。
  local clock_h = 150
  local mem_h = 186
  local gap = 34
  local group = clock_h + gap + mem_h
  local y0 = top + math.max(0, math.floor((height - group) / 2))
  return {
    {x = l.x0, y = y0, w = l.inner, h = clock_h},
    {x = l.x0, y = y0 + clock_h + gap, w = l.inner, h = mem_h},
  }
end

-- ── 控件 ──────────────────────────────────────────────────────────────

local function menu_box(ctx, ui, l)
  local w = math.min(344, l.inner)
  local h = 150
  if ui.section == "connection" then h = h + 132 end
  if ui.section == "interval" then h = h + 50 end
  local y = l.body_top - 2
  if y + h > l.body_bottom then y = math.max(l.top + 60, l.body_bottom - h) end
  return {x = l.x1 - w, y = y, w = w, h = h}
end

local function menu_rows(p, ui)
  local connection_h = ui.section == "connection" and 132 or 0
  local rows = {
    close = p.y + 4,
    divider = p.y + 48,
    connection = p.y + 58,
    interval = p.y + 58 + 44 + connection_h,
  }
  rows.address = rows.connection + 48
  rows.digits = rows.connection + 66
  rows.arrows = rows.connection + 100
  rows.intervals = rows.interval + 50
  return rows
end

-- 地址行的排版：数字逐位排，分隔符占窄格；绘制与命中用同一份坐标。
local function address_cells(ctx, p, draft)
  local chars = State.characters(draft)
  local font = G.font(ctx, 18)
  local digit_w = 0
  for _, ch in ipairs(chars) do
    if ch.field then digit_w = math.max(digit_w, font:measure(ch.text)) end
  end
  local cell_w = math.max(12, digit_w + 6)
  local sep_w = 8
  local total = 0
  for _, ch in ipairs(chars) do total = total + (ch.field and cell_w or sep_w) end
  local x = p.x + 16
  if total < p.w - 32 then x = x + (p.w - 32 - total) / 2 end
  local cells = {}
  for i, ch in ipairs(chars) do
    local w = ch.field and cell_w or sep_w
    cells[#cells + 1] = {index = i, text = ch.text, field = ch.field, x = x, w = w}
    x = x + w
  end
  return cells
end

function M.controls(ctx, ui, s, l)
  l = l or M.layout(ctx)
  local controls = {}
  local function add(id, x, y, w, h, label)
    local c = {id = id, x = round(x), y = round(y), w = round(w), h = round(h), label = label}
    controls[#controls + 1] = c
    return c
  end
  if not ui.menu then
    add("refresh", l.x1 - 100, l.top + 8, 44, 44, T(ctx, "hint.refresh"))
    add("menu", l.x1 - 48, l.top + 8, 44, 44, T(ctx, "hint.menu"))
    return controls
  end
  local p = menu_box(ctx, ui, l)
  local rows = menu_rows(p, ui)
  local x, iw = p.x + 16, p.w - 32
  add("close", p.x + p.w - 46, rows.close, 40, 40, T(ctx, "hint.menu_close"))
  add("connection", x, rows.connection, iw, 44, T(ctx, "menu.connection"))
  if ui.section == "connection" and ui.draft then
    for _, cell in ipairs(address_cells(ctx, p, ui.draft)) do
      if cell.field then
        add("digit:" .. cell.index, cell.x, rows.digits, cell.w, 30,
          T(ctx, "hint.digit", {value = cell.text}))
      end
    end
    -- 选中某位数字后，用下方两个按钮加减。
    add("decrease", x, rows.arrows, (iw - 8) / 2, 30, T(ctx, "hint.decrease"))
    add("increase", x + (iw - 8) / 2 + 8, rows.arrows, (iw - 8) / 2, 30, T(ctx, "hint.increase"))
  end
  add("interval", x, rows.interval, iw, 44, T(ctx, "menu.interval"))
  if ui.section == "interval" then
    local w6 = (iw - 30) / 6
    for i, seconds in ipairs(State.intervals) do
      add("interval:" .. seconds, x + (i - 1) * (w6 + 6), rows.intervals, w6, 44,
        seconds == 0 and T(ctx, "interval.off") or T(ctx, "interval.sec", {n = seconds}))
    end
  end
  return controls
end

function M.hit(ctx, ui, s, x, y)
  local controls = M.controls(ctx, ui, s)
  for i = #controls, 1, -1 do
    local c = controls[i]
    if x >= c.x and x < c.x + c.w and y >= c.y and y < c.y + c.h then return c end
  end
  if ui.menu then
    local p = menu_box(ctx, ui, M.layout(ctx))
    if x < p.x or x >= p.x + p.w or y < p.y or y >= p.y + p.h then
      return {id = "close", label = T(ctx, "hint.menu_close")}
    end
  end
  return nil
end

-- ── 部件 ──────────────────────────────────────────────────────────────

local function divider(g, x, y, w)
  g:line(x, y, x + w, y, {color = 15})
end

local function focus_ring(g, c)
  g:rect(c.x + 2, c.y + 2, c.w - 4, c.h - 4, {line_width = 2})
  g:line(c.x + 5, c.y + c.h - 4, c.x + c.w - 6, c.y + c.h - 4, {color = 15})
end

-- 在给定宽度里挑一个放得下的字号。
local function pick_font(ctx, text, max_w, sizes)
  for _, px in ipairs(sizes) do
    local font = G.font(ctx, px)
    if font:measure(text) <= max_w then return font end
  end
  return G.font(ctx, sizes[#sizes])
end

local function header(ctx, g, info, l)
  local y = l.top
  G.icon(ctx, g, "layout-dashboard", l.x0, y + 18, 24)
  local title = T(ctx, "app.title")
  G.text(ctx, g, l.x0 + 32, y + 16, title, 24)
  local left = l.x0 + 32 + G.width(ctx, title, 24) + 14

  local status
  if info.loading then status = T(ctx, "status.connecting")
  elseif info.error then status = error_text(ctx, info)
  elseif info.connected then
    status = info.stale and T(ctx, "status.stale") or T(ctx, "status.online")
  else status = T(ctx, "status.offline") end

  -- 状态右对齐到刷新/菜单图标左侧，宽度按实测剩余空间算，长状态自动缩字号。
  local avail = l.x1 - 110 - left
  if avail > 40 then
    G.text(ctx, g, l.x1 - 110, y + 20, status, avail < 90 and 14 or 16, 15, "right",
      math.max(40, avail))
  end
  G.icon(ctx, g, "refresh-cw", l.x1 - 90, y + 18, 24)
  G.icon(ctx, g, "menu", l.x1 - 38, y + 18, 24)
  divider(g, l.x0, y + 60, l.inner)
end

local function watermark(ctx, g, l)
  -- 固定中文水印：即使系统语言不是中文，也要能渲染这几个字。
  local font = watermark_font
  if not font then
    font = ctx.fonts.size and ctx.fonts:size(14, "皓天科技") or ctx.fonts.medium
    if not font or not font.px then font = ctx.fonts.medium end
    watermark_font = font
  end
  g:text(round(l.w / 2), round(l.wm_top + 4), "皓天科技",
    {font = font, color = 15, align = "center", valign = "top"})
end

local function clock_cell(ctx, g, l, c)
  local t = ctx.clock:now()
  local text = "--:--"
  if t and t.valid then
    local hour = t.hour12 and ((t.hour + 11) % 12 + 1) or t.hour
    text = string.format("%02d:%02d", hour, t.minute)
  end
  local font = pick_font(ctx, text, c.w - 8, {72, 58, 48, 34, 26})
  -- 只显示当前时间：一行大字，在格子里垂直居中。
  local y = c.y + (c.h - font.line_height) / 2
  g:text(round(c.x + c.w / 2), round(y), text,
    {font = font, color = 15, align = "center", valign = "top"})
end

local function memory_cell(ctx, g, l, c, info)
  local r = info.last or {}
  local total = r.ramTotal
    or (r.ramUsed and r.ramAvail and r.ramUsed + r.ramAvail) or nil
  local used = r.ramUsed
  if used == nil and total and r.ramAvail then used = total - r.ramAvail end
  local value = pct(used, total)
  local big = value and string.format("%.0f%%", value) or "--"
  local font = pick_font(ctx, big, c.w - 8, {58, 48, 34, 26})
  local label_font = G.font(ctx, 16)
  local has_data = used ~= nil or total ~= nil
  local detail = has_data and used_text(used, total) or ""
  local detail_font = G.font(ctx, 20)
  if has_data and detail_font:measure(detail) > c.w then detail_font = G.font(ctx, 16) end
  local bar_h = math.max(10, math.min(16, math.floor(c.h * 0.08)))

  -- 整块内容在格子里垂直居中，和左边的时间对齐。
  local total_h = label_font.line_height + 8 + font.line_height
  if has_data then total_h = total_h + 12 + bar_h + 12 + detail_font.line_height end
  local y = c.y + math.max(0, (c.h - total_h) / 2)

  G.text(ctx, g, c.x, y, T(ctx, "label.mem"), 16)
  y = y + label_font.line_height + 8

  g:text(round(c.x + c.w / 2), round(y), big,
    {font = font, color = 15, align = "center", valign = "top"})
  if not has_data then
    -- 没读到数就只留一句提示，不画空条和数据行。
    g:text(round(c.x + c.w / 2), round(y + font.line_height + 10), T(ctx, "label.no_data"),
      {font = G.font(ctx, 16), color = 15, align = "center", valign = "top"})
    return
  end
  y = y + font.line_height + 12

  -- 占用条：外框 + 实心填充，两档之间的差值一眼能看出来。
  g:rect(c.x, y, c.w, bar_h, {line_width = 1})
  if value and value > 0 then
    local fill = round((c.w - 2) * value / 100)
    if fill > 0 then
      g:rect(c.x + 1, y + 1, fill, bar_h - 2, {fill = true, color = 15})
    end
  end
  y = y + bar_h + 12

  g:text(round(c.x), round(y), detail,
    {font = detail_font, color = 15, align = "left", valign = "top"})
  local free = (total and used) and (total - used) or nil
  if free then
    local free_text = T(ctx, "label.free", {value = gigabytes(free)})
    G.text(ctx, g, c.x + c.w, y, free_text, 16, 15, "right", c.w / 2)
  end
end

local function footer(ctx, g, s, info, l)
  -- 主界面只留时间与内存；没收到数据时才在底部给出地址和错误，方便排查。
  if info.connected and not info.error then return end
  local y = l.footer_y
  divider(g, l.x0, y, l.inner)
  G.icon(ctx, g, info.connected and "wifi" or "wifi-off", l.x0, y + 12, 18)
  G.text(ctx, g, l.x0 + 24, y + 12, State.address(s), 14, 15, "left", l.inner)
end

local function draw_button(ctx, g, ui, c, selected)
  if not c then return end
  g:rect(c.x, c.y, c.w, c.h, selected and {fill = true, color = 15} or {line_width = 1})
  local ink = selected and 0 or 15
  local text, font = G.fit(ctx, c.label, 16, c.w - 10)
  g:text(round(c.x + c.w / 2), round(c.y + c.h / 2), text,
    {font = font, color = ink, align = "center", valign = "middle"})
  if ui.keyboard and ui.focus == c.id then
    g:line(c.x + 5, c.y + c.h - 4, c.x + c.w - 6, c.y + c.h - 4, {color = ink})
  end
end

local function menu(ctx, g, ui, l)
  local p = menu_box(ctx, ui, l)
  local rows = menu_rows(p, ui)
  local controls = M.controls(ctx, ui, nil, l)
  local by_id = {}
  for _, c in ipairs(controls) do by_id[c.id] = c end
  -- 先擦成纸色，避免菜单压住下面内容后互相透出。
  g:rect(p.x, p.y, p.w, p.h, {fill = true, color = 0})
  g:rect(p.x, p.y, p.w, p.h, {line_width = 2})
  G.text(ctx, g, p.x + 16, rows.close + 8, T(ctx, "menu.title"), 20)
  G.icon(ctx, g, "x", p.x + p.w - 38, rows.close + 8, 22)
  if ui.keyboard and ui.focus == "close" then focus_ring(g, by_id.close) end

  divider(g, p.x + 16, rows.divider, p.w - 32)
  for _, id in ipairs({"connection", "interval"}) do
    local c = by_id[id]
    if c then
      G.icon(ctx, g, id == "connection" and "settings-2" or "refresh-cw", c.x + 12, c.y + 11, 22)
      G.text(ctx, g, c.x + 46, c.y + 11, c.label, 18)
      G.icon(ctx, g, ui.section == id and "chevron-up" or "chevron-down",
        c.x + c.w - 32, c.y + 12, 20)
      if ui.keyboard and ui.focus == id then focus_ring(g, c) end
    end
  end
  if ui.section == "interval" then
    for _, seconds in ipairs(State.intervals) do
      draw_button(ctx, g, ui, by_id["interval:" .. seconds],
        State.get(ctx).interval == seconds)
    end
  elseif ui.section == "connection" and ui.draft then
    G.text(ctx, g, p.x + 16, rows.address, T(ctx, "label.address"), 14)
    local font = G.font(ctx, 18)
    for _, cell in ipairs(address_cells(ctx, p, ui.draft)) do
      local selected = cell.field and ui.digit == cell.index
      if selected then
        g:rect(round(cell.x), round(rows.digits), round(cell.w), 30, {fill = true, color = 15})
      end
      g:text(round(cell.x + cell.w / 2), round(rows.digits + 15), cell.text,
        {font = font, color = selected and 0 or 15, align = "center", valign = "middle"})
      local c = cell.field and by_id["digit:" .. cell.index]
      if c and not selected and ui.keyboard and ui.focus == c.id then focus_ring(g, c) end
    end
    for _, id in ipairs({"decrease", "increase"}) do
      local c = by_id[id]
      g:rect(c.x, c.y, c.w, c.h, {line_width = 1})
      local text, size_font = G.fit(ctx, c.label, 16, c.w - 10)
      g:text(round(c.x + c.w / 2), round(c.y + c.h / 2), text,
        {font = size_font, color = 15, align = "center", valign = "middle"})
      if ui.keyboard and ui.focus == id then focus_ring(g, c) end
    end
  end
end

-- 没有触摸的设备：底部按键提示栏与侧键提示。
local function key_hint_tab(ctx, g, x, base, a, b)
  local font = G.font(ctx, 24)
  g:rect(x, base - 42, 184, 42, {radius = 8, line_width = 2})
  g:rect(x, base - 8, 184, 8, {fill = true, color = 0})
  g:rect(x, base - 10, 2, 10, {fill = true, color = 15})
  g:rect(x + 182, base - 10, 2, 10, {fill = true, color = 15})
  g:rect(x + 91, base - 30, 1, 18, {fill = true, color = 15})
  g:text(x + 46, base - 21, a, {font = font, color = 15, align = "center", valign = "middle"})
  g:text(x + 138, base - 21, b, {font = font, color = 15, align = "center", valign = "middle"})
end

local function key_hints(ctx, g, l)
  if l.pointer then return end
  local keys, font = ctx.input.keys or {}, G.font(ctx, 24)
  local base = l.wm_top
  key_hint_tab(ctx, g, 40, base,
    keys.back and T(ctx, "key.back") or "", keys.ok and T(ctx, "key.ok") or "")
  if keys.left or keys.right then
    key_hint_tab(ctx, g, l.w - 224, base,
      keys.left and T(ctx, "key.left") or "", keys.right and T(ctx, "key.right") or "")
  end
  -- 侧键提示画在机身侧键的位置：竖向中心 y = 245，不随屏幕尺寸计算。
  if keys.up then
    g:text_box(0, 185, 24, 120, T(ctx, "key.up"),
      {font = font, align = "center", valign = "middle", wrap = "char", overflow = "visible"})
  end
  if keys.down then
    g:text_box(l.w - 24, 185, 24, 120, T(ctx, "key.down"),
      {font = font, align = "center", valign = "middle", wrap = "char", overflow = "visible"})
  end
end

local function tip_box(ctx, g, ui, l)
  if not ui.tip then return end
  local width = G.width(ctx, ui.tip, 16) + 24
  g:rect(l.x1 - width, l.body_top, width, 28, {fill = true, color = 15})
  G.text(ctx, g, l.x1 - 12, l.body_top + 6, ui.tip, 16, 0, "right", width - 24)
end

function M.draw(ctx, g, ui, s, info)
  local l = M.layout(ctx)
  local c = M.cells(ctx, l)
  g:clear(0)
  header(ctx, g, info, l)
  clock_cell(ctx, g, l, c[1])
  memory_cell(ctx, g, l, c[2], info)
  footer(ctx, g, s, info, l)
  watermark(ctx, g, l)

  if ui.menu then
    menu(ctx, g, ui, l)
  elseif ui.keyboard then
    for _, ctl in ipairs(M.controls(ctx, ui, s, l)) do
      if ui.focus == ctl.id then focus_ring(g, ctl) end
    end
  end
  tip_box(ctx, g, ui, l)
  key_hints(ctx, g, l)
end

return M
