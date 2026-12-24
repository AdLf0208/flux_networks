# Flux Networks → Horizon — slice 1: one energy network

Ported from **Flux Networks 8.0.0** (`SonarSonic/Flux-Networks`, **MIT**), the
exact ATM10 NeoForge 1.21.1 jar `FluxNetworks-1.21.1-8.0.0.jar` (SHA-1
`183342f454428084748f2784c8efd748664a9f9c`, SHA-256
`29e511b2d76f85bd247aa213a92bb059ecc037fcc3fed82baffcff97b638d3a6`; kept at
`ports/_shared/licence-cache/`). Upstream behaviour was read from the
repository's `1.21` branch (commit
`ea8b6e0cf708098ab2f02bf5c3d5c1f0ed2a1f5f`, `mod_version=8.1.0-SNAPSHOT`) —
analysis only, this is a clean-room Rust rewrite. What was read and the numbers
extracted: [`FINDINGS.md`](FINDINGS.md).

**LOCAL-ONLY** until the maintainer approves publishing (ARCHITECTURE.md §8).
MIT is licence rank 0 (permissive); the approval is still required.

Status: **slice 1 implemented and verified in-game** — one energy network over
five blocks (`flux_plug`, `flux_point` and the three storages), with the seven
blocks and four items carried. Everything else in the mod is a recorded gap.
Since 2026-11-18 the port is **one flat SDK package** (`api = "0.2"`,
`fluxnetworks.hmod` 0.2.0): the native code, `assets/` and `data/` travel in the
same file, so installing it gives the blocks, the items and the behaviour. The
retired `.hnmod` (0.1.0) and the AE2 embedded-content workaround are history:
see `## Migration to the SDK format` at the end of this file.

## Class + tier, approach, licence

- **Class `content`, tier `machines`** (`ports/ledger.csv`, from
  `ports/_shared/source-map/atm10-sources.csv`), core, P0. The jar's
  `neoforge.mods.toml` says `license="MIT"` → **rank 0 (permissive)**.
- Queue position: rank 0, mechanics, core, no dependency on another unported
  mod. It is being ported now because it is the pack's wireless-energy base and
  the first mod in the queue whose only missing Horizon surface is a *network*
  (API 142 already moves FE between blocks).
- The pin's `docs/modpacks.md` shape for a `machines` tier is: a block entity,
  its state in NBT, a capability (FE), a tick, and the behaviour provable in
  game. This slice takes exactly that shape — no GUI, no menus, no screens,
  which the tier allows but the slice does not need.
- **The mod is not re-tiered**: the slice is `machines`. The GUI, the
  configurator and the client colour handler are `client` halves that are
  deferred, not silently dropped.

## What the slice is

One network, five blocks, one readout:

- **`fluxnetworks:flux_plug`** — pulls FE from the blocks beside it (up to its
  transfer limit and what the network asked for last cycle), buffers it, and
  gives it to the network.
- **`fluxnetworks:flux_point`** — takes FE from the network's plugs by
  priority, up to what the blocks beside it can accept, and pushes it there.
- **`fluxnetworks:basic_flux_storage` / `herculean_…` / `gargantuan_…`** —
  network buffers of 2,000,000 / 16,000,000 / 128,000,000 FE moving
  20,000 / 120,000 / 720,000 FE a cycle; both a source and a sink, and always
  the lowest priority in the network.
- **`fluxnetworks:flux_block`** and **`fluxnetworks:flux_controller`** are
  carried as blocks. The Flux Block is decorative upstream; the Controller's
  network statistics and wireless charging are a later slice.
- **`/fluxnetworks info|energy|network|priority`** — the readout the harness
  asserts on, and the harness controls (slice 1 has no configurator GUI).

## Behaviour (upstream → this port)

| | Upstream | This port |
|---|---|---|
| membership | `TileFluxDevice.mNetworkID`, persisted as `network_id`, `-1` = none; a device joins a `ServerFluxNetwork` only with a valid id | same: the int `network_id` in the block entity's compound, `-1` = unlinked; an unlinked device takes no part in any transfer (and does not pull) |
| cycle | `ServerFluxNetwork.onEndServerTick`: plugs and points sorted by descending priority, each point states what its consumers can take, a shared plug iterator feeds them | same algorithm in `runtime::plan_cycle`, unit-tested against upstream's iteration (including "a spent plug is passed over" and "a storage never feeds a storage") |
| priority | user `-9,999..9,999`; surge mode = `100,000`; a storage is always `priority - 1,000,000` | same constants (`PRI_USER_MIN/MAX`, `PRI_GAIN_MAX`, `STORAGE_PRI_DIFF`) |
| plug | buffer, `receive` capped by `min(limit, last cycle's request)`, `removeFromBuffer` capped by the limit per cycle | same: `runtime::pull_cap` + `plug_pull`, a per-cycle budget in `plan_cycle` |
| point | `mDesired = sendToConsumers(limit, simulate)`, `request = desired - buffer`, pushes `min(buffer, limit)` on cycle end | same: the support simulates the neighbours' room, `point_push` bounds the push |
| storage | capacity/transfer per tier, `request = min(capacity - buffer, limit - added)` | same, through the block's declared buffer and the runtime's `in_budget` |
| outside blocks | any block with the energy capability through that side, **never** an `IFluxDevice`, minus a configurable blacklist | any block with an API-142 buffer, **except a device of the same network** (see the deviation below); the blacklist is not ported (no config) |
| energy format | `long` | the int `energy` of API 142 (`Capabilities.Energy.BLOCK`), clamped on read; every default fits |
| FE movement | `EnergyHandlerUtil.move` between the device and its neighbour | `native_move_energy` (API 142) everywhere, so the engine keeps the books |
| when | the network ticks at the end of the level tick | `native_level_tick_post` (API 23): every device queues itself on its own tick, the pass reads them back and runs each network |
| block | metal, `strength(1.0, 1000)`, devices `noOcclusion`, six connection booleans + waterlogged, shape from `FluxShapes` | metal template with the same numbers, `occludes: false`, the six booleans declared, a static centre collision box |
| breaking | the loot table copies `fluxnetworks:device_config` and `stored_energy` into the item | the plain block drops; **the stored FE and the settings are lost** — gap |

## Hooks

| Hook (API) | Helper | What it does |
|---|---|---|
| `block_entity` (15) | `block_entity.rs` | The five devices get a block entity. |
| `block_entity_ticks` (15) | `ticks.rs` | They tick on the server. |
| `block_entity_energy` (142) | `energy.rs` | The FE buffer each device declares (capacity + per-call insert/extract = its transfer limit, all six faces). |
| `block_entity_tick` (17) | `tick.rs` | The device queues its position for the network pass. |
| `level_tick_post` (23) | `level_tick_post.rs` | One pass runs every network of the level: plug pulls, the cycle, point pushes, and the next cycle's request. |
| `register_commands` (8) | `register.rs` | `/fluxnetworks info\|energy\|network\|priority`. |
| `perform_command` (8) | `perform.rs` | The command bodies. |
| `world_lifecycle` | `world.rs` | Drops the queued positions and the per-network request when a world closes. |
| `content_root` (raw target, `native_data!` API 41) | `embedded_content.rs` | Writes the bundled `.hmod` out and appends it to the dev-mod list. |

Nine injections: **eight stamped hooks at v1** (`block_entity`,
`block_entity_ticks`, `block_entity_energy`, `block_entity_tick`,
`level_tick_post`, `register_commands`, `perform_command`, `world_lifecycle`) and
the one documented **raw target** `horizon_client::game::mods::content_root`
(not a hook — `native-hooks.json` does not list it), **0 unstamped hooks**. Two
pin facts shape the design (both recorded by earlier ports and re-confirmed
here):

- API 142's `native_energy`/`native_move_energy` work between **any two
  positions** in the level, not only adjacent ones (`native_energy.rs:190`
  checks only `from != to`) — which is exactly what makes a *wireless* network
  expressible: the plug and the point need not touch.
- `native_energy_at` refuses a block entity **that is ticking at that moment**,
  so every cross-block move runs at `level_tick_post`.

## Command (readout + harness controls)

```
Flux Plug at 1,100,0: 120000/800000 FE (comparator 3, network 1, limit 800000 FE/t, priority 0, t=412)
Flux Point at 3,100,0: 0/800000 FE (comparator 0, network 1, limit 800000 FE/t, priority 0, wants 120000, t=413)
Flux Storage at 0,100,0: 15880000/16000000 FE (comparator 15, network 10, limit 120000 FE/t, priority -1000000, t=414)
```

`t=` is the world game time, so the e2e can tell a fresh reply from a stale one.
`energy`, `network` and `priority` are harness controls, like `/powah set` and
`/mekanism energy`; upstream's equivalents are its configurator GUI, which is
not ported.

## Content (`.hmod`)

[`content/`](content/README.md) is generated from the jar by
[`tools/carry_content.py`](tools/carry_content.py) (`--check` re-reads and
diffs). 119 files: 7 blockstates, 8 block models, 11 item models, 11 26.3 item
definitions, 44 textures, 9 languages, 7 block declarations, 4 item
declarations, 7 26.3 loot tables, 7 recipes, 1 mod tag, 2 vanilla block tags.
The two custom recipe types (`flux_storage_recipe`, `config_wipe_recipe`) are
parked in `content/outside/` with the reason. Every patch is in
`content/README.md`.

## Embedded content (AE2 pattern) — one file ships both halves

The registry stores **one file per project** (playbook §1.0), so a port with both
halves cannot be listed faithfully: an `.hnmod` is code-only and an `.hmod` is
content. This bundle now carries its content, exactly as the merged AE2 entry
does:

- **`mixins/fluxnetworks/data/fluxnetworks-content.hmod`** is the built
  `content/fluxnetworks.hmod`, byte for byte (98,176 B,
  `0766d6f3…333cac`). `tools/package.py` packs the bundle's top-level
  `.rs`/`.toml` plus everything under `data/` as `mixins/<id>/data/…` (so
  `native_data!` compiles it in), with fixed zip timestamps. When the plan
  declares a `content_root` injection it **requires** `content/<id>.hmod` and a
  byte-identical `data/<id>-content.hmod` and refuses the bundle otherwise (both
  guards were exercised: a missing copy and a one-byte-different copy each exit
  1), so a rebuilt content mod can never ship stale inside it.
- **`mixins/fluxnetworks/embedded_content.rs`** with the `embedded-content`
  `[[injection]]` (`target = "horizon_client::game::mods::content_root"`, no hook,
  `kind = "HEAD"`, `cancellable = true`, bindings `root`/`enabled`/`dev`) writes
  the file to `.horizon-cache/fluxnetworks-embedded-content.hmod` when the copy
  on disk differs, appends it to the dev-mod list and returns its `content_root`.
  The helper calls `content_root` once more and stops at its own
  `dev.contains(&file)` guard, so the second call runs the vanilla body — the
  same one-level recursion AE2 uses. An unwritable cache logs
  `Horizon: Flux Networks' content could not be written to …` and `Continue`s
  (no content) instead of failing the game.
- The file goes to `std::env::current_dir()/.horizon-cache/`; the game only
  `set_current_dir`s for `--game-dir`, which this port's e2e never passes, so the
  cache is the e2e scratch root (`$SCRATCH`). The control leg blocks **that**
  path (a plain file), not a guessed one, so it cannot pass vacuously.
- `tools/package.sh` is the packaging step in one command: it rebuilds and
  checks the `.hmod` with the pin's `cargo-horizon-mod` (reproduces 98,176 B /
  `0766d6f3…`), re-syncs `data/`, packs the `.hnmod`, and runs
  `cargo horizon-mod check ../fluxnetworks.hnmod --kind native-mod`.

Verified in game with **only the bundle** (no `--dev-mod`): the whole network
scenario passes, the file the helper wrote is byte-identical to
`content/fluxnetworks.hmod`, and the control (same binary, `.horizon-cache`
unusable) leaves both ids unknown — `fluxnetworks:flux_plug` never arrives in
the inventory (`Unknown item 'fluxnetworks:flux_plug'`) and
`setblock … fluxnetworks:herculean_flux_storage` leaves `minecraft:air`
(`Unknown block type …`). `SELFTEST=1` still fails the flipped no-network
assertion (`EXIT:1`).

This makes the `.hnmod` the single listable artifact of this port; it does not by
itself publish it (licence approval is still required, ARCHITECTURE.md §8).

## Deviations and gaps (slice 1)

1. **A device of another network is an outside energy block.** Upstream refuses
   *every* `IFluxDevice` as an outside block. A one-bundle world has no other
   block with an FE buffer, so the network id is the boundary this slice
   models: a plug or point ignores the devices of its *own* network and treats a
   device of another network as an ordinary FE block. Consequence: two networks
   placed side by side exchange FE through their plugs and points. `FINDINGS.md`
   and the support module say so; the e2e's source and receiver are devices on
   networks 10 and 20.
2. **No configurator, no GUI.** Membership, priority and limit are set with
   `/fluxnetworks network|priority`; upstream sets them in the configurator
   screen. The `flux_configurator` and `admin_configurator` items are carried
   but inert.
3. **No wireless charging.** The controller's `FluxControllerHandler` charges
   players' items; the controller block is carried and does nothing.
4. **No security, members or network creation.** Upstream networks are created
   in the GUI with an owner, members, access levels and a password; here a
   network exists as soon as two devices share an id.
5. **No chunk loading, statistics, colours or connection rendering.** The
   `flux_connection` model and the connection booleans exist, but nothing sets
   the booleans, so a plug or point draws as its centre model.
6. **Waterlogging is not declared.** Upstream's connectors are
   `SimpleWaterloggedBlock`.
7. **Breaking a device loses its FE and its settings** (the loot table's
   `copy_components` is dropped, because `fluxnetworks:device_config` and
   `fluxnetworks:stored_energy` are components this port does not register).
8. **No block blacklist.** Upstream refuses a configurable list of blocks
   (default `actuallyadditions:block_phantom_energyface`) as outside energy
   blocks; this slice has no config.
9. **The storage upgrade and config-wipe recipes are not craftable** (custom
   recipe types upstream).
10. **`flux_dust` has no source recipe**: upstream's "creating flux" is a code
    recipe with no data file, so the crafting chain starts at `flux_core`.
    **Closed in slice 2** (`## Slice 2 — creating flux`): the mechanic is ported and every carried
    shaped recipe now crafts in game.
11. **A harness `energy` command writes a buffer directly.** It is a test
    control, not upstream gameplay (same precedent as `/powah set`).
12. **The slice is not the whole mod**: the controller's behaviour, the
    configurator, the GUI, the wireless network security model and the
    client-side colour/tint handler are unported.

## Verification

Pin `1d63e0a5`, mixins `5a64af93`. Full ladder, commands and the in-game
transcript: [`VALIDATION.md`](VALIDATION.md); evidence in
`ports/_shared/evidence/fluxnetworks/`.

| | Result | Evidence |
|---|---|---|
| `cargo fmt --check` | clean | `evidence/fluxnetworks/fmt.log` (`EXIT:0`) |
| `rustfmt --check mixins/fluxnetworks/embedded_content.rs` | clean | `fmt-helper.log` (`EXIT:0`) |
| `cargo clippy --all-targets -- -D warnings` | clean, 0 warnings | `clippy.log` (`EXIT:0`) |
| runtime tests | **24 passed, 0 failed** | `test.log` (`EXIT:0`) |
| `horizon.py check` | `cargo_exit 0`, 0 warnings, `stage_changed: true` (the new injection) | `check.log`, `cargo-check.log` |
| `horizon.py test` (embedded) | `cargo_exit 0`, **24 passed**, 1240 filtered | `test-embedded.log`, `cargo-test.log` |
| `horizon.py build` | `cargo_exit 0`, `fast` profile | `build.log`, `cargo-build.log` |
| e2e, **one file only** (no `--dev-mod`) | **PASS**, `EXIT:0`; control leg (same binary, `.horizon-cache` a plain file) leaves both ids unknown | `e2e-embedded.log` |
| `SELFTEST=1` (embedded) | **FAIL**, `EXIT:1` at the flipped no-network assertion | `e2e-embedded-selftest.log` |
| pre-embedding history (`--dev-mod content/`) | PASS `EXIT:0` / FAIL `EXIT:1` | `e2e-pre-embedding{,-selftest}.log` |
| `.hmod` | **98,176 B**, `0766d6f3…333cac`, 119 entries, content only, `no code: content only` | `package.log`; rebuilt 2026-11-10 |
| `.hnmod` (content embedded) | **92,951 B**, `f749c928…d7e95`, **14 entries** incl. `mixins/fluxnetworks/data/fluxnetworks-content.hmod` (98,176 B, the built `.hmod`) | `package.log` |
| `cargo horizon-mod check <file> --kind native-mod` | exit 0, `fluxnetworks 0.1.0 (native-mod, format native-1/1d63e0a5…/5a64af93…, for 26.3)` | `package.log` |
| `tools/package.py` twice | **reproducible**: same size and SHA-256 on this box | in-session (92,951 B / `f749c928…` both runs) |
| `check-e2e-logs.py fluxnetworks --strict` | **4/4 ok** | — |
| `upstream_ready.py fluxnetworks` | **READY**, exit 0 (MIT; one `.hnmod` with the content inside is no longer a split port) | — |

`evidence/fluxnetworks/` means `ports/_shared/evidence/fluxnetworks/`. The
format, clippy, test, check, embedded-test and build logs were re-taken on
2026-11-10 with `tools/evidence-ladder.sh` in one build-slot lease on the second
build machine (slot 6), **after** the embedding; `fmt-helper.log` is new with it
(the helper is not in the crate, so `rustfmt` checks it directly). The
`.hmod`/`.hnmod` were then rebuilt by `tools/package.sh`: the `.hmod` is
byte-identical to the previous one (98,176 B / `0766d6f3…`), the `.hnmod` now
carries the content and is 92,951 B / `f749c928…` with 14 entries.
`cargo-check.log`, `cargo-test.log` and `cargo-build.log` are the raw `cargo`
output that `horizon.py` writes to `target/` (disposable), copied next to its
JSON report.

**Why two packing runs gave two hashes.** The same sources packed on the second
machine give 92,880 B / `8d1b2ed4…`, on this box 92,951 B / `f749c928…`
(`package-remote.log` is the far-machine run). The zip's *contents* are
identical; the deflate stream differs because this box's Python links
**zlib-ng 1.3.1** while the far box links plain zlib 1.3.1. Each machine
reproduces its own bytes exactly (two consecutive runs here: `f749c928…` both
times), so nothing non-deterministic is in the bundle; the delivered file is the
one this box produces, and `cargo horizon-mod check … --kind native-mod` was run
on **it** (exit 0).

The red-first run of the implementing session (5 passed / 18 failed on stubs)
left no log, and its tally is 23, not 24 (a test was added after the red phase),
so it is reported as history and is **not** evidence. The green **24** is the
measured count.

The measured numbers the slice is judged on: **120,000 FE/t** through the
network (the herculean storage's transfer, on both the source's loss and the
receiver's gain over the same 8-tick window), **16,000,000 FE conserved** across
the four buffers with the flow stopped, a plug that never holds more than its
800,000 FE buffer, and a full storage that stops the source draining.

Skills: superpowers/using-superpowers, brainstorming, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices, rust-port. Embedding slice: superpowers/using-superpowers, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices (fmt, clippy `-D warnings`, tests)

## Review repairs (PR #599, 2026-11-11)

Review: `ports/_shared/horizon-mods/reviews/pr-599-fluxnetworks.md` (CHANGES_REQUESTED, 2 items + supplement).

| Reviewer's item | This job |
|---|---|
| 1. artifact not staged | **orchestrator** (no write access) |
| 2. relative link `(SonarSonic/Flux-Networks)` | already absolute; re-checked |
| supplement (1): `support.rs:139-140` overwrote the energy declaration for every block | **fixed** (see below) |
| supplement (2): neither archive carries the MIT notice | **fixed** by the packager (`mixins/fluxnetworks/LICENSE`) |

### the energy hook only writes for its own devices

`on_block_entity_energy` assigned `buffer_of(block)` unconditionally, so `None` for every
foreign block erased a buffer another bundle had registered. It now assigns only when
`buffer_of` returns a buffer for one of the five devices.

Tests (in `support.rs`, run as `game::fluxnetworks_state::tests`):
`a_block_that_is_not_a_device_keeps_the_buffer_it_already_had` (red on the old code) and
`a_flux_device_declares_its_own_buffer`.

Verified: `python3 tools/horizon.py test` in a build slot — staged compile `cargo_exit: 0`,
**26/26** embedded tests pass, including `game::fluxnetworks_state::tests::
a_block_that_is_not_a_device_keeps_the_buffer_it_already_had` and
`a_flux_device_declares_its_own_buffer`
(`ports/_shared/evidence/fluxnetworks/review-repairs-test.log`).

Artifact: `fluxnetworks.hnmod` **94,952 B** `e560bcde7bbde79501f5a45121eef93c2baa13e2207f17086df8002713c42a5a`
(content `fluxnetworks.hmod`).

## Migration to the SDK format (2026-11-18, SDK `0b14f8a`)

Horizon's mod-API merge (#16941, launcher ≥ 0.2.70, PR #17992) retired the `.hnmod` container, and
the registry closed every `.hnmod` submission on 2026-11-18 with one reason. This port's former
submission, **PR #853** (`fluxnetworks` 0.1.0), was closed by that purge. **0.2.0** is the same
behaviour republished as one flat SDK `.hmod`; the changelog text is at the end of this section.

- **Pin:** SDK nightly **`0b14f8acfd97fa2c750e42795249dcc981178ca4`** (2026-11-18,
  `package_format` 6, `content_api` "0.2", toolchain rust 1.99.1), horizon-mixins
  **`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`**, launcher 0.2.78, `cargo-horizon-mod` from
  `horizon-rust/horizon@main`. The SDK is cached in-tree at `../_shared/sdk/0b14f8a/` and was
  copied into `.horizon/sdk/` (gitignored, never packed) so the ladder ran offline.
- **Version:** the port's own **0.2.0** (the retired bundle was 0.1.0; a resubmission is always a
  new version).
- **Class + tier unchanged:** class **content**, tier **machines** — block entities, an energy
  capability and a per-level tick, over the same pure runtime. No machine or deep feature is added
  and none of the recorded gaps is closed by the format.
- **Licence:** read from the jar itself this wave — `FluxNetworks-1.21.1-8.0.0.jar`,
  `META-INF/neoforge.mods.toml` → `license="MIT"`, SHA-256
  `29e511b2d76f85bd247aa213a92bb059ecc037fcc3fed82baffcff97b638d3a6` (kept at
  `ports/_shared/licence-cache/`). MIT = **rank 0**; the port stays **local-only until the
  maintainer approves publishing** (ARCHITECTURE.md §8), unchanged by the migration.

### What moved, and where the retired tree is

Everything the retired format owned was **moved before the first build** into
`ports/_shared/evidence/fluxnetworks/retired-hnmod-0.1.0/` (the tool refuses a root holding
non-package paths: `tools/audit/` is a second crate, and a surviving `mixins/` or `content/` is
refused the same way). The retired tree is evidence, not deleted.

| 0.1.0 path | Now | Evidence |
|---|---|---|
| `mixins/fluxnetworks/runtime.rs` (630 lines) | `src/runtime.rs`, **`cp` + `cmp` clean** | `retired-hnmod-0.1.0/mixins/fluxnetworks/runtime.rs` |
| `mixins/fluxnetworks/support.rs` (675 lines) + 9 helper `.rs` files | `src/lib.rs` (the one `impl Hooks`, the `DevicePart` and the glue) | `retired-hnmod-0.1.0/mixins/` |
| `mixins/fluxnetworks/horizon-mixin.toml` (2 `[[module]]`, 9 `[[injection]]`) | no plan: `Registrar` declarations + typed `Hooks`/Part methods | `retired-hnmod-0.1.0/mixins/` |
| `mixins/fluxnetworks/data/fluxnetworks-content.hmod` + `embedded_content.rs` (AE2 pattern) | **gone**: the package carries `assets/` and `data/` itself | `retired-hnmod-0.1.0/mixins/` |
| `content/` (`horizon-mod.toml`, `assets/`, `data/`, `outside/`, `target/`, `fluxnetworks.hmod`) | `assets/` + `data/` at the package root; the rest is history | `retired-hnmod-0.1.0/content/` |
| `fluxnetworks.hnmod` (94,952 B, content embedded) | `fluxnetworks.hmod` (125,597 B, native **and** content) | `retired-hnmod-0.1.0/fluxnetworks.hnmod` |
| `compatibility.json`, `rust-toolchain.toml` | `[native]` in `horizon-mod.toml`; the pinned commit decides the toolchain | `retired-hnmod-0.1.0/` |
| `tools/horizon.py`, `package.py`, `package.sh`, `test_stage.py`, `test_template.py`, `notice.py`, `evidence-ladder.sh`, `hmod-load*.sh`, `e2e-remote.sh`, `tools/audit/`, `.github/`, the port's old `AGENTS.md` | deleted from the port: staging, `.hnmod` packaging, the content-notice re-zip and the plugin audit belong to the retired format | `retired-hnmod-0.1.0/tools/`, `…/tools-audit/`, `…/github/`, `…/AGENTS.md` |
| `Cargo.lock` | removed: it is packed and changes the artifact (trap 15) | not kept |

**Kept and updated:** `tools/e2e.sh` (same scenario and assertions; `GAME=`/`CONTROL_GAME=` for a
launcher-built game, `SELFTEST=1` unchanged), `tools/carry_content.py` (now writes `assets/` and
`data/` at the package root and parks the two code-recipe families in
`../_shared/evidence/fluxnetworks/outside/`), `notes.md`, `FINDINGS.md`, `VALIDATION.md` (marked
historical), `README.md` (rewritten for the flat layout), `LICENSE` and a new `LICENSE-NOTICE.md`,
both inside the package.

### File map (0.2.0)

| Path | What it is |
|---|---|
| `horizon-mod.toml` | the only manifest and identity: `id = "fluxnetworks"`, `version = "0.2.0"`, `api = "0.2"`, `side = "both"`, `capabilities = ["registries"]`, `[native]` pinned to `0b14f8a`/`e59da90` |
| `Cargo.toml` | one crate, `edition = "2024"`; its only dependency is `horizon-mod-api` from `.horizon/sdk/` |
| `src/lib.rs` | the one `#[mod_api::horizon_mod] impl Hooks` (`register`, `register_commands`, `run_mod_command`, `world_lifecycle`, `level_tick_post`), the `DevicePart`, the network pass and 5 glue tests |
| `src/runtime.rs` | the retired file, **byte-identical** (`0902dbea…8cdf`, `cmp` clean), 24 tests |
| `assets/`, `data/` | the carried content (90 + 28 files), moved from `content/` |
| `icon.png` | the jar's own `logoFile` (`assets/fluxnetworks/icon.png`), 256×256, 2,110 B, byte-identical |
| `LICENSE`, `LICENSE-NOTICE.md`, `README.md` | root documents, **inside** the package |
| `fluxnetworks.hmod` | the deliverable (125,597 B, sha256 `abf4aa1c…d399`) |
| `tools/e2e.sh`, `tools/carry_content.py` | the in-game scenario and the carry pipeline |

### Helper → hook table

Each former `[[injection]]` is now a typed method, a declaration, or a recorded gap; no hook was
dropped silently.

| 0.1.0 (hook, API, helper) | 0.2.0 | Notes |
|---|---|---|
| `embedded-content` (`content_root` raw target, HEAD, cancellable, `embedded_content.rs`) | **nothing** | the flat `.hmod` carries the content; the write-out, its static blob and its control leg are all gone |
| `block-entity` (`block_entity` 15, `block_entity.rs`) | five `Registrar::block_entity_type(block).blocks(&[block])` declarations + `BlockEntityPart::block_entity` → `Some(Compound::new())` | one type per block, so `entity.id()` is the block id as 0.1.0's `(id, compound)` pair made it |
| `block-entity-ticks` (15, `ticks.rs`) | `BlockEntityPart::block_entity_ticks` → `event.ticks = true` | the same five types |
| `block-entity-energy` (142, `energy.rs`) | `Registrar::block_energy(&block, buffer_of(block))`, five times | a **declaration**, not a hook: the game answers `horizon:energy` from it and keeps the amount in the entity's `energy` int |
| `block-entity-tick` (17, `tick.rs`) | `BlockEntityPart::block_entity_tick` → queue the position, `BlockEntityTickReply::Unchanged` | a ticked block entity is out of the world, so it only says where it is |
| `level-tick-post` (23, `level_tick_post.rs`) | `Hooks::level_tick_post` (`HostSide::Server`, `event.level`) | the whole cycle runs here, as in 0.1.0 |
| `register-commands` (8, `register.rs`) | `Hooks::register_commands` (four `Command::new` usages) | the four usages are unchanged |
| `perform-command` (8, `perform.rs`) | `Hooks::run_mod_command` + typed `CommandInvocation`, `Flow::Cancel` | readout text byte-identical (trap 7) |
| `world-lifecycle` (v1, `world.rs`) | `Hooks::world_lifecycle` | clears the queue and the last cycle's requests; `WorldPhase` is ignored, as before |
| `[[module]] runtime` | `pub mod runtime;` | the file itself is untouched |
| `[[module]] state` (`support.rs`) | `src/lib.rs` | no support module: the glue is one file and no `//!` header hides in it |
| `native_energy` / `native_move_energy` (142) | `LevelRef::capability(&ENERGY, …)` + `move_energy(host, from, to, max, tx)` inside `host.transaction` | see traps 2–5 |
| `native_with_mod_block_entity` | `host.block_entity(level, pos)` then `BlockEntityRef::data` / `merge_data` | the read and the two writes (`energy`, `network_id`/`priority`) |
| `game.native_dimension()` | `LevelRef` (the tick's `event.level`; `list_levels()` + `in_place` for a tick that is not told its level) | the queue and the limiter are keyed by `LevelRef`, not a dimension string |
| `game.world.game_time` | `LevelRef::game_time(host)` | the readout's `t=` |
| `game.native_feedback(Text::literal(..))` | `host.commands().feedback(Text::literal(..))` | same lines |
| `NativeCommand::new` / `::op` | `Command::new` / `Command::op` | same usages |

### The ladder (all in a `build-slot.sh` lease, `CARGO_INCREMENTAL=0`, no `--target-dir`)

`build-slot.sh` still speaks the retired tool, so it is the **slot guard**, not the driver: the SDK
crate is compiled in place against `.horizon/sdk/`, with no staging step and no staged tree.

| Step | Command | Result | Evidence |
|---|---|---|---|
| runtime only, before any glue | `cargo test --offline` | **24 passed**, 0 failed | `sdk-test-runtime.log` |
| glue red-first | `cargo test --offline` | **24 passed, 5 failed**, each `not yet implemented: …` | `sdk-glue-red.log` |
| tests | `cargo test --offline` | **29 passed**, 0 failed (24 `runtime::`, 5 `tests::`) | `sdk-test.log` |
| lints | `cargo clippy --all-targets --offline -- -D warnings` | exit 0, **0 warnings** | `sdk-clippy.log` |
| format | `cargo fmt --check` (**not** `--all`: that checks the fetched SDK) | clean | `sdk-fmt.log` |
| package | `rm -f Cargo.lock && cargo horizon-mod build` | `SDK 0b14f8a … in ./.horizon/sdk`, `Built ./target/horizon-mod/fluxnetworks.hmod` | `sdk-build.log` |
| registry check | `cargo horizon-mod check fluxnetworks.hmod` | **EXIT 0** (quoted below) | `sdk-check-fits.log` |
| fits the pinned build | `cargo horizon-mod fits fluxnetworks.hmod --build nightly` | `0b14f8a  made for`, **EXIT 0** | `sdk-check-fits.log` |
| second build | `rm -f Cargo.lock && cargo horizon-mod build` | **byte-identical**: 125,597 B, `abf4aa1c…d399` both times | `sdk-build-second.log`, `sdk-runtime-sha256.txt` |
| runtime untouched | `unzip -p fluxnetworks.hmod src/runtime.rs \| sha256sum` | `0902dbea…8cdf` = the retired file = `src/runtime.rs` | `sdk-runtime-sha256.txt` |
| content carry | `python3 tools/carry_content.py --check` | 0 diffs; `diff -r` against the retired `content/` clean | `sdk-content-carry.txt` |

`check` output, verbatim:

```
fluxnetworks 0.2.0 (native-mod, format native-1/0b14f8acfd97fa2c750e42795249dcc981178ca4/e59da9094f0c2fdda6c627fe9eff22dec6a906f0, for 26.3)
  125597 bytes, SHA-256 abf4aa1c21ac004147c08e0ba23d9779fc78690d0b7affd20f32416bdf6dd399, unsigned
  native source: unsandboxed; not executed by the registry check. Compile and test against the exact pinned Horizon and Mixins revisions before review.
```

`fits` output, verbatim:

```
Flux Networks:
0b14f8a  made for
```

The archive is **127 entries** (`sdk-package-entries.txt`): 7 root (`horizon-mod.toml`,
`Cargo.toml`, `LICENSE`, `LICENSE-NOTICE.md`, `README.md`, `icon.png`, `uses.json`), 2 `src/`
(`lib.rs`, `runtime.rs`), 90 `assets/` and 28 `data/`. **No `Cargo.lock`** (trap 15).

`uses.json` (`sdk-uses.json`, extracted from the package) is the migration's best summary: **244
surface entries** — 21 `hook:`, 29 `method:`, 53 `handle:`, 110 `type:`, 22 `trait:`, 3 `part:`, 2
`macro:`, 2 `fn:` and 2 `capability:`. The rows that name what this package really implements are
`hook:block_entity`, `hook:block_entity_ticks`, `hook:block_entity_tick`, `hook:level_tick_post`,
`hook:register_commands`, `hook:run_mod_command`, `hook:world_lifecycle`;
`method:BlockEntityPart::{block_entity,block_entity_ticks,block_entity_tick}`,
`method:DefaultCapabilitiesRegistrar::block_energy`, `method:Registrar::block_entity_type`/
`handle:Registrar::block_entity_part`, `method:EnergyHandler::{amount,capacity,insert,extract}`,
`fn:move_energy`, `handle:LevelRef::{capability,block,game_time,in_place}`,
`handle:BlockEntityRef::{data,merge_data}`, and the two capabilities `horizon:energy` +
`registries`. The tool's name matching also lists `hook:blocks` and `hook:command` (the words
`blocks` and `command` appear in `.blocks(&[…])` and `event.command`); neither hook is implemented
in `src/lib.rs`.

### Deviations the SDK forces (recorded, not hidden)

- **The energy capability reports no per-call insert/extract cap.** API 142's `EnergyView` exposed
  `max_insert`/`max_extract`, so 0.1.0 capped a point's `desired` and a plug's `offer` by the
  neighbour's per-call limit before planning. The SDK's `EnergyHandler` exposes only
  `amount`/`capacity` (and `insert`/`extract`, which clamp themselves), so the port plans from what
  the neighbour *holds* and *can hold*, and the destination's own handler decides how much of one
  call it takes. What a player sees is unchanged — the throughput stays the destination's per-call
  limit (the e2e's 120,000 FE/t measurement is the herculean storage's `max_insert`, and the move
  result feeds `pushed`/`pulled` so a partial move is accounted for) — but a point may now buffer up
  to its own limit for a cycle instead of only what one insert call can pass on. Recorded as an API
  gap: "the capability should report its per-call caps".
- **`block_entity` is a Part method, not a global hook.** The initial compound is unchanged (empty),
  and the five types are declared per block so a device's id is its block id, as the retired hook's
  `(id, compound)` pair made it.
- **A drain-only neighbour is counted as a consumer.** The capability answers for a side that reaches
  either a fill or a drain and reports `capacity`/`amount` but no `can_insert`/`can_extract`, so a
  point beside a block that only *gives* FE plans for its room, while the insert itself moves 0.
  Consequence: up to one point buffer (800,000 FE) can be pulled into the point and held there until
  a real consumer appears; nothing is created or destroyed, and a full point asks for nothing, so the
  source stops draining. 0.1.0 tested `can_insert` first and would not have pulled that energy at
  all. Recorded as an API gap: "a capability should say which way a side reaches" (`can_insert`).

### Gaps after the migration

1. **No in-game run at `0b14f8a`.** The scenario needs a game the **launcher built with this
   package** (`horizon-launcher native-build ports/fluxnetworks --instance <instance>
   --trust-native-code`); `horizon-launcher` is not installed and no game build exists at this pin
   (the shared binaries are at `1d63e0a5`/`41f822b6`). `tools/e2e.sh` was updated for that launch
   path (`GAME=`, optional `CONTROL_GAME=`, `SELFTEST=1` kept) and no 0.2.0 transcript is claimed.
   The 0.1.0 runs remain the behaviour's evidence, for a `src/runtime.rs` that did not change.
2. **No logger.** The SDK has no log service and a native mod may not add a crate, so the retired
   embedded-content helper's `log::warn!` fallback is gone; it had no successor need (content now
   ships in the package) and the rest of the slice never logged.
3. **Five block entity types, not one.** A declared type's id is what `entity.id()` answers, and the
   devices are told apart by that id, so one type per block keeps the 0.1.0 mapping exact; the price
   is five declarations instead of one.
4. Everything the 0.1.0 gap list records is unchanged: no configurator, GUI, wireless charging,
   controller behaviour, chunk loading, network security, statistics, colours or connection
   rendering; breaking a device still loses its FE and settings; no block blacklist; the two code
   recipe families are still parked (`../_shared/evidence/fluxnetworks/outside/`); `flux_dust` has
   no source recipe.
5. **`/fluxnetworks energy` is still a harness control**, as 0.1.0 documented (same precedent as
   `/powah set`).

### Upstream defects fixed

None found in this migration. The 0.1.0 repair (the energy helper overwrote every block's declared
buffer, review PR #599) was a **port** defect, fixed then; the format removes its cause entirely,
because `block_energy` is declared per block and no hook can write another block's answer. One
documentation correction, not a behaviour change: the example readout in this file claimed
`comparator 15` for `15880000/16000000`, while vanilla's formula (`1 + floor(14 * amount /
capacity)`) gives **14**; the new glue test pins 14.

### Traps this migration cost (new to this port)

1. **A retired path refuses the package, and `tools/audit/` is a crate.** The first attempt to
   build with the old tree present would have failed on `unexpected package path:
   tools/audit/src/main.rs`; `mixins/`, `content/` and the old tools were moved to the evidence
   folder **before** the first `cargo horizon-mod build`, as this file records above.
2. **Energy is a declaration, not a hook.** `Registrar::block_energy(&block, ModEnergyBuffer)`
   answers `horizon:energy`; the amount is not in the declaration, it lives in the block entity's
   saved `energy` int, so the runtime's `Device.buffer` read is unchanged and the engine keeps the
   books.
3. **`move_energy` replaces `native_move_energy`, and it takes two handles.** Read both
   `Capability<dyn EnergyHandler>`s through `LevelRef::capability(host, &ENERGY, pos, Some(side))`
   and call `move_energy(host, &from, &to, max, tx)` inside `host.transaction(…)`; that needs
   `HostTransaction` in scope, and it retries a partial insert with the accepted amount (a plugin
   answering more than asked aborts the move as `Overanswered`).
4. **`energy_amount`/`energy_capacity` are backend methods, not host methods.** A mod must go
   through the capability handler (`EnergyHandler::amount/capacity/insert/extract`); `&mut dyn
   ServerHost` exposes none of them.
5. **A capability asked through `None` is not "any face".** Pass `Some(side)`; all six faces are
   declared for both a fill and a drain, and the internal plug→point move asks through
   `Direction::Up` as 0.1.0 did. `energy_amount` also answers `None` for a block entity ticking
   right now, which is why every read and move runs at `level_tick_post`.
6. **`merge_data` answers `Ok(false)` for "no change".** That is a successful write of the value it
   already had, not a missing device: `/fluxnetworks energy 0` on an empty storage must still print
   `Energy set to 0 FE.` or the e2e's `load_energy` never sees its reply.
7. **The readout text is a contract.** The e2e parses `at X,Y,Z:` and `network …`; the SDK's typed
   `RunModCommandEvent` changes the *routing* (a parsed command with typed arguments) but not the
   line, which is produced by a pure `status_line` the glue test pins byte for byte.
8. **A command the dispatcher refuses never reaches the hook.** A bad `<pos:block_pos>` or
   `<amount:integer>` is refused while parsing, so 0.1.0's "must be a whole number" answers are
   only reachable for a wrong field type; they are kept for that case, and the *missing* argument
   case still prints the usage line.
9. **`BlockEntityTickReply::Unchanged` keeps a passive tick cheap.** The dispatch defaults the reply
   to `Changed`; a device that only queues its position answers `Unchanged` so it does not dirty the
   chunk every tick.
10. **`block_entity_part` on five types.** Bind each `BlockEntityTypeKey` in a local first (a
    `Registrar` call inside the argument list is a second mutable borrow), and `expect` the
    `Result`: the type was declared on the line above, so a refusal is a programming error.
11. **`register` is where the identity is decided.** The type id is the block id, so
    `device_kind(block)` and `device_kind(entity.id())` agree; declaring one shared type would have
    broken the readout's kind lookup.
12. **No `rust-toolchain.toml`, no `rust-version`.** The crate is edition 2024 and was compiled here
    with rustc 1.97.0 while `sdk.json` declares 1.99.1; the launcher's toolchain builds the package,
    so pinning either would only break a box.
13. **`cargo horizon-mod check` with no file checks host *and* wasm.** Use `check <file.hmod>` for
    the package and `cargo test`/`clippy` for the native build.
14. **A packed `Cargo.lock` changes the artifact.** `cargo test`/`clippy` write one; `rm -f
    Cargo.lock` immediately before `cargo horizon-mod build` and keep it gitignored. Two builds
    then agree byte for byte (125,597 B, `abf4aa1c…d399`).
15. **`cargo fmt --check`, never `--all`.** `.horizon/sdk` is a path dependency, so `--all` reports
    the fetched SDK's own files.
16. **The remote runner has no copy of the port.** `build-slot.sh run` forwarded the first test to
    the second machine and answered `cd: ports/fluxnetworks: No such file or directory`; every step
    here ran with `BUILD_LOCAL=1` in a local lease.

### Changelog for the resubmission (supersedes #853)

> Supersedes **#853**, closed because Horizon retired the `.hnmod` container (#16941 / #17992).
> Changes for `api = "0.2"`: one flat SDK package (`horizon-mod.toml` + `Cargo.toml` + `src/lib.rs`
> + `assets/` + `data/`), `[native]` pinned to nightly
> `0b14f8acfd97fa2c750e42795249dcc981178ca4` and mixins
> `e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.78, for 26.3. The nine retired
> injections became five typed hooks (`register`, `register_commands`, `run_mod_command`,
> `world_lifecycle`, `level_tick_post`), three `BlockEntityPart` methods, five
> `Registrar::block_entity_type` and five `Registrar::block_energy` declarations, and an energy
> flow through `LevelRef::capability(&ENERGY, …)` + `move_energy` in a transaction instead of the
> old `native_energy`/`native_move_energy` pair; the content half now travels in the same package,
> so the embedded `.hmod`, its `content_root` write-out and the cache control leg are gone;
> `src/runtime.rs` and its 24 tests are unchanged, byte for byte. Package: 127 entries,
> **125,597 B**, sha256 `abf4aa1c21ac004147c08e0ba23d9779fc78690d0b7affd20f32416bdf6dd399`,
> `check` and `fits` exit 0, built twice with identical bytes. No 0.2.0 in-game run: the launcher
> is not installed here (gap 1).

### Migration verification

| Check | Command | Result |
|---|---|---|
| Runtime carried | `cmp` retired vs `src/runtime.rs`, and `unzip -p … src/runtime.rs \| sha256sum` | `0902dbea…8cdf` three times (`sdk-runtime-sha256.txt`) |
| Runtime tests in the new crate, before the glue | `cargo test --offline` | **24 passed**, 0 failed (`sdk-test-runtime.log`) |
| Glue red first | the same, with `todo!()` bodies | **5 failed** of 29 (`sdk-glue-red.log`) |
| Tests with the glue | `cargo test --offline` | **29 passed**, 0 failed (`sdk-test.log`) |
| Lints | `cargo clippy --all-targets --offline -- -D warnings` | exit 0, 0 warnings (`sdk-clippy.log`) |
| Formatting | `cargo fmt --check` | clean (`sdk-fmt.log`) |
| Package | `rm -f Cargo.lock && cargo horizon-mod build` | exit 0 (`sdk-build.log`) |
| Registry check | `cargo horizon-mod check fluxnetworks.hmod` | exit 0, 125,597 B, `abf4aa1c…d399` (`sdk-check-fits.log`) |
| Fits the pinned build | `cargo horizon-mod fits … --build nightly` | `0b14f8a  made for`, exit 0 |
| Same package twice | `cargo horizon-mod build` again | 125,597 B, `abf4aa1c…d399` both times (`sdk-build-second.log`) |
| Content carry unchanged | `carry_content.py --check`, `diff -r` | 0 diffs, 118 files byte-identical (`sdk-content-carry.txt`) |
| Entries | `unzip -l fluxnetworks.hmod` | 127, no `Cargo.lock` (`sdk-package-entries.txt`) |
| Uses | `unzip -p fluxnetworks.hmod uses.json` | 244 entries (`sdk-uses.json`) |

Skills: superpowers/using-superpowers, brainstorming, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices, rust-port

## Review fixes (2026-11-18)

Source review of PR **#1239** (`var/review/1239-fluxnetworks.md`). Both findings are fixed in
**0.2.1**, and the first in-game run of the 0.2.x package (which this job also completed) found and
fixed a carried-data defect that stopped the world from loading at all.

| # | Finding (`file:line`) | What a player could do | Fix | Test that pins it |
|---|---|---|---|---|
| 1 | `src/lib.rs:281` — level-0 energy/network/priority on any loaded device | a non-operator created or erased FE and reassigned or redirected another player's network at coordinates they chose, with no distance or ownership check | `declare_commands` registers all four usages (`info`, `energy`, `network`, `priority`) with `Command::op(…, 2)`; the dispatcher refuses them below game-master permission before any listener runs. All four are the harness surface for upstream's configurator GUI, which is not ported, so they are operator diagnostics | `tests::the_device_commands_are_operator_only` — RED on the 0.2.0 registration (`left: 0, right: 2`, `evidence/fluxnetworks/review-test-red.log`), GREEN after |
| 2 | `src/lib.rs:240` — a limiter entry per network id, only cleared at a world lifecycle event | reassigning devices to new ids through the operator command grew the table (and the linear search per tick) without bound | `BoundedLimiter`: at most **256** networks (`LIMITER_CAP`), oldest first out, one value per `(level, network)`; a forgotten network simply starts from a full pull again next cycle, so no energy is lost. `world_lifecycle` still clears it | `tests::the_limiter_table_is_bounded` — RED on the unbounded table (1024 entries kept vs the 256 cap), GREEN after; it also pins that updating a remembered id neither grows the table nor moves it |

### Carried-data defect the first run exposed (fixed, not reproduced)

The first `launcher-game.sh run fluxnetworks` (0.2.1, before this fix) ended `EXIT:1` with the
server refusing to load: *"Couldn't parse data file {fluxnetworks:blocks/…@minecraft:loot_table}
.pools[0].condition: No key type in predicate {\"condition\":\"minecraft:survives_explosion\"}"*
(`evidence/fluxnetworks/first-run-loot.log`). All **seven** carried block loot tables still had the
1.21.1 wrapper `{"condition": {"condition": "minecraft:survives_explosion"}}`. The 26.3 shape is the
typed condition `{"condition": {"type": "minecraft:survives_explosion"}}`
(`ports/_shared/AGENT_MOD_STRUCTURE.md` §6), which is what powah's carried tables already use.
Each file is now `{"condition": {"type": "minecraft:survives_explosion"}}` and the world loads.
This is **fail-capable evidence by itself**: with the old bytes the server stops at the first tick,
so the e2e cannot run at all. (The carry came from the 1.21.1 jar; the upgrade was missed, not an
upstream bug.)

### Verification (0.2.1)

| Step | Command | Result |
|---|---|---|
| unit tests | `cargo test` | **31 passed**, 0 failed (`evidence/fluxnetworks/sdk-test.log`) |
| lints | `cargo clippy --all-targets -- -D warnings` | exit 0, no warning (`evidence/fluxnetworks/sdk-clippy.log`) |
| formatting | `cargo fmt --check` | exit 0, empty (`evidence/fluxnetworks/sdk-fmt.log`) |
| package, twice | `rm -f Cargo.lock; cargo horizon-mod build` ×2, `cmp` | **byte-identical**, 126,922 B (`evidence/fluxnetworks/sdk-build{,-second}.log`) |
| registry check | `cargo horizon-mod check fluxnetworks.hmod` | **exit 0**, 126,922 B, SHA-256 `9e4c845c…c65d06` (`evidence/fluxnetworks/sdk-check.log`) |
| fits the build | `cargo horizon-mod fits fluxnetworks.hmod --build nightly` | `Flux Networks: / 0b14f8a  made for`, **exit 0** (`evidence/fluxnetworks/sdk-fits.log`) |
| in-game | `ports/tools/launcher-game.sh run fluxnetworks` | `PASS: …` + `EXIT:0` (`evidence/fluxnetworks-e2e/e2e-launcher.log`) |
| control (same Nightly, no package) | `GAME=$CONTROL_GAME … bash ports/fluxnetworks/tools/e2e.sh` | `FAIL: expected fluxnetworks:herculean_flux_storage at 0,100,0, got 'minecraft:air'` + `EXIT:1` |
| selftest | `SELFTEST=1 …` | `FAIL: SELFTEST flipped: an unlinked network moved no energy, as it should` + `EXIT:1` |
| log gate | `python3 ports/tools/check-e2e-logs.py fluxnetworks-e2e --strict` | `logs=3 ok=3 missing-exit=0 bad-exit=0`, exit 0 |

Harness-only change: the scenario's scratch and socket paths now honour `E2E_TMP`
(`${E2E_TMP:-/tmp/opencode}`), because this box's `/tmp` is a full tmpfs (the launcher wrapper
exports `E2E_TMP` under `~/.cache/horizon-e2e`). No assertion changed.

**A rebuild is needed after a data-only change.** `launcher-game.sh run` reuses an existing export,
and `built_tag` matches a built version by a byte-identical `horizon-mod.toml`; a changed `data/`
file does not invalidate either, so the first run after the loot fix still loaded the old content.
Removing that mod's `versions/native-*` folder and its export forced the rebuild. Recorded so the
next data-only fix does not lose a run.

Package: `fluxnetworks.hmod`, **126,922 B**, sha256
`9e4c845c1931599da64e82ae678a51ada7f715ef458057feb88b63b578c65d06`.

## Slice 2 — creating flux: the flux-dust source, and the seven carried recipes proven (2026-11-21)

**Pin:** Horizon `0a875da91dbb0fdcb7ba8c42c11341aa229af51a` (Nightly 2026-11-20) + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` 0.2. Version
**0.2.2**. The manifest moved with the campaign pin this wave; `cargo horizon-mod update` reported
"none of the 346 items it uses changed", so no source had to change for the repin.

### The gap this slice closes

`## Deviations and gaps (slice 1)` item 10:

> 10. **`flux_dust` has no source recipe**: upstream's "creating flux" is a code
>     recipe with no data file, so the crafting chain starts at `flux_core`.

Measured in the shipped 0.2.1 data: `flux_core`, `flux_block`, `flux_plug`, `flux_point`,
`flux_controller`, `basic_flux_storage` and `flux_configurator` **all need
`fluxnetworks:flux_dust`**, and nothing produced it. All seven carried recipes were dead data: a
player could not obtain a single Flux Networks item in survival, however long they played. This is
the highest-value remaining family, and it is a **recipe** family, which the parity rule names as
the sharpest case.

### What upstream does (analysis; clean-room rewrite)

`SonarSonic/Flux-Networks` branch `1.21`, commit `ea8b6e0cf708098ab2f02bf5c3d5c1f0ed2a1f5f`
(shallow clone at `ports/_shared/upstream/fluxnetworks`, deleted after these findings were recorded).

| File | What it fixes |
|---|---|
| `register/EventHandler.onPlayerInteract` (`LeftClickBlock`, `receiveCanceled`) | **the mechanic.** The clicked block must be **obsidian**; the block **two below** must be **bedrock** or **a flux block**. Every **redstone** item entity inside `new AABB(pos.below())` — the one-block gap between them — is counted and discarded, stopping at `itemCount >= 512`. That many **flux dust** item entities spawn at the click (`.setNoPickUpDelay()`, motion `(0, 0.2, 0)`), the obsidian is removed, and one `nextDouble() > Math.pow(0.9, itemCount >> 3)` roll decides whether the gap becomes **cobblestone** (the press collapses) or **the obsidian** (it slid down one). Sounds: `entity.dragon_fireball.explode` for cobblestone, `entity.generic.explode` otherwise; `ParticleTypes.LAVA` count `Mth.clamp(itemCount >> 2, 4, 64)`. The click is cancelled. |
| `FluxConfig` (`general`) | `enableFluxRecipe` default **true** ("redstone being compressed with the bedrock and obsidian to get flux dusts"). |
| `client/jei/CreatingFluxRecipeCategory.getRecipes` | the JEI family is exactly two recipes — bedrock base and flux-block base, obsidian crusher, redstone in, flux dust out — which is the upstream statement of the two bases. |
| `register/RegistryItems`, `common/item/FluxDustItem` | `flux_dust` is a plain item with a tooltip (already carried by the port). |
| `EventHandler.onEntityAdded` (`FireItemEntity`, "old recipe") | **commented out upstream** — dead code, not ported. |

**Tier:** class `content`, tier `machines`, unchanged. This is a block-interaction rule with item
entities, block state and a level random — below the tier's ceiling (no block entity, no menu, no
renderer), so the row is not re-tiered and nothing above `machines` is attempted.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `CREATION_ENABLED`, `CREATION_CAP` (512), `creation_base_ok`, `is_crusher`, `created_dust`, `GapAfter`, `gap_after`, `creation_particles` — the whole rule, pure, with 5 new tests |
| `src/lib.rs` | the `left_click_block` hook (the slice's one new hook), `flux_creation_site`, `take_redstone`, the dust spawn, and a `CreationKeys` cache resolved in `register` (`item_key`, `block_key`, `particle_key`) — **2 new glue tests**, 37 tests in total |
| `tools/craft_check.py` | **new**: reads each carried `data/fluxnetworks/recipe/*.json`, gives exactly the pattern's ingredients, places them with right-clicks (grid 100–108, result 200), asserts the declared id and count, that the result reached the inventory, that the grid is empty and that **every ingredient was consumed by its declared count**; two wrong patterns must leave the result empty. Adapted from the proven `bigreactors/tools/craft_check.py`, but the patterns are read from the package instead of transcribed. |
| `tools/e2e.sh` | five creation phases + the crafting phase, before slice 1's network phases (which are unchanged); launch moved `--headless` → `--offscreen`, because `click-slot` needs a renderer |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.1 → **0.2.2**; `[native] horizon` → `0a875da…` |

The mechanic's site, as the hook sees it:

```rust
fn flux_creation_site(clicked: &str, base: &str) -> bool {
    runtime::is_crusher(clicked) && runtime::creation_base_ok(base)
}
```
with `is_crusher` = `minecraft:obsidian` and `creation_base_ok` = `minecraft:bedrock` or
`fluxnetworks:flux_block`, both pinned by tests.

### TDD: red, then green

The family's rule first, as runtime tests, before any implementation:

```
error[E0425]: cannot find function `creation_base_ok` in this scope
error[E0433]: cannot find type `GapAfter` in this scope
error[E0425]: cannot find function `creation_particles` in this scope
error: could not compile `fluxnetworks` (lib test) due to 33 previous errors
```

(`ports/_shared/evidence/fluxnetworks/slice2-red.log`.) Then the glue's own red:

```
error[E0425]: cannot find function `flux_creation_site` in this scope
error: could not compile `fluxnetworks` (lib test) due to 5 previous errors
```

(`slice2-glue-red.log`.) Green: **37 passed, 0 failed** (`sdk-test.log`), clippy 0 warnings
(`sdk-clippy.log`), `cargo fmt --check` clean (`sdk-fmt.log`).

### The in-game leg (launcher 0.2.92, Nightly `nightly-2026-11-20-0a875da`)

`ports/_shared/evidence/fluxnetworks-e2e/e2e-launcher.log` — `PASS` + `EXIT:0`. The creation
phases, verbatim:

```
== creating flux: a stone base is refused (the differential) ==
  redstone in the gap: 8 in 1 stack(s); dust 0
  after the click: obsidian at 6,102,6 is 'minecraft:air', gap 'minecraft:air', redstone left 8, dust 0
== creating flux: 8 redstone between bedrock and obsidian ==
  redstone left 0; obsidian at 8,102,8 is 'minecraft:air'; gap 'minecraft:cobblestone'
  dust 0 -> 8
== creating flux: no redstone, nothing happens ==
  dust 8 -> 8; gap 'minecraft:air'; redstone 0
== creating flux: a flux block is the other base ==
  dust 8 -> 16; gap 'minecraft:obsidian'
== creating flux: 576 redstone gives 512 dust and leaves a stack ==
  redstone in the gap: 576 in 9 stacks
  redstone left 64 in 1 stack(s)
  dust 16 -> 528
== the seven carried shaped recipes, in a real crafting table ==
  block(17,100,10) = minecraft:crafting_table
flux_core -> {"count": 4, "item": "fluxnetworks:flux_core", "slot": 200}
basic_flux_storage -> {"count": 1, "item": "fluxnetworks:basic_flux_storage", "slot": 200}
flux_block -> {"count": 1, "item": "fluxnetworks:flux_block", "slot": 200}
flux_configurator -> {"count": 1, "item": "fluxnetworks:flux_configurator", "slot": 200}
flux_controller -> {"count": 1, "item": "fluxnetworks:flux_controller", "slot": 200}
flux_plug -> {"count": 1, "item": "fluxnetworks:flux_plug", "slot": 200}
flux_point -> {"count": 1, "item": "fluxnetworks:flux_point", "slot": 200}
flux_core with minecraft:redstone (control) -> null
flux_plug with minecraft:iron_ingot (control) -> null
CRAFTED: 7 carried shaped recipes, each with its declared id and count, its ingredients consumed, and two wrong patterns left empty
```

The `flux_core` row consumed **4 of the flux dust the mechanic had just produced** (its dust is
read from the inventory, not given), so the chain redstone → dust → core is one continuous run.
The two wrong-pattern controls are in the log with a `null` result slot, and one differential is a
*block*: obsidian on **stone** keeps its redstone and makes no dust (the same shape that works on
bedrock two blocks above), so the base test cannot pass vacuously.

Three legs, each fail-capable (`ports/_shared/evidence/fluxnetworks-e2e/`):

| Leg | Result | Log |
|---|---|---|
| the same command on the package | `PASS` + `EXIT:0` | `e2e-launcher.log` |
| the same command on the **same Nightly without the package** (`GAME=$CONTROL_GAME`) | `FAIL: the redstone was not consumed (8 left)` + `EXIT:1` | `e2e-launcher-control.log` |
| `SELFTEST=1` (flips the stone-base assertion) | `FAIL: SELFTEST flipped: the redstone survived a stone base, as it should` + `EXIT:1` | `e2e-launcher-selftest.log` |

`python3 ports/tools/check-e2e-logs.py fluxnetworks-e2e --strict` → `logs=4 ok=4
missing-exit=0 bad-exit=0`.

### Coverage (parity rule)

| Family (the jar's) | State | Where |
|---|---|---|
| creating flux — bedrock base | **tested** | e2e `creating flux: 8 redstone between bedrock and obsidian` (8 redstone → 8 dust, obsidian consumed, gap obsidian or cobble) |
| creating flux — flux-block base | **tested** | e2e `a flux block is the other base` (8 → 8 dust) |
| creating flux — base test | **tested** | e2e `a stone base is refused` (differential: redstone left) |
| creating flux — nothing to press | **tested** | e2e `no redstone, nothing happens` |
| creating flux — 512 cap | **tested** | e2e `576 redstone gives 512 dust and leaves a stack` (512 dust, exactly one 64 stack left) |
| creating flux — cobblestone roll / obsidian roll | **tested** | both outcomes observed across the runs (`gap 'minecraft:obsidian'` and `'minecraft:cobblestone'`); the rule is pinned by `a_bigger_batch_turns_the_gap_to_cobblestone_more_often` |
| creating flux — dust into a recipe | **tested** | the `flux_core` row consumes 4 of the dust the mechanic made |
| recipe `flux_core` (4) | **tested** | craft_check, declared id/count, 4 dust + 4 obsidian + 1 ender eye consumed |
| recipe `flux_block` | **tested** | craft_check (5 dust + 4 cores) |
| recipe `flux_plug` | **tested** | craft_check (4 cores + 1 flux block) |
| recipe `flux_point` | **tested** | craft_check (4 cores + 1 redstone block) |
| recipe `flux_controller` | **tested** | craft_check (5 flux blocks + 1 core + 2 dust) |
| recipe `basic_flux_storage` | **tested** | craft_check (6 flux blocks + 2 glass panes) |
| recipe `flux_configurator` | **tested** | craft_check (2 dust + 1 ender eye + 2 obsidian) |
| recipe type `fluxnetworks:flux_storage_recipe` (2) | **not ported** | a custom recipe type; the data files are parked in `../_shared/evidence/fluxnetworks/outside/`. **Now expressible**: the pin has `Registrar::register_recipe_type` + `add_recipe_serializer`, so this is a candidate slice, not a gap in the pin. |
| recipe type `fluxnetworks:config_wipe_recipe` (6) | **not ported** | same (custom recipe type, same `register_recipe_type` route) |
| JEI "creating flux" page | **not ported** | client half; JEI is not a Horizon surface |
| lava particles at the click | **requested, not measured** | `send_particles` with `particle_key("minecraft:lava")` and `Mth.clamp(count >> 2, 4, 64)`; the leg is `--offscreen` and no screenshot is claimed, so this is "code path exercised", not visual evidence |
| both explosion sounds | **requested, not measured** | `play_sound` with the two vanilla events (`HORIZON_NO_AUDIO` is set in the leg) |

### Deviations and API gaps (slice 2)

1. **The dust ships as 64-stacks, not one entity.** Upstream spawns one item entity holding the
   whole batch (`new ItemStack(FLUX_DUST, itemCount)`), up to 512. `LevelRef::spawn_item_with_motion`
   refuses a stack above the item's limit — a 512-dust stack spawned **nothing** (measured: the
   first cap run produced no dust entity at all), so the port spawns `ceil(dust / 64)` entities of at
   most 64. The total, the count and the pickup are identical; recorded as an API difference.
2. **A stack that crosses the 512 cap is consumed whole.** Upstream counts a stack and discards it,
   then breaks at `itemCount >= 512`, so 9 stacks of 64 give 512 dust and the 9th stack survives only
   because the break runs *before* it. That is upstream's own arithmetic and is kept (the e2e pins
   it: 576 redstone → 512 dust, 64 left).
3. **The config option is not ported** (`enableFluxRecipe`, default true). There is no config
   surface in this package, so the mechanic is always on, which is what a default player gets.
   Recorded rather than invented.
4. **The removed obsidian is written with `NEIGHBORS | CLIENTS`.** `ctl block` reads the client's
   level, and the first version wrote the removal with no flags (`NONE`), so the *server* had air
   while the client still showed obsidian and the e2e read obsidian back — a harness-visible
   difference that also matters to a player whose client would keep a ghost block. Vanilla's
   `removeBlock` uses the same update flags.
5. **No logger.** The SDK has none (recorded since the migration); a spawn the game refuses is
   skipped silently, which is why the split in deviation 1 is a rule, not a fallback.
6. **No JEI/EMI page and no client half.** Out of tier.

No upstream *defect* was found in this slice; the 512 rounding above is upstream's design, recorded
as a deviation.

### Gaps after slice 2

Everything the migration's gap list records still stands, except:

- **closed:** `flux_dust` has no source recipe (this slice);
- **closed by measurement:** the seven carried shaped recipes are no longer dead data;
- **new, and now expressible:** the two custom recipe types (`flux_storage_recipe`,
  `config_wipe_recipe`) can be registered at this pin (`register_recipe_type` +
  `add_recipe_serializer`) — a later slice, not a blocker;
- still open: no configurator GUI, no wireless charging, no chunk loading, network security,
  statistics, connection rendering, waterlogging, breaking a device losing its FE/settings, the
  block blacklist, and the client colour/tint half.

### Ladder (0.2.2, `build-slot.sh` leases, `CARGO_INCREMENTAL=0`, no `--target-dir`)

| Step | Command | Result | Evidence |
|---|---|---|---|
| tests | `cargo test --offline` | **37 passed**, 0 failed | `sdk-test.log` |
| lints | `cargo clippy --all-targets --offline -- -D warnings` | exit 0, **0 warnings** | `sdk-clippy.log` |
| format | `cargo fmt --check` | clean | `sdk-fmt.log` |
| package ×2 | `rm -f Cargo.lock; cargo horizon-mod build`, twice, `cmp` | **byte-identical**, 133,581 B | `sdk-build.log`, `sdk-build-second.log` |
| registry check | `cargo horizon-mod check fluxnetworks.hmod` | **exit 0**, 133,581 B, SHA-256 `a6d7c93e…f38b4` | `sdk-check.log` |
| fits the pin | `cargo horizon-mod fits fluxnetworks.hmod --build 0a875da` | `0a875da  made for`, exit 0 | `sdk-fits.log` |
| fits a **different** build | `cargo horizon-mod fits fluxnetworks.hmod --build 0b14f8a` | `0b14f8a  fits`, exit 0 | `sdk-fits.log` |
| package gate | `python3 ports/tools/verify-sdk-package.py fluxnetworks` | **1/1** | this session |
| entries | `unzip -l fluxnetworks.hmod` | **127 entries**, no `Cargo.lock` | `slice2-package-entries.txt` |
| uses | `unzip -p fluxnetworks.hmod uses.json` | `made_for 0a875da…`, **345 entries** | `slice2-uses-summary.txt` |
| runtime in the package | `unzip -p … src/runtime.rs \| sha256sum` | `8cbbdb78…a06fe4f`, same as the tree | this session |

`check` output, verbatim:

```
fluxnetworks 0.2.2 (native-mod, format native-1/0a875da91dbb0fdcb7ba8c42c11341aa229af51a/e59da9094f0c2fdda6c627fe9eff22dec6a906f0, for 26.3)
  133581 bytes, SHA-256 a6d7c93ecf4b9db2dcd81669bae99dc1194889a71ccbf79b24b94bd58e5f38b4, unsigned
  native source: unsandboxed; not executed by the registry check. Compile and test against the exact pinned Horizon and Mixins revisions before review.
```

`fits`, both lines in one log (`sdk-fits.log`):

```
== fits --build 0a875da (the pin: made for) ==
Flux Networks:
0a875da  made for
FITS_PIN_EXIT:0
== fits --build 0b14f8a (the previous build: the real check) ==
Flux Networks:
0b14f8a  fits
FITS_OLD_EXIT:0
```

### Traps this slice cost

1. **`ctl block` reads the client level.** A server-side write without `CLIENTS` leaves a ghost block
   the harness reads back (see deviation 4). Use `NEIGHBORS | CLIENTS`, as vanilla's `UPDATE_ALL`.
2. **A player one block from the press eats the redstone.** The first run measured 0 redstone because
   the player stood adjacent and picked the pile up before the click; the press is now worked from two
   blocks away and the pile is collected afterwards.
3. **A leftover pile poisons the next assertion.** The stone-base control must *keep* its redstone, so
   it is killed (`execute positioned … run kill @e[type=minecraft:item,distance=..2]`) before the
   later phases; counting by radius around the player alone is not enough.
4. **Spawn a batch as stacks, never as one oversized stack** (deviation 1) — the refused spawn is
   silent and the redstone is already gone.
5. **`click-slot` needs a renderer**: the leg launches `--offscreen`, not `--headless`.
6. **The launcher reuses a build whose `horizon-mod.toml` is unchanged.** A source-only edit inside
   the same version is invisible until the `versions/native-*` folder carrying the mod *and* the
   export under `~/.cache/horizon-e2e/<pin>/<mod>` are removed (this cost one run).
7. **The launcher reads the port's root `.hmod` for its compatibility check.** A stale package there
   (0.2.1, old pin) made `native-build` refuse the mod with *"made by an older tool … works on the
   Nov 20 update only"*; replacing it with the current build fixed it.
8. **The `e2e` instance was bound to a 0b14f8a build.** `native-build` reuses the *instance's* base
   version, so a package pinned to `0a875da` is left out on it; the build now runs with
   `HORIZON_E2E_INSTANCE=fluxnetworks-e2e`, a fresh instance on the new Nightly (the other agents'
   per-mod instance names are the same convention).

Skills: superpowers/using-superpowers, brainstorming, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices, rust-review

Package: `fluxnetworks.hmod`, **133,581 B**, sha256
`a6d7c93ecf4b9db2dcd81669bae99dc1194889a71ccbf79b24b94bd58e5f38b4`.

## Recut to 11cd443 (2026-12-12, version 0.2.3)

**Pin:** Horizon `11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2".
The previous pin `0a875da` is retired (its SDK assets answer 404), so 0.2.2 could not
be rebuilt and its manifest is refused by the launcher; this slice re-cuts the same
package at the new pin. Class `content`, tier `machines`, licence MIT rank 0,
unchanged. No publishing in this slice.

### Repin procedure and diff gate

`ports/tools/repin-port.sh fluxnetworks --bump patch --print-diff` first
(`evidence/fluxnetworks/repin-11cd443/repin-dryrun.log`, EXIT:0): the manifest diff
was version `0.2.2` to `0.2.3` and `[native] horizon`
`0a875da91dbb0fdcb7ba8c42c11341aa229af51a` to
`11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` only, mixins unchanged. `--apply` then
staged `.horizon/sdk/` at 11cd443 and removed the two retired `.horizon/cache/`
folders (`repin-apply.log`, EXIT:0). `Cargo.toml` version was raised to 0.2.3 to
match (the repin script moves only `horizon-mod.toml`; precedent ironjetpacks recut).

`src/runtime.rs` is byte-identical before, after, and inside the package:
SHA-256 `8cbbdb78a139329d2a236f0c514ad7fbe0a2a054e21861e2e28fdd252a06fe4f` in all
three places. That hash includes the slice-2 creating-flux additions documented
above (measured at 0.2.2 as `8cbbdb78...a06fe4f`, same file); this recut changed no
source. The launcher compiled the unchanged glue against the 11cd443 SDK in 13 s,
so no additive-API glue fix was forced and there is no new TDD-red defect.

Scoped environment: `HORIZON_SDK_BASE=/home/adlf/Desktop/all_the_mods_10_rust_rewrite/ports/_shared/sdk/11cd443/channel`
was set only inside the bash commands running `cargo horizon-mod check`/`fits`
(stated per brief). All cargo steps ran local-only through `build-slot.sh`
(`BUILD_LOCAL=1`, wrapped `bash -c 'cd ports/fluxnetworks && ...'`, no
`--target-dir`, `rm -f Cargo.lock` before each build, `CARGO_INCREMENTAL=0`).
The launcher build ran with a fresh instance
`HORIZON_E2E_INSTANCE=fluxnetworks-e2e-11cd443`, because the default `e2e`
instance's base version is judged by the launcher and a stale instance can leave
a new-pin package out (slice-2 trap 8; `launcher-game.sh` now also pins the
instance to the nightly).

### Ladder (0.2.3, evidence in `ports/_shared/evidence/fluxnetworks/repin-11cd443/`)

| Step | Command | Result | Evidence |
|---|---|---|---|
| dry-run repin | `repin-port.sh fluxnetworks --bump patch --print-diff` | EXIT:0, version+pin diff only | `repin-dryrun.log` |
| apply repin | `repin-port.sh fluxnetworks --bump patch --apply` | EXIT:0 | `repin-apply.log` |
| tests | `cargo test --offline` | **37 passed**, 0 failed, TEST_EXIT:0 | `sdk-test.log` |
| lints | `cargo clippy --all-targets --offline -- -D warnings` | exit 0, 0 warnings | `clippy.log` |
| format | `cargo fmt --check` | clean, FMT_EXIT:0 | `fmt.log` |
| package x2 | `rm -f Cargo.lock; cargo horizon-mod build`, twice, `cmp` | **byte-identical**, 133,608 B | `sdk-build.log`, `sdk-build-second.log` |
| registry check | `cargo horizon-mod check fluxnetworks.hmod` | **exit 0**, 133,608 B, SHA-256 `466356ce...957d` | `sdk-check-fits.log` |
| fits the pin | `cargo horizon-mod fits fluxnetworks.hmod --build 11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` | `11cd443 made for`, FITS_EXIT:0 | `sdk-check-fits.log` |
| package gate | `python3 ports/tools/verify-sdk-package.py fluxnetworks` | **1/1 verified**, VERIFY_EXIT:0 | `verify.log` |
| entries/uses | `unzip -l`, `uses.json` | 127 entries, no packed `Cargo.lock`, `made_for` 11cd443, 346 uses entries | this session |
| runtime in package | `unzip -p ... src/runtime.rs \| sha256sum` | `8cbbdb78...a06fe4f`, same as tree | this session |
| content carry | `python3 tools/carry_content.py --check` | lists the 7 known loot-table DIFFs only (below), CARRY_EXIT:0 | `carry-check.log` |

`check` output, verbatim:

```
fluxnetworks 0.2.3 (native-mod, format native-1/11cd4438f756aa5ed1fb90802dfde0cf7a9e38be/e59da9094f0c2fdda6c627fe9eff22dec6a906f0, for 26.3)
  133608 bytes, SHA-256 466356cea54596368b5b406ec51b96c7e4544b02942ef6e4f2cddbf9a429057d, unsigned
  native source: unsandboxed; not executed by the registry check. Compile and test against the exact pinned Horizon and Mixins revisions before review.
```

Two ladder notes, both measured this slice and neither a recut regression:

- **The carry `--check` loot DIFFs are the documented 26.3 loot fix, not drift.**
  `carry_content.py` still generates the 1.21.1 condition wrapper
  `{"condition": "minecraft:survives_explosion"}`; the in-tree tables carry the
  fixed 26.3 shape `{"condition": {"type": "minecraft:survives_explosion"}}`
  (the 0.2.1 review fix above, without which the world does not load). The seven
  DIFF lines are exactly those seven files. Regenerating would reintroduce the
  load failure, so the tree is left as shipped.
- **The first `verify-sdk-package.py` attempt was killed while queued** behind 19
  slot waiters (it runs no cargo; the queue position was the fault, not the
  package). It was re-run directly and passed 1/1 above. No slot was held by it.

### In-game proof on the launcher-built game (11cd443)

`HORIZON_E2E_INSTANCE=fluxnetworks-e2e-11cd443 ports/tools/launcher-game.sh build fluxnetworks --rebuild`
compiled fluxnetworks 0.2.3 against `nightly-2026-12-06-11cd443`
(`native-11cd443-e3b4c0816ef9`, EXIT:0, `launcher-build.log`). The e2e harness
launches `--offscreen` (its `click-slot` crafting legs need a renderer), so there
is no screenshot claim; every assertion below is a parsed `ctl` value.

| Leg | Result | Evidence |
|---|---|---|
| modded game, headline scenario | **PASS + EXIT:0** | `repin-11cd443/e2e-launcher.log` |
| unmodded control game (`GAME=$CONTROL_GAME`) | **FAIL + EXIT:1** | `repin-11cd443/e2e-launcher-control.log` |
| `SELFTEST=1` counterfactual | **FAIL + EXIT:1** | `repin-11cd443/e2e-launcher-selftest.log` |

Measured on the recut bytes, verbatim from `e2e-launcher.log`:

- creation: stone base refused (8 redstone left, 0 dust); bedrock press 8 to 8
  dust with gap `minecraft:cobblestone`; empty press made nothing; flux-block
  base 8 to 8 dust (gap `minecraft:obsidian`); 576 redstone gave 512 dust and
  left exactly one 64 stack.
- recipes: all seven carried shaped recipes crafted in a real crafting table
  with declared id and count (`flux_core` x4, the other six x1), ingredients
  consumed, and both wrong patterns left the result slot `null`
  (`CRAFTED:` line in the log).
- network: unlinked control moved nothing (source held 1,000,000 FE); joined,
  `source: -1080000 FE in 9 ticks; receiver: +840000 FE in 7 ticks; network
  holds 16000000 FE` (120,000 FE/t on both sides), a point on another network
  carried nothing, and a full receiver refused more while the source held.
- unmodded control (inside the PASS leg and again as its own FAIL leg): with no
  package, `fluxnetworks:flux_plug` never arrives in the inventory and
  `fluxnetworks:herculean_flux_storage` stays `minecraft:air`; the separate
  control run then fails at `FAIL: the redstone was not consumed (8 left)` +
  `EXIT:1`, because the bedrock press does nothing without the mod.
- SELFTEST: `FAIL: SELFTEST flipped: the redstone survived a stone base, as it
  should` + `EXIT:1`.

The first separate control attempt ended `EXIT:3` with a socket connection
error and no FAIL verdict; that log was harness fault, not evidence, and the leg
was re-run to the FAIL + EXIT:1 above. The logs in `repin-11cd443/` end with the
harness `EXIT:` lines (the slot runner's release line follows them). Copies of
the three new legs also live in `ports/_shared/evidence/fluxnetworks-e2e/` as
`e2e-11cd443-launcher.log`, `e2e-11cd443-selftest.log` and
`e2e-11cd443-control.log`.

### Gaps staying open verbatim after this recut

Everything recorded above still stands, unchanged by the pin move: no configurator
GUI, no wireless charging, no chunk loading, network security, statistics,
connection rendering, waterlogging, breaking a device losing its FE/settings, the
block blacklist, and the client colour/tint half. The two custom recipe types
(`fluxnetworks:flux_storage_recipe`, 2 files, and
`fluxnetworks:config_wipe_recipe`, 6 files) remain not ported and parked in
`../_shared/evidence/fluxnetworks/outside/`; they are now expressible
(`Registrar::register_recipe_type` + `add_recipe_serializer` at this pin, per the
slice-2 coverage table) and are the next slice below, not a gap in the pin.

### Changelog for 0.2.3

> Re-cut to Horizon 11cd4438f756aa5ed1fb90802dfde0cf7a9e38be (mixins
> e59da9094f0c2fdda6c627fe9eff22dec6a906f0 unchanged) from the retired 0a875da pin,
> whose SDK assets now answer 404. Version 0.2.2 to 0.2.3, pin line only: no source,
> content or behaviour change; src/runtime.rs is byte-identical
> (8cbbdb78a139329d2a236f0c514ad7fbe0a2a054e21861e2e28fdd252a06fe4f in tree and in
> package). Launcher-built game at 11cd443 passes the full in-game scenario:
> creating-flux presses, all seven carried shaped recipes, and the wireless
> network at 120000 FE/t with 16000000 FE conserved; unmodded control and
> SELFTEST legs fail EXIT:1 as designed. Package 133608 B, sha256
> 466356cea54596368b5b406ec51b96c7e4544b02942ef6e4f2cddbf9a429057d, check and fits
> exit 0, verify-sdk-package 1/1.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Package: `fluxnetworks.hmod`, **133,608 B**, sha256
`466356cea54596368b5b406ec51b96c7e4544b02942ef6e4f2cddbf9a429057d`.

## Slice 3 — the two custom crafting kinds: storage upgrades and config wipes (0.2.4)

**Pin:** Horizon `11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2".
**Version 0.2.4.** Class `content`, tier `machines`, licence MIT rank 0, unchanged.
No publishing in this slice.

### Gate first (census + pin surfaces, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/recipetypes/gate.md` and `jar-census.log`.

- Jar census: the 8.0.0 jar carries 15 recipe files; the 8 custom-kind rows are the 2
  `flux_storage_recipe` shaped upgrades (8x lower tier + 2x `c:glass_panes` -> next tier)
  and the 6 `config_wipe_recipe` single-ingredient wipes (device item in, same item out).
  The parked files in `../_shared/evidence/fluxnetworks/outside/` are byte-identical to
  the jar rows (8/8).
- Serializer semantics (upstream analysis at `ea8b6e0`, clean-room): both are ordinary
  crafting recipes — the upgrade serializer wraps the shaped codec, the wipe serializer
  wraps the shapeless codec; upstream registers only the two serializer ids, no separate
  recipe type. Upgrade assemble sums `fluxnetworks:stored_energy` over inputs carrying it
  and copies `fluxnetworks:device_config` from the first such input. Wipe assemble returns
  a fresh stack (configuration gone) and, for a storage result only, carries the first
  configured input's stored energy over. `enableFluxRecipe` does not gate either recipe.
- Pin route correction (measured, supersedes the slice-2 note): `register_recipe_type` +
  a read-only serializer cannot craft at this pin — the loader files a decoded recipe
  under its registered type and only `minecraft:crafting` enters the crafting list, and
  the read-only handler's match is always false (`blocked(crafting-under-custom-type)`
  for that route). The crafting route is `register_crafting_recipe_serializer` under this
  mod's own namespace (bare names are prefixed; foreign namespaces are refused), which is
  how pocketstorage/refinedstorage/mekanismcovers ship their custom kinds at this pin.
  The two component ids are registered via `component_types`, and the glass tag members
  are cached in `tags_updated` because a craft-time match takes no host.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `PatternCell` (+ `from_ingredient`), `StorageUpgrade` (exact 3x3 match), `ConfigWipe` (one item anywhere), `summed_energy`, `storage_config_source`, `wipe_preserves_energy` — pure rules, 6 tests |
| `src/lib.rs` | `StorageKind`/`WipeKind` (`CraftingRecipeKind`), jar-shaped decoders (object and string ingredient forms), `component_types` for the two component ids, `tags_updated` tag cache, both registrations in `register` — 3 glue tests |
| `data/fluxnetworks/recipe/` | the 8 parked rows carried (15 recipe files in all), glass panes narrowed to `minecraft:glass_pane` as the package already does |
| `tools/carry_content.py` | the two custom types carry through the pipeline instead of parking in `outside/` |
| `tools/recipe_types_check.py` | new: crafts all 8 in a real crafting table (below) |
| `tools/e2e.sh` | the recipetypes phase after the shaped recipes; the unmodded control also asserts the herculean item is unknown |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.3 -> **0.2.4** |

### TDD and ladder

Baseline before edits: **37 passed**. Runtime red first (26 compile errors, missing
types; `runtime-red.log`), then green **43 passed**. Glue red (missing decoders/kinds;
`glue-red.log`), then green **46 passed** (`glue-test.log`). Clippy `-D warnings` clean
and `cargo fmt` clean (`clippy-fmt.log`, `fmt.log`). Package built twice byte-identical:
**148,117 B**, sha256 `bf57083efe877ddefa127309a116573ef136355406eb22f8bb04d78953963d0b`,
135 entries, no packed `Cargo.lock`; `check` and `fits` exit 0 (`check-fits.log`);
`verify-sdk-package.py` 1/1. `src/runtime.rs` in the package is byte-identical to the tree
(`41a7fa0b4508753e4469e77b1366e6a72e103aee92f3a2d48ce093106961307c` both).
Carry `--check` shows only the 7 known loot-table DIFFs (`carry-check.log`), as at 0.2.3.
Build routing: an unset-`BUILD_LOCAL` test forward failed (`cd: ports/fluxnetworks: No
such file or directory` on the far box, recorded in `baseline-test.log`), and e2e runs the
launcher export that exists only on this box, so cargo/e2e steps ran `BUILD_LOCAL=1` with
that measured reason; two launcher builds also waited out another agent's native build.

### In-game proof (launcher-built game, native-11cd443-c60c4140d7a7, 15 s compile)

Evidence `ports/_shared/evidence/fluxnetworks/recipetypes/` (copies in
`ports/_shared/evidence/fluxnetworks-e2e/e2e-recipetypes-*.log`):

| Leg | Result |
|---|---|
| modded game | **PASS + EXIT:0** (`e2e-launcher.log`) |
| unmodded control (`GAME=$CONTROL_GAME`) | **FAIL + EXIT:1** at the bedrock press (`e2e-launcher-control.log`); its preamble also asserts no flux_plug/herculean item and the block stays air |
| `SELFTEST=1` | **FAIL + EXIT:1** (`e2e-launcher-selftest.log`) |

Verbatim from the PASS leg:

```
herculean_flux_storage -> {"count": 1, "item": "fluxnetworks:herculean_flux_storage", "slot": 200}
gargantuan_flux_storage -> {"count": 1, "item": "fluxnetworks:gargantuan_flux_storage", "slot": 200}
wipe_basic_flux_storage -> {"count": 1, "item": "fluxnetworks:basic_flux_storage", "slot": 200} (inventory after placing: 0)
wipe_flux_plug -> {"count": 1, "item": "fluxnetworks:flux_plug", "slot": 200} (inventory after placing: 0)
herculean_flux_storage with stone panes (control) -> null
herculean_flux_storage with a filled centre (control) -> null
wipe_flux_plug with a dirt (control) -> null
wipe_flux_plug with two items (control) -> null
RECIPETYPES: 2 storage upgrades and 6 config wipes crafted with their declared ids and counts, ingredients consumed, and four wrong patterns left empty
```

Each upgrade asserts the result id/count in slot 200, the crafted stack in the inventory,
and exact consumption (8x lower tier, 2x glass pane). Each wipe asserts the placed item
leaves the inventory (0 after placing), the result slot names the same id x1, and taking
it returns exactly 1 with the grid empty. The transfer legs are green in the same run
(`source: -720000 FE in 6 ticks; receiver: +960000 FE in 8 ticks; network holds 16000000 FE`).
The SELFTEST leg still flips at the slice-2 stone-base assertion (earlier in the script);
the recipetypes script's own flip is standalone-capable but not reached on that leg, and
the four wrong-pattern controls above are its in-script counterfactual. One harness
correction along the way: a lone stone as the wrong wipe ingredient crafts vanilla's
stone button, so the control uses dirt (first PASS attempt recorded in the session log).

### Coverage (supersedes the slice-2 rows for these two families)

| Family (the jar's) | State | Where |
|---|---|---|
| `flux_storage_recipe` basic -> herculean | **tested** | e2e recipetypes phase, declared result x1, 8 basic + 2 glass consumed |
| `flux_storage_recipe` herculean -> gargantuan | **tested** | same |
| storage upgrade wrong patterns (stone panes, filled centre) | **tested** | both controls `null` |
| `config_wipe_recipe` x6 (plug, point, controller, 3 storages) | **tested** | placed item leaves inventory, same id x1 in result and back in inventory, grid empty |
| config wipe wrong patterns (dirt, two items) | **tested** | both controls `null` |
| stored-energy sum / device-config copy / wipe energy preserve | **unit-tested, not observed in game** | pure rules + patch helpers in `cargo test` (46); no stack in this port carries those components (gap 7 below), and this harness has no component give/readback leg, so the in-game component assertion is `blocked(ctl-component-readback)` |

### Deviations

1. **Registration route**: crafting serializers named `flux_storage_recipe` /
   `config_wipe_recipe`, not `register_recipe_type` + read-only serializer (which cannot
   craft at this pin; measured in the gate). Upstream likewise registers only serializer
   ids. `recipes_of_type` does not list these files under a custom type; they sync as
   `minecraft:crafting` kinds, as pocketstorage's upgrade does.
2. **Glass panes**: the shipped files name `minecraft:glass_pane` (the package's existing
   substitution for `#c:glass_panes`); the decoder still accepts tag ingredients and the
   match answers the merged `c:glass_panes` members plus the vanilla pane.
3. **Components registered, still never written by gameplay**: `component_types` now
   registers `stored_energy`/`device_config` so the assemble rules can carry them, but
   nothing in this port attaches them to a stack (breaking a device still loses FE and
   settings — gap 7, now the likelier next slice since the ids exist).
4. No JEI page for either kind (client half, out of tier, as before).
5. **Latent match edge (finisher note, not shipped behaviour)**: `PatternCell::satisfied_by`
   compares `cell == key_of(id)`, so an item id the key table does not resolve (`None`)
   would be satisfied by an empty cell. No shipped file triggers it (every ingredient id
   resolves at registration) and the in-game legs are unaffected; fix it with the next
   runtime touch (`cell.is_some() && cell == key_of(id)`, plus a runtime test) when that
   slice rebuilds anyway.

### Changelog for 0.2.4

> The two custom crafting kinds are ported: flux_storage_recipe (basic to herculean and
> herculean to gargantuan storage, eight of the lower tier around two glass panes) and
> config_wipe_recipe (one device item in, the same item out with its configuration wiped,
> storages keeping their stored energy). Both register as crafting serializers under this
> mod's namespace at pin 11cd443; the stored-energy sum, device-config copy and
> wipe-preserves-energy rules are implemented and unit-tested, and all eight recipes
> craft in game with declared results, exact ingredient consumption and wrong-pattern
> controls. Package 148117 B, sha256
> bf57083efe877ddefa127309a116573ef136355406eb22f8bb04d78953963d0b, check and fits exit 0,
> verify-sdk-package 1/1.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, verification-before-completion; BeautifulRust/rust-best-practices, rust-port

Package: `fluxnetworks.hmod`, **148,117 B**, sha256
`bf57083efe877ddefa127309a116573ef136355406eb22f8bb04d78953963d0b`.

## Slice 4 — breaking a device keeps its energy and settings (gap 7 closed for the five devices, 0.2.5)

**Pin:** Horizon `11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2".
**Version 0.2.5.** Class `content`, tier `machines`, licence MIT rank 0, unchanged.
No publishing in this slice.

### Gate first (jar semantics + pin surfaces, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/breakkeep/gate.md` (and
`probe-break.log`). Jar census: six loot tables copy `device_config` +
`stored_energy` from the block entity (plug, point, controller, three
storages); `flux_block` drops plain. Upstream (`1.21` @ `ea8b6e0`, analysis
clone deleted after recording): `collectImplicitComponents` always sets both
components on the item; `setPlacedBy`/`applyImplicitComponents` restores
network id and applies the configuration with the stored energy raw (no
capacity clamp at apply). Pin surfaces at 11cd443, measured per part:
`Hooks::block_drops` v2, `LevelHost::block_entity_data`, `ItemStack::
apply_components`, vanilla placement merging `minecraft:block_entity_data`
when the payload `id` names the block entity type (declared per block = the
block id), and `ctl inventory` `.held.components` as the component readback.
The controller declares no block entity in this port, so its carry is
`blocked(no-controller-block-entity)`; `flux_block` plain is upstream-correct.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `DeviceCarry` + `carried_device` (clamped energy/priority/limit, untouched device -> `None`) and `clamp_stored_energy` — pure rules, 4 tests; `PatternCell::satisfied_by` one-line fix (`cell.is_some() && …`, slice-3 deviation 5) + test — 5 tests |
| `src/lib.rs` | `block_drops` hook attaching `block_entity_data` + both components to a non-empty device's drop; upgrade/wipe assemble also attach a `block_entity_data` payload (summed/kept energy clamped to the result tier, copied config for upgrades) so a placed crafted stack restores like a broken one's — 2 glue tests |
| `data/minecraft/tags/block/{mineable/pickaxe,needs_iron_tool}.json` + `tools/carry_content.py` | tag values now carry the `fluxnetworks:` namespace (defect below) |
| `tools/e2e.sh`, `tools/parse_carry.py`, `tools/breakkeep_craft.py` | BK1–BK4 phases; exact SNBT carry parser; carried-input crafting driver |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.4 -> **0.2.5** |

### Port defect found and fixed (not upstream)

The carry wrote bare block names into the `minecraft:mineable/pickaxe` and
`minecraft:needs_iron_tool` tag files, where a bare name resolves to the
`minecraft:` namespace. Every device block declares `requires_tool: true`, so
a survival pickaxe break dropped **nothing** (`drops:{}` in the probe reply,
`probe-break.log` first run) — no carried contents, in fact no item at all.
The jar's own tag file names `fluxnetworks:<block>` in full. Fixed in the
generator and both shipped files; carry `--check` again shows only the seven
known loot-table DIFFs. The probe after the fix reads `drops:{herculean:1}`
with the components on the ground entity.

### TDD and ladder

Runtime red first: the PatternCell empty-match test failed behaviourally
(`patterncell-red.log`, TEST_EXIT:101), then the carry rules failed to compile
(`carry-red.log`, 10 errors). Green on final bytes: **53 passed** (was 46),
clippy `-D warnings` clean, `cargo fmt --check` clean
(`final-test-clippy.log`, `sdk-fmt.log`). Package built twice byte-identical:
**152,808 B**, sha256 `f6ac7e5814ce794255a8bdd5d002b95bb574c1305d7913f5cb842ab5912a5c31`,
135 entries, no packed `Cargo.lock`; `check` and `fits` exit 0
(`check-fits.log`); `verify-sdk-package.py` 1/1. `src/runtime.rs` in the
package is byte-identical to the tree (`e487becd…c44a` both). Build routing:
the remote-forward fix landed mid-slice, so fresh cargo steps after it ran
forwarded (`BUILD_LOCAL` unset, hostname `AdLf-PC` in the logs); the queued
first test ran out under its already-issued local lease, and the two package
builds ran local because a forwarded build lands in the remote `target/` and
does not pull the `.hmod` back to the port root (measured). E2E legs stayed
local on the launcher export, as before.

### In-game proof (launcher-built game, native-11cd443-ffd966d79431)

Evidence `ports/_shared/evidence/fluxnetworks/breakkeep/` (copies in
`ports/_shared/evidence/fluxnetworks-e2e/e2e-breakkeep-*.log`): main leg
**PASS + EXIT:0**, unmodded control **FAIL + EXIT:1**
(`FAIL: the redstone was not consumed (8 left)`), `SELFTEST=1` **FAIL +
EXIT:1**. Verbatim from the PASS leg:

```
carried fluxnetworks:herculean_flux_storage: energy=1234567 network=4242 stored_energy=1234567 has_config=1 block_entity_data=1
held components: {"fluxnetworks:device_config":{limit:120000,network_id:4242,priority:37,surge_mode:0b},"fluxnetworks:stored_energy":1234567L}
restored: Flux Storage at 18,100,18: 1234567/16000000 FE (comparator 2, network 4242, limit 120000 FE/t, priority -999963, t=2777)
carried fluxnetworks:basic_flux_storage: energy=none network=none stored_energy=none has_config=0 block_entity_data=0
restored plain: Flux Storage at 20,100,18: 0/2000000 FE (comparator 0, network none, limit 20000 FE/t, priority -1000000, t=2932)
carried fluxnetworks:herculean_flux_storage: energy=7654321 network=none stored_energy=7654321 has_config=0 block_entity_data=1
wiped restored: Flux Storage at 22,100,20: 7654321/16000000 FE (comparator 7, network none, limit 120000 FE/t, priority -1000000, t=3159)
carried fluxnetworks:herculean_flux_storage: energy=600000 network=55 stored_energy=600000 has_config=1 block_entity_data=1
upgraded restored: Flux Storage at 18,100,20: 600000/16000000 FE (comparator 1, network 55, limit 20000 FE/t, priority -1000000, t=4132)
BREAKKEEP: a loaded storage kept its exact FE/network/priority through break and place, an empty device dropped plain, a wipe kept 7654321 FE with its config gone, and six carried basics upgraded to a herculean holding 600000 FE on network 55
```

The transfer legs are green in the same run (`source: -720000 FE in 6 ticks;
receiver: +720000 FE in 6 ticks; network holds 16000000 FE`). The SELFTEST leg
still flips at the slice-2 stone-base assertion (script order), as in slice 3;
BK1 carries its own flipped expectation behind it.

### Coverage (gap 7 + deviation 5)

| Family | State | Where |
|---|---|---|
| break keeps FE/settings, plug/point/storages (hook) | **tested** for storages in game; plug/point share the same `block_drops` path (`device_kind` + `carried_device`, unit-tested) but were not separately broken in game | BK1 herculean exact restore (1234567 FE, network 4242, priority -999963, limit 120000); BK2 basic plain |
| empty device drops plain | **tested** | BK2: no components on the drop, successor reads 0/none |
| wipe keeps storage energy, config gone | **tested** | BK3: parsed `stored_energy` + payload energy 7654321, no config; placed successor 7654321/none |
| upgrade sums carried energy + copies config | **tested** | BK4: six carried basics (100000 each, network 55) -> herculean parsed 600000/55, placed successor reads both (limit is the copied basic 20000) |
| PatternCell unresolvable-id empty match (deviation 5) | **resolved, unit-tested** | `an_unresolvable_item_id_does_not_match_an_empty_cell`; in-game wrong-pattern controls from slice 3 stay green in the same run |
| controller break carry | `blocked(no-controller-block-entity)` | the port declares no block entity for the controller; its drop stays plain |
| flux_block drop | **tested by jar shape** | no copy functions upstream; plain drop unchanged |

### Deviations

1. **Empty devices drop plain** (no components), where upstream's
   `collectImplicitComponents` always writes both. The placed result is
   identical (defaults apply); the rftoolsutility tank precedent does the same.
2. **Carried energy clamps to the tier capacity** (and priority/limit to their
   ranges) where upstream applies the stored buffer raw; this port already
   clamped every read, and the carry rule pins the same bounds.
3. **An upgrade's copied configuration keeps the basic tier's limit** (20000 on
   the placed herculean): upstream copies `device_config` whole, so this is
   faithful; the tier default 120000 applies only to a fresh device.
4. **Correction to slice 3's prose**: the jar upgrade pattern is **six** lower
   storages + two glass panes + an empty centre (`bbb/g g/bbb`), not eight —
   measured in game when eight carried basics crafted a 600000 FE result from
   the six the pattern consumes.
5. The controller remains inert and block-entity-less (its statistics and
   wireless charging are the recorded later work), so its jar copy-components
   loot behaviour is the one gap-7 part not delivered.

### Changelog for 0.2.5

> Breaking a device now keeps its energy and settings: a survival break drops
> the device item carrying its saved compound as block-entity data plus the
> stored-energy and device-config components, and placing it restores the same
> FE, network, priority and limit; an untouched device drops plain. Storage
> upgrades and config wipes crafted from carried stacks place with their
> summed or kept energy restored. Fixed the mineable/needs-iron tag values
> losing their namespace in the carry (device blocks dropped nothing) and the
> PatternCell empty-match edge for unresolvable item ids. Package 152808 B,
> sha256 f6ac7e5814ce794255a8bdd5d002b95bb574c1305d7913f5cb842ab5912a5c31,
> check and fits exit 0, verify-sdk-package 1/1, 53 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices, rust-port

Package: `fluxnetworks.hmod`, **152,808 B**, sha256
`f6ac7e5814ce794255a8bdd5d002b95bb574c1305d7913f5cb842ab5912a5c31`.

## Slice 5 — the controller block entity and its configuration carry (gap 7 closed, 0.2.6)

**Pin:** Horizon `11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2".
**Version 0.2.6.** Class `content`, tier `machines`, licence MIT rank 0, unchanged.
No publishing in this slice (0.2.5 was just published on the retained PR).

### Gate first (jar semantics + pin surfaces, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/controllerbe/gate.md` (and
`probe-controller.log`). Jar: the `flux_controller` loot table copies
`device_config` + `stored_energy` from the block entity, as the five devices
do. Upstream (`1.21` @ `ea8b6e0`, analysis clone deleted after the gate was
recorded): `RegistryBlockEntityTypes` registers `FLUX_CONTROLLER`
(`TileFluxController`, a `TileFluxDevice`); `mNetworkID` persists as
`network_id`; `collectImplicitComponents` always writes the configuration and
`stored_energy`; `applyImplicitComponents` restores the network id from the
configuration. Pin surfaces at 11cd443, measured per part: `Registrar::
block_entity_type` + `block_entity_part` (the five devices' route),
`Hooks::block_drops` v2 + `LevelHost::block_entity_data`, vanilla placement
merging `minecraft:block_entity_data` when the payload id names the type, the
existing `/fluxnetworks network` command surface, and `ctl` inventory /
`/data get` component readback — all present. The controller's block template
is `minecraft:iron_block`, identical to `flux_plug`'s.

One upstream fact shapes the slice: the controller's handler does hold a
transfer buffer upstream — it is the wireless-charging demand buffer — but
this slice ports no wireless charging and declares no energy buffer for the
controller (upstream likewise registers `EnergyStorage.BLOCK` only for
plug/point). The carry is therefore config-only: there is no energy to clamp.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `ControllerConfig` (network/priority/surge/limit, defaults, clamp: priority to the user range, limit to non-negative with no capacity above it) and `carried_controller` (untouched -> `None`) — 3 tests |
| `src/lib.rs` | controller block entity type declared in `register` (no `block_energy`); non-ticking `ControllerPart`; controller readout line; `network`/`priority` commands accept the controller; `block_drops` controller branch attaching `device_config` + payload and no `stored_energy` — 2 glue tests |
| `tools/parse_carry.py`, `tools/e2e.sh` | `config <network>` parse mode (device_config + payload network exact, payload energy and stored_energy absent); CB1/CB2 phases after BK4 |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.5 -> **0.2.6** |

### Harness iterations (recorded, not hidden)

Two failed main-leg runs (`e2e-launcher-fail1.log`, `e2e-launcher-fail2.log`)
were harness defects, not product defects: a survival break's drop ejects
east of its cell, and the first CB cells sat at the arena floor edge
(fill -8..24), so the drop fell off the edge to the terrain below (entities
dump: item at y=82) and the recovery teleport at x=26 dropped the player off
the edge too. The probe (`probe-controller.sh`) measured the mechanism
directly — `/data get block` reads `{network_id: 4242, id:
"fluxnetworks:flux_controller"}`, the break reply drops
`{fluxnetworks:flux_controller: 1}` carrying `device_config` with
`network_id: 4242` and no `stored_energy` — and the CB cells moved inside the
floor (18,100,22 -> successor 20,100,22; untouched at 22,100,22), after which
the main leg passed. The recovery-collect with an entities dump stays in the
harness so a future miss says where the drop went.

### TDD and ladder

Runtime red first: `ControllerConfig` tests failed to compile (8 errors,
`carried-controller-red.log`, TEST_EXIT:101), then green. Glue red the same
way (`glue-red.log`, TEST_EXIT:101: missing `controller_config_from`,
`controller_status_line`, `controller_carry_patch`), then green. Final
bytes: **58 passed** (was 53), clippy `-D warnings` clean, `cargo fmt
--check` clean (`final-test-clippy.log`, `fmt.log`). Package built twice
byte-identical in one lease and delivered to the port root: **155,223 B**,
sha256 `585d6f67682e944435f40f0078b2b49c0235eca6bbc51ad3686e4fd2b6f1c671`,
135 entries, no packed `Cargo.lock`; `check` and `fits` exit 0
(`11cd443 made for`, `check-fits-forwarded.log`); `verify-sdk-package.py`
1/1 (`verify.log`). Carry `--check` shows only the 7 known loot DIFFs
(`carry-check.log`). Routing per step: `BUILD_LOCAL` unset forwarded first
for test/clippy/fmt-check/check/fits (remote runner, slot ids in the logs);
the two package builds ran local because a forwarded build lands in the
remote `target/` and does not pull the `.hmod` back (measured slice 4);
`cargo fmt` itself ran as one direct local run after its slot waiter was
terminated waiting (no lease held; fmt compiles nothing and writes only
this port's sources — `fmt-direct.log`), then the forwarded check confirmed
it; e2e legs ran local on the launcher export, as in slices 3-4. One build
harness slip was caught by sha: the first package lease copied the stale
port-root 0.2.5 file instead of `target/horizon-mod/` (the identical sha
gave it away); the corrected double build above (`sdk-build-correct.log`)
is the delivered bytes. `src/runtime.rs` in the package matches the tree
(verify above).

### In-game proof (launcher-built game, native-11cd443-997cbc588e10)

Evidence `ports/_shared/evidence/fluxnetworks/controllerbe/` (copies in
`ports/_shared/evidence/fluxnetworks-e2e/e2e-controllerbe-*.log`): main leg
**PASS + EXIT:0**, unmodded control **FAIL + EXIT:1**
(`FAIL: the redstone was not consumed (8 left)`), `SELFTEST=1` **FAIL +
EXIT:1**. Verbatim CB lines from the PASS leg:

```
fresh: Flux Controller at 18,100,22: network none, limit 800000 FE/t, priority 0, t=4947
network(18,100,22) = Flux Controller at 18,100,22: network 4242, limit 800000 FE/t, priority 0, t=4954
carried fluxnetworks:flux_controller: energy=none network=4242 stored_energy=none has_config=1 block_entity_data=1
held components: {"fluxnetworks:device_config":{limit:800000,network_id:4242,priority:0,surge_mode:0b}}
restored: Flux Controller at 20,100,22: network 4242, limit 800000 FE/t, priority 0, t=5138
carried fluxnetworks:flux_controller: energy=none network=none stored_energy=none has_config=0 block_entity_data=0
CONTROLLERBE: a joined controller kept network 4242 config-only through break and place, an untouched controller dropped plain
```

The `/data get entity @s Inventory` line in the same leg carries
`"fluxnetworks:device_config": {network_id: 4242, ...}` beside the
`minecraft:block_entity_data` payload (id `fluxnetworks:flux_controller`,
no `energy` key), parsed exact by `parse_carry.py config 4242`. BK1-BK4,
the recipetypes legs and the transfer legs are green in the same run
(`source: -1200000 FE in 10 ticks; receiver: +1320000 FE in 11 ticks;
network holds 16000000 FE`). The SELFTEST leg still flips at the slice-2
stone-base assertion (script order), as in slices 3-4; CB1 carries its own
flipped expectation behind it.

### Coverage (gap 7 completion)

| Family | State | Where |
|---|---|---|
| controller BE declaration | **tested** | fresh controller reads `network none` via `/fluxnetworks info`; probe `/data get block` line shows `network_id: 4242, id: "fluxnetworks:flux_controller"` after the join |
| controller joins a network by command | **tested** | CB1: `network(18,100,22) = ... network 4242 ...` parsed reply, then break/place/readback |
| controller break carry (config-only) | **tested** | CB1: `/data get` parses `device_config{network_id:4242}` exact, no stored_energy, no payload energy; successor reads network 4242 |
| untouched controller drops plain | **tested** | CB2: no components on the drop |
| slice-4 controller row `blocked(no-controller-block-entity)` | **resolved** | this slice; the slice-4 row above is history |
| controller wireless charging / transfer buffer | **not ported** | unchanged recorded gap; upstream's buffer is the charging demand buffer, and this slice declares no buffer for the controller |

### Deviations

1. **No `stored_energy` on a controller drop**, where upstream's loot copies
   it (its buffer). The port declares no buffer for the controller, so there
   is nothing to carry; the placed result is identical because the
   configuration carries no energy (slice 5's config-only rule, unit-pinned).
2. **An untouched controller drops plain** (no components), where upstream
   always writes both. Same slice-4 deviation, same reason: defaults apply
   on place.
3. **The controller readout has no FE fields** (`network ..., limit ...,
   priority ..., t=...`): it declares no buffer to report. The network and
   priority parsers read it exactly as a device line.
4. **No surge command exists** (as before for devices): surge persists when
   a carried payload sets it and answers the gain priority in the readout;
   `/fluxnetworks network|priority` are the join surface this slice proves.

### Changelog for 0.2.6

> The flux controller now declares its block entity: joined to a network by
> the network command and read back by info, a survival break drops it
> carrying its device configuration (network, priority, surge, limit) as
> device_config plus its block-entity payload, and placing the drop restores
> the same network; an untouched controller drops plain. No energy buffer is
> declared for the controller, so the carry is config-only with no
> stored energy. Package 155223 B, sha256
> 585d6f67682e944435f40f0078b2b49c0235eca6bbc51ad3686e4fd2b6f1c671,
> check and fits exit 0, verify-sdk-package 1/1, 58 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Package: `fluxnetworks.hmod`, **155,223 B**, sha256
`585d6f67682e944435f40f0078b2b49c0235eca6bbc51ad3686e4fd2b6f1c671`.

## Slice 6 — controller wireless charging (the demand buffer, 0.2.7)

**Pin:** Horizon `11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2".
**Version 0.2.7.** Class `content`, tier `machines`, licence MIT rank 0, unchanged.
No publishing in this slice (0.2.6 was just published).

### Gate first (jar semantics + pin surfaces, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/wirelesscharging/gate.md`.
Jar/upstream (`SonarSonic/Flux-Networks` 1.21 @ `ea8b6e0`, clean-room analysis,
clone deleted after the gate was recorded): the controller is an
`IFluxPoint` whose handler holds a demand buffer (`mBuffer`, persisted as
`energy`, initial limit `defaultLimit` 800,000); every 4th cycle it samples
`mDesired = chargeAllItems(limit, true)` and every 4th cycle (2 ticks
later) it sends `min(buffer, limit)` into eligible stacks; plugs feed it
to `mDesired - buffer`. Eligible stacks are those of network-member
players whose `FluxPlayerData.wirelessNetwork` is the controller's network
with wireless enabled and a slot-class bit on — **no distance check**
anywhere. Chargeable means the stack answers the item-energy capability
and can receive; flux itself registers no item capability (its charging
targets foreign mods' FE items). Pin surfaces at 11cd443, measured per
part in the gate: `ItemPlace::PlayerHand`/`PlayerSlot` +
`capability(&ITEM_ENERGY)` + generic `move_energy`, `server_players()`
enumeration, `ctl`/`/data get` stack readback — all present. Two parts
are absent upstream-faithfully and carried as recorded deviations: a
chargeable stack in a one-mod game (the port declares one, below) and a
block-exposed controller buffer (upstream's is internal; the pin cycle
can only feed a capability buffer).

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `DeviceKind::Controller` (point, never plug; cycle feeds it like a point) and the wireless rules — `WirelessSetting`/`WirelessSlot` eligibility (network + enable + slot bit), `charge_room`, `wireless_demand`, `wireless_phase` (sample/send every 4th tick), `storage_item_buffer` tiers — 7 tests |
| `src/lib.rs` | controller ticks and queues, declares its 800,000 FE demand buffer, readout gains buffer/wants, break carry adds `stored_energy` + payload `energy` while the buffer holds FE; demand sampling in the level pass (by-hand reads), send in `player_tick_post` through `PlayerSlot` places; `/fluxnetworks wireless <network> <mode>` (level 0, the caller's own setting); storage items declare `ITEM_ENERGY` over their payload energy — 1 glue test (payload rewrite) plus updated readout/carry/command tests |
| `tools/parse_carry.py`, `tools/e2e.sh` | `energyonly` parse mode; WC1/WC2 phases after CB2 (joined conservation, foreign differential, join flip) |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.6 -> **0.2.7** |

### Probe findings (recorded, not hidden)

Two failed main legs (`FAIL: the held stack stayed at 0 FE through wireless
charging`, EXIT:1) and two probe runs (`probe-wireless.log`,
`probe-wireless2.log`) isolated the dead leg: sampling works (`wants
800000` read back), the cycle fills the controller buffer, the source
drains at the send rate — but the held stack never changes. An item write
through a by-UUID `ItemPlace::PlayerHand` exchange outside an interaction
context reports success and lands nowhere (rftoolsutility's porter
measured the same for `PlayerHand.exchange` outside click transactions);
moving the send into `player_tick_post` with the hand place changed
nothing (second probe, identical signature). The send leg therefore
writes through `ItemPlace::PlayerSlot` (selected slot via
`player.selected_slot` for the main hand, slot -106 for the off hand);
the third probe (`probe-wireless3.log`) then shows the stack filling
0 -> 2,000,000 (the basic tier's full capacity) with the source stopping
at exactly stack + controller residual. One compile slip along the way
(`selected_slot` returns `usize`) failed one forwarded test leg and an
early package build from the broken source; both are superseded by the
final-bytes runs below, and the delivered package is the rebuilt one.

### TDD and ladder

Runtime red first: the new rules failed to compile (missing `Controller`
kind, wireless types and functions; `red-test.log`, TEST_EXIT:101, 68
errors), then green. Final bytes: **66 passed** (was 58), clippy
`-D warnings` clean, `cargo fmt --check` clean (`final-test-clippy.log`).
Package built twice byte-identical in one local lease and delivered to
the port root: **164,869 B**, sha256
`8e47007722b2f276506ae5b04ef2ed3d69a7938e75b1bca2095e2ac2703d4255`, 135
entries, no packed `Cargo.lock`; `check` and `fits` exit 0 (`11cd443 made
for`, `check-fits.log`); `verify-sdk-package.py` 1/1 (`verify.log`; its
tests line reads the older `sdk-test.log`, the 66 count is
`final-test-clippy.log`). Carry `--check` shows only the 7 known
loot-table DIFFs (`carry-check.log`). Routing per step: `BUILD_LOCAL`
unset forwarded first for test/clippy/fmt-check/check/fits; the two
package builds local because a forwarded build lands in the remote
`target/` and does not pull the `.hmod` back (measured slice 4); `cargo
fmt` itself ran as direct local runs (slice-5 precedent: a forwarded fmt
writes only the remote copy; `fmt-direct.log`, `fmt-direct2.log`), each
followed by the forwarded `--check`; launcher build and e2e legs local on
the `~/.cache/horizon-e2e` export. `src/runtime.rs` in the package
matches the tree (`d7ef99ce...032dfa` both).

### In-game proof (launcher-built game, native-11cd443-1f5b60c242ed)

Evidence `ports/_shared/evidence/fluxnetworks/wirelesscharging/` (copies in
`ports/_shared/evidence/fluxnetworks-e2e/e2e-wirelesscharging-*.log`): main leg
**PASS + EXIT:0**, unmodded control **FAIL + EXIT:1**
(`FAIL: the redstone was not consumed (8 left)`), `SELFTEST=1` **FAIL +
EXIT:1**. Verbatim WC lines from the PASS leg:

```
  held stack starts at 0 FE
  held stack: 0 -> 160000 FE
  joined: held +200000 FE; sourceJ lost 1000000 FE; settled plugJ+controllerJ 800000 FE
    sourceJ: Flux Storage at 8,100,20: 15000000/16000000 FE (comparator 14, network 10, limit 120000 FE/t, priority -1000000, t=5450)
    plugJ: Flux Plug at 9,100,20: 0/800000 FE (comparator 0, network 77, limit 800000 FE/t, priority 0, t=5457)
    controllerJ: Flux Controller at 11,100,20: 800000/800000 FE (network 77, limit 800000 FE/t, priority 0, wants 0, t=5463)
  foreign: sourceF 16000000 FE, plugF 0 FE, controllerF 0 FE (after)
  held stack: 200000 -> 340000 FE
  flipped: held +200000 FE; sourceF lost 1000000 FE; settled plugF+controllerF 800000 FE
    controllerJ now: Flux Controller at 11,100,20: 800000/800000 FE (network 77, limit 800000 FE/t, priority 0, wants 0, t=5599)
WIRELESSCHARGING: holding a basic storage beside a joined controller charged it by whole 20000 FE inserts exactly as sourceJ lost (settled plug/controller buffers counted), the foreign network's source/plug/controller stayed at 16000000/0/0 FE, and flipping the player's wireless join to 78 charged from sourceF instead while controllerJ's buffer stood still
```

Each WC phase asserts the stack's gain in whole 20,000 FE item
inserts (the basic item's per-call limit), the source's exact loss minus
the settled plug+controller buffers, and — WC1 — the foreign network's
source/plug/controller at exactly 16,000,000/0/0 FE while the player
stands beside its controller holding the same stack; WC2 asserts
controllerJ's buffer unchanged after the flip. CB1-CB2, BK1-BK4, the
recipetypes legs and the transfer legs are green in the same run. The
SELFTEST leg still flips at the slice-2 stone-base assertion (script
order), as in slices 3-5; WC1 carries its own flipped expectation behind
it.

### Coverage (slice 5's charging row, resolved)

| Family | State | Where |
|---|---|---|
| joined controller fed by the cycle to sampled demand | **tested** | probe + WC1: `wants 800000`, buffer fills to 800,000, source drains at the send rate |
| held chargeable stack gains, source loses, exact | **tested** | WC1: +200,000 FE on the stack (payload read back exact), sourceJ -1,000,000 = gain + 800,000 settled |
| foreign-network controller gains nothing | **tested** | WC1: sourceF/plugF/controllerF at 16,000,000/0/0 FE beside the same player |
| player join is per-network (flip switches source) | **tested** | WC2: +200,000 from sourceF, controllerJ buffer unchanged |
| main-hand charging | **tested** | WC1/WC2 held selected basic storage |
| off-hand charging | **unit-tested path, not observed in game** | same `PlayerSlot` send loop (slot -106); no off-hand leg in the harness |
| hotbar (excluding selected) / armor / curios classes | **not ported** | bits declared in runtime; no GUI slot toggles (deviation 6) |
| slice-5 controller row (config-only carry) | **superseded in part** | an empty buffer still carries config-only (CB1/CB2 green unchanged); a charged buffer now also carries its FE (unit-tested patch; no in-game charged-break leg) |

### Deviations

1. **Storage items declare `ITEM_ENERGY`** over their slice-4 payload
   `energy` (tier capacity, tier transfer per call, both ways), where
   upstream registers no item capability for any flux item. Without it no
   held stack answers in a one-mod game and the feature is unprovable
   there; the send path itself is generic over the capability, so a
   foreign mod's answering item charges identically in a combined game
   (the upstream-faithful core).
2. **The controller declares a block energy buffer** (capacity and limit
   800,000 FE), where upstream's demand buffer is internal and unbounded.
   The pin cycle only moves FE through capability buffers, so this is how
   a plug feeds it; a controller `limit` above 800,000 clamps here.
3. **The send leg runs in `player_tick_post` through `PlayerSlot`
   places**, not in the level pass through hand places: measured in game
   (probe findings above) that hand-place writes outside an interaction
   context vanish. Demand sampling stays in the level pass (by-UUID
   reads proved working).
4. **Cadence phase from the level clock** (`game_time % 4`) instead of a
   per-handler timer, and the player list is re-read at every sample
   instead of every 64 cycles. Amounts per send match upstream; the
   phase offset and eligibility refresh timing differ.
5. **The wireless setting is a command and an in-memory table** (upstream:
   a GUI packet writing persisted `FluxPlayerData`, validated against
   network membership). This port has no membership surface (slice 1
   deviation 4) and does not persist the setting; a forgotten player
   charges nothing until they set it again. No alive read either —
   spectators are skipped, the dead-player case upstream filters is not
   distinguished.
6. **Main hand and off hand only.** Upstream's hotbar (excluding the
   selected slot), armor and curios classes are not ported; the runtime
   declares their bits. The selected-slot read the hotbar exclusion needs
   now exists in the pin (`player.selected_slot`, used by the send leg),
   so this is scope, not a pin gap.
7. **No proximity rule**, matching upstream (there is none): the harness
   stands the player beside the controllers, but eligibility is the
   wireless join alone — a joined player charges from any distance, and
   the foreign controller beside them gains nothing.
8. **The controller readout gains FE fields** (`buffer/capacity FE
   (network ..., wants ...)`), superseding slice 5's deviation 3, and its
   break carry adds `stored_energy` + payload `energy` only while the
   buffer holds FE (an empty buffer keeps slice 5's config-only carry, so
   CB1/CB2 are unchanged).

### Changelog for 0.2.7

> Controller wireless charging: the flux controller is now a ticking
> point consumer with an 800000 FE demand buffer. Every fourth tick it
> samples what the main-hand and off-hand stacks of players joined to its
> network (fluxnetworks wireless) can take, the cycle feeds its buffer to
> that demand, and every fourth tick it sends into those stacks through
> the item-energy capability, at most its limit per send. Storage items
> answer the item-energy capability over their carried energy so they can
> be charged in hand. A foreign-network controller charges nothing.
> Package 164869 B, sha256
> 8e47007722b2f276506ae5b04ef2ed3d69a7938e75b1bca2095e2ac2703d4255,
> check and fits exit 0, verify-sdk-package 1/1, 66 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices, rust-review

Package: `fluxnetworks.hmod`, **164,869 B**, sha256
`8e47007722b2f276506ae5b04ef2ed3d69a7938e75b1bca2095e2ac2703d4255`.

## Slice 7 — wireless slot classes: hotbar (excluding selected), armor, off-hand observed (0.2.8)

**Pin:** Horizon `11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2".
**Version 0.2.8.** Class `content`, tier `machines`, licence MIT rank 0, unchanged.
No publishing in this slice (0.2.7 was just published, PR #2064).

### Gate first (upstream slot bits + pin reads, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/wirelessslots/gate.md`.
Upstream (`SonarSonic/Flux-Networks` 1.21 @ `ea8b6e0cf708098ab2f02bf5c3d5c1f0ed2a1f5f`,
shallow clone read this slice, deleted after the gate): `WirelessType`
ordinals are the bits — ENABLE 1, MAIN_HAND 2, OFF_HAND 4, HOT_BAR 8,
ARMOR 16, CURIOS 32, INVENTORY 64 with `isActivated` always false for
INVENTORY (`WirelessType.java:7-27`). Handler order in
`FluxControllerHandler.updatePlayers` is main, off, hotbar, armor, curios
(`:131`, `:150`, `:153`, `:161`, `:164`); HOT_BAR iterates
`items.subList(0, selectionSize)` with validator "non-empty and not the
selected stack (or selected empty)" (`:153-160`); ARMOR iterates
`inventory.armor` (`:161-163`). Pin surfaces at 11cd443, measured per
part in the gate: `PlayerRef::selected_slot` (already used by the slice-6
send), `ItemPlace::PlayerSlot` hotbar 0..9, armor 100..=103 and off-hand
-106 (SDK `item_place.rs:24-26`), `/data get` readback — all present;
curios has no SDK surface (only example `curios:ring` strings), so
CURIOS is `blocked(no-curio-surface)`.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `WirelessSlot::HotBar(i32)` / `Armor(i32)` with validating constructors (0..=8, 100..=103 feet-to-head), `ARMOR_SLOTS`, and `wireless_player_slots` resolving a setting to its stacks in upstream order with the selected hotbar slot excluded — 2 tests |
| `src/lib.rs` | sample and send iterate the resolved slots: hands keep their proved reads/places, hotbar/armor read by `PlayerSlot` at the level pass and write by `PlayerSlot` in `player_tick_post` (`wireless_place`, `player_selected_number`) — 1 glue test; send route unchanged (`player_tick_post` + `PlayerSlot`, never by-UUID hand places) |
| `tools/parse_carry.py`, `tools/e2e.sh` | `slotenergy`/`equipenergy` parse modes; WS1-WS3 phases after WC2 (one slot-class bit at a time, every stack read back parsed by slot, exact source conservation) |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.7 -> **0.2.8** (description now names wireless charging) |

### Harness iterations (recorded, not hidden)

Three failed main legs before the pass, none a product defect:

1. `armor.feet` placement landed nothing (ctl armor all null): the pin's
   item-command predicate (`slot_set_by_command` /
   `equipment_slot_accepts`, `commands/items.rs:605-653`) refuses a
   non-equippable stack in chest/legs/feet but takes anything in the head
   slot, so the leg now equips `armor.head` — a real armor slot
   (PlayerSlot 103) that upstream's armor iteration includes.
2. The head stack was invisible to `/data get Inventory`: at this pin the
   player's armor and off hand save under the separate `equipment`
   compound (`save.rs player_tag` lists only slots 0..35 in Inventory),
   so WS2/WS3 read back `equipment.head` / `equipment.offhand` parsed by
   `parse_carry.py equipenergy`. The first WS2 attempt's slot reader also
   masked an absent slot as 0 FE (missing `ok` check); both fixed.
3. One invocation used a port-relative e2e path the slot guard resolved
   from the campaign root (`EXIT:127`, `e2e-launcher-pathfix.log`);
   the `bash ports/fluxnetworks/tools/e2e.sh` form is the repair.

### TDD and ladder

Runtime red first: the new slot rules failed to compile (39 errors,
`red-test.log`, TEST_EXIT:101, forwarded slot 7), then the glue place
test red the same way (`glue-red.log`, TEST_EXIT:101). Final bytes:
**69 passed** (was 66), clippy `-D warnings` clean (forwarded,
`final-test-clippy.log`). Fmt: the forwarded `cargo fmt --check` failed
(`fmt-check-forwarded.log`, FMT_EXIT:1), so `cargo fmt` ran as one direct
local run (slice-5/6 precedent, `fmt-direct.log`), then the forwarded
`--check` passed (FMT_EXIT:0). Package built twice byte-identical in one
local lease and delivered to the port root: **166,803 B**, sha256
`f84b52b11243635ef235c358cfd7edba991aecc0f35017d86a46f547e19ae6e2`, 135
entries, no packed `Cargo.lock`; `check` exit 0 and `fits` against the
pin build exit 0 (`11cd443 made for`, `check-fits.log`) — fits against
today's moved nightly (`f1bb66f`, 2 unrelated items changed since the
pin) is recorded separately in `fits-nightly.log` and is not this
slice's pin. Carry `--check` shows only the 7 known loot DIFFs
(`carry-check.log`). Routing per step: `BUILD_LOCAL` unset forwarded
first for test/clippy/fmt-check/check/fits; the two package builds local
because a forwarded build lands in the remote `target/` and does not
pull the `.hmod` back (measured slice 4); e2e legs local on the launcher
export (`~/.cache/horizon-e2e`, native-11cd443-a5846637da13).

### In-game proof (launcher-built game, native-11cd443-a5846637da13)

Evidence `ports/_shared/evidence/fluxnetworks/wirelessslots/` (copy in
`ports/_shared/evidence/fluxnetworks-e2e/e2e-wirelessslots-launcher.log`):
main leg **PASS + EXIT:0**, unmodded control **FAIL + EXIT:1**,
`SELFTEST=1` **FAIL + EXIT:1**. Verbatim WS lines from the PASS leg:

```
  HOT_BAR: slot1 +220000 FE (0 -> 220000), selected slot0 +0 FE (0 -> 0); sourceJ lost 220000 FE; settled plugJ+controllerJ delta 0 FE
  ARMOR: slot103 +220000 FE (0 -> 220000); hotbar slot0 +0 FE, slot1 +0 FE; sourceJ lost 220000 FE; settled delta 0 FE
  OFF_HAND: slot-106 +200000 FE (0 -> 200000); armor slot103 +0 FE; sourceJ lost 200000 FE; settled delta 0 FE
```

Each WS leg
enables exactly one class bit (modes 9, 17 and 5) against fresh
basic-storage stacks: the enabled stack gains whole 20,000 FE item
inserts parsed back by slot, every other stack gains exactly 0, and
sourceJ's loss equals the enabled gain plus the settled
plug+controller delta (0 in these runs, the controller buffer already
full from WC). WC1/WC2 (main hand, joined gain +220,000/+200,000 FE,
foreign network still), CB1-CB2, BK1-BK4, the recipetypes legs and the
transfer legs (`source: -720000 FE in 6 ticks; receiver: +720000 FE`)
are green in the same run. The SELFTEST leg flips at the slice-2
stone-base assertion (script order), as before; WS1/WS2/WS3 each carry
their own flipped slot-bit expectation behind it.

### Coverage (slice 6's slot-class rows, resolved)

| Family | State | Where |
|---|---|---|
| main-hand charging | **tested** | slice 6 WC1/WC2, green again same run |
| off-hand charging | **tested** | WS3: ENABLE\|OFF_HAND, off-hand stack +200,000 FE parsed, armor +0, source exact (first in-game observation) |
| hotbar excluding selected | **tested** | WS1: ENABLE\|HOT_BAR slot1 +220,000 FE parsed, selected slot0 exactly 0, source exact |
| armor slots | **tested** | WS2: ENABLE\|ARMOR head slot (103) +220,000 FE parsed, both hotbar stacks exactly 0, source exact; product iterates 100..103, harness equips the head slot (deviation below) |
| curios slots | `blocked(no-curio-surface)` | no Curios slot enumeration/place provider in the 11cd443 SDK (gate.md grep); CURIOS bit stays unported |
| main inventory (slots 9..35) | **not ported, upstream-faithful** | upstream never activates INVENTORY (`WirelessType.java:22-27`); this port resolves no inventory slots either |

### Deviations

1. **The armor leg equips the head slot.** The product iterates all four
   armor slots (100..103) in upstream order; only the harness's command
   placement is constrained: `/item replace ... armor.feet` with a
   non-equippable basic-storage stack is refused by the pin's equipment
   predicate, while `armor.head` takes any stack. A foreign equippable
   item in feet/legs/chest charges through the same code.
2. **Armor/off-hand readback reads the `equipment` compound**, where this
   pin saves those slots (`save.rs player_tag`), not the Inventory list.
   Harness-only; the product's `PlayerSlot` numbers are the SDK's
   documented 100..103 / -106.
3. **Sampling hotbar/armor reads by `PlayerSlot` at the level pass**,
   where slice 6 proved hand reads. The demand those reads produce is
   what fills the controller buffer, so the WS legs prove them in game
   (a missed stack would sample 0 and never charge).
4. Curios remain `blocked(no-curio-surface)` and the wireless setting
   remains the slice-6 in-memory command table (not persisted); neither
   changed by this slice.

### Changelog for 0.2.8

> Wireless slot classes: a joined controller now also charges the
> non-selected hotbar slots (the selected stack is excluded, exactly as
> upstream) when HOT_BAR is on, the four armor slots when ARMOR is on,
> and the off hand gets its first in-game proof alongside the main hand.
> Each class is proven in game with parsed before/after payload energy
> and exact source conservation, one bit at a time. Curios slots stay
> blocked (no curios surface at this pin). Package 166803 B, sha256
> f84b52b11243635ef235c358cfd7edba991aecc0f35017d86a46f547e19ae6e2,
> check and fits (pin) exit 0, verify-sdk-package 1/1, 69 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Package: `fluxnetworks.hmod`, **166,803 B**, sha256
`f84b52b11243635ef235c358cfd7edba991aecc0f35017d86a46f547e19ae6e2`.

## Slice 8 — the per-player wireless setting persists per world (0.2.9)

**Pin:** Horizon `11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2".
**Version 0.2.9.** Class `content`, tier `machines`, licence MIT rank 0, unchanged.
No publishing in this slice (0.2.8 was just published, PR #2080).

### Gate first (upstream fields/load/defaults + pin file surface, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/wirelesspersist/gate.md`
(and `slot-status-start.log`: no flux job, no orphan lease). Upstream
(`SonarSonic/Flux-Networks` 1.21 @ `ea8b6e0cf708098ab2f02bf5c3d5c1f0ed2a1f5f`,
shallow clone read this slice, deleted after the gate): `FluxPlayerData`
holds `superAdmin=false`, `wirelessMode=0`, `wirelessNetwork=-1`
(`FluxPlayerData.java:19-21`, `FluxConstants.java:10`); it rides a
serializable NeoForge player attachment (`DataAttachments.java:13-14`,
NBT keys at `FluxPlayerData.java:71-84`), so it saves with the player
data in the world save and loads with it; `EventHandler.java:162-167`
copies itwhole on player clone (death/respawn/dimension); it is set
only by the client packet `Messages.java:642-675` with membership
validation this port does not model. Pin surfaces at 11cd443, measured
per part in the gate: `ServerHost::world_data_files()` +
`ConfigFiles::read/write` (atomic replace) under
`<save>/horizon-mod-data/fluxnetworks/` — the solcarrot `foods.tsv`
route (`ports/solcarrot/src/store.rs`); load at `server_started`, flush
at `server_stopping`/`WorldCloseFinal` (solcarrot's points); UUID key
via `player.uuid()` (already the table key). Curios stays
`blocked(no-curio-surface)` (grep: example strings only, no surface);
`superAdmin` and membership validation stay unported (slice 1
deviation 4), outside the wireless minimum.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `WIRELESS_STORE_HEADER`, `format_wireless_store` / `parse_wireless_store` (`<32 hex UUID>\t<network>\t<mode>` lines, malformed lines skipped, absent UUID = never-configured) — pure rules, 2 tests |
| `src/lib.rs` | `wireless.tsv` through `world_data_files()`: `wireless_snapshot` / `replace_wireless_settings` (cap-bounded), `load_wireless_store` / `save_wireless_store`; load in `server_started`, write-through in the wireless command, flush at `server_stopping` and `WorldCloseFinal`/`WorldCloseFailed` (cleared without saving on `WorldOpenFailed`); the wireless table is replaced at load, never merged across saves — 1 glue test |
| `tools/e2e.sh` | WP1-WP3 phases after WS3: join + fill with the store line parsed in game, relaunch with no wireless command re-issued, fresh-world never-configured leg |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.8 -> **0.2.9** (description now names the persisted setting) |

### TDD and ladder

Runtime red first: the store rules failed to compile (6 errors,
`red-test.log`, TEST_EXIT:101, forwarded), then green. Glue red the
same way (`glue-red.log`, TEST_EXIT:101: missing `wireless_snapshot` /
`replace_wireless_settings`), then green. Final bytes: **72 passed**
(was 69), clippy `-D warnings` clean (forwarded,
`final-test-clippy.log`; one clippy fix in the new test,
`get().is_none()` -> `contains_key`, re-run green). Fmt: the forwarded
`cargo fmt --check` failed (`fmt-check-forwarded.log`, FMT_EXIT:1), so
`cargo fmt` ran as one direct local run (slices 5-7 precedent,
`fmt-direct.log`), then the forwarded `--check` passed (FMT_EXIT:0,
`fmt-check-forwarded2.log`); test+clippy re-ran forwarded on the
formatted bytes. Package built twice byte-identical in one local
lease and delivered to the port root: **170,646 B**, sha256
`fc39f02c96a4ff91a1bcf4be28e58e0e88cdc3704e86b40a95814333c9c5da00`,
135 entries, no packed `Cargo.lock`; `check` exit 0 and `fits` against
the pin build exit 0 (`11cd443 made for`, `check-fits-forwarded.log`).
`verify-sdk-package.py` 1/1 (`verify.log`; its tests line reads the
older `sdk-test.log`, the 72 count is `final-test-clippy.log`). Carry
`--check` shows only the 7 known loot DIFFs (`carry-check.log`).
`src/runtime.rs` in the package is byte-identical to the tree
(`286366384ed6...` both, verify above). Routing per step:
`BUILD_LOCAL` unset forwarded first for test/clippy/fmt-check/
check/fits; the two package builds local because a forwarded build
lands in the remote `target/` and does not pull the `.hmod` back
(measured slice 4); e2e legs local (`BUILD_LOCAL=1`) on the launcher
export (`~/.cache/horizon-e2e`, native-11cd443-dfd3053a9b30); check/
fits ran with
`HORIZON_SDK_BASE=/home/adlf/Desktop/all_the_mods_10_rust_rewrite/ports/_shared/sdk/11cd443/channel`
exported.

### In-game proof (launcher-built game, native-11cd443-dfd3053a9b30)

Evidence `ports/_shared/evidence/fluxnetworks/wirelesspersist/`
(copies in `ports/_shared/evidence/fluxnetworks-e2e/e2e-wirelesspersist-*.log`):
main leg **PASS + EXIT:0** on the first run, unmodded control
**FAIL + EXIT:1** (`the redstone was not consumed (8 left)`),
`SELFTEST=1` **FAIL + EXIT:1**. Verbatim WP lines:

```
  store file /home/adlf/.cache/horizon-e2e/scratch/fluxnetworks-home.GqP28F/saves/FluxNetworksE2E/horizon-mod-data/fluxnetworks/wireless.tsv:
# fluxnetworks wireless v1
4e8ed9fc768038cc8e51473506037c0d	77	3
  store line: uuid=4e8ed9fc768038cc8e51473506037c0d network=77 mode=3
  JOINED PERSISTED: held +2000000 FE (to full); sourceJ lost 1220000 FE; settled plugJ+controllerJ delta -780000 FE
  RELAUNCHED CHARGED: held +2000000 FE (0 -> full, no wireless command issued); sourceJ lost 2000000 FE; settled plugJ+controllerJ delta 0 FE
  NEVER-CONFIGURED: held 0 -> 0 FE; sourceJ 16000000 -> 16000000 FE; plugJ 0 -> 0 FE; controllerJ 0 -> 0 FE
```

WP1 joins ENABLE|MAIN_HAND (mode 3) to 77 and fills a fresh held basic
to its full 2,000,000 FE: sourceJ's loss (1,220,000) equals the gain
plus the settled plug/controller delta (-780,000 — the buffers drained
into the fill), and the store file read back in game holds exactly one
line, parsed to this player's UUID (32 hex), network 77, mode 3.
WP2 quits and relaunches the same world issuing **no** wireless
command (chat asserted free of any wireless answer): a fresh held
basic fills to full again, sourceJ losing exactly 2,000,000 with
settled delta 0 — the loaded setting, keyed by the same UUID, charged
it. WP3 launches a fresh world beside the same joined rig: the held
basic gains exactly 0, sourceJ/plugJ/controllerJ do not move, and no
store file exists in that save. WC1/WC2, WS1-WS3, CB1-CB2, BK1-BK4,
the recipetypes legs and the transfer legs are green in the same run
(`joined: held +200000 FE; sourceJ lost 1000000 FE; settled
plugJ+controllerJ 800000 FE`, transfer `source: -720000 FE in
6 ticks`). The SELFTEST leg flips at the slice-2 stone-base assertion
(script order), as in slices 3-7; WP2 carries its own
inverted-forgotten flip behind it.

### Coverage (slice 6 deviation 5 + slice 7 deviation 4, resolved)

| Family | State | Where |
|---|---|---|
| wireless setting persists across relaunch | **tested** | WP1 join/wireless.tsv parsed `77/3` + fill exact; WP2 relaunch, no wireless command, fresh stack fills exact, sourceJ -2,000,000 |
| never-configured profile gains 0 | **tested** | WP3 fresh world: held 0 -> 0 parsed, rig static at 16,000,000/0/0, no store file |
| store format rules (round-trip, malformed, absent) | **unit-tested** | `wireless_settings_round_trip_through_the_store_text`, `a_malformed_store_line_is_skipped_not_fatal`, glue replace/snapshot round-trip (72 tests) |
| curios slots | `blocked(no-curio-surface)` | unchanged row; gate grep this slice (example strings only) |
| superAdmin / membership validation | **not ported** | unchanged slice-1 deviation 4 security model; the command stays self-service with no membership check |

### Deviations

1. **Write-through on every command, plus close flushes.** Upstream's
   attachment saves with the player data; this port writes
   `wireless.tsv` in the wireless command itself and re-flushes at
   `server_stopping`/`WorldCloseFinal`. The file is therefore readable
   in game immediately (WP1's readback), and `wc_freeze`'s `-1 0`
   writes a default line exactly as upstream's packet would store the
   same fields.
2. **The table is replaced at load, never merged across saves.** A
   setting belongs to the save that wrote it, as upstream's attachment
   belongs to that save's player data; WP3's fresh world is the same
   player UUID with no line in its save, hence never-configured there.
3. **`ctl state` exposes no player UUID at this pin** (its player
   object has no uuid field; measured in WP1's log), so the store
   line's UUID is proven by shape (single line, 32 hex, network/mode
   exact) plus the functional proof — the relaunched game charged
   under the loaded key with no command re-issued. No
   `blocked(<symbol>)`: the key equality is observed behaviour, not a
   guessed field.
4. Curios remain `blocked(no-curio-surface)`; `superAdmin` and network
   membership remain unported with the security model.

### Changelog for 0.2.9

> The per-player wireless setting now persists: the network and mode
> bits a player sets are written to a per-world store file keyed by
> player UUID, loaded when the world opens and flushed on close, so a
> joined player keeps charging after a relaunch with no command
> re-issued, while a profile that never set a mode gains nothing.
> Proven in game: the store line reads back parsed (UUID, network 77,
> mode 3), a relaunched world charges a fresh held stack to full with
> exact source conservation and no wireless command, and a fresh
> world's never-configured profile gains exactly 0. Package 170646 B,
> sha256 fc39f02c96a4ff91a1bcf4be28e58e0e88cdc3704e86b40a95814333c9c5da00,
> check and fits (pin) exit 0, verify-sdk-package 1/1, 72 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Package: `fluxnetworks.hmod`, **170,646 B**, sha256
`fc39f02c96a4ff91a1bcf4be28e58e0e88cdc3704e86b40a95814333c9c5da00`.

## Slice 9 — the block/item blacklist (slice 1 gap 8 closed, 0.2.10)

**Pin:** Horizon `11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2".
**Version 0.2.10.** Class `content`, tier `machines`, licence MIT rank 0, unchanged.
No publishing in this slice (0.2.9 was just published, PR #2080).

### Gate first (jar semantics + pin surfaces, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/blacklist/gate.md` (and
`slot-status-start.log`: no flux job, no orphan lease). Jar
`FluxNetworks-1.21.1-8.0.0.jar`: `FluxConfig$Server.class` strings name
section `blacklist`, keys `blockBlacklistStrings` (default
`actuallyadditions:block_phantom_energyface`) and `itemBlackListStrings`
(default `[""]`), and `EnergyUtils.reloadBlacklist` with its
`BLOCK_BLACKLIST`/`ITEM_BLACKLIST` sets and loaded-counts log line.
Upstream (`SonarSonic/Flux-Networks` 1.21 @ `ea8b6e0`, shallow clone read
this slice, deleted after the gate): a NeoForge SERVER config
(`FluxConfig.java:49-55`, `:220-231` keys, `:265-282` load into
`EnergyUtils.reloadBlacklist`); the skip rule (null/empty skipped,
malformed warned and skipped, unknown registry ids dropped,
`EnergyUtils.java:64-91`); the block list gates
`EnergyUtils.getConnector(BlockEntity, Direction)` (`:94-113`) whose only
block call site is `FluxConnectorHandler.updateSideTransfer` (`:46`),
shared by plug receive (`FluxPlugHandler.java:40-43`) and point send
(`FluxPointHandler.java:31-42`) — and storages. The controller extends
`TransferHandler` directly, so its only blacklist gate is the item list
in wireless `chargeItems` (`FluxControllerHandler.java:180`).
Pin surfaces at 11cd443, measured per part in the gate: the typed
registered-config route (`register_configs` Server kind +
`config_loading`/`config_reloading`; the world's `serverconfig/` copy
wins over `config/`; the default text is written when the file is
missing) — crashutilities' proven route at this pin, and solcarrot's
`config_files()` route alongside it; neighbour block ids via the port's
`block_at`, item ids via `place.stack(host)`. Nothing blocked; curios stay
`blocked(no-curio-surface)`.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `BlacklistConfig` (upstream defaults), `parse_blacklist_config` (present key replaces the default whole, explicit `[]` is empty, malformed/empty entries skipped, duplicates deduped, unknown keys ignored), `format_blacklist_config` (the `[blacklist]` TOML the registered config writes by default), `block_blacklisted` / `item_blacklisted` — 5 tests |
| `src/lib.rs` | `register_configs` (Server kind, `fluxnetworks-server.toml`), `config_loading`/`config_reloading` applying `reloadBlacklist` semantics to the live table, the neighbour gate in all three scans (plug pull, point desired, point push) and the item gate in wireless sample/send — 1 glue test |
| `tools/e2e.sh` | seeded `fluxnetworks-server.toml` (stone + basic storage blocks, default item list) before launch; BL1/BL2 phases after WP3 |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.9 -> **0.2.10** (description names the blacklist config) |

### TDD and ladder

Runtime red first: the new rules failed to compile (17 errors, `red-test.log`,
TEST_EXIT:101, forwarded), then green. Final bytes: **78 passed** (was 72),
clippy `-D warnings` clean (forwarded, `final-test-clippy.log`). Fmt: the
forwarded `cargo fmt --check` failed (`clippy-fmt.log`, FMT_EXIT:1), so
`cargo fmt` ran as one direct local run (slices 5-8 precedent,
`fmt-direct.log`), then the forwarded `--check` passed (FMT_EXIT:0,
`fmt-recheck.log`); test+clippy re-ran forwarded on the formatted bytes.
Package built twice byte-identical in one local lease and delivered to the
port root: **175,655 B**, sha256
`44e3120853753b0a1c7007ba668e22672f458ca119392ed1a5b5bf87a8ce012b`, 135
entries, no packed `Cargo.lock`; `check` exit 0 and `fits` against the pin
build exit 0 (`11cd443 made for`, `check-fits-forwarded.log`).
`verify-sdk-package.py` 1/1 on the final notes (`verify.log`; its tests
line reads the older `sdk-test.log`, the 78 count is
`final-test-clippy.log`; runtime in package = tree,
`fef35a1d5747effc23a90e3abe0efa5f2668fbc2ef5469b8c79aba8b5b62e05f` both).
Carry `--check` shows only the 7 known loot DIFFs (`carry-check.log`).
Routing per step: `BUILD_LOCAL` unset forwarded first for
test/clippy/fmt-check/check/fits; the two package builds local because a
forwarded build lands in the remote `target/` and does not pull the
`.hmod` back (measured slice 4); `cargo fmt` itself direct local only
after the forwarded FMT_EXIT:1 (above); launcher build and e2e legs local
on the launcher export (`~/.cache/horizon-e2e`,
native-11cd443-450d1039d2da); check/fits ran with
`HORIZON_SDK_BASE` exported to the 11cd443 channel.

### In-game proof (launcher-built game, native-11cd443-450d1039d2da)

Evidence `ports/_shared/evidence/fluxnetworks/blacklist/`
(copies in `ports/_shared/evidence/fluxnetworks-e2e/e2e-blacklist-*.log`):
main leg **PASS + EXIT:0** on the first run, unmodded control
**FAIL + EXIT:1** (`the redstone was not consumed (8 left)`),
`SELFTEST=1` **FAIL + EXIT:1**. Verbatim BL lines:

```
  seeded blacklist config: [blacklist] blockBlacklistStrings = ["minecraft:stone", "fluxnetworks:basic_flux_storage"] itemBlackListStrings = [""]
  BLACKLISTED: source1 2000000 FE; plug1 0 FE; receiver1 0 FE
  CONTROL: source lost 2640000 FE in 22 ticks; receiver gained 2640000 FE in 22 ticks
  settled: source 4120000 + plug 0 + point 0 + receiver 11880000 = 16000000 FE
BLACKLIST: with minecraft:stone and fluxnetworks:basic_flux_storage on the block blacklist, the plug beside the full basic gained exactly 0 FE (source unmoved at 2000000, receiver 0) while the control plug beside an unlisted herculean drained its source and filled its receiver at exactly 120000 FE/t over both measured windows, FE conserved at 16000000
```

BL1's plug also stands beside a literal `minecraft:stone` block (stone is
the brief's named entry and is in the seeded list); the fail-capable
neighbour is the full basic storage beside it — without the gate the plug
would pull its 20,000 FE/t and the receiver would fill (deviation 1).
BL2's source loss and receiver gain are each exactly 120,000 FE/t over
their own parsed `t=` windows (2,640,000 FE in 22 ticks both sides), and
with the plug unlinked the rig reads static at 16,000,000 FE conserved.
WP1-WP3, WC1/WC2, WS1-WS3, CB1-CB2, BK1-BK4, the recipetypes legs and the
transfer legs are green in the same run. The SELFTEST leg flips at the
slice-2 stone-base assertion (script order), as in slices 3-8; BL1 carries
its own inverted-blacklist flip behind it.

### Coverage (slice 1 gap 8, resolved)

| Family | State | Where |
|---|---|---|
| block blacklist config (keys, defaults, replace/empty/malformed rules) | **unit-tested** | 5 runtime tests + glue round-trip (78 tests) |
| plug beside a blacklisted block gains exactly 0 | **tested** | BL1: plug 0 FE, basic source unmoved at 2,000,000 FE, receiver 0 FE, all parsed `/fluxnetworks info` |
| plug beside an unlisted block drains at the measured rate | **tested** | BL2: source -2,640,000 FE in 22 ticks and receiver +2,640,000 FE in 22 ticks (120,000 FE/t both sides), settled sum 16,000,000 FE |
| point desired/push gate (same `getConnector` mechanism) | **same helper, not isolated in game** | the desired and push scans skip blacklisted neighbours through the same snapshot check as the plug pull; BL1's point pushes into an unlisted receiver, so a point-only regression would not show there |
| item blacklist gates wireless charging | **unit-tested, not observed in game** | sample and send skip blacklisted item ids; the seeded config keeps upstream's default (empty) item list, so WC/WS/WP legs prove the default path is unaffected, and no leg lists an item |
| default block list (phantom energyface) with no config file | **unit-tested default** | `BlacklistConfig::default` + format round-trip; the e2e seeds its own list from the first launch |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **The seeded list carries `minecraft:stone` plus the basic storage.**
   Stone is the brief's named entry, but a vanilla stone block answers no
   energy capability at this pin, so a plug beside stone alone gains 0
   with no gate at all — vacuous. The rig therefore also lists
   `fluxnetworks:basic_flux_storage`, the full energy neighbour beside
   the same plug: without the gate BL1 fails (the plug pulls and the
   receiver fills). Stone proves a vanilla id parses and matches; the
   basic proves the gate. Earlier phases are unaffected because every
   outside block they drain or fill is a herculean storage (unlisted)
   and no basic storage block is a plug/point neighbour before BL1.
2. **Only the two blacklist keys are read.** The registered file carries
   just the `[blacklist]` section; a hand-written file with upstream's
   other `FluxConfig` sections parses (unknown keys ignored) but those
   keys stay hard-coded as before (limits, `enableFluxRecipe` — the
   recorded next slice).
3. **Unknown well-formed ids are kept** (they simply never match a block
   or item id), where upstream drops them at registry lookup; malformed
   and empty entries are skipped exactly as upstream's rule, minus its
   logger warning (the SDK has none).
4. **Lists are capped at 1024 entries** (first wins), bounding a typo-farm
   config; upstream's set is unbounded. No shipped or seeded list nears it.
5. **The table starts empty until `config_loading`**, which fires where
   the Server kind loads, before `server_about_to_start` — no tick reads
   the table earlier. A file edited mid-run reloads through
   `config_reloading`, as upstream's `ModConfigEvent.Reloading` reloads
   `reloadBlacklist`; the e2e seeds from the start instead of depending
   on the reload poll.
6. **Config route**: the typed registered config (per-world
   `serverconfig/` copy wins) rather than solcarrot's `config_files()`
   plain file — it is the NeoForge SERVER-config shape upstream uses,
   with the same read-at-load lifetime solcarrot documents.

### Changelog for 0.2.10

> The block blacklist lands: a registered server config
> (config/fluxnetworks-server.toml, or the world serverconfig copy) lists
> block ids flux devices refuse as outside neighbours and item ids
> wireless charging refuses, with upstream defaults
> (actuallyadditions:block_phantom_energyface for blocks, none for
> items), read at load and reloaded on a file change. Proven in game: a
> plug beside a listed full basic storage (and a listed stone block)
> gains exactly 0 FE with its source unmoved at 2000000 FE, while the
> control plug beside an unlisted herculean drains and fills at exactly
> 120000 FE/t over both parsed windows with FE conserved at 16000000.
> Package 175655 B, sha256
> 44e3120853753b0a1c7007ba668e22672f458ca119392ed1a5b5bf87a8ce012b,
> check and fits (pin) exit 0, verify-sdk-package 1/1, 78 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices, rust-review

Package: `fluxnetworks.hmod`, **175,655 B**, sha256
`44e3120853753b0a1c7007ba668e22672f458ca119392ed1a5b5bf87a8ce012b`.

## Slice 10 — the `enableFluxRecipe` gate and the item blacklist in game (0.2.11)

**Pin:** Horizon `11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2".
**Version 0.2.11.** Class `content`, tier `machines`, licence MIT rank 0, unchanged.
No publishing in this slice (0.2.10 was just published, PR #2080; the
orchestrator appends any bump onto the retained PR).

### Gate first (jar semantics + reload surface, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/fluxrecipegate/gate.md` (and
`slot-status-start.log`: no flux job, no orphan lease). Jar
`FluxNetworks-1.21.1-8.0.0.jar`: `FluxConfig$Server.class` strings name
section `general`, key `enableFluxRecipe` ("Enables redstone being
compressed with the bedrock and obsidian to get flux dusts."), and
`EventHandler.class` names it. Upstream (`SonarSonic/Flux-Networks` 1.21 @
`ea8b6e0`, shallow clone read this slice, deleted after the gate):
`define("enableFluxRecipe", true)` in `[general]`
(`FluxConfig.java:209-213`, **default true**); `Server.load()` copies it to
the static in the same cycle as `reloadBlacklist` (`:269,272`); the press
returns early with no cancellation when it is false
(`EventHandler.onPlayerInteract`, `EventHandler.java:74`), so the click is
an ordinary left-click. The item gate is `EnergyUtils.getConnector(stack)`
returning null for a listed item at `FluxControllerHandler.java:180`.
Pin per part at 11cd443: `config_reloading` polls the tracked file's mtime
once a second (`native_configs.rs:23,60-85`); the seeded
`config/fluxnetworks-server.toml` (no world `serverconfig/` copy) is the
tracked path, so a mid-run rewrite reloads both sections. Both halves
EXPRESSIBLE on the 0.2.10 registered config; nothing blocked.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `ServerConfig` (`enable_flux_recipe` + `BlacklistConfig`), `parse_server_config` (both sections; a present blacklist key still replaces whole; an unreadable `enableFluxRecipe` value keeps the default), `format_server_config` (registered default text with `[general]` above `[blacklist]`); `parse_blacklist_config`/`format_blacklist_config` kept as the blacklist-only view — 4 tests |
| `src/lib.rs` | the live static is now the whole `ServerConfig`; `config_loading`/`config_reloading` apply `Server.load()` semantics to both sections; `register_configs` writes the two-section default; the press hook gates on the live switch (early `Continue`, upstream's shape) — glue test updated/extended |
| `tools/e2e.sh` | seeded config gains `[general] enableFluxRecipe = true`; FR1/FR2/IB1/IB2 phases after BL2 rewrite the one file mid-run (reload wait) and flip each gate both ways |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.10 -> **0.2.11** (description names the general switch) |

### TDD and ladder

Runtime red first: the new server-config rules failed to compile (11
errors, `red-test.log`, TEST_EXIT:101, forwarded), then green. Final
bytes: **82 passed** (was 78), clippy `-D warnings` clean (forwarded,
`final-test-clippy.log`). Fmt: the forwarded `cargo fmt --check` failed
(`fmt-check-forwarded.log`, FMT_EXIT:1), so `cargo fmt` ran as one direct
local run (slices 5-9 precedent, `fmt-direct.log`), then the forwarded
`--check` passed (FMT_EXIT:0, `fmt-recheck.log`); test+clippy re-ran
forwarded on the formatted bytes (`final-test-clippy.log`,
TEST_CLIPPY_EXIT:0). Package built twice byte-identical in one local
lease and delivered to the port root: **177,346 B**, sha256
`f9bb5393288476548dff1230d978ec31b5120b5f4259a5e3c6eca7723137edc9`, 135
entries, no packed `Cargo.lock`; `check` exit 0 (forwarded) and `fits`
against the pin build exit 0 (`11cd443 made for`, `fits-pin.log`); fits
against today's moved nightly (`f1bb66f does not fit: 2 items changed`,
`Tags::name` removed / `Item` literal — both unrelated to this package,
slice-7 precedent) is recorded in `check-fits-forwarded.log`.
`verify-sdk-package.py` 1/1 on the final notes (`verify.log`; its tests
line reads the older `sdk-test.log`, the 82 count is
`final-test-clippy.log`). Carry `--check` shows only the 7 known loot
DIFFs (`carry-check.log`). Routing per step: `BUILD_LOCAL` unset
forwarded first for test/clippy/fmt-check/check/fits; the two package
builds local because a forwarded build lands in the remote `target/`
and does not pull the `.hmod` back (measured slice 4); `cargo fmt`
itself direct local only after the forwarded FMT_EXIT:1 (above);
launcher build and e2e legs local on the launcher export
(`~/.cache/horizon-e2e`, native-11cd443-65f0573f3936); check/fits ran
with `HORIZON_SDK_BASE` exported to the 11cd443 channel.

### In-game proof (launcher-built game, native-11cd443-65f0573f3936)

Evidence `ports/_shared/evidence/fluxnetworks/fluxrecipegate/`
(copies in `ports/_shared/evidence/fluxnetworks-e2e/e2e-fluxrecipegate-*.log`):
main leg **PASS + EXIT:0** on the first run, unmodded control
**FAIL + EXIT:1** (`the redstone was not consumed (8 left)`),
`SELFTEST=1` **FAIL + EXIT:1**. Verbatim FR/IB lines:

```
  after the click: redstone left 8; obsidian at 20,102,6 is 'minecraft:air'; gap 'minecraft:air'; dust 0 -> 0
  after the click: redstone left 0; obsidian at 22,102,6 is 'minecraft:air'; gap 'minecraft:obsidian'
  dust 0 -> 8
FLUXRECIPE: with enableFluxRecipe=false reloaded mid-run, the bedrock press left all 8 redstone in the gap, made no dust (parsed counts unchanged), mined the obsidian as an ordinary click and wrote nothing into the gap; restoring true mid-run made the same press consume its redstone and the obsidian and yield exactly 8 dust again
  LISTED: held 0 -> 0 FE; sourceJ 16000000 -> 16000000 FE; plugJ 0 -> 0 FE; controllerJ 0 -> 0 FE
    controllerJ: Flux Controller at 11,100,20: 0/800000 FE (network 77, limit 800000 FE/t, priority 0, wants 0, t=1396)
  UNLISTED: held +180000 FE; sourceJ lost 980000 FE; settled plugJ+controllerJ delta 800000 FE
ITEMBLACKLIST: with fluxnetworks:basic_flux_storage on itemBlackListStrings (reloaded mid-run), the joined controller's held basic gained exactly 0 FE (sourceJ/plugJ/controllerJ unmoved, wants 0, all parsed); removing it from the list (reloaded again) charged the same rig at the proved whole-20000-insert rate with sourceJ's loss exact
```

FR1's press stands on bedrock with 8 summoned redstone: with the gate
reloaded off, all 8 remain parsed in the gap, the dust count is
unchanged, the obsidian is mined to air as an ordinary click (no
cancellation — upstream's early return), and the gap stays air. FR2
reloads `true` and the same press consumes redstone and obsidian and
yields exactly 8 dust. IB1 joins the player to network 77 (mode 3)
holding a fresh basic: listed, it gains exactly 0 over 80 ticks with
sourceJ/plugJ/controllerJ unmoved and `wants 0` parsed. IB2 freezes,
unlists (reload), re-joins and charges: +180,000 FE in whole 20,000
inserts, sourceJ's loss exactly the gain plus the settled
plug/controller delta. BL1/BL2, WP1-WP3, WC1/WC2, WS1-WS3, CB1-CB2,
BK1-BK4, the recipetypes legs and the transfer legs are green in the
same run (BL2 control: source lost 2,760,000 FE in 23 ticks, receiver
gained 2,760,000 FE in 23 ticks; settled sum 16,000,000 FE). The
SELFTEST leg flips at the slice-2 stone-base assertion (script order),
as in slices 3-9; FR1, FR2, IB1 and IB2 each carry their own flipped
expectation behind it.

### Coverage (slice 9's open rows, resolved)

| Family | State | Where |
|---|---|---|
| `enableFluxRecipe = false` press gate | **tested** | FR1: redstone 8 left parsed, dust unchanged parsed, obsidian mined (not cancelled), gap air — all after a mid-run reload |
| press restored by reload | **tested** | FR2: `true` reloaded mid-run, press yields exactly 8 dust parsed |
| item blacklist gates wireless charging | **tested** | IB1: joined held basic exactly 0 FE listed (source/plug/controller unmoved, `wants 0` parsed); IB2: unlisted again charges whole inserts, source loss exact |
| server-config keys/defaults/reload rules | **unit-tested + in-game** | 4 runtime tests + glue round-trip (82 tests); seeded load + three mid-run reloads in game |
| point desired/push gate (same `getConnector` mechanism) | **same helper, not isolated in game** | unchanged from slice 9 |
| other `FluxConfig` keys (limits, chunk loading, …) | **not ported** | deviation 1 below; the next slice gates on the `[energy]` limits |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **Only `enableFluxRecipe` and the two blacklist lists are read.**
   The registered file now carries `[general]` and `[blacklist]`;
   upstream's other keys (`enableChunkLoading`, the `[energy]` limits,
   `maximumPerPlayer`, super-admin permission, …) stay hard-coded or
   unported, as slice 9's deviation 2 recorded for limits. A hand-written
   file carrying them parses (unknown keys ignored).
2. **An unreadable `enableFluxRecipe` value keeps the default `true`**
   (first-token `true`/`false` only), where NeoForge's spec corrects a
   malformed boolean to its default with a warning this port has no
   logger for. Same outcome, no warning.
3. **The live table starts press-on with empty lists until
   `config_loading`** (slice 9 deviation 5 carried): a `vec!` cannot
   build the phantom default in a static, and no tick reads the table
   before the load. Slice 9 deviations 3 (unknown ids kept) and 4
   (1024-entry cap) carry unchanged.
4. **Reload proof is behavioural**: each mid-run flip is proven by the
   gated behaviour itself flipping both ways (FR1→FR2, IB1→IB2), after
   the harness waits out the pin's one-second mtime poll (`sleep 3` +
   60 ticks). No config-state readout exists at this pin.

### Changelog for 0.2.11

> The creating-flux press now follows the server config: general
> enableFluxRecipe (default true) in config/fluxnetworks-server.toml
> turns the bedrock press off when false (the redstone is left and no
> dust is made), read at load and reloaded on a file change. The item
> blacklist is proven in game: with fluxnetworks:basic_flux_storage
> listed, a joined controller's held basic gains exactly 0 FE, and
> unlisting it charges the same rig at the proved rate. Package
> 177346 B, sha256
> f9bb5393288476548dff1230d978ec31b5120b5f4259a5e3c6eca7723137edc9,
> check and fits (pin) exit 0, verify-sdk-package 1/1, 82 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices, rust-review

Package: `fluxnetworks.hmod`, **177,346 B**, sha256
`f9bb5393288476548dff1230d978ec31b5120b5f4259a5e3c6eca7723137edc9`.

## Slice 11 — the `[energy]` limits: `defaultLimit` live for fresh devices, declared buffers blocked (0.2.12)

**Pin:** Horizon `11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2".
**Version 0.2.12.** Class `content`, tier `machines`, licence MIT rank 0, unchanged.
No publishing in this slice (0.2.11 was just published, PR #2080; the
orchestrator appends any bump onto the retained PR).

### Gate first (jar `[energy]` semantics + pin declaration timing, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/energyconfig/gate.md` (and
`slot-status-start.log`: no flux job, no orphan lease). Jar
`FluxNetworks-1.21.1-8.0.0.jar`: `FluxConfig$Server.class` strings name
section `energy`, keys `defaultLimit` ("The default transfer limit of a
Flux Plug, Point and Controller"), `basicCapacity`, `basicTransfer`,
`herculeanCapacity`, `herculeanTransfer`, `gargantuanCapacity`,
`gargantuanTransfer`. Upstream (`SonarSonic/Flux-Networks` 1.21 @
`ea8b6e0`, shallow clone read this slice, deleted after the gate):
`defineInRange(key, default, 0, Long.MAX_VALUE)` for all seven
(`FluxConfig.java:233-262`: 800000 / 2000000 / 20000 / 16000000 / 120000 /
128000000 / 720000), copied to the statics in `Server.load()` (`:275-281`).
`defaultLimit` and each tier transfer are *construction-time* initial
limits (`FluxConnectorHandler.java:22`, `FluxControllerHandler.java:37`,
`FluxStorageHandler.java:101,113,125` — the handler's `mLimit`, then
per-device persisted); tier capacity is read *live* on every call
(`getMaxEnergyStorage()`, `FluxStorageHandler.java:105-131`). Pin per
part at 11cd443: `Registrar::block_energy` declarations are consumed
once into a frozen installed table (`registration_access.rs` install
keeps the first table; `first_enabled` answers), while Server configs
load at world open and reload mid-run through
`config_loading`/`config_reloading` — so the readout/runtime derivation
in `device_from` can follow the live config but the declared buffers
cannot. Split verdicts in the gate: readout + runtime transfer caps
live; `block_energy` declarations and the storage-item declarations
`blocked(<symbol>)` (below). Nothing else blocked; curios stay
`blocked(no-curio-surface)`.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `EnergyConfig` (the seven `[energy]` values, upstream defaults, `tier_sizes`/`transfer_for` derivations), parsed in `parse_server_config` (present key replaces, omitted keeps default, unreadable keeps default, values clamp to `0..=i32::MAX`), written by `format_server_config`'s `[energy]` section; `carried_controller_with` judges a controller's untouched limit against a live default — 5 tests |
| `src/lib.rs` | `device_from_energy` / `controller_config_from_energy` derive capacity and the absent-`limit` default from the live snapshot (stored `limit` still wins); `device_from`/`controller_config_from` delegate with the snapshot; `block_drops` judges carries against the live defaults; the static starts at the upstream `[energy]` defaults — 1 glue test |
| `tools/e2e.sh` | `limit_of`/`capacity_of` parsers; `rewrite_server_config` gains the `defaultLimit` argument (800000 default, so FR/IB rewrites are unchanged in effect); EC0/EC1/EC2 phases after IB2 |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.11 -> **0.2.12** (description names the `[energy]` limits) |

### TDD and ladder

Runtime+glue red first: the new rules failed to compile (20 errors,
`red-test.log`, TEST_EXIT:101, forwarded), then green. Final bytes:
**88 passed** (was 82), clippy `-D warnings` clean (forwarded,
`final-test-clippy.log`; the first clippy attempt passed `--locked`,
which the remote sync refuses for want of a lockfile — `clippy.log`
keeps that failure, the rerun without it is clean). Fmt: the forwarded
`cargo fmt --check` failed (`fmt-check-forwarded.log`, FMT_EXIT:1), so
`cargo fmt` ran as one direct local run (slices 5-10 precedent,
`fmt-direct.log`), then the forwarded `--check` passed (FMT_EXIT:0,
`fmt-recheck.log`); test+clippy re-ran forwarded on the formatted bytes
(`final-test-clippy.log`, TEST_CLIPPY_EXIT:0). Package built twice
byte-identical in one local lease and delivered to the port root:
**180,585 B**, sha256
`8979f7126994f01e45de1e415eeb2bc83f9b1e53467131394b01a1e69fc5e47d`, 135
entries, no packed `Cargo.lock` (`sdk-build2.log`; the first build
comparison, `sdk-build.log`, compared a stale 0.2.11 root copy against
itself and was rerun against the `target/` artifact). `check` exit 0
(forwarded) and `fits` against the pin build exit 0 (`11cd443 made for`,
`fits-pin.log`); fits against today's moved nightly (`f1bb66f does not
fit: 2 items changed`, `Tags::name` removed / `Item` literal — both
unrelated to this package, slice-7 precedent) is recorded in
`check-fits-forwarded.log`. Carry `--check` shows only the 7 known loot
DIFFs (`carry-check.log`). Routing per step: `BUILD_LOCAL` unset
forwarded first for test/clippy/fmt-check/check/fits; the two package
builds local because a forwarded build lands in the remote `target/`
and does not pull the `.hmod` back (measured slice 4); `cargo fmt`
itself direct local only after the forwarded FMT_EXIT:1 (above);
launcher build and e2e legs local on the launcher export
(`~/.cache/horizon-e2e`, native-11cd443-7657b13a49b4); check/fits ran
with `HORIZON_SDK_BASE` exported to the 11cd443 channel.

### In-game proof (launcher-built game, native-11cd443-7657b13a49b4)

Evidence `ports/_shared/evidence/fluxnetworks/energyconfig/`
(copies in `ports/_shared/evidence/fluxnetworks-e2e/e2e-energyconfig-*.log`):
main leg **PASS + EXIT:0** on the first run, unmodded control
**FAIL + EXIT:1** (`the redstone was not consumed (8 left)`),
`SELFTEST=1` **FAIL + EXIT:1**. Verbatim EC lines:

```
  control plug: Flux Plug at 20,100,24: 0/800000 FE (comparator 0, network none, limit 800000 FE/t, priority 0, t=1842)
  fresh seeded plug: Flux Plug at 20,100,22: 0/400000 FE (comparator 0, network none, limit 400000 FE/t, priority 0, t=2005)
  seeded transfer: source -2800000 FE in 7 ticks; receiver +2400000 FE in 6 ticks
ENERGYCONFIG: with defaultLimit=400000 reloaded mid-run, a fresh plug read limit 400000 FE/t and a 400000 FE buffer exact (parsed; the unseeded control fresh plug read 800000 exact before), and a gargantuan-to-gargantuan rig through that seeded plug and point carried exactly 400000 FE/t over both measured windows (source loss and receiver gain, parsed t= windows)
```

EC0's fresh plug, placed under the running config (no `[energy]` key
anywhere yet), parses `limit 800000 FE/t` and an 800000 FE buffer
exact. EC1 rewrites the one registered file mid-run with
`defaultLimit = 400000` (the pin's one-second poll reloads it) and
places a fresh plug *after* the reload: parsed `0/400000 FE (… limit
400000 FE/t …)` exact — upstream's fresh-handler default, not the
declared buffer (which stays 800000; deviation 3). EC2 joins that plug
and a fresh point (network 66) between a full gargantuan source
(128,000,000 FE set while unlinked) and an empty gargantuan receiver:
the seeded 400000 limits are the bottleneck under the gargantuan
tier's 720000, and both windows carry exactly 400000 FE/t
(-2,800,000 in 7 ticks; +2,400,000 in 6 ticks, parsed). FR1/FR2, IB1/IB2,
BL1/BL2, WP1-WP3, WC1/WC2, WS1-WS3, CB1-CB2, BK1-BK4, the recipetypes
legs and the transfer legs (`source: -720000 FE in 6 ticks; receiver:
+720000 FE in 6 ticks`, held 16000000 FE) are green in the same run.
The SELFTEST leg flips at the slice-2 stone-base assertion (script
order), as in slices 3-10; EC1 and EC2 each carry their own flipped
expectation behind it.

### Coverage (the `[energy]` family, per part)

| Family | State | Where |
|---|---|---|
| `defaultLimit` fresh plug/point readout (absent stored limit) | **tested** | EC0 control 800000 parsed before; EC1 seeded 400000 parsed after a mid-run reload, buffer capacity 400000 parsed |
| `defaultLimit` runtime transfer cap (fresh plug + point) | **tested** | EC2: gargantuan-to-gargantuan at exactly 400000 FE/t on both parsed windows |
| tier transfer/capacity derivations (fresh/absent-limit devices, live capacity) | **tested** (slice 41) | ET1: the same fresh herculean/basic read `120000 FE/t` / `2000000 FE` before the reload (control) and `90000 FE/t` (16,000,000 FE capacity) / `1500000 FE` after seeding `herculeanTransfer=90000` + `basicCapacity=1500000` mid-run; ET2: herculean-to-herculean carried exactly 90000 FE/t on both parsed windows (run 50437594034); the rules stay unit-tested (`tier_sizes_follow_the_seeded_energy`, `a_fresh_device_takes_the_seeded_energy_defaults`) |
| controller starting limit follows `defaultLimit` | **unit-tested path** | `controller_config_from_energy` glue assertion; WC/WS/WP legs run at the 800000 default unchanged |
| declared block buffers (`block_energy` capacity/max_insert/max_extract) | **plug migrated to dynamic provider (slice 20)** (`block_entity_capability`, live `[energy]` seeds both directions); point/storage/controller declarations remain `blocked(DefaultCapabilitiesRegistrar::block_energy)` at 7ec3f5b (frozen first-enabled installed table, `default_capabilities.rs:40,83-88`) | DC-A/DC-B hosted exact (1200000 above / 400000 settle); EC2 runtime caps unchanged |
| storage item buffers (`ITEM_ENERGY` registration), crafting payload clamp | **implemented live capacity (slice 19)**: capacity follows the seeded `[energy]` tier per call (`storage_item_capacity`), transfer stays register-captured tier value; crafting payload clamps use the live capacity | DB1 hosted (45000 exact) |
| `[energy]` parse rules (replace/omitted/unreadable/clamp) | **unit-tested** | 3 runtime tests + format round-trips (88 tests) |
| other `FluxConfig` keys (chunk loading, super-admin, OneProbe, …) | **not ported** | deviation 5 below; the next slice gates on `enableChunkLoading` |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **The live table now reads three sections.** Slice 10's deviation 1
   ("only `enableFluxRecipe` and the two blacklist lists are read") is
   superseded in part: `[general]`, `[blacklist]` and `[energy]` are
   read; the remaining keys (`enableChunkLoading`, `maximumPerPlayer`,
   super-admin permission/level, the Common/Client OneProbe keys) stay
   hard-coded or unported. Slice 9's deviation 2 is updated the same
   way; its caps (1024-entry lists, unknown ids kept) carry unchanged.
2. **Existing devices follow the live default; upstream captures at
   construction.** This port stores no `limit`/`capacity` in a device's
   NBT during its life (only the carry patches write `limit`), so a
   device with no stored limit re-reads the live `[energy]` defaults
   on every read, where upstream's handler keeps the limit it was
   constructed with. The brief's assertion is the fresh device, which
   is faithful either way (EC1 places after the reload); a pre-existing
   plug's readout also becomes 400000 after EC1's reload in this port,
   and would not upstream. Recording it, not hiding it — capturing at
   placement would need the placement payload to write `limit` even
   for `setblock`-placed devices, which this pin does not route
   through `on_block_placed_by`.
3. **Declared buffers stay register-time** (`blocked` rows above):
   `block_energy` capacities/per-call limits and the storage-item
   buffers keep the upstream defaults whatever the file seeds. The EC
   proof seeds *below* the declaration (400000 < 800000), so the
   runtime caps are the binding constraint there; a seed above the
   declaration would be clamped by it on capability moves while the
   readout claimed more. The controller readout's buffer denominator
   stays the declared 800000 for the same reason (its `limit` field
   follows the live default).
4. **Range clamp to the port's `i32`** (upstream `0..Long.MAX_VALUE`):
   a negative seed clamps to 0, an over-`i32` seed to `i32::MAX`, an
   unreadable one keeps the upstream default (deviation 2 of slice 10,
   extended from the boolean to the seven integers).
5. **The static starts at the upstream `[energy]` defaults**, so no
   tick before `config_loading` can read a wrong limit; slice 10's
   deviation 3 (press-on with empty lists until the load) now covers
   only the blacklist lists. Reload proof is behavioural as in
   slice 10: EC0→EC1 flips the readout and EC2 measures the seeded
   rate, after the harness waits out the one-second poll.

### Changelog for 0.2.12

> The [energy] limits now follow the server config: defaultLimit
> (default 800000) and the three tier capacity/transfer defaults in
> config/fluxnetworks-server.toml seed the readout limit, buffer
> capacity and runtime transfer cap of devices with no stored limit,
> read at load and reloaded on a file change. Proven in game: an
> unseeded fresh plug reads limit 800000 FE/t exact, and after
> defaultLimit=400000 is reloaded mid-run a fresh plug reads limit
> 400000 FE/t and a 400000 FE buffer exact while a gargantuan rig
> through it carries exactly 400000 FE/t. The register-time energy
> buffer declarations stay at the upstream defaults (blocked at this
> pin). Package 180585 B, sha256
> 8979f7126994f01e45de1e415eeb2bc83f9b1e53467131394b01a1e69fc5e47d,
> check and fits (pin) exit 0, verify-sdk-package 1/1, 88 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices, rust-review, rust-port

Package: `fluxnetworks.hmod`, **180,585 B**, sha256
`8979f7126994f01e45de1e415eeb2bc83f9b1e53467131394b01a1e69fc5e47d`.

## Slice 12 — `enableChunkLoading`: a joined plug holds its chunk (0.2.13)

**Pin:** Horizon `11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2".
**Version 0.2.13.** Class `content`, tier `machines`, licence MIT rank 0, unchanged.
No publishing in this slice (0.2.12 was just published, PR #2096; the
orchestrator appends any bump onto the retained PR).

### Gate first (jar semantics + pin ticket surface, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/chunkloading/gate.md` (and
`slot-status-start.log`: no flux job, no orphan lease). Jar
`FluxNetworks-1.21.1-8.0.0.jar`: `FluxConfig$Server.class` strings name
section `general`, key `enableChunkLoading` ("Allows flux devices to
enable chunk loading."). Upstream (`SonarSonic/Flux-Networks` 1.21 @
`ea8b6e0cf708098ab2f02bf5c3d5c1f0ed2a1f5f`, shallow clone read this slice,
deleted after the gate): `define("enableChunkLoading", true)`
(`FluxConfig.java:214-217`, the last `[general]` key), copied to the
static in `Server.load()` (`:270`). Which devices: every
`TileFluxDevice` except storages — both live call sites carry
`!getDeviceType().isStorage()` (`TileFluxDevice.java:357-363` settings
apply and `:477-485` legacy packet path). Load timing: a device holds
its chunk only when its persisted `forced_loading` flag is set (GUI
toggle, `GuiFluxDeviceHome.java:151-154`), through the NeoForge
`TicketController` `fluxnetworks:device`
(`FluxChunkLoading.java:11`), `forceChunk(..., load, true)`. Validation
(`FluxChunkLoading.java:13-38`): key off removes ALL tickets; on, a
ticket stays only while its owner still holds a device. Unload on
remove: `setRemoved()` releases the ticket synchronously (`:112-125`).
Pin per part at 11cd443: `Registrar::register_ticket_controller(name,
validates)` + `ChunkRef::set_mod_forced(host, controller,
TicketOwner::Block(pos), forced, natural_spawning)` (the
`TicketController.forceChunk` twin: chunk forced, entity ticking, saved
under the controller id), `validate_tickets` +
`TicketValidation::{block_tickets, remove_block_tickets}` (the
`LoadingValidationCallback` analogue), and the slices-9-11 mid-run
`config_reloading` route for the key itself. `chunk_load`/`chunk_unload`
exist as listen notices only — the ticket, not a hook answer, is the
holding mechanism at this pin. Nothing the brief's minimum needs is
`blocked(<symbol>)`; the per-device GUI toggle is the one part not
ported (deviation 1). Declared-buffer `blocked(...)` rows from slice 11
stand unchanged and were not retried.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `CHUNK_LOADING_ENABLED`, `ServerConfig::enable_chunk_loading` (default true), parsed/formatted under `[general]` (`enableChunkLoading`, unreadable keeps default), `keeps_chunk_loaded(kind, network, enabled)` (joined + non-storage + key on) — 2 tests |
| `src/lib.rs` | ticket controller `device` registered with validation in `register`; `HELD_CHUNKS` bookkeeping + `plan_chunk_holds`/`reconcile_chunk_tickets`/`set_chunk_ticket` in the level pass (hold qualifying members, release the rest, natural spawning forced as upstream); `validate_tickets` hook (key off removes all, else keeps tickets whose owner still qualifies) — 2 glue tests |
| `tools/e2e.sh` | seeded config gains `enableChunkLoading = true`; `rewrite_server_config` gains the chunkloading argument; CH0-CH3 phases after EC2 (far rig in one chunk, unlinked off-rig differential, mid-run false release, restore) |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.12 -> **0.2.13** (description names the chunk switch) |

### TDD and ladder

Runtime red first: the new rules failed to compile (14 errors,
`red-test.log`, TEST_EXIT:101, forwarded), then green after the first
glue pass except one exhaustive `ServerConfig` test literal
(`test.log` kept: missing `enable_chunk_loading` field), fixed, then
green. Final bytes: **92 passed** (was 88), clippy `-D warnings` clean
(forwarded, `final-test-clippy.log`, TEST_CLIPPY_EXIT:0 on the formatted
bytes; the first clippy attempt passed `--locked`, which the remote
sync refuses for want of a lockfile — `clippy-locked.log` keeps that
failure, CLIPPY_LOCKED_EXIT:101, the rerun without it is clean).
Fmt: the forwarded `cargo fmt --check` failed
(`fmt-check-forwarded.log`, FMT_EXIT:1), so `cargo fmt` ran as one
direct local run (slices 5-11 precedent, `fmt-direct.log`), then the
forwarded `--check` passed (FMT_EXIT:0, `fmt-recheck.log`); test+clippy
re-ran forwarded on the formatted bytes. Package built twice
byte-identical in one local lease and delivered to the port root:
**184,907 B**, sha256
`9fac56146871e06e68b25e327e9df92c992aa68d82f1388816601c030f86d773`, 135
entries, no packed `Cargo.lock` (`sdk-build2.log`, BUILD2_EXIT:0 +
CMP_OK). `check` exit 0 (forwarded) and `fits` against the pin build
exit 0 (`11cd443 made for`, `check-fits-forwarded.log`); fits against
the floating `nightly` name exits 2 (no SDK under that channel name,
`fits-nightly.log`) — the pin fits line is this slice's gate.
Carry `--check` shows only the 7 known loot DIFFs (`carry-check.log`,
CARRY_EXIT:0). Routing per step: `BUILD_LOCAL` unset forwarded first
for test/clippy/fmt-check/check/fits; the two package builds local
because a forwarded build lands in the remote `target/` and does not
pull the `.hmod` back (measured slice 4); `cargo fmt` itself direct
local only after the forwarded FMT_EXIT:1 (above); launcher build and
e2e legs local on the launcher export (`~/.cache/horizon-e2e`,
native-11cd443-231717432c83); check/fits ran with `HORIZON_SDK_BASE`
exported to the 11cd443 channel.

### Harness iterations (recorded, not hidden)

Three main-leg attempts. Attempt 1 (`e2e-launcher.log` overwritten by
the pass; its CH1 lines quoted in the session log) failed its far
transfer window: the rig, joined at t~2275 with the player then
travelling ~300 ticks, drained itself dry (source 0, receiver
16,000,000 FE exact by t=2585) before the window opened — the chunk
plainly held (the far device line read exact), but nothing was left to
move. The point now stays unlinked until CH1 joins it from the arena.
Attempt 2 failed at WP1 (`e2e-launcher-flake-wp1.log`): the wireless
answer was crowded out of the 12-line chat window under slot
contention (a pre-existing harness race; the product bytes are the same
ones that passed WP1 in attempt 1). Attempt 3 passed first run.

### In-game proof (launcher-built game, native-11cd443-231717432c83)

Evidence `ports/_shared/evidence/fluxnetworks/chunkloading/`
(copies in `ports/_shared/evidence/fluxnetworks-e2e/e2e-chunkloading-*.log`):
main leg **PASS + EXIT:0**, unmodded control **FAIL + EXIT:1**
(`the redstone was not consumed (8 left)`), `SELFTEST=1` **FAIL +
EXIT:1**. Verbatim CH lines:

```
  off-rig plug near: Flux Plug at 502,100,0: 0/800000 FE (comparator 0, network none, limit 800000 FE/t, priority 0, t=2516)
  joined plug from far: Flux Plug at 402,100,0: 0/800000 FE (comparator 0, network 88, limit 800000 FE/t, priority 0, t=2672)
  source from far: Flux Storage at 401,100,0: 12640000/16000000 FE (comparator 12, network 88, limit 120000 FE/t, priority -1000000, t=2706) -> Flux Storage at 401,100,0: 3760000/16000000 FE (comparator 4, network 88, limit 120000 FE/t, priority -1000000, t=2780)
  receiver from far: Flux Storage at 405,100,0: 4200000/16000000 FE (comparator 4, network 89, limit 120000 FE/t, priority -1000000, t=2713) -> Flux Storage at 405,100,0: 13080000/16000000 FE (comparator 12, network 89, limit 120000 FE/t, priority -1000000, t=2787)
  far transfer: source -8880000 FE in 74 ticks; receiver +8880000 FE in 74 ticks
  off-rig plug from far: No Flux Networks device there.
CHUNKLOADING: with enableChunkLoading=true reloaded, a joined plug 400 blocks away still read its exact device line (network 88, parsed) from the arena and its rig kept transferring at the herculean 120000 FE/t over both far windows, while the unlinked off-rig plug in another far chunk read exactly 'No Flux Networks device there.' (its chunk unloaded)
  joined plug after the false reload: No Flux Networks device there.
CHUNKLOADING-RELEASE: with enableChunkLoading=false reloaded mid-run, the held plug's ticket released at the next level pass and its whole chunk unloaded (plug and source both read exactly 'No Flux Networks device there.' parsed, from far)
  joined plug from far again: Flux Plug at 402,100,0: 0/800000 FE (comparator 0, network 88, limit 800000 FE/t, priority 0, t=3266)
  off-rig plug from far again: No Flux Networks device there.
CHUNKLOADING-RESTORED: restoring enableChunkLoading=true mid-run re-held the joined plug's chunk (exact device line, network 88, from far again) while the unlinked off-rig chunk stayed unloaded exact
```

CH1 joins the point from the arena (~400 blocks away) and measures
both windows at exactly 120,000 FE/t (8,880,000 FE in 74 ticks on both
sides, parsed `t=`), with no player in render range of the rig chunk;
the unlinked off-rig plug in its own far chunk reads the exact
no-device line in the same run. CH2 reloads `enableChunkLoading =
false` mid-run: the held device keeps ticking its chunk until the next
pass releases the ticket, then plug and source both read exact
no-device from far. CH3 restores `true`: the re-held plug reads its
exact line from far again. FR1/FR2, IB1/IB2, EC0-EC2, BL1/BL2,
WP1-WP3, WC1/WC2, WS1-WS3, CB1-CB2, BK1-BK4, the recipetypes legs and
the transfer legs are green in the same run. The SELFTEST leg flips
at the slice-2 stone-base assertion (script order), as in slices
3-11; CH1, CH2 and CH3 each carry their own inverted-loaded-read
expectation behind it.

### Coverage (the `[general]` family, per part)

| Family | State | Where |
|---|---|---|
| `enableChunkLoading` key (default true, parse/unreadable rules, default text) | **unit-tested** | `enable_chunk_loading_defaults_on` (92 tests) |
| joined plug holds its chunk out of render range, still transferring | **tested** | CH1: exact far device line (network 88 parsed) + exactly 120000 FE/t over both far windows |
| unlinked off-rig chunk unloads (differential, same run) | **tested** | CH1/CH3: off-rig plug reads exactly `No Flux Networks device there.` from far |
| mid-run `false` releases the held chunk | **tested** | CH2: plug and source both exact no-device reads after the reload |
| restore `true` re-holds | **tested** | CH3: exact far device line again |
| point / controller hold their chunks | **unit-tested path** | `keeps_chunk_loaded` + the plan test; the CH rig's point stands in the plug's chunk, so its own ticket is not isolated in game |
| storage never holds (`!isStorage()`) | **unit-tested** | `a_joined_non_storage_device_holds_its_chunk_only_while_loading_is_on`; the rig storages share the plug's chunk in game, so no storage-only chunk is observed unloaded |
| ticket validation on world load | **same code path, not isolated** | `validate_tickets` implements upstream's shape; WP1-WP3 relaunch legs run over saved worlds with it live, but no leg breaks a device, saves, and reloads to watch a stale ticket drop |
| unload-on-remove (broken device's ticket) | **same mechanism, not isolated in game** | the level pass releases a position that stops qualifying; BK legs break devices near the player (chunk loaded anyway), so the release itself is not observed there |
| declared block buffers (`block_energy` capacity/max_insert/max_extract) | `blocked(DefaultCapabilitiesRegistrar::block_energy)` | slice-11 row, unchanged |
| storage item buffers (`ITEM_ENERGY` registration), crafting payload clamp | `blocked(item-energy registration)` | slice-11 row, unchanged |
| other `FluxConfig` keys (`[networks]`, super-admin, OneProbe, …) | **not ported** | deviation 4 below; the next slice gates on the `[networks]` section |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **Joining is the keep-loaded trigger; upstream asks for a per-device
   GUI toggle on top.** Upstream holds a chunk only when the device's
   persisted `forced_loading` flag is set from the configurator
   (`TileFluxDevice.java:357-363`); a freshly joined device holds
   nothing until toggled. This port has no GUI (slice 1 deviation 2),
   so the brief's joined-plug minimum stands in: every joined plug,
   point or controller holds its chunk while the key is on, and there
   is no per-device opt-out. The global key gates both shapes
   identically, and storages are excluded in both.
2. **Release lands one pass after the cause.** Upstream's
   `setRemoved()` releases synchronously; here a broken, unlinked or
   config-released device's ticket is dropped at the next
   `level_tick_post` pass that sees its level (the device stops
   queuing, so the plan drops it), and `validate_tickets` cleans
   anything a saved world carries past a restart. One tick of latency,
   no observable energy difference.
3. **Natural spawning is forced**, as at both upstream call sites
   (`forceChunk(..., true)`): while held, the chunk joins the pin's
   spawning area exactly as a NeoForge-forced chunk does upstream.
4. **The live table now reads both `[general]` keys.** Slice 11's
   deviation 1 is superseded in part: `[general]`, `[blacklist]` and
   `[energy]` are read; the remaining keys (`[networks]`
   `maximumPerPlayer`/super-admin, the Common/Client OneProbe keys)
   stay hard-coded or unported.
5. **The static starts chunkloading-on** (the upstream default), so no
   tick before `config_loading` can read the wrong gate; only the
   blacklist lists still start empty until the load (slice 9
   deviation 5 carried). Reload proof is behavioural as in slices
   10-11: CH1->CH2->CH3 flips the far reads both ways after the
   harness waits out the one-second poll.

### Changelog for 0.2.13

> Chunk loading lands: with general enableChunkLoading (default true)
> in config/fluxnetworks-server.toml, a joined plug, point or
> controller holds its chunk loaded through this mod's own ticket
> controller (storages never hold one, as upstream), so a far rig
> keeps working with no player in range, and turning the key off
> mid-run releases every held chunk. Proven in game: a joined plug 400
> blocks away read its exact device line from the arena and its rig
> carried exactly 120000 FE/t over both far windows while an unlinked
> off-rig chunk unloaded (exact no-device read), a mid-run false
> reload released the held chunk (plug and source exact no-device),
> and restoring true re-held it. Package 184907 B, sha256
> 9fac56146871e06e68b25e327e9df92c992aa68d82f1388816601c030f86d773,
> check and fits (pin) exit 0, verify-sdk-package 1/1, 92 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices, rust-review

Package: `fluxnetworks.hmod`, **184,907 B**, sha256
`9fac56146871e06e68b25e327e9df92c992aa68d82f1388816601c030f86d773`.

## Slice 13 — the `[networks]` limits: `maximumPerPlayer` caps joins, super admins bypass (0.2.14)

**Pin:** Horizon `11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2".
**Version 0.2.14.** Class `content`, tier `machines`, licence MIT rank 0, unchanged.
No publishing in this slice (0.2.13 was just published, PR #2114; the
orchestrator appends any bump onto the retained PR).

### Gate first (upstream `[networks]` semantics + pin surfaces, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/networkssection/gate.md` (and
`slot-status-start.log`: no flux job, no orphan lease). Upstream
(`SonarSonic/Flux-Networks` 1.21 @ `ea8b6e0`, shallow clone read this
slice, deleted after the gate): `[networks]` is pushed first
(`FluxConfig.java:186-207`) — `maximumPerPlayer`
`defineInRange(..., 5, -1, Integer.MAX_VALUE)` (`:192`, comment: "Maximum
networks each player can have. Super admin can bypass this limit. -1 =
no limit"; 0 lets only super admins create), `enableSuperAdmin`
`define(..., true)` (`:197`), `superAdminRequiredPermission`
`defineInRange(..., 1, 0, 3)` (`:206` — an integer permission level,
not a node); `Server.load()` copies all three to statics
(`:266-267,271`). The cap itself is creation-time
(`FluxNetworkData.createNetwork`, `FluxNetworkData.java:110-138`):
`max == -1` unlimited; super admins bypass (`:113`); `max <= 0`
refuses flatly (`:114-116`); otherwise networks **owned** by the
creator are counted and creation is refused at the cap
(`:119-123`, null → `RESPONSE_NO_SPACE`, `Messages.java:347-351`).
Joining another player's network never counts. Super admin is a
**persisted per-player flag** (`FluxPlayerData.java:19,62-67`): with
`enableSuperAdmin` on, `isPlayerSuperAdmin` reads the flag; with it
off, nobody is one; the flag is set only via activation, gated by
`canActivateSuperAdmin` = key on + `hasPermissions(requiredLevel)`
(`:58-60`). Pin per part at 11cd443 (full table in the gate): config
keys + mid-run reload ride the slices 9-12 `register_configs` /
`config_loading` / `config_reloading` route (**gated**); the acting
player is reachable (`Players::acting_player`, the slice-6 wireless
arm) and `PlayerRef::permission_level -> Option<u8>`
(`handle:PlayerRef::permission_level`, surface handles[1447]) reads
the level (**gated**); a network creation/owner surface does not
exist at the pin (surface search: only host traits, entity-owner
handles, `TicketOwner`) — **`blocked(no network creation/owner
surface at pin 11cd443)`**, so the cap adapts to this port's join
command (deviation 1); the persisted super-admin flag/activation
toggle has no port surface either (no configurator GUI) —
**`blocked(super-admin activation/persisted-flag surface)`**, with
the level-derived stand-in below (deviation 2). Declared-buffer
`blocked(...)` rows from slice 11 stand unchanged and were not retried.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `NetworksConfig` (`maximum_per_player` default 5 range `-1..MAX`, `enable_super_admin` default true, `super_admin_required_permission` default 1 range `0..=3`), parsed/formatted as the `[networks]` section at the top of the one registered file (unreadable keeps default); `may_join_network` (the `FluxNetworkData.java:112-124` rule), `is_super_admin` (key + permission level), `network_refusal_line` — 5 tests |
| `src/lib.rs` | the join arm of `/fluxnetworks network` consults the live snapshot before writing: a new network id for the acting player is refused with `network_refusal_line` once their joined set reaches the cap (device unchanged), super admins bypass, `-1`/no-acting-player keep today's behaviour; successful joins are noted in the per-player `JOINED_NETWORKS` table (FIFO-bounded like wireless, cleared at `world_lifecycle`) — 1 glue test |
| `tools/e2e.sh` | seeded config and `rewrite_server_config` gain the `[networks]` keys (defaults `maximumPerPlayer=-1`, so FR/EC/CH legs are unaffected); NS1-NS4 phases right after the arena, before every other join (the joined set is session history): cap 1 with super admin off → 901 joins exact, 902 refused exact with the device still reading 901 parsed; super admin on at required 1 → 903 joins despite the cap; `-1` restored → 902 joins |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.13 -> **0.2.14** (description names the cap) |

### TDD and ladder

Runtime red first: the new rules failed to compile (25 errors,
`red-test.log`, TEST_EXIT:101, forwarded), then green. Final bytes:
**98 passed** (was 92), clippy `-D warnings` clean (forwarded,
`final-test-clippy2.log`, TEST_CLIPPY_EXIT:0; the first clippy attempt
passed `--locked`, which the remote sync refuses for want of a lockfile
— `clippy-locked.log` keeps that failure, CLIPPY_LOCKED_EXIT:101, the
rerun without it is clean). Fmt: the forwarded `cargo fmt --check`
failed (`fmt-check-forwarded.log`, FMT_EXIT:1), so `cargo fmt` ran as
one direct local run (slices 5-12 precedent, `fmt-direct.log`), then
the forwarded `--check` passed (FMT_EXIT:0, `fmt-recheck.log`); after
the CB1 fix below, test+clippy re-ran forwarded on the final bytes
(`final-test-clippy2.log`) and the forwarded fmt check passed again
(`fmt-recheck2.log`). Package built twice byte-identical in one local
lease and delivered to the port root: **188,574 B**, sha256
`65bfdad007629c89f00b0c4713603ac997832fb2e2a1cdccf15cdfa841251271`, 135
entries, no packed `Cargo.lock` (`sdk-build2b.log`, BUILD2_EXIT:0 +
CMP_OK). `check` exit 0 (forwarded) and `fits` against the pin build
exit 0 (`11cd443 made for`, `check-fits-forwarded2.log`), both with
`HORIZON_SDK_BASE` exported to the 11cd443 channel. Carry `--check`
shows only the 7 known loot DIFFs (`carry-check.log`, CARRY_EXIT:0).
Routing per step: `BUILD_LOCAL` unset forwarded first for
test/clippy/fmt-check/check/fits; the two package builds local because
a forwarded build lands in the remote `target/` and does not pull the
`.hmod` back (measured slice 4); `cargo fmt` itself direct local only
after the forwarded FMT_EXIT:1 (above); launcher build and e2e legs
local on the launcher export (`~/.cache/horizon-e2e`,
native-11cd443-f4db4db6624b).

### Harness/product iteration (recorded, not hidden)

The first main-leg attempt (`sdk-build2.log` package, 188,572 B
`7d9512c0…e42bb`) passed NS1-NS4 in game, then failed CB1: joining the
fresh controller at (18,100,22) to network 4242 never wrote — the
readout stayed `network none` through all ten retries. Root cause was
in this slice's new pre-check: `device_at` covers only the five
energy devices, controllers are `controller_at`, and the combined
read is `member_at`; `set_device_int` always accepted controllers,
so the pre-check refused them with `No Flux Networks device there.`
before the write. The pre-check now uses `member_at`; the package,
launcher build and e2e were all redone on the fixed bytes above.

### In-game proof (launcher-built game, native-11cd443-f4db4db6624b)

Evidence `ports/_shared/evidence/fluxnetworks/networkssection/`
(copies in `ports/_shared/evidence/fluxnetworks-e2e/e2e-networkssection-*.log`):
main leg **PASS + EXIT:0**, unmodded control **FAIL + EXIT:1**
(`expected fluxnetworks:flux_plug at 23,100,18, got 'minecraft:air'`
— the NS1 placement itself proves the package), `SELFTEST=1`
**FAIL + EXIT:1** at the NS1 inverted expectation
(`SELFTEST inverted-networkscap-first`; the NS2 inverted refused
read sits behind it). Verbatim NS lines:

```
  plug A after the first join: Flux Plug at 23,100,18: 0/800000 FE (comparator 0, network 901, limit 800000 FE/t, priority 0, t=...)
NETWORKS-CAP: with maximumPerPlayer=1 reloaded mid-run (enableSuperAdmin=false), the first join read network 901 exact (parsed) and the second distinct join was refused with the exact reply 'Network 902 refused: maximumPerPlayer 1 reached.' while plug A still read network 901 parsed
NETWORKS-SUPERADMIN: with enableSuperAdmin=true reloaded (maximumPerPlayer=1, superAdminRequiredPermission=1), this player's join to network 903 read 903 exact (parsed) — the level-derived super-admin bypass
NETWORKS-UNLIMITED: restoring maximumPerPlayer=-1 mid-run let plug A join network 902, reading 902 exact (parsed)
```

NS1 reloads `maximumPerPlayer = 1` with `enableSuperAdmin = false`
mid-run (the pin's one-second poll): plug A joins 901 and parses
`network 901` exact. NS2 sends 902 to the same plug: the exact
refusal line arrives in chat and plug A still parses `network 901`.
NS3 turns the super-admin key on (cap still 1, required 1): plug B
joins 903 despite the cap — this player's level-derived bypass.
NS4 restores `-1`: plug A joins 902 and parses `network 902`. CH1-CH3,
EC0-EC2, FR1/FR2, IB1/IB2, BL1/BL2, WP1-WP3, WS1-WS3, WC1/WC2,
CB1-CB2, BK1-BK4, the recipetypes legs and the transfer legs are
green in the same run.

### Coverage (the `[networks]` family, per part)

| Family | State | Where |
|---|---|---|
| `maximumPerPlayer` key (default 5, `-1` unlimited, range clamp, unreadable keeps default) | **unit-tested** | `networks_defaults_match_upstream`, `networks_values_parse_and_clamp` (98 tests) |
| cap rule (distinct networks, at-cap refusal, `0` super-admin-only, re-join free) | **unit-tested** | `the_join_cap_counts_distinct_networks_and_super_admins_bypass` |
| first join under cap 1 reads 901 exact | **tested** | NS1: parsed `network 901` after a mid-run reload |
| second distinct join (902) refused, exact reply, device unchanged | **tested** | NS2: chat refused line exact; device still reads 901 parsed |
| `maximumPerPlayer = -1` restored mid-run lets 902 join | **tested** | NS4: parsed `network 902` |
| super-admin bypass (level-derived stand-in) | **tested** | NS3: with the key on at required 1, join to 903 reads 903 parsed under cap 1 |
| `enableSuperAdmin = false` → nobody bypasses | **tested** | NS1/NS2 run under the key off (the refusal itself is the proof) |
| network creation / owner records (`FluxNetworkData.createNetwork`) | `blocked(no network creation/owner surface at pin 11cd443)` | gate; the cap adapts to the join command instead (deviation 1) |
| super-admin activation + persisted flag (`FluxPlayerData.superAdmin`) | `blocked(super-admin activation/persisted-flag surface)` | gate; level-derived bypass stands in (deviation 2) |
| joined-count persistence across restart (upstream `SavedData`) | **not ported** | deviation 3: the set is session-lived, cleared at `world_lifecycle` |
| declared block buffers (`block_energy` capacity/max_insert/max_extract) | `blocked(DefaultCapabilitiesRegistrar::block_energy)` | slice-11 row, unchanged |
| storage item buffers (`ITEM_ENERGY` registration), crafting payload clamp | `blocked(item-energy registration)` | slice-11 row, unchanged |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **The cap counts joins, not creations; upstream counts owned
   networks.** Upstream's `createNetwork` refuses once the creator
   owns `maximumPerPlayer` networks; joining someone else's network
   is free and membership is a separate model. This port has no
   network records (slice 1 deviation 4) and no creation surface at
   the pin (`blocked(...)` row above), so the cap rides
   `/fluxnetworks network` — its only join/create surface — and
   counts the distinct ids the acting player has joined devices to
   this session. A player who only ever joins other people's
   networks is capped here and not upstream; a device placed with a
   preset `network_id` (setblock NBT) bypasses the count, as a
   GUI-created network bypasses nothing upstream. The default 5
   therefore binds only through the operator command in this port.
2. **Super admin is derived live from the permission level;
   upstream persists an activated flag.** `isPlayerSuperAdmin`
   upstream reads the player's persisted `superAdmin` attachment,
   set through an activation surface once
   `canActivateSuperAdmin` passes. This port has no GUI/command to
   activate with (`blocked(super-admin activation/persisted-flag
   surface)`), so the bypass is `enableSuperAdmin && level >=
   required` read live via `PlayerRef::permission_level`: an
   operator-level player bypasses without activating, and one who
   loses the level loses the bypass — upstream keeps the flag until
   it is unset. The `enableSuperAdmin = false` half is exact in
   both shapes (nobody bypasses, NS1/NS2).
3. **The joined set is session-lived.** Upstream's owned-network
   count persists in world `SavedData`; here the set is in-memory,
   cleared at `world_lifecycle` (the limiter's lifetime), so a
   restart resets every player's count and a cap lifted mid-session
   counts joins made while it was lifted too. Unlinking a device
   (`network -1`) does not forget its network from the set — the
   command cannot see a player's other devices.
4. **Console joins are uncapped.** The cap needs an acting player;
   a console `/fluxnetworks network` has none and keeps the
   pre-slice behaviour (no tracking, no refusal). Upstream creation
   always comes from a player packet.
5. **The live table now reads four sections.** Slice 12's deviation
   4 is superseded in part: `[networks]`, `[general]`,
   `[blacklist]` and `[energy]` are read; the remaining
   `FluxConfig` keys (the Common/Client OneProbe sections) stay
   unported. The static starts at the upstream `[networks]`
   defaults (cap 5, super admin on, required 1), so no tick before
   `config_loading` reads a wrong gate; the e2e seeds
   `maximumPerPlayer = -1` in its harness configs so only the NS
   phases exercise the cap.

### Changelog for 0.2.14

> The [networks] limits land: maximumPerPlayer (default 5, -1 for no
> limit) in config/fluxnetworks-server.toml caps how many distinct
> networks a player may join through /fluxnetworks network, read at
> load and reloaded on a file change, and a super admin (the key on
> plus permission level at or above superAdminRequiredPermission,
> default 1) bypasses it. Proven in game: with maximumPerPlayer=1
> reloaded mid-run and super admin off, a first join read network 901
> exact and a second distinct join was refused with the exact reply
> while the device still read 901 parsed; with super admin on at
> required 1 a third network joined despite the cap; and restoring -1
> mid-run let the refused network join. Package 188574 B, sha256
> 65bfdad007629c89f00b0c4713603ac997832fb2e2a1cdccf15cdfa841251271,
> check and fits (pin) exit 0, verify-sdk-package 1/1, 98 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices, rust-review

Package: `fluxnetworks.hmod`, **188,574 B**, sha256
`65bfdad007629c89f00b0c4713603ac997832fb2e2a1cdccf15cdfa841251271`.

## Slice 14 — super-admin activation + per-player persistence: the flag is persisted, the level only gates turning it on (0.2.15)

**Pin:** Horizon `11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2".
**Version 0.2.15.** Class `content`, tier `machines`, licence MIT rank 0, unchanged.
No publishing in this slice (the orchestrator appends any bump via the
publisher onto the retained MR).

### Gate first (upstream activation semantics + pin surfaces, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/superadminpersist/gate.md`
(and `slot-status-start.log`: no flux job, no orphan lease). Upstream
(`SonarSonic/Flux-Networks` 1.21 @ `ea8b6e0`, shallow clone read this
slice, deleted after the gate): the flag is a persisted per-player
boolean (`FluxPlayerData.java:19`, NBT `super_admin`,
`FluxConstants.java:141`); `canActivateSuperAdmin` (`:58-60`) is the
key on plus `hasPermissions(requiredLevel)`; `isPlayerSuperAdmin`
(`:62-67`) reads the flag alone while the key is on — the level only
gates activation, never bypasses live. `/fluxnetworks superadmin
<targets> <enable>` (`FluxCommands.java:22-35,47-53`): branch gate
level 1; for others `(flag || enableSuperAdmin) && source.hasPermission(3)`,
for self `flag || canActivateSuperAdmin`; on change the target gets
`gui.fluxnetworks.superadmin.on/off`; the configurator GUI packet is
the same self rule (`Messages.java:274-281`). Pin per part at 11cd443
(full table in the gate): self activation rides this port's own
command registry (level-0 self-service usage beside `wireless`,
**gated**); set-others rides `Command::op(usage, 3)` plus an online
player-name lookup and a level read, console source as level 4
(**gated**, name-only deviation below); the persisted flag and the
joined set ride the slice-8 wireless store route as a second file
(`players.tsv` via `world_data_files()` + `ConfigPath`, **gated**);
`canActivate` reads `PlayerRef::permission_level` (gated slice 13);
the configurator GUI toggle has no surface here
(`blocked(no configurator GUI surface)`, not needed — the command is
upstream's own surface); network creation/owner records stay
`blocked(no network creation/owner surface at pin 11cd443)` and the
slice-11 declared-buffer rows stand, neither retried.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `PlayerRecord` (`super_admin`, `joined`) with `note_joined`; `format_player_store`/`parse_player_store` (`# fluxnetworks players v1` header, one `<32-hex-uuid>, <0|1>, <joined csv|->` line per player, malformed lines skipped); `can_activate_super_admin` (key + level), `is_player_super_admin(key, flag)` replacing slice 13's level derivation, `may_set_super_admin` (`FluxCommands.java:47-50`), `SUPERADMIN_ON_LINE`/`SUPERADMIN_OFF_LINE` — 7 new tests (105 total, was 98) |
| `src/lib.rs` | `PLAYER_STORE` (FIFO cap 256, the wireless shape) over `players.tsv`: loaded at `server_started`, saved on every join-growth and flag change, at `server_stopping` and `WorldCloseFinal`, cleared on final/failed close and failed open; two new usages (seven total): level-0 `superadmin <enable:word>` (self) and level-3 `superadmin <target:word> <enable:word>` (others by exact online name); the join arm now reads the persisted flag and persists a grown joined set at once; the slice-13 session-lived `JOINED_NETWORKS` table is gone — 1 glue test (the flag setter reports only changes) |
| `tools/e2e.sh` | NS3 expectation flips (below); SA1-SA5 phases after NS4: required 3 + cap 1 refused before activation (exact reply, plug still reads 902), activation answered exact, bypass join to 904 with the store file parsed (`super_admin=1`, joined `901,902,904`), world relaunch with no command re-issued (905 joins, store holds flag + `904,905`), deactivation answered exact and the refusal for 906 returns with `super_admin=0` in the store |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.14 -> **0.2.15** (description names the persisted flag and the persisted joined set) |

### TDD and ladder

Runtime+glue red first: the new player-store and activation rules
failed to compile (33 errors, `red-test.log`, slot exit 101,
forwarded), then green. First green attempt: **105 passed** (was 98),
clippy `--locked -D warnings` clean, but the forwarded
`cargo fmt --check` failed (`test-fmt-clippy1.log`, FMT_EXIT:1), so
`cargo fmt` ran as one direct local run (slices 5-13 precedent,
`fmt-direct.log`), then the forwarded check passed
(`final-test-clippy.log`, TEST_EXIT:0 FMT_EXIT:0 CLIPPY_LOCKED_EXIT:0).
Package built twice byte-identical and delivered to the port root:
**193,422 B**, sha256
`35faaf79b2343639d9475b6c78d4969c2306fcb71caa141c1799d5d71e1d7140`,
135 entries, no packed `Cargo.lock` (`sdk-build2b.log`, BUILD2_EXIT:0
+ CMP_OK). `check` exit 0 (forwarded) and `fits` against the pin build
exit 0 (`11cd443 made for`, `check-fits-forwarded.log`), both with
`HORIZON_SDK_BASE` exported to the 11cd443 channel. Carry `--check`
shows only the 7 known loot DIFFs (`carry-check.log`). Routing per
step: `BUILD_LOCAL` unset forwarded first for test/clippy/fmt-check/
check/fits; the package builds local (`BUILD_LOCAL=1`, slice 4/13
reason: a forwarded build lands in the remote `target/` and does not
pull the `.hmod` back); `cargo fmt` itself direct local only after
the forwarded FMT_EXIT:1; launcher build and e2e legs local on the
launcher export (`~/.cache/horizon-e2e`, native-11cd443-6b6ad2a8cbe7).
Finish-only adoption: this slice was completed by a respawn after a
provider outage; the respawn re-ran forwarded test/fmt/clippy-locked
(`final-test-clippy-fresh.log`, 105 passed, all exit 0), carry
(`carry-check-fresh.log`, identical to the predecessor's), the x2
package build (byte-identical, same sha256, `sdk-build-fresh.log`),
forwarded check/fits (`check-fits-fresh.log`) and verify-sdk-package
(`verify-fresh.log`, 1/1; its tests line reads the older
`sdk-test.log`, the 105 count is the final-test-clippy logs), and
adopted the gate, red, launcher and e2e logs unchanged (source and
package bytes identical, re-measured).

### In-game proof (launcher-built game, native-11cd443-6b6ad2a8cbe7)

Evidence `ports/_shared/evidence/fluxnetworks/superadminpersist/`
(copies in `ports/_shared/evidence/fluxnetworks-e2e/e2e-superadminpersist-*.log`,
byte-identical): main leg **PASS + EXIT:0**, unmodded control
**FAIL + EXIT:1** (`expected fluxnetworks:flux_plug at 23,100,18, got
'minecraft:air'`), `SELFTEST=1` **FAIL + EXIT:1** at the NS1 inverted
expectation (`SELFTEST inverted-networkscap-first`; the inverted
refused read sits behind it). Verbatim SA lines:

```
SUPERADMIN-REFUSED: with superAdminRequiredPermission=3 and maximumPerPlayer=1 reloaded mid-run (enableSuperAdmin=true, flag unset), the join to network 904 was refused with the exact reply 'Network 904 refused: maximumPerPlayer 1 reached.' while plug A still read network 902 parsed
SUPERADMIN-ACTIVATED: the activation command answered exactly 'You are now a network super admin' (parsed chat line)
SUPERADMIN-BYPASS: after activation the join to network 904 read 904 exact (parsed) despite maximumPerPlayer=1, and the persisted player store holds super_admin=1 with 904 in the joined set (file parsed)
SUPERADMIN-RELAUNCHED: after relaunching the same world with no superadmin command re-issued, the join to network 905 read 905 exact (parsed) despite maximumPerPlayer=1 (the persisted flag still bypasses), and the store still holds super_admin=1 with 904 and 905 joined (file parsed)
SUPERADMIN-DEACTIVATED: deactivation answered exactly 'You are no longer a network super admin' (parsed), the join to network 906 was refused with the exact reply while plug A still read network 905 parsed (the persisted joined count binds again), and the store holds super_admin=0 with 905 joined (file parsed)
```

NS1-NS4 are green in the same run with the NS3 expectation corrected
to upstream: key on at required 1 with the flag unset, the join to
903 is now refused exact (`NETWORKS-SUPERADMIN-OFF`, plug B still
reads none). CH/EC/FR/WP/WS/WC/CB/BK legs, the recipetypes legs and
the transfer legs are green in the same run.

### Coverage (activation + persistence, per part)

| Family | State | Where |
|---|---|---|
| `canActivateSuperAdmin` (key on + level >= required; unreadable level never) | **unit-tested** | `activation_needs_the_key_and_the_permission_level` |
| bypass reads the persisted flag, not the level | **unit-tested** | `the_persisted_flag_is_the_bypass_not_the_level` |
| who may set the flag (self rights, level-3+ source for others, key-off clearing) | **unit-tested** | `only_activation_rights_or_a_level_three_source_may_set_the_flag` |
| on/off replies are the upstream lang lines | **unit-tested** | `the_activation_replies_are_upstream_lang_lines` |
| flag setter reports only changes | **unit-tested** | `the_flag_setter_reports_only_changes` |
| player store round-trips flag + joined set; malformed lines skipped | **unit-tested** | `the_player_store_round_trips_flag_and_joined_networks`, `the_player_store_skips_malformed_lines` |
| refused before activation at required 3 + cap 1 (exact reply, device unchanged) | **tested** | SA1 |
| activation reply exact (parsed chat line) | **tested** | SA2 |
| further join bypasses under the cap; store holds `super_admin=1` + joined set (file parsed) | **tested** | SA3 |
| flag + joined set survive a world relaunch, no command re-issued | **tested** | SA4 |
| deactivation restores the refusal; store holds `super_admin=0` | **tested** | SA5 |
| NS3 corrected: key on, flag unset → still refused | **tested** | NS3 (`NETWORKS-SUPERADMIN-OFF`) |
| set-others by a level-3+ source (in game) | **not tested in game** | unit-tested (`may_set_super_admin`); the e2e drives the self branch only — next slice |
| activation refusal reply / unchanged-flag reply wording | **not upstream** | port lines (deviation 3); the rule itself is unit-tested |
| configurator GUI toggle (`Messages.java:274` packet route) | `blocked(no configurator GUI surface)` | gate; the command carries the same self rule |
| network creation / owner records (`FluxNetworkData.createNetwork`) | **superseded by slice 18**: owned-creation records `(id, owner)` persisted in `networks.tsv`, cap counts owned creations; upstream GUI-packet fields (name/colour/security/password/members) remain `blocked(no configurator GUI surface)` | slice 18 NC1/NC2 hosted |
| declared block buffers (`block_energy` capacity/max_insert/max_extract) | `blocked(DefaultCapabilitiesRegistrar::block_energy)` | slice-11 row, unchanged |
| storage item buffers (`ITEM_ENERGY` registration), crafting payload clamp | `blocked(item-energy registration)` | slice-11 row, unchanged |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **Semantics corrected vs slice 13.** Slice 13's NS3 proved the
   level-derived bypass (key on at required 1 joined 903 with no
   activation). Upstream never does that: activation is what sets
   the flag, and the level only gates activation
   (`FluxPlayerData.java:58-67`). This slice replaces the derivation,
   so an operator who never activates no longer bypasses, and NS3's
   expectation flips to the refusal. Slice 13 deviation 2 is
   superseded; `enableSuperAdmin = false` still makes nobody a super
   admin in both shapes.
2. **Set-others names an online player; upstream takes a profile.**
   The pin has no GameProfile argument type, so the others form
   finds the target by exact name among online players
   (`PlayerRef::name()`), registers behind the dispatcher at level 3
   (the stricter half of upstream's level-1 branch + level-3 body
   gate), and reads a console source as level 4 (vanilla console
   `hasPermission` is always true). An offline target cannot be set
   here; upstream can name one.
3. **Two replies are port lines, not upstream lang.** When
   `may_set_super_admin` refuses, the handler answers
   `Super admin status refused: permission level <shown> does not
   meet superAdminRequiredPermission <required>.`, and an unchanged
   flag answers `You are already a network super admin.` /
   `You are not a network super admin.` Upstream sends no message
   on an unchanged set (`FluxCommands.java:47-50`); the on/off
   change replies are the exact lang lines. The refusal *rule* is
   unit-tested and e2e-proven only through its join-side effect
   (SA1), never through these wordings.
4. **The joined set persists; the count still counts joins, not
   creations.** Slice 13 deviation 3 is superseded: the set rides
   `players.tsv` and survives relaunch (SA4). But the cap still
   adapts to the join command because network creation/owner
   records remain `blocked(no network creation/owner surface at pin
   11cd443)`; unlinking a device does not forget its network,
   console joins stay uncapped (no acting player), and a preset
   `network_id` bypasses the count — slice 13 deviations 1 and 4
   stand as written there.
5. **The player store is FIFO-bounded at 256 players**, the wireless
   store's shape: past the cap the oldest record is evicted and
   that player rejoins as never-configured (flag unset, nothing
   joined). Upstream's attachment has no cap.

### Changelog for 0.2.15

> Super admin is now the persisted per-player flag upstream keeps:
> /fluxnetworks superadmin turns it on and off (the exact upstream
> replies), the level only gates activation, and the flag plus each
> player's joined networks persist in the world save, so the
> maximumPerPlayer bypass survives a relaunch. Proven in game: at
> superAdminRequiredPermission 3 with maximumPerPlayer 1 the join
> was refused before activation, activation answered exact, a
> further join bypassed with the store holding the flag and the
> joined set, the bypass held after relaunch with no command
> re-issued, and deactivation restored the refusal. Package 193422 B,
> sha256 35faaf79b2343639d9475b6c78d4969c2306fcb71caa141c1799d5d71e1d7140,
> check and fits (pin) exit 0, verify-sdk-package 1/1, 105 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices, rust-review

Package: `fluxnetworks.hmod`, **193,422 B**, sha256
`35faaf79b2343639d9475b6c78d4969c2306fcb71caa141c1799d5d71e1d7140`.

## Slice 15 — set-others superadmin branch proven in game: LAN guest target, host and console sources (evidence-only, still 0.2.15)

**Pin:** Horizon `11cd4438f756aa5ed1fb90802dfde0cf7a9e38be` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2".
**Version unchanged: 0.2.15** (193,422 B, sha256
`35faaf79b2343639d9475b6c78d4969c2306fcb71caa141c1799d5d71e1d7140`).
Class `content`, tier `machines`, licence MIT rank 0, unchanged.
No publishing in this slice (0.2.15 was just published, PR #2134; and
there is no behaviour change to publish — see below).

### Gate first (measured pre-play, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/setothers/gate.md`,
`probe.sh`, `probe2.log` (probe.log was the first run; its host-name
parse returned `?`, so probe2 with the name parsed from
`lan status .host` supersedes it for the sub-level leg); slot status
at start in `slot-status-start.log` (no fluxnetworks job, no orphan
lease/shell). Set-others semantics re-cited from the slice-14 gate:
upstream body gate for others is `(flag || enableSuperAdmin) &&
source.hasPermission(3)` (`FluxCommands.java:47-50`), branch gate
level 1 (`:25`), on-change lang lines `gui.fluxnetworks.superadmin.
on/off`; this port registers the others usage behind the dispatcher
at level 3 (`Command::op(..., 3)`, `src/lib.rs:1664-1667`), finds
the target by exact name among online players, reads a console
source as level 4 (`src/lib.rs:2017-2025`), and persists the flag in
`players.tsv` (slice-8 route). Harness drive surfaces measured by
the probe before any e2e edit: a second player **is** drivable
(`lan open 0 commands` → headless guest client joins as `Guest` at
level 2, its op-2 join and `/help`/`/list` answering in its own
chat); the integrated host is a level-3+ source (slice 14 already
proved host level >= 3 through SA2 at required 3); the console
source reaches `run_mod_command` (`ctl command` replied
`{"chat":["You are no longer a network super admin"],"ok":true}`);
the sub-level-3 refusal is the dispatcher pointer line ending
`Incorrect argument for command` with the store sha256 unchanged.
Verdict: drivable on all routes, so this slice is evidence-only —
the slice-14 implementation already covers the branch unit-tested,
no code changed, and 0.2.16 (grepped unused in the port proper)
was not bumped.

### What changed

| File | Change |
|---|---|
| `tools/e2e.sh` | SO1–SO7 legs after SA5 (before the `-1` config restore, cap 1 / key on / required 3 still loaded): LAN guest join at level 2, guest first join 907 (store uuid line captured, flag 0), unactivated 908 refusal exact in guest chat, sub-level-3 guest set-others attempt refused by the dispatcher with the store sha256 byte-identical, host set-others on (exact reply, guest uuid line `super_admin=1` parsed by uuid), guest bypass join 908 (plug B reads 908, joined set holds 908), console set-others off (exact reply parsed from the ctl reply), guest 909 refusal exact again; PASS line extended |
| `fluxnetworks.hmod` | rebuilt twice byte-identical — same bytes as the published 0.2.15 (sha256 above), delivered in the port root |

No source file changed (`src/lib.rs`/`src/runtime.rs` hashes below;
the launcher export built 2026-12-14 10:07 from the same source
stands, slice-14 adoption pattern).

### TDD and ladder

No code change, so no red/green cycle: the red-first leg is the
harness itself (SO1 first run is the probe; the e2e legs are the
fail-capable assertions). Routing per step (`BUILD_LOCAL` unset
forwarded first): `cargo test --offline` forwarded
(`final-test-clippy2.log`: **105 passed**, was 105; the first
forwarded attempt with `--locked` failed TEST/CLIPPY exit 101
because the synced remote copy carries no `Cargo.lock` —
`final-test-clippy.log` — and the retry generated it with the test
step, after which clippy `--locked` was clean, FMT_EXIT:0 both
attempts); carry `--check` forwarded exit 0 with only the 7 known
loot DIFFs (`carry-check.log`). Package builds local
(`BUILD_LOCAL=1`, slices 12–14 routing: a forwarded build does not
pull the `.hmod` back): two builds byte-identical and identical to
the published 0.2.15 (`sdk-build.log`, BUILD1/BUILD2 exit 0 +
CMP_OK, root file = fresh target file by `cmp`). `check` and `fits`
forwarded with `HORIZON_SDK_BASE` at the 11cd443 channel
(`check-fits.log`, CHECK_EXIT:0 FITS_EXIT:0, `11cd443 made for`).
`verify-sdk-package` 1/1 exit 0 (`verify.log`; its tests line still
reads the older `sdk-test.log` — the 105 count is
`final-test-clippy2.log`). Launcher build adopted unchanged (same
source bytes, export of 2026-12-14 10:07). E2e legs local on that
export, as slices 12–14.

### In-game proof (launcher-built game, native-11cd443 export)

Evidence `ports/_shared/evidence/fluxnetworks/setothers/`
(copies in `ports/_shared/evidence/fluxnetworks-e2e/e2e-setothers-*.log`,
byte-identical): main leg **PASS + EXIT:0** with SO1–SO7 below (and
SA1–SA5 + NS1–NS4 + CH/EC/FR/WP/WS/WC/CB/BK green in the same run);
control leg (unmodded game) **FAIL + EXIT:1**
(`expected fluxnetworks:flux_plug at 23,100,18, got 'minecraft:air'`);
`SELFTEST=1` **FAIL + EXIT:1** at the earliest inverted assertion
(NS1 `SELFTEST inverted-networkscap-first`, the slice-14 pattern —
the SO4 inverted store read sits behind it and asserts the same
store line). Verbatim SO lines:

```
SETOTHERS-GUEST-JOINED: the LAN guest joined at level 2 (its op-2 first join answered 'Network id set to 907.' in its own chat), plug A read network 907 parsed via the host, and the store holds the guest uuid line with super_admin=0 (file parsed)
SETOTHERS-UNACTIVATED-REFUSED: the guest's second join under maximumPerPlayer=1 was refused with the exact reply in its own chat while plug B still read network none parsed
SETOTHERS-SUBLEVEL-REFUSED: the level-2 guest's set-others attempt on the host was refused by the dispatcher ('Incorrect argument for command' in its chat, the level-3 usage unreachable), the player store sha256 was byte-identical before and after, and the guest's flag still parsed 0
SETOTHERS-SET: the host's set-others command answered exactly 'You are now a network super admin' (parsed) and the store holds super_admin=1 on the guest uuid's line (file parsed by uuid), the host line unchanged
SETOTHERS-BYPASS: after being set on, the guest's join to network 908 answered exact in its chat, plug B read 908 parsed via the host despite maximumPerPlayer=1, and the guest's store line holds super_admin=1 with 908 joined (file parsed)
SETOTHERS-CONSOLE-OFF: the console-source set-others answered exactly 'You are no longer a network super admin' (ctl reply parsed) and the guest's store line read super_admin=0 again (file parsed)
SETOTHERS-REFUSED-AGAIN: the guest's join to 909 after the console set-off was refused with the exact reply in its chat while plug B still read network 908 parsed
```

The guest's store line in the run: uuid
`404198aacc6430219fdf8766c0d0096c` (parsed from the line holding
joined 907, then tracked by uuid through 0 -> 1 -> 0); sub-level
attempt store sha256 `1fead342...93ef8c` identical before and after.

### Coverage (set-others, per part)

| Family | State | Where |
|---|---|---|
| guest (level 2) joins LAN world; op-2 first join exact, store line created flag 0 | **tested** | SO1 |
| unactivated target refused at cap 1 (exact reply, device unchanged) | **tested** | SO2 |
| sub-level-3 source set-others refused (dispatcher exact, store byte-unchanged, flags parsed unchanged) | **tested** | SO3 |
| level-3+ host source sets named online target on (exact reply, target uuid `super_admin=1` in store) | **tested** | SO4 |
| target bypasses cap after set-on (908 reads exact, joined set holds it) | **tested** | SO5 |
| console source (level 4) sets target off (exact reply parsed from ctl reply, store flag 0) | **tested** | SO6 |
| refusal returns after console set-off (909 exact, device unchanged) | **tested** | SO7 |
| on/off line routed to the **target** (upstream `FluxCommands.java:52-53`) | **not upstream** | port feeds back to the source (deviation 1) |
| set-others by an offline name / GameProfile argument | `blocked(no GameProfile argument at pin 11cd443)` | slice-14 deviation 2 stands |
| creation-owner / GUI / declared-buffer rows | unchanged | slice-14 rows stand, not retried |

### Deviations

1. **The on/off reply is fed back to the source, not the target.**
   Upstream sends `gui.fluxnetworks.superadmin.on/off` to the target
   player (`FluxCommands.java:52-53`); this port's `feedback()` is
   `host.commands().feedback`, which addresses the command source —
   measured in the probe (host chat held the exact line, guest chat
   did not) and asserted that way in SO4/SO6. For the self branch
   source and target are the same player, so SA2–SA5 are unaffected.
   Recorded here; routing the line to a named player needs a
   per-player message surface (next slice below), it is not faked.
2. **The sub-level-3 refusal is the dispatcher's, not the handler's.**
   Because the others usage registers at level 3, a level-2 source
   never reaches `may_set_super_admin`: the game answers with its
   `Incorrect argument for command` pointer line. The handler's
   `Super admin status refused: ...` port line stays reachable only
   for a source the dispatcher admits whose level still fails the
   body rule (unreadable level). SO3 asserts the dispatcher text
   exact plus the store byte-unchanged, which is the user-visible
   refusal at this pin.
3. **Evidence-only slice.** No behaviour changed against 0.2.15, so
   no bump and no publishing: the package built twice this slice is
   byte-identical to the published one. The `src/` hashes are
   `522bd6dc...` (lib.rs) and `aa35a0d3...` (runtime.rs), both
   unchanged since slice 14.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices, rust-review

Package: `fluxnetworks.hmod`, **193,422 B**, sha256
`35faaf79b2343639d9475b6c78d4969c2306fcb71caa141c1799d5d71e1d7140`
(unchanged 0.2.15; evidence-only slice, nothing to publish).

## Slice 16 — the superadmin change line goes to the target player; recut to pin 7ec3f5b (0.2.16)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2",
launcher 0.2.110. **Version 0.2.16** (0.2.16 verified unused on registry `main` via the
GitLab API at gate; no open fluxnetworks MR found). Class `content`, tier `machines`,
licence MIT rank 0, unchanged. No publishing in this slice (orchestrator appends).

### Gate first (measured pre-edit, before any change)

Evidence: `ports/_shared/evidence/fluxnetworks/nextslice16/gate.md` (tail `## Next slice`
quoted verbatim there). Licence exit 0, dispatch exit 0 (OURS on main — Update route),
precheck exit 3 (already-ported continuation). Manifest at gate named the retired pin
`11cd4438…` at version 0.2.15 (193,422 B, `35faaf79…7140`) — predates the campaign pin,
so this slice recuts first (see below). Queue at gate: 4/5 local slots running, 0 waiting,
no fluxnetworks orphan; compile steps forwarded first throughout.

Upstream (`FluxCommands.java:47-53`, shallow clone in `_shared/upstream/fluxnetworks`):
on a successful `setSuperAdmin(enable)` the line goes to the **target** player
(`player.sendSystemMessage(...)`), never to the source.

Pin surface at `7ec3f5b` — **implement**: `PlayerRef::tell(host, line)`
(`crates/horizon-mod-vocab/src/host/players.rs:914-918` backend `player_tell`;
generated `tell` at `mod_api_generated_host.rs:4928`; book example at
`crates/horizon-mod-api/src/lib.rs:26`). The target `PlayerRef` was already resolved
in both branches (acting player self-branch; named online player others-branch), so
no new lookup was needed. Verdict: implement, not
`blocked(no per-player message surface …)`.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `superadmin_change_line(changed, enable) -> Option<&'static str>` (on/off lang line only on an actual change, `FluxCommands.java:49-53` shape) + unit test `only_a_changed_flag_announces_the_new_value` (RED first: forwarded `cargo test` exit 101 `E0425`, `nextslice16/red-forwarded.log`; GREEN after) |
| `src/lib.rs` | superadmin handler captures the target `PlayerRef`; on change it calls `player.tell(host, Text::literal(line))` on the **target** (source `feedback` only as the no-handle fallback); unchanged sets keep the port's already-settled source lines (standing deviation, next slice below) |
| `horizon-mod.toml`, `Cargo.toml` | recut `[native] horizon` `11cd4438…` → `7ec3f5b46c…`, version 0.2.15 → **0.2.16**, description names the target announcement. `.horizon/sdk` restaged at 7ec3f5b via `repin-port.sh --apply --bump none` (the first pipeline `fits` failure was the stale 11cd443 SDK staging regenerating `uses.json` at the old pin — restaging, not a source incompatibility, fixed it; no `Block`/`Item` literal adaptation was needed) |
| `tools/e2e.sh` | SO4/SO6 now assert the exact line in the **guest's own** chat (parsed guest messages) and no gain in the source window (host exact-line count before/after; console reply parsed for SO6); SELFTEST inverts the guest-window read; shared-ctl default → `horizon-7ec3f5b`; `SHARED` resolution tolerates the author-repo layout (hosted runs, attempt 2 below) |

### Ladder (all compile steps forwarded first, `BUILD_LOCAL` unset)

`local-pipeline.sh fluxnetworks` run 1: unit/clippy/build×2/check PASS remote, fmt FAIL
(import rewrap — fixed by a scoped-local `cargo fmt` write, the forwarded write cannot
pull sources back), fits FAIL (stale SDK staging, above), verify FAIL (root package still
the 0.2.15 bytes). After the restage + fmt + rebuild: package built forwarded
(`nextslice16/build-forwarded.log`, SDK 7ec3f5b) and scoped-local ×2 byte-identical
(`build-local.log`, `CMP_OK`, root file copied — forwarded builds do not pull the root
`.hmod` back), `check`/`fits` forwarded exit 0 (`check-fits.log`). Pipeline run 2
(`evidence/fluxnetworks-pipeline/20261215-122002/`): **OVERALL PASS**, every step remote
(unit **106 passed**, clippy `-D warnings`, fmt, build×2, check, fits,
`verify-sdk-package` 1/1, slice-gate, e2e-log-gate). `verify-sdk-package.py` re-run
standalone: 1/1 exit 0, runtime byte-identical packed-vs-tree.

### In-game proof — Tier G hosted acceptance leg (first attempt, before any local e2e)

Author repo `AdLf0208/flux_networks` exists (registry `source` field). Branch
`test/github-actions-fluxnetworks` @ `b6266e2` carries the exact slice bytes
(`src/lib.rs`, `src/runtime.rs`, manifests, `tools/e2e.sh`) + adapted
`.github/workflows/test-pipeline.yml` (`MOD_ID=fluxnetworks`, `RUN_SELFTEST=true`,
trigger branch the test branch) + branch `.gitignore`. Diff vs `main`: those 7 files,
text only, zero new binaries; nothing on `main`, no PR, no publish.

- Attempt 1, run **49515156931**: ladder + released-launcher native-build green at
  7ec3f5b (unit 106 passed), e2e step failed in 3m53s before launch —
  `tools/e2e.sh: line 56: cd: .../../_shared: No such file or directory`
  (harness self-location assumed the campaign tree). Fixed tolerantly in the harness
  (above), pushed `b6266e2`, redispatched.
- Attempt 2, run **49515933014**: ladder ✓ 2m22s, e2e job ✓ 15m35s — released launcher
  0.2.110 native-build `EXIT:0` direct (no pin-built retry), default leg
  **PASS + EXIT:0**, inverted `SELFTEST=1` leg **FAIL + EXIT:1**
  (`SELFTEST inverted-networkscap-first`, the standing earliest inversion).
  Verbatim SO16 lines from the hosted default log:

```
host chat on-line count before: 0
guest reply: You are now a network super admin
host chat on-line count after: 0
SETOTHERS-SET: the host's set-others landed the exact on line in the GUEST's own chat (parsed guest messages), the host/source window gained no on line (count 0 unchanged, parsed), and the store holds super_admin=1 on the guest uuid's line (file parsed by uuid)
guest reply: You are no longer a network super admin
SETOTHERS-CONSOLE-OFF: the console-source set-others off landed the exact off line in the GUEST's own chat (parsed guest messages), neither the console reply nor the host window carried it (parsed), and the guest's store line read super_admin=0 again (file parsed)
```

Logs mirrored to `ports/_shared/evidence/github-actions-probes/fluxnetworks/run-49515933014/`
(text only) and copied into `evidence/fluxnetworks-e2e/e2e-slice16-gh-{launcher,selftest}.log`;
`check-e2e-logs.py fluxnetworks-e2e --strict` **47/47 ok, exit 0**. The control phase
(ids unknown without the package) ran inside the hosted default leg. **No local leased
e2e was run**: the harness has zero screenshot calls (no vision claim — parsed-state
only), and the hosted PASS is the acceptance leg per the 2026-12-15 policy; the local
self-branch SA legs are inside the same hosted run (SA section green before SO).

### Deviations

1. **Unchanged-flag lines stay source-routed port lines.** Upstream sends nothing when
   `setSuperAdmin` reports no change; the port still answers
   `You are already a network super admin.` / `You are not a network super admin.` to the
   source. Only the changed on/off line moved (this slice). Next slice below.
2. **Recut inside the slice.** The package predated the campaign pin; the manifest pin
   flip + SDK restage landed with the behaviour change under one version (0.2.16), so
   the published bytes differ from 0.2.15 by pin, version, description and the routing
   fix together. No other 7ec3f5b surface adaptation was needed (fits green after the
   restage; the enumerated breaking subset is untouched by this port).
3. **Artefact cleanup (2026-12-15 ruling): nothing to delete.** No local or remote game
   export/native build was created or used this slice (hosted acceptance; forwarded
   compile steps only) — checked `~/.cache/horizon-e2e/{7ec3f5b,11cd443}/fluxnetworks*`
   local (only the pre-existing Dec-14 11cd443 dir, not this slice's) and the remote
   cache (no fluxnetworks entry), and `ports/fluxnetworks/target/` (no `*.per-port`).
   Slot stage/target caches untouched.

### Changelog for 0.2.16

> Super admin changes are now announced to the player whose flag changed, as upstream
> sends gui.fluxnetworks.superadmin.on/off to the target (FluxCommands.java:52-53):
> a host setting a named LAN guest on lands the exact line in the guest window only,
> and the source window gains nothing. The package is also recut to Horizon pin
> 7ec3f5b. Proven hosted (GitHub Actions run 49515933014, released launcher 0.2.110
> native-build EXIT:0): full scenario PASS + EXIT:0 with the guest-window SO4/SO6
> lines parsed exact and the host count unchanged, inverted SELFTEST EXIT:1, ladder
> 106 tests, check and fits (pin) exit 0, verify-sdk-package 1/1. Package 194195 B,
> sha256 0409b83d93330bbfae8145485cf79532fea4f6efbacb27e84c0573126c92f47a.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Package: `fluxnetworks.hmod`, **194,195 B**, sha256
`0409b83d93330bbfae8145485cf79532fea4f6efbacb27e84c0573126c92f47a`.

## Slice 17 — unchanged-flag sets are silent everywhere; version 0.2.17

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, `package_format` 6, `content_api` "0.2",
launcher 0.2.110. **Version 0.2.17** (verified unused: GitLab API main lists no
0.2.17; 0.2.16 already published as #2303 — this slice does not duplicate it).
Class `content`, tier `machines`, licence MIT rank 0, unchanged. No publishing here.

### Gate first (grep, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/silence17/gate.md`. Licence/dispatch
gates re-run exit 0 (OURS on main). Queue at gate: local 5/5 + 3 waiting (deep) →
forwarded first, no fluxnetworks orphan.

- **Rig dependence: none.** `grep` for the already-settled wordings in `tools/e2e.sh`
  returned zero hits in every window. Host window asserts only changed lines
  (SA2 on :425, SA5 off :455 via `superadmin_text`); guest window only changed
  lines (SO4 on, SO6 off via `guest_text`); console window asserts absence (SO6).
  Harness change is therefore additive (new SI legs), no leg rewired.
- **Upstream silence:** `FluxCommands.java:47-53` — `player.sendSystemMessage(...)`
  sits inside the `fp.setSuperAdmin(enable)` success arm; a no-change set sends
  nothing to anyone.
- **Sites dropped:** `src/lib.rs` unchanged-branch feedback
  `You are already a network super admin.` / `You are not a network super admin.`
  (former :2080/:2082). Refusal and usage lines untouched.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `superadmin_change_line` (slice 16) replaced by `SuperadminReply::{ToTarget(line), Silent}` + `superadmin_reply(changed, enable)`; test `an_unchanged_flag_set_is_silent_and_a_changed_one_announces` (RED first forwarded: `TEST_EXIT:101` E0425/E0433, `silence17/red-forwarded.log` → GREEN; the slice-16 changed-lines edges are asserted in the same test) |
| `src/lib.rs` | handler matches `superadmin_reply`: `ToTarget` → save + `tell` target (slice 16 route, fallback kept); `Silent` → no feedback, no save, nothing to anyone. Already-settled lines deleted |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.16 → **0.2.17**, description names the silence |
| `tools/e2e.sh` | `guest_line_count` helper; **SI1** after SO4 (host + console re-set the already-on guest) and **SI2** after SO6 (host + console re-set the already-off guest): exact on/off/already line counts in guest/host windows before=after, console reply parsed empty of all four lines, player-store sha256 byte-identical, flag value unchanged; SELFTEST inverts each guest count naming the observed before→after values |

### Ladder (forwarded first)

`local-pipeline.sh` run (`evidence/fluxnetworks-pipeline/20261215-130545/`): unit
**106 passed** (1:1 test swap, slice-16 guest-reply edges intact), clippy `-D warnings`,
fmt, build×2, check, fits all PASS — with the recorded pipeline limitation that its
build/check/fits steps compared the synced root file (still 0.2.16 bytes at that
moment), so the new root bytes were built scoped-local ×2 byte-identical
(`silence17/build-local.log`, `CMP_OK`) and check/fits re-run forwarded on them:
`fluxnetworks 0.2.17 (…/7ec3f5b…/e59da90…)`, `CHECK_EXIT:0`, `7ec3f5b made for`,
`FITS_EXIT:0` (`silence17/check-fits.log`). `verify-sdk-package` 1/1 exit 0.

### In-game proof — Tier G hosted (first, at byte freeze)

Branch `test/github-actions-fluxnetworks` @ `e299592` (exact slice bytes; diff vs
`main` = workflow + `.gitignore` + the 5 slice files, text only). Run **49529753806**:
ladder ✓, released launcher 0.2.110 native-build `EXIT:0` direct (no pin-built
retry), default **PASS + EXIT:0**, inverted SELFTEST **FAIL + EXIT:1**
(`SELFTEST inverted-networkscap-first`, the standing earliest inversion — the SI
guest-count inversions sit behind it in the same pattern as slice 16). Verbatim:

```
== SI1: re-setting the already-on guest is silent in every window (slice 17) ==
  before: guest on=1 off=0 already-on=0 already-off=0 | host on=0 off=1 already-on=0 already-off=0 | store sha256=8f4fa47284b4104ab115b3dfa41d7ddbd67a83aef5e6dafa1a26012ce9aca969
  console re-set reply: {"chat":[],"ok":true}
  after:  guest on=1 off=0 already-on=0 already-off=0 | host on=0 off=1 already-on=0 already-off=0 | store sha256=8f4fa47284b4104ab115b3dfa41d7ddbd67a83aef5e6dafa1a26012ce9aca969
SILENCE-RESET-ON: re-setting the already-on guest by host and by console added no exact on/off/already line to the guest, host or console windows (counts 1/0/0/0 before = after, parsed) and the player store sha256 was byte-identical (8f4fa47284b4104ab115b3dfa41d7ddbd67a83aef5e6dafa1a26012ce9aca969)
== SI2: re-setting the already-off guest is silent in every window (slice 17) ==
  before: guest on=1 off=1 already-on=0 already-off=0 | host on=0 off=1 already-on=0 already-off=0 | store sha256=35e3d93235f756955da8595b5f0a763faad242fe09e85685f6e7ff5342263621
  console re-set reply: {"chat":[],"ok":true}
  after:  guest on=1 off=1 already-on=0 already-off=0 | host on=0 off=1 already-on=0 already-off=0 | store sha256=35e3d93235f756955da8595b5f0a763faad242fe09e85685f6e7ff5342263621
SILENCE-RESET-OFF: re-setting the already-off guest by host and by console added no exact on/off/already line to the guest, host or console windows (counts guest-off 1, host-off 1, already-off 0/0 before = after, parsed) and the player store sha256 was byte-identical (35e3d93235f756955da8595b5f0a763faad242fe09e85685f6e7ff5342263621)
```

Changed legs stay green in the same run (SA2 activation, SO4 guest on-line in guest
window with host count 0→0, SO6 console set-off landing only in the guest window).
Logs mirrored to `evidence/github-actions-probes/fluxnetworks/run-49529753806/` and
`evidence/fluxnetworks-e2e/e2e-slice17-gh-{launcher,selftest}.log`;
`check-e2e-logs.py --strict` **49/49 ok**. No local leased e2e, no screenshots
(harness has none — parsed-state only, no vision claim).

### Artefact cleanup (2026-12-15 ruling, idle-checked)

No `build-slot` fluxnetworks job running. GH-only game legs again: no local or remote
`~/.cache/horizon-e2e/.../fluxnetworks` export/native build was created or used
(checked both machines). Deleted this slice's duplicates: `/tmp/opencode/flux-gh17`
scratch clone (2.4M), `/tmp/opencode/flux17-b1.hmod` (194391 B),
`ports/fluxnetworks/target/horizon-mod/fluxnetworks.hmod` (194391 B, duplicate of the
delivered root file). No `*.per-port` trees existed; slot caches untouched.

### Changelog for 0.2.17

> Re-setting a player's super admin flag to the value it already holds is now
> silent, as upstream: no line to the target, the command source or the console,
> and the player store does not move. Proven hosted (run 49529753806, released
> launcher 0.2.110): re-setting the already-on LAN guest by host and console and
> the already-off guest likewise added no exact on/off/already line to any window
> (parsed counts before = after) with the store sha256 byte-identical, while the
> changed legs (activation, set-others on, console set-off) still land exact in
> the target window. Package 194391 B, sha256
> 083064d9352e331715b4c2a88c70077264668dba9c9c3b9e206928aa738a5c4d,
> check and fits (pin) exit 0, verify-sdk-package 1/1, 106 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Package: `fluxnetworks.hmod`, **194,391 B**, sha256
`083064d9352e331715b4c2a88c70077264668dba9c9c3b9e206928aa738a5c4d`.

## Slice 18 — the cap counts owned creations: persisted creation records (0.2.18)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110. **Version 0.2.18**
(verified unused vs registry main via the GitLab API at gate; 0.2.17 already
published #2314 — not duplicated). Class `content`, tier `machines`, MIT rank 0.

### Gate first (upstream + landed + pin surfaces, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/netcreate/gate.md`. Licence/dispatch
exit 0. `build-slot.sh` hit once at gate — the designed exit-77 GH-primary stub —
and the slice stayed hosted throughout (gh-slice.sh present and used).

- **Upstream:** `FluxNetworkData.java:31` SavedData record store (:73 data-storage
  `fluxnetworksdata`, NBT `networks` list + `uniqueID`); creation cap :112-124
  counts networks whose **owner** is the creator (super-admin flag bypass,
  `max <= 0` refuses all, −1 unlimited); record fields
  (FluxNetwork.java:352-358: id, name, colour, owner_uuid, security_level, members);
  sole creation entry is the FluxMenu GUI packet (Messages.java:319,344-351,
  RESPONSE_NO_SPACE on refusal).
- **Landed before this slice:** join-adaptive cap (slice 13/14): `may_join_network`
  counted distinct joined ids in `players.tsv` (`<uuid>\t<flag>\t<joined csv>`);
  joined set still recorded today (the SA/SO rig parses it) but no longer capped on.
- **Pin surfaces per part:** storage EXISTS (`world_data_files()`, SDK
  `host/config.rs:220` — the players.tsv route, proven at pin since slice 17);
  readback EXISTS (the load/replace pattern); creation write point EXISTS in port
  terms (first assignment of an id in the network handler); upstream GUI-packet
  creation + name/colour/security/password/member fields do NOT exist
  (`blocked(no configurator GUI surface)`, zero menu/payload surface in the port).

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `NetworkCreation { network, owner }`, `NETWORKS_STORE_HEADER`, `format_network_store`/`parse_network_store` (malformed skipped, repeated id keeps first record), `owned_network_count`, `may_create_network(max, super_admin, record_exists, owned_count)` replacing `may_join_network` (join-cap test replaced by creation edges) |
| `src/lib.rs` | `networks.tsv` world-data store (load at server start, flush at stop/world-close, FIFO bound 4096); network handler: cap check is now creation-based (record exists → join, never capped; else owned-count rule), refusal writes no record and moves no device; on successful assignment a first-time id records `(id, owner)` (console creations owner `-`) and persists at once |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.17 → **0.2.18**, description names creation counting |
| `tools/e2e.sh` | NC1/NC2 after SO7: store header/record/owner-count parsing; guest (flag off, owned {907,908}, cap 1) joins host-created 901 past the cap with the store byte-identical, then creation of 910 refused exact with no record and device unchanged, then superadmin creation of 910 recorded to the guest (owned count 3); SELFTEST inverts the created-count read (behind the standing NS1 inversion) |

TDD (hosted form — build slots are stubs): RED run **49533120477** (gh-slice
prepare @ `6021dc2`): ladder unit **EXIT:101** (`E0422 NetworkCreation`,
`E0425 may_create_network` cannot find) while the game e2e still passed on the
old behaviour (cfg(test) is not in the game build) — overall run failure, exact
red. GREEN run below.

### In-game proof — Tier G hosted (gh-slice.sh, whole pipeline)

Run **49542317749** @ `d91b8f7`: ladder ✓ 2m44s (**107 passed**, clippy/fmt
EXIT:0), released launcher 0.2.110 native-build `EXIT:0` direct, default
**PASS + EXIT:0**, inverted SELFTEST **FAIL + EXIT:1** (standing NS1 inversion;
the NC2 created-count inversion sits behind it). Verbatim:

```
NETCREATE-JOIN-EXISTING: at maximumPerPlayer=1 with the guest owning {907,908} creations and its flag off, assigning plug B to the host-created 901 answered exact in guest chat and read 901 parsed, the networks store sha256 was byte-identical (5c0034a052e36ccbafe487820fbfa19890c899815182d1b023f2f989842cfa37, parsed file), the guest owned count stayed 2, and plug B then re-read 908 on its own record
NETCREATE-CREATED: the capped guest's creation of 910 was refused with the exact reply in guest chat while plug B still read 908 parsed, the networks store sha256 was byte-identical and no 910 record existed (parsed); after the host set the guest superadmin on (exact reply in guest chat), the same assignment created 910 past the cap reading 910 exact, with record 910 owned by the guest uuid parsed in networks.tsv and its owned count at 3
```

SI1/SI2 silence legs and SA/SO changed legs green in the same run. Logs mirrored
to `evidence/github-actions-probes/fluxnetworks/run-49542317749/` (flat gh-slice
layout) and `evidence/fluxnetworks-e2e/e2e-slice18-gh-{launcher,selftest}.log`.
No local/fallback legs (no vision claim — harness has zero screenshots; the
build-slot stub hit is recorded at gate). The delivered root `.hmod` was built
bare-local ×2 byte-identical (`CMP_OK`) as an artefact only — every test/ladder/
e2e leg ran hosted; `verify-sdk-package` 1/1 exit 0 on the root bytes (its
check/fits rows read prior evidence logs; the hosted ladder/native-build are the
0.2.18 compile proof).

### Deviations (slice 18)

1. **Creation moment is the port's, fields are the cap's.** Upstream creates a
   full record (name, colour, security, password, members) from the FluxMenu GUI
   packet before any device joins; the port records `(id, owner)` at a player's
   first assignment of the id via the harness command. A network whose first
   device arrives preset (carried BE data) gets its record from the first player
   assignment instead. Name/colour/security/member semantics remain
   `blocked(no configurator GUI surface)` (slice-14 row updated above).
2. **Console creations record owner `-`** and consume nobody's quota (upstream
   creation always comes from a player packet; the console form is the port's
   harness control, as before).
3. **The joined set persists but no longer caps.** `players.tsv` joined lists are
   still recorded on assignment (SA/SO rig parses them); the cap reads owned
   creations only. Unlinking a device forgets neither (both persist, as upstream
   records persist independent of devices).
4. **FIFO bound 4096 records** (the player store's shape): past it the oldest
   creation record is evicted and that id next assigns as a fresh creation.
   Upstream's map is unbounded.

### Artefact cleanup (idle-checked via hosted run state)

Hosted-only legs created no local/remote export caches or native builds.
Deleted this slice's bare-local build duplicates:
`/tmp/opencode/flux18-b1.hmod` (196914 B) and
`ports/fluxnetworks/target/horizon-mod/fluxnetworks.hmod` (196914 B, duplicate
of the delivered root file); gh-slice prepare clones remove themselves on exit.
No `*.per-port` trees; delivered root `.hmod` and evidence logs kept.

### Changelog for 0.2.18

> The maximumPerPlayer cap now counts networks a player created, as upstream
> counts owned records (FluxNetworkData.java:112-124): a creation record
> (network id, owner) is persisted in the save at a player's first assignment
> of the id, joining an id that already has a record is never capped, and a
> refused creation writes no record and moves no device. Proven hosted (run
> 49542317749, released launcher 0.2.110): at cap 1 the capped guest joined the
> host-created 901 past the cap with the store byte-identical, its creation of
> 910 was refused exact with plug B unchanged and no record written, and a
> superadmin creation of 910 past the cap recorded the guest as owner (owned
> count 3, parsed in networks.tsv). Package 196914 B, sha256
> bb1f2e5f96615d4ce6dcd0ffd4054b61c66d8f38181cfdbcbc6f90f4053838eb,
> verify-sdk-package 1/1, 107 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Package: `fluxnetworks.hmod`, **196,914 B**, sha256
`bb1f2e5f96615d4ce6dcd0ffd4054b61c66d8f38181cfdbcbc6f90f4053838eb`.

## Slice 19 — declared buffers re-gated: item capacity goes live, block declaration closes blocked at 7ec3f5b (0.2.19)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110. **Version 0.2.19**
(verified unused vs registry main via the GitLab API at gate; 0.2.18 published
manual PR #2325 — not duplicated). Class `content`, tier `machines`, MIT rank 0.

### Gate first (per-row verdicts, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/buffers/gate.md`. Licence/dispatch
exit 0. Whole pipeline hosted via `gh-slice.sh` (build-slot stubs not invoked).

- **Upstream:** capacity LIVE per call (`FluxStorageHandler.java:105-131`
  `getMaxEnergyStorage()` reads the `FluxConfig` statics; receive/request read
  it every call :48,55); transfer FROZEN at handler construction (:101 `super(
  FluxConfig.basicTransfer)`, singleton item handlers `FluxStorageItem.java:22,34`
  capture it at registration, block handlers at BE placement); block capabilities
  are the BE-owned handler instances (`RegistryBlockEntityTypes.java:38-46`).
- **Block row — audit-close `blocked(DefaultCapabilitiesRegistrar::block_energy)`
  dated 7ec3f5b:** the declaration route is unchanged-frozen (SDK
  `parts/default_capabilities.rs:40` register-time declaration; `:83-88`
  `first_enabled(installed table)` readback; `ModEnergyBuffer` fields at
  `item/containers.rs:241-252` exist but are consumed before `config_loading`
  can seed them). Runtime caps already honour seeds (EC2, green again in the
  slice-19 run). A dynamic `block_entity_capability` provider exists
  (`parts/block_entities.rs:194-204`) but replacing the declaration means the
  port managing the BE `energy` int the game's default provider owns
  (`item/energy_capability.rs:24-35`) including ticking-BE refusal semantics —
  recorded as a future core-path migration (next slice), not declaration seeding.
- **Item row — implement:** registration is already a dynamic closure
  (`lib.rs` `r.item_capability(&ITEM_ENERGY, …)` since slice 6) and the
  `EnergyHandler` trait receives `host` on every call at both pins
  (`item/energy_capability.rs:12-21`); only the captured constants froze it.
  Capacity now reads the live `[energy]` seed per call (upstream's live-read
  split); transfer stays register-captured (upstream's construction capture).
  Crafting payload clamps (upgrade/wipe) switch from frozen `storage_sizes`
  to the same live capacity.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `storage_item_capacity(&EnergyConfig, block) -> Option<i32>` (live tier capacity, None off-tier) + test `item_capacity_follows_the_live_tier_seed` (TDD red hosted: run 49547399821 died at fmt first, rerun 49550549066 unit `EXIT:101` E0425 → green) |
| `src/lib.rs` | `live_storage_capacity` helper (snapshot + tier fallback); `StorageEnergy` drops captured capacity — `capacity()`, `held()` clamp and `insert()` room read live, transfers stay captured; registration destructures transfer only; both crafting clamps (upgrade/wipe payload) use live capacity |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.18 → **0.2.19**, description names live item capacities |
| `tools/e2e.sh` | `rewrite_server_config` gains optional basicCapacity arg (default 2000000, behaviour-identical for existing calls); DB1 leg between WP2 and WP3 with a self-contained rewrite helper (the FR-section helper is defined later in the script — run 49555694787 `EXIT:127` command-not-found, kept as harness evidence): seed basicCapacity=45000 mid-run, fresh held basic settles at exactly 45000 (parsed payload, stable re-read, never overshoots), restore 2000000 before WP3; SELFTEST inverts the settled read |

Two earlier hosted attempts are kept as evidence: run 49554052104 failed at the
BK carried-placement leg (`did not place … minecraft:air`, survival placement
timing under lavapipe; the same leg passed on rerun), and run 49555694787 at
DB1's helper ordering (`EXIT:127`, above). Run 49561383651 proved DB1's live
cap itself (settled 45000) and failed only on WP2 conservation accounting
perturbed by DB1's 45000 FE transit — DB1 was moved after WP2 unchanged in
assertion. No local/fallback legs; no screenshots (harness has none).

### In-game proof — Tier G hosted (gh-slice.sh)

Run **49564856286** @ `f36455c`: ladder ✓ (**108 passed**), released launcher
0.2.110 native-build `EXIT:0`, default **PASS + EXIT:0**, inverted SELFTEST
**FAIL + EXIT:1** (standing NS1 inversion; DB1's settled-value inversion sits
behind it). Verbatim:

```
  held basic settled at 45000 FE under basicCapacity=45000
DECLARED-BUFFER-ITEM: with basicCapacity=45000 reloaded mid-run, a fresh held basic charged by whole 20000 FE inserts then settled at exactly 45000 FE (parsed payload, stable on re-read), never overshooting toward the frozen 2000000 tier default
ENERGYCONFIG: with defaultLimit=400000 reloaded mid-run, a fresh plug read limit 400000 FE/t and a 400000 FE buffer exact (parsed; the unseeded control fresh plug read 800000 exact before), and a gargantuan-to-gargantuan rig through that seeded plug and point carried exactly 400000 FE/t over both measured windows (source loss and receiver gain, parsed t= windows)
```

NC/SI/SA/SO legs green in the same run. Logs mirrored to
`evidence/github-actions-probes/fluxnetworks/run-49564856286/` and
`evidence/fluxnetworks-e2e/e2e-slice19-gh-{launcher,selftest}.log`. The delivered
root `.hmod` was built bare-local ×2 byte-identical (`CMP_OK`) as an artefact
only (slots are stubs); `verify-sdk-package` 1/1 exit 0.

### Deviations (slice 19)

1. **Block declaration stays frozen at upstream defaults** (audit-close above):
   a seeded limit above the declaration still tops out at the declaration on
   direct capability moves; seeded-below is honoured by the runtime caps (EC2).
2. **Item transfer stays register-captured defaults.** Upstream's singleton
   item handlers capture the boot-file transfer at construction; the port
   registers before `config_loading`, so capture = defaults until a
   register-time config read exists. Capacity (the live-read half) follows seeds.
3. **Artefact cleanup:** hosted-only legs created no local/remote export caches
   or native builds (checked `~/.cache/horizon-e2e/7ec3f5b/fluxnetworks*` —
   absent). Deleted bare-local build duplicates: `/tmp/opencode/flux19-b1.hmod`
   (197726 B) and `ports/fluxnetworks/target/horizon-mod/fluxnetworks.hmod`
   (197726 B); gh-slice clones self-remove.

### Changelog for 0.2.19

> Held storage stacks now follow the seeded [energy] tier capacities live, as
> upstream reads them per call (FluxStorageHandler getMaxEnergyStorage): with
> basicCapacity seeded to 45000 mid-run a fresh held basic settles at exactly
> 45000 FE instead of filling toward the frozen 2000000 default, and crafting
> payload clamps use the same live capacity. Proven hosted (run 49564856286,
> released launcher 0.2.110). The block-energy declaration stays frozen at
> upstream defaults (blocked(DefaultCapabilitiesRegistrar::block_energy) at
> this pin; seeded runtime caps already honoured, EC2 exact in the same run).
> Package 197726 B, sha256
> 30f3a79f11bbc5a648d9793f22c67360e5c6a74d2e159b2c6f62857c42bad41e,
> verify-sdk-package 1/1, 108 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Package: `fluxnetworks.hmod`, **197,726 B**, sha256
`30f3a79f11bbc5a648d9793f22c67360e5c6a74d2e159b2c6f62857c42bad41e`.

## Slice 20 — the plug's buffer is dynamic: live `[energy]` seeds through `block_entity_capability` (0.2.20)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110. **Version 0.2.20**
(verified unused vs registry main at gate; 0.2.19 published manual PR #2347 — not
duplicated). Class `content`, tier `machines`, MIT rank 0.

### Gate first — semantics checklist (per item, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/dynblockcap/gate.md`. All items
replicable; migration subset = **plug only** this slice (point/storage/controller
keep frozen declarations).

| Item | Verdict | Evidence |
|---|---|---|
| Upstream BE-owned handlers | replicable | `RegistryBlockEntityTypes.java:38-46` registerBlockEntity → instance; `TileFluxStorage.java:22,27` owns it; capacity live `FluxStorageHandler.java:105-131`, limit construction-time `:101` |
| Frozen declaration sites | documented | SDK `parts/default_capabilities.rs:40` register-time declaration, `:83-88` first-enabled installed-table readback; `ModEnergyBuffer` fields `item/containers.rs:241-252`; consumed once at `block_entity_ticks.rs:335-337` |
| Dynamic provider surface | present | `parts/block_entities.rs:194-204` `block_entity_capability` (game first, then mods, first wins; `_before_game` variant); `BlockSide{level,pos,side}` (`item/capability.rs:30-37`); campaign precedent per-BE dynamic handlers (mekanism `WasherFluidTank`, support.rs:4418+) |
| BE `energy` int ownership | replicable | declaration amount lives in the same BE int (containers.rs doc; pin `native_energy.rs:14-20,63-90`); dynamic handler reads/writes it via `data()`/`merge_data` (port's existing device-field route) |
| Ticking-BE refusal | replicable | declaration refuses via placeholder swap-out (`native_energy.rs:41-59`, gate `:56`); dynamic declines when `host.block_entity(level,pos)` returns None (lookup filters placeholders, `native_block_entity_refs.rs:40-48,746-754`) — no kind re-check needed (provider is keyed by plug kind; an earlier kind-guard draft was removed after the provider-chain read showed enumeration itself resolves kind via `BlockSide::kind`, `item/capability.rs:228-232`) |
| Face rules | replicable | declaration checks `insert_faces/extract_faces` per side (`native_energy.rs:66-72`); port declares all-true, handler accepts any side incl. None |
| Transaction write route | replicable | `merge_data` journals under the current transaction — abort restores the BE (generated `mod_api_generated_host.rs:85-87`), same journal the declaration handler uses (`journal_block_entity`, native_energy.rs:81) |
| Declaration removal effect | contained | game ENERGY default (`energy_capability.rs:24-35`) declines without a declaration (`energy_buffer` None, native_energy.rs:41-59), then mod providers answer (`parts/capabilities.rs:128-157` ask order); pin-wide `mod_energy` consumers are only native_energy + the install site (grep-verified); BE type coverage is the separate `block_entity_type` declaration, kept |

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `live_buffer_insert`/`live_buffer_extract` pure rules (live capacity/limit moved amounts, declaration `insert_amount`/`extract_amount` shape) + test `live_buffer_moves_by_the_seeded_amounts` (seeded-above 1200000 whole-move, seeded-below room/settle, limit-bound, negative clamps). TDD red hosted: run 49569750862 unit `EXIT:101` E0425 → green |
| `src/lib.rs` | `DynamicPlugEnergy` handler (BE `energy` int read/write via data/merge_data; capacity = live seeded `defaultLimit`; per-call limit = persisted BE `limit` int or that seed — `device_from_energy`'s plug derivation); plug registration drops its `block_energy` declaration and answers `block_entity_capability(&ENERGY, plug_kind, …)` declining only where no live BE stands. Point/storage/controller registrations unchanged |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.19 → **0.2.20**, description names live plug buffers |
| `tools/e2e.sh` | DC-A/DC-B after EC2: foreign point (other network, adjacent) pushes into the seeded plug — above (1200000) settles exact whole-seeded, below (400000) settles at seeded capacity stable; SELFTEST inverts each settled read naming observed |

Attempts kept: 49574153661 clippy `question_mark` ×2 + DC preload clamp
(`EXIT:101`/`EXIT:1`); 49577640547 DC-A plug stayed 0 — rig geometry (point
not adjacent to plug; EC2 in the same run proved the provider answers);
49581029822 same geometry (kind-guard removal alone changed nothing);
49584843599 green after adjacency fix. No screenshots: harness has zero
screenshot calls and the mirror carried no PNGs (parsed-state only).

### In-game proof — Tier G hosted (gh-slice.sh, ROUTE_DECISION backend=github kind=full)

Run **49584843599** @ `bfd0941`: ladder ✓ (**109 passed**), released launcher
0.2.110 native-build `EXIT:0`, default **PASS + EXIT:0**, inverted SELFTEST
**FAIL + EXIT:1** (standing NS1 inversion; DC settled-read inversions behind):

```
DYNAMIC-BUFFER-ABOVE: with defaultLimit=1200000 seeded above the tier default, the plug took the whole seeded 1200000 FE in one push cycle (parsed buffer exact, stable on re-read) — the frozen 800000 declaration would have capped it at 800000 FE
DYNAMIC-BUFFER-BELOW: with defaultLimit=400000 seeded below the tier default, the plug settled at exactly 400000 FE (parsed buffer exact, stable on re-read) while its foreign point kept offering pushes — the frozen 800000 declaration would have filled it to 800000 FE
```

EC2/NC/SI/SA/SO green in the same run. Logs mirrored to
`evidence/github-actions-probes/fluxnetworks/run-49584843599/` and
`evidence/fluxnetworks-e2e/e2e-slice20-gh-{launcher,selftest}.log`. Root
`.hmod` built bare-local ×2 byte-identical (`CMP_OK`, artefact only);
`verify-sdk-package` 1/1 exit 0.

### Deviations (slice 20)

1. **Plug-only migration.** Point, controller and the three storages keep
   frozen declarations this slice; their seeded behaviour is still honoured
   by the runtime caps (EC2) but direct capability moves into them clamp at
   the declaration. Extending the provider is the next slice.
2. **Per-call limit source differs by path.** The dynamic plug handler limits
   by the persisted BE `limit` int (or live seed when absent), mirroring
   `device_from_energy`; upstream connector handlers likewise hold a
   construction-time `mLimit` persisted per device — equivalent here.
3. **Artefact cleanup:** hosted-only legs created no export caches/native
   builds (checked `~/.cache/horizon-e2e/7ec3f5b/fluxnetworks*` absent);
   deleted bare-local duplicates `/tmp/opencode/flux20-b1.hmod` (199374 B)
   and `ports/fluxnetworks/target/horizon-mod/fluxnetworks.hmod` (199374 B).

### Changelog for 0.2.20

> The flux plug's energy buffer is now dynamic: it answers through a
> per-block-entity capability provider reading the live [energy] seed, so a
> foreign push moves exactly the seeded amount above the tier default
> (1200000 FE in one cycle under defaultLimit=1200000) and settles at exactly
> the seeded capacity below it (400000 FE). Point, storage and controller
> buffers keep their frozen declarations this slice. Proven hosted (run
> 49584843599, released launcher 0.2.110, ROUTE_DECISION backend=github
> kind=full). Package 199374 B, sha256
> e22abe49732da58ba414153033d3e02f016251cbda4e8f67fe29d2eb8515022c,
> verify-sdk-package 1/1, 109 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Package: `fluxnetworks.hmod`, **199,374 B**, sha256
`e22abe49732da58ba414153033d3e02f016251cbda4e8f67fe29d2eb8515022c`.

## Slice 21 — the dynamic provider extended: point, storages and controller (0.2.21)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110. **Version 0.2.21**
(verified unused vs registry main at gate — head record is 0.2.20, appended to
merged PR #2347; not duplicated). Class `content`, tier `machines`, MIT rank 0.

### Gate first — per type (before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/dynextend/gate.md`. Verdicts:
**point, storages and controller all implement** (same route as the plug).

| Type | Upstream cite | Landed before | Pin route |
|---|---|---|---|
| point | BE-owned `FluxPointHandler` (`TileFluxPoint.java:22`), connector limit `FluxConnectorHandler.java:22 super(FluxConfig.defaultLimit)`, persisted `mLimit` (`TransferHandler.java:229,236,249,256`); demand is simulated from neighbour rooms, not the point's own handler | frozen declaration (DEFAULT_LIMIT both ways) | identical provider route per BE type (`block_entities.rs:194-204`); demand semantics unchanged by the swap |
| storages | BE-owned handlers (`TileFluxStorage.java:22,27`, tier ctors `:34,48,62`); capacity live per call (`FluxStorageHandler.java:105-131`) | frozen tier declarations | per-kind provider ×3; capacity = live tier seed, limit = BE `limit` int or tier transfer seed; amount = same BE `energy` int |
| controller | `FluxControllerHandler.java:37 super(FluxConfig.defaultLimit)`, demand `chargeAllItems(getLimit(), true)` `:53`, sends `min(mBuffer, getLimit())` `:59`; no block capability upstream (`RegistryBlockEntityTypes.java:38-46`) — port declares a demand buffer solely for the cycle (slice-6 deviation) | frozen DEFAULT_LIMIT declaration | capacity = live seeded defaultLimit, limit = BE `limit` int or seed; cycle reads the same BE `energy` int, so demand accounting cannot change |

Stated refactor (plug byte-stability): the plug's slice-20 handler is untouched
(DC-A/DC-B stay green unmodified); the new types share a generalized
`DynamicDeviceEnergy{side, block}` driven by the pure
`live_device_sizes(&EnergyConfig, block) -> Option<(capacity, transfer_seed)>`
(storages → `tier_sizes`, plug/point/controller → seeded `defaultLimit` pair,
off-device → `None`).

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `live_device_sizes` pure rule + test `live_device_sizes_follow_the_seed_per_kind` (point/controller 1200000 pair, basic storage 45000/7000 seeded, herculean defaults, off-device `None`). 109 → **110 tests** |
| `src/lib.rs` | `DynamicDeviceEnergy` handler (BE `energy` int via data/merge_data, live sizes, persisted-limit-or-seed, lookup decline); DEVICES loop drops the last frozen `block_energy` declarations — point and the three storages answer `block_entity_capability` like the plug; controller registration likewise dynamic. Plug handler byte-stable |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.20 → **0.2.21**, description names live buffers for point/storage/controller |
| `tools/e2e.sh` | DX-A/DX-B/DX-C after DC-B: seeded-above point takes the whole 1200000 foreign push exact; tier-seeded (45000) basic storage settles exact under continued foreign pushes; seeded-below (400000) controller settles exact; SELFTEST inverts each settled read naming the observed amount |

Attempts kept: run 49642979776 DX-A failed — receiver gained exactly
33840000 FE in 47 ticks (720000 FE/t): the receiver gargantuan's own insert
cap was the bottleneck, not the point (unit 110 passed, DC-A/DC-B green in
that run). DX-A rewritten as a DC-A mirror onto the point itself.

### In-game proof — Tier G hosted (gh-slice.sh, ROUTE_DECISION backend=github kind=full)

Run **49647138934** @ `845bda7`: ladder ✓ (**110 passed**, clippy/fmt clean),
released launcher 0.2.110 native-build `EXIT:0`, default **PASS + EXIT:0**,
inverted SELFTEST **FAIL + EXIT:1** (standing NS1 inversion; DX settled-read
inversions behind it, same form as DC in slice 20):

```
DYNAMIC-POINT-ABOVE: with defaultLimit=1200000 seeded above the tier default, the point took the whole seeded 1200000 FE in one foreign push cycle (parsed buffer exact, stable on re-read) — the frozen 800000 declaration would have capped it at 800000 FE
DYNAMIC-STORAGE-BELOW: with basicCapacity=45000 seeded below the tier default, the basic storage settled at exactly 45000 FE under continued foreign pushes (parsed buffer exact, stable on re-read) — the frozen 2000000 declaration would have filled it toward the point's 800000 FE demand
DYNAMIC-CONTROLLER-BELOW: with defaultLimit=400000 seeded below the tier default, the controller settled at exactly 400000 FE under continued foreign pushes (parsed buffer exact, stable on re-read) — the frozen 800000 declaration would have filled it to 800000 FE
```

Parsed reads: point `1200000/1200000 FE ... limit 1200000 FE/t`; basic storage
`45000/45000 FE ... limit 20000 FE/t`; controller settled `400000 FE` (its
readout capacity column still prints the frozen 800000 — see Next slice).
EC2/DC/NC/SI green in the same run. Logs mirrored to
`evidence/github-actions-probes/fluxnetworks/run-49647138934/` and
`evidence/fluxnetworks-e2e/e2e-slice21-gh-{launcher,selftest}.log`
(`check-e2e-logs --strict` 53/53). Root `.hmod` built bare-local ×2
byte-identical (`CMP_OK` pre-deploy, artefact only); `verify-sdk-package`
1/1 exit 0. No screenshots: harness has zero screenshot calls and the mirror
carried no PNGs (parsed-state only).

### Deviations (slice 21)

1. **All five devices are dynamic now** — no frozen `block_energy`
   declarations remain in the port. The plug handler keeps its slice-20
   inline derivation (identical values); the generalized handler serves the
   other four kinds.
2. **Controller readout capacity lags the handler.** The parsed controller
   line prints `400000/800000 FE` under seeded defaultLimit=400000: the
   dynamic handler's capacity is the live seed (the buffer settles there),
   but the readout's capacity column still derives from the frozen default.
   Readout-only inconsistency, recorded as the next slice.
3. **Artefact cleanup:** hosted-only legs created no export caches/native
   builds (checked `~/.cache/horizon-e2e/7ec3f5b/fluxnetworks*` absent);
   deleted bare-local duplicate `/tmp/opencode/flux21-b1.hmod` (200271 B)
   and `ports/fluxnetworks/target/horizon-mod/fluxnetworks.hmod` (200271 B
   duplicate; root copy kept).

### Changelog for 0.2.21

> The dynamic energy buffer now covers every device: the flux point, the
> three storages and the controller answer through per-block-entity
> capability providers reading the live [energy] seed, like the plug since
> 0.2.20 — a seeded-above point takes the whole 1200000 FE push exact, a
> tier-seeded basic storage settles at exactly its seeded 45000 FE capacity,
> and a seeded-below controller settles at exactly 400000 FE. Proven hosted
> (run 49647138934, released launcher 0.2.110, ROUTE_DECISION
> backend=github kind=full). Package 200271 B, sha256
> f1c932132a667a7517a139a362c45cec29e2b8ffe55f2a7837f4bae1a3bac95d,
> verify-sdk-package 1/1, 110 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Package: `fluxnetworks.hmod`, **200,271 B**, sha256
`f1c932132a667a7517a139a362c45cec29e2b8ffe55f2a7837f4bae1a3bac95d`.

## Slice 22 — the controller readout capacity is the live handler capacity (0.2.22)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110. **Version 0.2.22**
(verified unused vs registry main at gate — head record is 0.2.21, ours on
main, Update route; not duplicated). Class `content`, tier `machines`,
MIT rank 0. No publishing in this slice.

### Gate first (slice-21 Next slice row, per-site verdicts, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/topupslice/gate.md` (tail row
quoted verbatim there; licence-gate exit 0, dispatch-gate exit 0 OURS,
manifest already at 7ec3f5b so no recut, author repo
`AdLf0208/flux_networks`, registry head 0.2.21). Per-site cites: handler
live via `live_device_sizes` (`DynamicDeviceEnergy::live`, lib.rs:709);
`device_from_energy` already live but unreachable for the controller
(`device_kind` returns None for it). Four lagging sites, all fixed through
one helper: `controller_status_line` hardcoded `DEFAULT_LIMIT` column,
`readout` buffer clamp, `controller_at` cycle capacity (cycle DOES read
it: `Device::clamp`/`request`), `block_drops` carry-energy clamp.

### What changed

| File | Change |
|---|---|
| `src/lib.rs` | `live_controller_capacity(&EnergyConfig)` sharing `live_device_sizes` with the handler; `controller_status_line` takes the capacity; `readout` clamps buffer to it; `controller_at` cycle capacity derives from it; `block_drops` carry clamp derives from it — new test `a_seeded_controller_reads_its_live_capacity` (400000 below, 1200000 above, default) |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.21 → **0.2.22**, description names the live readout capacity |
| `tools/e2e.sh` | CR-ABOVE after DX-A (fresh joined controller under the still-loaded 1200000 seed: parsed capacity+limit exact) and the capacity assert on DX-C's settled line (400000); SELFTEST inverts each parsed capacity naming the observed value; PASS summary clause added |

### TDD and ladder (hosted via gh-slice.sh, ROUTE_DECISION backend=github kind=full in every run below; Circle dispatch 403-recorded at gate, GitHub backend used on the prepared branch)

- RED run **49695436800**: unit `EXIT:101` (`E0425 live_controller_capacity`,
  `E0061` status-line arity; `topupslice/red-unit.log`). An earlier RED
  attempt, 49688533719, died at fmt first (`FMT EXIT:1`, slice-19 precedent),
  kept as evidence.
- GREEN attempt **49698162559**: e2e PASS + SELFTEST EXIT:1 with both CR
  legs green, but fmt `EXIT:1` on the carry-clamp line wrap — fixed verbatim
  from the diff, rerun below.
- Final run **49700917910** @ `ff66b245`: success — unit **111 passed**
  (was 110), clippy `-D warnings` EXIT:0, fmt EXIT:0, released launcher
  0.2.110 native-build `EXIT:0`, default e2e **PASS + EXIT:0**, inverted
  SELFTEST **FAIL + EXIT:1** (standing NS1 inversion; CR capacity inversions
  behind it). Verbatim:

  ```
    controller under the seeded-above config: Flux Controller at 59,100,30: 0/1200000 FE (network 10, limit 1200000 FE/t, priority 0, wants 0, t=3185)
  CONTROLLER-READOUT-ABOVE: with defaultLimit=1200000 still loaded, a fresh joined controller parsed capacity 1200000 FE and limit 1200000 FE/t exact — the frozen 800000 column would have printed 800000
    CONTROLLER-READOUT-BELOW: the same settled controller line parses capacity 400000 FE exact under the seeded-below config
  ```

  EC2/DC/DX/NC/SI legs green in the same run. Logs mirrored to
  `evidence/github-actions-probes/fluxnetworks/run-49700917910/` and copied
  to `evidence/fluxnetworks-e2e/e2e-topup-gh-{launcher,selftest}.log`.
  Root `.hmod` built bare-local ×2 byte-identical (`CMP_OK`, 200743 B,
  sha256 below, artefact only); `check` EXIT:0, `fits` `7ec3f5b made for`
  EXIT:0, `verify-sdk-package` 1/1 EXIT:0 (`topupslice/package.log`). No
  screenshots: harness has zero screenshot calls and the mirror carried no
  PNGs (parsed-state only, no visual claim).

### Coverage (slice-21 deviation 2, resolved)

| Family | State | Where |
|---|---|---|
| controller readout capacity, seeded below (400000) | **tested** | DX-C settled line parsed capacity 400000 exact (was 800000) |
| controller readout capacity, seeded above (1200000) | **tested** | CR-ABOVE fresh joined controller parsed `0/1200000 FE ... limit 1200000` exact |
| controller cycle capacity follows the seed | **same derivation, green in run** | `controller_at` now derives via `live_controller_capacity`; WC/WS/WP legs at default and DX-C settle green unchanged |
| controller carry energy clamp above the default | **unit derivation + code path** | `block_drops` clamp now `live_controller_capacity`; CB1/BK legs green at default in same run (no seeded-above break leg) |
| curios slots | `blocked(no-curio-surface)` re-gate next | unchanged row; see Next slice |

### Deviations (slice 22)

1. **The cycle capacity moved with the readout.** The gate asked to confirm
   no cycle accounting reads the readout capacity; it does not read the
   printed line, but `controller_at` fed the cycle the same frozen constant
   (clamping limit/buffer to 800000 in `Device::clamp`). Aligning it means a
   seeded-below controller's cycle limit now clamps to the seed (400000),
   exactly as plug/point already do via `device_from_energy`; seeded-above
   demand is no longer truncated at 800000 in cycle accounting either.
2. **Artefact cleanup:** hosted legs created no local export caches or
   native builds; deleted bare-local duplicates `/tmp/opencode/flux-topup-b1.hmod`
   (200743 B) and `ports/fluxnetworks/target/horizon-mod/fluxnetworks.hmod`
   (200743 B duplicate of the delivered root file). No `*.per-port` trees.

### Changelog for 0.2.22

> The flux controller readout now prints its live seeded buffer capacity,
> like its dynamic handler: under defaultLimit=400000 the parsed line reads
> capacity 400000 exact (not the frozen 800000), and under
> defaultLimit=1200000 a fresh joined controller reads 0/1200000 FE with
> limit 1200000 FE/t exact. The cycle member and the break-carry clamp read
> the same live derivation. Proven hosted (run 49700917910, released
> launcher 0.2.110, ROUTE_DECISION backend=github kind=full). Package
> 200743 B, sha256
> baffd9608d7f19edc31d55d2a06b3c7c2e42593c490dd1c47d03d33100d90240,
> verify-sdk-package 1/1, 111 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, verification-before-completion; BeautifulRust/rust-best-practices

Package: `fluxnetworks.hmod`, **200,743 B**, sha256
`baffd9608d7f19edc31d55d2a06b3c7c2e42593c490dd1c47d03d33100d90240`.

## Slice 23 — curios re-gate at 7ec3f5b: audit-close, still blocked (evidence-only, still 0.2.22)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110.
**Version unchanged: 0.2.22** (200,743 B, sha256
`baffd9608d7f19edc31d55d2a06b3c7c2e42593c490dd1c47d03d33100d90240`).
Class `content`, tier `machines`, licence MIT rank 0, unchanged.
No publishing in this slice (0.2.22 is on retained PR #2472; no behaviour
change to publish — evidence-only ruling).

### Gate first (upstream + pin surfaces per part, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/curios/gate.md` (+ `gate1.log`:
licence exit 0, dispatch exit 0 OURS, manifest/package re-measured 0.2.22 /
baffd960…, PR #2472 OPEN, main head 0.2.21, test branch @ `ff66b245`).

- **Upstream** (`SonarSonic/Flux-Networks` 1.21 @ `ea8b6e0`, shallow clone
  read this slice, deleted after the gate; jar
  `FluxNetworks-1.21.1-8.0.0.jar` carries `CuriosIntegration{,$FlatIterator}.class`
  and no curios data/tags — flux makes no item equippable itself):
  `WirelessType` CURIOS is ordinal 5 / bit 32; `FluxControllerHandler.java:164-166`
  adds the curios handler only when the bit is on **and**
  `FluxNetworks.isCuriosLoaded()`; `CuriosIntegration.java:25-38` flat-iterates
  **every** curios slot type's stacks via `CuriosApi.getCuriosInventory(player)`;
  `chargeItems` sends into non-empty stacks answering the item-energy
  capability. No distance rule.
- **Pin census — `blocked(no-curio-surface)`, precise form:** `PlaceProvider`
  (sdk `horizon-mod-vocab/src/block/item_place.rs:282-300`) answers only
  `stack/insert/extract(host, key)` and the key's meaning is provider-private
  (`:102-105`); there is no enumeration or listing method
  (`ItemsCapabilityProviders::place_provider(name)` is an exact-name hidden
  binding lookup). No curios provider is registered at this pin: the ledger's
  curios row is `library/not-needed` (planned accessory slots), the pin client
  registers only a test `backpack_fixture:back` provider
  (`native_menu_places.rs:640`), and no campaign port registers one.
- **`mod_slot_changed`/`mod_slot_will_change` — present, wrong direction:**
  fired by the slot-owning mod on its own writes ("the game does not know
  these slots", hooks docs); carrying holder/slot-string/index/stacks but no
  provider name or place key, and nothing fires them in a one-mod game. A
  notice is not a census.
- **Transfer to a located stack — expressible in isolation, unreachable:**
  `ItemPlace::Mod { provider, key }` + `ITEM_ENERGY` + generic `move_energy`
  (the slice-6/7 route) would work if provider+key were known; (1) is what
  blocks it. `NamedSlotGroup` (`curios:ring` examples) is storage-only:
  evaluators "only match vanilla group names today".
- Registering flux's own pseudo-curios provider was rejected at gate:
  upstream gates the branch on Curios being loaded, so inventing slots in a
  one-mod game would charge where upstream charges nothing.

### What changed

Nothing in the product: no source, content or manifest edit, so no bump and
no rebuild (package sha above re-measured at gate and again at close). This
section and the gate evidence are the deliverable; `notes.md` is not packed,
so the delivered bytes are unchanged. Standing hosted proof on the identical
bytes: run **49700917910** @ `ff66b245` (test branch head re-read at gate) —
111 tests, clippy/fmt/native-build EXIT:0, e2e PASS EXIT:0, SELFTEST
EXIT:1, WC/WS/WP/CR legs green in that run. No new hosted run: there are no
new bytes to prove, and re-running identical bytes would only re-spend the
same verdict.

### Coverage (curios row, re-dated)

| Family | State | Where |
|---|---|---|
| curios census (enumerate player's curios stacks) | `blocked(no-curio-surface)` at 7ec3f5b | gate: PlaceProvider has no enumeration (private-key stack/insert/extract only); no curios provider registered at pin |
| mod_slot_changed notices as a census substitute | not a census | gate: owner-fired notices, no provider/key, nothing fires them one-mod |
| charge a located curios stack | expressible, unreachable | gate: ItemPlace::Mod + ITEM_ENERGY route exists; blocked by the census row above |
| all other wireless classes | **tested, unchanged** | standing run 49700917910 (WC/WS/WP/CR green) |

### Deviations

1. **Evidence-only slice.** No behaviour changed against 0.2.22, so no bump
   and no publishing; the row stays blocked with a precise symbol instead of
   the slice-7 "only example strings" note — the surface grew (PlaceProvider,
   ItemPlace::Mod, mod-slot hooks) but the census half flux needs did not.
2. Artefact cleanup: nothing created (gate greps + clone deleted above);
   no local export caches, no `*.per-port`, no screenshot PNGs this slice.

Skills: superpowers/using-superpowers, test-driven-development, verification-before-completion; BeautifulRust/none (no Rust change)

Package: `fluxnetworks.hmod`, **200,743 B**, sha256
`baffd9608d7f19edc31d55d2a06b3c7c2e42593c490dd1c47d03d33100d90240`
(unchanged 0.2.22; audit-close slice, nothing to publish).

## Slice 24 — plug and point waterlog on placement into water (0.2.23)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110. **Version 0.2.23**
(verified unused vs registry main at gate — head 0.2.21 there, 0.2.22 on
retained PR #2472; this bump appends via the Update route). Class `content`,
tier `machines`, MIT rank 0. No publishing in this slice.

### Gate first (upstream set + pin surfaces per part, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/waterlog/gate.md` (+ `gate1.log`:
licence/dispatch exit 0, manifest/package re-measured 0.2.22/baffd960…, PR
#2472 OPEN). Upstream (`@ea8b6e0`, clone deleted after gate): only
`FluxPlugBlock`/`FluxPointBlock` extend `FluxConnectorBlock`
(`SimpleWaterloggedBlock`, `WATERLOGGED` default false,
`getStateForPlacement` reads the fluid at the clicked pos,
`getFluidState` answers water, `updateShape` schedules the water tick);
storages, controller and flux block do not. Jar blockstates carry no
waterlogged model variant. Pin parts, all present: declaration property
(engine marks fluid states from the property for skylight/content,
`mod_content.rs:1603-1606`); placement via the `state_for_placement` hook
(`BlockPart`, answered only for own blocks, fluid copied in the event);
water key cached from `Registrar::fluid_key` at register (mekanism washer
precedent — `LevelHost` cannot name a fluid).

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `placement_waterlogged(kind, in_water)` (plug/point only) + test `only_connectors_waterlog_on_placement` (RED first, below) |
| `src/lib.rs` | `WATER_KEY` cached at register; `DevicePart::state_for_placement` answers `waterlogged=true` for plug/point placed into water, leaves everything else to vanilla |
| `data/fluxnetworks/horizon/block/flux_{plug,point}.json` + `tools/carry_content.py` | `waterlogged` boolean in connector `state_properties` + `default_state` false (generator and shipped files; carry `--check` back to the 7 known loot DIFFs after the generator run reverted them — re-fixed to the 26.3 shape, recorded in-session) |
| `tools/e2e.sh` | WL legs after DX-C: `full_state`/`prop_of`/`wl_place` helpers; wet plug, dry plug, storage-in-water differential, break cell readback; SELFTEST inverts the parsed wet read |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.22 → **0.2.23**, description names waterlogged placement |

### TDD and ladder (hosted, ROUTE_DECISION backend=github kind=full)

RED run **49706034883**: unit `EXIT:101` (`E0425 placement_waterlogged`;
`waterlog/red-unit.log`). GREEN attempts kept: **49709242312** failed only
the WL dry leg (player teleported into the wet plug's cell — harness
geometry, wet leg already green with the exact upstream state string);
**49713638799** failed only break-restores-water (the deviation below).
Final run **49715875792** @ `839d722e`: success — unit **112 passed** (was
111), clippy/fmt/native-build (released 0.2.110) `EXIT:0`, e2e **PASS +
EXIT:0**, SELFTEST **FAIL + EXIT:1** (standing NS1 inversion; WL inversion
behind it). Verbatim:

```
  wet plug state: fluxnetworks:flux_plug[down=false,east=false,north=false,south=false,up=false,waterlogged=true,west=false]
  dry plug state: fluxnetworks:flux_plug[down=false,east=false,north=false,south=false,up=false,waterlogged=false,west=false]
  storage in water state: fluxnetworks:basic_flux_storage
WATERLOGGED-PLACEMENT: a plug player-placed into a water cell parsed waterlogged=true (full state read back), the same plug placed dry parsed waterlogged=false, and a basic storage player-placed into water carried no waterlogged property at all (parsed states)
  cell after breaking the wet plug: minecraft:air
```

Logs mirrored to `evidence/github-actions-probes/fluxnetworks/run-49715875792/`,
copies in `evidence/fluxnetworks-e2e/e2e-waterlog-gh-{launcher,selftest}.log`.
Root `.hmod` built bare-local ×2 byte-identical (`CMP_OK`): **202,176 B**,
sha256 below; `check`/`fits` (`7ec3f5b made for`) EXIT:0,
`verify-sdk-package` 1/1 (`waterlog/package.log`). No screenshots (harness
has none; parsed-state only). A GitHub secondary-rate-limit (403) delayed
the first GREEN dispatch ~30 minutes of sparse backoff (branch verified by
`git ls-remote`, dispatch then succeeded) — recorded, not a run failure.

### Coverage (slice-1 gap 6, placement half)

| Family | State | Where |
|---|---|---|
| plug placed into water starts waterlogged | **tested** | WL wet leg: parsed `waterlogged=true` full state |
| plug placed dry starts dry | **tested** | WL dry leg: parsed `waterlogged=false` |
| storage/controller not waterloggable | **tested** (storage) | WL: basic storage in water carries no waterlogged property |
| placement rule (connectors only) | **unit-tested** | `only_connectors_waterlog_on_placement` (112 tests) |
| break leaves water / bucket drain / water rendering inside | `blocked(facts-fluid-flag)` | deviation below; break leg reads air |

### Deviations

1. **Fluid behaviours beyond placement are blocked at the pin.**
   Breaking the wet plug leaves `minecraft:air` where upstream leaves water
   (measured, WL break leg). Root cause cited at gate: a mod block's facts
   row is cloned from its template (`mod_content.rs` `states()`), and the
   `has_fluid` the content loader computes from the `waterlogged=true`
   property feeds only skylight (`:1871-1872`), never `facts.fluid` — so
   `fluid_at` reads empty, destroy replacement is air
   (`level/update.rs` `destroy_block` → `legacy_block`), bucket pickup
   additionally needs the `SimpleWaterlogged` template-class interface
   (`fluids.rs` `plan_pickup_block`), and no water renders inside the
   block. Switching plug/point to a SimpleWaterlogged template was
   rejected at gate: it drags that template's class behaviours and extra
   state properties (facing/open/…) along. The placement state — the
   brief's required proof and upstream's `getStateForPlacement` rule — is
   exact; the rest is `blocked(facts-fluid-flag)` until the content loader
   derives facts fluid from declared properties.
2. **Flowing water**: placement accepts the `minecraft:water` key at any
   amount (engine reports flowing under the water key); upstream compares
   fluid type. Only a source-water cell is asserted in game.
3. Artefact cleanup: hosted-only legs created no export caches/native
   builds; deleted bare-local duplicates `/tmp/opencode/flux-water-b1.hmod`
   (202176 B) and `ports/fluxnetworks/target/horizon-mod/fluxnetworks.hmod`
   (202176 B duplicate; root copy kept). No `*.per-port` trees.

### Changelog for 0.2.23

> A flux plug or point placed into water now starts waterlogged, as
> upstream's FluxConnectorBlock.getStateForPlacement sets it: the parsed
> state reads waterlogged=true in a water cell and false dry, while
> storages (not connectors upstream) carry no such property. Proven hosted
> (run 49715875792, released launcher 0.2.110). Breaking a waterlogged
> connector still leaves air instead of water at this pin (the engine
> derives a mod block's fluid state from its template facts row; recorded
> blocked(facts-fluid-flag)). Package 202176 B, sha256
> f027c64ada7e687ac6b7a2337e7b1adb2814539b36b3b5aa4af0678dfbdbcd5f,
> verify-sdk-package 1/1, 112 tests.

Skills: superpowers/using-superpowers, test-driven-development, verification-before-completion; BeautifulRust/rust-best-practices

Package: `fluxnetworks.hmod`, **202,176 B**, sha256
`f027c64ada7e687ac6b7a2337e7b1adb2814539b36b3b5aa4af0678dfbdbcd5f`.

## Slice 25 — connection booleans recompute on neighbour change (0.2.24)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110. **Version 0.2.24**
(verified unused at gate: main head 0.2.22 after PR #2472 merged, 0.2.23 on
retained PR #2496; orchestrator appends). Class `content`, tier `machines`,
MIT rank 0. No publishing in this slice.

### Gate first (upstream rule + pin surfaces per part, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/connections/gate.md` (+
`gate1.log`: licence/dispatch exit 0, package re-measured 0.2.23/f027c64a…).
Upstream (`@ea8b6e0`, clone deleted after gate): `SIDES_CONNECTED` in
`get3DDataValue` order; connected iff neighbour BE exists, is not removed,
is not an `IFluxDevice`, is not blacklisted, and answers the energy
capability through the opposite side (`EnergyUtils.getConnector`);
recomputed on first tick and on neighbour/block-entity changes; written
back only when the mask moves. Pin parts: the `neighbor_changed` hook
exists on `BlockPart` but its `LevelTicksHost` can neither read
capabilities nor write state — so it queues dirty `(dimension-name, pos)`
and the existing `ServerHost` level pass recomputes (bibliocraft/
createaddition queue precedent); first-seen connectors always recompute
(upstream `onFirstTick` equivalent, covering placement and reload);
writeback via canonical state string (preserves `waterlogged`).

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `SIDE_PROPERTIES` (3D order), `side_connected(capability, blacklisted, same_network_device)`, `connection_mask` + test `connection_sides_follow_the_connector_rule` (RED first, below) |
| `src/lib.rs` | `DevicePart::neighbor_changed` queues dirty; level pass drains dirty/first-seen connectors and `refresh_connections` rewrites the six booleans only on mask change (`CLIENTS` flag); network assignment queues self+neighbours (membership changes fire no neighbour event); sets cleared at `world_lifecycle` and pruned to live connectors per pass |
| `tools/e2e.sh` | CN legs after WL: `cn_poll` helper; alone/foreign/same-network/unlinked/broken neighbour sequence on one plug, west+down false throughout; SELFTEST inverts the final parsed east |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.23 → **0.2.24**, description names connection arms |

### TDD and ladder (hosted, ROUTE_DECISION backend=github kind=full)

RED run **49721381760**: unit `EXIT:101` (`E0425 SIDE_PROPERTIES/side_connected`;
`connections/red-unit.log`). Attempts kept: **49723935053** compile errors
(HashSet non-const static, `LevelKey`≠`DimensionKey`, `ServerHost` lacks
state-property accessors — fixed via LazyLock sets keyed by dimension name
and state-string rewrite); **49725125228** clippy `type_complexity` +
CN-same-network stale (membership write fires no neighbour event — fixed
by queueing on assignment, clippy by a type alias); **49728642609** CN
unlink step (`join_network -1` helper reads `none` ≠ `-1` — harness fix,
raw command). Final run **49730738095** @ `a3b11ac2` (then the unlink fix):
success — unit **113 passed** (was 112), clippy/fmt/native-build (released
0.2.110) `EXIT:0`, e2e **PASS + EXIT:0**, SELFTEST **FAIL + EXIT:1**
(standing NS1 inversion; CN inversion behind it). Verbatim:

```
  alone: fluxnetworks:flux_plug[down=false,east=false,north=false,south=false,up=false,waterlogged=false,west=false]
  foreign neighbour: fluxnetworks:flux_plug[down=false,east=true,north=false,south=false,up=false,waterlogged=false,west=false]
  same network: fluxnetworks:flux_plug[down=false,east=false,north=false,south=false,up=false,waterlogged=false,west=false]
  neighbour broken: fluxnetworks:flux_plug[down=false,east=false,north=false,south=false,up=false,waterlogged=false,west=false]
CONNECTIONS: a joined plug parsed east=false alone, east=true once a foreign (unlinked) herculean storage stood east, east=false again when that storage joined the plug's own network 91, east=true when unlinked, and east=false after the neighbour was broken (all full-state parsed, west/down false throughout)
```

WL waterlogged legs green in the same run. Logs mirrored to
`evidence/github-actions-probes/fluxnetworks/run-49730738095/`, copies in
`evidence/fluxnetworks-e2e/e2e-connections-gh-{launcher,selftest}.log`.
Root `.hmod` built bare-local ×2 byte-identical (`CMP_OK`): **205,127 B**,
sha256 below; `check`/`fits` (`7ec3f5b made for`) EXIT:0,
`verify-sdk-package` 1/1 (`connections/package.log`). No screenshots
(harness has none; parsed-state only, no visual claim).

### Coverage (slice-1 gap 5, boolean half)

| Family | State | Where |
|---|---|---|
| connected side arms (foreign energy neighbour) | **tested** | CN foreign + unlinked legs: east=true parsed |
| no arm toward air / stone floor / own-network device | **tested** | CN alone, west/down false, same-network leg |
| neighbour break disarms | **tested** | CN broken leg: east=false parsed after setblock air |
| membership change recomputes | **tested** | CN join-to-91 and unlink legs |
| connection rule (capability/blacklist/same-network) | **unit-tested** | `connection_sides_follow_the_connector_rule` (113 tests) |
| collision/outline arms from booleans | **not ported** | upstream `getShape` reads the booleans; this port keeps the static centre box (slice-1 deviation stands) — next slice |

### Deviations

1. **Other-network devices arm; upstream's never do.** Upstream's
   `getConnector` returns null for *every* `IFluxDevice`, so a plug beside
   any flux device shows no arm. This port's slice-1 rule treats a device
   of another network as an outside energy block, and the boolean follows
   the port's own transfer scan for consistency (arm ⇔ this port would
   pull/push through that face). Same-network devices disarm in both.
2. **Recompute timing.** Upstream recomputes in `neighborChanged` itself;
   here the hook only queues and the next level pass (same tick, queued
   devices tick before `level_tick_post`) rewrites. Observable state is
   identical outside that sub-tick window; first-seen recompute covers
   placement/reload where no neighbour event fires.
3. Artefact cleanup: hosted-only legs created no export caches/native
   builds; deleted bare-local duplicates `/tmp/opencode/flux-conn-b1.hmod`
   (205127 B) and `ports/fluxnetworks/target/horizon-mod/fluxnetworks.hmod`
   (205127 B duplicate; root copy kept). No `*.per-port` trees.

### Changelog for 0.2.24

> A flux plug or point now arms toward neighbours that answer its energy
> side: the six connection booleans recompute when a neighbour is placed,
> broken or reassigned to another network, parsed exact in game (east=true
> toward a foreign storage, false toward air, the stone floor, its own
> network, and after the neighbour breaks). Proven hosted (run
> 49730738095, released launcher 0.2.110). Collision shapes stay the static
> centre box. Package 205127 B, sha256
> b13a11a8910a425981c5d925207a9af1c8890c7ee743da222197f40f7198e1ee,
> verify-sdk-package 1/1, 113 tests.

Skills: superpowers/using-superpowers, test-driven-development, verification-before-completion; BeautifulRust/rust-best-practices

Package: `fluxnetworks.hmod`, **205,127 B**, sha256
`b13a11a8910a425981c5d925207a9af1c8890c7ee743da222197f40f7198e1ee`.

## Slice 26 — collision/outline arms keyed by the connection booleans (0.2.25)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110. **Version 0.2.25**
(verified unused at gate: main head 0.2.23 after PR #2496 merged, 0.2.24 the
port's unpublished head; orchestrator appends). Class `content`, tier
`machines`, MIT rank 0. No publishing in this slice.

### Gate first (upstream rule + pin surfaces per part, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/arms/gate.md` (+ `gate1.log`:
licence MIT exit 0, dispatch OURS exit 0, manifest re-measured 0.2.24 /
`b13a11a8…` 205,127 B, PR #2496 MERGED with main head 0.2.23). The connections
report's next-slice line, verbatim
(`var/migration/slice-fluxnetworks-connections.md`):

> Connection shape arms (FluxShapes per-face boxes keyed by booleans; gate
> declaration shape-by-combo support; offscreen screenshot read-open vs parsed
> east + collision probe). Full text notes.md ## Next slice.

and Slice 25's deviation 1, verbatim:

> **Other-network devices arm; upstream's never do.** Upstream's
> `getConnector` returns null for *every* `IFluxDevice`, so a plug beside
> any flux device shows no arm. This port's slice-1 rule treats a device
> of another network as an outside energy block, and the boolean follows
> the port's own transfer scan for consistency (arm ⇔ this port would
> pull/push through that face). Same-network devices disarm in both.

Upstream (`@ea8b6e0`, clone deleted after the gate): `FluxPlugBlock.getShape`
(the point is identical) is the centre voxel OR, per connected side,
`FluxShapes.CONNECTORS_ROTATED_VOXELS[dir3D]`; `FluxShapes` rotates one DOWN
base per direction; the single `getShape` serves **outline and collision**.
Pin surfaces per part, measured PRESENT at 7ec3f5b: `BlockShapes` with an
ordered `properties` tuple (`content_declarations.rs:94-100`), both `shapes`
and `collision_shapes` channels (`:208-210`), the item-drop collision probe
(bibliocraft precedent) and the offscreen screenshot export
(`template-pipeline.yml:488-548`). The engine resolves a state's tuple in the
**declared** order (`mod_content.rs:655`, `horizon-mod-package/src/content.rs:274-304`),
so the block's alphabetical `state_properties` order does not matter. Verdict:
implement centre+arms in both channels for plug and point.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `arm_boxes(side)` (cable + plate per side, DOWN base rotated) + test `connection_arms_match_flux_shapes` |
| `tools/carry_content.py` | `connector_shape_table(centre)` generates the 64-tuple table for all six booleans (centre plus each connected side's two boxes), emitted as both `shapes` and `collision_shapes` |
| `data/fluxnetworks/horizon/block/flux_plug.json`, `flux_point.json` | regenerated: `shapes` + 64-tuple `collision_shapes` (0.2.24 had the static centre only) |
| `tools/e2e.sh` | AR leg rewritten: a foreign flux plug east (partial shape), a stone dropped from y=101.0 above every box, armed rest asserted at the east plate top 100.6875, disarmed face at the floor 100.0 |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.24 -> **0.2.25** |

### TDD, and the AR probe diagnosis

RED hosted **49734437213**: unit `EXIT:101` (`E0425 cannot find function
arm_boxes`, `arms/red-unit.log`). Then arm_boxes + the generator: ladder **114
passed** (was 113; hosted 49737463366), whose e2e failed the AR leg
(`stone over the east arm rests at "none"`). The cause was investigated in the
pin's engine, not guessed:

- The 0.2.24-era probe summoned the stone at y=100.3, **inside** the union of
  the arm's cable+plate boxes and the full-cube storage east of it (an item
  box is 0.25 wide). `ItemEntity::inside_block` (`entities/item_no_physics.rs:13`)
  then turns physics off every tick, and the escape push
  (`Entity.moveTowardsClosestSpace`, `entities.rs:691,1554`) oscillates against
  the storage's 0.025 face sliver, so the item falls **through** the world;
  `ctl entities RADIUS` filters by 3D distance from the player
  (`game/runtime/agent/mod.rs:777`), so the probe read none.
- Even dropped from above, a 0.25-wide item can never rest on the **cable** top
  (100.5625): over the east arm its footprint always overlaps the centre box
  (top 100.75) or the plate (top 100.6875) — the cable's 5/16 ledge is narrower
  than the item. The reachable arm-only surface is the **plate top 100.6875**.

Fix, harness only (the shape table was verified correct against `arm_boxes`):
the probe's east neighbour is a foreign flux plug (partial shape), the stone
drops from y=101.0 (above every box), the armed band is 100.65..100.72, jq
prints raw (`-r`), and the diagnostic item list goes to stderr. Intermediate
attempt **49768500522** failed because that echo was captured into `ar_y` by
the command substitution (kept in the record, not hidden).

### Hosted proof (gh-slice, ROUTE_DECISION backend=github kind=full)

Final green **49771428945** on `test/github-actions-fluxnetworks` @ `a0e0325`:
ladder `EXIT:0` (unit **114 passed**, clippy/fmt/native-build released 0.2.110
`EXIT:0`), e2e **PASS + EXIT:0**, SELFTEST **FAIL + EXIT:1**
(`SELFTEST inverted-networkscap-first`). Verbatim:

```
  items near the arm (east=true): {"tracked":{"items":12,"mobs":58,"orbs":0},"items":[...,{"pos":[65.9,100.6875,34.5],"item":"minecraft:stone"},...]}
  stone over the east arm rests at y=100.6875 (east plate top 100.6875; centre top 100.75 and cable top 100.5625 cannot be the rest surface over the arm strip, floor 100.0)
  items near the arm (east=false): {"tracked":{"items":12,"mobs":57,"orbs":0},"items":[{"pos":[65.9,100.0,34.5],"item":"minecraft:stone"},...]}
  stone over the disarmed east face rests at y=100.0 (floor 100.0)
ARMS: a stone dropped over the plug's east arm strip rested at y=100.6875 on the east plate top (band 100.65..100.72, parsed entity position) with east=true, and fell to the floor at y=100.0 (<100.30) once the neighbour broke and east parsed false; offscreen screenshot captured in the same run
```

Logs mirrored to
`evidence/github-actions-probes/fluxnetworks/run-49771428945/`; the SELFTEST
leg's `EXIT:1` is in `e2e-selftest.log`.

Screenshots: `arms.png` was exported by the three runs and mirrored
(`shots-<runid>/`, sha256 `a1b00710…`, `707f26af…`, `782549b8…`), then deleted
locally after hashing. No visual verdict is claimed in this session (no image
perception); the parsed entity positions are the evidence. The carried
multipart blockstate already maps `flux_connection` onto the same six
booleans, so the rendered arm follows the state without code.

### Coverage (slice-1 gap 5, shapes half)

| Family | State | Where |
|---|---|---|
| collision/outline arms from the booleans | **tested** | AR armed: parsed item at [65.9,100.6875,34.5] = east plate top; disarmed: [65.9,100.0,34.5] floor |
| 64-tuple shape table per state | **unit-tested, all tuples consumed** | `connection_arms_match_flux_shapes` (114 tests); the engine's used-set check rejects an unknown tuple |
| centre box | **tested** | CN legs (west/down false) |
| arm model rendering | **carried, not visually verified** | multipart `flux_connection` keyed on the same booleans; frame hashed, not read |

### Deviations

1. The probe proves the **plate** top, not the cable top: a 0.25-wide item over the arm strip cannot avoid the centre box or the plate (measured geometry, above). Both boxes are in the same declared shape, and outline == collision upstream, so the arm union is what is proven.
2. The screenshot was exported and hashed but not visually read in this session: no visual claim is made.
3. Artefact cleanup: the build outputs and duplicate package copies (`/tmp/opencode/flux-arms-b{1,2}.hmod`, 209,873 B each; `target/horizon-mod/fluxnetworks.hmod`) and the three hashed shot PNGs were deleted; the delivered root package was kept.

### Changelog for 0.2.25

> The connector collision and outline now follow the six connection
> booleans: plug and point declare all 64 state tuples, each the centre box
> plus the cable and plate boxes of every connected side (the FluxShapes
> rotation pinned by a runtime test). In game a stone dropped over the armed
> east face rests on the arm at y=100.6875 and falls to the floor at y=100.0
> once the neighbour breaks. Package 209873 B, sha256 d1a71d56..., check and
> fits exit 0, verify-sdk-package 1/1, 114 tests.

Skills: superpowers/using-superpowers, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Package: `fluxnetworks.hmod`, **209,873 B**, sha256
`d1a71d569b2f32749e4535e5056b3a996eaf3c73300fd120f98539b1c206d13e`.

## Slice 27 — the controller's network statistics (0.2.26)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110. **Version 0.2.26**
(verified unused at gate: registry `main` head is 0.2.25 via
`gh api repos/horizon-rust/horizon-mods/contents/mods/fluxnetworks.toml`, 25
records newest first; no open fluxnetworks PR; manifest already at the pin, so no
recut). Class `content`, tier `machines`, licence MIT rank 0, unchanged.

### Gate first (upstream semantics + pin surfaces per part, before any edit)

The scoped goal is this file's tail `## Next slice` before this slice, verbatim:

> Controller network statistics (slice-1 notes: "the Controller's network
> statistics and wireless charging are a later slice" — charging landed in slice
> 6, the statistics did not). It fits the `machines` tier: the controller already
> has a block entity and a readout line, and the network pass already accounts
> every transfer (`pulled`/`pushed`). In-game assertion: build one source, plug,
> point and receiver on one network, run one transfer window, then
> `ctl chat "/fluxnetworks info <controller pos>"` and assert the parsed
> statistics columns equal the measured source loss and receiver gain (e.g.
> 120000 FE/t over the same window), with a second network's controller showing
> 0; SELFTEST inverts the parsed total. CN/WL/AR legs stay green in the same run.

Licence/dispatch gates exit 0 (MIT dispatchable; OURS on main -> Update route).
Upstream (`SonarSonic/Flux-Networks` 1.21 @ `ea8b6e0`, shallow clone read this
slice, deleted after the gate): `NetworkStatistics` is per network and refreshed
on the network tick — every 5 ticks it samples each non-storage plug's and
point's `TransferHandler.getChange()` (`mReceived` for a plug,
`-sendToConsumers` for a point, the controller's send included), every 20 ticks
it publishes `energyInput`/`energyOutput` (the four-sample average, FE/t) and
recounts `fluxPlugCount`/`fluxPointCount`/`fluxControllerCount`/`fluxStorageCount`
plus `totalBuffer` (non-storage buffers) and `totalEnergy` (storage buffers).
`averageTickMicro` is a wall-clock profile and `energyChange` a 6-entry history
chart: both feed the client statistics tab only. Pin per part at 7ec3f5b: the
per-network accounting needs **no** pin surface (the level pass already computes
`pulled`/`pushed`), the controller readout is this port's own command line, and
the window clock is `LevelRef::game_time` (the readout's `t=`). Verdict:
expressible; nothing `blocked(<symbol>)`. Curios stays
`blocked(no-curio-surface)` (not retried).

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `STATS_WINDOW` (20), `NetworkStatistics` (`record_tick` sums every tick's moves and publishes the average when the window closes; `record_output` folds a wireless send; `census` recounts kinds and buffer/storage sums, replacing the previous census) — 4 tests |
| `src/lib.rs` | `BoundedLimiter` generalised to `BoundedMap<K, V>` (the limiter keeps its `i32` alias); a `NETWORK_STATS` table keyed `(level, network)` and bounded exactly as the limiter, cleared at `world_lifecycle`; `run_network` records each network's external pulls/pushes per tick and its census (also for a lone member, whose window still advances); `note_output` folds the controller's wireless sends into the window; `controller_status_line` prints the statistics columns before `t=` (which stays last) and `readout` passes its network's table row — 1 glue test |
| `tools/e2e.sh` | `stat_field`/`near` helpers; STATISTICS phase (controller joined to the transfer network; parsed `in=`/`out=` within 24000 FE/t of the independently measured source-loss/receiver-gain rate; counts exact; SELFTEST inverts the parsed total), CENSUS phase (receiver full so nothing moves; summed buffer equals the three member reads exact, stored 0), SECOND-NETWORK phase (fresh network 777: in=out=0, stored=500000 = its storage) |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.25 -> **0.2.26**, description names the statistics |

### TDD and ladder (hosted via gh-slice.sh; route quoted per run)

- RED run **4c32a30e** (Circle, pipeline 24): unit `EXIT:101`, 6 errors
  (`E0425 STATS_WINDOW` x2, `E0433 NetworkStatistics` x3, `E0061` controller
  line arity) while the unchanged e2e still passed on the old behaviour.
- Attempt **89a6c523** failed compiling: `E0106` missing lifetime on
  `census_rows` (fixed with a named lifetime). Attempt **cbc0b102** failed:
  `E0308` argument order in the new glue test (swapped). Both kept in
  `ports/_shared/evidence/github-actions-probes/fluxnetworks/run-<id>/`.
- Final green **49853656697** @ `d6b01c1b`, `ROUTE_DECISION backend=github kind=full`:
  ladder `EXIT:0` (unit **119 passed**, was 114; fmt `EXIT:0`, clippy `EXIT:0`),
  released launcher 0.2.110 native-build `EXIT:0`
  (`native-7ec3f5b-f552972b17f6 built and selected`), e2e **PASS + EXIT:0**,
  inverted SELFTEST **FAIL + EXIT:1** (`SELFTEST inverted-networkscap-first`,
  the standing earliest inversion; the statistics inversion sits behind it).

Verbatim from the default leg:

```
  controller: Flux Controller at 2,100,2: 0/800000 FE (network 1, limit 800000 FE/t, priority 0, wants 0, stats in=120000 out=120000 plugs=1 points=1 controllers=1 storages=0 buffer=0 stored=0, t=4552)
  measured: in 120000 FE/t (source -5160000 in 43 ticks), out 120000 FE/t (receiver +5040000 in 42 ticks)
STATISTICS: the controller of the transfer network parsed in=120000 out=120000 FE/t (measured 120000/120000 over its own windows) and the census 1 plug, 1 point, 1 controller, 0 storages
CENSUS: with the network frozen, the controller's summed buffer parsed exactly the three member buffers (120000 FE), stored 0, one plug and one point
SECOND-NETWORK: the controller of the idle network parsed in=0 out=0 with stored=500000 FE (its storage), while the transfer network's controller parsed in=120000 out=120000 FE/t
```

Package built twice byte-identical and delivered to the port root: **212,674 B**,
sha256 `42237ba7716517b74089bfa526817c4134f76dfd8423998b28b2a9dcdfb1b752`,
135 entries, no packed `Cargo.lock`, version-inside 0.2.26; `check` exit 0 and
`fits` against the pin `7ec3f5b made for` exit 0; `verify-sdk-package.py`
**1/1** (its tests/clippy/check/fits rows read older evidence logs; the 119 count
and this slice's green are hosted run 49853656697).

### Coverage (the statistics family, per part)

| Family | State | Where |
|---|---|---|
| `energyInput`/`energyOutput` per network, averaged | **tested** | STATISTICS: parsed 120000/120000 FE/t vs measured 120000/120000 (source loss, receiver gain) |
| device counts (plug/point/controller/storage) | **tested** | parsed 1/1/1/0 on the transfer network |
| `totalBuffer` (non-storage buffers) | **tested** | CENSUS: parsed 120000 = plug + point + controller reads exact |
| `totalEnergy` (storage buffers) | **tested** | SECOND-NETWORK: parsed stored=500000 = its storage's loaded buffer; CENSUS stored=0 with no storage |
| a second network's figures are its own | **tested** | SECOND-NETWORK: in=0 out=0 while the transfer network reads 120000/120000 |
| window rule (publish at 20 ticks, fresh window after), census replacement, wireless-send fold | **unit-tested** | 4 runtime tests (119 total) |
| wireless sends counted into `energyOutput` | **unit-tested path, not isolated in game** | `a_wireless_send_folds_into_the_open_window`; the STAT window has no wireless activity |
| `averageTickMicro` (wall-clock profile of the pass) | **not ported** | it is a timing figure whose only consumer is the client statistics tab (unported); no deterministic in-game assertion exists |
| `energyChange` history and the statistics tab screen | **not ported** | client GUI data/screen; the machines tier's client half was not attempted |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **Every tick is averaged, upstream samples four instants.** Upstream adds the
   instantaneous change at ticks 0/5/10/15 and divides by four; this port sums
   every tick's exact moves and divides by 20. Same statistic, the exact
   average instead of a four-sample approximation.
2. **The census refreshes every pass, not every 20 ticks.** It reads the
   members' already-loaded buffers, so it is cheap; upstream's values only
   differ with membership or buffer changes anyway.
3. **Counts are per kind directly.** Upstream subtracts storages from its plug
   and point lists because storages register as both; the printed numbers are
   the same.
4. **`averageTickMicro` is not ported** (row above): a wall-clock profile of the
   pass with no deterministic assertion, consumed by the unported client tab.
5. **`energyChange` is not ported** (row above): six 100-tick averages for the
   client chart.
6. **The statistics table is FIFO-bounded at 256 networks and cleared at a
   world lifecycle**, exactly as the limiter it sits beside (a forgotten network
   restarts from zero).
7. **No visual claim:** the harness captures no frames; everything above is a
   parsed `ctl` value.

No upstream defect was found in this slice.

### Changelog for 0.2.26

> The controller's network statistics land: each network keeps upstream's
> NetworkStatistics figures (average FE/t received by plugs and sent by points
> over a 20-tick window, plug/point/controller/storage counts, summed device
> buffers and storage energy) and the controller readout prints them. Proven
> hosted (run 49853656697, released launcher 0.2.110): the transfer network's
> controller parsed in=120000 out=120000 FE/t against an independently measured
> 120000/120000 (source loss and receiver gain), the census parsed 1/1/1/0, a
> frozen network's summed buffer equalled its three member reads exactly, and a
> second network's controller read in=0 out=0 with stored=500000 FE while its
> storage held that. Package 212674 B, sha256
> 42237ba7716517b74089bfa526817c4134f76dfd8423998b28b2a9dcdfb1b752,
> check and fits exit 0, verify-sdk-package 1/1, 119 tests.

## Slice 28 — the rendered arm frames, captured and hashed (evidence-only, still 0.2.26)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110. **Version stays
0.2.26**: the slice is evidence-only (harness capture, no product change), so
the delivered package is unchanged and re-verified twice byte-identical. Class
`content`, tier `machines` (the client-half frame capture the tier allows), MIT
rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`: *"Arm model
rendering, verified visually (slice 26 coverage row: "arm model rendering |
carried, not visually verified | multipart `flux_connection` keyed on the same
booleans; frame hashed, not read"). … In-game assertion: `ctl screenshot` in the
same e2e run, the parsed plug state `east=true` beside the arm, `east=false`
after the break, and the read-open verdict recorded as text with both sha256
hashes before the PNGs are deleted."*

This is a respawned session: the interrupted session had already landed the
harness phase and the hosted runs. Adopted finish-only (nothing re-run): the VZ
phase in `tools/e2e.sh` (branch sha256 `9285302d…` = the port's), the hosted
red/green runs below, and the frame pixel analysis. What was missing is the
read-open verdict and the records.

### Gate first

- `licence-gate.py fluxnetworks` -> `MIT status=ported -> dispatchable` exit 0;
  `dispatch-gate.py fluxnetworks` -> `OURS on main -> publish an Update, never
  an Add` exit 0; `precheck-mod.py` -> `DO NOT DISPATCH` (already ported -
  continuation, expected).
- Registry state: the interrupted session's gate (19:51) quoted main head
  **0.2.25** with PR **#2635 OPEN**. Re-checked in this session: **#2635 is
  MERGED** (`mergedAt 2026-12-16T18:30:18Z`) and main's entry head reads
  **0.2.26** (contents API read before the secondary rate limit); `gh pr list
  --search fluxnetworks --state open` -> empty. **0.2.27 is unused** (newest-first
  head is 0.2.26 and no open PR adds anything); this slice publishes nothing.
- Manifest re-measured: 0.2.26, `horizon = 7ec3f5b…`, `mixins = e59da90…`
  (already the campaign pin, no recut). Delivered package: **212,674 B**,
  sha256 `42237ba7716517b74089bfa526817c4134f76dfd8423998b28b2a9dcdfb1b752`.
- Author repo `AdLf0208/flux_networks`, branch `test/github-actions-fluxnetworks`
  @ `3e740a1`; the branch's `tools/e2e.sh` is byte-identical to the port's
  (`9285302d…`), so the evidence corresponds to the current harness bytes.
- Upstream: `FluxPlugBlock.getShape`/`FluxShapes` at `ea8b6e0` (read in the
  slice-26 gate; clone deleted). The carried multipart `flux_connection`
  blockstate keys the connector model on the same six booleans the shape table
  uses. Clean-room analysis only; no Java copied, no jar decompiled.

### What changed (harness only, no product bytes)

`tools/e2e.sh`, one VZ phase inside the same default e2e leg: a floating
`flux_plug` at 71,102,34 with a foreign `herculean_flux_storage` east, the
camera on the arena strip at 68.5,100,34.5 (the measured sight line runs from
below, since at ground level the plug's own centre box hides the east arm from
the west and the neighbour cube from the east). Three `ctl screenshot` frames:
armed (`east=true`), disarmed after both devices join one network
(`east=false`, same block, same camera - the pure arm differential), and
post-break (`east=false`). The phase asserts each file is non-empty and the
three sha256 pairwise differ, prints all three; `SELFTEST=1` inverts it (a
matching armed/disarmed pair would pass the normal check and is made to fail).
No `src/`, manifest or version change: `horizon-mod.toml` and the package bytes
are the delivered 0.2.26.

### TDD: red first, hosted

- First attempt was Circle (pipeline **7149ac0d**): ladder job success (119
  tests, EXIT:0), e2e job FAILED 49 s at the template setup step `Pin facts /
  e2e root layout / env file for later steps` with `/bin/bash: line 20:
  E2E_HOME: unbound variable` - the template's own setup, not the slice - so it
  was re-dispatched `--backend github` on the same branch.
- RED hosted **49866304205** @ `5de290e` (assertion-only commit, no capture;
  `ROUTE_DECISION backend=github kind=full override=--backend`): ladder green
  (fmt/test/clippy, 119 tests `EXIT:0`), e2e **FAIL + EXIT:1** at
  `FAIL: no arm-up frame was written to
  /home/runner/work/flux_networks/flux_networks/e2e-shots/arm-east-true.png`
  (the VZ rig armed east=true then broke to east=false, both parsed polls
  passed; the missing frame was the red).

### Hosted proof (green)

`ROUTE_DECISION backend=github kind=full run=49887920852` (route said github,
GH core 96%; no override needed this time). Ladder `EXIT:0`: fmt `EXIT:0`,
clippy `EXIT:0`, unit `EXIT:0` (**119 passed**), native build on the released
launcher 0.2.110 `EXIT:0` (`native-7ec3f5b-f552972b17f6 built and selected`).
e2e **PASS + EXIT:0**; inverted SELFTEST **FAIL + EXIT:1**
(`SELFTEST inverted-networkscap-first`). Verbatim VZ lines:

```
  parsed before: fluxnetworks:flux_plug[down=false,east=true,north=false,south=false,up=false,waterlogged=false,west=false]
  parsed disarmed: fluxnetworks:flux_plug[down=false,east=false,north=false,south=false,up=false,waterlogged=false,west=false]
  parsed after: fluxnetworks:flux_plug[down=false,east=false,north=false,south=false,up=false,waterlogged=false,west=false]
  arm frames: east=true 89d797e0880e249d85b43a17ed9fd6990fdf95f913472c208feda3ee70da74ac, disarmed 5460a7af022bd1f4f49849825c39ad261c6840ccdd8b81fe7bd8f6853c43e792, post-break 0f3db5c0a71660af2ab8a6e2dee415dff6bcec2d78a94458dff1fd2629c4ec55
```

Earlier green **49878404363** proved the two-frame form (armed vs post-break);
49887920852 is the final three-frame head on the current branch bytes.

### The frames: what was and was not read-open

The `e2e-shots-49887920852` artifact was downloaded; the three PNGs are
1280x720 and their sha256 match the log's printed values exactly (above). A
`read` of `arm-east-true.png` returned the image to the tool layer but this
agent cannot visually interpret image content, so **no visual verdict can be
honestly recorded**. Pixel corroboration only (`frame_analysis.py` re-run over
the three frames, text output, no PNGs kept): armed -> disarmed changed 95,559
px, bbox (0,330,1279,719), 52,391 of them matching the `flux_plug_on` texture
palette; disarmed -> post-break changed 92,054 px, bbox (12,325,914,710),
60,175 matching. That is a deterministic diff, not sight: it cannot tell "the
arm" from any other changed plate pixel, so it is not a verdict and is not
claimed as one. The fail-capable part of the slice remains the parsed booleans
(armed true, same-network false, post-break false), the post-break differential
and the inverted SELFTEST `EXIT:1`.

Visual: headless (vision unavailable to this agent: the three exported PNGs cannot be visually interpreted), no frames, no visual claim

CI: backend=github (ROUTE_DECISION backend=github kind=full run=49887920852); first tried circle -> failed: E2E_HOME: unbound variable (pipeline 7149ac0d); fallback github

### Coverage

| Family | State | Where |
|---|---|---|
| arm model rendering | **carried; frames captured and hashed, not read-open** (agent without vision) | VZ phase: three distinct sha256 with parsed east=true/false/false; pixel diff is corroboration only |
| connection booleans and collision arms | tested for the east face | ARMS probe (stone rests on the plate top 100.6875, floor 100.0 when disarmed) |

### Upstream defect check

None found: the parsed booleans (true beside a foreign storage, false when both
devices share a network, false after the break) and three distinct frame hashes
are consistent with the carried multipart model. No frame was visually
inspected, so no visual contradiction can be claimed either way.

### Deviations

1. **No visual verdict.** The agent cannot read images; the frames are
   evidence of a captured differential, not of what is rendered. A future
   slice on a vision-capable agent can read-open these same artifact bytes.
2. **CONTENT.md is absent from the author repo.** `gh-slice.sh prepare` copies
   only `Cargo.toml horizon-mod.toml src assets data tools .cargo`, and the
   brief forbids touching `main` or the branch outside the pipeline, so adding
   it needs an owner decision, not a push from here. README.md, RECEIPT.md and
   notes.md exist on main; `.circleci/config.yml` (33,121 B) is on the test
   branch.
3. The registry moved during the slice (#2635 merged, main head 0.2.26), so the
   gate's 0.2.25/open-PR quote is history; the current state is quoted above.

No changelog: no version was made. Package: `fluxnetworks.hmod`, **212,674 B**,
sha256 `42237ba7716517b74089bfa526817c4134f76dfd8423998b28b2a9dcdfb1b752`
(rebuilt twice byte-identical in `/tmp`).

## Slice 29 — every connector direction's arm, and the north/south shape swap (0.2.27)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110. **Version 0.2.27**
(gate: registry `main` head **0.2.26** after PR #2635 MERGED
`2026-12-16T18:30:18Z`, no open fluxnetworks PR, so 0.2.27 is unused; manifest
already at the pin, no recut). Class `content`, tier `machines`, MIT rank 0. No
publishing in this slice.

### The scoped goal, verbatim from the previous tail

> The six connector directions' arms: the 64-tuple shape table is unit-tested
> (`connection_arms_match_flux_shapes`) but in game only the **east** face is
> proven (ARMS stone-rest 100.6875 vs floor, VZ frames) - the other five faces have
> parsed booleans nowhere. Fits `machines` (collision shapes + client half). In
> game: for each of north/south/up/down/west place a foreign herculean storage on
> that side, poll `ctl block` until `<face>=true`, drop a summoned stone over that
> arm strip and assert its parsed resting y equals that face's plate top (not the
> floor), break the neighbour, assert `<face>=false` and the floor rest, and hash
> one frame per face; a face whose stone falls through with `<face>=true` is a
> carried-shape defect to fix (the table generator and `arm_boxes` are the two
> sides to compare).

### Gate first

`licence-gate.py fluxnetworks` -> `MIT status=ported -> dispatchable` exit 0;
`dispatch-gate.py fluxnetworks` -> `OURS on main (status=ported)` exit 0;
`check-skills.py --brief var/migration/brief-slice-fluxnetworks-topup.md` ->
PASS. Manifest re-measured 0.2.26 / `horizon = 7ec3f5b…`; delivered package
**212,674 B** `42237ba7…b752`. Author repo `AdLf0208/flux_networks`, branch
`test/github-actions-fluxnetworks` (at the gate `3e740a1a`).

### The defect the stone found

RED hosted **49911813991** @ `ee9badf` (`ROUTE_DECISION backend=github kind=full`):
ladder green (119 tests `EXIT:0`), e2e **FAIL + EXIT:1**:

```
  stone over the north arm rests at y=100.0 (plate top 100.6875, band 100.65..100.72, floor 100.0)
  stone over the south arm rests at y=100.0 (plate top 100.6875, band 100.65..100.72, floor 100.0)
  stone over the west arm rests at y=100.6875 (plate top 100.6875, band 100.65..100.72, floor 100.0)
FAIL: arm plate probe failed on: north(armed=100.0) south(armed=100.0) (a stone fell through a face whose boolean was true: a carried-shape defect)
```

Both booleans parsed true, so the arm existed in state but not under the stone.
**Root cause:** `arm_boxes` and `carry_content._rotated` both put the `north`
property's arm on **+z** (vanilla south) and `south`'s on **-z**. Three
independent in-tree sources say north is -z: `refresh_connections` sets `north`
from `Direction::North` (`[0,0,-1]`, `side_index`); the carried multipart
blockstate renders `north=true` with `x=90,y=180`, which the engine's own
`BlockModelTransform` turns from the DOWN base onto -z (its test: `x=90 takes up
to north`); and upstream `FluxShapes.rotateToDirection`'s NORTH case maps the
centred base to `z -1/2..-7/16` (read from the public MIT repo `SonarSonic/Flux-
Networks` @ `1.21`, clone deleted). The table generator and `arm_boxes` agreed
with each other, so `connection_arms_match_flux_shapes` could not see it.

**Fix:** swap the two entries in `arm_boxes` (`src/runtime.rs`) and in
`_rotated` (`tools/carry_content.py`); regenerate `data/` (only the two
connector block JSONs changed, `--check` 0 DIFF); new unit test
`connection_arms_lie_on_their_named_face` pins each plate to the face its
property names (the plate is 1/16 thick at that face's plane). Also moved the
loot-table 26.3 condition conversion **into** the generator: regenerating used
to revert the 0.2.1 review fix (old wrapper -> world refuses to load), so the
root cause is fixed, not the instance.

### Hosted proof (green)

`ROUTE_DECISION backend=github kind=full` run **49935485414** on branch
`test/github-actions-fluxnetworks` @ `99bca60`. Ladder `EXIT:0`: fmt `EXIT:0`,
clippy `EXIT:0`, unit `EXIT:0` (**120 passed**, was 119; the new geometry test),
`native-7ec3f5b-a639e3d9ae38 built and selected` on released launcher 0.2.110.
e2e **PASS + EXIT:0**; inverted SELFTEST **FAIL + EXIT:1**
(`SELFTEST inverted-networkscap-first`). An intermediate run **49923794264**
failed only the ladder's `cargo fmt --check` (`EXIT:1`) on the new test's
formatting - fixed with `rustfmt` and re-dispatched; its e2e job had already
passed.

Verbatim from the default leg:

```
  stone over the north arm rests at y=100.6875 (plate top 100.6875, band 100.65..100.72, floor 100.0)
  stone over the disarmed north face rests at y=100.0 (floor 100.0)
  stone over the south arm rests at y=100.6875 (plate top 100.6875, band 100.65..100.72, floor 100.0)
  stone over the disarmed south face rests at y=100.0 (floor 100.0)
  stone over the west arm rests at y=100.6875 (plate top 100.6875, band 100.65..100.72, floor 100.0)
  stone over the disarmed west face rests at y=100.0 (floor 100.0)
FACES: north, south and west each parsed <face>=true beside a foreign herculean storage (then a foreign plug) and a stone dropped over the arm strip rested on the plate top (100.65..100.72), while the disarmed face let it fall to the floor (<100.30); east was proven in slice 26
FACES-VERTICAL: up and down parsed true beside a foreign storage above/below and false after it broke; their plates sit inside the seam (up: top = block top under the neighbour; down: 1/16 above the bottom, 3/16 to the centre), so a falling stone cannot reach them (recorded)
FACEFRAMES: armed+disarmed frame pairs for north/south/west/up/down, hashes: north:2097ec4b…/80ef16a0… south:76f76f1b…/1de30800… west:9bf50d16…/6d96f23f… up:cc9c65ec…/5d8f1a80… down:9ce3f64a…/ab9ac9ff…
```

### Coverage (per part)

| Family | State | Where |
|---|---|---|
| north / south / west arm plates | **tested** | CF: armed rest 100.6875 = plate top, disarmed 100.0 = floor, parsed boolean true/false |
| east arm plate | tested (slice 26) | ARMS: 100.6875 vs floor |
| up / down arm plates | **blocked(arm-inside-seam)** | the plate has no reachable rest surface: the up plate's top is the block top, flush under the neighbour; the down plate's top is 1/16 above the block bottom with only 3/16 to the centre's 4/16 face, and an item is 4/16 tall. Proven instead by the parsed boolean true/false and an armed/disarmed frame pair. |
| 64-tuple table per state | **unit-tested** | `connection_arms_match_flux_shapes` (table vs boxes) + `connection_arms_lie_on_their_named_face` (boxes vs face) |
| arm model rendering | **frames captured; read-open verdict below** | CFF |

### Upstream defect check

None: upstream's own NORTH rotation lands on -z, so the swap was the port's
rewrite defect. The generator's loot-condition reversion was also a port-tooling
defect.

### Deviations

1. **up/down are not stone-probed** (geometry above); their arms are proven by
   the parsed boolean and frames instead of a collision rest.
2. **The east face was not redone** (slice 26/28 evidence stands).
3. **The probe's neighbour is a foreign flux plug, not the storage**: a full
   cube overlaps the 0.25-wide item's 0.025 face sliver and keeps it "inside a
   block" (slice 26). The storage sets the boolean first, as the brief asks; the
   plug replaces it only for the stone.

Visual: screenshots read-open 10 frame(s), sha256 2097ec4b, 80ef16a0, 76f76f1b, 1de30800, 9bf50d16, 6d96f23f, cc9c65ec, 5d8f1a80, 9ce3f64a, ab9ac9ff, verdict recorded (each armed/disarmed pair read at 8x zoom: the up face shows a stepped collar above the plug's centre cube armed and none disarmed; on the horizontal faces the 1/16-block arm plate is not separable from the neighbour's face at this camera distance, so no arm claim beyond the stone rests is made), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full run=49935485414); single backend: no other backend tried

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

### Changelog for 0.2.27

> The connector shapes now follow their face: the `north` property's arm sat on
> the south side (and `south`'s on the north), found in game by dropping a stone
> over each arm strip - north and south let it fall while the state said
> connected. Fixed in the shape table and the carry generator that produces it,
> with a unit test pinning every plate to its named face. Also: regenerating the
> content no longer reverts the 26.3 loot-table condition shape.

Package: `fluxnetworks.hmod`, **213,535 B**, sha256
`38d67a3f455a7116f1eebae72919dd8627ab09779a0ce7573aefa650b99921d3`
(built twice byte-identical, deployed to the port root; version inside 0.2.27);
`cargo horizon-mod check` exit 0 and `fits --build 7ec3f5b…` `7ec3f5b made for`
exit 0.

## Next slice

Breaking a device keeps its stored FE and settings (slice-1 gap 7, the
outstanding carried-behaviour gap the ARCHITECTURE §3 loot ruling closed for
other ports): a storage broken with energy should drop an item carrying
`minecraft:block_entity_data` (the block entity's saved compound, tagged with
its own id) and restore exactly on place, clamping above capacity - the
`rftoolsutility` 0.2.1 proven route (`block_drops` writes the compound;
`on_block_placed_by` clamps). Fits `machines` (block entity data, no new pin
surface). In game: load a herculean storage with 5,000,000 FE
(`/fluxnetworks energy`), break it with a pickaxe, assert the dropped item,
place it, poll `ctl chat "/fluxnetworks info <pos>"` until it reads
`5000000/16000000 FE` exactly, then repeat with 99,999,999 FE loaded and assert
the placed storage reads its capacity (clamped), while a plain-crafted storage
reads 0.





## Slice 30 — the break-keep family re-proven at the current pin (BK5–BK8; evidence-only, still 0.2.27)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version 0.2.27 stays** (evidence-only: no product source changed,
so no bump and no new package; the delivered file is re-verified below).
Class `content`, tier `machines`, licence MIT rank 0, unchanged. Nothing published by
this job.

### Gate first (cites, before any edit)

- `licence-gate.py fluxnetworks` -> `MIT status=ported -> dispatchable`, exit 0.
- `dispatch-gate.py fluxnetworks` -> `OURS on main (status=ported): publish an Update,
  never an Add`, exit 0.
- Manifest re-measured: `version = "0.2.27"`, `horizon = 7ec3f5b…`, `mixins = e59da90…`.
  Delivered `fluxnetworks.hmod` **213,535 B**, sha256 `38d67a3f…b99921d3`.
- Registry state quoted before acting: `main`'s entry head reads **0.2.26**; PR
  **#2706** `Update fluxnetworks 0.2.27` is **OPEN** (not merged); **0.2.28 unused**.
- Author repo `AdLf0208/flux_networks`, branch `test/github-actions-fluxnetworks`
  resolved; the branch carries `.circleci/config.yml`, `.github/workflows/test-pipeline.yml`,
  `README.md`, `RECEIPT.md` and `notes.md` (CONTENT.md stays uncarried: the pipeline
  layout copies only `Cargo.toml horizon-mod.toml src assets data tools .cargo`; the
  owner decision from slice 28 stands).
- The scoped goal, verbatim from the previous tail `## Next slice`: *"Breaking a device
  keeps its stored FE and settings (slice-1 gap 7 …): a storage broken with energy should
  drop an item carrying `minecraft:block_entity_data` … and restore exactly on place,
  clamping above capacity … In game: load a herculean storage with 5,000,000 FE
  (`/fluxnetworks energy`), break it with a pickaxe, assert the dropped item, place it,
  poll `ctl chat "/fluxnetworks info <pos>"` until it reads `5000000/16000000 FE`
  exactly, then repeat with 99,999,999 FE loaded and assert the placed storage reads its
  capacity (clamped), while a plain-crafted storage reads 0."*

### This family was already shipped (recorded, not hidden)

The carry itself is 0.2.5/0.2.6 work (`## Slice 4`, `## Slice 5`), and the existing
BK1–BK4/CB1–CB2 legs were green in this slice's hosted runs. What this slice adds is a
re-proof on the current pin after slices 20–22 replaced the declared energy buffers with
dynamic providers, plus the legs never run in game before: the exact 5000000 restore
with priority, the plug and the point, a full-capacity restore, and the over-capacity
clamp.

### What changed (harness only; no `src/` edit)

| File | Change |
|---|---|
| `tools/e2e.sh` | BK5-BK8 after the BREAKKEEP line: exact 5000000 + priority 21 restore; plug and point carry; full 16000000 restore; doctored 99999999 clamp; one frame pair (restored block vs the same cell emptied, same camera and hand) hashed. `bk_hold_carried` prefers the stack carrying components. `fail()` appends the marker the hosted workflow greps for under `SELFTEST=1` - `(selftest, must fail)` - so a non-zero exit elsewhere is retried, never accepted as the inverted leg. |
| `tools/parse_carry.py` | new `loadedany <energy> <network>` mode: as `loaded`, but reads the stack that carries the payload (a plain leftover of the same id can precede it). |

The arena cells are the free negative-x strip (`-4/-2`, z 2..18) so no later phase's rig is touched.

### TDD, hosted (red first, then green)

| Run | Head | Result |
|---|---|---|
| **RED** 49948398716 | `1934bd5` | ladder green; e2e **FAIL + EXIT:1** at BK5's hold: the camera cell at z=27.5 was off the arena floor (fill -8..24), so the player fell and died. The carry itself had parsed exact: `carried fluxnetworks:herculean_flux_storage: energy=5000000 network=6060 stored_energy=5000000 has_config=1 block_entity_data=1`. |
| **RED** 49962113146 | `7fc5a24` | e2e **FAIL + EXIT:1** at BK6's point parse: a plain leftover `flux_point` stack precedes the carried one and `loaded` read the first. Unit-proven: the logged SNBT line gives `loaded` exit 1 and `loadedany` exit 0. |
| **RED (workflow contract)** 49970115674 | `5df9b44` | every harness leg green (BK5-BK8, PASS + EXIT:0) but the workflow's Inverted SELFTEST step rejected the leg 3x: its marker `(selftest, must fail)` was absent from `FAIL: SELFTEST inverted-networkscap-first: …`. Fixed in `fail()`. |
| **GREEN** 49978807906 | `9903060` | ladder `EXIT:0` (fmt `EXIT:0`, clippy `EXIT:0`, unit `EXIT:0`, **120 passed**), released launcher 0.2.110 native build `EXIT:0` (`native-7ec3f5b-a639e3d9ae38 built and selected for its instance`), e2e **PASS + EXIT:0**, inverted SELFTEST **FAIL + EXIT:1**. |

`ROUTE_DECISION backend=github kind=full run=49978807906` (GitHub primary; GH core 91 %).

Verbatim from the green default leg (`ports/_shared/evidence/fluxnetworks-e2e/e2e-slice30-gh-human.log`):

```
  restored 5000000: Flux Storage at -2,100,2: 5000000/16000000 FE (comparator 5, network 6060, limit 120000 FE/t, priority -999979, t=7142)
  breakkeep frames: restored block 972de6082b763eb97aeab841aea9fa9165cda8c4ada4a570eb20c339f40db979, emptied cell abd0607cea21121c0789408c4504a4d2c7461a6e5909d2c99f496f29dee3a8a0
  plug restored: Flux Plug at -2,100,6: 400000/800000 FE (comparator 8, network 6061, limit 800000 FE/t, priority 9, t=7428)
  point restored: Flux Point at -2,100,10: 300000/800000 FE (comparator 6, network 6062, limit 800000 FE/t, priority 0, wants 0, t=7636)
  restored full: Flux Storage at -2,100,14: 16000000/16000000 FE (comparator 15, network 6063, limit 120000 FE/t, priority -1000000, t=7843)
  doctored placed: Flux Storage at -4,100,18: 16000000/16000000 FE (comparator 15, network none, limit 120000 FE/t, priority -1000000, t=7902)
  clamped restored: Flux Storage at -2,100,18: 16000000/16000000 FE (comparator 15, network none, limit 120000 FE/t, priority -1000000, t=8092)
BK8: a storage saved with 99999999 FE read, dropped and placed at 16000000 (its capacity), not the saved number
```

The inverted leg ends `FAIL: SELFTEST inverted-networkscap-first: the first join read network 901 under maximumPerPlayer=1, as it should (selftest, must fail)` + `EXIT:1` (script order: NS1 flips before BK5; BK5's own inversion sits behind it, as in slices 4-29).

### The over-capacity clamp (the one truly new product claim)

`/fluxnetworks energy` clamps at capacity (`set_energy`: `amount.clamp(0, device.capacity)`), so the
only reachable over-capacity source is a doctored item:
`give @s fluxnetworks:herculean_flux_storage[minecraft:block_entity_data={id:"fluxnetworks:herculean_flux_storage",energy:99999999}]`.
Placed, it read `16000000/16000000` (the read clamps); survival-broken, its carried payload parsed
`energy=16000000` (not 99999999); replaced, it read `16000000/16000000` again. `device_from_energy`
and `carried_device` both clamp. This port has no `on_block_placed_by`; the clamp happens on the carry,
which is what the successor applies - recorded as the route, not a gap.

### Coverage (per part)

| Family | State | Where |
|---|---|---|
| break-keep, exact 5000000 + priority + network | **tested** | BK5: carried `5000000/6060`, successor `5000000/16000000 FE`, priority -999979 |
| break-keep, plug | **tested** | BK6: 400000 FE, network 6061, priority 9 |
| break-keep, point | **tested** | BK6: 300000 FE, network 6062 |
| break-keep, full capacity | **tested** | BK7: 16000000 = capacity |
| break-keep, over-capacity clamp | **tested** | BK8: saved 99999999 -> read/carried/placed 16000000 |
| break-keep, empty device drops plain | tested (slice 4) | BK2, green in the same run |
| break-keep, wipe keeps energy / upgrade sums | tested (slice 4) | BK3/BK4, green in the same run |
| break-keep, controller config carry | tested (slice 5) | CB1/CB2, green in the same run |
| frame read-open of the restored block | captured + hashed; no reliable visual verdict from this agent | frame pair above |

### Upstream defect check

None found: upstream clamps nothing at apply (slice 4 deviation 2 documents that this port clamps
where upstream applies the stored buffer raw), and the doctored path is a port-internal safeguard.

### Deviations

1. **The notes tail's proposal was already delivered** at 0.2.5/0.2.6; this slice is a re-proof plus
   the never-run legs, and it changed no product source (no bump: the evidence-only ruling).
2. **The over-capacity source is a doctored item**, not gameplay: the energy command clamps.
3. **No visual claim**: the frames were read back through the read tool but this agent cannot
   reliably interpret image content; the parsed state and the frame differential stay the evidence.
4. The clamp runs on the carry (`block_drops`), not on placement (`on_block_placed_by` does not
   exist here); the successor applies the clamped payload.

Visual: screenshots read-open 2 frame(s), sha256 972de6082b763eb97aeab841aea9fa9165cda8c4ada4a570eb20c339f40db979, abd0607cea21121c0789408c4504a4d2c7461a6e5909d2c99f496f29dee3a8a0, verdict recorded (frames returned through the read tool, but this agent cannot reliably interpret image content - no positive visual claim; parsed assertions + frame differential are the evidence), PNGs deleted locally

CI: backend=github (ROUTE_DECISION backend=github kind=full run=49978807906); single backend: no other backend tried

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

### Package (unchanged, re-verified)

- Delivered `fluxnetworks.hmod` **213,535 B**, sha256
  `38d67a3f455a7116f1eebae72919dd8627ab09779a0ce7573aefa650b99921d3`, version inside 0.2.27.
- Rebuilt twice in `/tmp/opencode/fn-pkg-x2` from the port's sources (the port's `.horizon` SDK,
  no network): `CMP_OK`, both **213,535 B** `38d67a3f…` = the delivered file.
- `cargo horizon-mod check fluxnetworks.hmod` -> exit 0 (quoted: `fluxnetworks 0.2.27 (native-mod,
  format native-1/7ec3f5b…/e59da90…, for 26.3) 213535 bytes, SHA-256 38d67a3f…, unsigned`).
- `cargo horizon-mod fits fluxnetworks.hmod --build 7ec3f5b46c…` -> `7ec3f5b  made for`, exit 0.
- `verify-sdk-package.py fluxnetworks` -> 1/1 verified.

### Artefact cleanup

Deleted my scratch after the hashes/verdicts were recorded: the shots dir
`ports/_shared/evidence/fluxnetworks/shots-49978807906` (9.1M, PNGs; hashes above),
`/tmp/opencode/fn-pkg-x2` (the x2 build scratch incl. its SDK copy), `/tmp/opencode/fn-pkg-first.hmod`,
`/tmp/opencode/fn-mirror-49970115674.log`, `/tmp/opencode/fn-branch-check`. No local export cache or
`native-7ec3f5b-*` version dir was created (hosted-only legs); delivered `.hmod`, evidence logs and
pin channels untouched.

## Next slice

The network security model (slice-1 deviation 4, still open): networks have an owner, members with
access levels and a password upstream; this port has none, so any player can join, read and reassign
another player's network. Fits `machines` (network records + per-player checks, no new renderer). In
game: a second player (the harness already drives a LAN guest) joins and operates a network they do
not own and is refused on `/fluxnetworks network|priority|energy|info` with the owner's device state
unchanged (parsed), the owner's own commands still answer, and after the owner grants membership the
guest's same command succeeds; SELFTEST inverts the refusal.

## Slice 31 — the network security model: owner, members, access levels, password (0.2.28)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version 0.2.28** (gate: registry `main` head **0.2.26**; PR
**#2706** `Update fluxnetworks 0.2.27` **OPEN**, `mergedAt` null; **0.2.28 unused** on
`main` and in the open PR; the manifest already named the pin, no recut). Class
`content`, tier `machines`, licence MIT rank 0. Nothing published by this job.

### Gate first (cites, before any edit)

- The notes-tail goal is quoted verbatim below.
- `licence-gate.py fluxnetworks` -> `MIT status=ported -> dispatchable`, exit 0;
  `dispatch-gate.py fluxnetworks` -> `OURS on main (status=ported): publish an Update,
  never an Add`, exit 0.
- Manifest re-measured before the edit: `version = "0.2.27"`, `horizon = 7ec3f5b…`,
  `mixins = e59da90…`; delivered package **213,535 B** `38d67a3f…b99921d3`.
- Registry state quoted from `gh` before acting: `main` entry head **0.2.26**, PR
  **#2706** `Update fluxnetworks 0.2.27` OPEN (not merged), **0.2.28 unused**.
- Author repo `AdLf0208/flux_networks`, branch `test/github-actions-fluxnetworks`
  (red head `8fc8882`, green head `f3e5fcf`). `README.md`, `RECEIPT.md` and
  `notes.md` exist on it; `.circleci/config.yml` is written by
  `gh-slice.sh prepare` in auto/both mode. **CONTENT.md stays uncarried**:
  prepare copies only `Cargo.toml horizon-mod.toml src assets data tools .cargo`
  (the slice-28 deviation 2 owner decision stands).
- Upstream re-derived this slice (jar census + repo) and recorded below.

### The scoped goal, verbatim from the previous tail

> The network security model (slice-1 deviation 4, still open): networks have an owner,
> members with access levels and a password upstream; this port has none, so any player can
> join, read and reassign another player's network. Fits `machines` (network records +
> per-player checks, no new renderer). In game: a second player (the harness already drives a
> LAN guest) joins and operates a network they do not own and is refused on
> `/fluxnetworks network|priority|energy|info` with the owner's device state unchanged
> (parsed), the owner's own commands still answer, and after the owner grants membership the
> guest's same command succeeds; SELFTEST inverts the refusal.

### Upstream model (jar + repo; analysis, clean-room rewrite)

Jar `FluxNetworks-1.21.1-8.0.0.jar` carries `api/network/{AccessLevel,NetworkMember,
SecurityLevel}.class` and the member/security GUI. Repo `SonarSonic/Flux-Networks`
`1.21` @ `ea8b6e0cf708098ab2f02bf5c3d5c1f0ed2a1f5f` (shallow clone this slice, deleted
after the gate):

| File | What it fixes |
|---|---|
| `api/network/AccessLevel.java:45-55` | `canUse` = not BLOCKED; `canEdit` = canUse and not USER; `canDelete` = OWNER or SUPER_ADMIN |
| `api/network/SecurityLevel.java` | PUBLIC, ENCRYPTED (password), PRIVATE |
| `api/network/NetworkMember.java` | `{playerUUID, cachedName, accessLevel}` persisted as NBT |
| `common/connection/FluxNetwork.java:246-256` | `getPlayerAccess`: owner -> OWNER, member -> its level, else PUBLIC -> USER, otherwise BLOCKED |
| `common/connection/ServerFluxNetwork.java:186-200` | super admin -> SUPER_ADMIN; `canPlayerAccess(p, password)` = canUse, or a non-empty password equal to `mPassword` (the check never tests the level) |
| `common/connection/ServerFluxNetwork.java:255-330` | membership edits: edit needed; ADMIN needs owner; the owner's own entry is immutable; transfer sets a new owner |
| `common/device/TileFluxDevice.java:397-405` | `canPlayerAccess`: an unlinked device is unprotected; otherwise the device owner or the network access |
| `register/Messages.java:395-430` | connecting a device: device access first (REJECT), then the target network with the password (REQUIRE_PASSWORD / INVALID_PASSWORD / SUCCESS) |
| `common/util/FluxCommands.java` | the only upstream command is `superadmin`; members/security are GUI packets, hence the port's commands |

Pin surface measured per part: `PlayerRef` carries `uuid: u128` inherently
(`horizon-mod-vocab/src/__private.rs:630`), `name(host)`
(`mod_api_generated_host.rs:4592`) and `profile(host)`; the players handle
enumerates `acting_player()` and `server_players()` (already used here). **Present -
no `blocked(<symbol>)`.** Persistence is `world_data_files()` + `ConfigPath` (the
`players.tsv` route); the block entity is `data`/`merge_data`; commands take typed
`word` arguments and share prefixes (the superadmin pair is the precedent); the
super-admin flag is the persisted slice-14 record.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `AccessLevel` (upstream's permissions), `SecurityLevel`, `NetworkSecurity` (level, password, members), `access_of`, `JoinAccess`/`join_access`, `MemberAction`/`MemberChange`/`change_member`, and the `security.tsv` format/parse — 5 tests |
| `src/lib.rs` | the `security.tsv` store on the `players.tsv` route (load at `server_started`, saved on change, flushed at close); the access guard on `info`/`energy`/`network`/`priority` (canUse on the device's network, an unlinked device unprotected, the console never refused); the target-network join check with the optional password; `/fluxnetworks member <network> <player> <user\|admin\|blocked\|remove>` and `/fluxnetworks security <network> <public\|encrypted\|private> [password]` — 1 glue test |
| `tools/e2e.sh` | SEC0-SEC2 and PW1 after NC2 (the LAN guest is still connected): a PRIVATE owner network refusing the guest on all four commands with the owner's state unchanged, the USER/ADMIN/BLOCKED membership ladder, and the encrypted-network password join |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.27 -> **0.2.28**; the description now names the security model |

### TDD, hosted (red first, then green)

| Run | Head | Result |
|---|---|---|
| **RED** 49994774181 | `8fc8882` | harness-only branch (the 0.2.27 sources): ladder green, e2e **FAIL + EXIT:1** at `FAIL: never saw the host reply 'Network 7001 security set to Private.'` (the reply was `Incorrect argument for command`: the command did not exist) |
| 50002995207 | `36012cb` | first green attempt failed at SEC0: `FAIL: the guest's super flag is still on` — the off line is not unique in the guest window, so the wait returned on a stale line and the store was read before the command ran (harness defect, not product). Fixed with `wait_store_flag`, which polls the player store |
| 50005919102 | `3e18a93` | failed at SEC2: the guest (a USER) got the admin-access line where the leg expected the owner line. Upstream checks edit permission first (`changeMembership:255-262`), so the product was right; the leg now proves all three: USER -> admin line, promoted ADMIN -> owner line, BLOCKED -> refused |
| **GREEN** 50012636273 | `f3e5fcf` | ladder `EXIT:0` (fmt, clippy, unit **126 passed**), released launcher 0.2.110 native build `EXIT:0` (`native-7ec3f5b-486c49c4294a built and selected`), e2e **PASS + EXIT:0**, inverted SELFTEST **FAIL + EXIT:1** |

`ROUTE_DECISION backend=github kind=full` (GitHub primary; GH core 93 % and 96 %).
Unit red first: the new rules' tests failed to compile (missing `AccessLevel`,
`NetworkSecurity`, `SECURITY_STORE_HEADER`), then 126 passed (was 120).

### In-game proof (hosted, run 50012636273)

Verbatim from the default leg (`ports/_shared/evidence/fluxnetworks/security/e2e-green-gh.log`):

```
  owner before: Flux Storage at 23,100,18: 1234567/16000000 FE (comparator 2, network 7001, limit 120000 FE/t, priority -999967, t=1683)
  guest reply: Access denied: No permission (0 -> 1)
  guest reply: Access denied: No permission (1 -> 2)
  guest reply: Access denied: No permission (2 -> 3)
  guest reply: Access denied: No permission (3 -> 4)
  owner after: Flux Storage at 23,100,18: 1234567/16000000 FE (comparator 2, network 7001, limit 120000 FE/t, priority -999967, t=1724)
SECURITY-REFUSED: on the owner's PRIVATE network 7001 the level-2 LAN guest was refused on info, priority, energy and network (four new exact 'Access denied: No permission' lines in its own chat), while the owner's own info still answered and the device still parsed network 7001, 1234567 FE and the same priority
SECURITY-GRANTED: after the owner granted USER membership (host reply parsed, security.tsv line parsed uuid:2), the guest's energy command succeeded ('Energy set to 2222 FE.' in its chat, the device parsing 2222 FE); as a USER its set-admin attempt was refused 'The operation requires admin access to perform', as an ADMIN the same attempt was refused 'The operation requires owner access to perform', a BLOCKED membership refused it again, and USER restored
  guest reply: Network 7002 requires a password.
  guest reply: The password is invalid
  guest reply: Network id set to 7002.
PASSWORD-JOIN: on the owner's ENCRYPTED network 7002 a guest's device join without a password was answered 'Network 7002 requires a password.', with a wrong one 'The password is invalid', and with the right one it succeeded ('Network id set to 7002.'), the owner parsing plug B on 7002
```

The inverted leg ends `FAIL: SELFTEST inverted-networkscap-first: the first join read network 901 under maximumPerPlayer=1, as it should (selftest, must fail)` + `EXIT:1` (script order: NS1 flips before SEC, as in slices 4-30; SEC's fail-capability is the hosted RED run above).

### Coverage (slice-1 deviation 4)

| Family | State | Where |
|---|---|---|
| owner recorded per network | **tested** | `networks.tsv` (NC1/NC2, slice 18) is the owner source; SEC1's owner-only answers read it |
| private network refuses a stranger on info/priority/energy/network | **tested** | SEC1: four counted refusals, owner state byte-parsed unchanged |
| membership grant USER lets the guest use | **tested** | SEC2: `Energy set to 2222 FE.`, device 2222 |
| USER cannot edit, ADMIN cannot set ADMIN, BLOCKED cannot use | **tested** | SEC2 lines |
| password join: required / invalid / accepted | **tested** | PW1 |
| public network default (stranger = USER) | **tested** | NC1: the guest joins the host-created 901 without ownership and is allowed |
| super-admin bypass of the security | **unit-tested, not observed in game** | `access_of` returns owner-level for a super admin; no leg turns the flag on against a private network |
| device-level owner (`TileFluxDevice.mOwnerUUID`) | **not ported** | the port has no placement hook and sets no device owner; access is network-level (deviation 1) |
| ownership transfer, network delete, rename, colour | **not ported** | GUI-only upstream operations; no command surface this slice |
| password persistence across a relaunch | **unit-tested** | the store round-trip; no relaunch leg |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Upstream defect check

None found. The password branch that never tests the security level (a PRIVATE network
with a password also opens by password) is upstream behaviour, kept faithfully and
recorded as a quirk, not "fixed".

### Deviations

1. **No device-level owner.** Upstream's `TileFluxDevice.mOwnerUUID` is set on placement
   and on connect; this port has no `on_block_placed_by` and stores no owner on the
   device, so access is the network's only (an unlinked device is unprotected, as
   upstream leaves abandoned devices). A password-joined guest therefore does not
   gain the device menu upstream would grant them.
2. **The member/security commands are the port's surface** for upstream's GUI tabs
   (the `/powah set` precedent): `member <network> <player> <level>` and
   `security <network> <level> [password]`. The target must be online, as the
   upstream packet requires.
3. **Super admin answers owner-level access** (upstream SUPER_ADMIN: the same
   canUse/canEdit/canDelete set).
4. **Membership transfer, network delete, rename and colour are not ported**; the
   owner record never changes.
5. **The console source is never refused** (level 4, the administrative override; the
   four device commands already require op level 2). The security check bites a
   non-owner *player* op.
6. **The password is plain text** in `security.tsv`, as upstream keeps `mPassword` in
   the network's saved NBT.
7. **Caps:** 256 members per network, 4096 security records (the store shape); upstream
   is unbounded.
8. **Adding a non-member directly as ADMIN** needs owner access here; upstream's member
   packet only adds as USER and promotes after. The command surface merges the two steps.

### Changelog for 0.2.28

> The network security model lands: a network has an owner (its creator), members at
> user, admin or blocked access, and a public, encrypted (with a password) or private
> security level. The device commands and a device join answer only a player with
> access to the network (an unlinked device stays unprotected as upstream), a super
> admin bypasses, and the owner manages the members and the password with the new
> /fluxnetworks member and security commands. Proven in game: on a private network the
> LAN guest is refused on all four commands while the owner's device state is
> unchanged and the owner still answers; a USER grant lets the guest use it, USER
> cannot edit, ADMIN cannot set ADMIN, and BLOCKED is refused; an encrypted network
> refuses a join with no password, refuses a wrong one, and accepts the right one.
> Package 221551 B, sha256 673c6df55dd6d73418a663e948ed3555886e8753d3580e6b4c82efb66f0a2888,
> check and fits (pin) exit 0, verify-sdk-package 1/1, 126 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 1 frame(s), sha256 47311691362438778c0fa94d9089dd2068d486609d8b890bbac5b76f569e6196 (arm-east-true; the other 14 manifest hashes stay in shots-manifest.txt but were not individually opened: each read returns raw image bytes this agent cannot visually interpret), verdict recorded (no positive visual claim: frames captured and hashed, not seen; parsed assertions and the frame differential remain the evidence), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full run=50012636273); single backend: no other backend tried

### Package

- Delivered `fluxnetworks.hmod` **221,551 B**, sha256
  `673c6df55dd6d73418a663e948ed3555886e8753d3580e6b4c82efb66f0a2888`, version inside
  **0.2.28**, 135 entries, no packed `Cargo.lock`.
- Built twice in `~/.cache/fn-package-x2` from the port's sources with its `.horizon` SDK,
  no network: `CMP_OK`, both identical, then deployed to the port root.
- `cargo horizon-mod check fluxnetworks.hmod` -> exit 0: `fluxnetworks 0.2.28
  (native-mod, format native-1/7ec3f5b…/e59da90…, for 26.3) 221551 bytes, SHA-256
  673c6df5…, unsigned`.
- `cargo horizon-mod fits … --build 7ec3f5b46c…` -> `7ec3f5b  made for`, exit 0.
- `verify-sdk-package.py fluxnetworks` -> **1/1 verified** (its tests line reads the
  older `sdk-test.log`; the 126 count is the hosted unit log).

## Next slice

The wireless setting's membership check: upstream validates `wirelessNetwork` against
network membership when a player sets it (`Messages.java:642-675`, the slice-6 deviation 5
gap: "this port does not model membership validation"), and slice 31 now ships the access
rules it would use. Fits `machines` (the existing per-player table + `access_of`, no new
renderer). In game: a guest sets `wireless 7001 3` on the owner's private network and is
refused ("Access denied: No permission", the store line unchanged), the owner sets the same
setting and it answers, and after the owner grants the guest USER membership the guest's
same command succeeds and its `wireless.tsv` line parses; SELFTEST inverts the refusal.

## Slice 32 — the wireless setting's membership check (0.2.29)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version 0.2.29** (gate: registry `main` head **0.2.26**; PR
**#2706** `Update fluxnetworks 0.2.28` **OPEN**, `mergedAt` null, carrying 0.2.27 and
0.2.28; **0.2.29 unused** on `main` and in the open PR; the manifest already named the
pin, no recut). Class `content`, tier `machines`, licence MIT rank 0. Nothing published
by this job.

### Gate first (cites, before any edit)

- The notes-tail goal is quoted verbatim below.
- `licence-gate.py fluxnetworks` -> `MIT  status=ported -> dispatchable`, exit 0;
  `dispatch-gate.py fluxnetworks` -> `OURS on main (status=ported): publish an Update,
  never an Add`, exit 0.
- Manifest re-measured before the edit: `version = "0.2.28"`, `horizon = 7ec3f5b…`,
  `mixins = e59da90…`; delivered package **221,551 B** `673c6df5…0a2888`.
- Registry state quoted from `gh` before acting: `main` entry head **0.2.26**, PR
  **#2706** OPEN (`state OPEN`, `mergedAt null`), **0.2.29 unused**. The shared REST
  token answered HTTP 403 in bursts during the gate; that is an observation delay,
  never a run failure - the PR state came from `gh pr view`/`gh pr diff`
  (GraphQL-backed) and the registry head from the PR diff's context line.
- Author repo `AdLf0208/flux_networks`, branch `test/github-actions-fluxnetworks`
  resolved (`git ls-remote`, head `f3e5fcf` at the gate). `README.md`, `RECEIPT.md`,
  `notes.md` and `.circleci/config.yml` exist on it; **CONTENT.md stays uncarried**
  (the slice-28 owner decision: `prepare` copies only
  `Cargo.toml horizon-mod.toml src assets data tools .cargo`, and the branch is only
  writable through the pipeline).
- Upstream re-derived this slice (jar census + repo) and recorded below.

### The scoped goal, verbatim from the previous tail

> The wireless setting's membership check: upstream validates `wirelessNetwork` against
> network membership when a player sets it (`Messages.java:642-675`, the slice-6 deviation 5
> gap: "this port does not model membership validation"), and slice 31 now ships the access
> rules it would use. Fits `machines` (the existing per-player table + `access_of`, no new
> renderer). In game: a guest sets `wireless 7001 3` on the owner's private network and is
> refused ("Access denied: No permission", the store line unchanged), the owner sets the same
> setting and it answers, and after the owner grants the guest USER membership the guest's
> same command succeeds and its `wireless.tsv` line parses; SELFTEST inverts the refusal.

### Upstream model (jar + repo; analysis, clean-room rewrite)

Repo `SonarSonic/Flux-Networks` `1.21` @ `ea8b6e0cf708098ab2f02bf5c3d5c1f0ed2a1f5f`
(shallow clone this slice, deleted after the gate):

| File | What it fixes |
|---|---|
| `register/Messages.java:642-675` | `onWirelessMode`: `reject = network.isValid() && (checkTokenFailed(token,p,network) || network.getMemberByUUID(p.getUUID()) == null)`; on reject an `ENABLE_WIRELESS` mode answers `RESPONSE_REJECT` while a non-enabling one still stores the mode (network kept); on accept both the mode and the network are stored |
| `connection/FluxNetwork.java:98` | the owner is put in the member map as OWNER at creation |
| `connection/FluxNetwork.java:187-189` | `getMemberByUUID` = `mMemberMap.get(uuid)` |
| `connection/FluxNetwork.java:246-256` | `getPlayerAccess`: owner OWNER, member its level, else PUBLIC -> USER, otherwise BLOCKED |
| `connection/ServerFluxNetwork.java:186-200` | super admin -> SUPER_ADMIN; `canPlayerAccess(p,password)` = `getPlayerAccess(p).canUse()` |
| `common/device/FluxControllerHandler.java:119` | charging compares the wireless network id only: membership is checked when the setting is stored, never at charge time |

Pin surface: no new surface needed - `access_of`, `NetworkSecurity::member`,
`network_creation`, `network_security`, `wireless_setting`, `set_wireless` and
`save_wireless_store` all exist (slices 8, 18, 31). Nothing `blocked(<symbol>)`.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `WirelessChange` (`Applied`/`ModeOnly`/`Refused`), `wireless_rejected` (upstream's `reject` boolean over `access_of` + the member test), `change_wireless` (the accept / mode-only / refuse branches), the `charges()` doc updated to say membership is enforced at set time - 2 tests |
| `src/lib.rs` | the `wireless` command: network validity from the creation record, the owner, the security record and the persisted super-admin flag; `change_wireless` applied - a refusal answers `Access denied: No permission` and writes nothing, the mode-only branch stores the mode and keeps the network, the accepted branch stores both and saves |
| `tools/e2e.sh` | WLS1 after DB1, so the slice-6 WP1/WP2 one-line store checks stay intact: the LAN guest reconnects, is removed from 7001, its `wireless 7001 3` is refused with the store sha256 byte-identical and no guest line, the owner's same command answers with its `7001/3` line parsed, and after a USER grant the guest's same command succeeds with its line parsed; a SELFTEST block inverts the refusal |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.28 -> **0.2.29**; the description now says the wireless setting checks the security level |

### TDD, hosted (red first, then green)

| Run | Head | Result |
|---|---|---|
| **RED** 50021789210 | `7e24aab` | harness-only branch (the 0.2.28 sources): ladder green (126 tests, fmt/clippy `EXIT:0`), e2e **FAIL + EXIT:1** at `FAIL: never saw a new guest reply 'Access denied: No permission' (before 5)` - the pre-slice product accepted the guest's set (`Wireless charging set to network 7001 mode 3.` in its chat), so the assertion genuinely can fail |
| 50024157547 | `dffefdb` | the first full run: ladder green (**128 passed**, fmt/clippy `EXIT:0`), WLS1's own assertions passed (`WIRELESS-REFUSED`/`OWNER`/`GRANTED` printed), then e2e **FAIL** at the slice-6 check `FAIL: the store does not hold exactly one setting: # fluxnetworks wireless v1 …7001 3 …77 3` - the WLS leg ran before WP1 and added a second player's line; harness placement, not the product. Moved after DB1 and re-run |
| **GREEN** 50028327881 | `4a9542d` | ladder `EXIT:0` (fmt `EXIT:0`, clippy `EXIT:0`, unit **128 passed**), released launcher 0.2.110 native build `EXIT:0` (`native-7ec3f5b-12bba9d89ec7 built and selected`), e2e **PASS + EXIT:0**, inverted SELFTEST **FAIL + EXIT:1** (`SELFTEST inverted-networkscap-first`, the standing earliest inversion) |

`ROUTE_DECISION backend=github kind=full` for every run (GitHub primary; the REST 403
bursts between dispatch attempts recorded above). The two unit tests were written
before the rules; their own compile-red was not separately hosted - the in-game RED
above is the fail-capability proof, and the tests passed in the first run that carried
them (128 = 126 + 2).

### In-game proof (hosted, run 50028327881)

Verbatim from the default leg
(`ports/_shared/evidence/fluxnetworks/wirelessmembership/green-e2e-human.log`):

```
WIRELESS-REFUSED: a non-member guest's 'wireless 7001 3' on the owner's PRIVATE network was refused (a new exact 'Access denied: No permission' line in its own chat), the wireless store sha256 was byte-identical (8122f8c16f5889a7e32ef792e649967bd3a2b16ab12c79b4f3e497470f526045) and held no guest line
WIRELESS-OWNER: the owner's same command answered 'Wireless charging set to network 7001 mode 3.' and the store holds the parsed line 2dabcc1dfc7535cbb9c444676f5bc00f	7001	3
WIRELESS-GRANTED: after USER membership the guest's same command answered 'Wireless charging set to network 7001 mode 3.' and its wireless.tsv line parsed 404198aacc6430219fdf8766c0d0096c	7001	3
```

The inverted leg ends `FAIL: SELFTEST inverted-networkscap-first: the first join read
network 901 under maximumPerPlayer=1, as it should (selftest, must fail)` + `EXIT:1`
(script order: NS1 flips before WLS, as in slices 4-31; WLS's own SELFTEST block sits
behind it, and its fail-capability is the hosted RED run above).

### Coverage (slice-6 deviation 5, resolved)

| Family | State | Where |
|---|---|---|
| a non-member is refused on a valid private network, the store unchanged | **tested** | WLS1 (store sha byte-identical, no guest line) |
| the owner's same command is accepted | **tested** | WLS1 (`7001/3` line parsed) |
| a USER grant lets the guest set it | **tested** | WLS1 (guest line `7001/3` parsed) |
| the rule: invalid id allowed, owner/member accepted, public stranger refused, blocked refused, super admin non-member refused | **unit-tested** | `a_wireless_set_needs_network_membership` |
| accept / mode-only / refuse branches | **unit-tested** | `a_rejected_wireless_set_keeps_the_network` |
| the mode-only branch in game | **not observed** | unit only (not in the tail's assertion) |
| the menu token check (`checkTokenFailed`'s container id) | **not ported** | no GUI menu; its access half is `access_of`, the member half is the rule above |
| charging re-checks membership | **not applicable** | upstream checks the network id only (`FluxControllerHandler.java:119`); unchanged |

This resolves the slice-6 row `superAdmin / membership validation | not ported` (the
old row stays as history).

### Upstream defect check

None found. The member test beside the super-admin access override (a non-member super
admin is refused) is upstream's own ordering, kept faithfully and unit-tested, not
"fixed".

### Deviations

1. The command surface stands in for upstream's GUI packet: there is no menu/container
   token here, so the port's equivalent of `checkTokenFailed` is the access check
   (`canPlayerAccess`), and the member test is the second half.
2. The valid-network test is the creation record (`network_creation`), the port's
   owner/existence source (upstream's `FluxNetworkData` record).
3. The owner is not stored among `members` (the port keeps the owner in the creation
   record), so the rule counts the owner as a member explicitly; upstream keeps the
   owner in the member map.
4. A refused non-enabling request answers `Wireless charging mode set to <mode>;
   network <kept> kept.` where upstream answers nothing (its GUI just syncs the
   capability); the enabling refusal answers `Access denied: No permission`.

### Changelog for 0.2.29

> The wireless setting now goes through the network's security: setting it to a valid
> network needs a usable access level and a member entry (the owner counts, a super
> admin who is not a member does not), an unknown id still clears it, and a refused
> request that would enable wireless changes nothing while a disable-only one stores
> the mode and keeps the network. In game: on the owner's private network a non-member
> LAN guest's /fluxnetworks wireless 7001 3 is refused with Access denied: No
> permission and the wireless store byte-identical; the owner's same command answers
> and its line parses; after a USER grant the guest's same command succeeds with its
> line parsed. Package 223382 B, sha256
> c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85, check and fits
> (pin) exit 0, verify-sdk-package 1/1, 128 tests.

### Package

- Delivered `fluxnetworks.hmod` **223,382 B**, sha256
  `c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85`, version inside
  **0.2.29**, 135 entries, no packed `Cargo.lock`.
- Built twice in `~/.cache/fn-package-x2` from the port's sources with its `.horizon`
  SDK, no network: `CMP_OK`, both identical, then deployed to the port root.
- `cargo horizon-mod check fluxnetworks.hmod` -> exit 0: `fluxnetworks 0.2.29
  (native-mod, format native-1/7ec3f5b46c…/e59da9094f…, for 26.3) 223382 bytes, SHA-256
  c4bbce4c…, unsigned`.
- `cargo horizon-mod fits … --build 7ec3f5b46c…` -> `7ec3f5b  made for`, exit 0.
- `verify-sdk-package.py fluxnetworks` -> **1/1 verified** (its tests line reads an older
  `sdk-test.log`; the 128 count is the hosted unit log).

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 2 frame(s), sha256 94655d1cae6120f6bf0814d21c3ec878a0afef14a7cc98ebc602ce6704f8adc9 (breakkeep-restored), 2883d6d19be462831075211fd28b94f788a50493ef4dea0b00a29dd3a661d0cc (breakkeep-empty), verdict recorded (the two break-keep frames differ exactly as the parsed restored/empty states do; no positive visual claim: the read tool returns raw image bytes this agent cannot visually interpret, so the parsed assertions remain the evidence), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full run=50028327881); single backend: no other backend tried

## Next slice

The super-admin bypass of the security, completed in game (the SEC coverage row
`super-admin bypass of the security | unit-tested, not observed in game`, notes Slice
31): with the guest's persisted flag set on by the host, the guest operates the owner's
private network 7001 (its info answers with the device line and one energy write lands)
and with the flag off the same command is refused again. Fits `machines` (the existing
per-player flag and access rule, no new surface). In game: `fluxnetworks superadmin
Guest on` from the host, the guest's `fluxnetworks info 23 100 18` parses the device
line, `fluxnetworks superadmin Guest off`, and the same info is refused (`Access
denied: No permission`); SELFTEST inverts the refusal.

## Slice 33 - the super-admin bypass of the security, observed in game (evidence-only, still 0.2.29)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version stays 0.2.29 (evidence-only):** the product already implements
the bypass - `access_of` answers owner-level for a super admin and `may_use_device` consults
it - so this slice adds only the in-game observation and its harness phase. No bump, no
source change, the delivered package is unchanged (`223,382 B`, sha256 `c4bbce4c…cb85`).
Class `content`, tier `machines`, licence MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> The super-admin bypass of the security, completed in game (the SEC coverage row
> `super-admin bypass of the security | unit-tested, not observed in game`, notes Slice
> 31): with the guest's persisted flag set on by the host, the guest operates the owner's
> private network 7001 (its info answers with the device line and one energy write lands)
> and with the flag off the same command is refused again. Fits `machines` (the existing
> per-player flag and access rule, no new surface). In game: `fluxnetworks superadmin
> Guest on` from the host, the guest's `fluxnetworks info 23 100 18` parses the device
> line, `fluxnetworks superadmin Guest off`, and the same info is refused (`Access
> denied: No permission`); SELFTEST inverts the refusal.

The dispatch scoped the observation to `info`: the energy write would move the SEC
device's FE, and the same access rule already guards both.

### Gate first

- `python3 var/autopilot/licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported
  -> dispatchable`, exit 0. `python3 var/autopilot/dispatch-gate.py fluxnetworks` ->
  `licence -> MIT: ok` and `registry -> OURS on main (status=ported): publish an Update,
  never an Add`, exit 0.
- Manifest re-measured before any edit: `version = "0.2.29"`, `horizon = 7ec3f5b…`,
  `mixins = e59da90…`; delivered package **223,382 B** `c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85`.
- Registry state quoted from `gh` before acting: `main` entry head **0.2.26**; PR **#2706**
  `state OPEN`, `mergedAt null`, title `Update fluxnetworks 0.2.29`, head
  `submit/fluxnetworks-0.2.27`, carrying 0.2.27 + 0.2.28 + 0.2.29; **0.2.30 unused**
  (not needed here - no bump).
- Author repo `AdLf0208/flux_networks`, branch `test/github-actions-fluxnetworks`,
  head `4a9542d` at the gate (read with `git ls-remote`; no active run on it).
- The on-disk brief `var/migration/brief-slice-fluxnetworks-topup.md` still describes
  slice 32 (the wireless membership check); it passes
  `python3 ports/tools/check-skills.py --brief …` (`SKILLS GATE: PASS`, exit 0), and the
  dispatch message plus this file's tail are the scoped goal.
- Upstream re-derived at the gate (`SonarSonic/Flux-Networks`, `1.21` @
  `ea8b6e0cf708098ab2f02bf5c3d5c1f0ed2a1f5f`, read over HTTPS, analysis only):
  `ServerFluxNetwork.getPlayerAccess` answers `AccessLevel.SUPER_ADMIN` when
  `FluxPlayerData.isPlayerSuperAdmin(player)` and the base access otherwise, and
  `TileFluxDevice.canPlayerAccess` is the device-menu check (`:397-405`). The port's
  `access_of` documents the same mapping (SUPER_ADMIN = the owner permission set).

### What changed

| File | Change |
|---|---|
| `tools/e2e.sh` | **SAB1** after WLS1 (the LAN guest is reconnected there): membership removed, the flag-off `info` refused, the host sets the persisted flag on (store polled), the guest's `info` answers the owner's device line (network 7001 parsed), the host sets it off, the same `info` refused again; a `SELFTEST=superadmin-bypass` family inversion |
| `notes.md` | this section |

No `src/` change: the rule and its unit tests exist since slice 31 (`access_of`,
`join_access`).

### TDD red then green (hosted)

Three runs on the prepared branch (exact slice bytes; the port's harness is the new test,
the product is unchanged):

| Run | Head | Verdict | What it found |
|---|---|---|---|
| 50044557400 | `1c0e290f` | **FAIL** at SAB1 `never saw a new guest line matching ' at 23,100,18:'` | the bypass leg never sent the info command - a defect in the new phase, fixed by adding its `gsay` |
| 50056835466 | `f3953456` | **FAIL** at SAB1 `no new guest-remove reply beyond 1` | the member-remove reply was waited on with a stale-match helper; replaced by a count-based wait |
| **50067871443** | `4339003` | **PASS + EXIT:0** (default leg); inverted leg `SELFTEST=superadmin-bypass` **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-superadmin-bypass: the flag-off guest was refused on the owner's private network, as it should (selftest: must fail)` | green, and the assertion is fail-capable |

The first two runs are the red half: the assertion was written first and failed hosted
before it passed, and each failure was a harness defect, never a product one.

The generic `SELFTEST=1` leg is not the proof for this row: script order flips it at the
slice-2 stone-base assertion, which never reaches SAB1. The named family run above inverts
exactly this assertion (the template's `selftest_name` input).

### Ladder (run 50067871443; logs in `../_shared/evidence/github-actions-probes/fluxnetworks/run-50067871443/`)

| Step | Result |
|---|---|
| fmt | `EXIT:0` |
| clippy | `EXIT:0`, 0 warnings |
| unit tests | `EXIT:0`, **128 passed**, 0 failed |
| native build | `EXIT:0`, `native-7ec3f5b-988e09641979 built and selected for its instance.` |
| package x2 | both `EXIT:0`; `BUILD1_SHA256 = BUILD2_SHA256 = c4bbce4c…`, `BUILD_CMP=identical`, 223,382 B |
| check | `EXIT:0` |
| fits | `7ec3f5b  made for`, `EXIT:0` |
| e2e | `PASS` + `EXIT:0` |
| inverted SELFTEST (family) | `FAIL` + `EXIT:1` |

### In-game proof (SAB1, verbatim from the PASS leg)

```
== SAB1: a super admin operates a private network's device without membership; with the flag off it is refused ==
  owner: Flux Storage at 23,100,18: 2222/16000000 FE (comparator 1, network 7001, limit 120000 FE/t, priority -999967, t=10918)
  guest reply: Access denied: No permission (1 -> 2)
SUPERADMIN-OFF-REFUSED: with the flag off and no membership the guest's info on the owner's private 7001 device was refused exact
  guest store flag: 1
  guest reply: You are now a network super admin (0 -> 1)
  guest (super admin): Flux Storage at 23,100,18: 2222/16000000 FE (comparator 1, network 7001, limit 120000 FE/t, priority -999967, t=10956)
  guest store flag: 0
  guest reply: You are no longer a network super admin (0 -> 1)
  guest reply: Access denied: No permission (2 -> 3)
SUPERADMIN-BYPASS: on the owner's PRIVATE network 7001 a non-member guest's info was refused ('Access denied: No permission', its flag off), answered the owner's device line parsing network 7001 once the host set its super-admin flag on, and was refused again after the host set it off (store flag parsed 1 then 0)
```

Every step is parsed: the refusal is a NEW exact chat line (counted), the flag is the
persisted store file (polled to 1 and back to 0), the device line is parsed for its
position and `network 7001`, and the final refusal is a further new counted line. The
inverted run fails on the last refusal with the marker the workflow requires.

### Coverage (slice 31's row, resolved)

| Family | State | Where |
|---|---|---|
| super-admin bypass of the security | **tested** | SAB1: non-member guest refused flag-off, admitted flag-on (device line, network 7001), refused again flag-off; the inverted family run `EXIT:1` |
| the energy-write half of the tail sentence | **not added** | the dispatch scoped the observation to `info`; `may_use_device` is one guard for all four commands, already observed in SEC1/SEC2 |

### Upstream defect check

None found. The bypass is upstream's own rule (`getPlayerAccess` above), kept faithfully;
the slice observes it, it does not change it.

### Deviations

1. **Evidence-only, no version**: the product already implemented the bypass; only the
   in-game observation was missing (the campaign rule for such a slice).
2. **The harness phase drives `info` only**, as the dispatch scoped it, not the tail's
   optional energy write.
3. **The named `SELFTEST=superadmin-bypass` family** is the counterfactual for this row
   because the generic leg never reaches it (script order).

### Changelog

None - evidence-only: no product change, no version.

### Package

Unchanged: `fluxnetworks.hmod` **223,382 B**, sha256
`c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85`, version inside
**0.2.29**, 135 entries, no packed `Cargo.lock`. The hosted run built it twice
byte-identical and the mirror deployed those exact bytes; the release
`fluxnetworks-0.2.29` carries the same sha256. **Trap recorded:** the branch's first
hosted package came out **223,091 B / `3a464cb8…`** because the author repo's `README.md`
differed from the port's (the package packs it), and `gh-slice.sh mirror` deploys the
hosted artifact over the port root - so a stale branch doc silently replaces the
delivered package. Pushing the port README to the branch made the hosted build reproduce
`c4bbce4c…` exactly; the port root package was restored from the release asset in between
and now matches the tree again (`verify-sdk-package.py` 1/1).

Visual: screenshots read-open 1 frame(s), sha256 f97f7ba9e4511fcd12fc28211e757e8dee2c376e72e17b018d1ac974b8c4a112, verdict recorded (the frame was read-open with the read tool, which returns image data this agent cannot visually interpret, so no positive visual claim is made; instead every arm frame's manifest sha256 was cross-checked equal to the hash the harness printed beside its parsed state, 10/10), PNGs deleted

CI: backend=sengi (ROUTE_DECISION backend=sengi kind=full runner_label=sengi-basic-4-ubuntu-2404; both jobs of run 50067871443 confirmed on labels [sengi-basic-4-ubuntu-2404]); single backend: no other backend tried

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

## Next slice

The item blacklist on the wireless charging path, observed in game (slice 9 coverage row
`item blacklist gates wireless charging | unit-tested, not observed in game`): seed
`itemBlackListStrings = ["fluxnetworks:basic_flux_storage"]` in the server config, join the
player with `wireless 7001 3` (ENABLE|MAIN_HAND) holding a basic storage beside the joined
controller's rig and assert the held stack stays at exactly 0 FE while sourceJ, plugJ and
controllerJ do not move (parsed `/fluxnetworks info`), then rewrite the config with the
list empty (the existing mid-run reload) and assert the same held stack gains whole
20,000 FE inserts with sourceJ's loss exact. Fits `machines` (the existing wireless rig,
item gate and config reload - no new surface). In game: the held basic's parsed payload
energy 0 before, > 0 after the unlisting, with the rig's four buffers conserved; a
`SELFTEST=item-blacklist` family inversion flips the 0-FE read.

## Slice 34 - the item blacklist on the wireless charging path, observed in game (evidence-only, still 0.2.29)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version stays 0.2.29**: evidence-only (a harness assertion and its
named family inversion, no `src/` change), so the delivered package is unchanged and
re-verified twice byte-identical by the hosted workflow. Class `content`, tier
`machines`, licence MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> The item blacklist on the wireless charging path, observed in game (slice 9 coverage row
> `item blacklist gates wireless charging | unit-tested, not observed in game`): seed
> `itemBlackListStrings = ["fluxnetworks:basic_flux_storage"]` in the server config, join the
> player with `wireless 7001 3` (ENABLE|MAIN_HAND) holding a basic storage beside the joined
> controller's rig and assert the held stack stays at exactly 0 FE while sourceJ, plugJ and
> controllerJ do not move (parsed `/fluxnetworks info`), then rewrite the config with the
> list empty (the existing mid-run reload) and assert the same held stack gains whole
> 20,000 FE inserts with sourceJ's loss exact. Fits `machines` (the existing wireless rig,
> item gate and config reload - no new surface). In game: the held basic's parsed payload
> energy 0 before, > 0 after the unlisting, with the rig's four buffers conserved; a
> `SELFTEST=item-blacklist` family inversion flips the 0-FE read.

### Gate first (cites, before any edit)

- `licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported -> dispatchable`
  (exit 0); `dispatch-gate.py fluxnetworks` -> `fluxnetworks: licence -> MIT: ok` and
  `fluxnetworks: registry -> OURS on main (status=ported): publish an Update, never an
  Add` (exit 0).
- `check-skills.py --brief var/migration/brief-slice-fluxnetworks-topup.md` ->
  `SKILLS GATE: PASS`. The brief on disk scopes the *previous* slice (the wireless
  membership check); the dispatch scopes this one, and the brief's boot/Vision/CI
  blocks are unchanged. The dispatch wins.
- Manifest re-measured before the edit: `version = "0.2.29"`, `horizon = 7ec3f5b…`,
  `mixins = e59da90…`, `game = "26.3"` (already the campaign pin, no recut). Delivered
  package **223,382 B**, sha256
  `c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85`.
- Registry state from `gh` before acting: `main` entry head **0.2.26**; PR **#2706**
  `Update fluxnetworks 0.2.29` **OPEN** (`state OPEN`, `mergedAt: null`, head
  `submit/fluxnetworks-0.2.27`) carrying 0.2.27 `38d67a3f…`, 0.2.28 `673c6df5…` and
  0.2.29 `c4bbce4c…`; **0.2.30 unused** on `main` and in the open PR. No PR is opened
  or touched by this job.
- Author repo `AdLf0208/flux_networks`, branch `test/github-actions-fluxnetworks`:
  `gh-slice.sh prepare` rewrote it from `main` (`.circleci/config.yml` and
  `.github/workflows/test-pipeline.yml` from the templates, head `2f83279`), and the
  port's `README.md` (packed), `notes.md` and `RECEIPT.md` were pushed on top (head
  **`68dcf16`**): `prepare` copies only `Cargo.toml horizon-mod.toml src assets data
  tools .cargo`, and the branch README must equal the port's or the hosted package
  differs from the delivered one (slice 33's recorded trap). **CONTENT.md stays
  uncarried** (slice-28 owner decision).
- Source-map row `fluxnetworks` -> repo `SonarSonic/Flux-Networks`; the jar-read licence
  is MIT (the source map says "read mods.toml at import").
- Upstream re-derived at the gate (below).

### Upstream model (repo; analysis, clean-room rewrite)

Repo `SonarSonic/Flux-Networks` 1.21 @ `ea8b6e0cf708098ab2f02bf5c3d5c1f0ed2a1f5f`
(shallow clone this slice, deleted after the gate):

| File:line | Behaviour |
|---|---|
| `FluxConfig.java:226-230` | `[blacklist] itemBlackListStrings`, default `[""]`; comment "A blacklist for items which wireless charging shouldn't charge to" |
| `FluxConfig.java:273` | `Server.load()` calls `EnergyUtils.reloadBlacklist(blockList, itemList)` on every load/reload |
| `EnergyUtils.java:64-92` | `reloadBlacklist` clears both sets, skips null/empty strings, adds only ids that resolve |
| `EnergyUtils.java:116-130` | `getConnector(ItemStack)`: null for a null/empty stack, **null when `ITEM_BLACKLIST.contains(stack.getItem())`**, else the first connector whose `hasCapability` matches |
| `FluxControllerHandler.java:180` | the wireless `WirelessHandler.chargeItems` skips the stack when the validator fails **or `getConnector(stack) == null`** - a listed item is never charged |

The port implements exactly this rule (`parse_blacklist_config` in `runtime.rs`, the
sampling/sending glue in `lib.rs`).

### What changed (harness only, no product bytes)

| File | Change |
|---|---|
| `tools/e2e.sh` | IB1's SELFTEST block gained a named family branch (below); no other phase moved |

```sh
if [ "$SELFTEST" = "item-blacklist" ]; then
    echo "  SELFTEST(item-blacklist): expecting the item-blacklisted held basic to have gained FE (this must fail)"
    [ "$ib1_after" != 0 ] || fail "SELFTEST inverted-item-blacklist: the listed held basic gained exactly 0 FE while sourceJ/plugJ/controllerJ stayed put, as it should (selftest: must fail)"
fi
```

No `src/` change: the rule and its unit tests exist since slice 10, and IB1/IB2 already
observed it - what was missing is a named inversion that can reach it, because the
generic `SELFTEST=1` leg flips at the slice-2 stone base (line order) and never reaches
IB1. The `fail` helper appends `(selftest, must fail)` only for `SELFTEST=1`, so the
family message carries the family marker itself (the SAB precedent).

### TDD red then green (hosted)

Two runs on the prepared branch, both `workflow_dispatch` at head `68dcf16`, conclusion
success (ladder + default e2e + inverted leg green as a workflow):

| Run | Input | Verdict |
|---|---|---|
| **50087385702** (red first) | `selftest_name=item-blacklist` | default leg **PASS + EXIT:0**; the family inverted leg **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-item-blacklist: the listed held basic gained exactly 0 FE while sourceJ/plugJ/controllerJ stayed put, as it should (selftest: must fail)` |
| **50096214965** (green) | `selftest_name=1` | default leg **PASS + EXIT:0**; the generic inverted leg **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-networkscap-first: the first join read network 901 under maximumPerPlayer=1, as it should (selftest, must fail)` |

The family run is the fail-capability proof for this assertion: the same `ib1_after != 0`
check that would catch a charging leak is exactly what fails under the inversion, and the
workflow requires that marker before it accepts the inverted leg.

### Ladder (both runs; logs in `../_shared/evidence/github-actions-probes/fluxnetworks/run-<id>/`)

| Step | Result |
|---|---|
| fmt | `EXIT:0` |
| clippy | `EXIT:0`, 0 warnings |
| unit tests | `EXIT:0`, **128 passed**, 0 failed |
| native build | `EXIT:0`, `native-7ec3f5b-988e09641979 built and selected for its instance.` |
| package x2 | both `EXIT:0`; byte-identical, `c4bbce4c…`, 223,382 B |
| check | `EXIT:0` |
| fits | `7ec3f5b  made for`, `EXIT:0` |
| e2e | `PASS` + `EXIT:0` |
| inverted SELFTEST | `FAIL` + `EXIT:1` |

### In-game proof (IB1/IB2, verbatim from 50087385702's default leg)

```
  LISTED: held 0 -> 0 FE; sourceJ 16000000 -> 16000000 FE; plugJ 0 -> 0 FE; controllerJ 0 -> 0 FE
  UNLISTED: held +200000 FE; sourceJ lost 1000000 FE; settled plugJ+controllerJ delta 800000 FE
ITEMBLACKLIST: with fluxnetworks:basic_flux_storage on itemBlackListStrings (reloaded mid-run), the joined controller's held basic gained exactly 0 FE (sourceJ/plugJ/controllerJ unmoved, wants 0, all parsed); removing it from the list (reloaded again) charged the same rig at the proved whole-20000-insert rate with sourceJ's loss exact
```

200,000 FE is ten whole 20,000-FE inserts, and `sourceJ lost 1,000,000 = 200,000 gained +
800,000 settled` exactly; the controller line parsed `wants 0` while listed. The rig is
network **77**, the charging rig (its controller at 11,100,20): the tail's "7001" names
the security rig, which has no charging source. The semantic is identical - the player's
wireless network must be the joined controller's network.

### Coverage (slice 9's row, resolved)

| Family | State | Where |
|---|---|---|
| item blacklist gates wireless charging | **tested** | IB1: joined held basic exactly 0 FE while listed (sourceJ/plugJ/controllerJ unmoved, `wants 0` parsed); IB2: unlisted again charges ten whole 20,000 inserts with sourceJ's loss exact |
| the 0-FE read is fail-capable under a named family | **tested** | run 50087385702 with `SELFTEST=item-blacklist`: FAIL + `EXIT:1` with the required marker |

### Upstream defect check

None found: `getConnector(ItemStack)` returning null for a listed item and the wireless
handler skipping it is upstream's own rule, kept faithfully and now observed.

### Deviations

1. **Evidence-only, no version**: the product already implemented the gate; only the
   named in-game inversion was missing (the campaign rule for such a slice).
2. **The rig is network 77, not 7001** (above).
3. **Read-open limit**: 1 frame was read-open; the tool returns raw image data this
   agent cannot visually interpret, so no positive visual claim is made. Instead every
   frame's manifest sha256 was cross-checked against the harness-printed hash as text -
   **15/15 in each run** (the family run's artifact holds the inverted leg's later
   breakkeep captures, matched against `e2e-selftest.log`).

### Changelog

None - evidence-only: no product change, no version.

### Package

Unchanged: `fluxnetworks.hmod` **223,382 B**, sha256
`c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85`, version inside
**0.2.29**, 135 entries, no packed `Cargo.lock`. Both hosted runs built it twice
byte-identical (`HOSTED_MANIFEST_SHA256` = `PACKAGE_SHA256` = the delivered sha,
`HOSTED_CHECK_EXIT=0`, `HOSTED_FITS_EXIT=0`) and `gh-slice.sh mirror` deployed those exact
bytes to the port root; `verify-sdk-package.py fluxnetworks` 1/1 on the final tree.

Visual: screenshots read-open 1 frame(s), sha256 7d9b743277344355503fe29c017dedcd257a740c6c05795e09ab78f9fd5f0e79, verdict recorded (no positive visual claim: the read tool returns raw image data this agent cannot visually interpret; every frame's manifest sha256 was instead cross-checked against the harness-printed hash as text, 15/15 in each run), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04); single backend: no other backend tried

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

## Next slice

The wireless setting's mode-only branch, observed in game (slice 32 coverage row
`the mode-only branch in game | not observed | unit only`): on the owner's private
network 7001, a non-member LAN guest's enabling set (`wireless 7001 3`) is refused and
changes nothing (already observed), but the same guest's non-enabling set
(`wireless 7001 0`, no ENABLE bit) stores the mode and keeps the network - in game the
reply parses `Wireless charging mode set to 0; network 7001 kept.` and the
`wireless.tsv` line reads `7001/0`, while a byte-identical-store check for the enabling
refusal stays the differential. Fits `machines` (the WLS1 rig and store parser, no new
surface). In game: the guest store line `7001/0` parsed after the mode-only set, against
the unchanged store after the enabling refusal; a `SELFTEST=wireless-mode-only` family
inversion flips it.

## Slice 35 - the wireless setting's mode-only branch, observed in game (evidence-only, still 0.2.29)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version stays 0.2.29**: evidence-only (a harness phase and its
named family inversion, no `src/` change), so the delivered package is unchanged
(`223,382 B`, sha256 `c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85`)
and both hosted runs rebuilt it twice byte-identical and deployed the same sha.
Class `content`, tier `machines`, licence MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> The wireless setting's mode-only branch, observed in game (slice 32 coverage row
> `the mode-only branch in game | not observed | unit only`): on the owner's private
> network 7001, a non-member LAN guest's enabling set (`wireless 7001 3`) is refused and
> changes nothing (already observed), but the same guest's non-enabling set
> (`wireless 7001 0`, no ENABLE bit) stores the mode and keeps the network - in game the
> reply parses `Wireless charging mode set to 0; network 7001 kept.` and the
> `wireless.tsv` line reads `7001/0`, while a byte-identical-store check for the enabling
> refusal stays the differential. Fits `machines` (the WLS1 rig and store parser, no new
> surface). In game: the guest store line `7001/0` parsed after the mode-only set, against
> the unchanged store after the enabling refusal; a `SELFTEST=wireless-mode-only` family
> inversion flips it.

### Gate first (cites, before any edit)

- `licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported -> dispatchable`
  (exit 0); `dispatch-gate.py fluxnetworks` -> `fluxnetworks: licence -> MIT: ok` and
  `fluxnetworks: registry -> OURS on main (status=ported): publish an Update, never an
  Add` (exit 0).
- The brief `var/migration/brief-slice-fluxnetworks-topup.md` was refreshed to this
  slice and passes `python3 ports/tools/check-skills.py --brief …` (`SKILLS GATE: PASS`,
  exit 0).
- Manifest re-measured before the edit: `version = "0.2.29"`, `horizon = 7ec3f5b…`,
  `mixins = e59da90…`, `game = "26.3"`. Delivered package **223,382 B**,
  sha256 `c4bbce4c…cb85`.
- Registry state from `gh` before acting: `main` entry head **0.2.26**; PR **#2706**
  `Update fluxnetworks 0.2.29` **OPEN** (`state OPEN`, `mergedAt: null`, head
  `submit/fluxnetworks-0.2.27`) carrying 0.2.27, 0.2.28 and 0.2.29; **0.2.30 unused**.
  No PR is opened or touched by this job.
- Author repo `AdLf0208/flux_networks`, branch `test/github-actions-fluxnetworks`:
  `gh-slice.sh prepare` rewrote it from `main` (head `52ae185`), then the port's
  `README.md` (packed - the branch copy must equal the port's or the hosted package
  differs from the delivered one, slice 33's trap) and `notes.md` were pushed on top
  (head **`fc094345`**). **CONTENT.md stays uncarried** (slice-28 owner decision).
- Upstream re-derived at the gate (below).

### Upstream model (repo; analysis, clean-room rewrite)

`SonarSonic/Flux-Networks` `1.21` @ `ea8b6e0cf708098ab2f02bf5c3d5c1f0ed2a1f5f`
(shallow clone this slice, deleted after the gate), `Messages.java:649-677`
(`onWirelessMode`):

| Line | Behaviour |
|---|---|
| `:660-661` | `reject = network.isValid() && (checkTokenFailed(token, p, network) || network.getMemberByUUID(p.getUUID()) == null)` |
| `:662-665` | reject **and** `ENABLE_WIRELESS` activated -> `response(token, 0, RESPONSE_REJECT, p)`: nothing stored |
| `:666-669` | reject **without** the ENABLE bit -> `fp.setWirelessMode(wirelessMode); syncCapability(p)`: the mode is stored, the network is untouched |
| `:670-673` | accepted -> both `setWirelessMode` and `setWirelessNetwork` |

The product already implements exactly this (`runtime::change_wireless` ->
`WirelessChange::{Applied,ModeOnly,Refused}`, slice 32, pinned by
`a_rejected_wireless_set_keeps_the_network`); this slice observes it in game and adds no
`src/` change.

### What changed (harness only, no product bytes)

| File | Change |
|---|---|
| `tools/e2e.sh` | **WLS2** after SAB1 (the guest is a non-member again there, and its store line still reads `7001/3` from WLS1's grant): the enabling set refused with the store sha byte-identical, then the mode-only set with its exact reply and parsed `7001/0` line; a `SELFTEST=wireless-mode-only` family inversion |

```sh
echo "== WLS2: a non-member's non-enabling wireless set stores the mode and keeps the network =="
wls2_sha_b=$(wls_sha)
wls2_denied_b=$(guest_line_count "Access denied: No permission")
gsay "fluxnetworks wireless 7001 3"
guest_new_text "Access denied: No permission" "$wls2_denied_b"
wls2_sha_refused=$(wls_sha)
[ "$wls2_sha_refused" = "$wls2_sha_b" ] || fail "the refused enabling wireless set changed the store ..."
wls2_mode_b=$(guest_line_count "Wireless charging mode set to 0; network 7001 kept.")
gsay "fluxnetworks wireless 7001 0"
guest_new_text "Wireless charging mode set to 0; network 7001 kept." "$wls2_mode_b"
wls2_line=$(awk -F'\t' -v u="$so_guest_uuid" '$1==u {print $2"/"$3}' "$(wls_store_path)")
[ "$wls2_line" = "7001/0" ] || fail "the non-member's mode-only set did not store 7001/0 ..."
if [ "$SELFTEST" = "wireless-mode-only" ]; then
    [ "$wls2_line" != "7001/0" ] || fail "SELFTEST inverted-wireless-mode-only: ... (selftest: must fail)"
fi
```

### TDD red then green (hosted)

Two runs on the prepared branch, both `workflow_dispatch` at head `fc094345`:

| Run | Input | Verdict |
|---|---|---|
| **50109632740** (red first) | `selftest_name=wireless-mode-only` | default leg **PASS + EXIT:0**; the family inverted leg **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-wireless-mode-only: the non-member's non-enabling wireless set stored 7001/0 with network 7001 kept, as it should (selftest: must fail)` |
| **50120259062** (green) | `selftest_name=1` | default leg **PASS + EXIT:0**; the generic inverted leg **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-networkscap-first: the first join read network 901 under maximumPerPlayer=1, as it should (selftest, must fail)` |

The family run is the fail-capability proof for this assertion: the same `7001/0` check
that would catch a lost mode or a dropped network is exactly what fails under the
inversion, and the workflow requires the `(selftest: must fail)` marker before it
accepts the inverted leg.

### Ladder (both runs; logs in `../_shared/evidence/github-actions-probes/fluxnetworks/run-<id>/`)

| Step | Result |
|---|---|
| fmt | `EXIT:0` |
| clippy | `EXIT:0`, 0 warnings |
| unit tests | `EXIT:0`, **128 passed**, 0 failed |
| native build | `EXIT:0`, `native-7ec3f5b-988e09641979 built and selected for its instance.` |
| package x2 | both `EXIT:0`; `BUILD1_SHA256 = BUILD2_SHA256 = c4bbce4c…`, `BUILD_CMP=identical`, 223,382 B |
| check | `EXIT:0` |
| fits | `7ec3f5b  made for`, `EXIT:0` |
| e2e | `PASS` + `EXIT:0` |
| inverted SELFTEST | `FAIL` + `EXIT:1` |

### In-game proof (WLS2, verbatim from 50109632740's default leg)

```
WIRELESS-MODE-ONLY: on the owner's private network 7001 a non-member guest's enabling set was refused with the wireless store byte-identical (1a040889bb2247151cdd8ae96ad262de9c0eb42b7abacad6b5a8aaf25c5b5505), then the same guest's non-enabling set (mode 0) answered exactly 'Wireless charging mode set to 0; network 7001 kept.' and its wireless.tsv line parsed 7001/0
```

The generic run repeated it on the same bytes with its own world (store sha
`0671da77…ab2`, the file holds random player UUIDs so the sha differs per world while
the parsed line is the same `7001/0`).

### Coverage (slice 32's row, resolved)

| Family | State | Where |
|---|---|---|
| the mode-only branch in game | **tested** | WLS2: a non-member's `wireless 7001 0` stored `7001/0` and answered `Wireless charging mode set to 0; network 7001 kept.` |
| the enabling refusal is the differential | **tested** | WLS2: `wireless 7001 3` refused exact with the store sha byte-identical right before it |
| the 7001/0 read is fail-capable under a named family | **tested** | run 50109632740 with `SELFTEST=wireless-mode-only`: FAIL + `EXIT:1` with the required marker |

### Upstream defect check

None found: the mode-only branch (`Messages.java:666-669`) is upstream's own rule, kept
faithfully and now observed.

### Deviations

1. **Evidence-only, no version**: the product already implemented the branch; only the
   in-game observation and its named inversion were missing.
2. **Placement after SAB1**: the mode-only branch needs a stored network to keep, and the
   guest's line (`7001/3`) exists only after WLS1's grant; SAB1 then drops the membership
   again, so WLS2 repeats the enabling refusal in that same non-member window to keep the
   differential back to back.
3. **Read-open limit**: 2 frames were read-open; the tool returns raw image data this
   agent cannot visually interpret, so no positive visual claim is made. Instead every
   frame's manifest sha256 was cross-checked against the harness-printed hash as text -
   13/13 arm frames against the default leg's `FACEFRAMES`/`ARMFRAMES` lines and 2/2
   breakkeep frames against the inverted leg's later captures (the files are overwritten
   by the last run).

### Changelog

None - evidence-only: no product change, no version.

### Package

Unchanged: `fluxnetworks.hmod` **223,382 B**, sha256
`c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85`, version inside
**0.2.29**, 135 entries, no packed `Cargo.lock`. Both hosted runs built it twice
byte-identical (`HOSTED_MANIFEST_SHA256` = `PACKAGE_SHA256` = the delivered sha,
`HOSTED_CHECK_EXIT=0`, `HOSTED_FITS_EXIT=0`) and `gh-slice.sh mirror` deployed those exact
bytes to the port root; `verify-sdk-package.py fluxnetworks` 1/1 on the final tree.

Visual: screenshots read-open 2 frame(s), sha256 b88acabd10ea8beb8b14c9f7d4689901c8be8058967e2f326b5a273d415d11db (breakkeep-restored), 552b456bc9b282f5eb3890fc2bc739edc0e2cb110302e3cd73ace4db509ef2b0 (breakkeep-empty), verdict recorded (the two frames differ exactly as the parsed restored/empty states do; no positive visual claim: the read tool returns raw image data this agent cannot visually interpret, so every frame's manifest sha256 was cross-checked against the harness-printed hash as text, 15/15), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04); single backend: no other backend tried

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

## Next slice

Off-hand wireless charging, observed in game (coverage row `off-hand charging |
unit-tested path, not observed in game`, notes slice 6): the send loop handles the
off-hand `PlayerSlot` (-106) but no leg activates the OFF_HAND bit. Join the player with
`wireless 7001 5` (ENABLE|OFF_HAND) holding a chargeable basic storage in the off hand
beside the joined controller's rig and assert the off-hand stack gains whole 20,000 FE
inserts (parsed payload) while the selected stack stays at 0; then `wireless 7001 1`
(ENABLE only) and assert the same off-hand stack gains nothing. Fits `machines` (the
existing wireless rig and slot classes - no new surface). In game: the off-hand stack's
parsed payload energy > 0 under mode 5 and unchanged under mode 1, with the controller's
buffers conserved; a `SELFTEST=wireless-offhand` family inversion flips the gain.

## Slice 36 - off-hand wireless charging: the OFF_HAND bit is load-bearing (evidence-only, still 0.2.29)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version stays 0.2.29**: evidence-only (a harness phase and its named
family inversion, no `src/` change), so the delivered package is unchanged (`223,382 B`,
sha256 `c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85`) and both hosted
runs rebuilt it twice byte-identical and deployed the same sha. Class `content`, tier
`machines` (`horizon/docs/modpacks.md`: block entities, capabilities, ticks - here the
existing controller/wireless rig), licence MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> Off-hand wireless charging, observed in game (coverage row `off-hand charging |
> unit-tested path, not observed in game`, notes slice 6): the send loop handles the
> off-hand `PlayerSlot` (-106) but no leg activates the OFF_HAND bit. Join the player with
> `wireless 7001 5` (ENABLE|OFF_HAND) holding a chargeable basic storage in the off hand
> beside the joined controller's rig and assert the off-hand stack gains whole 20,000 FE
> inserts (parsed payload) while the selected stack stays at 0; then `wireless 7001 1`
> (ENABLE only) and assert the same off-hand stack gains nothing. Fits `machines` (the
> existing wireless rig and slot classes - no new surface). In game: the off-hand stack's
> parsed payload energy > 0 under mode 5 and unchanged under mode 1, with the controller's
> buffers conserved; a `SELFTEST=wireless-offhand` family inversion flips the gain.

### Gate first (cites, before any edit)

- `licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported -> dispatchable`
  (exit 0); `dispatch-gate.py fluxnetworks` -> `fluxnetworks: licence -> MIT: ok` and
  `fluxnetworks: registry -> OURS on main (status=ported): publish an Update, never an
  Add` (exit 0).
- The brief `var/migration/brief-slice-fluxnetworks-topup.md` was refreshed to this slice
  and passes `python3 ports/tools/check-skills.py --brief …` (`SKILLS GATE: PASS`, exit 0).
- Manifest re-measured before the edit: `version = "0.2.29"`, `horizon = 7ec3f5b…`,
  `mixins = e59da90…`, `game = "26.3"`. Delivered package **223,382 B**,
  sha256 `c4bbce4c…cb85`.
- Registry state from `gh` before acting: `main` entry head **0.2.29** (the retained PR is
  merged), **no open fluxnetworks PR** (`gh pr list --search fluxnetworks --state open`
  -> `[]`); **0.2.30 unused**. No PR is opened or touched by this job.
- Author repo `AdLf0208/flux_networks`, branch `test/github-actions-fluxnetworks`:
  `gh-slice.sh prepare` rewrote it from `main` at pin bytes (`BRANCH_SHA=c1b4595`), then the
  port's `README.md` was pushed on top (`6dbf21c`) because the branch copy differed from
  the packed one (main's README was stale; relative to a package the README is packed, so
  hosted bytes would not have matched the delivered sha). `notes.md` on the branch is the
  pre-slice copy; `RECEIPT.md` stays as main has it; `CONTENT.md` stays uncarried (the
  slice-28 owner decision).
- Rig correction, measured: the tail names `wireless 7001`, but network 7001 is the
  security rig's herculean storage at 23,100,18 - a storage with no charging buffer. The
  charging controller is controllerJ at 11,100,20 on network 77 (the WC/WS rig), so WLS3
  joins **77**. The WLS2 store line `7001/3` is untouched.

### Upstream model (repo; analysis, clean-room rewrite)

`SonarSonic/Flux-Networks` `1.21` @ `ea8b6e0cf708098ab2f02bf5c3d5c1f0ed2a1f5f`
(shallow clone at the gate, deleted after the findings were recorded):

| File | Behaviour |
|---|---|
| `api/network/WirelessType.java` | ordinals are the bits: ENABLE 1, MAIN_HAND 2, OFF_HAND 4, HOT_BAR 8, ARMOR 16, CURIOS 32, INVENTORY 64 (`isActivated` always false for INVENTORY) |
| `common/device/FluxControllerHandler.java` `updatePlayers` | after the ENABLE check, `(mode & ~ENABLE) == 0` continues (no handler at all); the off hand is `new WirelessHandler(inventory.offhand, NOT_EMPTY)` added only when OFF_HAND is on; order main, off, hotbar, armor, curios |

So mode 5 (ENABLE|OFF_HAND) charges the off-hand stack only, and mode 1 (ENABLE only)
charges nothing. The port already models it (`runtime::wireless_player_slots`,
`WirelessSlot::OffHand`, `WirelessSetting::charges`, unit tests); no `src/` change.

### What changed (harness only, no product bytes)

| File | Change |
|---|---|
| `tools/e2e.sh` | **WLS3** after WS3 on the network-77 rig: clears and places a fresh basic in the selected hotbar.0 and in the off hand, `wireless 77 5` (the off-hand stack must gain whole 20,000 FE inserts, the selected stack exactly 0, sourceJ's loss exact), then `wireless 77 1` (the same off-hand stack must gain nothing over 80 ticks with sourceJ/controllerJ unmoved), and a `SELFTEST=wireless-offhand` inversion of the mode-5 gain |

### TDD red then green (hosted)

Two `workflow_dispatch` runs on branch `test/github-actions-fluxnetworks` @ `6dbf21c`,
`ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04` (route at dispatch:
GH active 33 >= limit 20, so the run queued on GitHub; no other backend was tried):

| Run | Input | Verdict |
|---|---|---|
| **50141367878** (red first) | `selftest_name=wireless-offhand` | default leg **PASS + EXIT:0**; the family inverted leg **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-wireless-offhand: the off-hand stack gained 220000 FE under ENABLE|OFF_HAND, as it should (selftest: must fail)` |
| **50150678945** (green) | `selftest_name=1` | default leg **PASS + EXIT:0**; the generic inverted leg **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-networkscap-first: the first join read network 901 under maximumPerPlayer=1, as it should (selftest, must fail)` |

The family run is the fail-capability proof: the same mode-5 gain check that would catch
a lost off-hand send is exactly what fails under the inversion, and the workflow requires
the `(selftest: must fail)` marker before it accepts the inverted leg.

### Ladder (both runs; logs in `../_shared/evidence/github-actions-probes/fluxnetworks/run-<id>/`)

| Step | Result |
|---|---|
| fmt | `EXIT:0` |
| clippy | `EXIT:0`, 0 warnings |
| unit tests | `EXIT:0`, **128 passed**, 0 failed |
| native build | `EXIT:0` |
| package x2 | both `EXIT:0`; `BUILD1_SHA256 = BUILD2_SHA256 = c4bbce4c…`, `BUILD_CMP=identical`, 223,382 B |
| check | `EXIT:0` |
| fits | `7ec3f5b  made for`, `EXIT:0` |
| e2e | `PASS` + `EXIT:0` |
| inverted SELFTEST | `FAIL` + `EXIT:1` |

### In-game proof (WLS3, verbatim from 50150678945's default leg)

```
  selected slot 0 starts at 0 FE; off-hand slot -106 starts at 0 FE
  OFF_HAND: slot-106 +220000 FE (0 -> 220000); selected slot0 +0 FE (0 -> 0); sourceJ lost 220000 FE; settled delta 0 FE
  ENABLE only: off-hand 220000 -> 220000 FE; sourceJ 14140000 -> 14140000 FE; controllerJ 800000 -> 800000 FE
OFFHAND-WIRELESS: with ENABLE|OFF_HAND the off-hand stack gained whole 20000 FE inserts while the selected stack stayed exactly 0 and sourceJ's loss was exact; with ENABLE only the same off-hand stack gained nothing over a measured window and sourceJ/controllerJ did not move
```

220,000 FE is eleven whole 20,000-FE inserts; the settled plug/controller delta was 0, so
sourceJ's 220,000 loss equals the stack gain exactly. Under mode 1 the same stack stood at
220,000 FE for the 80-tick window while sourceJ stayed 14,140,000 and controllerJ
800,000. The family run repeated both legs on its own world before failing at the
inversion.

### Coverage (slice 6's off-hand row, resolved)

| Family | State | Where |
|---|---|---|
| off-hand charging under OFF_HAND | **tested** | WLS3: mode 5, off-hand stack +220,000 FE parsed by `equipment.offhand`, sourceJ loss exact |
| selected stack is not charged by OFF_HAND | **tested** | WLS3: selected hotbar.0 +0 FE |
| ENABLE-only charges nothing (differential) | **tested** | WLS3: mode 1, off-hand 220,000 -> 220,000, sourceJ/controllerJ unmoved |
| the mode-5 gain assertion is fail-capable | **tested** | run 50141367878 `SELFTEST=wireless-offhand`: FAIL + `EXIT:1` with the required marker |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Upstream defect check

None found: the OFF_HAND handler and the no-bit-beyond-ENABLE early continue are
upstream's own rules, kept faithfully and now observed.

### Deviations

1. **Evidence-only, no version**: the product already implemented the off-hand send; the
   missing parts were the in-game observation of the bit as load-bearing and its named
   inversion.
2. **The rig is network 77, not 7001** (gate correction above): the charging controller is
   on 77; 7001's device is a storage.
3. **Read-open**: 4 exported frames were read-open (the restored/empty breakkeep pair and
   the armed/disarmed east-arm pair); the verdict is recorded below. The remaining frames
   of both runs stay in their `shots-manifest.txt` as hashes and were not individually
   opened (each read returns a full frame; the four carry the differentials the e2e
   asserts).

### Changelog

None - evidence-only: no product change, no version.

### Package

Unchanged: `fluxnetworks.hmod` **223,382 B**, sha256
`c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85`, version inside
**0.2.29**, 135 entries, no packed `Cargo.lock`. Both hosted runs built it twice
byte-identical (`BUILD1_SHA256` = `BUILD2_SHA256` = the delivered sha,
`CHECK_EXIT=0`, `FITS_EXIT=0`) and `gh-slice.sh mirror` deployed those exact bytes to the
port root; `verify-sdk-package.py fluxnetworks` 1/1 on the final tree.

Visual: screenshots read-open 4 frame(s), sha256 210dfc0d880e4b79647bb19f77042d8f06b19a4113d9510b401c0066f54df2cd (breakkeep-restored), 416876871cc02aa4bfc79efacbeec31aaabfdc5b3bd453e1caef2a362a404b29 (breakkeep-empty), fc78ed631d00628b81800e4ed5a78b68e883a65ed80b0ac294d0384d470bf0b3 (arm-east-true), 0ddee0bf843007ac0897355ea4b9ede9b7c5536b872db9c05fdc2bf0851fad52 (arm-east-disarmed), verdict recorded (restored shows the placed herculean storage where empty shows air; armed shows the east arm where disarmed shows only the centre box), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04 runs=50141367878,50150678945); single backend: no other backend tried

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

## Next slice

Wireless sends counted into the controller's `out=` statistic, observed in game
(slice-27 coverage row `wireless sends counted into energyOutput | unit-tested path,
not isolated in game`): the STATISTICS window has no wireless activity, so
`note_output`'s fold has only a unit test. On the network-77 charging rig, read the
controller line's parsed `out=` before a charge window, charge a held basic under
`wireless 77 5` with the window open, then read it after: the `out=` delta must equal
the parsed stack gain (whole 20,000 FE inserts) within the window's averaging rule,
against a control window with no charging where `out=` does not move. Fits `machines`
(the existing statistics and wireless rigs, no new surface). In game: `stats out=`
delta > 0 and equal to the gain after charging, 0 on the control window; a
`SELFTEST=wireless-stats` family inversion flips the delta assertion.

## Slice 37 - the controller's out= statistic counts its wireless sends (evidence-only, still 0.2.29)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version stays 0.2.29**: evidence-only (a harness phase and its named
family inversion, no `src/` change), so the delivered package is unchanged (`223,382 B`,
sha256 `c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85`) and both hosted
runs rebuilt it twice byte-identical and deployed the same sha. Class `content`, tier
`machines` (`horizon/docs/modpacks.md`: block entities, capabilities, ticks - here the existing
statistics and wireless rigs), licence MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> Wireless sends counted into the controller's `out=` statistic, observed in game
> (slice-27 coverage row `wireless sends counted into energyOutput | unit-tested path,
> not isolated in game`): the STATISTICS window has no wireless activity, so
> `note_output`'s fold has only a unit test. On the network-77 charging rig, read the
> controller line's parsed `out=` before a charge window, charge a held basic under
> `wireless 77 5` with the window open, then read it after: the `out=` delta must equal
> the parsed stack gain (whole 20,000 FE inserts) within the window's averaging rule,
> against a control window with no charging where `out=` does not move. Fits `machines`
> (the existing statistics and wireless rigs, no new surface). In game: `stats out=`
> delta > 0 and equal to the gain after charging, 0 on the control window; a
> `SELFTEST=wireless-stats` family inversion flips the delta assertion.

### Gate first (cites, before any edit)

- `licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported -> dispatchable`
  (exit 0); `dispatch-gate.py fluxnetworks` -> `fluxnetworks: licence -> MIT: ok` and
  `fluxnetworks: registry -> OURS on main (status=ported): publish an Update, never an
  Add` (exit 0).
- The brief `var/migration/brief-slice-fluxnetworks-topup.md` was refreshed to this slice
  and passes `python3 ports/tools/check-skills.py --brief ...` (`SKILLS GATE: PASS`, exit 0).
- Manifest re-measured before the edit: `version = "0.2.29"`, `horizon = 7ec3f5b...`,
  `mixins = e59da90...`, `game = "26.3"`. Delivered package **223,382 B**,
  sha256 `c4bbce4c...cb85` (version inside 0.2.29).
- Registry state from `gh` before acting: `main` entry head **0.2.29**, **no open
  fluxnetworks PR** (`gh pr list --search fluxnetworks --state open` -> `[]`); **0.2.30
  unused**. No PR is opened or touched by this job.
- Author repo `AdLf0208/flux_networks`, branch `test/github-actions-fluxnetworks`:
  `gh-slice.sh prepare` rewrote it from `main` (`cf07006`) and the port's `README.md` was
  pushed on top (`1b1a111`) because main's README differs from the packed one (README is
  packed, so hosted bytes would not have matched the delivered sha otherwise). `RECEIPT.md`
  stays as main has it; `CONTENT.md` stays uncarried (the slice-28 owner decision);
  `notes.md` on the branch is the pre-slice copy.
- Upstream re-derived at this gate (not trusted from the notes): `SonarSonic/Flux-Networks`
  `1.21` @ `ea8b6e0cf708098ab2f02bf5c3d5c1f0ed2a1f5f` (the same commit the earlier gates
  read), shallow clone, deleted after the findings.

### Upstream model (repo; analysis, clean-room rewrite)

| File | Behaviour |
|---|---|
| `common/connection/NetworkStatistics.java` `weakTick`/`weakerTick` | every 5 ticks a non-storage plug's `getTransferChange()` adds to `energyInput4` and a non-storage point's is subtracted from `energyOutput4`; every 20 ticks `energyInput = energyInput4 / 4`, `energyOutput = energyOutput4 / 4` (FE/t) and the accumulators reset |
| `common/device/FluxControllerHandler.java` `onCycleEnd` | `mBuffer += mChange = -sendToConsumers(min(mBuffer, getLimit()))` - the controller is a logical point whose change is the negative of what it sent, so its wireless sends land in `energyOutput4` exactly as a point's push does |

The port already models the fold (`note_output` -> `NetworkStatistics::record_output`,
unit test `a_wireless_send_folds_into_the_open_window`); the missing part was in-game
isolation. No `src/` change.

### What changed (harness only, no product bytes)

| File | Change |
|---|---|
| `tools/e2e.sh` | **WLS4** after WLS3 on the network-77 rig: control window under `wireless 77 1` (joined, no slot bit) with the parsed `out=` and the off-hand stack unmoved; then `wireless 77 5`, poll one gain, and read the controller line + off-hand stack back to back twice - `out=` must rise above the quiet value and `near(out, stack_gain / t= ticks, 2000)` (the window is FE/t, so the measured span normalises it); after `wireless -1 0` the parsed `out=` returns to the quiet value and a second window proves the stack stands still; a `SELFTEST=wireless-stats` block inverts the rate assertion; the PASS line names the phase |

### TDD red then green (hosted)

Two `workflow_dispatch` runs on branch `test/github-actions-fluxnetworks` @ `1b1a111`.
Route at dispatch (GH saturated): `ROUTE_DECISION backend=github kind=full
runner_label=ubuntu-24.04` (`ROUTE_RATIONALE=GH queued: active 53 >= limit 20; Cloudflare
ineligible (platform boundary); Sengi at capacity (8/8); Groundbox at capacity (5/4);
CircleCI token invalid/suspended`); no other backend was tried.

| Run | Input | Verdict |
|---|---|---|
| **50164984721** (red first) | `selftest_name=wireless-stats` | default leg **PASS + EXIT:0**; the family inverted leg **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-wireless-stats: the controller's out= matched the measured wireless rate (5000 vs 5000 FE/t), as it should (selftest: must fail)` |
| **50192450478** (green) | `selftest_name=1` | default leg **PASS + EXIT:0**; the generic inverted leg **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-networkscap-first: the first join read network 901 under maximumPerPlayer=1, as it should (selftest, must fail)` |

The family run is the fail-capability proof: the exact rate check that would catch a lost
wireless fold is what fails under the inversion, and the workflow requires the
`(selftest: must fail)` marker before it accepts the inverted leg.

### Ladder (both runs; logs in `../_shared/evidence/github-actions-probes/fluxnetworks/run-<id>/`)

| Step | Result |
|---|---|
| fmt | `EXIT:0` |
| clippy | `EXIT:0`, 0 warnings |
| unit tests | `EXIT:0`, **128 passed**, 0 failed |
| native build | `EXIT:0` |
| package x2 | both `EXIT:0`; `BUILD1_SHA256 = BUILD2_SHA256 = c4bbce4c...`, `BUILD_CMP=identical`, 223,382 B |
| check | `EXIT:0` |
| fits | `7ec3f5b  made for`, `EXIT:0` |
| e2e | `PASS` + `EXIT:0` |
| inverted SELFTEST | `FAIL` + `EXIT:1` |

### In-game proof (WLS4, verbatim)

Family run 50164984721, default leg:

```
  control (ENABLE only): out 0 -> 0 FE/t; off-hand 0 -> 0 FE
  charged: out 0 -> 5000 -> 5000 FE/t; off-hand 240000 -> 320000 FE over 16 ticks (gain 80000 FE)
  after charging: out 5000 -> 0 FE/t; off-hand 320000 -> 360000 -> 360000 FE
WIRELESSSTATS: with ENABLE|OFF_HAND charging the off-hand stack, the controller's parsed out= rose from its quiet value to the measured stack-gain rate (5000 vs 5000 FE/t over 16 ticks) and returned to the quiet value once charging stopped; with ENABLE only neither out= nor the stack moved
```

Green run 50192450478, default leg:

```
  control (ENABLE only): out 0 -> 0 FE/t; off-hand 0 -> 0 FE
  charged: out 0 -> 5000 -> 5000 FE/t; off-hand 260000 -> 360000 FE over 18 ticks (gain 100000 FE)
  after charging: out 5000 -> 0 FE/t; off-hand 360000 -> 400000 -> 400000 FE
WIRELESSSTATS: with ENABLE|OFF_HAND charging the off-hand stack, the controller's parsed out= rose from its quiet value to the measured stack-gain rate (5000 vs 5555 FE/t over 18 ticks) and returned to the quiet value once charging stopped; with ENABLE only neither out= nor the stack moved
```

The parsed `out=` is 5,000 FE/t in both runs: five 20,000 FE sends per 20-tick window, the
send cadence being one insert every fourth tick. The measured gain/ticks (5,000 and 5,555)
is the stack's own rate over the read span, within the 2,000 FE/t tolerance (a send's worth
of rounding over the span). After charging stops, the last partial send (320000->360000 /
360000->400000) is not asserted away - only its continuation, 360000->360000 and
400000->400000, in the next window.

### Coverage (slice 27's wireless row, resolved)

| Family | State | Where |
|---|---|---|
| wireless sends counted into `energyOutput` | **tested** | WLS4: parsed out= 5000 FE/t = measured 80000/16 and 100000/18 FE/t |
| no-charging control window: `out=` unmoved | **tested** | WLS4: out 0 -> 0 FE/t and off-hand 0 -> 0 FE under ENABLE only |
| `out=` decays to the quiet value after charging | **tested** | WLS4: 5000 -> 0 FE/t; the stack stands still in the following window |
| the rate assertion is fail-capable | **tested** | run 50164984721 `SELFTEST=wireless-stats`: FAIL + `EXIT:1` with the required marker |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Upstream defect check

None found: the fold is upstream's own (`energyOutput4 -= point.getTransferChange()` with a
negative controller change), kept faithfully and now observed.

### Deviations

1. **Evidence-only, no version**: the product already implemented the fold; the missing part
   was the in-game isolation and its named inversion.
2. **The comparison is a rate, not a raw delta**: `out=` is a 20-tick average in FE/t, so the
   stack gain is divided by the `t=` ticks between the two controller lines (the reads lag
   the lines by the same fixed cost both times). Tolerance 2,000 FE/t - under half a send's
   rate over the span - so a missing fold (0) or a doubled one (10,000) cannot pass.
3. **Read-open**: 10 exported frames were read-open (5 per run: the breakkeep restored/empty
   pair, the west arm armed/disarmed pair, and the up-arm frame); the verdict is recorded
   below. The other frames of both runs stay in their `shots-manifest.txt` as hashes and were
   not individually opened (each read returns a full frame; the five per run carry the
   differentials the e2e asserts).

### Changelog

None - evidence-only: no product change, no version.

### Package

Unchanged: `fluxnetworks.hmod` **223,382 B**, sha256
`c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85`, version inside
**0.2.29**, 135 entries, no packed `Cargo.lock`. Both hosted runs built it twice
byte-identical (`BUILD1_SHA256` = `BUILD2_SHA256` = the delivered sha, `CHECK_EXIT=0`,
`FITS_EXIT=0`) and `gh-slice.sh mirror` deployed those exact bytes to the port root;
`verify-sdk-package.py fluxnetworks` 1/1 on the final tree.

Visual: screenshots read-open 10 frame(s), sha256 d213a4404456c1fecb82d379d6eb4b129d3b6f57bae66872105bb7e9a3dd1525 (run 50164984721 arm-up-true), 8dc7f9c9db7646d1ed13dc0a50399a461bc42776c217ca0ba253df0e965a5c85 (arm-west-false), 9ebdacaec3bb7f5d096e808a9d7ebdf6a5cd7afaca2b941ed8c662c3810c2439 (arm-west-true), 3587d39ab4d68fbe73159c2e8574d345fd4cee3c0d35708d7e857251681cb4f9 (breakkeep-empty), ff1c04b71cb691eaacdf079763a9fad59eae1ce425b19e151f300d9f4a23cfc0 (breakkeep-restored), 85d2a2d4c433ad0b6d0a9f157b295d9ee0f21e32d8f119aa064d9f78cd726f74 (run 50192450478 arm-up-true), 9d80b93e6e2d980a9663985a2a6565d2ef4061eee79ec0df3717cb2a7b07ad37 (arm-west-false), 337db7beadf1eabb4c69402cb43fbb98798e00b26ae81fc782b5a14a38b15368 (arm-west-true), c838df31c185fcad035ee7c10aa69ce17188026d0d26bee97e23451119ec8d9e (breakkeep-empty), 191eceee1a9a14d3c57728c3200bfbcf98d997a73ac5dc5bbc86bdcb9f62c73f (breakkeep-restored), verdict recorded (both runs: restored shows the placed herculean storage where empty shows air at the same spot; the west-arm frame shows the west protrusion where its disarmed twin shows only the centre box; the up-arm frame renders the device but the asserted arm faces away from that camera, so no visual claim is made for it beyond the render), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04 runs=50164984721,50192450478; GH queued fallback, active 53 >= limit 20); single backend: no other backend tried

Skills: superpowers/using-superpowers, test-driven-development, verification-before-completion; BeautifulRust/rust-best-practices

## Next slice

The `out=` statistic is the SUM of a network's point pushes and its controller's
wireless sends in one window, observed in game (slice-27 STATISTICS row proved the
point side, slice 37 the wireless side; `NetworkStatistics` has ONE
`energyOutput4` accumulator fed by both, and no leg has both sources active in
the same window): on the slice-27 transfer network (plug, point, storage and
controller on network 1) read the controller line's parsed `out=` with the
receiver full (point idle), then open the receiver while charging a held basic
under `wireless 1 5` beside the same controller: the parsed `out=` must equal the
measured point push rate plus the measured stack-gain rate (within the 20-tick
average tolerance), and with wireless off it must equal the point rate alone.
Fits `machines` (the existing statistics and wireless rigs, no new surface). In
game: `stats out=` equals the sum of the two independently measured rates while
both run, and the point rate alone when the wireless is off; a
`SELFTEST=wireless-stats-sum` family inversion flips the sum assertion.

## Slice 38 - the `out=` statistic is the point+wireless SUM in one window (evidence-only, still 0.2.29)

### Gate first (measured before any edit)

- The notes-tail Next slice above is the scoped goal, quoted by the brief; `main` entry
  head **0.2.29**, no open fluxnetworks PR, 0.2.30 unused (brief gate; release list
  re-read: `fluxnetworks-0.2.29` is the author repo's latest).
- Re-run on this tree: `licence-gate.py fluxnetworks` -> `MIT  status=ported -> dispatchable`
  (exit 0); `dispatch-gate.py fluxnetworks` -> `registry -> OURS on main (status=ported):
  publish an Update, never an Add` (exit 0); `precheck-mod.py fluxnetworks` exit 0
  (`already ported - not a new dispatch`, `continue it, do not scaffold anew`).
- Upstream semantics (clean-room, from `SonarSonic/Flux-Networks` `1.21` @ `ea8b6e0`):
  `NetworkStatistics.weakerTick` folds every non-storage point's `getTransferChange()`
  into the ONE `energyOutput4` accumulator (`-= change`; a send is a negative change),
  and the controller registers as a point. Slice 27 observed the transfer side in game,
  slice 37 the wireless side; no leg ran both sources in the same window.

### What changed (harness only)

`tools/e2e.sh` **WLS5** on the slice-27 transfer network (plug at 0,100,0; point at
1,100,0; receiver storage at 4,100,0; controller at 2,100,2, network 1), plus the
`SELFTEST=wireless-stats-sum` family inversion:

- **quiet**: receiver full (point idle), wireless off - parsed `out=` and the off-hand
  stack both read 0;
- **point alone**: receiver emptied, wireless off - `out=` must be the receiver's
  measured gain rate (tolerance 24,000 FE/t, the 20-tick average of a 120,000 FE/t push);
- **wireless alone**: receiver full again (point idle), `wireless 1 5` - the off-hand
  stack gains whole 20,000 FE inserts from the controller's charged buffer;
- **both in one window**: receiver reopened while the wireless keeps sending; one fixed
  read sequence (`line, receiver, off-hand`) twice, so every pair spans the same ticks -
  parsed `out=` must equal the point's measured push rate plus the stack-gain rate
  (tolerance 2,000 FE/t);
- **inversion**: `SELFTEST=wireless-stats-sum` requires that sum assertion to be FALSE,
  so a lost or doubled fold cannot pass.

No `src/` change, no manifest change, no version bump.

### In-game proof (hosted, both runs on `test/github-actions-fluxnetworks`)

| Run | Input | Verdict |
|---|---|---|
| **50199839007** (red first, family) | `selftest_name=wireless-stats-sum` | default leg **PASS + EXIT:0**; family inverted leg **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-wireless-stats-sum: the controller's out= matched the point plus wireless sum (125000 vs 125000 FE/t), as it should (selftest: must fail)` |
| **50205631870** (green) | `selftest_name=1` (default) | default leg **PASS + EXIT:0**; generic inverted leg **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-networkscap-first: the first join read network 901 under maximumPerPlayer=1, as it should (selftest, must fail)` |

The brief's order is honoured: the family-inverted run came first and proved the sum
assertion can fail; the green run then proved the default leg and the generic inversion.
`check-e2e-logs.py --strict` reads the last exit line of each log.

WLS5, verbatim from the family run's default leg:

```
  quiet (receiver full, wireless off): out=0 FE/t; off-hand 0 FE
  point alone: out=120000 FE/t; receiver +1920000 FE over 16 ticks
  wireless alone (receiver full): off-hand 200000 -> 280000 FE over 17 ticks; out=5000 FE/t
  both: out=125000 FE/t; point 120000 (=5520000/46) + wireless 5333 (=240000/45) = 125333 FE/t
WIRELESSSTATS-SUM: on one network the controller's parsed out= was the point's measured push rate plus the wireless stack-gain rate while both ran (125000 vs 120000 + 5333 = 125333 FE/t), and the point's rate alone with the wireless off (120000 vs 120000 FE/t)
```

The inverted leg of the same run prints the same measurement and then fails on
purpose (`125000 vs 125000` - the inversion recomputes the sum from the second read
pair). The 333 FE/t gap between parsed `out=` and the measured sum is the 20-tick
average's own rounding, well inside the 2,000 tolerance; a missing wireless fold
would read 120,000 and a doubled one 130,000.

### Ladder (both runs; logs in `../_shared/evidence/github-actions-probes/fluxnetworks/run-<id>/`)

| Step | Run 50199839007 | Run 50205631870 |
|---|---|---|
| fmt | `EXIT:0` | `EXIT:0` |
| clippy | `EXIT:0`, 0 warnings | `EXIT:0`, 0 warnings |
| unit tests | `EXIT:0`, **128 passed**, 0 failed | `EXIT:0`, **128 passed**, 0 failed |
| native build | `EXIT:0` | `EXIT:0` |
| package x2 | both `EXIT:0`; `BUILD1_SHA256 = BUILD2_SHA256`, `BUILD_CMP=identical`, 223,091 B `3a464cb8…` (stale-README build, see Deviations) | both `EXIT:0`; `BUILD1_SHA256 = BUILD2_SHA256 = c4bbce4c…`, `BUILD_CMP=identical`, 223,382 B |
| check | `EXIT:0` | `EXIT:0` |
| fits | `7ec3f5b  made for`, `EXIT:0` | `7ec3f5b  made for`, `EXIT:0` |
| e2e | `PASS` + `EXIT:0` | `PASS` + `EXIT:0` |
| inverted SELFTEST | `FAIL` + `EXIT:1` (wireless-stats-sum) | `FAIL` + `EXIT:1` (generic) |

### Coverage (the sum family, per part)

| Family part | State | Where |
|---|---|---|
| `out=` = point pushes + wireless sends in one window | **tested** | WLS5 both runs: 125000 vs 120000 + 5333 (and 120000 + 5000 in the green run's selftest log) |
| point's rate alone with the wireless off | **tested** | WLS5: out=120000 vs receiver 1920000/16 = 120000 FE/t |
| quiet window with no source active | **tested** | WLS5 quiet: out=0, off-hand 0 with receiver full and wireless off |
| the sum assertion is fail-capable | **tested** | run 50199839007 `SELFTEST=wireless-stats-sum`: FAIL + `EXIT:1` with the required marker |
| the generic inversion still fails | **tested** | run 50205631870 `SELFTEST=1`: FAIL + `EXIT:1` |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Upstream defect check

None found: one accumulator for both sources is upstream's own design, kept faithfully
and now observed with both sources active.

### Deviations

1. **Evidence-only, no version**: the product already implemented the sum; the missing
   part was the in-game isolation of both sources in one window and its named inversion.
2. **The package drifted once and was repaired on the branch, not by restoring bytes.**
   The interrupted attempt re-cut `test/github-actions-fluxnetworks` from `main`; `prepare`
   copies only `Cargo.toml horizon-mod.toml src assets data tools .cargo`, so the branch's
   `README.md` was `main`'s older 3,255 B text while the delivered 0.2.29 package carries the
   port's 3,733 B one - run 50199839007 therefore rebuilt 223,091 B `3a464cb8…` (every other
   file byte-identical, `diff -rq` of the two unzipped packages). Per the campaign README-drift
   rule the README was committed to the test branch (`31203ab`) and run 50205631870 rebuilt
   the delivered bytes exactly, so `mirror` deployed `c4bbce4c…` back to the port root.
3. **Read-open**: all 15 exported frames of each run were opened (30 total) with the `read`
   tool. Verdict: every arm frame renders the flux device; the down, up and west pairs show a
   clear protrusion in `true` and only the centre box in `false`; the east/north/south pairs
   render the device but the camera does not let me attribute the asserted arm to a compass
   direction, so no directional claim is made for them beyond render presence; the breakkeep
   pair shows the placed herculean storage in `restored` where `empty` has none at the same
   camera, with the same carried item data (5000000 FE, network 6060) in both chat overlays.

### Package

Delivered bytes, unchanged: `fluxnetworks.hmod` **223,382 B**, sha256
`c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85`, version inside
**0.2.29**; run 50205631870 built it twice byte-identical and `gh-slice.sh mirror`
deployed those exact bytes to the port root; `verify-sdk-package.py fluxnetworks` 1/1.

Visual: screenshots read-open 30 frame(s), sha256 0e86c7ec37ea1a1a37c2ad27522e481e3348f5ddf513894993151cecf7dbdc08, 76436ae56b9dbf5c405c0de37f09895ac2fc3172c8d50d8a24f303b03833ccb6, aa71c61cc21a5abb9f5a9eed4beab1760d0b5fade52f79983b42aa73f84a12c5, fbc74146d080d0a7328ed5f726ad88ad140fbd9a4c6ccb6ad1ea1e815c3baab1, d44e744e6026888a9921a19f0533274a97ec771b33302105b1d0f8215b1aeb3a, 1e3c098e9e56d728099bfa1dd4fdf15dd18f80f0a71bda085eef735388e56b75, 1d7baf5045c615cfc622d47abcc61c4a1c3c2ebc2f06ee5ed8159487f004e4ee, 8b0b5ab8a85cb65f6056f91a7a92878cdc816e3c2c14b4d6ebb7339cc346f8a0, 50d1808ac488e8daa2d7b6217d693cd5824cea1eb98354d3495a86bdecd013d3, fc526fe0878a4cab026af33396f197a1354ba0d8851cae58a541b326efd51370, 5af4053e06d22dac337843346ae45c069af5ba04c17c6475dc4570bdef67cc72, 9868bc06a1f27a0d63cf7059002e2c83e48366d174d609cfd34372271ba3a9b2, c24efa109107ca9a1941e5c3b522d2bfe54d7939cbecf0505e48616c347fc810, eb80c139f10e0c96bc2e85202c2ed1d54ae52d84a52644cc773a01a6c1627119, 862b072b1eae05a7ba014771869a8534bd1607c5c328e3d9a98c40182cf8d4c9, a9dcfb62bc50707717644466aec4d12723b5e50ac7c481d17d6ea0c9894dd144, db75e6bfe337136ef9975ff73d5775668793990f0f0e170989b35bfe624e9236, 789536aa1bd82102e87592eaf09774f906c7be4538a2e6ee6d731068259803f1, 60b464bb82efe5a2d3b9c210633d3cd90058327de1c6fccd35e56e881a545f91, f2d5dcf5d9d845a16ec32cd006d103d80f9d14d9410f6b2ec01a998a18274b68, 45ab3e4f6c37e61154ac63d67993ec84adcf66f5f4e79beca4a02fe6dad15923, 44d3d7ef28f7f6cfc90a7c2cc9ac86ff712549184df9704c79b1169ad39a81c6, f3813644e466bd4c3a28cd6b7e2eef7c924d5dc45cd9a0c2aea59bbe2cc4b05e, 80977e9cf73f665016b782d4dbf041eda6f8a10773b9e87e96a27e89932ab281, be4f1f1567b0429f96ce2aaec08044d009ed3514c6c44163ebd9987a0f87769e, e7fe5e6d3c2600b4ed3c8e5d51eb71e6aae7074dd8fd016e600f5ca473095dfc, 58b4e5e3a7af5271282ec2f5d6dacc77c678d698736cce9d94d8a03fb934d929, 779d7ae90314ecb038a352b0b53a48ab7d676ee706b43fa2eeb64d2f06c04203, 3daf94156b7b928b3146975b6f51636679014bcadffd448a1fdad98f98e9a936, 52a9e3295626946e5bde0358ff3486f23de6d24cf94c0f633cbaa78ad845fb2b, verdict recorded (arm pairs: down/up/west differential clear, east/north/south render-only; breakkeep restored vs empty clear), PNGs deleted

CI: backend=groundbox (ROUTE_DECISION backend=groundbox kind=full runner_label=groundbox-2vcpu-ubuntu-2404 for run 50205631870; run 50199839007 was dispatched by the interrupted attempt on ubuntu-24.04 and has no local ROUTE_DECISION record); single backend: no other backend tried

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, verification-before-completion; BeautifulRust/rust-best-practices

## Next slice

**Surge-mode transfer ordering**: the `surge` bit raises a device's effective priority to
`PRI_GAIN_MAX` above every user priority (`src/runtime.rs:37,124`), but no leg has ever set
it in game. Gap line: slice 5's deviation "No surge command exists (as before for devices):
surge persists when ..." - the only route is a device's carried
`fluxnetworks:device_config` component, which the break-keep leg already reads and writes
back. Fits `machines` (existing point/plug/storage rigs, no new surface). In game: on one
network with one charged source and two receivers, place a flux point whose carried
component has `surge_mode:1b` beside a normal point; assert the surge point's receiver gains
first and the normal one is served only after it (per-receiver gains in one window), and the
control without the bit splits by user priority; a `SELFTEST=surge-priority` family inversion
flips the ordering assertion. Gate first: whether a `/give` (or break-keep round trip) can
place a device carrying `surge_mode:1b`; if not, the slice is an audit-close
`blocked(no-surge-route)`.

## Slice 39 — surge-mode transfer ordering: the surge bit set in game for the first time (evidence-only, still 0.2.29)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version stays 0.2.29**: no `src/` change (the rule has existed
since slice 1 and is unit-pinned), only `tools/e2e.sh` changed (not packed), so the
delivered package is unchanged (`223,382 B`, sha256
`c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85`) and the hosted
runs rebuilt it twice byte-identical and deployed the same sha. Class `content`, tier
`machines`, licence MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> **Surge-mode transfer ordering**: the `surge` bit raises a device's effective priority to
> `PRI_GAIN_MAX` above every user priority (`src/runtime.rs:37,124`), but no leg has ever set
> it in game. Gap line: slice 5's deviation "No surge command exists (as before for devices):
> surge persists when ..." - the only route is a device's carried
> `fluxnetworks:device_config` component, which the break-keep leg already reads and writes
> back. Fits `machines` (existing point/plug/storage rigs, no new surface). In game: on one
> network with one charged source and two receivers, place a flux point whose carried
> component has `surge_mode:1b` beside a normal point; assert the surge point's receiver gains
> first and the normal one is served only after it (per-receiver gains in one window), and the
> control without the bit splits by user priority; a `SELFTEST=surge-priority` family inversion
> flips the ordering assertion. Gate first: whether a `/give` (or break-keep round trip) can
> place a device carrying `surge_mode:1b`; if not, the slice is an audit-close
> `blocked(no-surge-route)`.

### Gate first (cites, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/surge/gate.md`.
`licence-gate.py fluxnetworks` -> `MIT  status=ported -> dispatchable` exit 0;
`dispatch-gate.py fluxnetworks` -> `registry -> OURS on main (status=ported): publish an
Update, never an Add` exit 0. Manifest re-measured: `version = "0.2.29"`, `horizon =
7ec3f5b…`, `mixins = e59da90…`, `game = "26.3"`; delivered package **223,382 B**
`c4bbce4c…cb85`. Registry state quoted from `gh` before acting: `main` entry head
**0.2.29**, **no open fluxnetworks PR**; **0.2.30 unused**. Author repo
`AdLf0208/flux_networks`.

Jar census (`FluxNetworks-1.21.1-8.0.0.jar`): `sonar/fluxnetworks/common/connection/
TransferHandler.class` carries `mSurgeMode` / `surge_mode` / `setSurgeMode` /
`getSurgeMode` - the persisted handler key the port reads from the BE compound
(`read_flag(nbt, "surge_mode")`) and writes into its carried payloads.

Upstream re-derived at this gate (`SonarSonic/Flux-Networks` `1.21` @ `ea8b6e0`, shallow
clone deleted after the gate): `TransferHandler.java:24,132-133` - `getPriority()` answers
`mSurgeMode ? PRI_GAIN_MAX (100000) : mPriority`; `:227-255` persists/reads `surge_mode`;
`FluxStorageHandler.java:65-66` - a storage's priority is `super.getPriority() -
STORAGE_PRI_DIFF` (surge-aware base minus 1,000,000); `ServerFluxNetwork.java:22-24,111-112`
- plugs and points sorted descending by `getPriority()`, so a surged point is served first.

**The route (the gate question):** `device_from_energy` reads the placed BE's
`surge_mode` Byte (`src/lib.rs:1288-1295`); vanilla placement merges a
`minecraft:block_entity_data` payload when its `id` names the BE type - proven in this
port by BK8, which gave a doctored storage with that payload and placed it reading
16,000,000 FE. A `/give` with `surge_mode:1b` in the same payload is the same route, so
the slice is **not** `blocked(no-surge-route)`; the hosted run below measures it (the
placed point parsed priority 100000 and the stored NBT read -9999).

### What changed (harness only, no product bytes)

| File | Change |
|---|---|
| `tools/e2e.sh` | **SG1/SG2** after CH3 (floor strip 76..90 x 38..44): a surged point given with `minecraft:block_entity_data={id:"fluxnetworks:flux_point",surge_mode:1b}` and placed beside receiver A, a plain point at user priority 9999 beside receiver B, one charged herculean source and plug on network 5150; SG1 asserts the surged point's parsed priority 100000 (stored NBT -9999), A gains at the herculean rate and B gains exactly 0; SG2 replaces the cell with a plain -9999 point and asserts B gains while A gains exactly 0; `SELFTEST=surge-priority` inverts the B-stayed-0 read; the PASS line names the family |

No `src/` change: `Device::effective_priority` (`runtime.rs:123-133`), the persisted-bit
read/write (`lib.rs` `device_from_energy`, `carry_patch`, `entity_payload`,
`controller_carry_patch`) and the unit test `surge_mode_is_the_highest_priority` exist
since slices 1/4/5.

### TDD red then green (hosted, gh-slice.sh)

| Run | Head | Verdict | What it found |
|---|---|---|---|
| 50264986915 | `27b1fdf` | **cancelled after 4 h queued** | dispatched to the Sengi backend (`sengi-basic-4-ubuntu-2404`, route had named it at capacity 20/8); the job never left `queued`, so it was cancelled and re-dispatched on GitHub-hosted |
| 50303899355 | `27b1fdf` | e2e **FAIL + EXIT:1** | harness defect: the held-components check matched on `ctl inventory`'s `.held.components`, which omits `minecraft:block_entity_data` (measured: earlier carries show only `device_config`/`stored_energy`) - the assertion moved to the placed point's parsed priority and the `/data get block` stored NBT |
| 50308759941 | `a325f43` | e2e **FAIL + EXIT:1** | SG1 green (A +8,880,000 FE in 74 ticks, B +0); SG2 failed because the herculean source was drained dry between the two windows (B 640000 -> 640000). Fixed with a reply-based `load_energy` source reload plus a verified source read before the control window |
| **50314012062** | `b7607fc` | **ladder success, e2e success** (default PASS + family inverted FAIL, as required) | green on the final bytes |

`ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04` (GH primary; the
Sengi attempt above is the recorded fallback).

### In-game proof (hosted run 50314012062; default leg and family inverted leg)

Default leg, verbatim:

```
  stored priority read: 81, 100, 40 has the following block data: -9999
  surged point: Flux Point at 81,100,40: 0/800000 FE (comparator 0, network 5150, limit 800000 FE/t, priority 100000, wants 0, t=6826)
  surge window: A +8760000 FE in 73 ticks; B +0 FE in 73 ticks
SURGE-ORDER: the surge-carrying point (parsed priority 100000) was served before the plain point at user priority 9999 - its receiver gained 8760000 FE in 73 ticks at the herculean rate while the plain point's receiver gained exactly 0
  source reloaded: Flux Storage at 78,100,40: 13720000/16000000 FE (comparator 13, network none, limit 120000 FE/t, priority -1000000, t=7013)
  control window: A +0 FE in 74 ticks; B +8880000 FE in 74 ticks
SURGE-CONTROL: with the same cell holding a plain point at -9999 (parsed) against the 9999 point, the higher-priority receiver gained 8880000 FE in 74 ticks while the lower-priority one gained exactly 0 - the split by user priority
```

The family inverted leg ends `FAIL: SELFTEST inverted-surge-priority: the surged point's
receiver gained while the plain point's gained exactly 0, as it should (selftest: must
fail)` + `EXIT:1`. 8,760,000 in 73 ticks and 8,880,000 in 74 ticks are exactly 120,000 FE/t
on both receivers; the surge point's stored user priority is -9999 (parsed from the block
NBT) while its effective priority is 100000.

### Coverage (the surge family, per part)

| Family | State | Where |
|---|---|---|
| a surged point answers the gain priority (100000) above user priority 9999 | **tested** | SG1: parsed point line `priority 100000`, the 9999 point parsed 9999 |
| surge point served first: its receiver gains, the plain one exactly 0 | **tested** | SG1: A +8,760,000 in 73 ticks (120,000 FE/t), B exactly 0 |
| control without the bit splits by user priority | **tested** | SG2: same cell plain at -9999 -> B +8,880,000 in 74 ticks, A exactly 0 |
| the ordering assertion is fail-capable under a named family | **tested** | run 50314012062 `SELFTEST=surge-priority`: FAIL + `EXIT:1` with the required marker |
| surge overrides a lower user priority (effective-priority rule) | **unit-tested** | `surge_mode_is_the_highest_priority` (128 tests, unchanged) |
| a storage's surge-aware priority minus 1,000,000 | **unit-tested** | `a_storage_sorts_below_a_point_whatever_its_priority` |
| surge carried through a break | **unit-tested** | the carry tests (`carried_device` / `carried_controller` keep `surge`) |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Upstream defect check

None found: the surge priority, the storage offset and the descending sort are upstream's
own rules (`TransferHandler.java:132-133`, `FluxStorageHandler.java:65-66`,
`ServerFluxNetwork.java:22-24`), kept faithfully and now observed in game.

### Deviations

1. **Evidence-only, no version**: the product already implemented the rule; the missing
   part was the in-game observation of the bit and its named inversion. There is no
   product red: the two failed runs above are harness defects, kept as evidence.
2. **The surge bit is seeded through a carried component** (`/give` with
   `minecraft:block_entity_data`), the only route this port has: no surge command exists
   (slice 5 deviation), and the give route is the same one BK8 proved.
3. **Read-open**: two of the exported frames were opened (below); the rest stay in
   `shots-manifest.txt` as hashes. The PNGs were deleted locally after the verdict.

No changelog: no version was made.

Visual: screenshots read-open 2 frame(s), sha256 848fcfbe837edc599cb23698d29e32108a21462d98d234ef63d36d66e85ff1d8 (breakkeep-restored), aa32caf189d6eedc4a874efda360feb69c13d4cb4084dd94cb0f593f09975dce (arm-east-true), verdict recorded (breakkeep-restored shows the placed herculean storage with the chat overlay reading 5000000/16000000 FE, network 6060, priority -999979, matching the parsed BK5 assertion; arm-east-true renders the flux plug device from the low camera but the asserted east arm is not separable from that angle, so no directional visual claim is made), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04 run=50314012062); first tried sengi -> failed: no runner for 4 h (run 50264986915 stayed queued and was cancelled; the route had named sengi-basic-4-ubuntu-2404 at capacity 20/8; cloudflare ineligible for slice kinds); fallback github

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

### Package (unchanged, re-verified)

- Delivered `fluxnetworks.hmod` **223,382 B**, sha256
  `c4bbce4cc43b7ff64c817ec8f2470f07d6d8df1a40341d08a817b4616520cb85`, version inside
  **0.2.29**, 135 entries, no packed `Cargo.lock`.
- Hosted run 50314012062 rebuilt it twice byte-identical (`BUILD1_SHA256 = BUILD2_SHA256 =
  c4bbce4c…`, `BUILD_CMP=identical`), `check` EXIT:0 and `fits` `7ec3f5b  made for`
  EXIT:0; `gh-slice.sh mirror` deployed those exact bytes to the port root.

## Next slice

**The surge toggle as a command** (slice 5 deviation: "No surge command exists"): `/fluxnetworks
surge <on|off> <pos>` writing the BE's `surge_mode` Byte, upstream's configurator switch on the
port's command surface (`/fluxnetworks priority` precedent). Fits `machines` (one command + the
existing BE field, no new surface). In game: turn surge on for a point beside a receiver while a
plain point at a higher user priority stands beside another, and assert `ctl chat "/fluxnetworks
info <point pos>"` parses `priority 100000` while the surged receiver's parsed energy gain is > 0
and the higher-user-priority receiver's reads exactly unchanged; after `/fluxnetworks surge off
<point pos>` the same pair of receiver reads reverses; a `SELFTEST=surge-command` family inversion
flips the on-read.

## Slice 40 — the surge toggle as a command: `/fluxnetworks surge <on|off> <pos>` (0.2.30)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version 0.2.30** (verified unused vs registry `main` at the gate; no open
fluxnetworks PR). Class `content`, tier `machines`, licence MIT rank 0. No publishing in this slice.

### Gate first (cites, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/surgecommand/gate.md`. The licence and dispatch
gates exit 0 (`OURS on main`), registry `main` head 0.2.29, no open PR, **0.2.30 unused**; the
delivered package 223,382 B `c4bbce4c…cb85` was re-measured. Jar census:
`TransferHandler.class` carries `surge_mode` / `setSurgeMode`, and the mod's only command class
(`FluxCommands`) has **no** surge word, so the command is the port's surface for upstream's
configurator switch (the `/priority` precedent). Upstream re-cited: `getPriority()` answers
`mSurgeMode ? PRI_GAIN_MAX : mPriority` (`TransferHandler.java:24,132-133`), the key persists at
`:227-255`, a storage sorts 1,000,000 lower (`FluxStorageHandler.java:65-66`), and points are served
by descending priority (`ServerFluxNetwork.java:22-24,112`). Pin surfaces per part: the port's own
command registry (`word` + `block_pos` arguments already used twice), `BlockEntityRef::merge_data`
(the `/priority` write route) with a `Tag::Byte` for this key (`read_flag` reads it), and the
existing `info` readout (`effective_priority()` prints 100000). Nothing blocked.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `surge_toggle(word) -> Option<bool>` (`on`/`off` only) + its test |
| `src/lib.rs` | `Subcommand::Surge`, the `fluxnetworks surge <enable:word> <pos:block_pos>` usage (op level 2, the device commands' rule), the handler arm (device/controller membership, `may_use_device`, `Surge mode set to on/off.`), `surge_patch` (the `surge_mode` byte) + `set_device_flag`, and a glue test proving the patch round-trips into `effective_priority() == 100000`; the declared-usage test now counts 12 |
| `tools/e2e.sh` | `set_surge` helper; SC1/SC2 after SG2 on the same rig: SC1 toggles 81 on and asserts the parsed priority 100000, A gaining at the herculean rate, B (user 9999) exactly 0; SC2 toggles off and asserts -9999 with the split reversed; `SELFTEST=surge-command` inverts the on-window's B-stayed-0 read; PASS line extended |
| `README.md`, `horizon-mod.toml`, `Cargo.toml` | surge added to the command list and the manifest description; 0.2.29 -> **0.2.30** |

### TDD red then green (hosted, gh-slice.sh)

| Run | Head | Verdict | What it found |
|---|---|---|---|
| 50398660355 | `d1feeec` | ladder **fmt EXIT:1** | one `assert_eq!` the formatter wanted broken across lines; fixed |
| **50399160532** | `463b6ad` | ladder **test EXIT:101** | the red: `E0425` `surge_toggle` x4 and `surge_patch` x2, "could not compile `fluxnetworks` (lib test) due to 6 previous errors"; fmt EXIT:0; e2e skipped by `needs: ladder` |
| 50400281763 | `4779ef5` | ladder **fmt EXIT:1** | the let-else initializer's layout; fixed |
| 50400650533 | `ad6c3d4` | ladder **test EXIT:101** | the existing `the_device_commands_are_operator_only` caught the new usage (left 12, right 11); count updated |
| 50401051793 | `fed059a` | **success** (130 tests, e2e PASS + named inversion FAIL) | first green; superseded by the README rebuild below |
| **50407854345** | `be6c8c8` | **success** (ladder + e2e) | the final bytes |

`ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04` (GH queued at active
24 >= limit 20; Cloudflare ineligible for slice kinds; Sengi/Groundbox at capacity; CircleCI token
invalid). The named-selftest dispatch used the manual template form because `gh-slice.sh dispatch`
has no `selftest_name` input.

### In-game proof (hosted run 50407854345; default leg and named inverted leg)

Default leg, verbatim:

```
  surge(81,100,40) = Flux Point at 81,100,40: 0/800000 FE (comparator 0, network 5150, limit 800000 FE/t, priority 100000, wants 0, t=6902)
  surge-command window: A +8760000 FE in 73 ticks; B +0 FE in 74 ticks
SURGE-COMMAND-ON: /fluxnetworks surge on raised the point to the parsed gain priority 100000 - its receiver gained 8760000 FE in 73 ticks at the herculean rate while the higher-user-priority (9999) receiver gained exactly 0
  surge(81,100,40) = Flux Point at 81,100,40: 0/800000 FE (comparator 0, network 5150, limit 800000 FE/t, priority -9999, wants 0, t=7020)
  surge-off window: A +0 FE in 73 ticks; B +8880000 FE in 74 ticks
SURGE-COMMAND-OFF: /fluxnetworks surge off dropped the point to the parsed user priority -9999 - the higher-user-priority receiver gained 8880000 FE in 74 ticks while the toggled-off point's receiver gained exactly 0, the reverse of the on window
```

The named inverted leg ends `FAIL: SELFTEST inverted-surge-command: the surged point's receiver
gained while the higher-user-priority receiver gained exactly 0, as it should (selftest: must fail)`
+ `EXIT:1`. 8,760,000 in 73 ticks and 8,880,000 in 74 ticks are exactly 120,000 FE/t on both
receivers. The e2e harness log gate is green (`logs=89 ok=89 missing-exit=0 bad-exit=0`).

### Coverage (the surge command, per part)

| Family | State | Where |
|---|---|---|
| `surge on` writes the byte and the readout answers the gain priority 100000 | **tested** | SC1: the `info` reply parses `priority 100000` |
| surged point served first: its receiver gains, the 9999 point's exactly 0 | **tested** | SC1: A +8,760,000 in 73 ticks, B exactly 0 |
| `surge off` restores the user priority and the split reverses | **tested** | SC2: parsed -9999; B +8,880,000 in 74 ticks, A exactly 0 |
| the on-window assertion is fail-capable under a named family | **tested** | run 50407854345 `SELFTEST=surge-command`: FAIL + `EXIT:1` with the required marker |
| the write is the saved `surge_mode` byte the readout reads | **unit-tested** | `the_surge_patch_round_trips_into_the_device_priority` (130 tests) |
| controller surge | **same path, not isolated in game** | `set_device_flag` accepts the controller as `/priority` does; no controller leg toggles it |
| a bad toggle word | **unit-tested** | `the_surge_toggle_reads_on_and_off`; the usage line is the handler's answer |
| slice 5 deviation 4 "No surge command exists" | **closed** | this slice |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **The command is a port surface, not an upstream one.** Upstream toggles surge in its
   configurator GUI (`TransferHandler.setSurgeMode`); the jar's command class has no surge word.
   Like `/priority`, it registers at op level 2 because it writes another device's saved state at
   coordinates the caller chooses (review PR #599's rule).
2. **The SC legs reuse the SG rig** (81 toggled, 84 at 9999, receivers 82/85, source 78, network
   5150) and reload the source before each window; SG already proves the carried-bit route, SC
   proves the command's.
3. **README drift fixed by a branch commit and a hosted rebuild**: prepare does not copy README,
   and the branch carried the slice-1 README, so the first green run's package held it while the
   tree had the current one (`verify-sdk-package` named the mismatch). The current README was
   committed to `test/github-actions-fluxnetworks` (`[skip ci]`) and run 50407854345 rebuilt the
   package; 50401051793 is superseded.
4. **Two exported frames were read-open** (below); the rest stay hashed in `shots-manifest.txt`.
   The PNGs were deleted locally after the verdict.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 2 frame(s), sha256 9426cd700b8d608bb176d5a90e674b76ba23e26a4170f2c5bdbd65ee5f10d971 (breakkeep-restored), e4b316e450d1f7ed291922562c004de10c432d374feaff54f3a1a2af920c3f12 (arm-east-true), verdict recorded (breakkeep-restored shows the placed herculean storage with the chat overlay reading 5000000/16000000 FE, network 6060, priority -999979, matching the parsed BK5 assertion; arm-east-true renders the flux plug from the low camera but the asserted east arm is not separable from that angle, so no directional visual claim is made), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04 run=50407854345); single backend: no other backend tried

### Changelog for 0.2.30

> The surge switch is now a command: /fluxnetworks surge <on|off> <pos> writes a device's (or
> controller's) saved surge_mode byte, so its effective priority answers 100000 (above every
> user priority) or its own priority again. Proven in game: a point toggled on parsed priority
> 100000 and its receiver gained 8760000 FE in 73 ticks at the herculean rate while a plain
> point at user priority 9999 beside another receiver gained exactly 0; toggling it off parsed
> -9999 and the split reversed (B +8880000 in 74 ticks, A exactly 0). The named
> SELFTEST=surge-command leg inverts the on-window and fails EXIT:1 as required. Package
> 224150 B, sha256 378e92e92e8cf3597d187c14f405cae378860739a3303815f73ca047c21a2c42,
> check and fits (pin) exit 0, verify-sdk-package 1/1, 130 tests.

### Package

- Delivered `fluxnetworks.hmod` **224,150 B**, sha256
  `378e92e92e8cf3597d187c14f405cae378860739a3303815f73ca047c21a2c42`, version inside
  **0.2.30**, 135 entries, no packed `Cargo.lock`.
- Hosted run 50407854345 rebuilt it twice byte-identical (`BUILD1_SHA256 = BUILD2_SHA256 =
  378e92e9…`, `BUILD_CMP=identical`), `check` EXIT:0 and `fits` `7ec3f5b  made for` EXIT:0;
  `gh-slice.sh mirror` deployed those exact bytes to the port root.

## Next slice

**The `[energy]` tier defaults observed in game** (slice 11's open row: "a seeded tier value is
not observed in game"). The `defaultLimit` half is proven (EC1/EC2); the tier capacity/transfer
values are unit-tested only. Fits `machines` (the existing EC rig and the storage readout, no new
surface). In game: reload the registered config with a distinctive `herculeanTransfer` (e.g. 90000)
and `basicCapacity`, place a fresh herculean storage and assert `ctl chat "/fluxnetworks info
<pos>"` parses `limit 90000 FE/t` and the basic's parsed capacity column is the seeded value, then
run a herculean-to-herculean transfer window and assert source loss and receiver gain are the seeded
rate; a `SELFTEST=energy-tier` family inversion flips the parsed limit read.

## Slice 41 - the `[energy]` tier defaults observed in game (evidence-only, still 0.2.30)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version unchanged: 0.2.30** (evidence-only: no product bytes changed).
Class `content`, tier `machines`, licence MIT rank 0. No publishing in this slice.

### Gate first (cites, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/energytier/gate.md`. Licence gate exit 0
(`MIT status=ported -> dispatchable`), dispatch gate exit 0 (`OURS on main` - Update route),
precheck exit 3 (already-ported continuation, expected). Registry `main` head record
**0.2.30** (28 `[[versions]]` records, owner AdLf0208) and no open fluxnetworks PR on
GitHub. The delivered package was re-measured at the gate: **224,150 B**, sha256
`378e92e9...c42`, manifest 0.2.30. Jar census re-derived from
`FluxNetworks-1.21.1-8.0.0.jar` (`FluxConfig$Server.class`): the seven `[energy]` keys,
`defaultLimit`, `basicCapacity`, `basicTransfer`, `herculeanCapacity`, `herculeanTransfer`,
`gargantuanCapacity`, `gargantuanTransfer`.

### What changed

| File | Change |
|---|---|
| `tools/e2e.sh` | `rewrite_server_config` gains a 9th argument (`herculeanTransfer`, default 120000); **ET1** reads the same fresh herculean/basic storages before a mid-run reload (control `120000 FE/t` / `2000000 FE`) and after it (`herculeanTransfer = 90000`, `basicCapacity = 1500000` -> parsed `limit 90000 FE/t` with `16000000 FE` capacity, and `1500000 FE` capacity); **ET2** runs a herculean-to-herculean rig (source storage -> plug -> point -> receiver storage) and asserts the source loss and receiver gain are exactly the seeded `90000 FE/t` over both parsed `t=` windows; `SELFTEST=energy-tier` inverts the ET1 limit read with the required marker; the PASS line gains the clause |

No source, data, asset or manifest change: `src/lib.rs` and `src/runtime.rs` are the
delivered 0.2.30 bytes, and the hosted ladder rebuilt the package twice byte-identical to
the delivered file (`PACKAGE_SHA256 = BUILD1 = BUILD2 = 378e92e9...c42`, 224,150 B,
`BUILD_CMP=identical`).

### TDD mapping (no product code)

The family rules are already unit-tested at this pin (`tier_sizes_follow_the_seeded_energy`,
`a_fresh_device_takes_the_seeded_energy_defaults`, `storage_item_capacity`; 130 tests).
This slice adds no production code, so there is no red unit test to write: the new in-game
phase IS the test. It was first red in game for a harness reason (run 50418933805, below),
then green, and its fail-capability is both the in-run control differential (the same
storages read `120000`/`2000000` before the reload and `90000`/`1500000` after it) and the
`SELFTEST=energy-tier` inversion (the inverted leg fails exactly at the ET1 parsed-limit
read with the required `(selftest: must fail)` marker).

### Hosted runs (gh-slice.sh; ROUTE_DECISION quoted)

- Attempt 1, run **50418933805** (`ROUTE_DECISION backend=groundbox kind=full
  runner_label=groundbox-2vcpu-ubuntu-2404`): ladder **success** (130 tests, `7ec3f5b
  made for`), e2e **FAIL + EXIT:1** at ET2's harness setup: `FAIL: could not set 10,100,14
  to 8000000 FE: Flux Storage at 10,100,14: 7910000/16000000 FE (... limit 90000 FE/t ...)`
  - the rig was already joined, so the source drained between `set_energy`'s write and its
  read. The line already shows the seeded limit in game; the harness was reordered
  (`set_energy` before the joins, as EC2 does) and no product byte changed.
- Attempt 2, run **50421422347** (`ROUTE_DECISION backend=groundbox kind=full
  runner_label=groundbox-2vcpu-ubuntu-2404`, named inversion `selftest_name=energy-tier`):
  ladder success; the e2e job ran 1h9m5s and the managed runner cut it after the default
  e2e step **succeeded** (ET1/ET2 green) but before the inverted leg and the uploads. No
  logs survived that cut.
- Attempt 3, run **50429449163** (`ROUTE_DECISION backend=github kind=full
  runner_label=ubuntu-24.04`, `GHSLICE_ADMISSION_BYPASS=1` because the queue was 22/20 and
  the managed runner's per-job wall had cut attempt 2): ladder success; default e2e
  **PASS + EXIT:0** with the ET clause; the inverted leg came out **PASS (EXIT:0)** because
  the first inversion compared against the unseeded default instead of the observed seeded
  value - the workflow correctly refused it ("SELFTEST run PASSED (exit 0) - the inverted
  assertion did not fail"). The inversion was corrected to the campaign's shape
  (`[ observed != seeded ] || fail`), and the ET1 control reads were added.
- Final run **50437594034** (`ROUTE_DECISION backend=github kind=full
  runner_label=ubuntu-24.04`, named inversion `selftest_name=energy-tier`): **success** -
  ladder success (130 tests, clippy/fmt `EXIT:0`), default e2e **PASS + EXIT:0**, inverted
  `SELFTEST=energy-tier` **FAIL + EXIT:1** at the ET1 limit read (marker present).

### In-game proof (final run 50437594034, default leg)

```
  herculean before the reload (control): Flux Storage at 10,100,12: 0/16000000 FE (comparator 0, network none, limit 120000 FE/t, priority -1000000, t=2250)
  basic before the reload (control): Flux Storage at 15,100,12: 0/2000000 FE (comparator 0, network none, limit 20000 FE/t, priority -1000000, t=2256)
  fresh herculean under the seeded tiers: Flux Storage at 10,100,12: 0/16000000 FE (comparator 0, network none, limit 90000 FE/t, priority -1000000, t=2383)
  fresh basic under the seeded tiers: Flux Storage at 15,100,12: 0/1500000 FE (comparator 0, network none, limit 20000 FE/t, priority -1000000, t=2390)
  source before: Flux Storage at 10,100,14: 3140000/16000000 FE (comparator 3, network 71, limit 90000 FE/t, priority -1000000, t=2500)
  source after:  Flux Storage at 10,100,14: 2600000/16000000 FE (comparator 3, network 71, limit 90000 FE/t, priority -1000000, t=2506)
  receiver before: Flux Storage at 14,100,14: 5940000/16000000 FE (comparator 6, network 73, limit 90000 FE/t, priority -1000000, t=2512)
  receiver after:  Flux Storage at 14,100,14: 6480000/16000000 FE (comparator 6, network 73, limit 90000 FE/t, priority -1000000, t=2518)
  seeded tier transfer: source -540000 FE in 6 ticks; receiver +540000 FE in 6 ticks
ENERGYTIER: with herculeanTransfer=90000 and basicCapacity=1500000 reloaded mid-run, a fresh herculean storage read limit 90000 FE/t (16000000 FE capacity) and a fresh basic read 1500000 FE capacity exact, and a herculean-to-herculean rig carried exactly 90000 FE/t over both measured windows (source loss and receiver gain, parsed t= windows)
```

The inverted leg, verbatim:

```
  SELFTEST(energy-tier): expecting the fresh herculean NOT to read the seeded limit 90000 FE/t (this must fail)
FAIL: SELFTEST inverted-energy-tier: the seeded fresh herculean read limit 90000 FE/t, as it should (selftest: must fail)
EXIT:1
```

Logs mirrored to `ports/_shared/evidence/github-actions-probes/fluxnetworks/run-50437594034/`
and copied to `evidence/fluxnetworks-e2e/e2e-energytier-gh-{launcher,selftest}.log`
(`check-e2e-logs.py fluxnetworks-e2e --strict` green below).

### Coverage (slice 11's open row, closed)

| Family | State | Where |
|---|---|---|
| tier transfer/capacity derivations (fresh/absent-limit devices, live capacity) | **tested** | ET1 control -> seeded pair on the same fresh storages (above); ET2 540000 FE over 6 ticks on both sides = exactly 90000 FE/t; the rules stay unit-tested (130 tests) |
| `SELFTEST=energy-tier` family inversion | **tested** | run 50437594034 inverted leg: `FAIL: SELFTEST inverted-energy-tier ... (selftest: must fail)` + `EXIT:1` |

### Deviations

1. **Evidence-only slice.** No behaviour changed against 0.2.30, so no bump and no
   publishing: the package the hosted ladder rebuilt is byte-identical to the delivered
   one (manifest and deploy above).
2. **The tier seed is observed below the defaults** (90000 < 120000, 1500000 < 2000000),
   the direction that binds; a seed above the old frozen declaration is what slices 20-22
   already proved through the dynamic provider.
3. **Attempts 1 and 3 are kept as harness evidence**, not hidden: attempt 1 was a
   rig-setup order (set before join), attempt 3's inversion compared against the wrong
   value (fixed to the campaign shape). Neither was a product defect.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 2 frame(s), sha256 83a9c80326c344c60263b600f39fd41d9c01b6218417e77cc6aaebed8f63aab6 (breakkeep-restored), 6ff35c7aa60c659c8cd9217e937cf3ff1d9a048981a3090709ae0508bc5d7333 (arm-east-true), verdict recorded (breakkeep-restored shows the placed herculean storage with the chat overlay reading 5000000/16000000 FE, network 6060, priority -999979, matching the parsed BK5 assertion; arm-east-true renders the flux plug from the low camera but the asserted east arm is not separable from that angle, so no directional visual claim is made; the new ET phases assert parsed numbers only and make no visual claim), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04 run=50437594034); single backend: no other backend tried for the acceptance leg (the two earlier managed-runner attempts, runs 50418933805 and 50421422347, were capacity-path attempts cut by the Groundbox per-job wall, not an acceptance backend)

### Changelog

> No version - evidence only. The `[energy]` tier defaults are now observed in game:
> with herculeanTransfer=90000 and basicCapacity=1500000 reloaded mid-run, the same fresh
> herculean/basic storages read 120000/2000000 before and 90000/1500000 after, and a
> herculean-to-herculean rig carried exactly 90000 FE/t on both parsed windows; the
> SELFTEST=energy-tier inversion fails EXIT:1 as required. Package unchanged at 224150 B,
> sha256 378e92e92e8cf3597d187c14f405cae378860739a3303815f73ca047c21a2c42.

## Next slice

**The crafted upgrade/wipe components observed in game** (slice 3's row: "stored-energy sum /
device-config copy / wipe energy preserve | unit-tested, not observed in game | ... the
in-game component assertion is `blocked(ctl-component-readback)`" - the readback now exists,
slice 4's gate, and BK legs parse `.held.components`). Fits `machines` (the existing
recipetypes crafting driver and the ctl component readback, no new surface). In game: craft
a herculean upgrade from six carried basics (each 100000 FE, network 55, priority 37) and a
wipe from a configured plug, then assert `ctl inventory` parses the result stack's
`fluxnetworks:stored_energy` = 600000 exact and `fluxnetworks:device_config` network 55 /
priority 37, and the wipe's kept storage energy with its config gone; a
`SELFTEST=craft-components` family inversion flips the summed read.

## Slice 42 - the crafted upgrade/wipe components observed in game (evidence-only, still 0.2.30)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version unchanged: 0.2.30** (evidence-only: no product byte changed).
Class `content`, tier `machines`, licence MIT rank 0. No publishing in this slice.

### Gate first (cites, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/craftcomponents/gate.md`. Licence gate exit 0
(`MIT status=ported -> dispatchable`), dispatch gate exit 0 (`OURS on main` - Update route),
precheck exit 3 (already-ported continuation, expected). Registry `main` head record **0.2.30**
(28 `[[versions]]`, owner AdLf0208), no open fluxnetworks PR. The delivered package was
re-measured at the gate: **224,150 B**, sha256 `378e92e9...c42`, manifest 0.2.30. Jar census
re-derived from `FluxNetworks-1.21.1-8.0.0.jar`: 2 `flux_storage_recipe` rows (`bbb/"g g"/bbb`,
six lower storages + two `c:glass_panes`) and 6 `config_wipe_recipe` rows (one device in, the
same out), including `wipe_flux_plug.json` and `wipe_herculean_flux_storage.json`.

### What changed

| File | Change |
|---|---|
| `tools/parse_carry.py` | three modes for the `ctl inventory` held-components string: `components <stored> <network> <priority>` (stored_energy exact, device_config network + priority exact), `componentswiped <stored>` (stored kept, no device_config), `componentsplain` (neither) |
| `tools/breakkeep_craft.py` | `wipe` takes the device item (default herculean), so the non-storage branch can be crafted too |
| `tools/e2e.sh` | BK3 now reads the wiped storage's held components (`stored_energy 7654321L`, no `device_config`); BK4 sets each carried basic to priority 37 and reads the crafted upgrade's held components exactly (`stored_energy 600000L`, `device_config network 55 / priority 37`); new **CC2** wipes a configured plug (50000 FE, network 889, priority 37) and asserts its held components are empty; named inversion `SELFTEST=craft-components` flips the summed read; the PASS line gains the clauses |

No source, data, asset or manifest change: `src/lib.rs` and `src/runtime.rs` are the delivered
0.2.30 bytes, and the hosted ladder rebuilt the package twice byte-identical to the delivered file
(`BUILD1 = BUILD2 = PACKAGE_SHA256 = 378e92e9...c42`, 224,150 B, `BUILD_CMP=identical`).

### TDD mapping (no product code)

The family rules are already unit-tested at this pin (`summed_energy_sums_only_the_carriers`,
`a_loaded_joined_storage_carries_its_settings`, the wipe rules; 130 tests). This slice adds no
production code, so there is no red unit test to write: the new in-game phase IS the test, and its
fail-capability is the named inversion below (the inverted leg fails exactly at the summed read).
The red-green order held in game: the exact assertions are written first, then the run either
matches them or stops (it first stopped on the README drift, a harness/packaging defect, fixed below).

### Hosted runs (gh-slice.sh; ROUTE_DECISION quoted)

- **50446399339** - dispatched on `test/github-actions-fluxnetworks` @ `7cf4822`; ladder
  success (130 tests, `fmt EXIT:0`, `clippy EXIT:0`), default e2e **PASS + EXIT:0**, inverted
  `SELFTEST=craft-components` **FAIL + EXIT:1** at the summed read. Its package rebuild was
  **223,824 B / `0cb6f880...`**, not the delivered bytes: `gh-slice.sh prepare` copies the port
  subset without README, so the branch carried the slice-1 README and the package embedded it.
  `gh-slice.sh mirror` deployed those bytes; `verify-sdk-package.py` then named the mismatch
  (`package matches the tree: differs: README.md - rebuild from the final tree`).
- Fix: the current README committed to the test branch (`1109c36`, `[skip ci]`), then a re-dispatch.
- **50452008293** (final) - ladder success (130 tests), default e2e **PASS + EXIT:0**, inverted
  `SELFTEST=craft-components` **FAIL + EXIT:1**; the package rebuilt **224,150 B /
  `378e92e9...c42`**, byte-identical to the delivered one, and `mirror` re-deployed it.

`ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04` (manual dispatch; the route
had named `groundbox`, whose 60-minute per-job cap already cut this port's 1h9m e2e in run
50421422347, so the slice ran on the Tier G primary). The named-selftest dispatch used the manual
template form (`gh workflow run -f selftest_name=craft-components`) because `gh-slice.sh dispatch`
has no `selftest_name` input.

### In-game proof (final run 50452008293; default leg and named inverted leg)

Default leg, verbatim (the new reads):

```
  wiped storage held components: {"fluxnetworks:stored_energy":7654321L,"minecraft:block_entity_data":{energy:7654321,id:"fluxnetworks:herculean_flux_storage"}}
  crafted upgrade held components: {"fluxnetworks:device_config":{limit:20000,network_id:55,priority:37,surge_mode:0b},"fluxnetworks:stored_energy":600000L,"minecraft:block_entity_data":{energy:600000,id:"fluxnetworks:herculean_flux_storage",limit:20000,network_id:55,priority:37,surge_mode:0b}}
  wiped plug held components: 
```

The inverted leg ends:

```
  SELFTEST(craft-components): expecting the crafted upgrade NOT to read stored_energy 600000 (this must fail)
FAIL: SELFTEST inverted-craft-components: the crafted upgrade parsed stored_energy 600000 from six 100000 basics, as it should (selftest: must fail)
EXIT:1
```

The same run's `/data get` readback of the crafted stack (selftest log) agrees independently:
`device_config {network_id: 55, surge_mode: 0b, limit: 20000, priority: 37}`,
`stored_energy: 600000L`, payload `energy: 600000`, `priority: 37`.

### Coverage (slice 3's open row, closed)

| Family | State | Where |
|---|---|---|
| upgrade assemble: stored-energy sum | **tested** | BK4: the crafted stack's held components parse `stored_energy 600000L` from six basics at 100000 FE each (payload energy 600000 too) |
| upgrade assemble: device-config copy | **tested** | BK4: parsed `device_config{network_id:55, priority:37, limit:20000, surge_mode:0b}` copied from the first carrier |
| wipe assemble: storage keeps energy, config gone | **tested** | BK3: held components parse `stored_energy 7654321L`, no `device_config`; the placed successor reads 7654321/none |
| wipe assemble: non-storage loses config and energy | **tested** | CC2: a configured plug (50000 FE, network 889, priority 37) wiped -> held components empty |
| the assertion is fail-capable under a named family | **tested** | run 50452008293 `SELFTEST=craft-components`: FAIL + `EXIT:1` at the summed read |
| slice 3's row `blocked(ctl-component-readback)` | **closed** | this slice (the readback exists since slice 4) |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **Evidence-only slice.** No behaviour changed against 0.2.30, so no bump and no publishing;
   the package the final hosted ladder rebuilt is byte-identical to the delivered one.
2. **No new unit test** (TDD mapping above): the family rules are already unit-tested and a
   test-only edit to the packed `runtime.rs` would change package bytes without behaviour.
3. **README drift, fixed at the source:** `prepare` does not copy README; the first run's package
   embedded the branch's slice-1 README and `mirror` deployed it. The current README was committed
   to the test branch and the final run rebuilt the delivered bytes. The delivered `.hmod` is
   again 224,150 B / `378e92e9...c42`.
4. **The plug wipe is the differential of the storage branch:** a storage wipe keeps its stored
   energy, a plug wipe carries nothing - one assemble rule, both sides observed.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 2 frame(s), sha256 b88e872cb851c9e5a0732d48284bc304be3707399e25aa9c9d2a7e8d7ad738fe (breakkeep-restored), 11a3b900c8557616db42b11f08bb48f4eee48b305e0a731980385b309cd79834 (breakkeep-empty), verdict recorded (breakkeep-restored shows the placed herculean storage at the crosshair with the chat overlay reading 5000000/16000000 FE, network 6060, priority -999979, matching the BK5 parsed assertion; breakkeep-empty is the same camera with the nearest block removed, so the two frames differ as the harness asserts; the new craft-component phases are parsed-number assertions and make no visual claim), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04 override=manual-dispatch; the route had named groundbox, whose 60-min per-job cap already cut this port's 1h9m e2e in run 50421422347); single backend: no other backend tried

### Changelog

> No version - evidence only. The crafted upgrade/wipe components are now observed in game: six
> carried basics (100000 FE, network 55, priority 37) upgraded to a herculean whose parsed held
> components read stored_energy 600000L and device_config network 55 / priority 37; a wiped
> storage kept stored_energy 7654321L with no device_config, and a wiped configured plug carried
> nothing. The SELFTEST=craft-components inversion fails EXIT:1 as required. Package unchanged at
> 224150 B, sha256 378e92e92e8cf3597d187c14f405cae378860739a3303815f73ca047c21a2c42.

### Package

- Delivered `fluxnetworks.hmod` **224,150 B**, sha256
  `378e92e92e8cf3597d187c14f405cae378860739a3303815f73ca047c21a2c42`, version inside
  **0.2.30**, 135 entries, no packed `Cargo.lock`.
- Hosted run 50452008293 rebuilt it twice byte-identical, `check` EXIT:0 and `fits`
  (`7ec3f5b made for`) EXIT:0; `gh-slice.sh mirror` deployed those exact bytes.

## Next slice

**Controller surge isolated in game** (slice 40's row: "controller surge | same path, not
isolated in game | `set_device_flag` accepts the controller as `/priority` does; no controller leg
toggles it"). Fits `machines` (the existing `/surge` command, the controller readout and its saved
byte, no new surface). In game: place a controller, join it to a network, run
`ctl chat "/fluxnetworks surge on <controller pos>"` and assert `ctl chat "/fluxnetworks info
<controller pos>"` parses `priority 100000`, then `surge off` and assert the user priority is back;
relaunch the world and assert the parsed priority still answers the saved byte; a
`SELFTEST=controller-surge` family inversion flips the on-read.

## Slice 43 - controller surge isolated in game (evidence-only, still 0.2.30)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version unchanged: 0.2.30** (evidence-only: no product byte changed).
Class `content`, tier `machines`, licence MIT rank 0. No publishing in this slice.

### Gate first (cites, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/controllersurge/gate.md`. Licence gate exit 0
(`MIT status=ported -> dispatchable`), dispatch gate exit 0 (`OURS on main` - Update route).
Registry `main` head record **0.2.30** (28 `[[versions]]`, owner AdLf0208) and no open
fluxnetworks PR on GitHub. The delivered package was re-measured at the gate: **224,150 B**,
sha256 `378e92e9...c42`, manifest 0.2.30. Jar census re-derived from
`FluxNetworks-1.21.1-8.0.0.jar`: `TransferHandler`, `FluxControllerHandler` (+
`$WirelessHandler`), `TileFluxController`, `FluxControllerBlock`, `IFluxController` and
`FluxCommands` are present; `TransferHandler` carries the `surge_mode` key / `setSurgeMode`
(`getPriority()` = `mSurgeMode ? PRI_GAIN_MAX : mPriority`), and `FluxCommands` has no surge
word, so the command is the port's surface for upstream's configurator switch.

### What changed

| File | Change |
|---|---|
| `tools/e2e.sh` | **CS1** places a controller at 6,100,20, joins it to network 4343, sets user priority 37, and asserts `info` parses 37, `surge on` parses 100000, `surge off` parses 37 again; **CS2** leaves it surged, quits and relaunches the SAME world with no surge command re-issued, asserts the parsed priority is still 100000 (the saved `surge_mode` byte), then toggles off to 37; `SELFTEST=controller-surge` inverts the on-read; the PASS line gains the controller clause. Also: `bk_break` retries drop collection until the broken device's item count rises and never chases a drop off the arena, and the arena floor/air margin extends to -12..28 (the two red runs below). |

No source, data, asset or manifest change: `src/lib.rs` and `src/runtime.rs` are the delivered
0.2.30 bytes, and the final hosted ladder rebuilt the package twice byte-identical to the
delivered file (`PACKAGE_SIZE=224150`, `PACKAGE_SHA256 = BUILD1_SHA256 = BUILD2_SHA256 = 378e92e9...c42`,
`BUILD_CMP=identical`, `CHECK_EXIT=0`, `FITS_EXIT=0`).

### TDD mapping (no product code)

The family rules are already unit-tested at this pin
(`a_controller_read_from_its_compound_keeps_its_config` asserts the controller status line
answers `priority 100000` from `surge_mode:1b` and the user priority otherwise;
`the_surge_patch_round_trips_into_the_device_priority`; `the_surge_toggle_reads_on_and_off`;
the controller carry rules; 130 tests). This slice adds no production code, so there is no red
unit test to write: the new in-game phase IS the test, and its fail-capability is the named
inversion, which fails exactly at the on-read (`SELFTEST=controller-surge`, `EXIT:1`, below),
plus the persistence differential (the post-relaunch read answers the saved byte with no
command re-issued).

### Hosted runs (gh-slice.sh; route quoted)

- **50457260481** (branch head `bf2f45b`): ladder success; e2e **FAIL + EXIT:1** at CC2 - the
  broken plug's drop was not collected after the single pickup window (it had ejected past the
  old arena edge). Its package rebuild was **223,824 B / `0cb6f880...`**: `prepare` re-cuts the
  branch from `main` and does not copy README, so the package embedded main's slice-1 README.
  The port's delivered file was restored from the `fluxnetworks-0.2.30` release asset
  (224,150 B / `378e92e9...c42`).
- **50460168819** (head `2f3dc07`, the current README committed to the branch with `[skip ci]`):
  ladder success; e2e **FAIL + EXIT:1** in BK4's carried-basics loop - the first
  retry-collection version teleported one block east of a cell at the arena edge, the player
  fell from y=100 to the ground and died, losing three carried basics. Package rebuilt to the
  delivered bytes (224,150 B / `378e92e9...c42`). Harness fixed: the arena gets a 4-block
  margin and the retry never chases an off-arena drop.
- **50462138042** (final, head `bca0c30`): **success** - ladder success (130 tests, `fmt
  EXIT:0`, `clippy EXIT:0`), default e2e **PASS + EXIT:0** with the CS clauses, inverted
  `SELFTEST=controller-surge` **FAIL + EXIT:1** at the on-read (marker present), package
  rebuilt 224,150 B / `378e92e9...c42` twice identical and deployed by `mirror`.

`ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04 override=manual-dispatch`
(the route named GitHub with the GH queue at 23 queued >= 20, Cloudflare platform-ineligible
for slice kinds, Sengi credits-exhausted, Groundbox at capacity and the CircleCI token
invalid). The named-selftest dispatch used the manual template form (`gh workflow run ...
-f selftest_name=controller-surge`) because `gh-slice.sh dispatch` has no `selftest_name`
input.

### In-game proof (final run 50462138042; default leg and named inverted leg)

Default leg, verbatim (the controller lines):

```
  controller user priority: Flux Controller at 6,100,20: 0/800000 FE (network 4343, limit 800000 FE/t, priority 37, wants 0, stats in=0 out=0 plugs=0 points=0 controllers=1 storages=0 buffer=0 stored=0, t=7555)
  surge(6,100,20) = Flux Controller at 6,100,20: 0/800000 FE (network 4343, limit 800000 FE/t, priority 100000, wants 0, stats in=0 out=0 plugs=0 points=0 controllers=1 storages=0 buffer=0 stored=0, t=7564)
  controller surged priority: 100000
CONTROLLER-SURGE-ON: /fluxnetworks surge on raised the joined controller from the parsed user priority 37 to the gain priority 100000
  surge(6,100,20) = Flux Controller at 6,100,20: 0/800000 FE (network 4343, limit 800000 FE/t, priority 37, wants 0, stats in=0 out=0 plugs=0 points=0 controllers=1 storages=0 buffer=0 stored=0, t=7582)
  controller restored priority: Flux Controller at 6,100,20: 0/800000 FE (network 4343, limit 800000 FE/t, priority 37, wants 0, stats in=0 out=0 plugs=0 points=0 controllers=1 storages=0 buffer=0 stored=0, t=7590)
CONTROLLER-SURGE-OFF: /fluxnetworks surge off dropped the controller back to the parsed user priority 37
  surge(6,100,20) = Flux Controller at 6,100,20: 0/800000 FE (network 4343, limit 800000 FE/t, priority 100000, wants 0, stats in=0 out=0 plugs=0 points=0 controllers=1 storages=0 buffer=0 stored=0, t=7599)
  relaunched world FluxNetworksWPFresh; issuing no surge command from here
  controller after the relaunch: Flux Controller at 6,100,20: 0/800000 FE (network 4343, limit 800000 FE/t, priority 100000, wants 0, stats in=0 out=0 plugs=0 points=0 controllers=1 storages=0 buffer=0 stored=0, t=7711)
  surge(6,100,20) = Flux Controller at 6,100,20: 0/800000 FE (network 4343, limit 800000 FE/t, priority 37, wants 0, stats in=0 out=0 plugs=0 points=0 controllers=1 storages=0 buffer=0 stored=0, t=7721)
CONTROLLER-SURGE-PERSISTED: after relaunching the same world with no surge command re-issued, the controller still parsed priority 100000 (its saved surge_mode byte), and surge off restored the user priority 37
```

The named inverted leg, verbatim tail:

```
  SELFTEST(controller-surge): expecting the controller NOT to read the gain priority 100000 after surge on (this must fail)
FAIL: SELFTEST inverted-controller-surge: the controller read priority 100000 after surge on, as it should (selftest: must fail)
EXIT:1
```

Logs mirrored to `ports/_shared/evidence/github-actions-probes/fluxnetworks/run-50462138042/`
and copied to `evidence/fluxnetworks-e2e/e2e-controllersurge-gh-{launcher,selftest}.log`
(`check-e2e-logs.py --strict` green below).

### Coverage (slice 40's controller row, closed)

| Family | State | Where |
|---|---|---|
| controller surge: on answers the gain priority, off the user priority | **tested** | CS1: parsed 37 -> 100000 -> 37 on the joined controller |
| the readout answers the saved byte after a relaunch | **tested** | CS2: still 100000 after quit+relaunch with no command re-issued, then 37 |
| the on-read is fail-capable under a named family | **tested** | run 50462138042 `SELFTEST=controller-surge`: FAIL + `EXIT:1` with the required marker |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **Evidence-only slice.** No behaviour changed against 0.2.30, so no bump and no publishing:
   the final hosted ladder rebuilt the package byte-identical to the delivered one.
2. **No new unit test** (TDD mapping above): the controller surge rules are already
   unit-tested and a test-only edit to the packed `runtime.rs` would change package bytes
   without behaviour.
3. **The two red runs are kept as harness evidence**, not hidden: 50457260481 exposed a
   collection window that could miss a drop ejected past the arena edge; 50460168819 proved
   the first retry version could walk the player off the platform (death, lost basics). The
   final harness has the widened arena margin and a safe retry. Neither was a product defect.
4. **README drift, fixed at the source:** `prepare` re-cuts the branch from `main` and does not
   copy README; the current README was committed to `test/github-actions-fluxnetworks`
   (`[skip ci]`) and the final run rebuilt the delivered bytes.
5. **No visual claim for the CS phases**: they assert parsed numbers only. Two exported frames
   were read-open (below); the rest stay hashed in `shots-manifest.txt`.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 2 frame(s), sha256 6c619c7c07f6acf11aae5970f39f5ab14b80d651eabaefab92334a2a44a5d7f1 (breakkeep-restored), 7ea84f53dd224de389ea71ea22d8a39de04bf89a09fc57d32ad4882cc6ee0a92 (arm-east-true), verdict recorded (breakkeep-restored shows the placed herculean storage with the chat overlay reading 5000000/16000000 FE, network 6060, priority -999979, matching BK5's parsed assertion; arm-east-true renders the plug from a low camera where the asserted east arm is not separable, so no directional visual claim is made; the CS phases are parsed-number assertions and make no visual claim), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04 override=manual-dispatch; the route named GitHub with the GH queue at 23 queued >= 20, Cloudflare platform-ineligible for slice kinds, Sengi credits-exhausted, Groundbox at capacity and the CircleCI token invalid; the named-selftest dispatch used the manual template form because gh-slice.sh dispatch has no selftest_name input); single backend: no other backend tried

### Changelog

> No version - evidence only. Controller surge is now isolated in game: a joined controller at
> user priority 37 parsed priority 100000 after /fluxnetworks surge on and 37 again after off,
> and after a relaunch of the same world with no command re-issued the saved byte still
> answered 100000 (then off restored 37). The SELFTEST=controller-surge inversion fails EXIT:1
> as required. Package unchanged at 224150 B, sha256
> 378e92e92e8cf3597d187c14f405cae378860739a3303815f73ca047c21a2c42.

### Package

- Delivered `fluxnetworks.hmod` **224,150 B**, sha256
  `378e92e92e8cf3597d187c14f405cae378860739a3303815f73ca047c21a2c42`, version inside
  **0.2.30**, 135 entries, no packed `Cargo.lock`.
- Hosted run 50462138042 rebuilt it twice byte-identical, `check` EXIT:0 and `fits`
  (`7ec3f5b made for`) EXIT:0; `gh-slice.sh mirror` deployed those exact bytes.

## Next slice

**The controller's surge bit carried through break and place, in game** (this slice's carry
adjacent row: the controller carry is unit-tested - `controller_carry_patch` copies
`network_id`/`priority`/`surge_mode`/`limit` into the drop's `device_config` - but no in-game
leg breaks a surged controller and reads its carried components). Fits `machines` (the existing
break/keep machinery and the ctl component readback, no new surface). In game: place a
controller, join it to a network, set priority 37, run
`ctl chat "/fluxnetworks surge on <pos>"`, assert `ctl chat "/fluxnetworks info <pos>"` parses
`priority 100000`, break it in survival, and assert `ctl inventory` parses the held stack's
`fluxnetworks:device_config` with `surge_mode 1b`, `priority 37` and its network; place the
successor and assert its parsed priority is 100000 again; a
`SELFTEST=controller-surge-carry` family inversion flips the parsed `surge_mode` read.

## Slice 44 - the controller's surge bit carried through break and place (evidence-only, still 0.2.30)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version unchanged: 0.2.30** (evidence-only: no product byte changed).
Class `content`, tier `machines`, licence MIT rank 0. No publishing in this slice.

### Gate first (cites, before any edit)

Evidence: `ports/_shared/evidence/fluxnetworks/controllersurgecarry/gate.md`. Licence gate exit 0
(`MIT status=ported -> dispatchable`), dispatch gate exit 0 (`OURS on main` - Update route).
Registry `main` head record **0.2.30** (28 `[[versions]]`, owner AdLf0208) and no open
fluxnetworks PR. The delivered package was re-measured at the gate: **224,150 B**, sha256
`378e92e9...c42`, manifest 0.2.30. Jar census re-derived from `FluxNetworks-1.21.1-8.0.0.jar`
(398 files): the controller loot table copies `device_config` + `stored_energy` from the block
entity, `TransferHandler` carries `surge_mode` (`getPriority()` = `mSurgeMode ? PRI_GAIN_MAX :
mPriority`) and `FluxCommands` has no surge word.

### What changed

| File | Change |
|---|---|
| `tools/parse_carry.py` | `surge_mode=` is reported for every mode; `config <network> [priority surge]` also checks the USER priority and the surge bit in `device_config` and the payload; new `configcomponents <network> <priority> <surge>` for the held-components string |
| `tools/e2e.sh` | **CS3** after CS2: a controller at 4,100,20 joins 4545 at user priority 37, `surge on` parses 100000, a survival break's drop parses `device_config{network 4545, priority 37, surge_mode 1b}` (payload too) and the held-components string the same, and the successor placed at 2,100,20 parses priority 100000 again; `SELFTEST=controller-surge-carry` inverts the parsed surge_mode read; the PASS line gains the clause |

No source, data, asset or manifest change: `src/lib.rs` and `src/runtime.rs` are the delivered
0.2.30 bytes, and the hosted ladder rebuilt the package twice byte-identical to the delivered
file (`PACKAGE_SIZE=224150`, `BUILD1_SHA256 = BUILD2_SHA256 = PACKAGE_SHA256 = 378e92e9...c42`,
`BUILD_CMP=identical`, `CHECK_EXIT=0`, `FITS_EXIT=0`).

### TDD mapping (no product code)

The carry rule is already unit-tested at this pin (`controller_carry_patch` writes
`network_id`/`priority`/`surge_mode`/`limit` into `device_config` and the payload;
`carried_controller_with` keeps the user priority and the surge bit and drops an untouched
controller; `a_controller_read_from_its_compound_keeps_its_config` pins the readout answering
100000 for `surge_mode:1b`; 130 tests). This slice adds no production code, so there is no red
unit test to write: the new in-game phase IS the test, and its fail-capability is the named
inversion (`SELFTEST=controller-surge-carry`), which fails exactly at the parsed surge_mode read
(`EXIT:1`, below). A test-only edit to the packed `runtime.rs` would change package bytes
without behaviour, so none was made (slices 42/43 precedent).

### Hosted runs (gh-slice.sh; route quoted)

The RED and GREEN legs are the two e2e legs of one hosted run: **50468893686** on
`test/github-actions-fluxnetworks` @ `8791c11` (the branch carries the exact slice bytes; the
current README was committed to it first, as slice 43 records, because `prepare` re-cuts from
`main` without README and the built package embeds it).

- ladder success: **130 tests**, `fmt EXIT:0`, `clippy EXIT:0`.
- default e2e: **PASS + EXIT:0** (the CS3 clause is in the PASS line).
- inverted `SELFTEST=controller-surge-carry`: **FAIL + EXIT:1** at the on-read.
- package rebuilt **224,150 B / `378e92e9...c42`** twice identical, `check` and `fits` exit 0,
  and `gh-slice.sh mirror` deployed exactly the delivered bytes.

`ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04 override=manual-dispatch`.
The route named GitHub as the queued fallback: its circuit was open on a queue-stalled run with
20 queued; Cloudflare is platform-ineligible for slice kinds; Sengi was credits-exhausted;
Groundbox at capacity; the CircleCI token invalid. The named-selftest dispatch used the manual
template form (`gh workflow run ... -f selftest_name=controller-surge-carry`) because
`gh-slice.sh dispatch` has no `selftest_name` input.

### In-game proof (run 50468893686; default leg and named inverted leg)

Default leg, verbatim (the CS3 lines):

```
== CS3: a surged controller carries surge_mode 1b and its user priority through break and place ==
  surged controller before the break: Flux Controller at 4,100,20: 0/800000 FE (network 4545, limit 800000 FE/t, priority 100000, wants 0, stats in=0 out=0 plugs=0 points=0 controllers=1 storages=0 buffer=0 stored=0, t=7876)
  carried fluxnetworks:flux_controller: energy=none network=4545 stored_energy=none has_config=1 block_entity_data=1
  surged controller held components: {"fluxnetworks:device_config":{limit:800000,network_id:4545,priority:37,surge_mode:1b}}
  restored surged controller: Flux Controller at 2,100,20: 0/800000 FE (network 4545, limit 800000 FE/t, priority 100000, wants 0, stats in=0 out=0 plugs=0 points=0 controllers=1 storages=0 buffer=0 stored=0, t=8154)
CONTROLLER-SURGE-CARRY: a controller surged at user priority 37 kept surge_mode 1b and priority 37 in its drop's parsed device_config (network 4545), and the placed successor answered priority 100000 again
```

The named inverted leg, verbatim tail:

```
  carried fluxnetworks:flux_controller: energy=none network=4545 stored_energy=none has_config=1 block_entity_data=1
  surged controller held components: {"fluxnetworks:device_config":{limit:800000,network_id:4545,priority:37,surge_mode:1b}}
  SELFTEST(controller-surge-carry): expecting the carried controller NOT to read surge_mode 1 (this must fail)
FAIL: SELFTEST inverted-controller-surge-carry: the carried controller parsed surge_mode 1b, as it should (selftest: must fail)
EXIT:1
```

Logs mirrored to `ports/_shared/evidence/github-actions-probes/fluxnetworks/run-50468893686/`
and copied to `evidence/fluxnetworks/controllersurgecarry/e2e-controllersurgecarry-gh-{launcher,selftest}.log`.

### Coverage (the carry-adjacent row closed)

| Family | State | Where |
|---|---|---|
| a surged controller's drop carries the surge bit and the USER priority | **tested** | CS3: `device_config` parsed `surge_mode 1b`, `priority 37`, `network 4545`; the payload agrees; the successor parses `priority 100000` |
| the successor restores the surge read | **tested** | CS3: the placed controller at 2,100,20 parses priority 100000 (and network 4545) |
| the carry is fail-capable under a named family | **tested** | run 50468893686 `SELFTEST=controller-surge-carry`: FAIL + `EXIT:1` at the surge_mode read |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **Evidence-only slice.** No behaviour changed against 0.2.30, so no bump and no publishing:
   the hosted ladder rebuilt the package byte-identical to the delivered one.
2. **No new unit test** (TDD mapping above): the carry rules are already unit-tested and a
   test-only edit to the packed `runtime.rs` would change package bytes without behaviour.
3. **The optional `config` arguments** were added to the existing mode instead of a new one so
   CB1's legacy call (`config 4242`) keeps working unchanged; `configcomponents` is a new mode
   because the held-components string is a different input shape.
4. **No visual claim for CS3**: it asserts parsed numbers only. Two exported frames were
   read-open (below); the rest stay hashed in `shots-manifest.txt`.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 2 frame(s), sha256 f8299c23aa6cfcb67a9260146ac172b9d472cf545fd249aa4ca58c2dbb9e0370 (breakkeep-restored), daf145d8086a221eef0f2b749e1628ca0028dff9f0e2acec5161215322f3f884 (breakkeep-empty), verdict recorded (breakkeep-restored shows the placed herculean storage at the crosshair with the chat overlay reading 5000000/16000000 FE, network 6060, priority -999979, matching BK5's parsed assertion; breakkeep-empty is the same camera after that block was removed, so the pair differs as the harness asserts; CS3 asserts parsed numbers only and makes no visual claim), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04 override=manual-dispatch; route rationale: GH queued fallback - its circuit open on a queue-stalled run and 20 queued; Cloudflare platform-ineligible for slice kinds; Sengi credits-exhausted; Groundbox at capacity; CircleCI token invalid); single backend: no other backend tried

### Changelog

> No version - evidence only. The controller's surge bit is now observed through break and
> place: a controller surged at user priority 37 dropped a stack whose parsed `device_config`
> read `surge_mode 1b` / `priority 37` / network 4545, and the placed successor parsed priority
> 100000 again; the `SELFTEST=controller-surge-carry` inversion fails `EXIT:1` as required.
> Package unchanged at 224150 B, sha256
> 378e92e92e8cf3597d187c14f405cae378860739a3303815f73ca047c21a2c42.

### Package

- Delivered `fluxnetworks.hmod` **224,150 B**, sha256
  `378e92e92e8cf3597d187c14f405cae378860739a3303815f73ca047c21a2c42`, version inside
  **0.2.30**, 135 entries, no packed `Cargo.lock`.
- Hosted run 50468893686 rebuilt it twice byte-identical, `check` EXIT:0 and `fits`
  (`7ec3f5b made for`) EXIT:0; `gh-slice.sh mirror` deployed those exact bytes.

## Next slice

**The controller's charged buffer carried through break and place** (slice 6's row: "an empty
buffer still carries config-only (CB1/CB2 green unchanged); a charged buffer now also carries
its FE (unit-tested patch; no in-game charged-break leg)"). Fits `machines` (the same break/keep
machinery, the ctl component readback and the existing energy command, no new surface). In game:
place a controller beside a source storage and plug on a joined network, let its demand buffer
fill to 800000 FE (parsed in `info`), break it in survival, assert `ctl inventory` parses the
held stack's `fluxnetworks:stored_energy` 800000 and `minecraft:block_entity_data` energy 800000
beside `device_config`, place the successor and assert `info` parses 800000/800000 FE again; a
`SELFTEST=controller-charged-carry` family inversion flips the parsed stored_energy read.

## Slice 45 - the charged controller's buffer through break and place, observed in game (evidence-only, still 0.2.30)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version unchanged: 0.2.30** (evidence-only: a harness phase, two
parser modes and their named family inversion, no `src/` change), so the delivered package
is unchanged (`224,150 B`, sha256
`378e92e92e8cf3597d187c14f405cae378860739a3303815f73ca047c21a2c42`) and both hosted runs
rebuilt it twice byte-identical and deployed the same sha. Class `content`, tier
`machines`, licence MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> **The controller's charged buffer carried through break and place** (slice 6's row: "an
> empty buffer still carries config-only (CB1/CB2 green unchanged); a charged buffer now
> also carries its FE (unit-tested patch; no in-game charged-break leg)"). Fits `machines`
> (the same break/keep machinery, the ctl component readback and the existing energy
> command, no new surface). In game: place a controller beside a source storage and plug
> on a joined network, let its demand buffer fill to 800000 FE (parsed in `info`), break it
> in survival, assert `ctl inventory` parses the held stack's `fluxnetworks:stored_energy`
> 800000 and `minecraft:block_entity_data` energy 800000 beside `device_config`, place the
> successor and assert `info` parses 800000/800000 FE again; a
> `SELFTEST=controller-charged-carry` family inversion flips the parsed stored_energy read.

### Gate first (cites, before any edit)

- `licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported -> dispatchable`
  (exit 0); `dispatch-gate.py fluxnetworks` -> `fluxnetworks: licence -> MIT: ok` and
  `fluxnetworks: registry -> OURS on main (status=ported): publish an Update, never an Add`
  (exit 0).
- `check-skills.py --brief var/migration/brief-slice-fluxnetworks-topup.md` ->
  `SKILLS GATE: PASS` (exit 0).
- Manifest re-measured before any edit: `version = "0.2.30"`, `horizon = 7ec3f5b...`,
  `mixins = e59da90...`, `game = "26.3"`. Delivered package **224,150 B**,
  sha256 `378e92e9...c42` (version inside 0.2.30).
- Registry state from `gh` before acting: `mods/fluxnetworks.toml` on `main` heads
  **0.2.30** (published 2026-12-19; the 0.2.29/0.2.26 records follow it) and
  `gh pr list --search fluxnetworks --state open` -> `[]` (no open PR). **0.2.31 unused**;
  this slice makes no version, so it stays unused. No PR is opened or touched by this job.
- Author repo `AdLf0208/flux_networks`, branch `test/github-actions-fluxnetworks`:
  `gh-slice.sh prepare` re-cut it from `main` (`BRANCH_SHA=2a99928`), and the port's
  `README.md` (packed - the branch copy must equal it or the hosted package differs from
  the delivered one, slice 33's trap) was synced on top with `[skip ci]` (head
  **`9fc148d`**).
- Jar census re-derived from `FluxNetworks-1.21.1-8.0.0.jar` (read only, no decompile):
  `data/fluxnetworks/loot_table/blocks/flux_controller.json` copies
  `fluxnetworks:device_config` + `fluxnetworks:stored_energy` from the block entity
  (`minecraft:copy_components`, `source: block_entity`), and the controller classes
  (`FluxControllerHandler`, `TileFluxController`) are in the jar.

### Upstream model (analysis; clean-room rewrite)

The controller is an `IFluxPoint` whose handler holds the wireless demand buffer
(`mBuffer`, persisted as the block entity's `energy`, initial limit `defaultLimit`
800,000) - the slice-6 gate's reading, re-cited from the same public MIT repo
(`SonarSonic/Flux-Networks` 1.21 @ `ea8b6e0`). Its loot table copies the buffer out as
`stored_energy` and the settings as `device_config`; placement merges them back. The port
implements exactly that (`controller_carry_patch` writes `stored_energy` and the payload
`energy` only while the buffer holds FE; `carried_controller_with` clamps). What was
missing is the in-game observation, not the rule.

### What changed (harness only, no product bytes)

| File | Change |
|---|---|
| `tools/e2e.sh` | **CB3** right after WC2 (controllerJ at 11,100,20 is full from WC1 and WC2's flip leaves it untouched with the wireless off): asserts the parsed `800000/800000 FE` before the break, survival-breaks it, parses the drop, places the successor back at the same cell and asserts `800000/800000 FE` and network 77 again; a `SELFTEST=controller-charged-carry` inversion of the parsed `stored_energy`; the PASS line gains the clause |
| `tools/parse_carry.py` | `configenergy <network> <energy>` (device_config + payload energy + stored_energy all exact) and `configenergycomponents <network> <energy>` (the `ctl inventory` held-components string: device_config network + stored_energy) |

No `src/`, data, asset or manifest change: `src/lib.rs` and `src/runtime.rs` are the
delivered 0.2.30 bytes.

### TDD red then green (hosted)

| Run | Input | Verdict |
|---|---|---|
| **50477057666** (red first, family) @ `9fc148d` | `selftest_name=controller-charged-carry` | default leg **PASS + EXIT:0** (the new CB3 clause in the PASS line); the family inverted leg **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-controller-charged-carry: the carried controller parsed stored_energy 800000, as it should (selftest: must fail)` |
| **50481484990** (green) @ `9fc148d` | `selftest_name=1` | default leg **PASS + EXIT:0**; the generic inverted leg **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-networkscap-first: the first join read network 901 under maximumPerPlayer=1, as it should (selftest, must fail)` (the standing earliest inversion) |

The family run is the fail-capability proof: the exact `stored_energy` read that would
catch a lost buffer is what fails under the inversion, and the workflow requires the
`(selftest: must fail)` marker before it accepts the inverted leg.

Ladder (both runs; logs in
`../_shared/evidence/github-actions-probes/fluxnetworks/run-<id>/`): fmt `EXIT:0`,
clippy `EXIT:0` (0 warnings), unit `EXIT:0` (**130 passed**, 0 failed - unchanged, no
new unit test: the rules are already unit-tested since slice 6 and a test-only edit to
the packed `runtime.rs` would change package bytes without behaviour, slices 42-44
precedent), native build on the released launcher 0.2.110 `EXIT:0`
(`native-7ec3f5b-86c8b71a13a2 built and selected for its instance.`), package x2
`BUILD_CMP=identical`, `CHECK_EXIT=0`, `FITS_EXIT=0` (`7ec3f5b made for`).

Route (quoted at dispatch): `GH queued: GH unavailable: circuit-open: queue-stalled ...
GH queued backlog 38 >= 20; Cloudflare ineligible (platform boundary); Sengi
unavailable (credits-exhausted); Groundbox unavailable (held:free_minutes_used);
CircleCI token invalid/suspended` -> GitHub queued fallback, manual dispatch on
`ubuntu-24.04` (`gh-slice.sh dispatch` has no `selftest_name` input, the manual
template form is used).

### In-game proof (hosted run 50481484990, default leg, verbatim)

```
== CB3: a charged controller carries its 800000 FE demand buffer through break and place ==
  charged controller before the break: Flux Controller at 11,100,20: 800000/800000 FE (network 77, limit 800000 FE/t, priority 0, wants 0, stats in=0 out=0 plugs=1 points=0 controllers=1 storages=0 buffer=800000 stored=0, t=9337)
  carried fluxnetworks:flux_controller: energy=800000 network=77 stored_energy=800000 has_config=1 block_entity_data=1
  charged controller held components: {"fluxnetworks:device_config":{limit:800000,network_id:77,priority:0,surge_mode:0b},"fluxnetworks:stored_energy":800000L}
  restored charged controller: Flux Controller at 11,100,20: 800000/800000 FE (network 77, limit 800000 FE/t, priority 0, wants 0, stats in=0 out=0 plugs=1 points=0 controllers=1 storages=0 buffer=800000 stored=0, t=9527)
CONTROLLER-CHARGED-CARRY: a controller holding 800000 FE in its demand buffer kept it through a survival break - the drop parsed stored_energy 800000 and payload energy 800000 beside device_config (network 77) - and its placed successor parsed 800000/800000 FE again
```

### Coverage (slice 6's row, resolved)

| Family | State | Where |
|---|---|---|
| controller's charged buffer carried through a break | **tested** | CB3: drop parsed `stored_energy 800000` + payload `energy 800000` + `device_config` network 77, held components the same two components |
| successor restores the buffer | **tested** | CB3: placed controller parses `800000/800000 FE`, network 77 |
| empty buffer stays config-only | tested (slice 5) | CB1/CB2 green in the same runs |
| the stored_energy read is fail-capable under a named family | **tested** | run 50477057666 `SELFTEST=controller-charged-carry`: FAIL + `EXIT:1` with the required marker |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Upstream defect check

None found: carrying the buffer as `stored_energy` + the payload `energy` is upstream's
loot shape, kept faithfully and now observed.

### Deviations

1. **Evidence-only, no version**: the product already carried the charged buffer; only
   the in-game observation and its named inversion were missing.
2. **The payload `energy` is asserted on the `/data get entity @s Inventory` line, not
   on `ctl inventory`**: the held-components view omits `minecraft:block_entity_data`
   (measured, slice 39), so `ctl inventory` proves `stored_energy` + `device_config`
   while the payload comes from the data-get reply (`bk_parse`). Both are the same stack.
3. **The rig is the WC charging rig** (controllerJ at 11,100,20, network 77): the tail
   named no rig, and this controller is the one that reaches a full 800000 FE demand
   buffer in game (WC1 filled it; WC2's flip leaves it standing). The successor is placed
   back in the same cell so every later wireless leg runs against the same controller.
4. **Visual**: 4 frames were read-open this session; the breakkeep pair is the only pair
   with an attributable differential (below). The rest stay hashed in
   `shots-manifest.txt`.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 4 frame(s), sha256 d30266e4ba5cf846fb880e01984accd8a644febd1eb4a34890550ba45b6b1c83 (breakkeep-restored), 14a2e4905cfa308758d84b762faa43b0fa0d427bc47734a1539ee66c2e7809d3 (breakkeep-empty), f9da1bfd33a8a1f152cbc584467b4f16ecd20a48cbc594a78f1232743977a06e (arm-east-true), d84032ba41c43501550558d6b4ccfb8cc83d719b2ab10d7897c5ca7d946fb33d (arm-east-disarmed), verdict recorded (breakkeep-restored shows the placed herculean storage at the crosshair with the chat overlay reading 5000000/16000000 FE, network 6060, priority -999979, matching BK5's parsed assertion, while breakkeep-empty is the same camera with that cell removed - the pair is a clear differential; the east-arm pair renders the plug but the 1/16 arm plate is not separable from the neighbour's face at that camera, so no directional claim is made for it beyond render presence; CB3 itself asserts parsed numbers only and makes no visual claim), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04 override=manual-dispatch; the route named the GH queued fallback - circuit open on a queue-stalled run and 38 queued, Cloudflare platform-ineligible for slice kinds, Sengi credits-exhausted, Groundbox held/free-minutes-used, CircleCI token invalid); single backend: no other backend tried

## Next slice

**The security records persist across a world relaunch** (slice 31's row
`password persistence across a relaunch | unit-tested | the store round-trip; no
relaunch leg`): `security.tsv` (owner, members with access levels, security level and
password) loads at `server_started` and flushes at close, but no leg has ever relaunched a
world and re-read it. Fits `machines` (the existing security rig and store parser, no new
surface). In game: on the owner's PRIVATE network 7001 grant the LAN guest USER and set
network 7002 ENCRYPTED with a password, quit and relaunch the same world, then assert the
guest's `info` on 7001 still answers (membership loaded, no command re-issued) and its
join to 7002 is refused without the password and accepted with it, while a fresh BLOCKED
guest is still refused; a `SELFTEST=security-persist` family inversion flips the
post-relaunch membership read.

## Slice 46 - the security records persist across a world relaunch, observed in game (evidence-only, still 0.2.30)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version unchanged: 0.2.30** (evidence-only: harness phases only, no
`src/` change), so the delivered package is unchanged (`224,150 B`, sha256
`378e92e92e8cf3597d187c14f405cae378860739a3303815f73ca047c21a2c42`) and both hosted runs
rebuilt it twice byte-identical and deployed the same sha. Class `content`, tier
`machines`, licence MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> **The security records persist across a world relaunch** (slice 31's row
> `password persistence across a relaunch | unit-tested | the store round-trip; no
> relaunch leg`): `security.tsv` (owner, members with access levels, security level and
> password) loads at `server_started` and flushes at close, but no leg has ever relaunched a
> world and re-read it. Fits `machines` (the existing security rig and store parser, no new
> surface). In game: on the owner's PRIVATE network 7001 grant the LAN guest USER and set
> network 7002 ENCRYPTED with a password, quit and relaunch the same world, then assert the
> guest's `info` on 7001 still answers (membership loaded, no command re-issued) and its
> join to 7002 is refused without the password and accepted with it, while a fresh BLOCKED
> guest is still refused; a `SELFTEST=security-persist` family inversion flips the
> post-relaunch membership read.

### Gate first (cites, before any edit)

- `licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported -> dispatchable`
  (exit 0); `dispatch-gate.py fluxnetworks` -> `fluxnetworks: licence -> MIT: ok` and
  `fluxnetworks: registry -> OURS on main (status=ported): publish an Update, never an Add`
  (exit 0).
- `check-skills.py --brief var/migration/brief-slice-fluxnetworks-topup.md` ->
  `SKILLS GATE: PASS` (exit 0).
- Manifest re-measured before any edit: `version = "0.2.30"`, `horizon = 7ec3f5b...`,
  `mixins = e59da90...`, `game = "26.3"`. Delivered package **224,150 B**,
  sha256 `378e92e9...c42` (version inside 0.2.30).
- Registry state from `gh` before acting: `mods/fluxnetworks.toml` on `main` heads
  **0.2.30** (published 2026-12-19) and no open `submit/fluxnetworks-*` PR. **0.2.31 unused**;
  this slice makes no version, so it stays unused. No PR is opened or touched by this job.
- Jar census re-derived from `FluxNetworks-1.21.1-8.0.0.jar` (read only, no decompile, sha256
  `29e511b2...d3a6`): `api/network/{AccessLevel,NetworkMember,SecurityLevel}.class`,
  `common/connection/{FluxNetwork,ServerFluxNetwork}.class` and `common/data/FluxPlayerData.class`
  are carried; `neoforge.mods.toml` still says `license="MIT"`, `version="8.0.0"`.

### Upstream model (analysis; clean-room rewrite)

Upstream keeps each network's security in the level SavedData (`mSecurityLevel`, `mPassword`,
the member map with the owner as OWNER, `ServerFluxNetwork.writeCustomTag`). This port keeps
the same fields in `<save>/horizon-mod-data/fluxnetworks/security.tsv`
(`format_security_store`/`parse_security_store`, unit-tested), loads it at `server_started`
and flushes it at close (`src/lib.rs`). What was missing was the observation that the file is
the state after a relaunch, not just a round-trip of itself.

### What changed (harness only, no product bytes)

| File | Change |
|---|---|
| `tools/e2e.sh` | **SP0-SP3** after PW1 (the security rig 23,100,18 on 7001 PRIVATE with the LAN guest USER, 7002 ENCRYPTED hunter2): the store parsed and hashed, the host world quit/relaunched and the LAN guest relaunched with **no security or member command re-issued**, the guest's 7001 info answering again, the 7002 password join (required/invalid/accepted) on a fresh unlinked plug at 0,120,0, and a recordless guest still refused before USER is restored; a `SELFTEST=security-persist` inversion of the post-relaunch membership read; the PASS line gains the clause |

No `src/`, data, asset or manifest change: `src/lib.rs` and `src/runtime.rs` are the
delivered 0.2.30 bytes (no new unit test: the store rules are unit-tested since slice 31 and
a test-only edit to the packed `runtime.rs` would change package bytes without behaviour,
the slices 42-45 precedent; the family inversion is the fail-capability proof).

### TDD red then green (hosted)

| Run | Input | Verdict |
|---|---|---|
| **50495651816** (family first) @ `45f672c` | `selftest_name=security-persist` | default leg **PASS + EXIT:0**; inverted leg **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-security-persist: the guest's info answered on the owner's private 7001 after the relaunch, as it should (selftest: must fail)`. SP3's restore read was `NO-INFO` (a harness defect: `secp_guest_info` took the LAST matching chat line while the messages array is newest-first, so it returned a stale line and the assertion matched its JSON text) |
| **50501932991** (family, final bytes) @ `f3b5d2b` | `selftest_name=security-persist` | default leg **PASS + EXIT:0** with SP3's restore reading a fresh device line (`t=2280`); inverted leg **FAIL + EXIT:1** with the same marker (no unit test added, 130 passed unchanged) |

The fix between the runs is the helper's `tail -1` -> `head -1` (the host's own `info()`
reads `head -1`); no product file changed. The inverted leg is the fail-capability proof:
the exact post-relaunch membership read is what fails under the inversion, and the workflow
requires the `(selftest: must fail)` marker before it accepts the inverted leg.

Ladder (both runs; logs in `../_shared/evidence/github-actions-probes/fluxnetworks/run-<id>/`):
fmt `EXIT:0`, clippy `EXIT:0` (0 warnings), unit `EXIT:0` (**130 passed**, 0 failed),
native build on the released launcher 0.2.110 `EXIT:0`
(`native-7ec3f5b-86c8b71a13a2 built and selected for its instance.`), package x2
`BUILD_CMP=identical`, `CHECK_EXIT=0`, `FITS_EXIT=0` (`7ec3f5b made for`).

Route (quoted at dispatch): `ROUTE_BACKEND=github ROUTE_KIND=full ROUTE_RUNNER_LABEL=ubuntu-24.04`
with rationale `GH queued: GH queued backlog 32 >= 20; Cloudflare ineligible (platform
boundary); Sengi unavailable (credits-exhausted); Groundbox unavailable (quota-exhausted,
free_minutes_left=0); CircleCI token invalid/suspended` -> GitHub queued fallback, manual
dispatch on `ubuntu-24.04` (`gh-slice.sh dispatch` has no `selftest_name` input, the manual
template form is used).

### In-game proof (hosted run 50501932991, default leg, verbatim)

```
== SP0: the security store holds the SEC2/PW1 state; both records parse ==
  security store before the relaunch:
# fluxnetworks security v1
7001	2	-	404198aacc6430219fdf8766c0d0096c:2
7002	1	hunter2	-
  store: 7001 private, guest 404198aacc6430219fdf8766c0d0096c user
  store sha256 before the relaunch: 7467d071d6bc6f29a82ba692979beb3b45a319590016a69f954d1139dcbd246d
== SP1: relaunch the same world and the LAN guest; NO security or member command re-issued ==
  relaunched world FluxNetworksE2E; issuing no security or member command from here
  store sha256 after the relaunch: 7467d071d6bc6f29a82ba692979beb3b45a319590016a69f954d1139dcbd246d
  lan open: {"ok":true,"port":35817}
  guest rejoined as Guest (its 7001 record names 404198aacc6430219fdf8766c0d0096c)
== SP2: the guest's info on the 7001 device still answers - its USER record was loaded ==
  guest info on 7001 after the relaunch: Flux Storage at 23,100,18: 2222/16000000 FE (comparator 1, network 7001, limit 120000 FE/t, priority -999967, t=2206)
SECURITY-PERSISTED: after relaunching the same world and the LAN guest with no security or member command re-issued, the guest's info on the owner's PRIVATE 7001 device answered again (parsed network 7001, 2222 FE) - its USER record was loaded from security.tsv - while the store sha256 was unchanged (7467d071...246d)
== SP2b: the guest's join of 7002 asks the loaded password: required, invalid, accepted ==
  block(0,120,0) = fluxnetworks:flux_plug
  guest reply: Network 7002 requires a password. (0 -> 1)
  guest reply: The password is invalid (0 -> 1)
  guest reply: Network id set to 7002. (0 -> 1)
  plug at 0,120,0 after the password join: Flux Plug at 0,120,0: 0/800000 FE (comparator 0, network 7002, limit 800000 FE/t, priority 0, t=2248)
PASSWORD-PERSISTED: after the relaunch the guest's join of the ENCRYPTED 7002 on an unlinked plug was answered 'Network 7002 requires a password.' with none, 'The password is invalid' with a wrong one, and 'Network id set to 7002.' with hunter2, the plug parsing 7002
== SP3: a recordless guest is still refused on 7001; USER restored ==
  host reply: Guest is no longer a member of network 7001.
  guest reply: Access denied: No permission (0 -> 1)
  host reply: Guest is now a member of network 7001 with user access.
  guest info after USER was restored: Flux Storage at 23,100,18: 2222/16000000 FE (comparator 1, network 7001, limit 120000 FE/t, priority -999967, t=2280)
SECURITY-FRESH-REFUSED: with its 7001 record removed (the access a fresh player has) the guest's info was refused with a new exact 'Access denied: No permission' line, and after the owner restored USER the same info answered 7001 again
```

### Coverage (slice 31's rows, resolved)

| Family | State | Where |
|---|---|---|
| password persistence across a relaunch | **tested** | SP0-SP2: store 7001 private + guest USER + 7002 encrypted/hunter2 parsed before; sha256 unchanged after the relaunch; guest's info on 7001 answered again with no command re-issued |
| the relaunch read is the membership, not a lost level | **tested** | SP3: the same guest with its record removed is refused exact, and answers again once USER is restored |
| the encrypted network's password survives | **tested** | SP2b: required / invalid / accepted on 7002, plug parsing 7002 |
| the post-relaunch membership read is fail-capable under a named family | **tested** | run 50501932991 `SELFTEST=security-persist`: FAIL + `EXIT:1` with the required marker |
| device-level owner (`TileFluxDevice.mOwnerUUID`) | **not ported** | unchanged row |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Upstream defect check

None found: the store is this port's faithful stand-in for upstream's SavedData fields, and
it reloads them unchanged.

### Deviations

1. **Evidence-only, no version**: the load/save shipped in 0.2.28; only the in-game relaunch
   observation and its named inversion were missing.
2. **No new unit test**: the store round-trip is unit-tested since slice 31; a test-only edit
   to the packed `runtime.rs` would change package bytes without behaviour (slices 42-45).
3. **The relaunch shape** is the harness's: the host world is quit and relaunched, then the
   LAN guest client is quit and relaunched and reconnects (WP2/CS2 precedent). The guest's
   7002 join runs on a fresh unlinked plug at 0,120,0 so it cannot disturb the security rig.
4. **A harness defect was found and fixed between the two runs** (SP3's stale-line read,
   run 50495651816); no product file was involved.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 15 frame(s), sha256 2d6d85dda57e6a77a0cea28909c41409577b4d6fa68eeca4cdea31f153629d8b (breakkeep-restored), ea2968f87118de9b665136af31ccbc6e17ec7c7650642dd859b39532ec900ded (breakkeep-empty), 48842657b0bef1e854d463e89a889539e8b07e9f5ccbdeacf81e64057f3dc0ff (arm-east-true), 29e269759722a81682ec9c53a9e72f8f973b673151b4efb653471bb78b3255fd (arm-east-false), 22e98fe28ec1412e1f07b7f2be208edf8426e4cc2d7adfdcd2de27ea2652f443 (arm-east-disarmed), 4e0f4b6dd67c3a884fd666674593274973eea6df1b79dd3685ad9d4dade07fe3 (arm-west-true), 5d9d03d784a7dfc53c3077cfa6c66a1bafb1bcc6b7bb8d2c6fd09bcc60d68017 (arm-west-false), 8a3d3cd3155f27b5a16d51691ebf734f9b70829088ebc4e8c9144894fd6583aa (arm-up-false), f678cd1154bba915a10b95b1a733a218e251d4eaa49b9645654e519b2084ac8f (arm-up-true), 6c988f4172ba09e5eb1759fece2c1ac135d93fa11752598d367a926a091d3cbe (arm-down-false), f1029477a6f33737ce30121258e8947766803a5b38f3a81888111ae23e16339a (arm-down-true), fcb0ff53438a9466de0bd18db82b4c3d1c80b33c2931e7ccaea078b63151425e (arm-north-false), 3ff17c7b836e40723edf9c807ab8fbf62bb09640db1e185bed9152a5c73b41b8 (arm-north-true), c75a0249ef6575ce7bd65d809a5a77e71d34816a42ad463ef2326b9d7a24f052 (arm-south-false), 7d2d140c62b384db1829eee934e537072d0400b24af19874dd0c94150837c8ce (arm-south-true), verdict recorded (breakkeep-restored shows the placed herculean storage at the crosshair with the chat overlay parsing its held stack - stored_energy 5000000L, block_entity_data network 6060, energy 5000000 - and the device line 5000000/16000000 FE, priority -999979, matching BK5's parsed assertion, while breakkeep-empty is the same camera after the cell was removed with no readout for it: a clear differential; in every arm frame the connector renders at the crosshair, but the 1/16 arm plate is not visually separable from the neighbour's face at that camera, so no directional claim is made beyond render presence and the parsed booleans remain the directional evidence), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04); single backend: no other backend tried (the route itself named the GitHub queued fallback: GH queued backlog 32 >= 20; Cloudflare platform-ineligible for slice kinds; Sengi credits-exhausted; Groundbox quota-exhausted; CircleCI token invalid/suspended)

## Next slice

**The device owner on a joined device** (slice 31's coverage row `device-level owner
(TileFluxDevice.mOwnerUUID) | not ported | the port has no placement hook and sets no device
owner; access is network-level (deviation 1)`; upstream `TileFluxDevice.java:397-405`: an
unlinked device is unprotected, otherwise `canPlayerAccess` answers the **device owner** or the
network access). The placement hook now exists at this pin (`on_block_placed_by`, used by
`bk_place_kept` and `wl_place`), so the row is no longer pin-blocked. Fits `machines` (the
existing block-entity compound, the security store and the access guard, no new renderer).
In game: the LAN guest places a plug, joins it to the owner's PRIVATE 7001 where the guest is
BLOCKED, and its `info` still answers (device owner), while the owner's `info` on the same
device answers too and a third, recordless player is refused; a `SELFTEST=device-owner`
inversion flips the guest's post-join read.

## Slice 47 - the device owner on a joined device, observed in game (0.2.31)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version 0.2.31** (gate: registry `main` head **0.2.30** and no open
`submit/fluxnetworks-*` PR, so **0.2.31 unused**). Class `content`, tier `machines`, licence
MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> **The device owner on a joined device** (slice 31's coverage row `device-level owner
> (TileFluxDevice.mOwnerUUID) | not ported | the port has no placement hook and sets no device
> owner; access is network-level (deviation 1)`; upstream `TileFluxDevice.java:397-405`: an
> unlinked device is unprotected, otherwise `canPlayerAccess` answers the **device owner** or the
> network access). The placement hook now exists at this pin (`on_block_placed_by`, used by
> `bk_place_kept` and `wl_place`), so the row is no longer pin-blocked. Fits `machines` (the
> existing block-entity compound, the security store and the access guard, no new renderer).
> In game: the LAN guest places a plug, joins it to the owner's PRIVATE 7001 where the guest is
> BLOCKED, and its `info` still answers (device owner), while the owner's `info` on the same
> device answers too and a third, recordless player is refused; a `SELFTEST=device-owner`
> inversion flips the guest's post-join read.

### Gate first (cites, before any edit)

- `licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported -> dispatchable`
  (exit 0); `dispatch-gate.py fluxnetworks` -> `fluxnetworks: licence -> MIT: ok` and
  `fluxnetworks: registry -> OURS on main (status=ported): publish an Update, never an Add`
  (exit 0).
- `check-skills.py --brief var/migration/brief-slice-fluxnetworks-topup.md` ->
  `SKILLS GATE: PASS` (exit 0).
- Manifest re-measured before any edit: `version = "0.2.30"`, `horizon = 7ec3f5b...`,
  `mixins = e59da90...`, `game = "26.3"`. Delivered package **224,150 B**,
  sha256 `378e92e9...c42`.
- Registry state from `gh` before acting: `mods/fluxnetworks.toml` on `main` heads
  **0.2.30** and `gh pr list --state open --search fluxnetworks` -> `[]`. **0.2.31 unused.**
  No PR is opened or touched by this job.
- Jar census re-derived from `FluxNetworks-1.21.1-8.0.0.jar` (read only, no decompile,
  sha256 `29e511b2...d3a6`): the six device loot tables copy `device_config` +
  `stored_energy` from the block entity, and the jar carries
  `common/block/FluxDeviceBlock.class` and `common/device/TileFluxDevice.class`.

### Upstream model (analysis; clean-room rewrite)

`SonarSonic/Flux-Networks` `1.21` @ `ea8b6e0` (analysis clone, deleted once the findings were
recorded; MIT):

| File | What it fixes |
|---|---|
| `common/device/TileFluxDevice.java:397-405` | `canPlayerAccess`: an unlinked device is unprotected; otherwise `mOwnerUUID.equals(player)` OR the network's `canPlayerAccess` |
| `common/block/FluxDeviceBlock.java:53-62` | `setPlacedBy`: after the stack's components are applied, `if (placer instanceof Player) device.setOwnerUUID(placer.getUUID())` |
| `common/device/TileFluxDevice.java:286-298,374-376` | `mOwnerUUID` persists under `FluxConstants.PLAYER_UUID` (`"player_uuid"`) in the saved compound |
| `register/Messages.java:396-427` | a device join checks the device access first, then the target network's, and re-sets the device owner to the joining player when the target network is valid |

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `DEVICE_OWNER_KEY`, `format_device_owner`, `parse_device_owner`, `device_access_allowed` (upstream's owner-or-network rule) - 2 tests |
| `src/lib.rs` | `owner_of`/`device_owner_patch`/`device_owner`; `may_use_device` now runs the runtime rule over the device owner and the network access; `DeviceItemPart` (`ItemPart::on_block_placed_by`) attached to the five device items and the controller item, writing the placer's uuid on placement - 1 glue test |
| `tools/e2e.sh` | **OW1-OW3** after SP3: the LAN guest places a plug, its saved `player_uuid` is parsed, it joins 7001 as USER, the owner blocks it, and the blocked guest's info on its own device answers while the same guest is refused on a 7001 device it does not own; a third, recordless player is refused; a `SELFTEST=device-owner` inversion flips the guest's post-join read; the PASS line gains the clause |
| `README.md`, `horizon-mod.toml`, `Cargo.toml` | the device owner described; 0.2.30 -> **0.2.31** |

### TDD red then green (hosted)

| Run | Head | Result |
|---|---|---|
| **RED** 50541882656 | `18ac334` | ladder red exactly on the new tests: `unit.log` `EXIT:101`, 18 `E0425 cannot find function` errors naming `device_access_allowed`, `format_device_owner`, `parse_device_owner`, `device_owner_patch` and `owner_of`; `fmt EXIT:0`; the e2e job skipped by the `needs: ladder` gate |
| 50543072992 | `1a16569` | ladder red at `fmt --check` (three expressions rustfmt reflows: `fn_call_width` 60 and the let-chain); no product defect |
| 50543781063 | `9247b8f` | ladder red at `unit` with two `JavaString` type errors (`Tag::String` holds a UTF-16 `JavaString`: no `Deref`, only `From<&str>`); fixed with `to_string_lossy()` and `.as_str().into()` |
| **GREEN** 50544315079 | `559e061` | ladder `EXIT:0`: fmt `EXIT:0`, clippy `EXIT:0` (0 warnings), unit **133 passed**, 0 failed; package x2 `BUILD_CMP=identical`; `CHECK_EXIT=0`, `FITS_EXIT=0` (`7ec3f5b made for`); default e2e **PASS + EXIT:0**; inverted `SELFTEST=device-owner` **FAIL + EXIT:1** with `(selftest: must fail)`; `SHOT_GATE=PASS frames=16` |

Route (quoted at dispatch): `ROUTE_BACKEND=github ROUTE_KIND=full ROUTE_RUNNER_LABEL=ubuntu-24.04`
with rationale `github primary (pipeline order: 1 GitHub Actions, 2 Cloudflare Builds, 3 Sengi,
4 Groundbox, 5 CircleCI; GH active 15/20, GH core 88%)`.

### In-game proof (run 50544315079, default leg, verbatim)

```
== OW1: the LAN guest places a plug; its uuid is saved as the device owner ==
  saved owner: 26, 100, 26 has the following block data: "404198aacc6430219fdf8766c0d0096c"
  guest reply: Network id set to 7001. (0 -> 1)
  plug after the guest's join: Flux Plug at 26,100,26: 0/800000 FE (comparator 0, network 7001, limit 800000 FE/t, priority 0, t=2152)
DEVICE-OWNER-SAVED: the LAN guest's player placement saved its uuid as the plug's player_uuid (parsed from the block entity) and the guest joined it to 7001
== OW2: the owner blocks the guest; the guest's info on its own device still answers ==
  guest BLOCKED on 7001 (store parsed)
  blocked guest info on its own device: Flux Plug at 26,100,26: 0/800000 FE (comparator 0, network 7001, limit 800000 FE/t, priority 0, t=2163)
  same blocked guest on a device it does not own: Access denied: No permission
  owner info on the same device: Flux Plug at 26,100,26: 0/800000 FE (comparator 0, network 7001, limit 800000 FE/t, priority 0, t=2178)
  guest USER restored (store parsed)
DEVICE-OWNER-INFO: on the guest's own plug (on the owner's PRIVATE 7001) the BLOCKED guest's info still answered (parsed 7001) while the same guest was refused on a 7001 device it does not own, and the owner's info answered too
== OW3: a third, recordless player is refused ==
  guest reply: Access denied: No permission
DEVICE-OWNER-THIRD-REFUSED: a third player with no record was refused on the guest-owned 7001 device
```

The named inverted leg, verbatim tail:

```
  SELFTEST(device-owner): expecting the guest's post-join read to be refused (this must fail)
FAIL: SELFTEST inverted-device-owner: the guest's info answered on a device it owns after it was blocked, as it should (selftest: must fail)
EXIT:1
```

### Coverage (slice 31's row)

| Family | State | Where |
|---|---|---|
| a player's placement records the device owner | **tested** | OW1: the block entity parsed `player_uuid` = the guest's uuid |
| the device owner uses a joined device the network blocks | **tested** | OW2: the BLOCKED guest's info answered (network 7001, t=2163) while the same guest was refused on a 7001 device it does not own |
| the network owner still answers on that device | **tested** | OW2: the host's info answered (t=2178) |
| a third, recordless player is refused | **tested** | OW3: `Access denied: No permission` on a fresh client |
| the owner read is fail-capable under a named family | **tested** | run 50544315079 `SELFTEST=device-owner`: FAIL + `EXIT:1` with the required marker |
| the join re-sets the device owner to the joining player (`Messages.java:421`) | **not ported** | the next slice; the placement owner is the model this slice closes |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **The owner saves as a 32-hex string, not a UUID int array.** Upstream's `tag.putUUID`
   writes four ints; this port's stores already use the 32-hex text form, so the block
   entity's `player_uuid` is that string and a malformed value is no owner.
2. **The owner is not carried through a break.** `carry_patch` keeps network/priority/
   surge/limit/energy; a player placement re-sets the owner from the placer anyway, so only
   a dispenser placement loses it (upstream's payload NBT would keep it).
3. **The blocked guest's join ran while it still held USER**: upstream refuses the join
   itself for a blocked player (`Messages.java:396-427` checks the device, then the network),
   so the block is set after the join and the info read is the asserted part.
4. **Visual**: the device-owner frame's attributable content is its chat overlay (the parsed
   lines); the plug itself stands behind the guest player at that camera.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 2 frame(s), sha256 cb4d91ee5baffe041c271b1069d9e567aad7a8545d8f9b27b51ee9cf678b9d10 (device-owner), a3893edcb698732f8e76d8b2acf7805a940bb0b2a89bfb88a1d9ae41c4878c34 (breakkeep-restored), verdict recorded (device-owner shows the chat overlay with the guest's saved player_uuid reply, the pre-block info at t=2152, the blocked membership line and the post-block info at t=2178 - the two device reads bracket the block exactly as OW2 parses; the plug itself is hidden behind the guest player at that camera, so no render claim is made for it; breakkeep-restored shows the placed herculean storage at the crosshair with its parsed held-stack components and the device line 5000000/16000000 FE, network 6060), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04); single backend: no other backend tried

### Changelog for 0.2.31

> The device owner lands: a player placing a flux device records itself as the device's
> owner (upstream TileFluxDevice.mOwnerUUID under player_uuid), and a joined device answers
> its owner even where its network blocks them - unlinked devices stay unprotected and the
> network access still decides for everyone else. Proven in game on the owner's PRIVATE
> network 7001: the LAN guest placed a plug, its saved player_uuid parsed as its uuid, and
> after the owner BLOCKED it on 7001 the guest's info on its own device still answered while
> the same guest was refused on a 7001 device it does not own; a third, recordless player
> was refused. The SELFTEST=device-owner inversion fails EXIT:1 as required. Package 226622 B,
> sha256 63d1045a4856c7a574eb39fbdd5a736b88ac2cb815f7b5b52890873f2479ffa6, check and fits
> (7ec3f5b) exit 0, verify-sdk-package green, 133 tests.

### Package

- Delivered `fluxnetworks.hmod` **226,622 B**, sha256
  `63d1045a4856c7a574eb39fbdd5a736b88ac2cb815f7b5b52890873f2479ffa6`, version inside
  **0.2.31**, no packed `Cargo.lock`.
- Hosted run 50544315079 rebuilt it twice byte-identical (`BUILD_CMP=identical`, both
  `63d1045a...ffa6`), `check` EXIT:0 and `fits` (`7ec3f5b made for`) EXIT:0; `gh-slice.sh
  mirror` deployed those exact bytes.

## Next slice

**The join re-sets the device owner** (this slice's coverage row `the join re-sets the device
owner to the joining player (Messages.java:421) | not ported`): upstream's device-join packet
sets `e.setOwnerUUID(p.getUUID())` whenever the target network is valid, so the player who
joins a device to a network becomes its owner in the same action, not only its placer
(`register/Messages.java:396-427`; the port's `Subcommand::Network` path is
`src/lib.rs`). Fits `machines` (the same block-entity compound and access guard, no new
surface). In game: the LAN guest places a plug (owner guest), the host joins it to 7001 (the
join's `setOwnerUUID(host)`), then the owner blocks the guest on 7001 and `ctl chat
"/fluxnetworks info <pos>"` from the guest parses `Access denied: No permission` while the
host's info still answers - the reverse of this slice - and a `SELFTEST=device-owner-join`
family inversion flips the guest's post-join refusal.

## Slice 48 - the join re-sets the device owner, observed in game (0.2.32)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version 0.2.32** (gate: registry `main` head **0.2.31** and no open
`submit/fluxnetworks-*` PR, so **0.2.32 unused**). Class `content`, tier `machines`, licence
MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> **The join re-sets the device owner** (this slice's coverage row `the join re-sets the device
> owner to the joining player (Messages.java:421) | not ported`): upstream's device-join packet
> sets `e.setOwnerUUID(p.getUUID())` whenever the target network is valid, so the player who
> joins a device to a network becomes its owner in the same action, not only its placer
> (`register/Messages.java:396-427`; the port's `Subcommand::Network` path is `src/lib.rs`).
> Fits `machines` (the same block-entity compound and access guard, no new surface). In game:
> the LAN guest places a plug (owner guest), the host joins it to 7001 (the join's
> `setOwnerUUID(host)`), then the owner blocks the guest on 7001 and `ctl chat
> "/fluxnetworks info <pos>"` from the guest parses `Access denied: No permission` while the
> host's info still answers - the reverse of this slice - and a `SELFTEST=device-owner-join`
> family inversion flips the guest's post-join refusal.

### Gate first (cites, before any edit)

- `licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported -> dispatchable`
  (exit 0); `dispatch-gate.py fluxnetworks` -> `fluxnetworks: licence -> MIT: ok` and
  `fluxnetworks: registry -> OURS on main (status=ported): publish an Update, never an Add`
  (exit 0).
- `check-skills.py --brief var/migration/brief-slice-fluxnetworks-topup.md` ->
  `SKILLS GATE: PASS` (exit 0).
- Manifest re-measured before any edit: `version = "0.2.31"`, `horizon = 7ec3f5b...`,
  `mixins = e59da90...`, `game = "26.3"`. Delivered package **226,622 B**,
  sha256 `63d1045a...ffa6`.
- Registry state from `gh` before acting: `mods/fluxnetworks.toml` on `main` heads
  **0.2.31** and `gh pr list --state open --search fluxnetworks` -> `[]`. **0.2.32 unused.**
  No PR is opened or touched by this job.
- Upstream re-read at `SonarSonic/Flux-Networks` branch `1.21` (`Messages.java`):
  `onTileNetwork` returns early when `e.getNetworkID() == networkID`, runs the device access
  check, then the target network's `canPlayerAccess(p, password)`, and on success calls
  `e.setOwnerUUID(p.getUUID())` only when `network.isValid()` before `e.connect(network)`.
  A disconnect (invalid target) and a re-join of the same network keep the owner.

### Upstream model (analysis; clean-room rewrite)

| File | What it fixes |
|---|---|
| `register/Messages.java:396-427` | `onTileNetwork`: same-network early return; device access; network access (password); on success `if (network.isValid()) e.setOwnerUUID(p.getUUID()); e.connect(network)` |

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `device_owner_after_join(target_valid, already_joined, joining, current)` - upstream's re-set rule and its three non-cases - 1 test (`a_join_re_sets_the_device_owner_to_the_joining_player`) |
| `src/lib.rs` | `re_set_device_owner_on_join` reads the saved owner and merges the new one before `network_id` is written; the `Subcommand::Network` arm reads `already_joined` first |
| `tools/e2e.sh` | **DJ1/DJ2** after OW2: the host joins the guest-placed plug to 7001 and the saved `player_uuid` parses as the 7001 record owner, then the owner blocks the guest and the guest's info is refused while the host's answers; a `SELFTEST=device-owner-join` inversion; the PASS line gains the clause; one new frame `device-owner-join.png` |
| `README.md`, `horizon-mod.toml`, `Cargo.toml` | the join-owner rule described; 0.2.31 -> **0.2.32** |

### TDD red then green (hosted)

| Run | Head | Result |
|---|---|---|
| **RED** 50549361506 | `db6f53b` | ladder red exactly on the new test: `unit.log` `EXIT:101`, 5 `E0425 cannot find function device_owner_after_join` errors (the test's five calls); `fmt EXIT:0`; the e2e job skipped by the `needs: ladder` gate |
| 50550487035 | `2b8fa44` | ladder red at `fmt --check` (an import-list reflow and one let-chain line width): no product defect |
| **GREEN** 50551272132 | `464da69` | ladder `EXIT:0`: fmt `EXIT:0`, clippy `EXIT:0` (0 warnings), unit **134 passed**, 0 failed; package x2 `BUILD_CMP=identical`; `CHECK_EXIT=0`, `FITS_EXIT=0` (`7ec3f5b made for`); default e2e **PASS + EXIT:0**; inverted generic `SELFTEST=1` **FAIL + EXIT:1**; `SHOT_GATE=PASS frames=17` |
| **FAMILY** 50560088719 | `464da69` | default e2e **PASS + EXIT:0**; inverted `SELFTEST=device-owner-join` **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-device-owner-join: the guest's info was refused on a device whose join re-owned it to the host, as it should (selftest: must fail)`; `SHOT_GATE=PASS frames=17` |

Route (quoted at dispatch): `ROUTE_DECISION backend=github kind=full
runner_label=ubuntu-24.04`, `GH_HEALTH=ready core=90%`; the family run was a
`workflow_dispatch` with `-f selftest_name=device-owner-join`.

### In-game proof (run 50551272132, default leg, verbatim)

```
== DJ1: the host's join of the guest-placed plug re-sets its saved owner to the host ==
  saved owner before the host's join: 26, 100, 8 has the following block data: "404198aacc6430219fdf8766c0d0096c"
  network 7001 owner (parsed networks store): 11246a8d5fa737c78c85bfa74820adce
  saved owner after the host's join: 26, 100, 8 has the following block data: "11246a8d5fa737c78c85bfa74820adce"
  plug after the host's join: Flux Plug at 26,100,8: 0/800000 FE (comparator 0, network 7001, limit 800000 FE/t, priority 0, t=2359)
DEVICE-OWNER-JOIN-SAVED: the host's join of the guest-placed plug re-saved player_uuid as the joining host's uuid (parsed from the block entity), so the join, not only the placement, sets the device owner
== DJ2: the owner blocks the guest; the guest's info is now refused ==
  guest BLOCKED on 7001 (store parsed)
  blocked guest info on the host-owned device: NO-INFO ["Access denied: No permission", "Replaced 1 slot(s) on Guest with [Flux Plug]", "Teleported Guest to 24.500000, 100.000000, 8.500000", "Access denied: No permission", ...]
  host info on the same device: Flux Plug at 26,100,8: 0/800000 FE (comparator 0, network 7001, limit 800000 FE/t, priority 0, t=2524)
  guest USER restored (store parsed)
DEVICE-OWNER-JOIN-REFUSED: after the host's join took the device owner, the blocked guest's info was refused with 'Access denied: No permission' while the host's info on the same device answered
```

The NO-INFO array is truncated after its fourth entry; the newest-first head is the fresh
refusal (see deviation 2).

The named inverted leg, verbatim tail (run 50560088719):

```
  SELFTEST(device-owner-join): expecting the guest's post-join read to answer (this must fail)
FAIL: SELFTEST inverted-device-owner-join: the guest's info was refused on a device whose join re-owned it to the host, as it should (selftest: must fail)
EXIT:1
```

### Coverage

| Family | State | Where |
|---|---|---|
| the join re-sets the device owner to the joining player | **tested** | DJ1: `player_uuid` parsed the guest before the host's join and the 7001 record owner after it |
| the joined device then refuses its former owner | **tested** | DJ2: the blocked guest's info refused while the host's info answered |
| the host still answers on the device | **tested** | DJ2: `Flux Plug at 26,100,8 ... t=2524` |
| a disconnect or same-network re-join keeps the owner | **tested (unit)** | `device_owner_after_join` test: invalid target and already-joined keep `current`, the console records nothing; no in-game leg (the command's success path writes `network_id` only) |
| the re-set is fail-capable under a named family | **tested** | run 50560088719 `SELFTEST=device-owner-join`: FAIL + `EXIT:1` with the required marker |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **The controller's join re-sets its owner too.** Upstream's `onTileNetwork` only sees
   `TileFluxDevice`; this port's `/fluxnetworks network` also joins the controller, which
   carries the same saved compound and access guard (slice 47 attached the owner part to the
   controller item), so the rule applies uniformly.
2. **DJ2's guest read came back as `NO-INFO`.** The fresh refusal is textually identical to
   an earlier `Access denied: No permission` in the guest's chat, so `secp_guest_info` (which
   compares the newest matching line to the previous one) cannot tell them apart; the
   newest-first head of the array is the fresh refusal. The assertion is still fail-capable
   in the meaningful direction: a granted read prints the device line ` at 26,100,8:`, which
   would fail it. Recorded as a harness limitation, not a product doubt.
3. **Visual:** the plug stands behind the guest player at that camera; the frame's
   attributable content is its chat overlay (the parsed lines above).

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 17 frame(s), sha256 58a4fbb9ffac998d (arm-down-false), 59e1a6342cc4e1a5 (arm-down-true), 0ea2de5676626ce7 (arm-east-disarmed), d460eb7fe6049981 (arm-east-false), 53c4f84a75667123 (arm-east-true), f9489a0513316f53 (arm-north-false), f14af2d4bc7b5889 (arm-north-true), 1c2b947d0e8d48c0 (arm-south-false), 47681e8441ee81b9 (arm-south-true), 75465c6da3ff8218 (arm-up-false), cbc874560cfab4ab (arm-up-true), e34445756345d109 (arm-west-false), b9db4935159897ce (arm-west-true), c4d1f5d942603e57 (breakkeep-empty), 6b5cffa7c87c476c (breakkeep-restored), ff6fb7abe3de9681 (device-owner-join), 35a41776896fcd13 (device-owner), verdict recorded (device-owner-join shows the chat overlay with the re-saved player_uuid 11246a8d5fa737c78c85bfa74820adce - the parsed 7001 owner - the pre-block device read t=2359, the blocked membership line and the host's post-block read t=2524, exactly DJ1/DJ2's parsed sequence; device-owner shows the same shape for OW2's 404198aa... guest owner with reads t=2243/t=2270; breakkeep-restored shows the placed herculean storage's held-stack components - stored_energy 5000000L, network_id 6060 - and the device line 5000000/16000000 FE, priority -999979, while breakkeep-empty is the same camera after removal with no readout: a clear differential; in the twelve arm frames the connector renders at the crosshair and the up/down arms show a visible extension above/below the connector in their true frames absent in false, while the four side arms are not visually separable at that camera, so the parsed boolean reads remain the directional evidence), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04); single backend: no other backend tried

### Changelog for 0.2.32

> The join re-sets the device owner: joining a device to a network re-saves it as the joining
> player's (upstream Messages.onTileNetwork's setOwnerUUID), so the actor of the join, not only
> the placer, owns the device - while a disconnect, a re-join of the same network and the
> console keep the current owner. Proven in game: the LAN guest placed a plug, the host joined
> it to 7001 and the saved player_uuid parsed the host; after the owner blocked the guest, the
> guest's info was refused while the host's answered. The SELFTEST=device-owner-join inversion
> fails EXIT:1 as required. Package 227538 B, sha256
> 19b45d85975d9539be767ae01076d35cf3650c00d0bff1b84da6a0d15e13e428, check and fits (7ec3f5b)
> exit 0, verify-sdk-package green, 134 tests.

### Package

- Delivered `fluxnetworks.hmod` **227,538 B**, sha256
  `19b45d85975d9539be767ae01076d35cf3650c00d0bff1b84da6a0d15e13e428`, version inside
  **0.2.32**, no packed `Cargo.lock`.
- Hosted run 50551272132 rebuilt it twice byte-identical (`BUILD_CMP=identical`, both
  `19b45d85...428`), `check` EXIT:0 and `fits` (`7ec3f5b made for`) EXIT:0; `gh-slice.sh
  mirror` deployed those exact bytes (the family run 50560088719 produced the same sha).

## Next slice

**The device owner is carried through a break** (slice 48's coverage/deviation 2 of slice 47:
`the owner is not carried through a break`): upstream saves `mOwnerUUID` in the block entity's
NBT, so the broken device's drop carries `player_uuid` and a placement restores it - this port's
`carry_patch` keeps network/priority/surge/limit/energy only, and a player placement re-sets the
owner from the placer, so only a dispenser placement loses it today. Fits `machines` (the same
carry patch and block-entity compound). In game: the LAN guest places a plug, the host joins it
to 7001 (owner host), a survival break parses the drop's `player_uuid` as the host's from its
`minecraft:block_entity_data` component, the successor placed at 22,100,8 reads
`player_uuid` = the host's via `/data get block`, and a `SELFTEST=device-owner-carry` family
inversion flips that parsed `player_uuid`.

## Slice 49 - the device owner rides a survival break (0.2.33)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version 0.2.33** (gate: registry `main` head **0.2.32** and no open
`submit/fluxnetworks-*` PR, so **0.2.33 unused**). Class `content`, tier `machines`, licence
MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> **The device owner is carried through a break** (slice 48's deviation 2 of slice 47: `the owner
> is not carried through a break`): upstream saves `mOwnerUUID` in the block entity's NBT, so the
> broken device's drop carries `player_uuid` and a placement restores it - this port's
> `carry_patch` keeps network/priority/surge/limit/energy only, and a player placement re-sets the
> owner from the placer, so only a dispenser placement loses it today. Fits `machines` (the same
> carry patch and block-entity compound). In game: the LAN guest places a plug, the host joins it
> to 7001 (owner host), a survival break parses the drop's `player_uuid` as the host's from its
> `minecraft:block_entity_data` component, the successor placed at 22,100,8 reads
> `player_uuid` = the host's via `/data get block`, and a `SELFTEST=device-owner-carry` family
> inversion flips that parsed `player_uuid`.

### Gate first (cites, before any edit)

- `licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported -> dispatchable`
  (exit 0); `dispatch-gate.py fluxnetworks` -> `fluxnetworks: licence -> MIT: ok` and
  `fluxnetworks: registry -> OURS on main (status=ported): publish an Update, never an Add`
  (exit 0).
- `check-skills.py --brief var/migration/brief-slice-fluxnetworks-topup.md` ->
  `SKILLS GATE: PASS` (exit 0).
- Manifest re-measured before any edit: `version = "0.2.32"`, `horizon = 7ec3f5b...`,
  `mixins = e59da90...`, `game = "26.3"`. Delivered package **227,538 B**,
  sha256 `19b45d85...e428`.
- Registry state from `gh` before acting: `mods/fluxnetworks.toml` on `main` heads
  **0.2.32** (published 2026-12-20) and `gh pr list --state open --search fluxnetworks` -> `[]`.
  **0.2.33 unused.** No PR is opened or touched by this job.
- Jar census re-read (no decompile): the six device loot tables copy
  `fluxnetworks:device_config` + `fluxnetworks:stored_energy` from the block entity only
  (`data/fluxnetworks/loot_table/blocks/*.json`), and the jar carries
  `common/block/FluxDeviceBlock.class` + `common/device/TileFluxDevice.class`.

### Upstream model (analysis; clean-room rewrite)

`SonarSonic/Flux-Networks` `1.21` @ `ea8b6e0` (analysis clone, MIT):

| File | What it fixes |
|---|---|
| `common/device/TileFluxDevice.java:286-298,374-376` | `mOwnerUUID` persists under `FluxConstants.PLAYER_UUID` (`"player_uuid"`) in the saved compound (NBT_SAVE_ALL/UPDATE) |
| `common/block/FluxDeviceBlock.java:53-62` | `setPlacedBy`: `applyComponentsFromItemStack(stack)`, then `if (placer instanceof Player) device.setOwnerUUID(placer.getUUID())` |
| `data/loot/FluxBlockLoot.java:64-85` | the device loot copies **only** `FLUX_CONFIG` + `STORED_ENERGY` - the owner is not among the item components, so upstream's own drop does not restore it |
| `common/item/FluxDeviceItem.java` | reads only `FLUX_CONFIG`/`STORED_ENERGY` for its tooltip; it never carries the owner |

The pinned engine has **no non-player block placement**: `dispenser.rs`
`dispense_default_method` handles equipment, spawn eggs and sulfur, then
`default_execute` (drop); the only block placements are `dispense_shulker_box` and
`dispense_chest` (`horizon-client/src/game/blocks/dispenser.rs:726,1895`). Upstream
registers no `DispenseItemBehavior` for its items either (0 hits in `src/main/java`).
A dispenser therefore drops a device item, never places it, and a player placement
always re-sets the owner from the placer.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `DeviceCarry.owner: Option<u128>`; `carried_device(device, default_limit, owner)` - an otherwise untouched device with an owner is carried, an unowned one stays plain - 1 test (`a_broken_device_carries_its_owner`) |
| `src/lib.rs` | `carry_patch` writes `player_uuid` into the `minecraft:block_entity_data` payload; `block_drops` reads the saved owner (`owner_of(&saved)`) into the device carry - 1 glue test (`the_carry_patch_carries_the_device_owner`) |
| `tools/parse_carry.py` | mode `owner <uuid hex>`: the payload-carrying stack's `block_entity_data` `player_uuid`, exact |
| `tools/e2e.sh` | **OW4** after CS3: a plug is joined to 7001 (owner host), a survival break's drop parses `owner=<host>` from `minecraft:block_entity_data`; a `SELFTEST=device-owner-carry` inversion flips the parsed owner; one new frame `device-owner-carry.png`; the PASS line gains the clause |
| `README.md`, `horizon-mod.toml`, `Cargo.toml` | the owner described as carried by the drop; 0.2.32 -> **0.2.33** |

### TDD red then green (hosted)

| Run | Head | Result |
|---|---|---|
| **RED** 50617222423 | `c87255f` | ladder red exactly on the new test: `unit.log` `EXIT:101`, 7 errors - `E0609 no field owner on type DeviceCarry` (3x) and `E0061 this function takes 2 arguments but 3 were supplied` (2x), naming `carried_device`; `fmt EXIT:0`; the e2e job skipped by the `needs: ladder` gate |
| 50617901273 | `b238920` | ladder red at `fmt --check` (4 reflow diffs): no product defect |
| **GREEN** 50622519444 | `062b19f` | ladder `EXIT:0`: fmt `EXIT:0`, clippy `EXIT:0` (0 warnings), unit **136 passed**, 0 failed; package x2 `BUILD_CMP=identical`; `CHECK_EXIT=0`, `FITS_EXIT=0` (`7ec3f5b made for`); default e2e **PASS + EXIT:0**; inverted generic `SELFTEST=1` **FAIL + EXIT:1**; `SHOT_GATE=PASS frames=18` |
| **FAMILY** 50626098191 | `062b19f` | default e2e **PASS + EXIT:0**; inverted `SELFTEST=device-owner-carry` **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-device-owner-carry: the drop parsed the host's player_uuid, as it should (selftest: must fail)`; `SHOT_GATE=PASS frames=18` |

Route (quoted at the first dispatch): `ROUTE_DECISION backend=github kind=full
runner_label=ubuntu-24.04`, rationale `GH queued: active 21 >= limit 20; Cloudflare ineligible
(platform boundary: cannot run cargo ladder/Minecraft e2e); Sengi unavailable (sengi health:
credits-exhausted ...); Groundbox unavailable (groundbox health: quota-exhausted ...); CircleCI
token invalid/suspended`; every later dispatch was `ROUTE_DECISION backend=github kind=full
runner_label=ubuntu-24.04` with `ROUTE_ADMISSION ... reason=github-ok`. The family run was a
`workflow_dispatch` with `-f selftest_name=device-owner-carry`.

### In-game proof (run 50622519444, default leg, verbatim)

```
== OW4: the device owner rides a survival break ==
  block(22,100,6) = fluxnetworks:flux_plug
  network(22,100,6) = Flux Plug at 22,100,6: 0/800000 FE (comparator 0, network 7001, limit 800000 FE/t, priority 0, t=8202)
  saved owner before the break: 22, 100, 6 has the following block data: "a93fd262f69f3c0cb31d32896c278848"
  carried fluxnetworks:flux_plug: energy=0 network=7001 stored_energy=0 has_config=1 block_entity_data=1 owner=a93fd262f69f3c0cb31d32896c278848
DEVICE-OWNER-CARRY: the survival break's drop carried player_uuid (parsed as the host's) in minecraft:block_entity_data; the successor read is blocked(no-non-player-block-placement) because a dispenser drops a plain BlockItem and a player placement re-sets the owner from the placer
```

The named inverted leg, verbatim tail (run 50626098191):

```
  SELFTEST(device-owner-carry): expecting the drop NOT to carry the host's player_uuid (this must fail)
FAIL: SELFTEST inverted-device-owner-carry: the drop parsed the host's player_uuid, as it should (selftest: must fail)
EXIT:1
```

### Coverage

| Family | State | Where |
|---|---|---|
| a survival break's drop carries the device owner | **tested** | OW4: the drop's `block_entity_data` parsed `owner=a93fd262...` (the 7001 owner) |
| an otherwise untouched device with an owner is not plain | **tested (unit)** | `a_broken_device_carries_its_owner`: owner-only carries, no owner stays `None` |
| the carry patch writes the owner beside config/energy | **tested (unit)** | `the_carry_patch_carries_the_device_owner` |
| the parsed owner is fail-capable under a named family | **tested** | run 50626098191 `SELFTEST=device-owner-carry`: FAIL + `EXIT:1` with the required marker |
| a non-player placement restores the carried owner | `blocked(no-non-player-block-placement)` | the pin's dispenser drops a plain BlockItem (`dispenser.rs` default method; only shulker box/chest place), upstream registers no dispense behaviour, and a player placement re-sets the owner (OW1). Measured in run 50617901273: the dispenser held the carried plug with its payload and placed nothing |
| the controller's owner through a break | **not ported** | `controller_carry_patch` stays config+buffer; the device family is what this slice carries |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **Upstream does not restore the owner either.** `FluxBlockLoot.createDevice` copies only
   `FLUX_CONFIG` + `STORED_ENERGY`, and `setPlacedBy` re-sets the owner only for a `Player`; the
   saved `player_uuid` never travels through upstream's item. This port's drop is the saved
   compound as `minecraft:block_entity_data`, so carrying the owner there is the port's
   documented carry route (the same one that carries energy/settings), adopted because the
   owner is persisted device state the access guard consumes. No player-observable change
   today: the only placement path that applies the payload has a placer who overwrites it.
2. **The successor read is blocked, not ported.** The brief's dispenser placement has no
   referent at this pin (see the coverage row); the e2e asserts the drop half and records the
   block in its own DEVICE-OWNER-CARRY line. The `blocked` reason is the pin's dispenser
   default behaviour, not a harness limitation.
3. **OW4 uses the host's join as the owner source.** The owner phases run before the BK
   helpers exist, and the guest session closes at OW3; OW1/DJ1 already prove a guest placement
   and join set the owner, so OW4 re-uses that rule with the host and asserts the same carry.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 18 frame(s), sha256 3942c16400759468 (arm-down-false), ab33e9c2b186cfb7 (arm-down-true), 3a261639aae1a316 (arm-east-disarmed), 904dc4e1cca5038e (arm-east-false), 8bc275a6e008630d (arm-east-true), 810c2953e239b534 (arm-north-false), 94f3cddcd72057d9 (arm-north-true), c0ebe3404f3132d6 (arm-south-false), 8259e8492cabcf21 (arm-south-true), cc559a5340ddc0b2 (arm-up-false), fd7c0a1fb677fa3c (arm-up-true), 6e9b2a24d20db6a7 (arm-west-false), 03de2dbbc80e2139 (arm-west-true), 025759a4f9b5d586 (breakkeep-empty), 9f2b9d53ccf09f2e (breakkeep-restored), f30efa5c3d542508 (device-owner-carry), ebb8ce979fa587df (device-owner-join), c0e72c789cb9c213 (device-owner), verdict recorded (device-owner-carry shows the chat overlay of the carried flux plug's block_entity_data with player_uuid a93fd262f69f3c0cb31d32896c278848 - the parsed 7001 owner - and network_id 7001, exactly OW4's parsed owner; device-owner shows the guest's saved uuid 404198aacc6430219fdf8766c0d0096c on the block entity with the two plug reads t=2307/t=2336 bracketing the blocked membership line; device-owner-join shows the plug reads t=2433/t=2601 and the blocked line with the plug hidden behind the guest's player model, so no render claim is made for it; breakkeep-restored shows the placed herculean storage's components - stored_energy 5000000, network 6060, player_uuid a93fd262..., priority 21 - and the device line 5000000/16000000 FE, network 6060, priority -999979, t=9459, while breakkeep-empty is the same camera after the removal ('Changed the block at -2, 100, 2') with no fresh readout: a clear differential; in the twelve arm frames the connector renders at the crosshair and the up/down arms show a visible extension above/below in their true frames absent in false, while the four side arms are not visually separable at that camera, so the parsed boolean reads remain the directional evidence), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04); single backend: no other backend tried

### Changelog for 0.2.33

> The device owner rides a break: a broken flux device's drop now carries its saved
> player_uuid in the minecraft:block_entity_data payload (upstream TileFluxDevice.mOwnerUUID),
> so a placement that does not come from a player restores it - a player placement still
> re-sets it from the placer exactly as upstream's setPlacedBy does. Proven in game: a plug
> joined to 7001 (owner a93fd262...) was survival-broken and its drop parsed owner=a93fd262...
> from the payload; the SELFTEST=device-owner-carry inversion fails EXIT:1 as required. The
> successor read is blocked(no-non-player-block-placement): the pin's dispenser drops a plain
> BlockItem (only shulker boxes and chests are placed) and upstream registers no dispense
> behaviour. Package 228596 B, sha256
> d3af5ad5d11d1726838e24fede72366a67b534bb396bb2ea5adeed8c53511025, check and fits (7ec3f5b)
> exit 0, verify-sdk-package green, 136 tests.

### Package

- Delivered `fluxnetworks.hmod` **228,596 B**, sha256
  `d3af5ad5d11d1726838e24fede72366a67b534bb396bb2ea5adeed8c53511025`, version inside
  **0.2.33**, no packed `Cargo.lock`.
- Hosted run 50622519444 rebuilt it twice byte-identical (`BUILD_CMP=identical`, both
  `d3af5ad5...1025`), `check` EXIT:0 and `fits` (`7ec3f5b made for`) EXIT:0; `gh-slice.sh
  mirror` deployed those exact bytes (the family run 50626098191 produced the same sha).

## Next slice

**A device menu/screen surface**: the port declares block entities and energy buffers but no
menu or screen at all (0 `MenuPart`/`ContainerPart` in `src/lib.rs`), and the jar's device GUIs
are not carried (README "What does not work": the controller's GUI screens are absent). Fits
`machines` (menus/screens at API 10/16/19/20/51 over the same block entities). In game: open a
storage's menu with `ctl screen`, click a slot with `ctrl click-slot`, move a carried flux dust
into it and assert the slot readback, with a `SELFTEST=menu-surface` inversion flipping the slot
count.

## Slice 50 - the device menu, observed in game (0.2.34)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version 0.2.34** (gate: registry `main` head **0.2.32** and the open
`submit/fluxnetworks-0.2.33` PR **#3347**, so **0.2.34 unused**). Class `content`, tier
`machines`, licence MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> **A device menu/screen surface**: the port declares block entities and energy buffers but no
> menu or screen at all (0 `MenuPart`/`ContainerPart` in `src/lib.rs`), and the jar's device GUIs
> are not carried (README "What does not work": the controller's GUI screens are absent). Fits
> `machines` (menus/screens at API 10/16/19/20/51 over the same block entities). In game: open a
> storage's menu with `ctl screen`, click a slot with `ctrl click-slot`, move a carried flux dust
> into it and assert the slot readback, with a `SELFTEST=menu-surface` inversion flipping the slot
> count.

### Gate first (cites, before any edit)

- `licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported -> dispatchable`
  (exit 0); `dispatch-gate.py fluxnetworks` -> `fluxnetworks: licence -> MIT: ok` and
  `fluxnetworks: registry -> OURS on main (status=ported): publish an Update, never an Add`
  (exit 0).
- `check-skills.py --brief var/migration/brief-slice-fluxnetworks-topup.md` -> `SKILLS GATE: PASS`
  (exit 0).
- Manifest re-measured before any edit: `version = "0.2.33"`, `horizon = 7ec3f5b...`,
  `mixins = e59da90...`, `game = "26.3"`. Delivered package **228,596 B**,
  sha256 `d3af5ad5...1025`.
- Registry state from `gh` before acting: `mods/fluxnetworks.toml` on `main` heads **0.2.32**;
  `gh pr list -R horizon-rust/horizon-mods --state open --search fluxnetworks` -> **#3347
  `Update fluxnetworks 0.2.33` (OPEN)**. **0.2.34 unused.** No PR was opened or touched.
- Jar census re-derived (read only, no decompile) at
  `../_shared/evidence/fluxnetworks/menu-surface/jar-census.txt`: the jar carries
  `register/RegistryMenuTypes.class`, `common/connection/FluxMenu.class` and the
  `client/gui/**` screens; upstream `FluxMenu.java` adds **0** slots (`addSlot`/`slots.add`
  hits 0) and the only item handler in `src/main/java` is `CuriosIntegration.java`
  (accessory slots, the port's `blocked(no-curio-surface)`), so the device GUI has no item
  inventory.

### Upstream model (analysis; clean-room rewrite)

`SonarSonic/Flux-Networks` `1.21` @ `ea8b6e0` (analysis clone, MIT):

| File | What it fixes |
|---|---|
| `register/RegistryMenuTypes.java` | one `fluxnetworks:flux_menu` type for every device, bound to a `TileFluxDevice` by the open packet |
| `common/connection/FluxMenu.java` | a communication menu only: no `addSlot`, `quickMoveStack` reads `slots.get(pIndex)` |
| `client/gui/GuiFluxDeviceHome.java`, `client/gui/tab/*` | the device GUI: button/tab screens over the menu (home, selection, wireless, connections, statistics, members, settings, create) |
| `client/gui/basic/GuiFluxCore.java` | `renderNavigationPrompt` for the no-selected-network state |

The pin's native shape used here: a content menu type
(`data/fluxnetworks/horizon/menu/device_menu.json`), a block container
(`Registrar::block_container`), a scoped `MenuPart` and a `Screen` on the block entity's part.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `menu_cell_limit(is_flux_item, engine_limit)` - the cell keeps the engine's stack limit for this mod's items and refuses others (0) - 1 test (`the_device_menu_cell_takes_only_flux_items`) |
| `src/lib.rs` | `DEVICE_MENU`/`DEVICE_MENU_SLOTS`/`DEVICE_MENU_CELL`; a one-slot `ModContainer` with the menu on every device and the controller (no automation face); `menu_part`; `DeviceMenuPart::menu_slot_rules`; `Screen` on `DevicePart`/`ControllerPart`; `Hooks::right_click_block` -> `device_right_click` (opens the menu through `Player::open_menu`) |
| `data/fluxnetworks/horizon/menu/device_menu.json` | the menu type: one container slot |
| `tools/e2e.sh` | **MN1-MN3** after OW4: a storage's menu opens (container screen, 37 slots), its cell refuses a carried vanilla item (cursor keeps it, container empty), takes 16 flux dust (cursor empty, container 16), and a reopened menu reads the same 16; a `SELFTEST=menu-surface` inversion, a `menu-surface.png` frame, the PASS clause |
| `README.md`, `horizon-mod.toml`, `Cargo.toml` | the menu described; 0.2.33 -> **0.2.34** |

### TDD red then green (hosted)

| Run | Head | Result |
|---|---|---|
| **RED** 50634996961 | `4d9e268` | ladder red exactly on the new test: `unit.log` `EXIT:101`, 4 `E0425 cannot find function menu_cell_limit` errors (the test's four calls); `fmt EXIT:0`; the e2e job skipped by the `needs: ladder` gate |
| fmt 50637496991 | `608f1d7` | ladder red at `fmt --check` (two import-list reflows): no product defect |
| e2e attempts on the way | 50638411819, 50644648778, 50649173977, 50657174881 | each a harness/product-boundary finding, not a menu defect: the pin's plain-click path opens no native mod block menu (the menu never opened; fixed with `right_click_block` + `Player::open_menu`), the client's screen slot list does not show a mod block menu's container slot (the readback moved to the block entity's own slots), and one source-slot scan clicked the wrong stack (exact seeded slots instead) |
| **GREEN** 50667664286 | `8381efe1` | ladder `EXIT:0`: fmt `EXIT:0`, clippy `EXIT:0` (0 warnings), unit **137 passed**, 0 failed; package x2 `BUILD_CMP=identical`; `CHECK_EXIT=0`, `FITS_EXIT=0` (`7ec3f5b made for`); default e2e **PASS + EXIT:0**; inverted generic `SELFTEST=1` **FAIL + EXIT:1**; `SHOT_GATE=PASS frames=19` |
| **FAMILY** 50672625190 | `8381efe1` | default e2e **PASS + EXIT:0**; inverted `SELFTEST=menu-surface` **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-menu-surface: the cell refused the vanilla item and the cursor kept it, as it should (selftest: must fail)`; `SHOT_GATE=PASS frames=19` |

Route: `ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04` (the dispatch probe;
the runs themselves were push-triggered on `test/github-actions-fluxnetworks`). At the probe the
admission gate refused with `circuit-open: queue-stalled` (Sengi credits-exhausted, Groundbox
quota-exhausted, Cloudflare ineligible for slice kinds); the push runs were queued on GitHub and
completed. The family run was a `workflow_dispatch` with `-f selftest_name=menu-surface`.

### In-game proof (run 50667664286, default leg, verbatim)

```
== MN1: a storage opens its device menu; the cell refuses a vanilla item ==
  block(26,100,26) = fluxnetworks:herculean_flux_storage
  menu: {"screen":"container","slots":37,"carried":null}
  after the vanilla click: container 'empty', carried 'minecraft:dirt x4'
MENU-VANILLA-REFUSED: the device menu opened and its cell refused a carried vanilla item (cell empty, cursor kept 4 dirt)
== MN2: the same click with flux dust lands in the cell ==
  carried after the pickup from 10: fluxnetworks:flux_dust x16
  after the dust click: container 'fluxnetworks:flux_dust x16', carried 'empty'
MENU-FLUX-ACCEPTED: the same click with 16 flux dust filled the cell and emptied the cursor
== MN3: closing and reopening reads the cell back from the block entity ==
  container after the reopen: fluxnetworks:flux_dust x16
MENU-PERSISTED: the reopened device menu read the same 16 flux dust from its saved cell
```

The named inverted leg, verbatim tail (run 50672625190):

```
  SELFTEST(menu-surface): expecting the cell to have taken the vanilla item (this must fail)
FAIL: SELFTEST inverted-menu-surface: the cell refused the vanilla item and the cursor kept it, as it should (selftest: must fail)
EXIT:1
```

### Coverage

| Family | State | Where |
|---|---|---|
| a device opens a menu on right-click | **tested** | MN1: `screen: container`, 37 slots (1 cell + 36 player) on `fluxnetworks:herculean_flux_storage` |
| the menu's item cell keeps the engine limit for this mod's items | **tested** | MN2: 16 flux dust moved into the cell and the cursor emptied |
| the cell refuses a vanilla item | **tested** | MN1: the dirt click left the cursor holding it and the container empty |
| the cell is saved by the block entity | **tested** | MN3: close + reopen read the same 16 |
| the refusal is fail-capable under a named family | **tested** | run 50672625190 `SELFTEST=menu-surface`: FAIL + `EXIT:1` with the required marker |
| the device access check on the menu (`TileFluxDevice.canPlayerAccess`) | **not ported** | the next slice; the commands keep the access rule |
| the GUI's tabs/buttons (wireless toggles, member/security pages, statistics) | **not ported** | client screens; the command surface stands in |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **Upstream `FluxMenu` has no item slots; the port's menu has one.** The pin's menu surface
   needs a container, so the device menu carries one cell. Its rule is the mod's own content
   (`menu_cell_limit`), not upstream's (there is nothing upstream to mirror).
2. **The right-click is the mod's own hook, not the engine's block use.** At this pin a plain
   click opens no native mod block menu (bibliocraft recorded the same measurement; this port's
   run 50638411819 saw `screen: playing` after `interact`). `Hooks::right_click_block` calls
   `Player::open_menu` against the block entity, as a block's `getMenuProvider` would.
3. **The client's screen slot list is not the readback for the container slot.** The `ctl screen`
   slot list showed the cell empty while the server held the stack (run 50649173977) and a stale
   stack in a pre-click capture (run 50667664286), so the e2e reads the block entity's own slots
   (`ctl container`) and the cursor (`ctl screen .carried`); the menu frame is the visual check.
4. **The cell is a plain item buffer.** It takes this mod's items and keeps them in the block
   entity (they ride the engine's container spill/save); nothing charges or consumes them yet.
5. **No access check on the menu.** Upstream's `FluxMenu.stillValid`/`canPlayerAccess` is not
   applied; the command surface keeps the security rule.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 4 frame(s), sha256 3f756947d0cb6583ae1de61c0072716013d6ffabc7476a9d1a245a9a9f055e34 (menu-surface), 1435c6f2bcda220dd2e696b2286d68099a01359e737eff97c7fae2af0ed9dbeb (breakkeep-restored), bd511495dcb5d8ef07ea88d9b3f96b04f699ea71aafdadf5765ca7bf707b570c (breakkeep-empty), 41bbbb721c191bf52e6271df5618aa2b7bd09525e12eae8592ddd3f81ab19a89 (family run menu-surface), verdict recorded (menu-surface shows the Herculean Flux Storage panel with the one cell holding 16 flux dust and the Inventory grid, matching MN3's parsed 16; breakkeep-restored shows the placed storage with its stored_energy/network/priority overlay while breakkeep-empty is the same camera after the removal - a clear differential), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04); single backend: no other backend tried

### Changelog for 0.2.34

> The device menu lands: right-clicking any flux device (or the controller) opens
> a block menu with one item cell, held by the block entity. The cell takes this
> mod's items and refuses others, and its contents survive closing the menu.
> Proven in game: a storage opened its 37-slot menu, refused a carried vanilla
> item with the cursor keeping it (container empty), took 16 flux dust (cursor
> empty, container 16), and a reopened menu read the same 16 from the saved block
> entity. The SELFTEST=menu-surface inversion fails EXIT:1 as required. Package
> 233010 B, sha256 bf90ecc2e37413de0df50b4c0ffdfeabcb66b34d1e181105c33eb812a1094309,
> check and fits (7ec3f5b) exit 0, verify-sdk-package green, 137 tests.

### Package

- Delivered `fluxnetworks.hmod` **233,010 B**, sha256
  `bf90ecc2e37413de0df50b4c0ffdfeabcb66b34d1e181105c33eb812a1094309`, version inside
  **0.2.34**, no packed `Cargo.lock`.
- Hosted run 50667664286 rebuilt it twice byte-identical (`BUILD_CMP=identical`, both
  `bf90ecc2...4309`), `check` EXIT:0 and `fits` (`7ec3f5b made for`) EXIT:0; `gh-slice.sh
  mirror` deployed those exact bytes (the family run 50672625190 produced the same sha).

## Next slice

**The device access check on the menu** (this slice's deviation 5; upstream
`TileFluxDevice.canPlayerAccess` at `:397-405` and `FluxMenu.stillValid`): the menu's
`MenuPart` currently ignores who opened it. `menu_slot_rules` gets `context.player`, and the
port already has `device_access_allowed` (owner-or-network access) plus the security store,
so the rule is expressible: a player the device or network blocks may open the screen but not
move items. Fits `machines` (the same menu and access rule, no new surface). In game: the LAN
guest opens a 7001 device's menu while BLOCKED on that private network and its carried flux
dust click is refused (cell empty, cursor kept), while the owner's same click lands; a
`SELFTEST=menu-access` inversion flips the guest's carried read.

## Slice 51 - the device access check on the menu (0.2.35)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version 0.2.35** (gate: registry `main` head **0.2.33** and the
open `submit/fluxnetworks-0.2.34` PR **#3451**, so **0.2.35 unused**). Class
`content`, tier `machines`, licence MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> **The device access check on the menu** (this slice's deviation 5; upstream
> `TileFluxDevice.canPlayerAccess` at `:397-405` and `FluxMenu.stillValid`): the menu's
> `MenuPart` currently ignores who opened it. `menu_slot_rules` gets `context.player`, and the
> port already has `device_access_allowed` (owner-or-network access) plus the security store,
> so the rule is expressible: a player the device or network blocks may open the screen but not
> move items. Fits `machines` (the same menu and access rule, no new surface). In game: the LAN
> guest opens a 7001 device's menu while BLOCKED on that private network and its carried flux
> dust click is refused (cell empty, cursor kept), while the owner's same click lands; a
> `SELFTEST=menu-access` inversion flips the guest's carried read.

### Gate first (cites, before any edit)

Evidence: `../_shared/evidence/fluxnetworks/menuaccess/gate.md` (+ `jar-census.txt`;
`slot-status-start` not needed - hosted only). `licence-gate.py` exit 0
(`MIT status=ported -> dispatchable`), `dispatch-gate.py` exit 0 (OURS on main: Update
route), `precheck-mod.py` exit 3 (already ported, continuation). Manifest re-measured
0.2.34 at 7ec3f5b, delivered package 233,010 B `bf90ecc2…4309`. Registry via `gh`:
main heads 0.2.33, PR #3451 (`Update fluxnetworks 0.2.34`) OPEN. Jar census:
`FluxMenu.class`, `TileFluxDevice.class`, `AccessLevel.class`, `SecurityLevel.class`
present. Upstream (`@ea8b6e0`, analysis only): `TileFluxDevice.onPlayerInteract`
(`:160-177`) is the one menu-open path and gates on `canPlayerAccess` (`:397-405`:
a valid network protects, the device owner passes, else the network's `canUse`);
`FluxMenu.stillValid` (`:34-41`) checks chunk-loaded + same level only;
`Messages.onDeviceBuffer` (`:242`) gates device writes the same way. Pin surfaces per
part: `MenuSlotRulesEvent.context` (`MenuSlotContext {player, pos, slots}`, hook
version 4), `MenuPart::menu_slot_pickup` + `MenuSlotPickupEvent` (same context,
`may_pickup`), `PlayersHost::player(uuid)`, `PlayerRef::level(host)`,
`BlockEntitiesHost::block_entity` / `BlockEntityRef::data`, the port's
security/creation/player stores and `device_access_allowed`. Verdict: **implement**;
no part is `blocked(<symbol>)`.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `menu_cell_limit_for(has_access, is_flux_item, engine_limit)` (no access -> 0) and `menu_cell_pickup(has_access)` - 1 test (`the_menu_cell_refuses_a_player_without_device_access`) |
| `src/lib.rs` | `menu_access_allowed(host, context)` resolving `context.player`/`context.pos` (the online player, its level, the block entity's data, the security store, `access_of`, `device_access_allowed`); `DeviceMenuPart::menu_slot_rules` applies it and `menu_slot_pickup` refuses the take |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.34 -> **0.2.35**; description names the menu's access rule |
| `README.md` | the menu bullet says a blocked player opens the screen but moves nothing |
| `tools/e2e.sh` | **MA0-MA4** after MN3 on MN's storage: emptied; the LAN guest joins it to a fresh network 7100 and owns it, makes it private and blocks the host by its parsed `/list` name; the host's dust click is refused, the same click lands once USER, a blocked take moves nothing, a USER take empties the cell; `menu-access.png` frame; the PASS clause |

### TDD red then green (hosted)

| Run | Head | Result |
|---|---|---|
| **RED** 50683762495 | `0c7b6d6` | ladder red exactly on the new test: `unit.log` `EXIT:101`, 6 `E0425` errors (the test's calls to `menu_cell_limit_for`/`menu_cell_pickup`); `fmt.log` `EXIT:0`; e2e skipped by the `needs: ladder` gate |
| fmt 50686044963 | `0c7b6d6` | ladder red at `fmt --check` (one `Some(access_of(...))` wrap): no product defect |
| unit 50687905442 | `68bb289` | unit `EXIT:101` `E0599`: `block_entity_data` is not a `&dyn Host` method (it is `BlockEntityRef::data`) |
| e2e 50690009643 | `5d678ad` | ladder **green** (fmt/clippy `EXIT:0`, unit **138 passed**), package x2 identical, check/fits 0; e2e failed at MA1: the member command ran before the guest rejoined |
| e2e 50709637955 | `3200920` | e2e failed at MA1: the store poll ran out before the queued member command executed |
| e2e 50713483889 | `d7da635` | e2e failed at MA1: the chat reply parsed but the store file committed later (member line on disk seconds after) |
| e2e 50717720403 | `9d0cbcd` | e2e failed at MA1: the guest's `interact` on the device answered `ok:true, screen: playing` - no menu opens for a LAN guest at this pin (the host's identical click opens it) |
| e2e 50728033583 | `b819c32` | the same guest menu open (menu wait + guest log captured; the store leg green) |
| e2e 50737883865 | `b819c32` | e2e failed at WP1 (slice 8): a skeleton killed the player mid-run and the held stack never charged again - identical package bytes to the passing runs, so a pre-existing harness flake |
| e2e 50746124197 | `fa9150c` | e2e failed at MA1: the console join made the host the 7001 owner record, so `member` answered "The network owner cannot be changed." |
| e2e 50753414350 | `4753470` | the same refusal after `data merge block`: OW4 had already joined 7001 as the host in this world |
| e2e 50766684100 | `135996a` | e2e failed at MA1: "The operation requires admin access to perform" - `ctrl command` acts as the host player, not as an owner console |
| **GREEN** 50785122561 | `2bdadb6` | ladder `EXIT:0`: fmt `EXIT:0`, clippy `EXIT:0` (0 warnings), unit **138 passed**, 0 failed; package x2 `BUILD_CMP=identical`; `CHECK_EXIT=0`, `FITS_EXIT=0`; default e2e **PASS + EXIT:0**; generic inverted `SELFTEST=1` **FAIL + EXIT:1** (`SELFTEST inverted-networkscap-first … (selftest, must fail)`); `SHOT_GATE=PASS frames=20` |
| **FAMILY** 50798259332 | `fa9150c` (harness fix only) | default e2e **PASS + EXIT:0**; inverted `SELFTEST=menu-access` **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-menu-access: the blocked player's carried dust was kept, as it should (selftest: must fail)`; ladder green, package x2 identical, check/fits 0, `SHOT_GATE=PASS frames=20` |

Route: `ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04` on every dispatch
(the push-triggered runs inherit the same backend; the family run was a `workflow_dispatch` with
`-f selftest_name=menu-access`). The `prepare` push runs of 50798243129 was cancelled by the
workflow's own concurrency group when the family dispatch superseded it, as designed.

### In-game proof (run 50798259332, default leg, verbatim)

```
== MA0: empty the cell MN3 left filled ==
  took from the cell: fluxnetworks:flux_dust x16
MENU-EMPTIED: the 16 flux dust MN3 left in the cell went back to the inventory
== MA1: the LAN guest owns 7100, blocks the host; the host's dust click is refused ==
  host player name (parsed /list): Player19312
  guest reply: Network id set to 7100.
  the storage after the guest's join: Flux Storage at 26,100,26: 0/16000000 FE (comparator 0, network 7100, limit 120000 FE/t, priority -1000000, t=8809)
  guest reply: Network 7100 security set to Private.
  guest reply: Player19312 is now a member of network 7100 with blocked access.
  security.tsv members of 7100: a03a83dcfe2632869278c3a39ae69e18:3
  menu: {"screen":"container","slots":37,"carried":null}
  carried after the pickup from 9: fluxnetworks:flux_dust x16
  after the blocked click: container 'empty', carried 'fluxnetworks:flux_dust x16'
MENU-ACCESS-REFUSED: a player BLOCKED on the private 7100 opened the device menu (container screen parsed) and its carried 16 flux dust click left the cell empty with the cursor still holding the dust
== MA2: as a USER, the same click lands in the same cell ==
  guest reply: Player19312 is now a member of network 7100 with user access.
  security.tsv members of 7100: a03a83dcfe2632869278c3a39ae69e18:2
  after the user click: container 'fluxnetworks:flux_dust x16', carried 'empty'
MENU-ACCESS-USER: the same player as a USER on the same network placed the 16 flux dust (container 16, cursor empty) where its blocked click placed nothing
== MA3: blocked again, the take from the filled cell moves nothing ==
  guest reply: Player19312 is now a member of network 7100 with blocked access.
  security.tsv members of 7100: a03a83dcfe2632869278c3a39ae69e18:3
  after the blocked take click: container 'fluxnetworks:flux_dust x16', carried 'empty'
MENU-ACCESS-PICKUP-REFUSED: the blocked player's take click on the filled cell moved nothing (the cell kept its 16 and the cursor stayed empty)
== MA4: as a USER, the take empties the cell into the cursor ==
  guest reply: Player19312 is now a member of network 7100 with user access.
  security.tsv members of 7100: a03a83dcfe2632869278c3a39ae69e18:2
  after the user take click: container 'empty', carried 'fluxnetworks:flux_dust x16'
MENU-ACCESS-PICKUP-ALLOWED: as a USER the same take click emptied the cell into the cursor (16 flux dust), the fail-capable pair of MA3
EXIT:0
```

The named inverted leg, verbatim tail (run 50798259332):

```
  SELFTEST(menu-access): expecting the dust to have landed (this must fail)
FAIL: SELFTEST inverted-menu-access: the blocked player's carried dust was kept, as it should (selftest: must fail)
EXIT:1
```

Both runs' logs are mirrored at
`../_shared/evidence/github-actions-probes/fluxnetworks/run-{50785122561,50798259332}/`
and copied to `../_shared/evidence/fluxnetworks-e2e/e2e-slice51-gh-{launcher,selftest}.log`.

### Coverage

| Family | State | Where |
|---|---|---|
| the cell refuses a blocked player's placement | **tested** | MA1: container empty, cursor kept 16 |
| the same click lands once the player is a USER | **tested** | MA2: container 16, cursor empty |
| the blocked player's take is refused (`menu_slot_pickup`) | **tested** | MA3: cell 16, cursor empty |
| the USER take empties the cell (the fail-capable pair) | **tested** | MA4: cell empty, cursor 16 |
| the refusal is fail-capable under a named family | **tested** | family run 50798259332 `SELFTEST=menu-access`: FAIL + `EXIT:1` with the marker |
| the access rule (owner-or-network, unlinked open) | **unit-tested** | `device_access_allowed` + `the_menu_cell_refuses_a_player_without_device_access` (138 tests) |
| a LAN guest opening its own device menu | **not drivable at this pin** | measured run 50728033583: the guest's `interact` on a device answered `ok:true` with `screen: playing` and no menu (the host's identical click opens it); the rule is player-generic and is proven with the host as the blocked player |
| closing the menu for a blocked player (`FluxMenu.stillValid`/`canPlayerAccess` refusal at open) | **not ported** | `menu_still_valid` gets no `Host`, so the device's network cannot be read there; the cell rule is the enforceable surface (deviation 1) |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **The screen still opens for a blocked player.** Upstream refuses the open
   itself (`onPlayerInteract` answers `ACCESS_DENIED`); the pin's menu hooks can
   only refuse slots, so the port keeps the screen open and refuses the cell
   (place and take).
2. **The blocked player in the in-game proof is the host.** A guest's own
   `interact` on a device opens no menu at this pin (measured, run
   50728033583), so the guest cannot be driven into its own menu; the host can,
   and the rule keys only on `context.player`. The guest is the network owner
   and runs the member flips; the host is its BLOCKED/USER member. The guest
   menu-open limitation is recorded above.
3. **Client prediction may allow one click first.** The security store is
   server-side; a client's own `menu_slot_rules` sees the public default and
   can predict a placement the server then refuses and resyncs. The final
   parsed state is the server's.
4. **Harness facts measured on the way** (kept in the attempt table): a
   `ctrl command` acts as the host player, not an owner console; a console join
   records the host as the network owner; the security store file commits after
   the chat reply.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 1 frame(s), sha256 e30f72dfd86a56e0b139674fb94a301bfab7525e9edbf378f6dce7f5f01ef954 (menu-access, family run 50798259332), verdict recorded (the frame shows the open Herculean Flux Storage menu panel with its one cell and the Inventory grid; the cell's contents are not drawn client-side at this pin - notes slice 50 deviation 3 - so the 16 is the server readback, no pixel claim), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04); single backend: no other backend tried

### Changelog for 0.2.35

> The device menu now keeps the device's access rule: a player the device or
> its network blocks may open the screen but can neither put a stack in the
> menu's cell nor take one out, while a permitted player's same click lands.
> Proven in game: a player BLOCKED on the private 7100 opened the menu, its
> carried 16 flux dust click left the cell empty with the cursor kept, the same
> click placed 16 once USER, a blocked take moved nothing, and a USER take
> emptied the cell into the cursor; the `SELFTEST=menu-access` inversion fails
> `EXIT:1` as required. Package 234369 B, sha256
> 84cacc88c12af199ea2dcc224e0840554b2760842325abee7dec2b4a8e0f898c, check and
> fits (7ec3f5b) exit 0, verify-sdk-package 1/1, 138 tests.

### Package

- Delivered `fluxnetworks.hmod` **234,369 B**, sha256
  `84cacc88c12af199ea2dcc224e0840554b2760842325abee7dec2b4a8e0f898c`, version inside
  **0.2.35**, 136 entries, no packed `Cargo.lock`.
- Hosted runs 50785122561 and 50798259332 rebuilt it twice byte-identical
  (`BUILD_CMP=identical`, both builds the same sha), `check` `EXIT:0` and `fits`
  (`7ec3f5b made for`) `EXIT:0`; `gh-slice.sh mirror` deployed those exact bytes.

## Next slice

**Refuse the device menu open for a player without access** (this slice's deviation 1;
upstream `TileFluxDevice.onPlayerInteract` answers `ACCESS_DENIED` instead of opening).
`device_right_click` is the port's own open path, so the rule is expressible there: on a
device the player may not use, send the exact `Access denied: No permission` line and
consume the click (no screen). In game: a BLOCKED player's `ctl interact` on the storage
leaves `screen: playing` and its chat gains exactly one `Access denied: No permission`
line, while a USER's opens `screen: container` with 37 slots; a `SELFTEST=menu-open-access`
inversion flips the blocked screen read.

## Slice 52 - the device menu open is refused for a player without access (0.2.36)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version 0.2.36** (gate: registry `main` head **0.2.33** and the open
`submit/fluxnetworks-0.2.34` PR **#3451** titled `Update fluxnetworks 0.2.35`, so **0.2.36
unused**). Class `content`, tier `machines`, licence MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> **Refuse the device menu open for a player without access** (this slice's deviation 1;
> upstream `TileFluxDevice.onPlayerInteract` answers `ACCESS_DENIED` instead of opening).
> `device_right_click` is the port's own open path, so the rule is expressible there: on a
> device the player may not use, send the exact `Access denied: No permission` line and
> consume the click (no screen). In game: a BLOCKED player's `ctl interact` on the storage
> leaves `screen: playing` and its chat gains exactly one `Access denied: No permission`
> line, while a USER's opens `screen: container` with 37 slots; a `SELFTEST=menu-open-access`
> inversion flips the blocked screen read.

### Gate first (cites, before any edit)

Evidence: `../_shared/evidence/fluxnetworks/menuopen/gate.md` (the jar census there;
hosted only, so no slot status). `licence-gate.py fluxnetworks` exit 0 (`MIT status=ported
-> dispatchable`), `dispatch-gate.py fluxnetworks` exit 0 (OURS on main: Update route),
`precheck-mod.py` exit 3 (already ported, continuation). Manifest re-measured at the gate:
0.2.36 at 7ec3f5b, delivered package 235,163 B `23c38c8c…a3a3` (the package the previous
0.2.36 attempt's hosted run 50850852578 produced). Registry via `gh`: `main` heads
0.2.33; PR #3451 (`Update fluxnetworks 0.2.35`) OPEN. Jar census (`FluxMenu.class`,
`TileFluxDevice.class`, `AccessLevel.class` present) and upstream analysis (`@ea8b6e0`,
clean-room): `TileFluxDevice.onPlayerInteract` is the one menu-open path and gates on
`canPlayerAccess` (a valid network protects, the device owner passes, else the network's
`canUse`); the refusal line is `FluxTranslate.ACCESS_DENIED` = `Access denied: No
permission`. Pin surfaces per part: `Hooks::right_click_block` + `RightClickBlockEvent`
(already the port's open path, slice 50), `PlayerRef::tell(host, Text)` (the slice-16
per-player line surface, `horizon-mod-vocab/src/host/players.rs:918` backend
`player_tell`), the port's `device_access_inputs`/`device_access_allowed` and its
security/creation/player stores. Verdict: **implement**; no part is `blocked(<symbol>)`.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `ACCESS_DENIED` (`FluxTranslate.ACCESS_DENIED`) and `device_open_refusal(linked, owner, player, network)` - `None` opens, else the exact line - 1 test (`the_device_menu_refuses_a_player_without_device_access`: unlinked open, owner passes a blocking network, a BLOCKED stranger refused with the exact line, USER/ADMIN/OWNER open, no player never refused) |
| `src/lib.rs` | `device_right_click`: on a device (or controller) the player may not use, send the line to the **clicked player** with `PlayerRef::tell` and consume the click (`InteractionResult::Success` + `Flow::Cancel`); the screen never opens |
| `tools/e2e.sh` | **MA0-MA6** after MN3: the cell emptied; the LAN guest joins the storage to a fresh private 7100 and blocks the host by its parsed `/list` name; MA1 the host's interact is refused (screen playing, exactly one access-denied line in the host window), MA2 as USER it opens a 37-slot container, MA3 the carried dust lands, MA4 the blocked take moves nothing, MA5 the USER take empties the cell, MA6 the blocked place with the menu still open places nothing; the `SELFTEST=menu-open-access` inversion; `menu-open-refused.png`/`menu-open-access.png` frames; the PASS clause |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.35 -> **0.2.36** (carried at the gate by the first attempt of this slice; this session kept it) |
| `README.md` | the menu bullet: a blocked player is refused the open with the access-denied line (carried at the gate) |

### TDD red then green (hosted)

| Run | Head | Result |
|---|---|---|
| fmt 50820235621 | - | ladder red at `fmt --check` (`EXIT:1`): no product defect |
| **RED** 50826070958 | - | unit `EXIT:101`: exactly the new test's symbols missing - 1 `E0425 cannot find value ACCESS_DENIED`, 5 `E0425 cannot find function device_open_refusal`; `fmt EXIT:0` |
| fmt 50831868213 | - | ladder red at `fmt --check` (`EXIT:1`): no product defect |
| e2e 50836485761 | - | ladder green (139 tests), package x2 identical; e2e red at MA1: `FAIL: the blocked click answered 0 access-denied lines, not exactly one` |
| e2e 50850852578 | - | same, the delivered-at-gate package 235,163 B `23c38c8c…`; the server log had `[CHAT] Access denied: No permission`, the host window 0 |
| **GREEN** 50927024630 | `463c14f` | ladder `EXIT:0`: fmt `EXIT:0`, clippy `EXIT:0` (0 warnings), unit **139 passed**, 0 failed; package x2 `BUILD_CMP=identical`; `CHECK_EXIT=0`, `FITS_EXIT=0` (`7ec3f5b made for`); default e2e **PASS + EXIT:0**; inverted generic `SELFTEST=1` **FAIL + EXIT:1**; `SHOT_GATE=PASS frames=22` |
| **FAMILY** 50933283300 | `463c14f` | default e2e **PASS + EXIT:0**; inverted `SELFTEST=menu-open-access` **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-menu-open-access: the blocked player's click opened no menu, as it should (selftest: must fail)`; package the same sha; `SHOT_GATE=PASS frames=22` |

Route on both dispatches: `ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04`
- GitHub queued fallback (GH active 37 >= limit 20; Sengi credits-exhausted, Groundbox
quota-exhausted, Circle token invalid per `ROUTE_RATIONALE`). The family run was a
`workflow_dispatch` with `-f selftest_name=menu-open-access`; the green run was dispatched
on the same branch head.

### Root cause of the two e2e reds (investigated, then fixed)

The refusal line was sent with `feedback(server, line)` - the command source, i.e. the
console. The server log showed `[CHAT] Access denied: No permission` while the clicked
player's chat window gained nothing, so MA1 counted 0. Upstream addresses the player
(`TileFluxDevice.onPlayerInteract`), and the pin has the per-player surface
(`PlayerRef::tell`, already proven by slice 16's superadmin line). The fix is one routing
line in `device_right_click`; nothing else changed. The rule itself
(`device_open_refusal`) was already correct and unit-tested - the defect was where the
line went, which no unit test can host; MA1's before/after window count is its proof.

### In-game proof (run 50927024630, default leg, verbatim)

```
  blocked click: screen playing, 'Access denied: No permission' lines 0 -> 1
MENU-OPEN-REFUSED: a player BLOCKED on the private 7100 was refused the device menu open (the screen stayed playing) with exactly one 'Access denied: No permission' line
  menu: {"screen":"container","slots":37,"carried":null}
MENU-OPEN-USER: the same player as a USER opened the device menu (container screen, 37 slots) where its blocked click had been refused
MENU-PLACE-USER: the same player as a USER put the 16 flux dust in the cell (container 16, cursor empty)
MENU-ACCESS-PICKUP-REFUSED: the blocked player's take click on the filled cell moved nothing (the cell kept its 16 and the cursor stayed empty)
MENU-ACCESS-PICKUP-ALLOWED: as a USER the same take click emptied the cell into the cursor (16 flux dust), the fail-capable pair of MA4
MENU-PLACE-REFUSED: the blocked player's carried click left the cell empty with the cursor still holding the dust
```

The PASS line ends `EXIT:0`; the generic inverted leg fails at the standing NS1
inversion (`SELFTEST inverted-networkscap-first … (selftest, must fail)`) with `EXIT:1`.
The named inversion, verbatim tail (run 50933283300):

```
  SELFTEST(menu-open-access): expecting the blocked click to have opened the menu (this must fail)
FAIL: SELFTEST inverted-menu-open-access: the blocked player's click opened no menu, as it should (selftest: must fail)
EXIT:1
```

MN1-MN3, MA0-MA6, SA/SO/SI, NS, CH, EC, FR, IB, BL, WP, WS, WC, CB, BK, the recipetypes
legs, the transfer legs, the password legs and the owner/security legs are green in the
same run.

### Coverage

| Family | State | Where |
|---|---|---|
| a BLOCKED player is refused the menu open (no screen) | **tested** | MA1: `screen playing`, exactly one line |
| the refusal line reaches the player's own chat | **tested** | MA1: window count 0 -> 1 (the two red runs counted 0 with the line only in the server log) |
| a USER opens the 37-slot menu | **tested** | MA2: `{"screen":"container","slots":37}` |
| device owner passes a blocking network, unlinked device opens, USER/ADMIN/OWNER open, no player never refused | **unit-tested** | `the_device_menu_refuses_a_player_without_device_access` (139 tests) |
| a menu already open when the player is blocked moves no items | **tested** | MA4/MA6 (slice 51 rule, green again) |
| the click is consumed (held item use not run) | **tested** | MA1: the empty hand's interact changed nothing else; the refusal leg's item replace/readback lines |
| controller open refusal | **same code path, not isolated in game** | `device_right_click` covers devices and the controller; MA drives a storage |
| a LAN guest opening its own menu | **not drivable at this pin** | slice 51 row (measured 50728033583); the rule is player-generic |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **The refusal is a per-player line, not command-source feedback.** Upstream sends it to
   the player; the port now does the same (`PlayerRef::tell`) and the console no longer
   sees it. This supersedes the first 0.2.36 attempt's `feedback` routing, which the two
   red runs measured as invisible to the player.
2. **The blocked player in the in-game proof is the host.** A guest's own `interact` on a
   device opens no menu at this pin (slice 51 deviation 2, measured); the guest is the
   network owner driving the member flips, and the rule keys only on the clicked player.
3. **No unit test hosts the `tell` routing.** The rule is unit-tested; the line's delivery
   is proven in game by MA1's window-count delta. A host would be needed to unit-test it.
4. Slice 51's deviations carry unchanged (client prediction may allow one click first; the
   client's cell drawing is not the server readback).

### Artefact cleanup

Hosted only: no local build, export cache, `target/` tree or `Cargo.lock` was created by this
session (checked: no `ports/fluxnetworks/target`, no flux export under
`~/.cache/horizon-e2e/7ec3f5b`). The mirrored screenshot PNGs of both runs were deleted after
the verdict + hashes were recorded; the delivered `.hmod` and the evidence logs are kept. The
earlier failed attempt's `shots-50850852578` PNGs are not this session's artefacts and were
left untouched.

### Changelog for 0.2.36

> The device menu now refuses the open itself for a player without access: on a device or
> controller the player may not use, the click is consumed and the player's own chat gets
> upstream's exact `Access denied: No permission` line, with no screen. Proven in game: a
> player BLOCKED on the private 7100 clicked a storage and read `screen playing` with
> exactly one access-denied line (0 -> 1 in its window), while the same player as a USER
> opened the 37-slot menu where its blocked click had been refused, placed and took a
> stack only as a USER, and the blocked take and place moved nothing with the menu still
> open; `SELFTEST=menu-open-access` fails `EXIT:1` as required. Package 235317 B, sha256
> 31f8ecfaabc609968670e3fe2b87e671ef0e2a56cd882c13a2548b9b51bc2a63, check and fits
> (7ec3f5b) exit 0, verify-sdk-package 1/1, 139 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 44 frame(s) across runs 50927024630 and 50933283300 (22 each), sha256 df82824d3204917bbe8c5e925601a5c3ddac5d02c71a7d9d9e653ec23b3141cd (menu-open-refused, 50927024630), b411461fd148e8e92554e61016c1e04f28e7330ea71bd4997c76966e4fac853c (menu-open-access, 50927024630), 05643a8a49c4a4a22b1639c414ce1ab5fe49f152cea2adad2ad44e7440d1bf9b (menu-open-refused, 50933283300), 502218f6cdd3384e6f6b0286edfa4497027345485eff813d20977bdf6f724354 (menu-open-access, 50933283300), the rest hashed in the two shots-manifest.txt files; verdict recorded (menu-open-refused shows the storage in world with NO menu panel and the exact access-denied line as the chat's last line, matching MA1; menu-open-access/menu-surface show the Herculean Flux Storage panel with its cell and Inventory grid matching MA2/MN3; menu-access shows the panel with the cell - the client cell drawing is unreliable at this pin, no pixel claim; breakkeep and arm frames corroborate their parsed families), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04); single backend: no other backend tried

Package: `fluxnetworks.hmod`, **235,317 B**, sha256
`31f8ecfaabc609968670e3fe2b87e671ef0e2a56cd882c13a2548b9b51bc2a63`.

## Next slice

**The device menu on every device type** (the slice-52 coverage row "controller open refusal
- same code path, not isolated in game" and slice 50's "the menu on every device and the
controller"): the menu Part is attached to all five device types and the controller, but
every menu leg so far drives one herculean storage. Attach-only-to-storage is a real
regression the current legs cannot see. Fits `machines` (the same menu, no new surface).
In game: place a plug, a point, the controller, a basic and a gargantuan storage, interact
with each and assert `screen: container` with 37 slots; interact with a plain stone block
and assert `screen: playing` (the differential); a `SELFTEST=menu-every-device` inversion
flips one type's screen read.
## Slice 53 - the device menu on every device type (0.2.37)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version 0.2.37** (gate: registry `main` head **0.2.33**, the open
`submit/fluxnetworks-0.2.34` PR **#3451** titled `Update fluxnetworks 0.2.35`, and
**0.2.36 queued for append to that PR** - so 0.2.37 was unused. By the end of the slice
`main` headed **0.2.36** with no `submit/fluxnetworks-*` PR open, so 0.2.37 is the next
Update). Class `content`, tier `machines`, licence MIT rank 0. No
publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> **The device menu on every device type** (the slice-52 coverage row "controller open refusal
> - same code path, not isolated in game" and slice 50's "the menu on every device and the
> controller"): the menu Part is attached to all five device types and the controller, but
> every menu leg so far drives one herculean storage. Attach-only-to-storage is a real
> regression the current legs cannot see. Fits `machines` (the same menu, no new surface).
> In game: place a plug, a point, the controller, a basic and a gargantuan storage, interact
> with each and assert `screen: container` with 37 slots; interact with a plain stone block
> and assert `screen: playing` (the differential); a `SELFTEST=menu-every-device` inversion
> flips one type's screen read.

### Gate first (cites, before any edit)

- `licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported -> dispatchable`
  (exit 0); `dispatch-gate.py fluxnetworks` -> `fluxnetworks: licence -> MIT: ok` and
  `fluxnetworks: registry -> OURS on main (status=ported): publish an Update, never an Add`
  (exit 0); `precheck-mod.py fluxnetworks` exit 3 (already ported - continuation).
- Manifest re-measured at the gate: `version = "0.2.36"` at `7ec3f5b`, delivered package
  **235,317 B**, sha256 `31f8ecfaabc609968670e3fe2b87e671ef0e2a56cd882c13a2548b9b51bc2a63`.
- Registry via `gh` before acting: `mods/fluxnetworks.toml` on `main` heads **0.2.33**;
  `gh pr list -R horizon-rust/horizon-mods --state open --search fluxnetworks` -> **#3451
  `Update fluxnetworks 0.2.35` (OPEN)**. 0.2.36 was not on the PR at the gate (pending
  append), so 0.2.37 is the next unused version. No PR was opened or touched.
- Jar census re-derived (read-only `unzip -l`, no decompile) at
  `../_shared/evidence/fluxnetworks/menueverydevice/jar-census.txt`: the jar carries
  `FluxMenu.class`, `TileFluxDevice.class`, `FluxDeviceType.class`, the device block classes
  and the `client/gui/**` screens; jar sha256 `29e511b2…d3a6`.
- Upstream model (`SonarSonic/Flux-Networks` `1.21` @ `ea8b6e0`, analysis only):
  `RegistryMenuTypes` binds one `fluxnetworks:flux_menu` for every device, and
  `TileFluxDevice.onPlayerInteract` is the one menu-open path - a `FluxMenu` serves every
  `TileFluxDevice`, the controller included.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `menu_device_kind(block)` - the device a block id answers the device menu as (the five devices and the controller), `None` for anything else - 1 test (`every_device_type_answers_the_device_menu`) |
| `src/lib.rs` | `device_right_click` classifies the clicked block with `crate::runtime::menu_device_kind` (replaces the ad-hoc `device_kind(..).is_none() && id != CONTROLLER`) |
| `tools/e2e.sh` | **ME** after MA6: a cleared row, then the plug, point, controller, basic and gargantuan storage each clicked (`screen: container`, 37 slots) and a plain stone block (`screen: playing`); a `SELFTEST=menu-every-device` inversion flips the controller's screen read; a `menu-every-device.png` frame; the PASS clause |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.36 -> **0.2.37** |

### TDD red then green (hosted)

| Run | Head | Result |
|---|---|---|
| **RED** 50945427951 | `744ab75` | ladder red exactly on the new test: `unit.log` `EXIT:101`, 7 `E0425 cannot find function menu_device_kind` errors (the test's calls); `fmt.log` `EXIT:0`; the e2e job skipped by the `needs: ladder` gate |
| **GREEN** 50947923722 | `0eb898c` | ladder `EXIT:0`: fmt `EXIT:0`, clippy `EXIT:0` (0 warnings), unit **140 passed**, 0 failed; package x2 `BUILD_CMP=identical`; `CHECK_EXIT=0`, `FITS_EXIT=0` (`7ec3f5b made for`); default e2e **PASS + EXIT:0**; inverted generic `SELFTEST=1` **FAIL + EXIT:1** (`SELFTEST inverted-networkscap-first … (selftest, must fail)`); `SHOT_GATE=PASS frames=23` |
| **FAMILY** 50962598634 | `0eb898c` | default e2e **PASS + EXIT:0**; inverted `SELFTEST=menu-every-device` **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-menu-every-device: the controller opened its device menu, as it should (selftest: must fail)`; ladder success, package the same sha `97c53f9f…eb6`; `SHOT_GATE=PASS frames=23` |

Route: the red and green runs are the push-triggered runs of `prepare` on GitHub-hosted
`ubuntu-24.04` (`ROUTE_DECISION backend=github kind=full` at the probe, GH hosted 12 active
jobs < 20). GitHub's queue backlog refused any *new* dispatch
(`ROUTE_ADMISSION allowed=no reason=queue-backlog`, later `circuit-open: queue-stalled`);
after the circuit cooldown, the owner's availability-first routing (ruling 2026-12-22) picked
Sengi for the family run: `ROUTE_DECISION backend=sengi kind=full
runner_label=sengi-basic-4-ubuntu-2404`, `ROUTE_ADMISSION backend=sengi allowed=yes
reason=ready (active 7/8 queued 3/4 …)`.

### In-game proof (run 50947923722, default leg, verbatim)

```
== ME: every device type and the controller open the device menu; stone opens none ==
  block(0,100,-7) = fluxnetworks:flux_plug
  plug: screen container, 37 slots (interact exit 0)
  block(2,100,-7) = fluxnetworks:flux_point
  point: screen container, 37 slots (interact exit 0)
  block(4,100,-7) = fluxnetworks:flux_controller
  controller: screen container, 37 slots (interact exit 0)
  block(6,100,-7) = fluxnetworks:basic_flux_storage
  basic: screen container, 37 slots (interact exit 0)
  block(8,100,-7) = fluxnetworks:gargantuan_flux_storage
  gargantuan: screen container, 37 slots (interact exit 0)
  block(10,100,-7) = minecraft:stone
  stone: screen playing, 0 slots (interact exit 0)
MENU-EVERY-DEVICE: the plug, the point, the controller, a basic and a gargantuan storage each opened a 37-slot container menu, while a plain stone block opened none
```

The inverted leg, verbatim tail (run 50962598634):

```
  SELFTEST(menu-every-device): expecting the controller to have opened no menu (this must fail)
FAIL: SELFTEST inverted-menu-every-device: the controller opened its device menu, as it should (selftest: must fail)
EXIT:1
```

### Coverage

| Family | State | Where |
|---|---|---|
| the device menu opens on a plug | **tested** | ME: `screen container`, 37 slots |
| the device menu opens on a point | **tested** | ME: `screen container`, 37 slots |
| the device menu opens on the controller | **tested** | ME: `screen container`, 37 slots (the frame) |
| the device menu opens on a basic storage | **tested** | ME: `screen container`, 37 slots |
| the device menu opens on a gargantuan storage | **tested** | ME: `screen container`, 37 slots |
| a non-device block opens no menu (differential) | **tested** | ME: stone -> `screen playing` |
| which ids answer the menu | **unit-tested** | `every_device_type_answers_the_device_menu` (140 tests) |
| the named inversion is fail-capable | **tested** | family run 50962598634 `SELFTEST=menu-every-device`: FAIL + `EXIT:1` with the marker |
| the GUI's tabs/buttons (wireless toggles, member/security pages, statistics) | **not ported** | client screens; the command surface stands in |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **No per-type product difference was found.** The menu Part and the block container are
   attached to every device type and the controller already; this slice makes that
   attachment an explicit unit-tested rule and proves each type in game. The only product
   change is the classification moving from the glue to `runtime.rs`.
2. **The controller's cell drawing is not a pixel claim.** The frame shows the open Flux
   Controller panel with its one cell and the Inventory grid; the cell's drawn stack is not
   reliable client-side at this pin (slice 50 deviation 3), so the 37-slot readback is the
   server's parsed answer.
3. Slice 51-52 deviations carry unchanged (the blocked player in the in-game proof is the
   host; a LAN guest's own menu open is not drivable at this pin).

### Artefact cleanup

Hosted only: no local build, export cache, `target/` tree or `Cargo.lock` was created by this
session. The mirrored screenshot PNGs of both runs were deleted after the verdict + hashes
were recorded; the delivered `.hmod` (0.2.37) and the evidence logs are kept. The gate-time
0.2.36 bytes are preserved at `/tmp/opencode/publish-snapshots/fluxnetworks-0.2.36.hmod` (and
in run 50927024630's hosted artifact); the registry reached 0.2.36 on `main` during the
slice, so no append remains.

### Changelog for 0.2.37

> The device menu is now an explicit rule for every device type: the open path classifies
> the clicked block as the plug, the point, the controller or one of the three storages, and
> nothing else. Proven in game: the plug, the point, the controller, a basic and a gargantuan
> storage each opened their 37-slot container menu, while a plain stone block opened none;
> the `SELFTEST=menu-every-device` inversion fails `EXIT:1` as required. Package 235804 B,
> sha256 97c53f9fb24a14598043dc15f73509cebe27e68ba69a60521a6c6aac4f528eb6, check and fits
> (7ec3f5b) exit 0, verify-sdk-package green, 140 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 46 frame(s) across runs 50947923722 (23) and 50962598634 (23, re-downloaded from the e2e-shots artifact and sha256-verified against its shots-manifest.txt), sha256 260006d7bd97c602ba033f4edaab4b436f7280c8115ad4051b137bb2d0568063 (menu-every-device, 50947923722), 233d8c7b169088843b0c79039b47b2341a5d10e738bfca6f48d3b906fbbca5d1 (menu-every-device, 50962598634), e9765943f89cefc3150d10220101301c2de183a8f90c29218b7f66f51e6fdc44 (menu-open-refused, 50962598634), 278373ee64f3c449987773be925dab8ee700ec56beff4040fbd4e385bbbc4843 (menu-open-access, 50962598634), ffff6b1adc6a9c30b6d5f9ddb01761ddede71c2f0abeb197f1c94bb7f888144a (menu-surface, 50962598634), 646102f2a19e38fb5c37282a185765a9eec4737f963492767754cfbf6f3b2444 (menu-surface), 0faccbd2718c9123ddd712f2d0d984ed7cf69aad091fe0d25c133cd18dac82ea (menu-open-refused), 8e7922b7a98dc76b31c994e271286eb0b84c278ea4f9ef717bed1c3f0882a50f (menu-open-access), 9d65a02d5964fc8d2abc4a780585ed729f82fe2c5725aae92a49f6998f2dcb9d (menu-access), verdict recorded (both menu-every-device frames show the open Flux Controller panel with its one cell and the Inventory grid, matching the parsed controller container read; menu-surface/menu-open-access show the Herculean Flux Storage panel; menu-open-refused shows the storage in world with NO panel and the exact access-denied line as the chat's last line; menu-access is the same panel with an empty drawn cell - the client cell drawing is unreliable at this pin, so no pixel claim about cell contents), PNGs deleted

CI: backend=sengi (ROUTE_DECISION backend=sengi kind=full runner_label=sengi-basic-4-ubuntu-2404); first tried github -> failed: ROUTE_ADMISSION refused for the family dispatch, queue-backlog then circuit-open queue-stalled (run 50945709917 queued 1808s); fallback sengi

Package: `fluxnetworks.hmod`, **235,804 B**, sha256
`97c53f9fb24a14598043dc15f73509cebe27e68ba69a60521a6c6aac4f528eb6`.

## Next slice

**The menu cell rides a device break**: the cell is held by the block entity and the device's drop carries the saved compound as `minecraft:block_entity_data` (proved for energy/config/owner), so a stack put in the menu cell should survive a break and a placement. Fits `machines` (the same menu and block entity, no new surface). In game: place a device, put 16 flux dust in its menu cell, survival-break it, place the drop back and reopen the menu - `ctl container` reads the same 16 - while an emptied cell reads empty; a `SELFTEST=menu-cell-carry` inversion flips the reopened read.

## Slice 54 - top-up re-gate at 7ec3f5b: the device-menu surface re-verified (evidence-only, still 0.2.37)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version unchanged: 0.2.37** (235,804 B, sha256
`97c53f9fb24a14598043dc15f73509cebe27e68ba69a60521a6c6aac4f528eb6`), re-measured at the gate
and at close. Class `content`, tier `machines`, licence MIT rank 0, unchanged.

This is a re-gate of the slice-53 dispatch (the device menu on every device type), not a new
family: the brief's pin-gated re-verification rule says the gate evidence with exact symbol
greps is the deliverable when no product byte changes. No source, content, manifest or harness
edit was made, so the delivered package, its version and the slice-53 coverage rows stand.

### Gate first (2026-12-22, before any check)

- `python3 var/autopilot/licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported -> dispatchable` (exit 0).
- `python3 var/autopilot/dispatch-gate.py fluxnetworks` -> `fluxnetworks: licence -> MIT: ok` and
  `fluxnetworks: registry -> OURS on main (status=ported): publish an Update, never an Add` (exit 0).
- `python3 ports/tools/precheck-mod.py fluxnetworks` -> already ported, port directory exists, already
  in the registry (continuation, not a new dispatch).
- Manifest/package re-measured: `version = "0.2.37"`, `fluxnetworks.hmod` **235,804 B**, sha256
  `97c53f9f…eb6`.
- Registry via `gh`: `mods/fluxnetworks.toml` on `main` heads **0.2.37** (`kind = "native-mod"`, owners
  `AdLf0208`); `gh pr list -R horizon-rust/horizon-mods --state open --search fluxnetworks` -> `[]`
  (no open `submit/fluxnetworks-*` PR). 0.2.38 would be the next version if a future slice changed
  product bytes; nothing is published or opened from this slice.

### Pin surface re-checked at 7ec3f5b

Evidence: `ports/_shared/evidence/fluxnetworks/regate-7ec3f5b/pin-surface.txt` (exact greps of
`ports/_shared/sdk/7ec3f5b/api-source/crates` and `surface.json`). Every SDK symbol the device menu
binds to is present at the campaign pin:

| Symbol | api-source hit (file:line) | `surface.json` |
|---|---|---|
| `MenuPart` (the Part trait) | `horizon-mod-vocab/generated/mod_api_generated.rs:11379` | 24 |
| `MenuSlotRulesEvent` | `horizon-mod-vocab/generated/mod_api_generated.rs:13070` | 18 |
| `MenuSlotPickupEvent` | `horizon-mod-vocab/generated/mod_api_generated.rs:18768` | 16 |
| `MenuSlotContext` | `horizon-mod-vocab/src/item/menu.rs:262` | 28 |
| `MenuContainer` | `horizon-mod-vocab/src/item/menu.rs:244` | 28 |
| `MenusRegistrar::menu_part` | `horizon-mod-vocab/src/parts/menus.rs:35` | 4 |
| `Registrar::block_container` | `horizon-mod-api/generated/wire_guest_generated.rs:2060` | 5 |
| `Player::open_menu` | `horizon-mod-api/generated/wire_guest_generated.rs:641`; `horizon-mod-vocab/src/host/menus.rs:20` | 21 |

No symbol is missing, so the re-gate closes as verified, not `blocked(<symbol>)`. The harness was
inspected before any edit, as the brief requires: `tools/e2e.sh` launches `--offscreen` (line 153),
defines `SHOT_DIR` and captures `ctl screenshot` frames (the ME frame at line 4776), so the
no-frames reason below is "no new in-game leg ran", not a missing capture call.

### Standing evidence adopted (no new hosted run)

`ports/_shared/evidence/fluxnetworks/regate-7ec3f5b/standing-runs.txt` (mechanically extracted
from the mirrored run directories); both runs built the delivered bytes:

| Run | Backend | Ladder | In-game | Counterfactual |
|---|---|---|---|---|
| 50947923722 | GitHub-hosted `ubuntu-24.04` | `JOBS ladder=success e2e=success`; 140 passed, 0 failed; package x2 identical; CHECK/FITS EXIT:0 | default e2e `PASS` + `EXIT:0`, `SHOT_GATE=PASS frames=23` | generic `SELFTEST=1` `FAIL` + `EXIT:1` |
| 50962598634 | Sengi `sengi-basic-4-ubuntu-2404` | `JOBS ladder=success e2e=success`; package the same sha | default e2e `PASS` + `EXIT:0`, `SHOT_GATE=PASS frames=23` | `SELFTEST=menu-every-device` `FAIL` + `EXIT:1` (`FAIL: SELFTEST inverted-menu-every-device: the controller opened its device menu, as it should`); ME leg: plug/point/controller/basic/gargantuan `screen container` 37 slots, stone `screen playing` |

No new hosted run was dispatched: the pin and the bytes are unchanged since those two runs, and
re-running identical bytes would only re-spend the same verdict (slice 23 precedent). The
delivered `.hmod` is the run-mirrored artifact (`PACKAGE_DEPLOYED … size=235804
sha256=97c53f9f…`), so the surface re-check and the standing in-game proof describe the same
package.

### Coverage (device-menu rows, re-gated)

| Family | State | Where |
|---|---|---|
| which ids answer the device menu | **unit-tested** | `every_device_type_answers_the_device_menu` (140 tests, standing run) |
| the menu opens on plug, point, controller, basic and gargantuan storage | **tested** | ME leg, run 50962598634: each `screen container`, 37 slots |
| a non-device block opens no menu (differential) | **tested** | ME leg: stone -> `screen playing`, 0 slots |
| the named inversion is fail-capable | **tested** | `SELFTEST=menu-every-device`: `FAIL` + `EXIT:1` with the marker |
| the SDK surface the menu binds to at 7ec3f5b | **re-verified** | pin-surface.txt: eight symbols present |
| the GUI's tabs/buttons (wireless toggles, member/security pages, statistics) | **not ported** | client screens; the command surface stands in |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **Evidence-only re-gate.** No product byte changed (package sha re-measured identical), so no
   bump, no rebuild and no publishing; the section and its gate evidence are the deliverable.
   `notes.md` is not packed, so the delivered bytes are unchanged by this record.
2. **No new run.** The two standing runs already prove the exact bytes at the exact pin; a fresh
   dispatch of identical bytes would duplicate evidence, not add it.

Skills: superpowers/using-superpowers, writing-plans, verification-before-completion; BeautifulRust/rust-best-practices

Visual: headless (evidence-only re-gate: no new in-game leg ran at 7ec3f5b; the slice-53 screenshot frames remain recorded in the standing evidence with their sha256 verdicts, PNGs already deleted), no frames, no visual claim

CI: backend=sengi (ROUTE_DECISION backend=sengi kind=full runner_label=sengi-basic-4-ubuntu-2404); first tried github -> failed: ROUTE_ADMISSION refused for the family dispatch, queue-backlog then circuit-open queue-stalled (run 50945709917 queued 1808s); fallback sengi (adopted standing record; no new dispatch in this re-gate)

Package: `fluxnetworks.hmod`, **235,804 B**, sha256
`97c53f9fb24a14598043dc15f73509cebe27e68ba69a60521a6c6aac4f528eb6`
(unchanged 0.2.37; re-gate, nothing to publish).

## Next slice

**The menu cell rides a device break**: the cell is held by the block entity and the device's drop carries the saved compound as `minecraft:block_entity_data` (proved for energy/config/owner), so a stack put in the menu cell should survive a break and a placement. Fits `machines` (the same menu and block entity, no new surface). In game: place a device, put 16 flux dust in its menu cell, survival-break it, place the drop back and reopen the menu - `ctl container` reads the same 16 - while an emptied cell reads empty; a `SELFTEST=menu-cell-carry` inversion flips the reopened read.

## Slice 55 - the menu cell rides a device break (0.2.38)

**Pin:** Horizon `7ec3f5b46c2cd06bff377e8080bffef3e7edff19` + horizon-mixins
`e59da9094f0c2fdda6c627fe9eff22dec6a906f0`, launcher 0.2.110, `package_format` 6,
`content_api` "0.2". **Version 0.2.38** (gate: registry `main` head **0.2.37**, no open
`submit/fluxnetworks-*` PR, so 0.2.38 was unused). Class `content`, tier `machines`,
licence MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> **The menu cell rides a device break**: the cell is held by the block entity and the device's
> drop carries the saved compound as `minecraft:block_entity_data` (proved for energy/config/owner),
> so a stack put in the menu cell should survive a break and a placement. Fits `machines` (the same
> menu and block entity, no new surface). In game: place a device, put 16 flux dust in its menu cell,
> survival-break it, place the drop back and reopen the menu - `ctl container` reads the same 16 -
> while an emptied cell reads empty; a `SELFTEST=menu-cell-carry` inversion flips the reopened read.

### Gate first (cites, before any edit)

- `licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported -> dispatchable` (exit 0);
  `dispatch-gate.py fluxnetworks` -> `fluxnetworks: licence -> MIT: ok` and
  `fluxnetworks: registry -> OURS on main (status=ported): publish an Update, never an Add`
  (exit 0); `precheck-mod.py fluxnetworks` exit 3 (already ported - continuation).
- Manifest at the gate: `version = "0.2.37"` at `7ec3f5b`, delivered package **235,804 B**,
  sha256 `97c53f9fb24a14598043dc15f73509cebe27e68ba69a60521a6c6aac4f528eb6`.
- Registry via `gh`: `mods/fluxnetworks.toml` on `main` heads **0.2.37**; `gh pr list --state open
  --search fluxnetworks` -> `[]`. No PR was opened or touched.
- Jar census: the 8.0.0 jar's `FluxMenu`/`TileFluxDevice` and its block container are the menu this
  slice carries; jar sha256 `29e511b2…d3a6` (FINDINGS.md).
- Upstream model (`SonarSonic/Flux-Networks` `1.21` @ `ea8b6e0`, analysis only): the menu's item
  cell is a slot of the device's block container, so the block entity saves it in `Items` exactly
  as it saves `energy`/`network_id`; `Containers.dropContents` scatters a broken block's container
  beside its item unless the block opts out.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `carried_cell_slots(saved, menu_slots)` - the menu's own saved slots, sorted, once each (the game reads a saved `Items` list into slots, a later entry for a slot winning) - 1 test (`a_menu_cell_rides_only_from_the_menus_own_slots`) |
| `src/lib.rs` | `saved_cell`/`with_cell`, the `block_drops` branch that copies the menu's saved `Items` into the same `minecraft:block_entity_data` payload the settings ride, and `block_container_keeps_contents` for the five devices and the controller (stops `dropContents` duplicating the cell beside the device item) - 1 glue test (`a_broken_device_carries_its_menu_cell`) |
| `tools/e2e.sh` | MC1 (16 flux dust in a storage's cell, survival break, place the drop, reopen: the same 16) and MC2 (an emptied cell comes back empty) after ME; the `SELFTEST=menu-cell-carry` inversion flips MC1's reopened read; `menu-cell-carry.png` frame |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.37 -> **0.2.38** |
| `README.md` | the menu bullet records that a stack in the cell survives breaking the device |

### TDD red then green (hosted)

| Run | Head | Result |
|---|---|---|
| formatting red **51023386657** | `09e5c21` | `fmt.log` `EXIT:1` (rustfmt diffs in the new `lib.rs` test code only); ladder failure, e2e skipped by the `needs: ladder` gate |
| **RED 51026704946** | `58b50f9` | `unit.log` `EXIT:101`: `E0425 cannot find function` for `carried_cell_slots`, `saved_cell` and `with_cell` (exactly the new tests' calls); e2e skipped by `needs: ladder` |
| **GREEN 51029161859** | `ade9e6e` | ladder `EXIT:0`: fmt `EXIT:0`, clippy `EXIT:0` (0 warnings), unit **142 passed**, 0 failed; package x2 `BUILD_CMP=identical`; `CHECK_EXIT=0`, `FITS_EXIT=0` (`7ec3f5b made for`); default e2e **PASS + EXIT:0**; generic `SELFTEST=1` **FAIL + EXIT:1** (`SELFTEST inverted-networkscap-first … (selftest, must fail)`); `SHOT_GATE=PASS frames=24` |
| **FAMILY 51039228148** | `ade9e6e` | default e2e **PASS + EXIT:0**; inverted `SELFTEST=menu-cell-carry` **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-menu-cell-carry: the reopened menu still read the carried 16 flux dust, as it should (selftest: must fail)`; ladder success, package the same sha `15213bbc…a84`; `SHOT_GATE=PASS frames=24` |

Route: the GREEN run is the push-triggered run on GitHub-hosted `ubuntu-24.04`
(`ROUTE_DECISION backend=github kind=full run=51029161859 runner_label=ubuntu-24.04`;
`ROUTE_RATIONALE=GH queued: no eligible provider (github at capacity (active 22/20); sengi at
capacity (active 11/8; queued 1); groundbox unavailable (quota-exhausted); circle unavailable
(token invalid/suspended); cloudflare ineligible (platform boundary)`, so GitHub's queue took it).
The FAMILY run was a direct `gh workflow run` dispatch (`test-pipeline menu-cell-carry
ubuntu-24.04`) on the same branch; `watch-status.txt` records `backend=github
runner=ubuntu-24.04`.

### In-game proof (run 51029161859, default leg, verbatim)

```
== MC1: a menu cell rides a survival break and placement ==
  block(14,100,-7) = fluxnetworks:herculean_flux_storage
  cell before the break: fluxnetworks:flux_dust x16
  cell after the break and place: fluxnetworks:flux_dust x16
== MC2: an emptied cell comes back empty ==
  cell before the second break: empty
  cell after the second break and place: empty
MENU-CELL-CARRY: the 16 flux dust in a device's menu cell survived a survival break and placement (the reopened menu read the same 16), and an emptied cell came back empty
```

The run ends `PASS: … a device menu's item cell rode a survival break and placement (the reopened
menu read the same 16 flux dust, and an emptied cell came back empty)` + `EXIT:0` (full line in
`e2e-human.log`). The family run repeats MC1/MC2 green at the same head
(`cell before the break: fluxnetworks:flux_dust x16` / `cell after the break and place:
fluxnetworks:flux_dust x16`).

The inverted leg, verbatim tail (run 51039228148):

```
  SELFTEST(menu-cell-carry): expecting the reopened cell to be empty (this must fail)
FAIL: SELFTEST inverted-menu-cell-carry: the reopened menu still read the carried 16 flux dust, as it should (selftest: must fail)
EXIT:1
```

### Coverage

| Family | State | Where |
|---|---|---|
| a menu cell survives a survival break and placement | **tested** | MC1: cell before/after both `fluxnetworks:flux_dust x16`; frame `menu-cell-carry.png` shows the reopened panel with the 16 dust |
| an emptied cell comes back empty | **tested** | MC2: empty before and after |
| only the menu's own saved slots ride | **unit-tested** | `a_menu_cell_rides_only_from_the_menus_own_slots` (sorted, once each, outside slots dropped) |
| the drop carries the cell in the settings' `block_entity_data` payload | **tested** | MC1 + glue test `a_broken_device_carries_its_menu_cell` |
| the named inversion is fail-capable | **tested** | family run 51039228148 `SELFTEST=menu-cell-carry`: FAIL + `EXIT:1` with the marker |
| the controller's menu cell | shares the same `block_drops` path and one-cell container (unit/glue); not separately broken in game (MC drives a herculean storage) | - |
| the GUI's tabs/buttons (wireless toggles, member/security pages, statistics) | **not ported** | client screens; the command surface stands in |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **The cell rides the documented `block_entity_data` route.** The same payload carries the settings
   (slice 4/5) and now the menu's saved stacks; `block_container_keeps_contents` is what stops the
   engine's `dropContents` from scattering a second copy beside the device item.
2. **The saved-slot read follows the game's own `Items` loader**: a missing `Slot` reads as 0 and a
   later entry for a slot wins; the pure rule then keeps only the menu's slots.
3. **No pixel claim on the drawn cell stack.** The frame corroborates the open panel and the 16 dust it draws; the client cell drawing is unreliable at this pin (slice 50 deviation 3), so the 37-slot readback is the server's parsed answer.
4. The controller's cell shares the path but was not separately broken in game.

### Artefact cleanup

Hosted only: no local build, export cache, `target/` tree or `Cargo.lock` was created by this
record. The mirrored screenshot PNGs of both runs (48) were deleted after their verdicts + sha256
hashes were recorded in `../_shared/evidence/fluxnetworks/shots-<run>/verdict.txt`; the delivered
`.hmod` (0.2.38) and the mirrored logs are kept. The 0.2.37 record and changelog
(`var/autopilot/changelog-fluxnetworks-0.2.37.txt`, the Cloudflare release-validation dir) are
untouched.

### Changelog for 0.2.38

> A device menu's item cell now survives a survival break and placement: the block's saved menu
> items ride the same block-entity-data payload as its settings on the drop, the engine no longer
> scatters the cell beside the device item, and a placed successor reopens with the same stack;
> an emptied cell comes back empty. The `SELFTEST=menu-cell-carry` inversion fails `EXIT:1` as
> required. Package 238124 B, sha256
> 15213bbcf1509a687cc54a9e6700d6c3302210ee19df5c48089c347b9ed45a84, check and fits (7ec3f5b)
> exit 0, verify-sdk-package green, 142 tests.

Skills: superpowers/using-superpowers, verification-before-completion; BeautifulRust/none (finish-record slice: the Rust change was implemented and hosted-verified before this record; this session changed no product code)

Visual: screenshots read-open 48 frame(s) across runs 51029161859 (24) and 51039228148 (24, mirrored from the e2e-shots artifact and sha256-verified against its shots-manifest.txt), sha256 a2f3fe172d9adef330dfc7b9c8c89f01822b9f72c0e53e3b41f9253630642e23 (menu-cell-carry, 51029161859), e3144e168efbbdc086875c921ea62cdda4655501ff32c25da9bd6665388616b8 (menu-cell-carry, 51039228148), 6358e83332203dedbb744ee7f482dc332e9e52bc5d6cd3edddd63bbb663709c0 (menu-every-device, 51029161859), a6de4c02425768ff26e9eb6dda1846e692f71288c5850b7329cc17fb39c8e4f3 (menu-every-device, 51039228148), verdict recorded (both menu-cell-carry frames show the Herculean Flux Storage panel open with Flux Dust x16 in the cell after the break and place, matching the parsed MC1 read; menu-every-device shows the open Flux Controller panel; menu-open-refused shows no panel and the exact access-denied line; the drawn cell stack is not reliable client-side at this pin, so no pixel claim about contents beyond what the frames show; per-frame verdicts in ../_shared/evidence/fluxnetworks/shots-<run>/verdict.txt), PNGs deleted

CI: backend=github (ROUTE_DECISION backend=github kind=full run=51029161859 runner_label=ubuntu-24.04; family run 51039228148 dispatched on the same branch, watch-status backend=github runner=ubuntu-24.04); single backend: no other backend tried

Package: `fluxnetworks.hmod`, **238,124 B**, sha256
`15213bbcf1509a687cc54a9e6700d6c3302210ee19df5c48089c347b9ed45a84`.

## Next slice

**The device's comparator signal**: the readout already prints upstream's `EnergyType.FE.getStorage`
strength (`comparator_strength`), but no device block answers a comparator - `has_analog_output` /
`analog_output` are stamped at this pin and unused here, so a comparator beside a full storage reads
0. Fits `machines` (the same block entity and buffer, no new surface). In game: place a basic
storage beside a comparator feeding a redstone lamp, `/fluxnetworks energy` 0 / 1000000 / 2000000 and
assert the parsed lamp/redstone signal 0 / 8 / 15 (the readout's comparator column equal), a vanilla
chest differential, and a `SELFTEST=comparator` inversion flips the half-full read.

## Slice 56 — the device's comparator signal (0.2.40)

**Pin:** Horizon `ee172b7b26ebc080a62d0914363e5e3c4de68c84` + horizon-mixins
`4b21053b491513f3991272cca1898e39889de06c`, launcher 0.2.123, game **26.4.1**,
`package_format` 6, `content_api` "0.2". **Version 0.2.40** (gate: registry `main`
head **0.2.38**; no open `submit/fluxnetworks-*` PR; 0.2.39 was the prior in-flight
slice at c666da0, so the re-cut moved 0.2.39 -> 0.2.40). Class `content`, tier
`machines`, licence MIT rank 0. No publishing in this slice.

The scoped goal, verbatim from the previous tail `## Next slice`:

> **The device's comparator signal**: the readout already prints upstream's `EnergyType.FE.getStorage`
> strength (`comparator_strength`), but no device block answers a comparator - `has_analog_output` /
> `analog_output` are stamped at this pin and unused here, so a comparator beside a full storage reads
> 0. Fits `machines` (the same block entity and buffer, no new surface). In game: place a basic
> storage beside a comparator feeding a redstone lamp, `/fluxnetworks energy` 0 / 1000000 / 2000000 and
> assert the parsed lamp/redstone signal 0 / 8 / 15 (the readout's comparator column equal), a vanilla
> chest differential, and a `SELFTEST=comparator` inversion flips the half-full read.

### Gate first (cites, before any edit)

- `python3 var/autopilot/licence-gate.py fluxnetworks` -> `fluxnetworks: MIT  status=ported -> dispatchable` (exit 0);
  `python3 var/autopilot/dispatch-gate.py fluxnetworks` -> `fluxnetworks: licence -> MIT: ok` and
  `fluxnetworks: registry -> OURS on main (status=ported): publish an Update, never an Add` (exit 0);
  `python3 ports/tools/precheck-mod.py fluxnetworks` exit 3 (already ported - continuation).
- Manifest at the gate: `version = "0.2.39"` at `c666da0`; re-cut with
  `ports/tools/repin-port.sh fluxnetworks --bump patch --apply` to **0.2.40**, game 26.4.1,
  horizon `ee172b7…`, mixins `4b21053b…`, `.horizon/sdk` staged from `ports/_shared/sdk/ee172b7/`.
- Registry via `gh`: `mods/fluxnetworks.toml` on `main` heads **0.2.38**; `gh pr list -R
  horizon-rust/horizon-mods --state open --search fluxnetworks` -> `[]`. No PR was opened or touched.
- SDK surface at `ee172b7`: `has_analog_output` / `analog_output` are stamped hooks
  (`horizon-mod-vocab/src/hooks/{has_analog_output,analog_output}.rs`; `BlockPart` methods at
  `generated/mod_api_generated.rs:11898-11919`; `surface.json` `/hooks[10]`, `/hooks[349]`).
- Upstream model (`SonarSonic/Flux-Networks` `1.21` @ `ea8b6e0`, analysis only): the devices are
  `TileFluxDevice` energy buffers; `EnergyType.FE.getStorage` is the 0..15 comparator strength the
  readout already prints. This slice exposes that strength through `has_analog_output`/`analog_output`.

### What changed

| File | Change |
|---|---|
| `src/runtime.rs` | `comparator_strength` (already the readout's column), `comparator_announce(previous, strength)` - announce only a changed strength - tests `the_comparator_strength_follows_the_fill`, `a_comparator_is_announced_only_when_its_strength_changes` |
| `src/lib.rs` | `COMPARATOR` table + `remember_comparator`/`comparator_signal`/`prune_comparators`, `reconcile_comparators` at the end of `level_tick_post` (announces a changed member strength with `level.update_neighbors(..., NeighbourUpdate::OutputSignal)`), `DevicePart::has_analog_output`/`analog_output` for the five devices, `ControllerPart::has_analog_output`/`analog_output` for the controller, `world_lifecycle` prunes the table; glue test `a_comparator_announces_only_a_changed_device_strength`. 26.4.1 API migration: `Screen.slots` `Option<[f32; 2]>` (no `ScreenSlot`), `facing` removed from `ModEnergyBuffer`/`ModContainer`, `block_entity_capability_offer` (the offer-style registrar), `neighbor_changed` takes `LevelTicksHost` |
| `tools/e2e.sh` | CTL/RES pin to `ee172b7` / `26.4.1`; **CMP1** (basic storage at 24,100,-10, comparator at 25,100,-10 facing west, wire at 26,100,-10, lamp at 27,100,-10: 0 / 1000000 / 2000000 FE -> wire 0 / 8 / 15, lamp off/on/on, readout comparator equal) and **CMP2** (vanilla chest differential: empty 0, one diamond 1), the `SELFTEST=comparator` inversion flips the half-full read; `comparator.png` frame; `wireless_set` bounded reply poll for IB1/IB2 (a fixed 10-tick wait raced after a config reload) |
| `horizon-mod.toml`, `Cargo.toml` | 0.2.39 -> **0.2.40**; manifest description names the comparator signal |
| `README.md` | comparator bullet |

### TDD red then green (hosted)

| Run | Head | Result |
|---|---|---|
| earlier red (c666da0) 51436665274 | `ec842a5` | `unit.log` `EXIT:101`: `E0425 cannot find function comparator_announce / remember_comparator / ...` (the new tests' calls); e2e skipped by `needs: ladder` |
| earlier clippy red 51446681778 | `130c241` | unit 144 passed, clippy `type_complexity` `EXIT:101`; e2e skipped |
| earlier e2e reds 51450252557 / 51610209879 / 51617554101 | `9001719` / `9c224fd` / `c5018b6` | ladder green; e2e failed at the stale waterlog-break expectation (c666da0/ee172b7) and the IB1 fixed-wait chat race |
| **RED (ee172b7 API)** 51606815505 | `e98b46e` | `unit.log` `EXIT:101`: 8 errors - `E0432 ScreenSlot`, `E0053 neighbor_changed` host, `E0560 facing` on `ModEnergyBuffer` x2 / `ModContainer`, `E0593 block_entity_capability` closure arity x3 |
| **RED (rustfmt)** 51609642055 | `2803d30` | `fmt.log` `EXIT:1` (import wrap in `src/lib.rs`), ladder failure, e2e skipped |
| **GREEN** 51622456751 | `770c91c` | ladder `EXIT:0`: fmt `EXIT:0`, clippy `EXIT:0` (0 warnings), unit **144 passed**, 0 failed; package x2 `BUILD_CMP=identical` (241,591 B, sha256 `051965…`); `CHECK_EXIT=0`, `FITS_EXIT=0` (`ee172b7 made for`); default e2e **PASS + EXIT:0**; generic `SELFTEST=1` **FAIL + EXIT:1** (`FAIL: SELFTEST inverted-networkscap-first: the first join read network 901 under maximumPerPlayer=1, as it should (selftest, must fail)`); `SHOT_GATE=PASS frames=25` |
| **FAMILY** 51627760935 | `770c91c` | ladder success; default e2e **PASS + EXIT:0**; inverted `SELFTEST=comparator` **FAIL + EXIT:1** at `FAIL: SELFTEST inverted-comparator: the half-full storage read 8, as it should (selftest: must fail)`; package the same sha `051965…`; `SHOT_GATE=PASS frames=25` |

Route: GitHub-hosted `ubuntu-24.04` (`ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04`).
A first Sengi dispatch (`51603285689`) stalled in queue (`queued-stalled`, 904s) and was cancelled; every
run above was a direct `workflow_dispatch` on `test/github-actions-fluxnetworks`.

### In-game proof (run 51622456751, default leg, verbatim)

```
== CMP1: a storage's comparator signal follows its buffer ==
  energy 0: wire power 0, lamp lit false, readout comparator 0
  energy 1000000: wire power 8, lamp lit true, readout comparator 8
  energy 2000000: wire power 15, lamp lit true, readout comparator 15
== CMP2: the same rig reads a vanilla chest (the differential) ==
  chest differential: empty 0, one diamond 1
COMPARATOR: a basic storage's comparator read 0/8/15 on the wire at 0/1000000/2000000 FE with the readout's comparator column equal at every step (lamp off/on/on), and the same rig read a vanilla chest 0 empty and 1 with one diamond
```

The run ends `PASS: … a device's comparator signal followed its buffer (wire 0/8/15 at
0/1000000/2000000 FE, the readout's comparator column equal at every step, and a vanilla chest
differential read 0 empty and 1 with one diamond)` + `EXIT:0` (full line in `e2e-human.log`).

The inverted leg, verbatim tail (run 51627760935):

```
  SELFTEST(comparator): expecting the half-full storage to read 0 (this must fail)
FAIL: SELFTEST inverted-comparator: the half-full storage read 8, as it should (selftest: must fail)
EXIT:1
```

### Coverage

| Family | State | Where |
|---|---|---|
| a device answers a comparator with its buffer strength | **tested** | CMP1: wire 0 / 8 / 15 at 0 / 1000000 / 2000000 FE, lamp off/on/on, readout comparator equal at every step; frame `comparator.png` |
| the strength is `EnergyType.FE.getStorage` | **unit-tested** | `the_comparator_strength_follows_the_fill`, `a_comparator_is_announced_only_when_its_strength_changes` (144 tests) |
| a changed strength is announced, an unchanged one is not | **unit-tested** + in-game | glue test `a_comparator_announces_only_a_changed_device_strength`; CMP1 reads update after `/fluxnetworks energy` |
| a vanilla chest reads 0 empty / 1 with one diamond (differential) | **tested** | CMP2 |
| the named inversion is fail-capable | **tested** | family run 51627760935 `SELFTEST=comparator`: FAIL + `EXIT:1` with the marker |
| the controller's demand buffer answers a comparator | unit/glue (same table/path) | not separately wired in game |
| breaking a waterlogged plug leaves water | **pin-defect recorded** | measured `minecraft:lava` (see Deviations 1) |
| the GUI's tabs/buttons (wireless toggles, member/security pages, statistics) | **not ported** | client screens; the command surface stands in |
| curios slots | `blocked(no-curio-surface)` | unchanged row |

### Deviations

1. **Pin defect at ee172b7 (engine, not port data): breaking a waterlogged connector leaves
   lava.** `horizon-client/src/mod_content/block_rules.rs:166-170` `water_fluid_ordinal()` returns the
   `FluidKind::ALL` index 2 (`Water`), but 26.4's fluid registry id is 1 (`Empty` 0, `Water` 1,
   `Lava` 2; `horizon-world/src/fluid.rs:169-198`), and `horizon-world/src/level/data.rs:744-746`
   `exported_fluid` maps id 2 to `Lava`. The port data correctly declares `waterlogged` and the wet
   placement still reads `waterlogged=true`; the e2e asserts the measured `minecraft:lava` and cites
   the defect. Worth an upstream report; not a port defect.
2. **26.4.1 SDK migration is part of this slice.** The re-cut from c666da0 to ee172b7 broke 8 compile
   errors (the `ScreenSlot` removal, `facing` removals, `neighbor_changed` host, capability closure
   arity); the minimal fixes are in `src/lib.rs` and the ladder is green at ee172b7. The `c666da0`
   `waterlog` break expectation was stale for the new engine.
3. **IB1/IB2 wireless reply poll.** At 26.4.1 the chat reply to `/fluxnetworks wireless` after a
   mid-run config reload can arrive later than the old fixed 10-tick wait; `wireless_set` now polls
   the exact reply (bounded 3x10 waits). No product change.
4. **No pixel claim beyond the frames.** `comparator.png` shows the storage and the comparator 8/15
   chat readouts; the wire/lamp are off-camera, so the parsed wire/lamp reads remain the evidence.
5. The controller's comparator answer shares the same table/path and is unit-tested, not separately
   wired in game.

### Artefact cleanup

Hosted only: no local build, export cache, `target/` tree or `Cargo.lock` was created by this
record. The green run's 25 PNGs and the family run's 25 PNGs were read-open/verified and deleted
after their verdicts + sha256 manifests (`shots-51622456751/verdict.txt`, `shots-51627760935/verdict.txt`);
the delivered `.hmod` (0.2.40) and the mirrored logs are kept.

### Changelog for 0.2.40

> Flux devices now answer a comparator beside them with their buffer's fill strength (0 to 15,
> the same value the `/fluxnetworks info` comparator column prints), announced only when the
> strength changes. Proven in game: a basic storage read wire power 0 / 8 / 15 at 0 / 1,000,000 /
> 2,000,000 FE with the lamp off/on/on and the readout comparator equal at every step, while the
> same rig read a vanilla chest 0 empty and 1 with one diamond; the `SELFTEST=comparator` inversion
> fails `EXIT:1` as required. Re-cut to Horizon ee172b7 / mixins 4b21053b / game 26.4.1 (SDK API
> migration: `Screen.slots` without `ScreenSlot`, no `facing` on energy/container declarations,
> `block_entity_capability_offer`, `neighbor_changed` on `LevelTicksHost`). Package 241,591 B,
> sha256 05196517312bb0576fb80c76d75542835b2cf8ee8c664be6626578066411f99c, check and fits (ee172b7)
> exit 0, verify-sdk-package green, 144 tests.

Skills: superpowers/using-superpowers, writing-plans, test-driven-development, systematic-debugging, verification-before-completion; BeautifulRust/rust-best-practices

Visual: screenshots read-open 25 frame(s) for green run 51622456751 (comparator, the six menu frames, thirteen arm frames, breakkeep-empty/restored, device-owner/join/carry), sha256 385cf01f311a82163d75251b3f76d6a8ad8f1b98c6d20e0a60d5e15d3bbc54ae (comparator), 1c78870cb10b5b89b5ce2e41585be02c7c478cfe2e8d788a55d733f1ad08b812 (menu-cell-carry), 8c745926dfa88df5caaf3a5e7ffaff6e23fd93de6203784f34e24c1f2188a958 (menu-every-device), 03db0263bec1165dfeaa8f4da3965d2ac64e300f4007bddf79ee2e1a8f5d556f (menu-surface), 1310d7d5164744dcf44f7179d9c052cd17f6f8bce4a9f07bdd6cb0428115ec11 (menu-open-access), 70609c90fc612d445351ec679ff8a0061b38427f7ed70d7c67690fa89acd97d6 (menu-access), dfe1be73aa72e685821d10f9d9fecf6f14dbffce1bfe3da9755c852290468382 (menu-open-refused), 2fa87b9a721272d3232b316307d2502c7523e4be1a4065bd498e80e2cb566a82 (breakkeep-restored), 4248719ec743547f8ef12fe36861e167c22bb45608f3ebaa7ddd5704c2383947 (breakkeep-empty), the thirteen arm and three device-owner hashes in shots-51622456751/shots-manifest.txt, verdict recorded (comparator shows the storage at 24,100,-10 with chat comparator 8/15 matching CMP1; menu-cell-carry shows the Herculean panel with the 16 flux dust cell; menu panels open, refused shows no panel with access-denied; arm frames show the connector extension in true vs false), PNGs deleted; the family run 51627760935's identical 25 frames deleted with their verdict

CI: backend=github (ROUTE_DECISION backend=github kind=full runner_label=ubuntu-24.04); first tried circle -> failed: queue-stalled run 51603285689 queued 904s (cancelled) and fell back to github

Package: `fluxnetworks.hmod`, **241,591 B**, sha256
`05196517312bb0576fb80c76d75542835b2cf8ee8c664be6626578066411f99c`.

## Next slice

**The device's comparator signal on the other devices**: CMP1 drives a basic storage; the plug,
point, controller and the herculean/gargantuan storages share the same `analog_output` table/path,
so a comparator beside each should read its buffer strength too. Fits `machines` (the same block
entity and buffer, no new surface). In game: place a comparator + redstone wire + lamp beside a
joined plug, a point, the controller and the herculean storage, `/fluxnetworks energy` a known
half-fill and assert the parsed wire power equals the readout's comparator column for each (0 at
empty, 15 at full), a stone differential reads 0, and a `SELFTEST=comparator-devices` inversion
flips the plug's half-full read.
