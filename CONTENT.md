# Carried content

> **SDK layout (2026-11-18):** these files live at the port root as
> `assets/fluxnetworks/` and `data/` and are **inside the one `.hmod`** with the
> code (`src/lib.rs`, `src/runtime.rs`). The retired `.hnmod` tree is in
> `../_shared/evidence/fluxnetworks/retired-hnmod-0.1.0/`.

Everything here comes out of the ATM10 jar `FluxNetworks-1.21.1-8.0.0.jar`
(MIT; sha256 `29e511b2d76f85bd247aa213a92bb059ecc037fcc3fed82baffcff97b638d3a6`,
kept at `../_shared/licence-cache/`). The carry pipeline is `tools/carry_content.py`
(the default writes; `--check` re-reads the jar and diffs):

```sh
python3 tools/carry_content.py --check   # prove every carried file
```

The seven carried block loot tables are the one documented difference from a raw
carry: the 1.21.1 condition wrapper is upgraded to 26.3's typed shape
(`{"condition": {"type": "minecraft:survives_explosion"}}`), without which the
server refuses the world (notes.md, "Carried-data defect the first run exposed").
The conversion now lives in the generator itself, so regenerating cannot revert
it. The two custom recipe types now carry through as 8 recipe files (notes.md,
Slice 3).

The connector shape tables are generated too: for the plug and the point, all
64 combinations of the six connection booleans, each the centre box plus the
cable and plate boxes of every connected side (`connector_shape_table` in the
same tool), emitted as both `shapes` and `collision_shapes`. North is -z and
south +z, as the carried multipart blockstate renders them (a north/south swap
here was found in game by the stone-rest probe and fixed, notes.md Slice 29).

## What is carried

126 files: 90 under `assets/`, 36 under `data/`.

| kind | files |
|---|---|
| blockstates | 7 (`flux_plug`, `flux_point`, `flux_controller`, `flux_block`, the three storages) — multipart; the six connection booleans map `flux_connection` |
| block models | 8 (each block plus `flux_connection`) |
| item models / 26.3 item definitions | 11 / 11 |
| textures | 44 (30 block, 6 item, 8 gui) |
| lang | 9 (`en_us` plus eight translations) |
| recipes | 15 (7 vanilla-shaped, 2 `flux_storage_recipe`, 6 `config_wipe_recipe`) |
| loot tables | 7 block tables (the 26.3 condition shape above) |
| block declarations (`data/fluxnetworks/horizon/block/`) | 7 (the vanilla template each block is built from, its states and shapes) |
| item declarations (`data/fluxnetworks/horizon/item/`) | 4 |
| tags | 3 (1 mod item tag, 2 vanilla block tags: `mineable/pickaxe`, `needs_iron_tool`) |

## Patches the carry applies (1.21.1 -> 26.3)

- **Loot tables**: the typed condition shape (above).
- **Recipes**: `{"item": "x"}` becomes 26.3's plain ingredient form; `#c:glass_panes`
  is narrowed to `minecraft:glass_pane` (the package's existing substitution).
- **Item models**: the 1.21.1 model stays and a 26.3 item definition is added
  beside it in `assets/fluxnetworks/items/`.
- **Block templates**: the engine builds each mod block from a vanilla template
  (`horizon/block/*.json`); the devices keep upstream's hardness 1.0 / blast
  resistance 1000.0 and declare `occludes: false` with the six booleans.
- **Tags**: the mineable/needs-iron tag values keep the `fluxnetworks:` namespace
  (a bare name resolves to `minecraft:` and the blocks dropped nothing; notes.md
  Slice 4).

Not carried: the two code-recipe families' Java serializers (the data files are
carried, the logic is in `src/lib.rs`), the configurator GUI screens, and any
asset that is not needed by a registered block or item.
