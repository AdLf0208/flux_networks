#!/usr/bin/env python3
"""Craft the two custom recipe kinds the package carries, in a real crafting table.

Called by `tools/e2e.sh` with the open game's control socket. The harness's
crafting table exposes the 3x3 grid as slots 100-108 (row-major) and the result
as 200 (`ctl screen`). The recipes are read from the package's own data files,
so the patterns, ingredients and results below are the shipped ones:

- `flux_storage_recipe` (2): a shaped upgrade — eight of the lower storage tier
  around two glass panes — asserting the declared result id and count, that the
  result reached the inventory, and that every ingredient was consumed by its
  declared count;
- `config_wipe_recipe` (6): one device item in, the same item out — asserting
  the placed item leaves the inventory, the result slot names the same id, and
  taking it returns exactly one to the inventory with the grid empty.

Wrong-pattern controls must leave the result empty: stone for glass, a filled
centre, a stone wipe, and two items in a wipe. `SELFTEST=1` flips the first
control's expectation, so the run must FAIL.

    python3 tools/recipe_types_check.py SOCK CTL X Y Z [PORT]
"""
import json
import os
import subprocess
import sys
from pathlib import Path

GRID = [100, 101, 102, 103, 104, 105, 106, 107, 108]
RESULT = 200
STORAGE_KIND = "fluxnetworks:flux_storage_recipe"
WIPE_KIND = "fluxnetworks:config_wipe_recipe"


def recipes(port):
    out = []
    for path in sorted((port / "data/fluxnetworks/recipe").glob("*.json")):
        data = json.loads(path.read_text())
        if data.get("type") in (STORAGE_KIND, WIPE_KIND):
            data["name"] = path.stem
            out.append(data)
    if len(out) != 8:
        raise SystemExit(f"expected 8 custom-kind recipes, found {len(out)}")
    return out


