#!/usr/bin/env python3
"""Parse the `/data get entity @s Inventory` reply for a carried device stack.

The engine answers vanilla's line, e.g. (whitespace collapsed here):

    Player <name> has the following entity data: [{Slot:5b,id:"fluxnetworks:basic_flux_storage",
    count:8,components:{"minecraft:block_entity_data":{id:"fluxnetworks:basic_flux_storage",
    energy:100000,network_id:55,...},"fluxnetworks:stored_energy":100000L,
    "fluxnetworks:device_config":{network_id:55,...}}}]

Modes (the third argument):

    loaded <energy> <network>   block_entity_data carries that energy/network, and
                                stored_energy + device_config agree with them
    loadedany <energy> <network> as loaded, but on the stack that carries the
                                payload (a plain leftover of the same id may precede it)
    plain                       the stack carries none of the three components
    wiped <energy>              stored_energy + block_entity_data carry that energy,
                                with no network_id payload and no device_config
    config <network> [priority surge]
                                slice 5, controller only: device_config and the
                                block_entity_data payload carry that network, with no
                                payload energy and no stored_energy (config-only carry);
                                with the optional pair, also the USER priority and the
                                surge bit in both places (a surged controller keeps its
                                user priority; the readout derives the gain one)
    energyonly                  slice 6: report the payload energy of the first
                                stack of the item (none when it carries no payload);
                                ok when the item is in the inventory at all
    slotenergy <slot>           slice 7: report the payload energy of the item in
                                that Inventory slot number (hotbar 0..8); ok when
                                that slot holds it
    equipenergy <part>          slice 7: report the payload energy of the item in
                                that `equipment` compound part (head, offhand);
                                ok when that part holds it. At this pin the
                                player's armor/off hand save under `equipment`,
                                not the Inventory list (save.rs player_tag)
    components <stored> <network> <priority>
                                the `ctl inventory` held-components string
                                itself: stored_energy exact and device_config
                                with that network_id and priority exact
    componentswiped <stored>    the held-components string carries that
                                stored_energy and no device_config
    componentsplain            the held-components string carries neither
                                stored_energy nor device_config
    configcomponents <network> <priority> <surge>
                                the held-components string carries a device_config
                                with that network, USER priority and surge bit exact,
                                and no stored_energy (a controller's config-only carry)
    configenergy <network> <energy>
                                slice 45, controller only: device_config, the
                                block_entity_data payload and stored_energy all
                                carry that network/energy (a charged demand buffer)
    configenergycomponents <network> <energy>
                                the held-components string of that drop: device_config
                                with that network and stored_energy exact (the view
                                omits minecraft:block_entity_data; the payload is
                                asserted by configenergy on the /data get line)
    owner <uuid hex>            slice 49: the block_entity_data payload of the stack
                                that carries one carries player_uuid equal to that
                                32-hex uuid (the device owner through a break)

Prints shell assignments (ok=, energy=, network=, stored_energy=, has_config=, owner=) and
exits 0 only when the expectation holds, so the assertion can fail.

Usage: parse_carry.py "<reply line>" <item id> loaded <energy> <network>
       parse_carry.py "<reply line>" <item id> plain
       parse_carry.py "<reply line>" <item id> wiped <energy>
       parse_carry.py "<held components>" <item id> components <stored> <network> <priority>
"""

import re
import sys


def list_elements(line):
    """The top-level `{...}` elements of the first `[...]` list in `line` (or the line's
    single compound when there is no list)."""
    start = line.find("[")
    if start < 0:
        opening = line.find("{")
        return [line[opening:]] if opening >= 0 else []
    elements, depth, current = [], 0, None
    for index in range(start + 1, len(line)):
        char = line[index]
        if char == "{":
            if depth == 0:
                current = index
            depth += 1
        elif char == "}":
            depth -= 1
            if depth == 0 and current is not None:
                elements.append(line[current:index + 1])
                current = None
        elif char == "]" and depth == 0:
            break
    return elements


def top_level_id(entry):
    """The entry's own top-level `id:` value (the block_entity_data payload repeats the id
    inside nested components, so depth matters), or None."""
    depth, index, quoted = 0, 0, False
    while index < len(entry):
        char = entry[index]
        if quoted:
            quoted = char != '"'
            index += 1
            continue
        if char == '"':
            quoted = True
        elif char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
        elif depth == 1 and entry.startswith("id:", index):
            match = re.match(r'id:\s*"([^"]+)"', entry[index:])
            return match.group(1) if match else None
        index += 1
    return None


