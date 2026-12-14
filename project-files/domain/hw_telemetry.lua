-- 数据解析：既认 LibreHardwareMonitor 的 /data.json（Windows），
-- 也认 Mac 采集脚本发出的紧凑 JSON（cpu/gpu/ram/vram 四组）。
local M = {}

local function finite(v)
  return type(v) == "number" and v == v and math.abs(v) < math.huge
end

local function number(v)
  if finite(v) then return v end
  if type(v) ~= "string" then return nil end
  local token = v:match("^%s*([%+%-]?[%d%.,]+)")
  if not token then return nil end
  if token:find("%.") then token = token:gsub(",", "")
  else token = token:gsub(",", ".") end
  local n = tonumber(token)
  return finite(n) and n or nil
end

local function pct(v)
  local n = number(v)
  if not n then return nil end
  return math.max(0, math.min(100, n))
end

local function temp(v)
  local n = number(v)
  if not n then return nil end
  if n < -40 or n > 200 then return nil end
  return n
end

local function mb(v)
  local n = number(v)
  if not n or n < 0 then return nil end
  local unit = type(v) == "string" and v:upper() or ""
  if unit:find("GB", 1, true) or unit:find("GIB", 1, true) then return n * 1024 end
  if unit:find("KB", 1, true) or unit:find("KIB", 1, true) then return n / 1024 end
  return n
end