def main():
    sock, ctl, x, y, z = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
    port = Path(sys.argv[6]) if len(sys.argv) > 6 else Path(__file__).resolve().parents[1]
    selftest = os.environ.get("SELFTEST") == "1"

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

    def result():
        stack = [s for s in slots() if s["slot"] == RESULT]
        if not stack or not stack[0].get("item"):
            return None
        return stack[0]

    def grid_is_empty():
        return all(not s.get("item") for s in slots() if s["slot"] in GRID)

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

    def setup():
        try:
            run("close")
        except SystemExit:
            pass
        wait(4)
        run("setblock", x, y, z, "minecraft:air")
        run("setblock", x, y, z, "minecraft:crafting_table")
        wait(2)
        run("command", f"tp @s {float(x) - 0.5} {y} {float(z) + 0.5}")
        wait(3)
        run("command", "clear @s")
        wait(2)
        run("interact", x, y, z)
        wait(5)

    failures = []

    def check_storage(recipe):
        name = recipe["name"]
        key = recipe["key"]
        cells = {}
        needed = {}
        for row, line in enumerate(recipe["pattern"]):
            for col, symbol in enumerate(line):
                if symbol == " ":
                    continue
                item = key[symbol]
                item = item[1:] if item.startswith("#") else item
                if item.startswith("c:glass_panes"):
                    item = "minecraft:glass_pane"
                cells[GRID[row * 3 + col]] = item
                needed[item] = needed.get(item, 0) + 1
        setup()
        for item, amount in needed.items():
            run("give", item, str(amount))
        wait(3)
        before = {item: count(item) for item in needed}
        made_before = count(recipe["result"]["id"])
        by_item = {}
        for slot, item in cells.items():
            by_item.setdefault(item, []).append(slot)
        for item, targets in by_item.items():
            place(item, targets)
        got = result()
        print(f"{name} -> {json.dumps(got)}")
        want_count = recipe["result"].get("count", 1)
        if not got or got.get("item") != recipe["result"]["id"] or got.get("count") != want_count:
            print(f"  grid: {json.dumps([s for s in slots() if s['slot'] in GRID])}")
            failures.append(f"{name}: expected {want_count} {recipe['result']['id']}, got {got}")
            return
        run("click-slot", str(RESULT), "shift")
        wait(10)
        after = {item: count(item) for item in needed}
        made = count(recipe["result"]["id"]) - made_before
        if made < want_count:
            run("click-slot", str(RESULT), "shift")
            wait(10)
            after = {item: count(item) for item in needed}
            made = count(recipe["result"]["id"]) - made_before
            print(f"  inventory: {json.dumps(run('inventory').get('counts', {}))}")
        if made < want_count:
            failures.append(f"{name}: the crafted stack reached the inventory as {made}")
        if not grid_is_empty():
            failures.append(f"{name}: the grid still holds ingredients after the craft")
        for item, amount in needed.items():
            used = before[item] - after[item]
            if used != amount:
                failures.append(f"{name}: {item} used {used} of the pattern's {amount}")

    def check_wipe(recipe):
        name = recipe["name"]
        ingredient = recipe["ingredients"][0]
        setup()
        run("give", ingredient, "1")
        wait(3)
        if count(ingredient) != 1:
            failures.append(f"{name}: the inventory holds {count(ingredient)} {ingredient}, expected 1")
            return
        place(ingredient, [GRID[0]])
        placed_count = count(ingredient)
        got = result()
        print(f"{name} -> {json.dumps(got)} (inventory after placing: {placed_count})")
        if placed_count != 0:
            failures.append(f"{name}: placing the wipe ingredient left {placed_count} in the inventory")
        if not got or got.get("item") != ingredient or got.get("count") != 1:
            failures.append(f"{name}: expected 1 {ingredient} in the result, got {got}")
            return
        run("click-slot", str(RESULT), "shift")
        wait(10)
        if count(ingredient) != 1:
            run("click-slot", str(RESULT), "shift")
            wait(10)
        print(f"  after taking: {count(ingredient)} {ingredient} in the inventory")
        if count(ingredient) != 1:
            failures.append(f"{name}: the wiped stack returned as {count(ingredient)}, expected 1")
        if not grid_is_empty():
            failures.append(f"{name}: the grid still holds the ingredient after the wipe")

    def layout_of(recipe, substitute=None, fill_centre=None):
        cells = {}
        needed = {}
        if recipe["type"] == STORAGE_KIND:
            key = recipe["key"]
            for row, line in enumerate(recipe["pattern"]):
                for col, symbol in enumerate(line):
                    if symbol == " ":
                        continue
                    item = key[symbol]
                    if substitute and item == substitute[0]:
                        item = substitute[1]
                    cells[GRID[row * 3 + col]] = item
                    needed[item] = needed.get(item, 0) + 1
            if fill_centre:
                cells[GRID[4]] = fill_centre
                needed[fill_centre] = needed.get(fill_centre, 0) + 1
        else:
            cells[GRID[0]] = substitute[1] if substitute else recipe["ingredients"][0]
            needed[cells[GRID[0]]] = 1
            if fill_centre:
                cells[GRID[1]] = fill_centre
                needed[fill_centre] = needed.get(fill_centre, 0) + 1
        return cells, needed

    def control(label, recipe, expect_empty=True, **kwargs):
        cells, needed = layout_of(recipe, **kwargs)
        setup()
        for item, amount in needed.items():
            run("give", item, str(amount))
        wait(3)
        by_item = {}
        for slot, item in cells.items():
            by_item.setdefault(item, []).append(slot)
        for item, targets in by_item.items():
            place(item, targets)
        got = result()
        print(f"{label} (control) -> {json.dumps(got)}")
        if expect_empty and got is not None:
            failures.append(f"{label}: crafted {got['item']} x{got['count']} from a wrong pattern")
        if not expect_empty and got is None:
            failures.append(f"{label} SELFTEST: the wrong pattern stayed empty, as it should")

    all_recipes = recipes(port)
    storages = [r for r in all_recipes if r["type"] == STORAGE_KIND]
    wipes = [r for r in all_recipes if r["type"] == WIPE_KIND]
    for recipe in storages:
        check_storage(recipe)
    for recipe in wipes:
        check_wipe(recipe)

    first_storage = next(r for r in storages if r["name"] == "herculean_flux_storage")
    first_wipe = next(r for r in wipes if r["name"] == "wipe_flux_plug")
    # Stone for glass panes: the upgrade must not craft. SELFTEST flips this one.
    control(
        "herculean_flux_storage with stone panes",
        first_storage,
        expect_empty=not selftest,
        substitute=("minecraft:glass_pane", "minecraft:stone"),
    )
    if selftest:
        print("SELFTEST: the stone-pane control above must have stayed empty (this run must fail)")
    control(
        "herculean_flux_storage with a filled centre",
        first_storage,
        fill_centre="fluxnetworks:basic_flux_storage",
    )
    control(
        "wipe_flux_plug with a dirt",
        first_wipe,
        substitute=("fluxnetworks:flux_plug", "minecraft:dirt"),
    )
    control(
        "wipe_flux_plug with two items",
        first_wipe,
        fill_centre="fluxnetworks:flux_point",
    )

    if failures:
        for failure in failures:
            print(f"FAIL: {failure}")
        return 1
    print(
        f"RECIPETYPES: {len(storages)} storage upgrades and {len(wipes)} config wipes crafted "
        "with their declared ids and counts, ingredients consumed, and four wrong patterns left empty"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
