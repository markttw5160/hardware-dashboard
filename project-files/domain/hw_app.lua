-- 应用逻辑：按键、触摸、菜单与设置。
local State = require("domain.hw_state")
local View = require("domain.hw_view")
local Graphics = require("domain.hw_graphics")
local M = {}

-- 界面局部状态（不存档）：菜单开合、展开的分区、焦点、地址草稿。
local ui
local first_draw
local clock_timer

-- 钟面每到整分重画一次：定时到下一分钟，醒来再对一次。
local function schedule_clock(ctx)
  if clock_timer then pcall(function() clock_timer:cancel() end) end
  local t = ctx.clock:now()
  local wait = t and t.valid and (60 - (t.second or 0)) * 1000 or 60000
  clock_timer = ctx:after(wait, function(ctx)
    clock_timer = nil
    ctx:invalidate()
    schedule_clock(ctx)
  end)
end

local function ui_state(ctx)
  if not ui then
    ui = {menu = false, section = nil, focus = "menu", keyboard = false,
      digit = nil, draft = nil, section_focus = nil, tip = nil, tip_timer = nil}
  end
  return ui
end

function M.start(ctx)
  ui, first_draw = nil, false
  State.clear()
  State.get(ctx)
  ui_state(ctx).focus = "menu"
  -- 首帧要用到几个字号，先各打开一次，避免 on_draw 超预算。
  ctx.budget:extend()
  Graphics.preload(ctx, {14, 16, 18, 20, 24, 34, 48, 58, 72})
  if State.get(ctx).interval > 0 then State.refresh(ctx) end
  schedule_clock(ctx)
  ctx:invalidate()
end

local function close_menu(ctx)
  local u = ui_state(ctx)
  -- 离开连接分区时提交草稿（只有收起或关闭菜单才生效）。
  if u.section == "connection" and u.draft then
    State.apply_address(ctx, u.draft)
  end
  u.menu, u.section, u.draft, u.digit = false, nil, nil, nil
  u.section_focus = nil
  u.focus = "menu"
end

local function open_menu(ctx)
  local u = ui_state(ctx)
  u.menu, u.section, u.draft, u.digit = true, nil, nil, nil
  u.focus = "connection"
end

local function toggle_section(ctx, target)
  local u, s = ui_state(ctx), State.get(ctx)
  if u.section == "connection" and u.draft and target ~= "connection" then
    State.apply_address(ctx, u.draft)
  end
  if u.section == target then
    -- 收起就是确认：把改过的地址应用上。
    if target == "connection" and u.draft then State.apply_address(ctx, u.draft) end
    u.section, u.draft, u.digit = nil, nil, nil
    u.focus = target
  else
    u.section_focus = target
    u.section, u.digit = target, nil
    if target == "connection" then
      local ip = s.ip
      u.draft = {ip = {ip[1], ip[2], ip[3], ip[4]}, port = s.port}
      -- 默认选中第一位，打开就能直接调。
      u.digit = 1
      u.focus = "digit:1"
      return
    end
    u.focus = target
  end
end

local function action(ctx, id)
  local u = ui_state(ctx)
  if id == "menu" then open_menu(ctx)
  elseif id == "close" then close_menu(ctx)
  elseif id == "refresh" then State.refresh(ctx)
  elseif id == "connection" or id == "interval" then toggle_section(ctx, id)
  elseif id == "increase" or id == "decrease" then
    if u.draft then
      local index = u.digit or 1
      local _, moved = State.edit_digit(u.draft, index, id == "increase" and 1 or -1)
      u.digit, u.focus = moved, "digit:" .. moved
    end
  elseif id:match("^digit:") then
    u.digit, u.focus = tonumber(id:sub(7)), id
  elseif id:match("^interval:") then
    State.apply_interval(ctx, tonumber(id:sub(10)))
    u.focus = id
  else return false end
  ctx:invalidate()
  return true
end

