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
| tier transfer/capacity derivations (fresh/absent-limit devices, live capacity) | **unit-tested** | `tier_sizes_follow_the_seeded_energy`, `a_fresh_device_takes_the_seeded_energy_defaults` (88 tests); the EC rig runs the gargantuan tier at its defaults unseeded (128,000,000 FE source set exact), so a *seeded tier* value is not observed in game |
| controller starting limit follows `defaultLimit` | **unit-tested path** | `controller_config_from_energy` glue assertion; WC/WS/WP legs run at the 800000 default unchanged |
| declared block buffers (`block_energy` capacity/max_insert/max_extract) | `blocked(DefaultCapabilitiesRegistrar::block_energy)` | register-time frozen declaration (gate); keeps upstream defaults — a seeded runtime limit below the declaration is honoured by the runtime caps, a seeded value above it tops out at the declaration on capability moves |
| storage item buffers (`ITEM_ENERGY` registration), crafting payload clamp | `blocked(item-energy registration)` | the same frozen registration; held-stack inserts and the upgrade/wipe clamp keep tier defaults |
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
| network creation / owner records (`FluxNetworkData.createNetwork`) | `blocked(no network creation/owner surface at pin 11cd443)` | slice-13 row stands, not retried |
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

## Next slice

Re-gate network creation/owner records at pin 7ec3f5b. The slice-14 row
stands as `blocked(no network creation/owner surface at pin 11cd443)`
(`FluxNetworkData.createNetwork` semantics; the joined-count cap still adapts
to the join command instead of creation, slice 13/14 deviations), and slice 16
recut the package to 7ec3f5b without re-checking it. It fits the `machines`
tier if the surface exists: a persisted per-network owner/creation record in
the world save the cap can count creations against. First gate the 7ec3f5b
SDK surface (level/world SavedData-style attachment or a registrar for a
persisted network record) with citations; if none exists, close as
`blocked(no network creation/owner surface at pin 7ec3f5b)` with the grep
evidence and keep v0.2.17 bytes. In-game assertion if gated: creating a
second distinct network as the capped player is refused by the creation
record (exact reply, device unchanged, record parsed in the save) while a
super admin creates past it, SELFTEST inverting the created-count read.
