--!nonstrict
-- The only process-free poller for this plugin. It reads DeepSeek's official
-- account and model endpoints once per refresh interval, then publishes one
-- snapshot on shared state. The bar widget and panel never call the network
-- themselves, so adding a second bar capsule costs no extra requests.

local shared = require("./shared.luau")

local DEFAULT_REFRESH_MINUTES = 10
local DEFAULT_BASE_URL = "https://api.deepseek.com"
local DEFAULT_LOW_BALANCE = 5.0
local HISTORY_FILE = "balance_history.json"
local MAX_HISTORY_POINTS = 288

local state = {
  phase = "loading",
  balance_infos = {},
  models = {},
  updated_at = nil,
  attempted_at = nil,
  api_available = nil,
  latency_ms = nil,
  models_latency_ms = nil,
  error_code = nil,
  error_detail = nil,
  stale = false,
  low_balance = false,
  base_url = nil,
}

local history = {}
local generation = 0
local lastFetchAt = nil
local lowBalanceNotified = false
local lastErrorCode = nil
local lastRefreshRequest = nil

local function apiKey()
  local value = noctalia.getConfig("api_key")
  if type(value) ~= "string" then
    return ""
  end
  return noctalia.string.trim(value)
end

local function baseUrl()
  local value = noctalia.getConfig("base_url")
  if type(value) ~= "string" or value == "" then
    value = DEFAULT_BASE_URL
  end
  return (noctalia.string.trim(value):gsub("/+$", ""))
end

local function refreshMinutes()
  local value = tonumber(noctalia.getConfig("refresh_minutes")) or DEFAULT_REFRESH_MINUTES
  return math.max(1, math.min(1440, value))
end

local function lowBalanceThreshold()
  local value = tonumber(noctalia.getConfig("low_balance_threshold")) or DEFAULT_LOW_BALANCE
  return math.max(0, value)
end

local function publish()
  noctalia.state.set(shared.STATE_KEY, state)
end