def segment(line, item):
    """The SNBT entry of the first stack of `item`, by its own top-level id."""
    for entry in list_elements(line):
        if top_level_id(entry) == item:
            return entry
    return ""


def segment_with_payload(line, item):
    """The SNBT entry of the first stack of `item` that carries a
    `minecraft:block_entity_data` payload (a plain stack of the same item can sit
    earlier in the inventory, as a leftover from another rig)."""
    for entry in list_elements(line):
        if top_level_id(entry) == item and named_block(entry, "minecraft:block_entity_data") is not None:
            return entry
    return ""


def top_level_slot(entry):
    """The entry's own top-level `Slot:` number (e.g. `Slot:-106b`), or None."""
    depth, index, quoted = 0, 0, False
    while index < len(entry):
        char = entry[index]
        if quoted:
            quoted = char != '"'
            index += 1
            continue
        if char == '"':
            quoted = True
        elif char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
        elif depth == 1 and entry.startswith("Slot:", index):
            match = re.match(r"Slot:\s*(-?\d+)b?", entry[index:])
            return int(match.group(1)) if match else None
        index += 1
    return None


def segment_in_slot(line, item, slot):
    """The SNBT entry of `item` in Inventory slot `slot`, or ""."""
    for entry in list_elements(line):
        if top_level_id(entry) == item and top_level_slot(entry) == slot:
            return entry
    return ""


def balanced(text, start):
    """The `{...}` block starting at `start` (which must point at `{`)."""
    depth = 0
    for index in range(start, len(text)):
        if text[index] == "{":
            depth += 1
        elif text[index] == "}":
            depth -= 1
            if depth == 0:
                return text[start:index + 1]
    return text[start:]


def named_block(entry, name):
    match = re.search(rf'"{name}":\s*{{', entry)
    if not match:
        return None
    return balanced(entry, entry.index("{", match.start()))


def number(block, key):
    match = re.search(rf'(?:^|[,{{])\s*"?{re.escape(key)}"?:\s*(-?\d+)[bL]?(?=[,}}])', block or "")
    return int(match.group(1)) if match else None


