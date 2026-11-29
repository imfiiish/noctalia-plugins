--!nonstrict
-- Panel: a compact account dashboard. Everything here comes from the service
-- snapshot, except the balance history graph, which is sampled locally because
-- DeepSeek's public API exposes a balance but no usage-history endpoint.

local shared = require("./shared.luau")

local ERROR_KEYS = {
  invalid_key = "error.invalid_key",
  rate_limited = "error.rate_limited",
  server = "error.server",
  transport = "error.transport",
  http = "error.http",
  parse = "error.parse",
  no_balance = "error.no_balance",
  no_models = "error.no_models",
}

local state = {
  phase = "loading",
  balance_infos = {},
  models = {},
  updated_at = nil,
  api_available = nil,
  latency_ms = nil,
  error_code = nil,
  error_detail = nil,
  low_balance = false,
  base_url = nil,
}
local history = {}

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function phase()
  return type(state) == "table" and state.phase or "loading"
end

local function apiAvailable()
  if type(state) ~= "table" then
    return false
  end
  return state.api_available ~= false and state.phase ~= "error"
end

local function updatedText()
  if type(state) ~= "table" or state.updated_at == nil then
    return tr("panel.never")
  end
  return noctalia.formatTime("%Y-%m-%d %H:%M", state.updated_at)
end

local function latencyText()
  if type(state) ~= "table" or state.latency_ms == nil then
    return nil
  end
  return tr("panel.latency", { ms = tostring(math.floor(state.latency_ms + 0.5)) })
end

local function errorText()
  if type(state) ~= "table" or state.error_code == nil then
    return nil
  end
  local key = ERROR_KEYS[tostring(state.error_code)]
  if key then
    return tr(key)
  end
  return state.error_detail or tr("error.unknown")
end

local function threshold()
  local value = tonumber(noctalia.getConfig("low_balance_threshold"))
  if value == nil then
    return 5.0
  end
  return math.max(0, value)
end

local function badge(text)
  return ui.row({
    fill = "surface_container/0.55",
    radius = 6,
    paddingH = 7,
    paddingV = 2,
    align = "center",
  }, {
    ui.label({ text = text, fontSize = 10, color = "on_surface_variant" }),
  })
end

local function header()
  return ui.row({ align = "center", justify = "space_between", gap = 8 }, {
    ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "fish", size = 20, color = "primary" }),
      ui.column({ gap = 1 }, {
        ui.label({ text = tr("panel.title"), fontSize = 16, fontWeight = "bold", color = "on_surface" }),
        ui.label({ text = tr("panel.subtitle"), fontSize = 10, color = "on_surface_variant" }),
      }),
    }),
    ui.row({ gap = 4, align = "center" }, {
      ui.button({ glyph = "refresh", variant = "ghost", tooltip = tr("panel.refresh"), onClick = "onRefresh" }),
      ui.button({ glyph = "settings", variant = "ghost", tooltip = tr("panel.settings"), onClick = "onOpenSettings" }),
      ui.button({ glyph = "close", variant = "ghost", tooltip = tr("panel.close"), onClick = "onClose" }),
    }),
  })
end

local function setupCard()
  return ui.column({
    fill = "surface_container/0.35",
    radius = 12,
    padding = 16,
    gap = 8,
    align = "stretch",
  }, {
    ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "key", size = 18, color = "error" }),
      ui.label({ text = tr("panel.unconfigured_title"), fontWeight = "bold", color = "error" }),
    }),
    ui.label({ text = tr("panel.unconfigured_desc"), fontSize = 12, color = "on_surface_variant" }),
    ui.button({
      text = tr("panel.open_settings"),
      variant = "primary",
      onClick = "onOpenSettings",
    }),
  })
end

