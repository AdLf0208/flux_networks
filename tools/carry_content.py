#!/usr/bin/env python3
"""Carry Flux Networks' assets and data from the pack jar into the package root.

The jar is the ATM10 one (`FluxNetworks-1.21.1-8.0.0.jar`, MIT), kept as
evidence in `ports/_shared/licence-cache/`. This script is the reproducible
pipeline `AGENT_MOD_STRUCTURE.md` asks for: it copies what a 26.3 package can
hold (`assets/` and `data/` at the package root, beside the native code), rewrites
what 1.21.1 spells differently, and parks what a content package cannot express
in the evidence folder with the reason.

Run it from anywhere:

    python3 ports/fluxnetworks/tools/carry_content.py [--check]

`--check` re-reads the jar and reports differences without writing.
"""

from __future__ import annotations

import argparse
import io
import json
import sys
import zipfile
from pathlib import Path

CAMPAIGN = Path(__file__).resolve().parents[3]
PORT = CAMPAIGN / "ports" / "fluxnetworks"
JAR = CAMPAIGN / "ports" / "_shared" / "licence-cache" / "FluxNetworks-1.21.1-8.0.0.jar"
PACKAGE = PORT
# What a content package cannot express (the two code recipe types) is evidence, not package
# content: it lives beside the retired bundle in the campaign's evidence folder.
OUTSIDE = CAMPAIGN / "ports" / "_shared" / "evidence" / "fluxnetworks" / "outside"
NS = "fluxnetworks"

# The blocks the jar registers, and the block entity each one gets in the port.
BLOCKS = [
    "flux_block",
    "flux_plug",
    "flux_point",
    "flux_controller",
    "basic_flux_storage",
    "herculean_flux_storage",
    "gargantuan_flux_storage",
]

# Upstream's four items (RegistryItems): flux_dust, flux_core and the two
# configurators. The block items come from `"item": true`.
ITEMS = {
    "flux_dust": {"template": "minecraft:redstone"},
    "flux_core": {"template": "minecraft:diamond"},
    "flux_configurator": {"template": "minecraft:clock", "rarity": "rare"},
    "admin_configurator": {"template": "minecraft:clock", "rarity": "epic"},
}

# `RegistryBlocks.register`: every block is metal, strength(1.0, 1000); every
# device (all but the Flux Block here) is `noOcclusion`.
COMMON = {
    "hardness": 1.0,
    "explosion_resistance": 1000.0,
    "sounds": "minecraft:iron_block",
    "requires_tool": True,
}

# `FluxShapes`: the connector collisions. The connection arms move with the
# block states, which a static shape cannot follow, so the slice declares the
# centre box alone and records the difference.
CENTRE_BOXES = {
    "flux_plug": [0.25, 0.25, 0.25, 0.75, 0.75, 0.75],
    "flux_point": [0.34375, 0.34375, 0.34375, 0.65625, 0.65625, 0.65625],
}

CONNECTOR_STATES = {
    "down": {"type": "boolean"},
    "up": {"type": "boolean"},
    "north": {"type": "boolean"},
    "south": {"type": "boolean"},
    "west": {"type": "boolean"},
    "east": {"type": "boolean"},
    # FluxConnectorBlock is a SimpleWaterloggedBlock (plug/point only);
    # storages and the controller are not, upstream-faithfully.
    "waterlogged": {"type": "boolean"},
}

# `#c:glass_panes` is NeoForge's convention tag; vanilla 26.3 has no such tag,
# so the two recipes that use it are pointed at the vanilla item instead.
ITEM_SUBSTITUTIONS = {"#c:glass_panes": "minecraft:glass_pane"}


def read(jar: zipfile.ZipFile, name: str) -> bytes:
    return jar.read(name)


def json_of(jar: zipfile.ZipFile, name: str):
    return json.loads(read(jar, name))


