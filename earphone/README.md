# Enco Earbuds — Noctalia plugin

Battery, listening mode, game mode, prompt volume, find, and dual-device
control for OPPO / OnePlus / realme Enco earbuds.

The Bluetooth protocol lives in the `enco` CLI in `~/.agent/earphone`; this
plugin is a Noctalia front end. It never talks RFCOMM itself.

## Entries

| Entry | File | Role |
| --- | --- | --- |
| `service` | `service.luau` | Owns the only enco process. Polls `enco --json status`, publishes one snapshot on `enco.state`, and executes commands from `enco.cmd`. |
| `bar` | `bar.luau` | Mode-dependent glyph, mode short name and lowest bud battery. Click opens the panel, scroll cycles off → smart ANC → transparency. |
| `panel` | `panel.luau` | Battery cards, one chip per listening mode, game toggle, prompt-volume slider, ring/stop, cycle, and the remembered devices with connect/disconnect. |

The service stops an active ring after 15 s, even if the panel was closed.

## enco discovery

Empty `command` setting tries, in order:

1. `~/.agent/earphone/.venv/bin/enco`
2. `~/.local/bin/enco`
3. `/usr/local/bin/enco`
4. `enco` on `PATH`
5. `uv run --project ~/.agent/earphone enco`

Override it in **Settings → Plugins → Enco Earbuds**. `mac` overrides the
address for the plugin only; `channel` forces an RFCOMM channel (0 = SDP
discovery).

## Settings

Plugin-level (shared by all entries):

- `command`, `mac`, `channel`
- `refresh_seconds` (default 30, min 5)
- `notify_actions` — toast after a mode/game/volume/find/device change
- `show_devices` — show the device-management section
- `device_name` — panel title override (empty = detected model)
- `show_product_image` — show the Enco Air5 Pro render in the panel

Widget-level:

- `show_mode`, `show_battery`
- `hide_when_offline`
- `scroll_cycle`

## IPC

```sh
noctalia msg plugin fish/earphone:service all refresh
noctalia msg plugin fish/earphone:service all mode deep
noctalia msg plugin fish/earphone:service all cycle
noctalia msg plugin fish/earphone:service all game on
noctalia msg plugin fish/earphone:service all find on
noctalia msg plugin fish/earphone:service all volume 6
noctalia msg plugin fish/earphone:service all connect Fone
noctalia msg plugin fish/earphone:service all disconnect Fone
```

`mode` accepts `off`, `anc`, `deep`, `mid`, `light`, `smart`, `trans`,
`adaptive`.

## Install

The source is `~/.agent/noctalia-plugins` (registered as the `mine` path
source). Enable in **Settings → Plugins**, then add the widget to a bar:

```toml
[widget.earphone]
type = "fish/earphone:bar"
```

If `enco` is not in one of the auto-detected locations, set `command` before
enabling, or the service reports "enco was not found" in the panel.

## State shape

`enco.state` is JSON:

```json
{
  "phase": "online",
  "mode": 7,
  "battery": {"left": {"level": 100, "charging": false}},
  "game": false,
  "volume": 8,
  "devices": [{"name": "MateBook", "mac": "…", "connected": true, "current": true}],
  "busy": null,
  "error": null,
  "ringing": false,
  "updatedAt": 1764300000000
}
```

`phase` is `loading`, `online`, `offline` (no MAC or Bluetooth not connected)
or `error` (enco failed / timed out).

## Assets

`assets/enco-air5-pro.png` is the product render from the
[OPPO Enco Air5 Pro product page](https://www.oppo.com/en/accessories/enco-air5-pro/),
used only to identify the device in the panel.
