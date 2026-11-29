--!nonstrict
-- Small helpers shared by the service, bar widget and panel. Keeping the keys
-- and the number formatting here means the three entries cannot drift apart.

local M = {}

M.STATE_KEY = "fish.deepseek.state"
M.HISTORY_KEY = "fish.deepseek.history"
M.REFRESH_KEY = "fish.deepseek.refresh"

local CURRENCY_SYMBOLS = {
  USD = "$",
  CNY = "¥",
  EUR = "€",
  GBP = "£",
  JPY = "¥",
  KRW = "₩",
  HKD = "HK$",
  TWD = "NT$",
}

function M.currencySymbol(currency)
  return CURRENCY_SYMBOLS[tostring(currency or "")] or ""
end

-- Balance values arrive as strings from the API ("3.82"), so every caller gets
-- the same two-decimal rendering regardless of which entry reads the snapshot.
function M.formatMoney(value, currency)
  local amount = tonumber(value)
  if amount == nil then
    return "--"
  end
  local text = string.format("%.2f", amount)
  local symbol = M.currencySymbol(currency)
  if symbol ~= "" then
    return symbol .. text
  end
  local code = tostring(currency or "")
  if code ~= "" then
    return text .. " " .. code
  end
  return text
end

function M.primaryBalance(state)
  if type(state) ~= "table" or type(state.balance_infos) ~= "table" then
    return nil
  end
  return state.balance_infos[1]
end

function M.totalBalance(state)
  local primary = M.primaryBalance(state)
  return primary and tonumber(primary.total_balance) or nil
end

-- 1,048,576 -> "1M", 393,216 -> "393.2K". Model limits are the only large
-- numbers the panel shows, so compact output keeps a card on one line.
function M.formatTokens(value)
  local n = tonumber(value)
  if n == nil then
    return nil
  end
  if n >= 1000000000 then
    return (string.format("%.1f", n / 1000000000):gsub("%.0$", "")) .. "B"
  end
  if n >= 1000000 then
    return (string.format("%.1f", n / 1000000):gsub("%.0$", "")) .. "M"
  end
  if n >= 1000 then
    return (string.format("%.1f", n / 1000):gsub("%.0$", "")) .. "K"
  end
  return tostring(math.floor(n))
end

function M.joinList(values, separator)
  if type(values) ~= "table" then
    return ""
  end
  local parts = {}
  for _, value in ipairs(values) do
    if type(value) == "string" and value ~= "" then
      parts[#parts + 1] = value
    end
  end
  return table.concat(parts, separator or ", ")
end

-- A panel button asks the service for a read through shared state. nowMs makes
-- two requests in a row differ even when they land in the same second.
function M.requestRefresh()
  noctalia.state.set(M.REFRESH_KEY, noctalia.nowMs())
end

return M