local function loadHistory()
  local dir = noctalia.pluginDataDir()
  if not dir then
    return {}
  end
  local content = noctalia.readFile(dir .. "/" .. HISTORY_FILE)
  if not content then
    return {}
  end
  local decoded = noctalia.json.decode(content)
  if type(decoded) ~= "table" then
    return {}
  end
  local points = {}
  for _, point in ipairs(decoded) do
    if type(point) == "table" and tonumber(point.total) ~= nil then
      points[#points + 1] = point
    end
  end
  return points
end

local function saveHistory()
  local dir = noctalia.pluginDataDir()
  if not dir then
    return
  end
  local encoded = noctalia.json.encode(history, false)
  if encoded then
    noctalia.writeFile(dir .. "/" .. HISTORY_FILE, encoded)
  end
  noctalia.state.set(shared.HISTORY_KEY, history)
end

local function recordBalance(infos)
  local primary = infos and infos[1]
  if not primary or tonumber(primary.total_balance) == nil then
    return
  end
  local now = os.time()
  local point = {
    t = now,
    currency = primary.currency,
    total = primary.total_balance,
    granted = primary.granted_balance,
    topped_up = primary.topped_up_balance,
  }
  local last = history[#history]
  if last and last.t == now and last.currency == primary.currency then
    history[#history] = point
  else
    history[#history + 1] = point
  end
  while #history > MAX_HISTORY_POINTS do
    table.remove(history, 1)
  end
  saveHistory()
end

local function apiErrorMessage(body)
  local parsed = noctalia.json.decode(body or "")
  if type(parsed) == "table" and type(parsed.error) == "table" then
    local message = parsed.error.message
    if type(message) == "string" and message ~= "" then
      return message
    end
  end
  return nil
end

local function classifyFailure(result)
  if not result or not result.ok then
    return "transport", "request failed"
  end
  local status = tonumber(result.status) or 0
  if status == 401 or status == 403 then
    return "invalid_key", "HTTP " .. status
  elseif status == 429 then
    return "rate_limited", "HTTP 429"
  elseif status >= 500 then
    return "server", "HTTP " .. status
  elseif status == 0 then
    return "transport", "request failed"
  end
  local detail = apiErrorMessage(result.body) or ("HTTP " .. status)
  return "http", detail
end

local function parseBalance(parsed)
  local infos = parsed.balance_infos
  if type(infos) ~= "table" then
    return nil, "no_balance"
  end
  local out = {}
  for _, info in ipairs(infos) do
    if type(info) == "table" and info.currency ~= nil then
      local total = tonumber(info.total_balance)
      if total == nil then
        return nil, "no_balance"
      end
      out[#out + 1] = {
        currency = tostring(info.currency),
        total_balance = total,
        granted_balance = tonumber(info.granted_balance) or 0,
        topped_up_balance = tonumber(info.topped_up_balance) or 0,
      }
    end
  end
  if #out == 0 then
    return nil, "no_balance"
  end
  return out
end

local function stringList(value)
  local out = {}
  if type(value) == "table" then
    for _, item in ipairs(value) do
      if type(item) == "string" and item ~= "" then
        out[#out + 1] = item
      end
    end
  end
  return out
end

local function parseModels(parsed)
  local data = parsed.data
  if type(data) ~= "table" then
    return nil, "no_models"
  end
  local out = {}
  for _, model in ipairs(data) do
    if type(model) == "table" and model.id ~= nil then
      local effort = type(model.effort) == "table" and model.effort or {}
      out[#out + 1] = {
        id = tostring(model.id),
        name = tostring(model.name or model.id),
        owned_by = tostring(model.owned_by or ""),
        context_window = tonumber(model.context_window),
        max_output_tokens = tonumber(model.max_output_tokens),
        input_modalities = stringList(model.input_modalities),
        output_modalities = stringList(model.output_modalities),
        effort_levels = stringList(effort.supported_levels),
        default_effort = type(effort.default_level) == "string" and effort.default_level or nil,
      }
    end
  end
  if #out == 0 then
    return nil, "no_models"
  end
  return out
end

local function request(path, onDone)
  local key = apiKey()
  local started = noctalia.nowMs()
  local done = false

  local function finish(result)
    if done then
      return
    end
    done = true
    result.latency_ms = noctalia.nowMs() - started
    onDone(result)
  end

  local accepted = noctalia.http({
    url = baseUrl() .. path,
    method = "GET",
    headers = {
      "Authorization: Bearer " .. key,
      "Accept: application/json",
    },
  }, function(res)
    finish({
      ok = res.ok == true,
      status = tonumber(res.status) or 0,
      body = res.body or "",
    })
  end)

  if not accepted then
    finish({
      ok = false,
      status = 0,
      body = "",
    })
  end
end

local function finalize(results, thisGeneration)
  if thisGeneration ~= generation then
    return
  end

  local now = os.time()
  local nextState = {
    phase = "ready",
    balance_infos = state.balance_infos or {},
    models = state.models or {},
    updated_at = state.updated_at,
    attempted_at = now,
    api_available = state.api_available,
    latency_ms = state.latency_ms,
    models_latency_ms = state.models_latency_ms,
    error_code = nil,
    error_detail = nil,
    stale = false,
    low_balance = state.low_balance == true,
    base_url = baseUrl(),
  }

  local errors = {}
  local balanceOk = false
  local modelsOk = false

  local balanceResult = results.balance
  if balanceResult and balanceResult.ok and balanceResult.status == 200 then
    local parsed = noctalia.json.decode(balanceResult.body)
    if type(parsed) == "table" then
      local infos, parseError = parseBalance(parsed)
      if infos then
        nextState.balance_infos = infos
        nextState.api_available = parsed.is_available ~= false
        nextState.latency_ms = balanceResult.latency_ms
        balanceOk = true
      else
        errors[#errors + 1] = { code = parseError or "parse", detail = "balance payload" }
      end
    else
      errors[#errors + 1] = { code = "parse", detail = "balance payload" }
    end
  else
    local code, detail = classifyFailure(balanceResult)
    errors[#errors + 1] = { code = code, detail = detail }
  end

  local modelsResult = results.models
  if modelsResult and modelsResult.ok and modelsResult.status == 200 then
    local parsed = noctalia.json.decode(modelsResult.body)
    if type(parsed) == "table" then
      local models, parseError = parseModels(parsed)
      if models then
        nextState.models = models
        nextState.models_latency_ms = modelsResult.latency_ms
        if not balanceOk then
          nextState.api_available = true
        end
        modelsOk = true
      else
        errors[#errors + 1] = { code = parseError or "parse", detail = "models payload" }
      end
    else
      errors[#errors + 1] = { code = "parse", detail = "models payload" }
    end
  else
    local code, detail = classifyFailure(modelsResult)
    errors[#errors + 1] = { code = code, detail = detail }
  end

  if balanceOk then
    recordBalance(nextState.balance_infos)
    nextState.updated_at = now
  elseif modelsOk then
    nextState.updated_at = now
  end

  if #errors > 0 then
    nextState.error_code = errors[1].code
    nextState.error_detail = errors[1].detail
    nextState.stale = true
    if balanceOk or modelsOk or #nextState.balance_infos > 0 or #nextState.models > 0 then
      nextState.phase = "partial"
    else
      nextState.phase = "error"
    end
  end

  local primary = nextState.balance_infos[1]
  if balanceOk and primary then
    local threshold = lowBalanceThreshold()
    local low = primary.total_balance < threshold
    nextState.low_balance = low
    if low and not lowBalanceNotified and noctalia.getConfig("notify_low_balance") ~= false then
      lowBalanceNotified = true
      noctalia.notify(
        noctalia.tr("notify.low_title"),
        noctalia.tr("notify.low_body", {
          balance = shared.formatMoney(primary.total_balance, primary.currency),
          threshold = shared.formatMoney(threshold, primary.currency),
        })
      )
    elseif not low then
      lowBalanceNotified = false
    end
  end

  if nextState.error_code == "invalid_key" and lastErrorCode ~= "invalid_key" then
    noctalia.notifyError(noctalia.tr("notify.error_title"), noctalia.tr("error.invalid_key"))
  end
  lastErrorCode = nextState.error_code

  state = nextState
  publish()
end

local function fetch(reason)
  local requestTime = noctalia.nowMs()
  if reason == "enable" and lastFetchAt ~= nil and requestTime - lastFetchAt < 5000 then
    return
  end
  lastFetchAt = requestTime

  local key = apiKey()
  if key == "" then
    state = {
      phase = "unconfigured",
      balance_infos = {},
      models = {},
      updated_at = nil,
      attempted_at = os.time(),
      api_available = nil,
      latency_ms = nil,
      models_latency_ms = nil,
      error_code = nil,
      error_detail = nil,
      stale = false,
      low_balance = false,
      base_url = baseUrl(),
    }
    lastErrorCode = nil
    lowBalanceNotified = false
    publish()
    return
  end

  generation += 1
  local thisGeneration = generation
  state = {
    phase = state.updated_at and "refreshing" or "loading",
    balance_infos = state.balance_infos or {},
    models = state.models or {},
    updated_at = state.updated_at,
    attempted_at = state.attempted_at,
    api_available = state.api_available,
    latency_ms = state.latency_ms,
    models_latency_ms = state.models_latency_ms,
    error_code = nil,
    error_detail = nil,
    stale = state.stale,
    low_balance = state.low_balance == true,
    base_url = baseUrl(),
  }
  publish()

  local results = {}
  local remaining = 2

  local function complete(kind, result)
    if thisGeneration ~= generation then
      return
    end
    results[kind] = result
    remaining -= 1
    if remaining == 0 then
      finalize(results, thisGeneration)
    end
  end

  request("/user/balance", function(result)
    complete("balance", result)
  end)
  request("/models", function(result)
    complete("models", result)
  end)
end

local function configure()
  noctalia.setUpdateInterval(refreshMinutes() * 60 * 1000)
end

function update()
  fetch("timer")
end

function onIpc(event, _payload)
  if event == "refresh" or event == "check" then
    fetch("ipc")
  end
end

function onConfigChanged()
  configure()
  fetch("config")
end

function onEnable()
  configure()
  fetch("enable")
end

configure()
history = loadHistory()
noctalia.state.set(shared.HISTORY_KEY, history)
lastRefreshRequest = noctalia.state.get(shared.REFRESH_KEY)

noctalia.state.watch(shared.REFRESH_KEY, function(value)
  if value ~= nil and value ~= lastRefreshRequest then
    lastRefreshRequest = value
    fetch("request")
  end
end)

fetch("start")