def _rotated(box, side):
    """The DOWN base box turned onto `side` (0 down, 1 up, 2 north, 3 south, 4 west, 5 east).

    North is -z and south +z (vanilla's Direction), matching the carried
    multipart blockstate and the neighbour that sets the boolean.
    """
    x0, y0, z0, x1, y1, z1 = box
    return [
        [x0, y0, z0, x1, y1, z1],
        [x0, 1 - y1, 1 - z1, x1, 1 - y0, 1 - z0],
        [x0, 1 - z1, y0, x1, 1 - z0, y1],
        [x0, z0, 1 - y1, x1, z1, 1 - y0],
        [y0, 1 - z1, 1 - x1, y1, 1 - z0, 1 - x0],
        [1 - y1, 1 - z1, z0, 1 - y0, 1 - z0, z1],
    ][side]


def connector_shape_table(centre):
    # FluxShapes: per connected side, cable + plate boxes rotated from the
    # DOWN base. Keyed by the six connection booleans in 3D-value order.
    cable, plate = [7 / 16, 1 / 16, 7 / 16, 9 / 16, 6 / 16, 9 / 16], [
        5 / 16,
        0,
        5 / 16,
        11 / 16,
        1 / 16,
        11 / 16,
    ]
    sides = ["down", "up", "north", "south", "west", "east"]
    values = {}
    for mask in range(64):
        on = [bool(mask >> i & 1) for i in range(6)]
        boxes = [centre]
        for i, connected in enumerate(on):
            if connected:
                boxes += [_rotated(cable, i), _rotated(plate, i)]
        values[",".join("true" if s else "false" for s in on)] = boxes
    return {"properties": sides, "values": values, "default": [centre]}


def block_declaration(name: str) -> dict:
    decl: dict = {"template": "minecraft:iron_block", "properties": dict(COMMON)}
    if name != "flux_block":
        decl["properties"]["occludes"] = False
    if name in CENTRE_BOXES:
        decl["state_properties"] = dict(CONNECTOR_STATES)
        decl["default_state"] = {"waterlogged": "false"}
        table = connector_shape_table(CENTRE_BOXES[name])
        decl["collision_shapes"] = table
        decl["shapes"] = table
    decl["item"] = True
    return decl


def item_definition(name: str) -> dict:
    return {"model": {"type": "minecraft:model", "model": f"{NS}:item/{name}"}}


def loot_table(name: str, carried: dict) -> dict:
    """The jar's loot table in 26.3's singular-condition shape.

    The jar's `copy_components` function copies `fluxnetworks:device_config`
    and `fluxnetworks:stored_energy`, two components this port does not
    register; it is dropped, so a broken device loses its energy and settings.
    """
    out = {"type": "minecraft:block", "pools": []}
    for pool in carried.get("pools", []):
        conditions = pool.get("conditions", [])
        single = conditions[0] if len(conditions) == 1 else None
        entry = dict(pool["entries"][0])
        entry.pop("functions", None)  # copy_components: see the docstring
        new_pool: dict = {"rolls": 1, "entries": [entry]}
        if single is not None:
            # 1.21.1 wrote a predicate {"condition": "minecraft:..."}; 26.3 wants
            # the typed {"type": "minecraft:..."}. Converted here, at the root:
            # regenerating must not revert the 0.2.1 review fix (a world with
            # the old wrapper refuses to load).
            condition = single
            if isinstance(condition.get("condition"), str):
                condition = {"type": condition["condition"]}
            new_pool["condition"] = condition
        out["pools"].append(new_pool)
    return out


