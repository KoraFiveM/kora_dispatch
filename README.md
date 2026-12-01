> [!WARNING]
> **Kora Framework is in alpha and actively being developed.**
>
> This resource is a work in progress. Features may be incomplete or unstable,
> and APIs, configuration, and behavior may change. It is not ready for production use.
>
> **Help shape Kora:** try it out, share feedback, report bugs through this
> repository’s Issues, and contribute improvements through pull requests.

# kora_dispatch

Job-agnostic dispatch for the Kora framework: a server-authoritative call lifecycle, an alert feed and a tablet with a live map.

## Features

- Call lifecycle (create, update, close, expire, retention) through server exports; one `kora_core` job type per call (`leo`, `ems`, `recovery` out of the box).
- Unit states `en_route`, `on_scene`, `clear` and a per-player cap on accepted calls.
- Player-originated alerts (`registerPlayerAlert`, `createPlayerCall`) with server-side cooldowns.
- Alert feed overlay, tablet app with map, queue, history and on-duty units, native blips and a GPS route.
- Per-player accent theme exports for job resources.

## Requirements

- `kora_theme`
- `kora_lib`
- `kora_core`

## Installation

1. Install with the [Kora installer](https://github.com/KoraFiveM/kora-installer) or the [txAdmin recipe](https://github.com/KoraFiveM/txAdminRecipe) (the normal path), or copy this folder into your `resources` directory.
2. Start the requirements first, then `kora_dispatch`, before the resources that raise calls (`kora_ambulance`, police jobs, housing...).
3. Add `ensure kora_dispatch` to your `server.cfg` if you are not using the installer.

## Configuration

Settings live in `shared/config.lua`. Debug output (and the admin development commands) is off by default.

See [docs/api/index.md](.workspace/docs/api/index.md) for the exports and [docs/commands.md](.workspace/docs/commands.md) for the commands.

Full documentation: [docs/](.workspace/docs/index.md).

## Compatibility

[docs/compatibility.md](.workspace/docs/compatibility.md) describes the optional legacy `kora_core` alert mirror and legacy qb events for scripts that still raise those alerts.

## Licence

GPL-3.0, see [LICENSE](LICENSE).
