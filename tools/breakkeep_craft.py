#!/usr/bin/env python3
"""Craft one slice-4 component carrier in a real crafting table.

Called by `tools/e2e.sh` with the open game's control socket. The inventory
already holds the carried inputs (a stack a survival break dropped, components
attached); this driver places them into the grid, takes the declared result,
and asserts the result id/count and that the grid emptied. The `/data get`
readback of the result stack's components is the shell script's job
(`tools/parse_carry.py`), followed by placing it and reading `/fluxnetworks
info`.

    python3 tools/breakkeep_craft.py SOCK CTL TABLE_X TABLE_Y TABLE_Z wipe|upgrade [ITEM]

- `wipe`: one carried device in grid cell 100 -> the same item out with its
  configuration gone (default `fluxnetworks:herculean_flux_storage`; a
  `fluxnetworks:flux_plug` exercises the non-storage branch).
- `upgrade`: six carried basic storages + two glass panes (the jar pattern,
  read from the shipped recipe file) -> herculean out.
"""
import json
import subprocess
import sys
from pathlib import Path

GRID = [100, 101, 102, 103, 104, 105, 106, 107, 108]
RESULT = 200
HERCULEAN = "fluxnetworks:herculean_flux_storage"
BASIC = "fluxnetworks:basic_flux_storage"


def main():
    sock, ctl = sys.argv[1], sys.argv[2]
    tx, ty, tz, mode = sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6]
    wipe_item = sys.argv[7] if len(sys.argv) > 7 else HERCULEAN

    def run(*args):
        out = subprocess.run([ctl, "--socket", sock, *args], text=True, capture_output=True)
        try:
            return json.loads(out.stdout)
        except json.JSONDecodeError:
            raise SystemExit(f"ctl {' '.join(args)}: {out.stdout}{out.stderr}")

    def wait(ticks=4):
        run("wait", str(ticks))

    def slots():
        screen = run("screen")
        if "slots" not in screen:
            raise SystemExit(f"no menu is open: {screen}")
        return screen["slots"]

    def find(item):
        for slot in slots():
            if slot.get("item") == item:
                return slot["slot"]
        raise SystemExit(f"missing ingredient {item} in the inventory")

    def count(item):
        return run("inventory").get("counts", {}).get(item, 0)

    def place(item, targets):
        for target in targets:
            slot = find(item)
            run("click-slot", str(slot))
            wait(1)
            run("click-slot", str(target), "right")
            wait(1)
            run("click-slot", str(slot))
            wait(1)

    try:
        run("close")
    except SystemExit:
        pass
    wait(4)
    run("setblock", tx, ty, tz, "minecraft:crafting_table")
    wait(2)
    run("command", f"tp @s {float(tx) - 0.5} {ty} {float(tz) + 0.5}")
    wait(3)
    run("interact", tx, ty, tz)
    wait(5)

    failures = []
    expected = HERCULEAN
    if mode == "wipe":
        expected = wipe_item
        if count(wipe_item) < 1:
            failures.append(f"no carried {wipe_item} to wipe (inventory has {count(wipe_item)})")
        else:
            place(wipe_item, [GRID[0]])
    elif mode == "upgrade":
        port = Path(__file__).resolve().parents[1]
        recipe = json.loads((port / "data/fluxnetworks/recipe/herculean_flux_storage.json").read_text())
        cells, needed = {}, {}
        for row, line in enumerate(recipe["pattern"]):
            for col, symbol in enumerate(line):
                if symbol == " ":
                    continue
                item = recipe["key"][symbol]
                if item.startswith("#"):
                    item = "minecraft:glass_pane"
                cells.setdefault(item, []).append(GRID[row * 3 + col])
                needed[item] = needed.get(item, 0) + 1
        run("give", "minecraft:glass_pane", "2")
        wait(3)
        for item in (BASIC, "minecraft:glass_pane"):
            if count(item) < needed[item]:
                failures.append(f"the {mode} craft needs {needed[item]} {item}, has {count(item)}")
        if not failures:
            for item, targets in cells.items():
                place(item, targets)
    else:
        raise SystemExit(f"unknown mode {mode}")

    result = [s for s in slots() if s["slot"] == RESULT]
    got = result[0] if result and result[0].get("item") else None
    print(f"{mode} result -> {json.dumps(got)}")
    if not got or got.get("item") != expected or got.get("count") != 1:
        failures.append(f"expected 1 {expected} in the result, got {got}")
    else:
        run("click-slot", str(RESULT), "shift")
        wait(10)
        if count(expected) < 1:
            run("click-slot", str(RESULT), "shift")
            wait(10)
        left = count(expected)
        print(f"  {expected} in inventory after taking: {left}")
        if left < 1:
            failures.append(f"the crafted {expected} never reached the inventory")
    grid_left = [s for s in slots() if s["slot"] in GRID and s.get("item")]
    if grid_left:
        failures.append(f"the grid still holds {grid_left} after the craft")

    try:
        run("close")
    except SystemExit:
        pass
    if failures:
        for failure in failures:
            print(f"FAIL: {failure}")
        return 1
    print(f"BREAKKEEP-CRAFT {mode}: crafted 1 {expected} from carried inputs, grid empty")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