def main(argv):
    if len(argv) < 3:
        print("usage: parse_carry.py '<line>' <item> loaded|plain|wiped [args]", file=sys.stderr)
        return 2
    line, item, mode = argv[0], argv[1], argv[2]
    entry = segment(line, item)
    payload = named_block(entry, "minecraft:block_entity_data")
    config = named_block(entry, "fluxnetworks:device_config")
    energy = number(payload, "energy")
    network = number(payload, "network_id")
    if network is None and config is not None:
        network = number(config, "network_id")
    stored = number(entry, "fluxnetworks:stored_energy")
    surge = number(config, "surge_mode")
    has_config = config is not None
    has_payload = payload is not None
    owner = None

    if mode == "loaded":
        want_energy, want_network = int(argv[3]), int(argv[4])
        ok = (has_payload and energy == want_energy and network == want_network
              and stored == want_energy and has_config)
    elif mode == "loadedany":
        # As `loaded`, but reads the stack that carries the payload, not the first
        # stack of the item (a plain leftover of the same id can precede it).
        entry = segment_with_payload(line, item)
        payload = named_block(entry, "minecraft:block_entity_data")
        config = named_block(entry, "fluxnetworks:device_config")
        energy = number(payload, "energy")
        network = number(payload, "network_id")
        if network is None and config is not None:
            network = number(config, "network_id")
        stored = number(entry, "fluxnetworks:stored_energy")
        has_config = config is not None
        has_payload = payload is not None
        want_energy, want_network = int(argv[3]), int(argv[4])
        ok = (has_payload and energy == want_energy and network == want_network
              and stored == want_energy and has_config)
    elif mode == "plain":
        want_energy = want_network = None
        ok = bool(entry) and not has_payload and stored is None and not has_config
    elif mode == "wiped":
        want_energy, want_network = int(argv[3]), None
        ok = (has_payload and energy == want_energy and network is None
              and stored == want_energy and not has_config)
    elif mode == "energyonly":
        want_energy = want_network = None
        ok = bool(entry)
    elif mode == "slotenergy":
        want_energy = want_network = None
        entry = segment_in_slot(line, item, int(argv[3]))
        payload = named_block(entry, "minecraft:block_entity_data")
        energy = number(payload, "energy")
        has_payload = payload is not None
        ok = bool(entry)
    elif mode == "equipenergy":
        want_energy = want_network = None
        match = re.search(rf'(?:^|[,{{])\s*"?{re.escape(argv[3])}"?:\s*{{', line)
        entry = balanced(line, match.end() - 1) if match else ""
        payload = named_block(entry, "minecraft:block_entity_data")
        energy = number(payload, "energy")
        has_payload = payload is not None
        ok = bool(entry) and top_level_id(entry) == item
    elif mode == "config":
        want_energy, want_network = None, int(argv[3])
        ok = (has_payload and has_config and network == want_network
              and config is not None and number(config, "network_id") == want_network
              and energy is None and stored is None)
        if ok and len(argv) > 5:
            # Optional pair (controller surge-carry slice): the configuration keeps
            # the USER priority and the surge bit, in device_config and in the
            # payload vanilla placement merges; the readout derives the gain
            # priority from the bit, it is never stored.
            want_priority, want_surge = int(argv[4]), int(argv[5])
            ok = (number(config, "priority") == want_priority
                  and surge == want_surge
                  and number(payload, "priority") == want_priority
                  and number(payload, "surge_mode") == want_surge)
    elif mode == "configcomponents":
        # The `ctl inventory` held-components string of a controller's drop:
        # device_config with exact network, user priority and surge bit, and no
        # stored_energy (an empty demand buffer carries none).
        entry = line.strip()
        config = named_block(entry, "fluxnetworks:device_config")
        has_config = config is not None
        stored = number(entry, "fluxnetworks:stored_energy")
        network = number(config, "network_id")
        surge = number(config, "surge_mode")
        want_network, want_priority, want_surge = int(argv[3]), int(argv[4]), int(argv[5])
        ok = (has_config and network == want_network
              and number(config, "priority") == want_priority
              and surge == want_surge and stored is None)
    elif mode == "configenergy":
        # Slice 45: a charged controller's carry - device_config, the payload
        # vanilla placement merges and the stored_energy mirror all carry the
        # same network and the buffer's FE.
        want_network, want_energy = int(argv[3]), int(argv[4])
        ok = (has_payload and has_config and network == want_network
              and number(config, "network_id") == want_network
              and energy == want_energy and stored == want_energy)
    elif mode == "configenergycomponents":
        # The `ctl inventory` held-components string of that drop: it shows
        # device_config and stored_energy, not minecraft:block_entity_data.
        entry = line.strip()
        config = named_block(entry, "fluxnetworks:device_config")
        stored = number(entry, "fluxnetworks:stored_energy")
        want_network, want_energy = int(argv[3]), int(argv[4])
        ok = (config is not None and number(config, "network_id") == want_network
              and stored == want_energy)
    elif mode == "owner":
        # Slice 49: the carried device owner - the block_entity_data payload of
        # the stack that carries one must hold player_uuid as the expected
        # 32-hex uuid (the same text form the block entity saves).
        entry = segment_with_payload(line, item)
        payload = named_block(entry, "minecraft:block_entity_data")
        found = re.search(r'"?player_uuid"?:\s*"([0-9a-fA-F]{32})"', payload or "")
        owner = found.group(1).lower() if found else None
        ok = bool(entry) and owner == argv[3].lower()
    elif mode in ("components", "componentswiped", "componentsplain"):
        # The `ctl inventory` held-components string is itself the component
        # map (no Inventory list around it), so it is parsed as one entry.
        entry = line.strip()
        config = named_block(entry, "fluxnetworks:device_config")
        stored = number(entry, "fluxnetworks:stored_energy")
        network = number(config, "network_id")
        surge = number(config, "surge_mode")
        has_config = config is not None
        payload = None
        energy = None
        has_payload = False
        if mode == "components":
            want_stored, want_network, want_priority = int(argv[3]), int(argv[4]), int(argv[5])
            ok = (stored == want_stored and config is not None
                  and network == want_network and number(config, "priority") == want_priority)
        elif mode == "componentswiped":
            ok = stored == int(argv[3]) and not has_config
        else:
            ok = not has_config and stored is None
    else:
        print(f"unknown mode {mode}", file=sys.stderr)
        return 2

    print("ok=1" if ok else "ok=0")
    print(f"energy={energy if energy is not None else 'none'}")
    print(f"network={network if network is not None else 'none'}")
    print(f"stored_energy={stored if stored is not None else 'none'}")
    print(f"surge_mode={surge if surge is not None else 'none'}")
    print(f"has_config={1 if has_config else 0}")
    print(f"has_block_entity_data={1 if has_payload else 0}")
    print(f"owner={owner if owner is not None else 'none'}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
