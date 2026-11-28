--!nonstrict
-- Enco earbuds panel.
--
-- A UI client of the service snapshot: battery, one button per listening
-- mode, game-mode toggle, prompt volume, find, and the earbuds' remembered
-- devices (with connect/disconnect). Every action is a command published on
-- `enco.cmd`; the service owns Bluetooth and the process spawning.

local MODE_LABEL_KEY = {
  [0] = "mode.off",
  [1] = "mode.anc",
  [2] = "mode.trans",
  [3] = "mode.off",
  [4] = "mode.deep",
  [5] = "mode.mid",
  [6] = "mode.light",
  [7] = "mode.smart",
  [8] = "mode.trans",
  [9] = "mode.adaptive",
}

local MODE_ROWS = {
  {
    { key = "off", label = "mode.short.off", id = 3 },
    { key = "smart", label = "mode.short.smart", id = 7 },
    { key = "deep", label = "mode.short.deep", id = 4 },
    { key = "mid", label = "mode.short.mid", id = 5 },
  },
  {
    { key = "light", label = "mode.short.light", id = 6 },
    { key = "trans", label = "mode.short.trans", id = 8 },
    { key = "adaptive", label = "mode.short.adaptive", id = 9 },
  },
}

local snapshot = nil
local isOpen = false
local volumeDraft = nil
local volumeDragging = false
local lastNonce = 0
local lastRefreshSent = 0

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function decode(encoded)
  if encoded == nil then
    return nil
  end
  local value = noctalia.json.decode(encoded)
  if type(value) ~= "table" then
    return nil
  end
  return value
end

local function send(fields)
  local nonce = math.max(noctalia.nowMs(), lastNonce + 1)
  lastNonce = nonce
  fields.n = nonce
  noctalia.state.set("enco.cmd", noctalia.json.encode(fields))
end

local function online()
  return snapshot ~= nil and snapshot.phase == "online"
end

local function busy()
  return snapshot ~= nil and snapshot.busy ~= nil
end

local function modeLabel(index)
  local key = index ~= nil and MODE_LABEL_KEY[index] or nil
  return key and tr(key) or "?"
end

