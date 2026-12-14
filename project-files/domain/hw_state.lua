-- 设置存 ctx.state.hw（宿主自动存档）；请求状态只在本次会话内存里。
local Telemetry = require("domain.hw_telemetry")
local M = {}

M.intervals = {1, 3, 5, 10, 30, 0}

local job, timer
local last, last_ms, last_time
local connected, loading, error_key, error_status

local function contains(t, v)
  for _, item in ipairs(t) do if item == v then return true end end
  return false
end

local function millis(ctx) return ctx.clock:millis() end

function M.get(ctx)
  local s = ctx.state.hw
  if type(s) ~= "table" or s.schema ~= 6 then
    local old = type(s) == "table" and s or {}
    s = {
      schema = 6,
      interval = contains(M.intervals, old.interval) and old.interval or 5,
      ip = {192, 168, 1, 100}, port = 8085,
    }
    if type(old.ip) == "table" and #old.ip == 4 then
      for i = 1, 4 do s.ip[i] = old.ip[i] end
    end
    if tonumber(old.port) then s.port = math.floor(tonumber(old.port)) end
    ctx.state.hw = s
  end
  for i = 1, 4 do
    s.ip[i] = math.max(0, math.min(255, math.floor(tonumber(s.ip[i]) or 0)))
  end
  s.port = math.max(1, math.min(65535, math.floor(tonumber(s.port) or 8085)))
  return s
end

-- 运行时状态：只读，不写回存档。
function M.info(ctx, s)
  local now = millis(ctx)
  local stale = last_ms ~= nil and s.interval > 0
    and now - last_ms > math.max(s.interval * 2500, 10000)
  return {
    last = last, last_ms = last_ms, last_time = last_time,
    connected = connected, loading = loading, stale = stale,
    error = error_key, status = error_status, now = now,
  }
end

function M.address(s)
  return table.concat(s.ip, ".") .. ":" .. s.port
end

function M.clear()
  last, last_ms, last_time = nil, nil, nil
  connected, loading, error_key, error_status = false, false, nil, nil
end

local function clear_timer()
  if timer then
    pcall(function() timer:cancel() end)
    timer = nil
  end
end

function M.stop()
  clear_timer()
  if job then
    pcall(function() job:cancel() end)
    job = nil
  end
  loading = false
end

local function schedule(ctx, s)
  clear_timer()
  if s.interval <= 0 then return end
  local wait = error_key and math.max(3, s.interval) * 1000 or s.interval * 1000
  timer = ctx:after(wait, function(ctx)
    timer = nil
    M.refresh(ctx)
  end)
end

local function accept(ctx, r)
  last, last_ms = r, millis(ctx)
  connected, loading, error_key, error_status = true, false, nil, nil
  local t = ctx.clock:now()
  if t and t.valid then
    local hour = t.hour12 and ((t.hour + 11) % 12 + 1) or t.hour
    last_time = string.format("%02d:%02d", hour, t.minute)
  else last_time = nil end
end

function M.refresh(ctx)
  local s = M.get(ctx)
  if job then return false end
  if not ctx.net then
    connected, loading, error_key = false, false, "no_net"
    ctx:invalidate()
    return false
  end
  loading, error_key, error_status = true, nil, nil
  -- 间隔 5 分钟以上时放宽 Wi-Fi 保持时间；关闭自动刷新时取完即断，最省电。
  if ctx.net.keep_wifi then
    if s.interval >= 300 then ctx.net:keep_wifi(s.interval * 1000 + 60000)
    elseif s.interval <= 0 then ctx.net:keep_wifi(0) end
  end
  local req, err = ctx.net:request({
    url = "http://" .. M.address(s) .. "/data.json",
    timeout_ms = 8000,
  }, function(ctx, res)
    job = nil
    loading = false
    if res.ok and res.status == 200 and type(res.body) == "string" then
      local ok, data = pcall(Telemetry.decode, res.body, ctx)
      if ok then accept(ctx, data)
      else
        local msg = tostring(data)
        connected = false
        error_key = msg:find("no_sensors", 1, true) and "no_sensors" or "format"
      end
    else
      connected, loading = false, false
      error_status = res.status
      error_key = res.err == "timeout" and "timeout"
        or res.err == "no_network" and "no_network"
        or res.err == "out_of_memory" and "format"
        or (res.status and "http") or "request"
    end
    schedule(ctx, M.get(ctx))
    ctx:invalidate()
  end)
  if not req then
    loading, connected = false, false
    if err == "busy" then
      -- 刚取消的请求还在释放，“忙”时按间隔稍后重试，不当成错误。
      error_key = nil
    else
      error_key = err == "out_of_memory" and "format" or "request"
    end
    schedule(ctx, s)
    ctx:invalidate()
    return false
  end
  job = req
  ctx:invalidate()
  return true
end

-- 改地址：断开旧目标、清空读数，立刻试一次。
function M.apply_address(ctx, draft)
  local s = M.get(ctx)
  if M.address(draft) == M.address(s) then return false end
  M.stop()
  s.ip = {draft.ip[1], draft.ip[2], draft.ip[3], draft.ip[4]}
  s.port = draft.port
  M.clear()
  ctx:save_state()
  M.refresh(ctx)
  return true
end

function M.apply_interval(ctx, value)
  local s = M.get(ctx)
  if not contains(M.intervals, value) or s.interval == value then return false end
  M.stop()
  s.interval = value
  ctx:save_state()
  if value > 0 then M.refresh(ctx) else ctx:invalidate() end
  return true
end

-- 地址编辑：每段数字按实际位数排版，不用补零，看得就是真实地址。
function M.characters(source)
  local chars = {}
  for field = 1, 5 do
    local value = field <= 4 and source.ip[field] or source.port
    local text = tostring(math.floor(value))
    for i = 1, #text do
      chars[#chars + 1] = {text = text:sub(i, i), field = field, power = #text - i}
    end
    if field < 5 then
      chars[#chars + 1] = {text = field == 4 and ":" or ".", field = false}
    end
  end
  return chars
end

function M.edit_digit(draft, index, delta)
  local chars = M.characters(draft)
  local d = chars[index]
  if not d or not d.field then return false, index end
  local before = d.field <= 4 and draft.ip[d.field] or draft.port
  local low = d.field <= 4 and 0 or 1
  local high = d.field <= 4 and 255 or 65535
  local after = math.max(low, math.min(high, before + delta * 10 ^ d.power))
  if d.field <= 4 then draft.ip[d.field] = after else draft.port = after end
  local moved, found = index, false
  for i, ch in ipairs(M.characters(draft)) do
    if ch.field == d.field and ch.power == d.power then moved, found = i, true; break end
  end
  if not found then
    -- 位数变了（例如 100 → 99、9 → 10）：落到同一段的第一位数字上。
    for i, ch in ipairs(M.characters(draft)) do
      if ch.field == d.field then moved = i; break end
    end
  end
  return after ~= before, moved
end

function M.next_digit(chars, index, direction)
  local i = index
  for _ = 1, #chars do
    i = (i - 1 + direction) % #chars + 1
    if chars[i].field then return i end
  end
  return index
end

function M.leave(ctx)
  M.stop()
  M.clear()
end

return M