def recipe(recipe: dict) -> dict | None:
    """A 1.21.1 recipe in 26.3's shape, or None when it is a custom type.

    Slice 3 ports the two custom types as crafting serializers, so they carry
    like the vanilla ones (their `type` is kept: it names the serializer).
    """
    kind = recipe.get("type", "")
    custom = {f"{NS}:flux_storage_recipe", f"{NS}:config_wipe_recipe"}
    if kind.startswith(f"{NS}:") and kind not in custom:
        return None
    out = json.loads(json.dumps(recipe))
    for key, value in list(out.get("key", {}).items()):
        if isinstance(value, dict) and "item" in value:
            out["key"][key] = value["item"]
        elif isinstance(value, dict) and "tag" in value:
            out["key"][key] = "#" + value["tag"]
    for key, value in list(out.get("key", {}).items()):
        if value in ITEM_SUBSTITUTIONS:
            out["key"][key] = ITEM_SUBSTITUTIONS[value]
    for index, ingredient in enumerate(out.get("ingredients", [])):
        if isinstance(ingredient, dict) and "item" in ingredient:
            out["ingredients"][index] = ingredient["item"]
        elif isinstance(ingredient, dict) and "tag" in ingredient:
            out["ingredients"][index] = "#" + ingredient["tag"]
        if out["ingredients"][index] in ITEM_SUBSTITUTIONS:
            out["ingredients"][index] = ITEM_SUBSTITUTIONS[out["ingredients"][index]]
    out.pop("group", None)
    return out


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()

    if not JAR.exists():
        print(f"missing jar: {JAR}", file=sys.stderr)
        return 1

    written: list[str] = []
    with zipfile.ZipFile(JAR) as jar:
        names = set(jar.namelist())

        def put(relative: str, data: bytes) -> None:
            target = (OUTSIDE / relative.removeprefix("outside/")) if relative.startswith("outside/") else PACKAGE / relative
            written.append(relative)
            if args.check:
                if not target.exists() or target.read_bytes() != data:
                    print(f"DIFF {relative}")
                return
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)

        def put_json(relative: str, value) -> None:
            put(relative, (json.dumps(value, indent=2, sort_keys=True) + "\n").encode())

        # --- assets, carried byte for byte -------------------------------
        for prefix in (
            f"assets/{NS}/blockstates/",
            f"assets/{NS}/models/block/",
            f"assets/{NS}/models/item/",
            f"assets/{NS}/textures/block/",
            f"assets/{NS}/textures/item/",
            f"assets/{NS}/textures/gui/",
            f"assets/{NS}/lang/",
        ):
            for name in sorted(names):
                if not name.startswith(prefix) or name.endswith("/"):
                    continue
                stem = name.rsplit("/", 1)[-1]
                if prefix.endswith("models/block/") and stem in (
                    "flux_plug_inventory.json",
                    "flux_point_inventory.json",
                ):
                    # NeoForge's `neoforge:composite` loader has no 26.3 form;
                    # the item is drawn as the plain block model instead.
                    continue
                if prefix.endswith("models/item/") and stem.split(".")[0] in BLOCKS:
                    continue  # rewritten below (builtin/entity, composite parents)
                put(name, read(jar, name))

        # --- 26.3 item models and definitions ----------------------------
        for name in BLOCKS:
            put_json(
                f"assets/{NS}/models/item/{name}.json",
                {"parent": f"{NS}:block/{name}"},
            )
        for name in list(BLOCKS) + list(ITEMS):
            put_json(f"assets/{NS}/items/{name}.json", item_definition(name))

        # --- block and item declarations ---------------------------------
        for name in BLOCKS:
            put_json(f"data/{NS}/horizon/block/{name}.json", block_declaration(name))
        for name, decl in ITEMS.items():
            put_json(f"data/{NS}/horizon/item/{name}.json", decl)

        # --- loot tables --------------------------------------------------
        for name in BLOCKS:
            source = f"data/{NS}/loot_table/blocks/{name}.json"
            put_json(
                f"data/{NS}/loot_table/blocks/{name}.json",
                loot_table(name, json_of(jar, source)),
            )

        # --- recipes ------------------------------------------------------
        for name in sorted(names):
            if not name.startswith(f"data/{NS}/recipe/") or not name.endswith(".json"):
                continue
            stem = name.rsplit("/", 1)[-1]
            converted = recipe(json_of(jar, name))
            if converted is None:
                put(f"outside/{stem}", read(jar, name))
                continue
            put_json(f"data/{NS}/recipe/{stem}", converted)

        # --- tags ---------------------------------------------------------
        put(
            f"data/{NS}/tags/item/storage.json",
            read(jar, f"data/{NS}/tags/item/storage.json"),
        )
        # Tag values in the minecraft namespace need the full id: a bare name
        # resolves to minecraft:<name>, which drops nothing (slice 4 measured:
        # requires_tool blocks with bare tag values dropped {} on a pickaxe break).
        tools = sorted(f"{NS}:{name}" for name in BLOCKS)
        put_json(
            "data/minecraft/tags/block/mineable/pickaxe.json", {"values": tools}
        )
        put_json(
            "data/minecraft/tags/block/needs_iron_tool.json", {"values": tools}
        )

    print(f"{len(written)} files")
    for relative in sorted(written):
        print(f"  {relative}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