-- 方向键在控件之间移动焦点：选主方向最近的一个，次要方向加权。
local function move_focus(ctx, name)
  local u, s = ui_state(ctx), State.get(ctx)
  local controls, current = View.controls(ctx, u, s), nil
  if #controls == 0 then return end
  for _, c in ipairs(controls) do if c.id == u.focus then current = c; break end end
  if not current then u.focus = controls[1].id; return end
  local cx, cy = current.x + current.w / 2, current.y + current.h / 2
  local best, score
  for _, c in ipairs(controls) do
    local dx, dy = c.x + c.w / 2 - cx, c.y + c.h / 2 - cy
    local major = (name == "left" and -dx) or (name == "right" and dx)
      or (name == "up" and -dy) or dy
    local minor = (name == "left" or name == "right") and math.abs(dy) or math.abs(dx)
    if c.id ~= current.id and major > 2 then
      local distance = major + minor * 3
      if not score or distance < score then best, score = c, distance end
    end
  end
  if best then u.focus = best.id
  else
    -- 同一行里没有空间候选时按顺序循环，只有上/下键的机型也能走遍每个控件。
    for i, c in ipairs(controls) do
      if c.id == u.focus then
        u.focus = controls[i % #controls + 1].id
        break
      end
    end
  end
end

-- 返回层：数字位 → 分区 → 菜单 → 最外层交给系统。
local function back(ctx)
  local u = ui_state(ctx)
  if u.section then
    -- 返回 = 收起分区；地址按「收起即生效」处理，不让改动白白丢掉。
    if u.section == "connection" and u.draft then
      State.apply_address(ctx, u.draft)
    end
    local focus = u.section_focus
    u.section, u.draft, u.digit, u.section_focus = nil, nil, nil, nil
    u.focus = focus or "connection"
    ctx:invalidate()
    return true
  end
  if u.menu then
    close_menu(ctx)
    ctx:invalidate()
    return true
  end
  return false
end

-- 没有确定键的机型（如 X4 Pro 只有上/下/返回）：上/下直接调刷新间隔，
-- 这样按键也有真实的可见变化，触摸负责打开菜单和改地址。
local function cycle_interval(ctx, delta)
  local s = State.get(ctx)
  local index = 1
  for i, value in ipairs(State.intervals) do
    if value == s.interval then index = i; break end
  end
  local next_index = (index - 1 + delta) % #State.intervals + 1
  State.apply_interval(ctx, State.intervals[next_index])
end

local function key(ctx, ev)
  local name, u = ev.key, ui_state(ctx)
  if name == "back" then
    if ev.phase ~= "up" then return true end
    return back(ctx)
  end
  if ev.phase ~= "down" then return true end
  u.keyboard, u.tip = true, nil
  local keys = ctx.input.keys or {}
  if name == "ok" then
    -- 焦点在地址的某一位上：按确定就跳到下方的加减按钮，键盘才能继续往下走。
    if u.focus and u.focus:match("^digit:") and u.draft then
      u.focus = "decrease"
      ctx:invalidate()
      return true
    end
    return action(ctx, u.focus or "menu")
  end
  if name ~= "up" and name ~= "down" and name ~= "left" and name ~= "right" then
    return false
  end
  -- 焦点在地址的某一位上：上下调数值、左右换位。
  if u.draft and u.focus and u.focus:match("^digit:") then
    local index = tonumber(u.focus:sub(7)) or 1
    if name == "up" or name == "down" then
      local _, moved = State.edit_digit(u.draft, index, name == "up" and 1 or -1)
      u.digit, u.focus = moved, "digit:" .. moved
    else
      local chars = State.characters(u.draft)
      local next_index = State.next_digit(chars, index, name == "left" and -1 or 1)
      u.digit, u.focus = next_index, "digit:" .. next_index
    end
    ctx:invalidate()
    return true
  end
  if not keys.ok and not u.menu and (name == "up" or name == "down") then
    cycle_interval(ctx, name == "up" and -1 or 1)
    return true
  end
  move_focus(ctx, name)
  ctx:invalidate()
  return true
end

local function pointer(ctx, ev)
  if ev.phase ~= "up" then return false end
  local gesture = ev.gesture
  if gesture ~= "tap" and gesture ~= "long" then return false end
  local u, s = ui_state(ctx), State.get(ctx)
  u.keyboard, u.tip = false, nil
  local control = View.hit(ctx, u, s, ev.x, ev.y)
  if not control then return false end
  if gesture == "long" then
    u.tip = control.label
    -- 提示两秒后自己消失，不用每秒唤醒一次。
    if u.tip_timer then pcall(function() u.tip_timer:cancel() end) end
    u.tip_timer = ctx:after(2000, function(ctx)
      if ui then ui.tip, ui.tip_timer = nil, nil end
      ctx:invalidate()
    end)
    ctx:invalidate()
    return true
  end
  return action(ctx, control.id)
end

function M.input(ctx, ev)
  if ev.type == "key" then return key(ctx, ev) end
  if ev.type == "pointer" then return pointer(ctx, ev) end
  return false
end

function M.draw(ctx, g)
  local s = State.get(ctx)
  -- 首帧要栅格化很多字形，先放宽预算，避免首次打开被时间预算中断。
  if not first_draw then
    first_draw = true
    ctx.budget:extend()
  end
  View.draw(ctx, g, ui_state(ctx), s, State.info(ctx, s))
end

function M.leave(ctx)
  State.leave(ctx)
  Graphics.dispose()
  View.reset()
  if clock_timer then pcall(function() clock_timer:cancel() end) end
  clock_timer = nil
  ui, first_draw = nil, false
end

return M
