--!nonstrict
-- Enco earbuds service — the headless [[service]] entry.
--
-- Owns the only Bluetooth connection to the earbuds. Every tick it runs
--
--   enco --json status
--
-- which returns one snapshot with mode, battery, game mode, prompt volume and
-- the remembered/connected devices. UI entries never spawn enco themselves;
-- they watch `enco.state` and publish commands on `enco.cmd`.
--
-- State channel:
--   enco.state  (service -> entries) JSON snapshot + phase/busy/error
--   enco.cmd    (entries -> service) JSON { n, action, ... }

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

local MODE_KEYS = {
  off = "off", close = "off",
  anc = "anc", nc = "anc",
  deep = "deep",
  mid = "mid", medium = "mid",
  light = "light",
  smart = "smart", auto = "smart",
  trans = "trans", transparency = "trans",
  adaptive = "adaptive",
}

local state = {
  phase = "loading", -- loading | online | offline | error
  ok = false,
  mode = nil,
  battery = {},
  game = nil,
  volume = nil,
  devices = {},
  product = nil,
  firmware = nil,
  mac = nil,
  error = nil,
  busy = nil,
  ringing = false,
  updatedAt = nil,
}

local running = false
local lastNonce = nil
local ringUntil = 0

local function tr(key, subst)
  return noctalia.tr(key, subst)
end

local function trim(text)
  return noctalia.string.trim(text or "")
end

local function publish()
  noctalia.state.set("enco.state", noctalia.json.encode(state))
end

local function notify(text)
  if noctalia.getConfig("notify_actions") ~= false then
    noctalia.notify(tr("title"), text)
  end
end

local function modeLabel(index)
  local key = index ~= nil and MODE_LABEL_KEY[index] or nil
  return key and tr(key) or "?"
end

-- ── Command discovery ────────────────────────────────────────────────────────

-- Returns an argv prefix or nil when no enco executable can be found.
local function encoPrefix()
  local custom = trim(noctalia.getConfig("command") or "")
  if custom ~= "" then
    if noctalia.commandExists(custom) then
      return { custom }
    end
    local path = noctalia.expandPath(custom)
    if noctalia.fileExists(path) then
      return { path }
    end
    -- Let runAsync report the failure with a useful error instead of hiding it.
    return { path }
  end

  local home = noctalia.getenv("HOME") or ""
  local candidates = {
    home .. "/.agent/earphone/.venv/bin/enco",
    home .. "/.local/bin/enco",
    "/usr/local/bin/enco",
  }
  for _, path in ipairs(candidates) do
    if noctalia.fileExists(path) then
      return { path }
    end
  end
  if noctalia.commandExists("enco") then
    return { "enco" }
  end
  -- The project is not installed globally: fall back to `uv run` in its dir.
  if noctalia.commandExists("uv") and noctalia.fileExists(home .. "/.agent/earphone/pyproject.toml") then
    return { "uv", "run", "--project", home .. "/.agent/earphone", "enco" }
  end
  return nil
end

local function argvFor(extra)
  local prefix = encoPrefix()
  if prefix == nil then
    return nil
  end
  local argv = {}
  for _, value in ipairs(prefix) do
    table.insert(argv, value)
  end
  table.insert(argv, "--json")

  local mac = trim(noctalia.getConfig("mac") or "")
  if mac ~= "" then
    table.insert(argv, "--mac")
    table.insert(argv, mac)
  end
  local channel = tonumber(noctalia.getConfig("channel")) or 0
  if channel > 0 then
    table.insert(argv, "--channel")
    table.insert(argv, tostring(math.floor(channel)))
  end

  for _, value in ipairs(extra or {}) do
    table.insert(argv, tostring(value))
  end
  return argv
end

-- ── Process plumbing ─────────────────────────────────────────────────────────

-- Runs enco with extra args. cb(result) receives runAsync's result table.
local function start(extra, cb)
  if running then
    return false
  end
  local argv = argvFor(extra)
  if argv == nil then
    state.phase = "error"
    state.error = tr("error.command_missing")
    state.busy = nil
    publish()
    return false
  end

  running = true
  local launched = noctalia.runAsync(argv, function(result)
    running = false
    cb(result)
  end)
  if not launched then
    running = false
    state.phase = "error"
    state.error = tr("error.failed")
    state.busy = nil
    publish()
    return false
  end
  return true
end

local function decode(result)
  local data = noctalia.json.decode(result.stdout or "")
  if type(data) ~= "table" then
    return nil
  end
  return data
end

local function applyData(data)
  state.phase = "online"
  state.ok = true
  state.error = nil
  state.mode = data.mode
  state.battery = type(data.battery) == "table" and data.battery or {}
  state.game = data.game
  state.volume = data.volume
  state.devices = type(data.devices) == "table" and data.devices or {}
  state.product = data.product
  state.firmware = data.firmware
  state.mac = data.mac
  state.updatedAt = noctalia.nowMs()
end

local function applyError(result)
  local data = decode(result)
  state.ok = false
  state.phase = (result.exitCode == 2 and not result.timedOut) and "offline" or "error"
  if result.timedOut then
    state.error = tr("error.timeout")
  elseif data ~= nil and data.error ~= nil then
    state.error = tostring(data.error)
  else
    local stderr = trim(result.stderr)
    state.error = stderr ~= "" and stderr or tr("error.failed")
  end
  if #state.error > 400 then
    state.error = state.error:sub(1, 400) .. "…"
  end
  if state.phase == "error" then
    noctalia.log("enco: " .. state.error)
  end
end

local poll

