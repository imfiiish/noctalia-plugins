# DeepSeek Info

DeepSeek account balance, available models, and API health in the Noctalia bar
and panel.

The plugin uses only DeepSeek's official API:

- `GET /user/balance` — total, granted, and topped-up balance
- `GET /models` — model ids, context window, output limit, modalities, and effort levels

DeepSeek does not expose a usage-history endpoint, so the panel's balance trend is
built from local samples taken by the poller. Nothing is uploaded anywhere except
the two API requests above.

## Plugin

| Field | Value |
| --- | --- |
| ID | `fish/deepseek` |
| Entries | Bar widget: `bar`; panel: `panel`; service: `poller` |

`poller` is the only entry that performs network requests. It publishes one
snapshot on shared state, so multiple bar capsules and the panel share a single
refresh cycle.

`bar` shows the total balance by default. Left click opens the panel, right click
asks the poller for a refresh.

`panel` shows:

- API status, latency, and last update
- Total, granted, and topped-up balance
- A low-balance warning
- Available models with context/output limits, modalities, and effort levels
- A local balance trend
- Top-up and platform shortcuts

Open the panel from a keybind or terminal:

```sh
noctalia msg panel-toggle fish/deepseek:panel
```

## Usage

Add the **DeepSeek Info** bar widget in **Settings → Bar → Widgets**. Left click
opens the panel; right click asks the poller for a refresh. The panel can also be
toggled from a keybind or terminal:

```sh
noctalia msg panel-toggle fish/deepseek:panel
```

## Requirements

- A DeepSeek API key from
  [platform.deepseek.com/api_keys](https://platform.deepseek.com/api_keys)
- `xdg-open` for the top-up and platform buttons

No Python or other runtime is required. The plugin uses Noctalia's built-in
HTTP API.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `api_key` | string | `""` | DeepSeek API key. Stored in Noctalia's plugin settings, never in this repository. |
| `base_url` | string | `https://api.deepseek.com` | Override only for a proxy or mirror. |
| `refresh_minutes` | int | `10` | Minutes between balance and model-list requests. |
| `low_balance_threshold` | double | `5.0` | Warn when the total balance falls below this amount. |
| `notify_low_balance` | bool | `true` | Send one desktop notification when the balance crosses below the threshold. |

The bar widget has its own settings:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `display` | select | `balance` | Show `balance`, API `status`, or model count. |
| `show_glyph` | bool | `true` | Show an icon before the text. |

## IPC

```sh
noctalia msg plugin fish/deepseek:poller all refresh
```

The panel's refresh button uses the same poller through shared state.

## State

`fish.deepseek.state` is a snapshot:

```json
{
  "phase": "ready",
  "balance_infos": [
    {
      "currency": "CNY",
      "total_balance": 3.82,
      "granted_balance": 0,
      "topped_up_balance": 3.82
    }
  ],
  "models": [
    {
      "id": "deepseek-flash",
      "name": "DeepSeek-V4.1-Flash",
      "owned_by": "deepseek",
      "context_window": 1048576,
      "max_output_tokens": 393216,
      "input_modalities": ["text", "image"],
      "output_modalities": ["text"],
      "effort_levels": ["low", "high", "max"],
      "default_effort": "high"
    }
  ],
  "api_available": true,
  "latency_ms": 182,
  "models_latency_ms": 215,
  "updated_at": 1796000000,
  "attempted_at": 1796000000,
  "error_code": null,
  "error_detail": null,
  "stale": false,
  "low_balance": true
}
```

`phase` is `loading`, `refreshing`, `ready`, `partial`, `error`, or
`unconfigured`. A failed section keeps the last successful data visible with
`stale = true`, while `partial` means the other section still refreshed.

`fish.deepseek.history` is an array of local balance samples used by the panel
graph. It is stored in the plugin data directory as `balance_history.json` and
capped at 288 points.

## Install

Enable **DeepSeek Info** in **Settings → Plugins**, paste the API key in its
settings, then add the widget to a bar:

```toml
[widget.deepseek]
type = "fish/deepseek:bar"
```

## Notes

- The API key is only sent to `base_url` as an `Authorization: Bearer` header.
- `notify_low_balance` fires once per crossing. Raise the balance above the
  threshold to re-arm it.
- The trend graph starts empty; it needs at least two successful refreshes.
- No account, usage, or billing details beyond the official balance response are
  requested.