function M.normalize(body)
  if type(body) ~= "string" or #body == 0 then error("empty_response") end
  if #body > 262144 then error("response_too_large") end
  local cleaned = body:gsub("^\239\187\191", ""):gsub("^%s+", "")
  if cleaned:sub(1, 1) == "{" or cleaned:sub(1, 1) == "[" then return cleaned end
  if cleaned:sub(1, 2) == "\31\139" then error("gzip_not_supported") end
  local out, pos = {}, 1
  -- 有的固件 HTTP 客户端把分块传输的框架也交给应用；正常宿主已经拆掉。
  for _ = 1, 8192 do
    local eol = cleaned:find("\n", pos, true)
    if not eol then error("invalid_chunk") end
    local size = tonumber(cleaned:sub(pos, eol - 1):match("^%s*(%x+)"), 16)
    if not size then error("invalid_chunk") end
    if size == 0 then return table.concat(out) end
    local last = eol + size
    if last > #cleaned then error("truncated_chunk") end
    out[#out + 1] = cleaned:sub(eol + 1, last)
    pos = last + 1
    if cleaned:sub(pos, pos + 1) == "\r\n" then pos = pos + 2
    elseif cleaned:sub(pos, pos) == "\n" then pos = pos + 1
    else error("invalid_chunk_end") end
  end
  error("too_many_chunks")
end

-- ── 紧凑格式（Mac 采集脚本） ───────────────────────────────────────────

local function sub(tree, ...)
  for _, name in ipairs({...}) do
    if type(tree[name]) == "table" then return tree[name] end
  end
end

local function pick(t, keys)
  if type(t) ~= "table" then return nil end
  for _, k in ipairs(keys) do
    local v = t[k]
    if finite(v) then return v end
    local n = number(v)
    if n then return n end
  end
end

local function text(t, keys)
  if type(t) ~= "table" then return nil end
  for _, k in ipairs(keys) do
    local v = t[k]
    if type(v) == "string" and v ~= "" then return v end
  end
end

local function compact(tree)
  local cpu, gpu = sub(tree, "cpu", "CPU"), sub(tree, "gpu", "GPU")
  local ram = sub(tree, "ram", "RAM", "memory", "Memory")
  local vram = sub(tree, "vram", "VRAM", "gpu_mem", "gpuMem")
  local r = {}
  if cpu then
    r.cpuTemp = temp(pick(cpu, {"temp_c", "temp", "temperature", "cpuTemp"}))
    r.cpuLoad = pct(pick(cpu, {"load_pct", "load", "usage", "usage_pct", "cpuLoad"}))
    r.cpuModel = text(cpu, {"model", "name", "brand"})
  end
  if gpu then
    r.gpuTemp = temp(pick(gpu, {"temp_c", "temp", "temperature", "gpuTemp"}))
    r.gpuLoad = pct(pick(gpu, {"load_pct", "load", "usage", "usage_pct", "gpuLoad"}))
    r.gpuModel = text(gpu, {"model", "name", "brand"})
  end
  if ram then
    r.ramUsed = mb(pick(ram, {"used_mb", "used", "usedMB"}))
    r.ramTotal = mb(pick(ram, {"total_mb", "total", "totalMB"}))
    r.ramAvail = mb(pick(ram, {"avail_mb", "available_mb", "free_mb", "avail", "free"}))
  end
  if vram then
    r.gpuMemUsed = mb(pick(vram, {"used_mb", "used", "usedMB"}))
    r.gpuMemTotal = mb(pick(vram, {"total_mb", "total", "totalMB"}))
    r.gpuMemFree = mb(pick(vram, {"free_mb", "free", "avail_mb", "avail"}))
  end
  if r.ramUsed == nil and r.ramTotal and r.ramAvail then
    r.ramUsed = r.ramTotal - r.ramAvail
  end
  if r.ramAvail == nil and r.ramTotal and r.ramUsed then
    r.ramAvail = r.ramTotal - r.ramUsed
  end
  if r.ramTotal == nil and r.ramUsed and r.ramAvail then
    r.ramTotal = r.ramUsed + r.ramAvail
  end
  if r.gpuMemTotal == nil and r.gpuMemUsed and r.gpuMemFree then
    r.gpuMemTotal = r.gpuMemUsed + r.gpuMemFree
  end
  if r.gpuMemUsed == nil and r.gpuMemTotal and r.gpuMemFree then
    r.gpuMemUsed = r.gpuMemTotal - r.gpuMemFree
  end
  local any = r.cpuTemp or r.cpuLoad or r.gpuTemp or r.gpuLoad
    or r.ramUsed or r.ramTotal or r.gpuMemUsed or r.gpuMemTotal
  if not any then error("no_sensors") end
  -- 采集脚本只报主机名时，用它替代缺失的型号。
  local host = text(tree, {"host", "hostname", "machine"})
  if host then
    r.cpuModel = r.cpuModel or host
    r.host = host
  end
  return r
end

-- ── LibreHardwareMonitor 树形格式（Windows） ───────────────────────────

local function mb_value(v)
  local n = number(v)
  if not n or n < 0 then return nil end
  local unit = type(v) == "string" and v:upper() or ""
  if unit:find("GB", 1, true) or unit:find("GIB", 1, true) then return n * 1024 end
  if unit:find("KB", 1, true) or unit:find("KIB", 1, true) then return n / 1024 end
  return n
end

-- 传感器名字在版本与语言之间会变，比较前先归一化。
local function norm_name(v)
  local s = tostring(v or ""):lower()
  s = s:gsub("[()%[%]%.,:;%/\\_%-]+", " ")
  s = s:gsub("%s+", " ")
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function is_percent(value)
  return type(value) == "string" and value:find("%%") ~= nil
end

local function family(id)
  id = tostring(id or ""):lower()
  if id:find("/intelcpu/", 1, true) or id:find("/amdcpu/", 1, true)
    or id:find("/cpu/", 1, true) then return "cpu" end
  if id:find("/gpu", 1, true) then return "gpu" end
  if id:find("/ram", 1, true) or id:find("/memory", 1, true)
    or id:find("/dimm", 1, true) then return "ram" end
end

local function device_id(id)
  return type(id) == "string" and id:match("^(/[^/]+/[^/]+)") or nil
end

local function sensor_type(n, inherited)
  local t = tostring(n.Type or inherited or ""):lower()
  if t:find("temperature", 1, true) then return "temperature" end
  if t:find("load", 1, true) then return "load" end
  if t:find("data", 1, true) then return "data" end
  local id = tostring(n.SensorId or ""):lower()
  if id:find("/temperature/", 1, true) then return "temperature" end
  if id:find("/load/", 1, true) then return "load" end
  local v = tostring(n.Value or "")
  if v:find("°C", 1, true) then return "temperature" end
  if v:find("%%") then return "load" end
  return t
end

local function lhm(tree)
  local sensors, count = {}, 0
  local function walk(n, ancestors, inherited, depth)
    if type(n) ~= "table" then return end
    if depth > 48 then error("tree_too_deep") end
    count = count + 1
    if count > 12000 then error("too_many_nodes") end
    local name = n.Text or n.Name
    local typ = sensor_type(n, inherited)
    local image = tostring(n.ImageURL or ""):lower()
    local hw = image:find("cpu", 1, true) and "cpu"
      or image:find("nvidia", 1, true) and "gpu"
      or image:find("ati", 1, true) and "gpu"
      or image:find("gpu", 1, true) and "gpu"
    local next_ancestors = ancestors
    if name and not n.SensorId and hw then
      next_ancestors = {cpu = ancestors.cpu, gpu = ancestors.gpu}
      next_ancestors[hw] = name
    end
    if n.SensorId then
      sensors[#sensors + 1] = {
        id = n.SensorId, device = device_id(n.SensorId), family = family(n.SensorId),
        name = tostring(name or ""), type = typ, value = n.Value,
        model = next_ancestors[family(n.SensorId) or ""],
      }
    end
    local children = n.Children or n.Hardware or n.Sensors
    if type(children) == "table" then
      for _, item in ipairs(children) do walk(item, next_ancestors, typ, depth + 1) end
    elseif not name and not n.SensorId then
      for _, item in ipairs(n) do walk(item, next_ancestors, inherited, depth + 1) end
    end
  end
  walk(tree, {}, nil, 0)
  local chosen = {}
  for _, s in ipairs(sensors) do
    if s.family and not chosen[s.family] and number(s.value) ~= nil then
      chosen[s.family] = s.device
    end
  end
  local function find(fam, typ, names, fallback, opts)
    opts = opts or {}
    local wanted = {}
    for i, name in ipairs(names) do wanted[i] = norm_name(name) end
    local function pass(restrict, exact_only)
      local best, score = nil, -1
      for _, s in ipairs(sensors) do
        if s.family == fam and (not typ or s.type == typ)
          and (not restrict or s.device == chosen[fam]) then
          local skip = opts.exclude_percent and is_percent(s.value)
          if not skip and number(s.value) ~= nil then
            local n = norm_name(s.name)
            local rank = -1
            for i = 1, #wanted do
              if n == wanted[i] then rank = #names - i + 1; break end
            end
            if rank < 0 and not exact_only then
              for i = 1, #wanted do
                if wanted[i] ~= "" and n:find(wanted[i], 1, true) then
                  rank = #names - i + 1; break
                end
              end
            end
            if rank < 0 and fallback and not exact_only then rank = 0 end
            if rank > score then best, score = s, rank end
          end
        end
      end
      return best
    end
    -- 先精确名字，再包含匹配，并优先该器件的主设备。
    return pass(true, true) or pass(false, true)
      or pass(true, false) or pass(false, false)
  end
  local r = {}
  local cpu = find("cpu", "temperature",
    {"CPU Package", "Core (Tctl/Tdie)", "Core Max", "CPU Core Max", "Core Average"}, true)
  local gpu = find("gpu", "temperature", {"GPU Core", "GPU Hot Spot"}, true)
  local cpu_load = find("cpu", "load", {"CPU Total", "CPU Total Load"})
  local gpu_load = find("gpu", "load", {"GPU Core", "GPU D3D 3D", "GPU Total"})
  if cpu then r.cpuTemp = temp(cpu.value) end
  if gpu then r.gpuTemp = temp(gpu.value) end
  if cpu_load then r.cpuLoad = pct(cpu_load.value) end
  if gpu_load then r.gpuLoad = pct(gpu_load.value) end
  for _, s in ipairs(sensors) do
    if s.device == chosen[s.family] and s.model then
      if s.family == "cpu" then r.cpuModel = s.model end
      if s.family == "gpu" then r.gpuModel = s.model end
    end
  end
  for _, item in ipairs({
    {"gpuMemUsed", "gpu", {"GPU Memory Used", "GPU Memory Dedicated",
      "D3D Dedicated Memory Used", "GPU Dedicated Memory Used", "Memory Used"}},
    {"gpuMemTotal", "gpu", {"GPU Memory Total", "D3D Dedicated Memory Total",
      "GPU Dedicated Memory Total", "Memory Total"}},
    {"gpuMemFree", "gpu", {"GPU Memory Free", "D3D Dedicated Memory Free",
      "GPU Dedicated Memory Free", "Memory Free"}},
    {"ramUsed", "ram", {"Memory Used", "Physical Memory Used", "Used Memory",
      "Total Memory Used"}},
    {"ramAvail", "ram", {"Memory Available", "Physical Memory Available",
      "Available Memory", "Free Memory"}},
    {"ramTotal", "ram", {"Memory Total", "Physical Memory Total",
      "Total Physical Memory", "Total Memory"}},
  }) do
    -- 容量字段按名字匹配：盲目的后备匹配会让「已用」冒充「总量」，
    -- 也可能把电压、频率、风扇读数写进字节字段。
    local s = find(item[2], "data", item[3], false, {exclude_percent = true})
      or find(item[2], nil, item[3], false, {exclude_percent = true})
    if s then r[item[1]] = mb_value(s.value) end
  end
  if r.ramUsed == nil and r.ramTotal and r.ramAvail then
    r.ramUsed = r.ramTotal - r.ramAvail
  end
  if r.ramAvail == nil and r.ramTotal and r.ramUsed then
    r.ramAvail = r.ramTotal - r.ramUsed
  end
  if r.ramTotal == nil and r.ramUsed and r.ramAvail then
    r.ramTotal = r.ramUsed + r.ramAvail
  end
  if r.gpuMemTotal == nil and r.gpuMemUsed and r.gpuMemFree then
    r.gpuMemTotal = r.gpuMemUsed + r.gpuMemFree
  end
  if r.gpuMemUsed == nil and r.gpuMemTotal and r.gpuMemFree then
    r.gpuMemUsed = r.gpuMemTotal - r.gpuMemFree
  end
  if r.cpuTemp == nil and r.cpuLoad == nil and r.gpuTemp == nil and r.gpuLoad == nil
    and r.ramUsed == nil and r.ramAvail == nil and r.ramTotal == nil
    and r.gpuMemUsed == nil and r.gpuMemTotal == nil then error("no_sensors") end
  return r
end

function M.decode(body, ctx)
  local tree, err = ctx.json:decode(M.normalize(body))
  if type(tree) ~= "table" then error(err or "invalid_tree") end
  if type(tree.cpu) == "table" or type(tree.gpu) == "table"
    or type(tree.ram) == "table" or type(tree.memory) == "table"
    or type(tree.vram) == "table" then
    return compact(tree)
  end
  return lhm(tree)
end

return M