local function compact(list)
  local out = {}
  for _, node in ipairs(list) do
    if node ~= nil then
      out[#out + 1] = node
    end
  end
  return out
end

local render

-- ── Sections ─────────────────────────────────────────────────────────────────

local function batteryCell(labelKey, glyph, value)
  local level = value and value.level or nil
  local color = "primary"
  if level ~= nil and level <= 20 then
    color = "error"
  elseif level == nil then
    color = "on_surface/0.4"
  end
  local head = {
    ui.glyph({ name = glyph, size = 15, color = color }),
    ui.label({
      text = level ~= nil and (tostring(level) .. "%") or "--",
      fontSize = 13,
      fontWeight = "bold",
      color = level == nil and "on_surface/0.5" or "on_surface",
    }),
  }
  if value ~= nil and value.charging == true then
    table.insert(head, ui.glyph({ name = "bolt", size = 12, color = "tertiary" }))
  end
  return ui.column({
    key = "battery-" .. labelKey,
    gap = 4,
    padding = 8,
    radius = 10,
    fill = "surface_container/0.5",
    flexGrow = 1,
  }, compact({
    ui.row({ gap = 3, align = "center", justify = "center" }, head),
    level ~= nil and ui.progress({
      progress = level / 100,
      fill = color,
      track = "on_surface/0.12",
      height = 3,
      radius = 2,
    }) or nil,
    ui.label({ text = tr(labelKey), fontSize = 10, color = "on_surface/0.55" }),
  }))
end

local function batteryRow(st)
  local batt = st.battery or {}
  return ui.row({ gap = 8 }, {
    batteryCell("battery.left", "ear", batt.left),
    batteryCell("battery.right", "ear", batt.right),
    batteryCell("battery.case", "device-airpods-case", batt.case),
  })
end

local function header(st)
  local subtitle
  if online() then
    subtitle = modeLabel(st.mode)
  elseif st == nil or st.phase == "loading" then
    subtitle = tr("status.loading")
  elseif st.phase == "offline" then
    subtitle = tr("status.offline")
  else
    subtitle = tr("status.error")
  end

  return ui.row({ gap = 10, align = "center" }, {
    ui.row({
      width = 40,
      height = 40,
      radius = 12,
      fill = online() and "primary/0.15" or "on_surface/0.08",
      align = "center",
      justify = "center",
    }, {
      ui.glyph({
        name = online() and "headphones" or "bluetooth-off",
        size = 20,
        color = online() and "primary" or "on_surface/0.45",
      }),
    }),
    ui.column({ gap = 2, flexGrow = 1, tooltip = st and st.product or nil }, {
      ui.label({ text = tr("title"), fontSize = 16, fontWeight = "bold" }),
      ui.label({
        text = subtitle,
        fontSize = 11,
        color = online() and "primary" or "on_surface/0.6",
        maxLines = 1,
      }),
    }),
    ui.button({
      glyph = "refresh",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("panel.refresh"),
      enabled = not busy(),
      onClick = function()
        send({ action = "refresh" })
      end,
    }),
    ui.button({
      glyph = "settings",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("panel.settings"),
      onClick = function()
        noctalia.openSettings()
      end,
    }),
  })
end

local function modeSection(st)
  local rows = {}
  for _, row in ipairs(MODE_ROWS) do
    local chips = {}
    for _, mode in ipairs(row) do
      local selected = st.mode == mode.id
        or (mode.id == 3 and st.mode == 0)
        or (mode.id == 7 and st.mode == 1)
        or (mode.id == 8 and st.mode == 2)
      table.insert(chips, ui.button({
        key = "mode-" .. mode.key,
        text = tr(mode.label),
        fontSize = 11,
        variant = selected and "primary" or "outline",
        controlSize = "sm",
        flexGrow = 1,
        enabled = online() and not busy(),
        onClick = function()
          send({ action = "set_mode", mode = mode.key })
        end,
      }))
    end
    table.insert(rows, ui.row({ gap = 6 }, chips))
  end
  return ui.column({ gap = 6 }, rows)
end

local function gameRow(st)
  return ui.row({
    gap = 10,
    padding = 10,
    radius = 10,
    fill = "surface_container/0.5",
    align = "center",
  }, {
    ui.glyph({
      name = "device-gamepad-2",
      size = 18,
      color = st.game == true and "primary" or "on_surface/0.5",
    }),
    ui.column({ gap = 1, flexGrow = 1 }, {
      ui.label({ text = tr("panel.game"), fontSize = 13, fontWeight = "bold" }),
      ui.label({ text = tr("panel.game_hint"), fontSize = 10, color = "on_surface/0.55" }),
    }),
    ui.toggle({
      checked = st.game == true,
      enabled = online() and not busy(),
      onChange = function(value)
        send({ action = "game", value = value == "true" and "on" or "off" })
      end,
    }),
  })
end

local function volumeRow(st)
  local level = volumeDraft or st.volume
  return ui.column({
    gap = 4,
    padding = 10,
    radius = 10,
    fill = "surface_container/0.5",
  }, {
    ui.row({ justify = "space_between", align = "center" }, {
      ui.row({ gap = 6, align = "center" }, {
        ui.glyph({ name = "volume", size = 16, color = "on_surface/0.6" }),
        ui.label({ text = tr("panel.volume"), fontSize = 13, fontWeight = "bold" }),
      }),
      ui.label({
        text = level ~= nil and tostring(level) or "--",
        fontSize = 12,
        fontWeight = "bold",
        color = "primary",
      }),
    }),
    ui.slider({
      min = 1,
      max = 10,
      step = 1,
      value = level or 5,
      controlSize = "sm",
      enabled = online() and not busy(),
      onChange = function(value)
        volumeDraft = tonumber(value)
        volumeDragging = true
        render()
      end,
      onDragEnd = function(value)
        volumeDraft = tonumber(value)
        volumeDragging = false
        send({ action = "volume", value = volumeDraft })
      end,
    }),
  })
end

local function deviceGlyph(kind)
  if kind == 1 then
    return "device-mobile"
  elseif kind == 2 then
    return "device-laptop"
  elseif kind == 3 then
    return "device-tablet"
  elseif kind == 4 or kind == 5 then
    return "device-watch"
  end
  return "devices"
end

local function badge(text, color, fill)
  return ui.row({
    paddingH = 6,
    paddingV = 1,
    radius = 6,
    fill = fill or "primary/0.15",
    align = "center",
  }, {
    ui.label({ text = text, fontSize = 10, fontWeight = "bold", color = color }),
  })
end

local function deviceRow(device, st)
  local connected = device.connected == true
  local current = device.current == true
  local status, statusColor, statusFill
  if current then
    status, statusColor, statusFill = tr("panel.this_pc"), "primary", "primary/0.15"
  elseif connected and device.playing == true then
    status, statusColor, statusFill = tr("panel.playing"), "tertiary", "tertiary/0.15"
  elseif connected then
    status, statusColor, statusFill = tr("panel.connected"), "primary", "primary/0.15"
  else
    status, statusColor, statusFill = tr("panel.not_connected"), "on_surface/0.6", "on_surface/0.12"
  end

  local action
  if not current then
    local pending = busy()
    if connected then
      action = ui.button({
        text = tr("panel.disconnect"),
        variant = "outline",
        controlSize = "sm",
        enabled = online() and not pending,
        onClick = function()
          send({ action = "device", verb = "disconnect", target = device.mac })
        end,
      })
    else
      action = ui.button({
        text = tr("panel.connect"),
        variant = "secondary",
        controlSize = "sm",
        enabled = online() and not pending,
        onClick = function()
          send({ action = "device", verb = "connect", target = device.mac })
        end,
      })
    end
  end

  return ui.row({
    key = "device-" .. device.mac,
    gap = 8,
    padding = 8,
    radius = 8,
    fill = "surface_container_high/0.6",
    align = "center",
  }, compact({
    ui.glyph({
      name = deviceGlyph(device.type),
      size = 16,
      color = connected and "on_surface" or "on_surface/0.45",
    }),
    ui.column({ gap = 1, flexGrow = 1 }, {
      ui.label({ text = tostring(device.name), fontSize = 12, fontWeight = "bold", maxLines = 1 }),
      ui.label({ text = tostring(device.mac), fontSize = 9, color = "on_surface/0.45" }),
    }),
    badge(status, statusColor, statusFill),
    action,
  }))
end

local function devicesSection(st)
  local devices = st.devices or {}
  local rows = {}
  for _, device in ipairs(devices) do
    table.insert(rows, deviceRow(device, st))
  end
  if #rows == 0 then
    table.insert(rows, ui.label({
      text = tr("panel.no_devices"),
      fontSize = 11,
      color = "on_surface/0.55",
    }))
  end

  return ui.column({ gap = 6 }, {
    ui.row({ gap = 6, align = "center" }, {
      ui.label({ text = tr("panel.devices"), fontSize = 11, fontWeight = "bold", color = "on_surface/0.7" }),
      ui.label({
        text = `({#devices})`,
        fontSize = 10,
        color = "on_surface/0.45",
        flexGrow = 1,
      }),
    }),
    ui.column({ gap = 6 }, rows),
  })
end

local function actionsRow(st)
  return ui.row({ gap = 8 }, {
    ui.button({
      text = st.ringing == true and tr("panel.find_stop") or tr("panel.find"),
      glyph = st.ringing == true and "bell-off" or "bell-ringing",
      variant = st.ringing == true and "destructive" or "outline",
      flexGrow = 1,
      enabled = online() and not busy(),
      onClick = function()
        send({ action = "find", value = st.ringing == true and "off" or "on" })
      end,
    }),
    ui.button({
      text = tr("panel.cycle"),
      glyph = "rotate",
      variant = "outline",
      flexGrow = 1,
      enabled = online() and not busy(),
      onClick = function()
        send({ action = "cycle" })
      end,
    }),
  })
end

local function errorBox(st)
  if st == nil or st.error == nil or st.phase == "online" then
    return nil
  end
  return ui.column({
    gap = 3,
    padding = 8,
    radius = 8,
    fill = "error/0.12",
  }, {
    ui.label({ text = tostring(st.error), fontSize = 10, color = "error", maxLines = 5 }),
  })
end

-- ── Render / lifecycle ───────────────────────────────────────────────────────

render = function()
  if not isOpen then
    return
  end
  local st = snapshot
  local children = { header(st) }

  if st ~= nil and st.phase == "online" then
    table.insert(children, batteryRow(st))
    table.insert(children, ui.separator({ spacing = 2 }))
    table.insert(children, ui.column({ gap = 6 }, {
      ui.label({ text = tr("panel.mode"), fontSize = 11, fontWeight = "bold", color = "on_surface/0.7" }),
      modeSection(st),
    }))
    table.insert(children, gameRow(st))
    table.insert(children, volumeRow(st))
  else
    local box = errorBox(st)
    if box ~= nil then
      table.insert(children, box)
    end
    table.insert(children, ui.column({ gap = 6, padding = 12, radius = 10, fill = "surface_container/0.5" }, {
      ui.glyph({ name = "bluetooth-off", size = 24, color = "on_surface/0.4" }),
      ui.label({
        text = (st == nil or st.phase == "loading") and tr("status.loading") or tr("status.offline"),
        fontSize = 12,
        fontWeight = "bold",
        color = "on_surface/0.75",
      }),
      ui.label({ text = tr("panel.offline_hint"), fontSize = 10, color = "on_surface/0.55", maxLines = 3 }),
    }))
  end

  if st ~= nil and noctalia.getConfig("show_devices") ~= false then
    table.insert(children, devicesSection(st))
  end

  if st ~= nil and st.phase == "online" then
    table.insert(children, actionsRow(st))
  elseif st ~= nil and st.busy ~= nil then
    table.insert(children, ui.label({ text = tr("panel.busy"), fontSize = 11, color = "tertiary" }))
  end

  -- Fixed panel height + a root scroll view: a content-sized panel makes the
  -- host recreate its surface on every tree change, which flickers while
  -- dragging the volume slider or when a poll updates the snapshot.
  panel.render(ui.column({ gap = 10, padding = 14, flexGrow = 1 }, {
    ui.scroll({ gap = 10, flexGrow = 1 }, children),
  }))
end

noctalia.state.watch("enco.state", function(encoded)
  snapshot = decode(encoded)
  if not volumeDragging then
    volumeDraft = snapshot and snapshot.volume or volumeDraft
  end
  render()
end)

function onOpen(_context)
  isOpen = true
  snapshot = decode(noctalia.state.get("enco.state"))
  volumeDraft = snapshot and snapshot.volume or nil
  volumeDragging = false
  render()

  -- onOpen also runs when the host recreates the surface; refreshing only a
  -- stale snapshot keeps that from turning into refresh -> render -> onOpen
  -- -> refresh. A real open after a while still refreshes immediately.
  local now = noctalia.nowMs()
  local updated = snapshot and snapshot.updatedAt or 0
  if snapshot == nil or now - lastRefreshSent > 5000 or now - updated > 5000 then
    lastRefreshSent = now
    send({ action = "refresh" })
  end
end

function onClose()
  isOpen = false
  volumeDragging = false
end