-- Applies a mutating command's own JSON, then refreshes the whole snapshot.
local function perform(action, extra, onSuccess)
  if running then
    return
  end
  state.busy = action
  state.error = nil
  publish()

  local started = start(extra, function(result)
    state.busy = nil
    local data = decode(result)
    if result.exitCode ~= 0 or data == nil or data.ok == false then
      applyError(result)
      noctalia.notifyError(tr("title"), state.error)
      publish()
      return
    end

    -- Apply the command's fields immediately so the panel reacts without
    -- waiting for the follow-up status round trip.
    if data.mode ~= nil then
      state.mode = data.mode
    end
    if data.game ~= nil then
      state.game = data.game
    end
    if data.volume ~= nil then
      state.volume = data.volume
    end
    if type(data.devices) == "table" then
      state.devices = data.devices
    end
    state.phase = "online"
    state.ok = true
    state.error = nil
    state.updatedAt = noctalia.nowMs()

    if onSuccess ~= nil then
      onSuccess(data)
    end
    publish()
    poll()
  end)

  if not started then
    state.busy = nil
    publish()
  end
end

poll = function()
  start({ "status" }, function(result)
    local data = decode(result)
    if result.exitCode == 0 and data ~= nil and data.ok == true then
      applyData(data)
    else
      applyError(result)
    end
    publish()
  end)
end

-- ── Commands from the UI ─────────────────────────────────────────────────────

local function setMode(key)
  key = MODE_KEYS[string.lower(trim(key or ""))]
  if key == nil then
    return
  end
  perform("mode", { key }, function(data)
    notify(tr("notify.mode", { mode = modeLabel(data.mode) }))
  end)
end

local function setGame(value)
  value = string.lower(trim(value or ""))
  if value ~= "on" and value ~= "off" then
    return
  end
  perform("game", { "game", value }, function(data)
    notify(data.game and tr("notify.game_on") or tr("notify.game_off"))
  end)
end

local function setFind(value)
  value = string.lower(trim(value or ""))
  if value ~= "on" and value ~= "off" then
    return
  end
  perform("find", { "find", value }, function()
    state.ringing = value == "on"
    ringUntil = value == "on" and (noctalia.nowMs() + 15000) or 0
    notify(value == "on" and tr("notify.find_on") or tr("notify.find_off"))
  end)
end

local function setVolume(value)
  local level = tonumber(value)
  if level == nil then
    return
  end
  level = math.clamp(math.floor(level), 1, 10)
  perform("volume", { "volume", tostring(level) }, function(data)
    notify(tr("notify.volume", { level = tostring(data.volume or level) }))
  end)
end

local function setDevice(verb, target)
  verb = string.lower(trim(verb or ""))
  target = trim(target or "")
  if (verb ~= "connect" and verb ~= "disconnect") or target == "" or #target > 120 then
    return
  end
  perform("device", { verb, target }, function(data)
    notify(tr("notify.device", {
      name = target,
      state = data.ok and tr("notify.device_ok") or tr("notify.device_failed"),
    }))
  end)
end

local function runCommand(cmd)
  if type(cmd) ~= "table" then
    return
  end
  local action = cmd.action
  noctalia.log(`command {tostring(action)} {tostring(cmd.mode or cmd.value or cmd.verb or "")}`)
  if action == "set_mode" then
    setMode(cmd.mode)
  elseif action == "cycle" then
    perform("mode", { "cycle" }, function(data)
      notify(tr("notify.mode", { mode = modeLabel(data.mode) }))
    end)
  elseif action == "game" then
    setGame(cmd.value)
  elseif action == "find" then
    setFind(cmd.value)
  elseif action == "volume" then
    setVolume(cmd.value)
  elseif action == "device" then
    setDevice(cmd.verb, cmd.target)
  elseif action == "refresh" then
    poll()
  end
end

-- ── Lifecycle ────────────────────────────────────────────────────────────────

publish()

noctalia.state.watch("enco.cmd", function(encoded)
  if encoded == nil then
    return
  end
  local cmd = noctalia.json.decode(encoded)
  if type(cmd) ~= "table" or cmd.n == nil or cmd.n == lastNonce then
    return
  end
  lastNonce = cmd.n
  runCommand(cmd)
end)

function update()
  local seconds = math.clamp(tonumber(noctalia.getConfig("refresh_seconds")) or 30, 5, 300)
  noctalia.setUpdateInterval(math.floor(seconds * 1000))

  -- Ringing is a one-shot: stop it after 15 s even if the panel was closed.
  if state.ringing and ringUntil > 0 and noctalia.nowMs() >= ringUntil then
    ringUntil = 0
    state.ringing = false
    start({ "find", "off" }, function(result)
      if result.exitCode == 0 then
        poll()
      end
    end)
    return
  end

  if not running then
    poll()
  end
end

-- Stop a ring started from the panel when the plugin is disabled, removed or
-- reloaded; otherwise the earbuds keep beeping with no UI left to stop them.
function onExit(_signal, _reason)
  if state.ringing then
    local argv = argvFor({ "find", "off" })
    if argv ~= nil then
      noctalia.runAsync(argv)
    end
  end
end

-- noctalia msg plugin fish/earphone:service all <event> [payload]
function onIpc(event, payload)
  if event == "status" or event == "refresh" then
    poll()
  elseif event == "mode" then
    setMode(payload)
  elseif event == "cycle" then
    perform("mode", { "cycle" }, nil)
  elseif event == "game" then
    setGame(payload)
  elseif event == "find" then
    setFind(payload)
  elseif event == "volume" then
    setVolume(payload)
  elseif event == "connect" or event == "disconnect" then
    setDevice(event, payload)
  else
    noctalia.log(`unknown IPC event '{event}'`)
  end
end
