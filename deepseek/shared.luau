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

-- A panel button asks the service for a read through shared state. nowMs makes
-- two requests in a row differ even when they land in the same second.
function M.requestRefresh()
  noctalia.state.set(M.REFRESH_KEY, noctalia.nowMs())
end

return M
