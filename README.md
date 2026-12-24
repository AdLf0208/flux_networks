# Flux Networks for Horizon

A clean-room Rust rewrite of [Flux Networks](https://github.com/SonarSonic/Flux-Networks)
8.0.0 for [Horizon](https://github.com/horizon-rust/horizon), ported from the
ATM10 1.21.1 jar. One flat SDK package (mod API `0.2`): the code, the carried
assets and the carried data travel in one `fluxnetworks.hmod`.

**This is a partial port, deliberately.** Every family listed below is
implemented and proven in a real game by `tools/e2e.sh`; everything else in the
mod is a recorded gap in [`notes.md`](notes.md).

## What works

- **`flux_plug`** pulls FE from the blocks beside it, buffers it, and gives it
  to its network; **`flux_point`** takes FE from its network and pushes it into
  the blocks beside it; the three **storages** (2,000,000 / 16,000,000 /
  128,000,000 FE, moving 20,000 / 120,000 / 720,000 FE a tick) are network
  buffers, always the lowest priority. A joined **controller** also wirelessly
  charges the selected stack, the off hand, the non-selected hotbar slots and
  the armour slots its owner enables, and reports its network's transfer
  statistics.
- **The network is the `network_id` saved in each device**: plugs and points of
  the same id in the same dimension transfer to each other whatever the
  distance, by priority (and surge mode). A player's joined networks and
  wireless settings persist in the world save.
- **Comparator signal**: a flux device (the plug, point, three storages and the
  controller) answers a comparator beside it with its buffer's fill strength
  (0 to 15, the same value the `/fluxnetworks info` comparator column prints).
- **Connection booleans and shapes**: a plug or point arms toward neighbours
  that answer its energy side; the six booleans drive the carried multipart
  model and the collision/outline shape (centre box plus each connected side's
  cable and plate), proven by a stone-rest probe on every direction.
- **A server config** (`config/fluxnetworks-server.toml`): block/item
  blacklists, `enableFluxRecipe`, `enableChunkLoading`, the `[energy]` limit and
  tier defaults, `[networks] maximumPerPlayer`, and the persisted super-admin
  flag (`/fluxnetworks superadmin`).
- **Chunk loading**: a joined plug, point or controller can hold its chunk
  loaded (storages never do) while `enableChunkLoading` is on.
- **Creating flux**: left-clicking obsidian over bedrock or a flux block with
  redstone in the gap makes flux dust.
- **Network security**: each network has an owner, members at user/admin/blocked access
  and a public/encrypted/private level with an optional password; a device also
  remembers the player who placed it, and that device owner keeps access to its own
  device even where the network blocks them (upstream's `TileFluxDevice.mOwnerUUID`);
  joining a device to a network re-sets its owner to the joining player
  (`Messages.onTileNetwork`), and a broken device's drop carries the owner, so a
  non-player placement (a dispenser) restores it.
- `/fluxnetworks info|energy|network|priority|surge` - a readout and the operator
  controls (`surge` toggles a device's surge mode, upstream's configurator
  switch), standing in for the configurator GUI.
- **A device menu**: right-clicking any device (or the controller) opens a block
  menu with one item cell held by its block entity. The cell takes this mod's
  items and survives closing the menu; a player the device or its network blocks
  is refused the open with upstream's `Access denied: No permission` line, and a
  menu already open when they are blocked can neither take a stack in nor give
  one out (the device-owner-or-network rule the commands keep, applied to the
  open and the slot). A stack in the cell also survives breaking the device: the
  drop carries it and placing the drop restores it. Upstream's `FluxMenu` has no
  item slots at all - its tabs and buttons are the GUI the command surface
  stands in for.
- The seven blocks, four items, models, textures, languages, loot tables, tags
  and all 15 recipes are carried from the jar (`assets/`, `data/`; the carry
  pipeline is `tools/carry_content.py`).

## What does not work

See the gap list in [`notes.md`](notes.md). The short version: no configurator
GUI (the device menu is one item cell, not the GUI's tabs and buttons), no
Curios slots and no client colour/tint handler.

## Building

The slice pipeline is the author repository's GitHub Actions workflow
(`test/github-actions-fluxnetworks`, dispatched with `ports/tools/gh-slice.sh`):
the ladder (fmt, unit tests, clippy), the launcher native build and the full
in-game e2e with an inverted `SELFTEST` leg. Locally the package alone is packed
with:

```sh
cd ports/fluxnetworks && rm -f Cargo.lock && cargo horizon-mod build
```

`cargo horizon-mod` fetches the pinned SDK into `.horizon/sdk/` (gitignored, never
packed) and `build` packs `horizon-mod.toml`, `Cargo.toml`, `src/`, `assets/`,
`data/` and the root documents into `target/horizon-mod/fluxnetworks.hmod`; the
delivered copy lives in this directory. The native compile is the launcher's
(`horizon-launcher native-build . --instance <instance> --trust-native-code`).

Licence: MIT (Sonar Sonic, BloCamLimb). Local-only until the maintainer
approves publishing; see `notes.md`.