local function errorBanner()
  local text = errorText()
  if text == nil then
    return nil
  end
  local children = {
    ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "alert-circle", size = 16, color = "error" }),
      ui.label({ text = text, fontSize = 12, color = "error", flexGrow = 1 }),
    }),
  }
  local detail = state.error_detail
  if type(detail) == "string" and detail ~= "" and detail ~= text then
    children[#children + 1] = ui.label({
      text = detail,
      fontSize = 10,
      color = "on_surface_variant",
      maxLines = 2,
    })
  end
  return ui.column({
    fill = "error/0.12",
    radius = 8,
    padding = 10,
    gap = 4,
  }, children)
end

local function statusCard()
  local currentPhase = phase()
  local loading = currentPhase == "loading" or currentPhase == "refreshing"
  local ok = apiAvailable()
  local label
  local color
  local dot
  if loading then
    label = tr("panel.loading")
    color = "on_surface_variant"
    dot = "secondary"
  elseif ok then
    label = tr("panel.api_available")
    color = "primary"
    dot = "primary"
  else
    label = tr("panel.api_unavailable")
    color = "error"
    dot = "error"
  end

  local latency = latencyText()
  local statusRow = {
    ui.box({ width = 8, height = 8, radius = 4, fill = dot }),
    ui.label({ text = label, fontSize = 12, fontWeight = "medium", color = color, flexGrow = 1 }),
  }
  if latency then
    statusRow[#statusRow + 1] = ui.label({ text = latency, fontSize = 10, color = "on_surface_variant" })
  end

  return ui.column({
    fill = "surface_container/0.25",
    radius = 10,
    padding = 10,
    gap = 5,
  }, {
    ui.row({ gap = 8, align = "center" }, statusRow),
    ui.row({ justify = "space_between", gap = 8 }, {
      ui.label({
        text = tr("panel.updated", { time = updatedText() }),
        fontSize = 10,
        color = "on_surface_variant",
      }),
      ui.label({ text = state.base_url or tr("panel.source"), fontSize = 10, color = "on_surface_variant", maxLines = 1 }),
    }),
  })
end

local function balanceCards()
  local cards = {}
  local infos = type(state) == "table" and state.balance_infos or {}
  local limit = threshold()
  for index, info in ipairs(infos) do
    local total = tonumber(info.total_balance) or 0
    local low = total < limit
    cards[#cards + 1] = ui.column({
      key = "balance-" .. tostring(index),
      fill = low and "error/0.12" or "surface_container/0.35",
      radius = 12,
      padding = 14,
      gap = 6,
    }, {
      ui.row({ align = "center", justify = "space_between" }, {
        ui.label({ text = tr("panel.total_balance"), fontSize = 12, color = "on_surface_variant" }),
        ui.glyph({ name = low and "alert-triangle" or "wallet", size = 20, color = low and "error" or "primary" }),
      }),
      ui.label({
        text = shared.formatMoney(total, info.currency),
        fontSize = 30,
        fontWeight = "bold",
        color = low and "error" or "primary",
      }),
      ui.label({ text = tostring(info.currency or ""), fontSize = 10, color = "on_surface_variant" }),
      ui.separator({}),
      ui.row({ justify = "space_between", gap = 8 }, {
        ui.label({ text = tr("panel.granted_balance"), fontSize = 11, color = "on_surface_variant" }),
        ui.label({ text = shared.formatMoney(info.granted_balance, info.currency), fontSize = 11, color = "on_surface" }),
      }),
      ui.row({ justify = "space_between", gap = 8 }, {
        ui.label({ text = tr("panel.topped_up_balance"), fontSize = 11, color = "on_surface_variant" }),
        ui.label({ text = shared.formatMoney(info.topped_up_balance, info.currency), fontSize = 11, color = "on_surface" }),
      }),
    })
  end
  return cards
end

