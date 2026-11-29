--!nonstrict
-- Bar capsule. The poller owns the network and publishes a snapshot; this entry
-- only chooses what one capsule should show, so every bar can be configured
-- independently.

local shared = require("./shared.luau")

local display = tostring(noctalia.getConfig("display") or "balance")
if display ~= "balance" and display ~= "status" and display ~= "models" then
  display = "balance"
end
local showGlyph = noctalia.getConfig("show_glyph") ~= false

local state = noctalia.state.get(shared.STATE_KEY)

local function phase()
  return type(state) == "table" and state.phase or "loading"
end

local function available()
  if type(state) ~= "table" then
    return false
  end
  return state.api_available ~= false and state.phase ~= "error"
end

local function textFor(value)
  if value == nil or value == "" then
    return "--"
  end
  return tostring(value)
end

local function tooltipRows()
  local rows = {}
  local current = type(state) == "table" and state or {}
  local primary = shared.primaryBalance(current)
  if primary then
    rows[#rows + 1] = { key = noctalia.tr("tooltip.balance"), value = shared.formatMoney(primary.total_balance, primary.currency) }
    rows[#rows + 1] = { key = noctalia.tr("tooltip.granted"), value = shared.formatMoney(primary.granted_balance, primary.currency) }
    rows[#rows + 1] = { key = noctalia.tr("tooltip.topped_up"), value = shared.formatMoney(primary.topped_up_balance, primary.currency) }
  end
  if type(current.models) == "table" and #current.models > 0 then
    rows[#rows + 1] = { key = noctalia.tr("tooltip.models"), value = tostring(#current.models) }
  end
  if current.latency_ms ~= nil then
    rows[#rows + 1] = { key = noctalia.tr("tooltip.latency"), value = tostring(math.floor(current.latency_ms + 0.5)) .. " ms" }
  end
  if current.updated_at ~= nil then
    rows[#rows + 1] = {
      key = noctalia.tr("tooltip.updated"),
      value = noctalia.formatTime("%Y-%m-%d %H:%M", current.updated_at),
    }
  end
  if current.error_code ~= nil then
    rows[#rows + 1] = { key = noctalia.tr("tooltip.status"), value = noctalia.tr("error." .. tostring(current.error_code)) }
  else
    rows[#rows + 1] = {
      key = noctalia.tr("tooltip.status"),
      value = available() and noctalia.tr("widget.available") or noctalia.tr("widget.unavailable"),
    }
  end
  return rows
end

local function render()
  state = noctalia.state.get(shared.STATE_KEY)
  if type(state) ~= "table" then
    state = { phase = "loading", balance_infos = {}, models = {} }
  end

  local key = noctalia.getConfig("api_key")
  if type(key) ~= "string" or noctalia.string.trim(key) == "" then
    if showGlyph then
      barWidget.setGlyph("key")
    end
    barWidget.setText(noctalia.tr("widget.setup"))
    barWidget.setColor("error")
    barWidget.setTooltip({
      { key = noctalia.tr("tooltip.status"), value = noctalia.tr("widget.unconfigured") },
      { key = noctalia.tr("tooltip.action"), value = noctalia.tr("widget.click_to_configure") },
    })
    return
  end

  local currentPhase = phase()
  if currentPhase == "loading" or currentPhase == "refreshing" then
    if showGlyph then
      barWidget.setGlyph("refresh")
    end
    barWidget.setText(noctalia.tr("widget.loading"))
    barWidget.setColor("on_surface_variant")
    barWidget.setTooltip(tooltipRows())
    return
  end

  if currentPhase == "error" then
    if showGlyph then
      barWidget.setGlyph("alert-triangle")
    end
    barWidget.setText(noctalia.tr("widget.error"))
    barWidget.setColor("error")
    barWidget.setTooltip(tooltipRows())
    return
  end

  local primary = shared.primaryBalance(state)
  local text
  if display == "status" then
    text = available() and noctalia.tr("widget.available") or noctalia.tr("widget.unavailable")
  elseif display == "models" then
    text = tostring(type(state.models) == "table" and #state.models or 0)
  else
    text = primary and shared.formatMoney(primary.total_balance, primary.currency) or "--"
  end

  if showGlyph then
    if display == "status" then
      barWidget.setGlyph(available() and "activity" or "alert-circle")
    elseif display == "models" then
      barWidget.setGlyph("brain")
    else
      barWidget.setGlyph("wallet")
    end
  end
  barWidget.setText(textFor(text))

  if state.low_balance == true or currentPhase == "error" then
    barWidget.setColor("error")
  elseif currentPhase == "partial" then
    barWidget.setColor("secondary")
  else
    barWidget.setColor("primary")
  end
  barWidget.setTooltip(tooltipRows())
end

noctalia.state.watch(shared.STATE_KEY, function(value)
  if type(value) == "table" then
    state = value
    render()
  end
end)

function update()
  noctalia.setUpdateInterval(60000)
  render()
end

function onClick()
  noctalia.togglePanel("fish/deepseek:panel")
end

render()
