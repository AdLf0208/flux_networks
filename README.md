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
- `/fluxnetworks info|energy|network|priority|surge` - a readout and the operator
  controls (`surge` toggles a device's surge mode, upstream's configurator
  switch), standing in for the configurator GUI.
- The seven blocks, four items, models, textures, languages, loot tables, tags
  and all 15 recipes are carried from the jar (`assets/`, `data/`; the carry
  pipeline is `tools/carry_content.py`).

## What does not work

See the gap list in [`notes.md`](notes.md). The short version: no configurator
GUI, no network security/members/passwords, breaking a device loses its stored
FE and settings, no Curios slots, no client colour/tint handler, and the
controller's GUI screens are absent.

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