local function lowBalanceBanner()
  if type(state) ~= "table" or state.low_balance ~= true then
    return nil
  end
  local primary = shared.primaryBalance(state)
  local currency = primary and primary.currency or ""
  return ui.row({
    fill = "error/0.14",
    radius = 8,
    padding = 10,
    gap = 8,
    align = "center",
  }, {
    ui.glyph({ name = "alert-triangle", size = 15, color = "error" }),
    ui.label({
      text = tr("panel.low_balance_warning", { threshold = shared.formatMoney(threshold(), currency) }),
      fontSize = 11,
      color = "error",
      flexGrow = 1,
    }),
  })
end

local function actionRow()
  return ui.row({ gap = 8, align = "stretch" }, {
    ui.button({
      text = tr("panel.top_up"),
      glyph = "credit-card",
      variant = "primary",
      onClick = "onTopUp",
      flexGrow = 1,
    }),
    ui.button({
      text = tr("panel.open_platform"),
      glyph = "external-link",
      variant = "outline",
      onClick = "onOpenPlatform",
      flexGrow = 1,
    }),
  })
end

local function modelCard(model)
  local row1 = {}
  local row2 = {}
  if model.context_window ~= nil then
    row1[#row1 + 1] = badge(tr("panel.model_context", { value = shared.formatTokens(model.context_window) }))
  end
  if model.max_output_tokens ~= nil then
    row1[#row1 + 1] = badge(tr("panel.model_output", { value = shared.formatTokens(model.max_output_tokens) }))
  end
  local input = shared.joinList(model.input_modalities, " + ")
  local output = shared.joinList(model.output_modalities, " + ")
  if input ~= "" or output ~= "" then
    row2[#row2 + 1] = badge(tr("panel.model_modalities", { input = input, output = output }))
  end
  if type(model.effort_levels) == "table" and #model.effort_levels > 0 then
    row2[#row2 + 1] = badge(tr("panel.model_effort", { levels = shared.joinList(model.effort_levels, " / ") }))
  end

  local children = {
    ui.row({ align = "center", gap = 8 }, {
      ui.glyph({ name = "brain", size = 16, color = "secondary" }),
      ui.column({ gap = 1, flexGrow = 1 }, {
        ui.label({
          text = model.name ~= "" and model.name or model.id,
          fontSize = 13,
          fontWeight = "semibold",
          color = "on_surface",
          maxLines = 1,
        }),
        ui.label({
          text = model.id,
          fontSize = 10,
          color = "on_surface_variant",
          maxLines = 1,
        }),
      }),
    }),
  }
  if #row1 > 0 then
    children[#children + 1] = ui.row({ gap = 6, align = "center" }, row1)
  end
  if #row2 > 0 then
    children[#children + 1] = ui.row({ gap = 6, align = "center" }, row2)
  end

  return ui.column({
    key = "model-" .. tostring(model.id),
    fill = "surface_container/0.28",
    radius = 10,
    padding = 10,
    gap = 6,
  }, children)
end

local function modelsSection()
  local models = type(state) == "table" and state.models or {}
  local children = {
    ui.row({ justify = "space_between", align = "center", gap = 8 }, {
      ui.label({ text = tr("panel.models_title"), fontSize = 12, fontWeight = "medium", color = "on_surface_variant" }),
      ui.label({ text = tr("panel.models_count", { count = #models }), fontSize = 10, color = "on_surface_variant" }),
    }),
  }
  if #models == 0 then
    children[#children + 1] = ui.label({
      text = tr("panel.no_models"),
      fontSize = 11,
      color = "on_surface_variant",
    })
  else
    for _, model in ipairs(models) do
      children[#children + 1] = modelCard(model)
    end
  end
  return ui.column({ gap = 8 }, children)
end

local function historySection()
  local primary = shared.primaryBalance(state)
  if primary == nil then
    return nil
  end
  local points = {}
  for _, point in ipairs(history) do
    if type(point) == "table" and point.currency == primary.currency and tonumber(point.total) ~= nil then
      points[#points + 1] = {
        t = tonumber(point.t),
        total = tonumber(point.total),
      }
    end
  end
  if #points < 2 then
    return nil
  end

  local minValue = points[1].total
  local maxValue = points[1].total
  for _, point in ipairs(points) do
    minValue = math.min(minValue, point.total)
    maxValue = math.max(maxValue, point.total)
  end
  local range = maxValue - minValue
  local values = {}
  for _, point in ipairs(points) do
    values[#values + 1] = range > 0 and (point.total - minValue) / range or 0.5
  end

  local first = points[1]
  local last = points[#points]
  local delta = last.total - first.total
  local deltaText = shared.formatMoney(delta, primary.currency)
  if delta > 0 then
    deltaText = "+" .. deltaText
  end

  local meta = {
    ui.label({ text = tr("panel.history_title"), fontSize = 12, fontWeight = "medium", color = "on_surface_variant" }),
    ui.label({ text = tr("panel.history_samples", { count = #points }), fontSize = 10, color = "on_surface_variant" }),
  }

  local graph = ui.graph({
    key = "balance-history",
    values = values,
    height = 64,
    color = "primary",
    fillOpacity = 0.18,
  })

  local footer = {
    ui.label({ text = tr("panel.history_min", { value = shared.formatMoney(minValue, primary.currency) }), fontSize = 10, color = "on_surface_variant" }),
    ui.label({ text = tr("panel.history_max", { value = shared.formatMoney(maxValue, primary.currency) }), fontSize = 10, color = "on_surface_variant" }),
  }
  if delta ~= 0 then
    footer[#footer + 1] = ui.label({
      text = tr("panel.history_delta", { value = deltaText }),
      fontSize = 10,
      color = delta < 0 and "error" or "primary",
    })
  end

  return ui.column({
    fill = "surface_container/0.2",
    radius = 10,
    padding = 10,
    gap = 6,
  }, {
    ui.row({ justify = "space_between", align = "center", gap = 8 }, meta),
    graph,
    ui.row({ justify = "space_between", align = "center", gap = 8 }, footer),
  })
end

local function render()
  local body = {}
  local currentPhase = phase()

  if currentPhase == "unconfigured" then
    body[#body + 1] = setupCard()
  else
    local banner = errorBanner()
    if banner then
      body[#body + 1] = banner
    end

    body[#body + 1] = statusCard()

    local cards = balanceCards()
    for _, card in ipairs(cards) do
      body[#body + 1] = card
    end

    local low = lowBalanceBanner()
    if low then
      body[#body + 1] = low
    end

    body[#body + 1] = actionRow()
    body[#body + 1] = modelsSection()

    local trend = historySection()
    if trend then
      body[#body + 1] = trend
    end
  end

  panel.render(ui.column({ flexGrow = 1, gap = 10 }, {
    header(),
    ui.separator({}),
    ui.scroll({ flexGrow = 1, gap = 10 }, body),
  }))
end

function onOpen(_context)
  state = noctalia.state.get(shared.STATE_KEY) or state
  history = noctalia.state.get(shared.HISTORY_KEY) or history
  render()
end

function onRefresh()
  shared.requestRefresh()
end

function onOpenSettings()
  noctalia.openSettings()
end

function onTopUp()
  noctalia.runAsync({ "xdg-open", "https://platform.deepseek.com/top_up" })
end

function onOpenPlatform()
  noctalia.runAsync({ "xdg-open", "https://platform.deepseek.com/" })
end

function onClose()
  panel.close()
end

function onKey(chord, pressed)
  if pressed ~= "true" then
    return
  end
  if chord == "r" or chord == "R" then
    onRefresh()
  elseif chord == "escape" or chord == "Escape" then
    panel.close()
  end
end

noctalia.state.watch(shared.STATE_KEY, function(value)
  if type(value) == "table" then
    state = value
    render()
  end
end)

noctalia.state.watch(shared.HISTORY_KEY, function(value)
  if type(value) == "table" then
    history = value
    render()
  end
end)
