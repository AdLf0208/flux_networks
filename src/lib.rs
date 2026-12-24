//! Flux Networks for Horizon — one energy network over five blocks.
//!
//! A flux device keeps its network id, its priority and its transfer limit in its block entity's
//! saved compound, as upstream's `TileFluxDevice` does (`network_id`, `priority`, `surge_mode`,
//! `limit`), and its energy in the same compound's int `energy`, which the SDK's
//! `Registrar::block_energy` exposes as a real `horizon:energy` buffer (the amount lives there,
//! under `energy`, so the buffer survives restarts and this tick reads it in the same place).
//!
//! The network is the set of loaded devices of one level with the same `network_id`; upstream's
//! `ServerFluxNetwork` keeps that set in memory. Here each device queues its position on its own
//! tick, and one pass at `level_tick_post` reads them back and runs upstream's cycle: plugs pull
//! from the block beside them, the cycle moves energy from plug buffers to point buffers by
//! priority, and points push into the block beside them. Every move is `move_energy` over the
//! `ENERGY` capability, so no energy is created or lost on the way, and the flow is bounded by
//! each device's limit.
//!
//! Unlike upstream, which refuses every `IFluxDevice` as an outside energy block, this port treats
//! a device of *another* network as an outside block: it is the only energy block a one-bundle
//! world has, and the network id is the boundary the slice models. Recorded in notes.md.
//!
//! A block entity is out of the world during its own tick, so no device can read a neighbour's
//! buffer there: the reads and moves all run at `level_tick_post`.

pub mod runtime;

use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::{LazyLock, Mutex, OnceLock};

use mod_api::{
    self, BlockDropsEvent, BlockEntityEvent, BlockEntityPart, BlockEntityRef, BlockEntityTickEvent,
    BlockEntityTickReply, BlockEntityTicksEvent, BlockKey, BlockPart, BlockSide, BlockState,
    BlockUpdateFlags, Command, CommandArgumentValue, CommandInvocation, ComponentId,
    ComponentTypesEvent, Compound, Config, ConfigKind, ConfigLoadingEvent, ConfigPath,
    ConfigReloadingEvent, CraftingGrid, CraftingRecipeCodec, CraftingRecipeKind, Direction, ENERGY,
    EnergyHandler, Flow, FluidKey, GameMode, Hand, Hooks, Host, HostBlockStates, HostSide,
    HostTransaction, ITEM_ENERGY, Identifier, ItemComponentHandler, ItemKey, ItemPart, ItemPlace,
    ItemStack, LeftClickBlockEvent, LevelHost, LevelRef, LevelSide, LevelTickPostEvent,
    LevelWriteHost, MenuContainer, MenuPart, MenuSlotRulesEvent, ModContainer, ModEnergyBuffer,
    NeighborChangedEvent, OnBlockPlacedByEvent, ParticleKey, ParticleOptions, PlayerTickPostEvent,
    RandomSource, RegisterCommandsEvent, RegisterConfigsEvent, Registrar, RegistrationContext,
    RunModCommandEvent, Screen, ScreenEvent, ScreenSlot, ServerHost, ServerStartedEvent,
    ServerStoppingEvent, SoundSource, StateForPlacementEvent, Tag, TagsUpdatedEvent, Text,
    TicketController, TicketOwner, Transaction, ValidateTicketsEvent, WorldLifecycleEvent,
    WorldPhase, move_energy,
};

use crate::runtime::{
    ACCESS_DENIED, AccessLevel, BASIC_CAPACITY, BASIC_TRANSFER, BlacklistConfig, ConfigWipe,
    ControllerConfig, DEFAULT_LIMIT, DEVICE_OWNER_KEY, Device, DeviceCarry, DeviceKind,
    EnergyConfig, GARGANTUAN_CAPACITY, GARGANTUAN_TRANSFER, GapAfter, HERCULEAN_CAPACITY,
    HERCULEAN_TRANSFER, INVALID_NETWORK, JoinAccess, MemberAction, MemberChange, NetworkCreation,
    NetworkSecurity, NetworkStatistics, NetworksConfig, PRI_GAIN_MAX, PatternCell, PlayerRecord,
    SIDE_PROPERTIES, SecurityLevel, ServerConfig, StorageUpgrade, SuperadminReply, WirelessChange,
    WirelessPhase, WirelessSetting, WirelessSlot, access_of, block_blacklisted,
    carried_controller_with, carried_device, change_member, change_wireless, charge_room,
    clamp_priority, clamp_stored_energy, comparator_strength, connection_mask, created_dust,
    creation_particles, device_access_allowed, device_open_refusal, device_owner_after_join,
    format_device_owner, format_network_store, format_player_store, format_security_store,
    format_server_config, format_wireless_store, gap_after, is_player_super_admin,
    item_blacklisted, join_access, keeps_chunk_loaded, live_buffer_extract, live_buffer_insert,
    live_device_sizes, may_create_network, may_set_super_admin, menu_cell_limit_for,
    menu_cell_pickup, network_refusal_line, owned_network_count, parse_device_owner,
    parse_network_store, parse_player_store, parse_security_store, parse_server_config,
    parse_wireless_store, placement_waterlogged, plan_cycle, plug_pull, point_push, pull_cap,
    side_connected, storage_config_source, storage_item_buffer, storage_item_capacity,
    summed_energy, superadmin_reply, surge_toggle, wipe_preserves_energy, wireless_demand,
    wireless_phase, wireless_player_slots, wireless_rejected,
};

/// The five devices (`RegistryBlocks` in the jar): a plug, a point and the three storages.
const PLUG: &str = "fluxnetworks:flux_plug";
const POINT: &str = "fluxnetworks:flux_point";
const BASIC_STORAGE: &str = "fluxnetworks:basic_flux_storage";
const HERCULEAN_STORAGE: &str = "fluxnetworks:herculean_flux_storage";
const GARGANTUAN_STORAGE: &str = "fluxnetworks:gargantuan_flux_storage";
/// The controller: since slice 5 it declares a block entity for its configuration
/// (upstream's `TileFluxController` is a `TileFluxDevice`); slice 6 gives it the
/// wireless demand buffer and cycle membership as a point consumer.
const CONTROLLER: &str = "fluxnetworks:flux_controller";

/// The blocks and the item the "creating flux" mechanic names (upstream's `Blocks.OBSIDIAN`,
/// `Blocks.BEDROCK`, `RegistryBlocks.FLUX_BLOCK`, `Items.REDSTONE` and `RegistryItems.FLUX_DUST`).
const OBSIDIAN: &str = "minecraft:obsidian";
const REDSTONE: &str = "minecraft:redstone";
const FLUX_DUST: &str = "fluxnetworks:flux_dust";

/// A vanilla item's stack size: the dust one item entity carries at most (flux dust's template is
/// redstone). `spawn_item_with_motion` refuses a stack above the limit, so a batch is split.
const DUST_PER_STACK: i32 = 64;

/// The keys a hook cannot look up by name, resolved once in [`Hooks::register`]: the dust item,
/// the three block states the mechanic writes and the lava particle.
struct CreationKeys {
    flux_dust: ItemKey,
    air: BlockKey,
    cobblestone: BlockKey,
    obsidian: BlockKey,
    lava: ParticleKey,
}

static CREATION_KEYS: OnceLock<CreationKeys> = OnceLock::new();

/// The water fluid key, resolved at registration (`Registrar::fluid_key`):
/// the placement hook receives only a `LevelHost`, which cannot name a
/// fluid, so the key `state_for_placement` compares against is cached here
/// (mekanism's washer precedent).
static WATER_KEY: OnceLock<FluidKey> = OnceLock::new();

/// Answer of the readout when the position holds no device (byte-identical to 0.1.0, which the
/// e2e asserts on).
const NO_DEVICE: &str = "No Flux Networks device there.";
/// The five blocks this package gives a block entity and an energy buffer, with the buffer's
/// capacity and per-call insert/extract: a plug's and a point's one cycle's limit, a storage its
/// tier's capacity and transfer.
const DEVICES: [(&str, i32, i32); 5] = [
    (PLUG, DEFAULT_LIMIT, DEFAULT_LIMIT),
    (POINT, DEFAULT_LIMIT, DEFAULT_LIMIT),
    (BASIC_STORAGE, BASIC_CAPACITY, BASIC_TRANSFER),
    (HERCULEAN_STORAGE, HERCULEAN_CAPACITY, HERCULEAN_TRANSFER),
    (GARGANTUAN_STORAGE, GARGANTUAN_CAPACITY, GARGANTUAN_TRANSFER),
];

/// The device menu the content declares (`data/fluxnetworks/horizon/menu/device_menu.json`):
/// the pin's chest-style block menu, upstream `FluxMenu`'s analogue.
const DEVICE_MENU: &str = "fluxnetworks:device_menu";
/// The menu's own slots: one item cell, then the player's 36.
const DEVICE_MENU_SLOTS: usize = 1;
/// The menu's one item cell (a container slot of the device's block entity).
const DEVICE_MENU_CELL: usize = 0;

/// The device a block id is, or `None` for the decorative Flux Block and the carried controller.
fn device_kind(block: &str) -> Option<DeviceKind> {
    match block {
        PLUG => Some(DeviceKind::Plug),
        POINT => Some(DeviceKind::Point),
        BASIC_STORAGE | HERCULEAN_STORAGE | GARGANTUAN_STORAGE => Some(DeviceKind::Storage),
        _ => None,
    }
}

/// `FluxStorageHandler.Basic/Herculean/Gargantuan`: capacity and transfer.
/// A storage item's live capacity under the current `[energy]`
/// seed (slice 19; upstream reads the capacity statics per call).
/// Falls back to the tier default off-tier (unreachable for the
/// registered storage items and crafting results, which are tiers).
fn live_storage_capacity(block: &str) -> i32 {
    storage_item_capacity(&server_config_snapshot().energy, block)
        .unwrap_or_else(|| storage_sizes(block).0)
}

fn storage_sizes(block: &str) -> (i32, i32) {
    match block {
        HERCULEAN_STORAGE => (HERCULEAN_CAPACITY, HERCULEAN_TRANSFER),
        GARGANTUAN_STORAGE => (GARGANTUAN_CAPACITY, GARGANTUAN_TRANSFER),
        _ => (BASIC_CAPACITY, BASIC_TRANSFER),
    }
}

/// The buffer a device's block id declares, or `None` for a block that is not one of ours.
///
/// This is a per-block declaration (`Registrar::block_energy`) rather than the retired
/// `block_entity_energy` hook, so a block another package declares is never touched: the old
/// helper had to avoid writing `None` for a foreign block.
fn buffer_of(block: &str) -> Option<ModEnergyBuffer> {
    // Slice 6: the controller declares its wireless demand buffer (upstream
    // keeps the same buffer internal and registers no block capability for
    // it; at this pin the cycle can only feed a capability buffer).
    if block == CONTROLLER {
        return Some(ModEnergyBuffer {
            capacity: DEFAULT_LIMIT,
            max_insert: DEFAULT_LIMIT,
            max_extract: DEFAULT_LIMIT,
            insert_faces: [true; 6],
            extract_faces: [true; 6],
            facing: None,
        });
    }
    let kind = device_kind(block)?;
    let (capacity, transfer) = match kind {
        DeviceKind::Storage => storage_sizes(block),
        DeviceKind::Plug | DeviceKind::Point | DeviceKind::Controller => {
            (DEFAULT_LIMIT, DEFAULT_LIMIT)
        }
    };
    Some(ModEnergyBuffer {
        capacity,
        max_insert: transfer,
        max_extract: transfer,
        insert_faces: [true; 6],
        extract_faces: [true; 6],
        facing: None,
    })
}

// ---- slice 3: the jar's two custom crafting kinds -----------------------------------------
//
// Upstream registers two recipe serializers (no RecipeType): `flux_storage_recipe` wraps the
// shaped codec and `config_wipe_recipe` the shapeless one, and both ride the ordinary
// crafting grid. At this pin that is `register_crafting_recipe_serializer` under this mod's
// own namespace (the measured read-only route is recorded in notes.md): the loader dispatches
// on the file's `type`, which is the serializer name. Matching and assembly are the runtime's
// rules; this glue only decodes files, resolves item keys once at registration, and moves
// the two components upstream's assemble steps name.

/// The serializer name upstream's upgrade files carry as their `type`.
const STORAGE_KIND: &str = "flux_storage_recipe";
/// The serializer name upstream's wipe files carry as their `type`.
const WIPE_KIND: &str = "config_wipe_recipe";
/// `FluxDataComponents.STORED_ENERGY`: the FE a storage item carries.
const STORED_ENERGY_COMPONENT: &str = "fluxnetworks:stored_energy";
/// `FluxDataComponents.FLUX_CONFIG`: a device item's saved configuration.
const DEVICE_CONFIG_COMPONENT: &str = "fluxnetworks:device_config";
/// The vanilla component that moves a block entity's saved compound on its item: placement
/// merges it into the new block entity when its `id` names that entity's type (the declared
/// type of each device is its block id, as in `register`).
const BLOCK_ENTITY_DATA_COMPONENT: &str = "minecraft:block_entity_data";
/// The jar's glass ingredient tag (NeoForge's common tag), narrowed in the shipped files to
/// the vanilla pane, as `basic_flux_storage` already does; the tag cache still answers it.
const GLASS_PANE_TAG: &str = "c:glass_panes";
const GLASS_PANE: &str = "minecraft:glass_pane";

/// Every item id the eight recipe files may name, resolved to keys at registration: a cell
/// naming anything else refuses the recipe at load (a craft-time match takes no host).
const RECIPE_ITEMS: [&str; 7] = [
    BASIC_STORAGE,
    HERCULEAN_STORAGE,
    GARGANTUAN_STORAGE,
    PLUG,
    POINT,
    CONTROLLER,
    GLASS_PANE,
];

/// The members of [`GLASS_PANE_TAG`] (and vanilla's own glass-pane tag), as the last tag load
/// published them, for the host-free match.
static RECIPE_TAG_MEMBERS: std::sync::RwLock<Vec<(&'static str, Vec<ItemKey>)>> =
    std::sync::RwLock::new(Vec::new());

/// Re-reads the glass-pane tags from the game's merged tags.
fn refresh_recipe_tags(host: &dyn Host) {
    let mut loaded = Vec::with_capacity(2);
    for tag in [GLASS_PANE_TAG, "minecraft:glass_panes"] {
        let Some(id) = Identifier::parse(tag).ok() else {
            continue;
        };
        let Some(key) = host.tags().key(&id) else {
            continue;
        };
        let Some(members) = host.tags().items(key) else {
            continue;
        };
        loaded.push((tag, members));
    }
    *RECIPE_TAG_MEMBERS
        .write()
        .unwrap_or_else(std::sync::PoisonError::into_inner) = loaded;
}

/// Whether `key` is in `tag` as the last tag load published it — or is the vanilla glass
/// pane, which the jar's tag names and no tag load here may carry.
fn in_recipe_tag(tag: &str, key: ItemKey, keys: &RecipeKeys) -> bool {
    if tag == GLASS_PANE_TAG && keys.key(GLASS_PANE) == Some(key) {
        return true;
    }
    RECIPE_TAG_MEMBERS
        .read()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .iter()
        .any(|(name, members)| *name == tag && members.contains(&key))
}

/// The item keys the recipe kinds may name, resolved once in `register`.
#[derive(Clone)]
struct RecipeKeys {
    keys: Vec<(&'static str, ItemKey)>,
}

impl RecipeKeys {
    /// The key of one of the ids a recipe may name.
    fn key(&self, id: &str) -> Option<ItemKey> {
        self.keys
            .iter()
            .find(|(name, _)| *name == id)
            .map(|(_, key)| *key)
    }
}

/// The stored energy in a component patch, long or int; anything else is no energy.
fn energy_in(patch: &Compound) -> Option<i64> {
    match patch.get(&STORED_ENERGY_COMPONENT.into()) {
        Some(Tag::Long(value)) => Some(*value),
        Some(Tag::Int(value)) => Some(i64::from(*value)),
        _ => None,
    }
}

/// Whether a patch carries a value for `id` (a removal marker is not a value).
fn patch_has(patch: &Compound, id: &str) -> bool {
    patch.get(&id.into()).is_some() && patch.get(&format!("!{id}").as_str().into()).is_none()
}

/// The stored energy a stack carries, if any.
fn stack_energy(stack: &ItemStack) -> Option<i64> {
    stack
        .components()
        .and_then(|patch| energy_in(patch.as_nbt()))
}

/// Whether a stack carries a device configuration.
fn has_device_config(stack: &ItemStack) -> bool {
    stack
        .components()
        .is_some_and(|patch| patch_has(patch.as_nbt(), DEVICE_CONFIG_COMPONENT))
}

/// Writes the stored energy onto a fresh result stack, keeping any other overrides.
fn write_stack_energy(stack: &mut ItemStack, total: i64) -> bool {
    let mut patch = stack
        .components()
        .map(|components| components.as_nbt().clone())
        .unwrap_or_default();
    patch.insert(STORED_ENERGY_COMPONENT.into(), Tag::Long(total));
    stack.set_components(patch).is_ok()
}

// ---- slice 4: breaking a device keeps its energy/settings (gap 7) --------------------------
//
// Upstream's loot tables copy `device_config` + `stored_energy` from the block entity onto
// the drop, and `setPlacedBy` applies them back. At this pin the same data moves as this
// port's own saved compound on the vanilla `minecraft:block_entity_data` component (the
// rftoolsutility route): vanilla placement merges it when the payload's `id` names the block
// entity's type. The two registered components ride along as well, so a dropped stack feeds
// the slice-3 crafting kinds (their assemble reads exactly those ids) and a player can read
// them back; an untouched device carries neither and drops plain.

/// The device-config compound a stack carries, if any.
fn stack_config(stack: &ItemStack) -> Option<Compound> {
    stack.components().and_then(
        |patch| match patch.as_nbt().get(&DEVICE_CONFIG_COMPONENT.into()) {
            Some(Tag::Compound(config)) => Some(config.clone()),
            _ => None,
        },
    )
}

/// The `minecraft:block_entity_data` payload for a placed device: its type id, its energy int
/// and, when a configuration is copied, the settings the new block entity starts from.
fn entity_payload(type_id: &str, energy: i32, config: Option<&Compound>) -> Compound {
    let mut payload = Compound::new();
    payload.insert("id".into(), Tag::String(type_id.into()));
    payload.insert("energy".into(), Tag::Int(energy));
    if let Some(config) = config {
        for key in ["network_id", "priority", "surge_mode", "limit"] {
            if let Some(tag) = config.get(&key.into()) {
                payload.insert(key.into(), tag.clone());
            }
        }
    }
    payload
}

/// The `energy` int (or long) a placement payload holds, or 0 when it holds none.
fn payload_energy(payload: &Compound) -> i32 {
    match payload.get(&"energy".into()) {
        Some(Tag::Int(value)) => *value,
        Some(Tag::Long(value)) => i32::try_from(*value).unwrap_or(i32::MAX),
        _ => 0,
    }
}

/// The payload as holding `energy`, every other key (network, priority,
/// limit) preserved: what charging a carried stack in hand writes, so its
/// configuration survives the charge.
fn payload_with_energy(payload: &Compound, energy: i32) -> Compound {
    let mut next = payload.clone();
    next.insert("energy".into(), Tag::Int(energy));
    next
}

/// Puts a `minecraft:block_entity_data` payload on a stack.
fn attach_entity_payload(stack: &mut ItemStack, payload: Compound) -> bool {
    let mut patch = Compound::new();
    patch.insert(BLOCK_ENTITY_DATA_COMPONENT.into(), Tag::Compound(payload));
    stack.apply_components(&patch).is_ok()
}

// ---- slice 55: the menu cell rides a device break -------------------------------------------
//
// The menu's item cell is a slot of the device's block container, so the block
// entity saves it in `Items`, exactly as it saves `energy`/`network_id`. A
// break keeps it in two halves: `block_container_keeps_contents` stops the
// engine scattering the cell beside the device item (`Containers.dropContents`
// would otherwise duplicate it once the drop carries it too), and `block_drops`
// copies the menu's saved `Items` entries into the same
// `minecraft:block_entity_data` payload the settings ride, which placement
// merges back into the successor's block entity.

/// The saved stacks of a device's menu container in its block entity data
/// (`Items`): the entries whose `Slot` the menu owns
/// ([`crate::runtime::carried_cell_slots`]), one per slot in slot order, as the
/// game saved them (item components included). A missing `Slot` reads as 0, as
/// the game's own `Items` loader reads it.
fn saved_cell(saved: &Compound, menu_slots: u8) -> Vec<Tag> {
    let Some(Tag::List(entries)) = saved.get(&"Items".into()) else {
        return Vec::new();
    };
    let mut by_slot: BTreeMap<u8, Tag> = BTreeMap::new();
    for entry in entries {
        let Tag::Compound(fields) = entry else {
            continue;
        };
        let slot = match fields.get(&"Slot".into()) {
            None => Some(0),
            Some(Tag::Byte(slot)) => u8::try_from(*slot).ok(),
            Some(Tag::Int(slot)) => u8::try_from(*slot).ok(),
            Some(Tag::Short(slot)) => u8::try_from(*slot).ok(),
            Some(_) => None,
        };
        if let Some(slot) = slot {
            by_slot.insert(slot, entry.clone());
        }
    }
    let occupied: Vec<u8> = by_slot.keys().copied().collect();
    crate::runtime::carried_cell_slots(&occupied, menu_slots)
        .into_iter()
        .filter_map(|slot| by_slot.remove(&slot))
        .collect()
}

/// The drop patch with the menu cell added: the cell's saved stacks ride the
/// same `block_entity_data` payload as the device's settings, or a payload of
/// their own when the device is otherwise untouched (a filled cell alone is
/// worth carrying). An empty cell leaves the patch as it was, so an untouched
/// device with an empty cell still drops plain.
fn with_cell(patch: Option<Compound>, type_id: &str, cell: Vec<Tag>) -> Option<Compound> {
    if cell.is_empty() {
        return patch;
    }
    let mut patch = patch.unwrap_or_default();
    let mut payload = match patch.remove(&BLOCK_ENTITY_DATA_COMPONENT.into()) {
        Some(Tag::Compound(payload)) => payload,
        _ => entity_payload(type_id, 0, None),
    };
    payload.insert("Items".into(), Tag::List(cell));
    patch.insert(BLOCK_ENTITY_DATA_COMPONENT.into(), Tag::Compound(payload));
    Some(patch)
}

/// The component patch a broken device's drop carries: the saved compound vanilla placement
/// applies, plus the two crafting components upstream's loot tables copy. Slice 49: the saved
/// device owner rides in the payload (upstream `TileFluxDevice.mOwnerUUID` under
/// `player_uuid`), so a non-player placement restores it; a player placement still re-sets it
/// from the placer (`DeviceItemPart`, upstream `FluxDeviceBlock.setPlacedBy`).
fn carry_patch(carry: &DeviceCarry, type_id: &str) -> Compound {
    let mut config = Compound::new();
    config.insert("network_id".into(), Tag::Int(carry.network));
    config.insert("priority".into(), Tag::Int(carry.priority));
    config.insert("surge_mode".into(), Tag::Byte(i8::from(carry.surge)));
    config.insert("limit".into(), Tag::Int(carry.limit));
    let mut payload = entity_payload(type_id, carry.energy, Some(&config));
    if let Some(owner) = carry.owner {
        payload.insert(
            DEVICE_OWNER_KEY.into(),
            Tag::String(format_device_owner(owner).as_str().into()),
        );
    }
    let mut patch = Compound::new();
    patch.insert(BLOCK_ENTITY_DATA_COMPONENT.into(), Tag::Compound(payload));
    patch.insert(
        STORED_ENERGY_COMPONENT.into(),
        Tag::Long(i64::from(carry.energy)),
    );
    patch.insert(DEVICE_CONFIG_COMPONENT.into(), Tag::Compound(config));
    patch
}

// ---- slice 5: the controller's configuration (gap 7, last part) -----------------------------
//
// Upstream's `TileFluxController` is a `TileFluxDevice`: it persists `network_id`,
// `priority`, `surge_mode` and `limit`, and its loot copies them as `device_config`.
// Slice 6 adds the wireless demand buffer upstream's handler charges players'
// items from: the controller ticks, queues like a device, declares that buffer
// and joins the cycle as a point consumer. The carry is config-plus-buffer:
// `device_config` plus the `block_entity_data` payload placement merges, with
// `stored_energy`/`energy` only while the buffer holds FE. An untouched
// controller drops plain.

/// A controller's configuration, read from its saved compound at upstream's defaults
/// (`network_id` absent means unlinked, `limit` absent means the default limit).
fn controller_config_from(nbt: &Compound) -> ControllerConfig {
    controller_config_from_energy(nbt, &server_config_snapshot().energy)
}

/// [`controller_config_from`] against an explicit `[energy]` table
/// (slice 11): a controller with no stored `limit` starts at the live
/// `defaultLimit`, as upstream's handler starts at the current
/// `FluxConfig.defaultLimit`.
fn controller_config_from_energy(nbt: &Compound, energy: &EnergyConfig) -> ControllerConfig {
    let mut config = ControllerConfig::new(read_int_or(nbt, "network_id", INVALID_NETWORK));
    config.priority = read_int(nbt, "priority");
    config.surge = read_flag(nbt, "surge_mode");
    config.limit = read_int_or(nbt, "limit", energy.default_limit);
    config.clamp();
    config
}

/// A controller buffer's capacity under an `[energy]` table: the same
/// `live_device_sizes` derivation its dynamic handler answers with
/// (slice 21), so readout, cycle accounting and carry all read the
/// seeded capacity the handler enforces instead of the frozen default.
fn live_controller_capacity(energy: &EnergyConfig) -> i32 {
    live_device_sizes(energy, CONTROLLER).map_or(DEFAULT_LIMIT, |(capacity, _)| capacity)
}

/// A controller's status line: its demand buffer and sampled want like a
/// point's (slice 6 — it declares the buffer now), the network a player
/// joined it to read back exact, the surge priority answered as a
/// device's readout answers it, and slice 27 the network's statistics (the
/// GUI statistics tab upstream; the fields `NetworkStatistics` keeps).
fn controller_status_line(
    config: &ControllerConfig,
    capacity: i32,
    buffer: i32,
    wants: i32,
    stats: &NetworkStatistics,
    pos: [i32; 3],
    time: i64,
) -> String {
    let network = if config.network == INVALID_NETWORK {
        "none".to_owned()
    } else {
        config.network.to_string()
    };
    let priority = if config.surge {
        PRI_GAIN_MAX
    } else {
        config.priority
    };
    format!(
        "Flux Controller at {},{},{}: {}/{} FE (network {}, limit {} FE/t, priority {}, wants {}, stats in={} out={} plugs={} points={} controllers={} storages={} buffer={} stored={}, t={})",
        pos[0],
        pos[1],
        pos[2],
        buffer,
        capacity,
        network,
        config.limit,
        priority,
        wants,
        stats.energy_input,
        stats.energy_output,
        stats.plugs,
        stats.points,
        stats.controllers,
        stats.storages,
        stats.total_buffer,
        stats.total_energy,
        time
    )
}

/// The component patch a broken controller's drop carries: its configuration as
/// `device_config`, and the same settings as the `minecraft:block_entity_data`
/// payload vanilla placement merges into the successor's block entity. A
/// controller holding FE in its demand buffer (`energy > 0`) also carries it
/// as `stored_energy` and in the payload — upstream always writes both
/// (`stored_energy = getTransferBuffer()`); an empty buffer carries neither,
/// the slice-5 config-only rule, because defaults put 0 back on placement.
fn controller_carry_patch(carry: &ControllerConfig, type_id: &str, energy: i32) -> Compound {
    let mut config = Compound::new();
    config.insert("network_id".into(), Tag::Int(carry.network));
    config.insert("priority".into(), Tag::Int(carry.priority));
    config.insert("surge_mode".into(), Tag::Byte(i8::from(carry.surge)));
    config.insert("limit".into(), Tag::Int(carry.limit));
    let mut payload = Compound::new();
    payload.insert("id".into(), Tag::String(type_id.into()));
    if energy != 0 {
        payload.insert("energy".into(), Tag::Int(energy));
    }
    for key in ["network_id", "priority", "surge_mode", "limit"] {
        if let Some(tag) = config.get(&key.into()) {
            payload.insert(key.into(), tag.clone());
        }
    }
    let mut patch = Compound::new();
    patch.insert(BLOCK_ENTITY_DATA_COMPONENT.into(), Tag::Compound(payload));
    if energy != 0 {
        patch.insert(STORED_ENERGY_COMPONENT.into(), Tag::Long(i64::from(energy)));
    }
    patch.insert(DEVICE_CONFIG_COMPONENT.into(), Tag::Compound(config));
    patch
}

// ---- slice 6: a storage item's own energy buffer (the chargeable stack) -------------------
//
// Upstream registers no item capability for any flux item (gate), so no held
// stack answers `horizon:item_energy` in a one-mod game. The port declares
// one for the three storage items over the payload `energy` int they have
// carried since slice 4 — the powah `MachineEnergy` pattern: one store, so
// a storage charged in hand places with that charge. The controller's send
// path is generic over this capability, so a foreign mod's answering item
// charges identically in a combined game.

/// One storage item at one place as `Capabilities.Energy.ITEM`: its tier's
/// capacity, its block's transfer per call, kept in the stack's
/// `minecraft:block_entity_data` payload (and mirrored to `stored_energy`
/// when the stack carries it, as a slice-4 break drop does).
struct StorageEnergy {
    place: ItemPlace,
    block: &'static str,
    max_insert: i32,
    max_extract: i32,
}

impl StorageEnergy {
    fn new(place: ItemPlace, block: &'static str, max_insert: i32, max_extract: i32) -> Self {
        Self {
            place,
            block,
            max_insert,
            max_extract,
        }
    }

    /// The payload component handler of the item at the place.
    fn payload_handler(&self) -> ItemComponentHandler {
        ItemComponentHandler::new(
            self.place.clone(),
            ComponentId::new(BLOCK_ENTITY_DATA_COMPONENT)
                .expect("`minecraft:block_entity_data` is a namespaced component id"),
        )
    }

    /// The payload compound the place's stack carries, if any.
    fn payload(&self, host: &mut dyn ServerHost) -> Option<Compound> {
        match self.payload_handler().read(host) {
            Some(Tag::Compound(payload)) => Some(payload),
            _ => None,
        }
    }

    /// What the item holds, clamped into its (live) tier capacity.
    fn held(&self, host: &mut dyn ServerHost) -> i32 {
        let held = self
            .payload(host)
            .map_or(0, |payload| payload_energy(&payload));
        held.clamp(0, live_storage_capacity(self.block).max(0))
    }

    /// Rewrites the item as holding `energy` (payload first, then the
    /// `stored_energy` mirror when the stack carries one): `moved` when the
    /// payload write went through, else 0.
    fn rewrite(&self, host: &mut dyn ServerHost, tx: &Transaction, energy: i32, moved: i32) -> i32 {
        let mut payload = self.payload(host).unwrap_or_default();
        let id_tag = match payload.get(&"id".into()) {
            Some(existing) => existing.clone(),
            None => Tag::String(self.block.into()),
        };
        payload.insert("id".into(), id_tag);
        let payload = payload_with_energy(&payload, energy);
        if !self
            .payload_handler()
            .write(host, tx, Some(Tag::Compound(payload)))
        {
            return 0;
        }
        let has_stored = self
            .place
            .stack(host)
            .and_then(|stack| stack_energy(&stack))
            .is_some();
        if has_stored {
            let stored = ItemComponentHandler::new(
                self.place.clone(),
                ComponentId::new(STORED_ENERGY_COMPONENT)
                    .expect("`fluxnetworks:stored_energy` is a namespaced component id"),
            );
            let _ = stored.write(host, tx, Some(Tag::Long(i64::from(energy))));
        }
        moved
    }
}

impl EnergyHandler for StorageEnergy {
    fn amount(&self, host: &mut dyn ServerHost) -> u32 {
        u32::try_from(self.held(host)).unwrap_or(0)
    }

    fn capacity(&self, _host: &mut dyn ServerHost) -> u32 {
        // Slice 19: live under the `[energy]` seed, as upstream's
        // `getMaxEnergyStorage()` reads the statics per call. The
        // per-call transfer stays the register-captured tier value.
        u32::try_from(live_storage_capacity(self.block).max(0)).unwrap_or(0)
    }

    fn insert(&self, host: &mut dyn ServerHost, tx: &Transaction, amount: u32) -> u32 {
        let held = self.held(host);
        let offer = i32::try_from(amount)
            .unwrap_or(i32::MAX)
            .min(self.max_insert);
        let moved = charge_room(held, live_storage_capacity(self.block), offer);
        match moved {
            0 => 0,
            moved => u32::try_from(self.rewrite(host, tx, held.saturating_add(moved), moved))
                .unwrap_or(0),
        }
    }

    fn extract(&self, host: &mut dyn ServerHost, tx: &Transaction, amount: u32) -> u32 {
        let held = self.held(host);
        let moved = i32::try_from(amount)
            .unwrap_or(i32::MAX)
            .min(self.max_extract)
            .min(held)
            .max(0);
        match moved {
            0 => 0,
            moved => u32::try_from(self.rewrite(host, tx, held.saturating_sub(moved), moved))
                .unwrap_or(0),
        }
    }
}

/// Slice 20: the plug's dynamic energy handler, replacing its frozen
/// `block_energy` declaration. Amount lives in the same BE `energy`
/// int the declaration handler used; capacity is the live seeded
/// `defaultLimit` and the per-call limit is the persisted `limit`
/// int (or that seed) — `device_from_energy`'s plug derivation,
/// read per call. Writes go through `merge_data`, which journals
/// under the caller's transaction (gate checklist at
/// `evidence/fluxnetworks/dynblockcap/gate.md`).
struct DynamicPlugEnergy {
    side: BlockSide,
}

impl DynamicPlugEnergy {
    /// The plug's block entity, live: none while it ticks — the
    /// host lookup itself takes the ticking placeholder out of the
    /// world, which is the declaration route's refusal, replicated
    /// without a kind re-check (the provider is keyed by plug kind).
    fn entity(&self, host: &dyn ServerHost) -> Option<BlockEntityRef> {
        host.block_entity(self.side.level, self.side.pos)
    }

    /// `(held, live capacity, live limit)` for the plug at this side.
    fn live(&self, host: &dyn ServerHost) -> Option<(i32, i32, i32)> {
        let entity = self.entity(host)?;
        let nbt = entity.data(host)?;
        let seeded = server_config_snapshot().energy.default_limit;
        Some((
            read_int(&nbt, "energy").max(0),
            seeded,
            read_int_or(&nbt, "limit", seeded),
        ))
    }

    /// Write the `energy` int through the transaction-journaled merge.
    fn write(&self, host: &mut dyn ServerHost, after: i32) -> bool {
        let Some(entity) = self.entity(&*host) else {
            return false;
        };
        let mut patch = Compound::new();
        patch.insert("energy".into(), Tag::Int(after));
        entity
            .merge_data(host, patch)
            .ok()
            .is_some_and(|changed| changed)
    }
}

impl EnergyHandler for DynamicPlugEnergy {
    fn amount(&self, host: &mut dyn ServerHost) -> u32 {
        u32::try_from(self.live(&*host).map_or(0, |(held, _, _)| held)).unwrap_or(0)
    }

    fn capacity(&self, host: &mut dyn ServerHost) -> u32 {
        u32::try_from(
            self.live(&*host)
                .map_or(0, |(_, capacity, _)| capacity.max(0)),
        )
        .unwrap_or(0)
    }

    fn insert(&self, host: &mut dyn ServerHost, _tx: &Transaction, amount: u32) -> u32 {
        let Some((held, capacity, limit)) = self.live(&*host) else {
            return 0;
        };
        let offered = i32::try_from(amount).unwrap_or(i32::MAX);
        let moved = live_buffer_insert(held, capacity, limit, offered);
        if moved > 0 && self.write(host, held.saturating_add(moved)) {
            u32::try_from(moved).unwrap_or(0)
        } else {
            0
        }
    }

    fn extract(&self, host: &mut dyn ServerHost, _tx: &Transaction, amount: u32) -> u32 {
        let Some((held, _, limit)) = self.live(&*host) else {
            return 0;
        };
        let asked = i32::try_from(amount).unwrap_or(i32::MAX);
        let moved = live_buffer_extract(held, limit, asked);
        if moved > 0 && self.write(host, held.saturating_sub(moved)) {
            u32::try_from(moved).unwrap_or(0)
        } else {
            0
        }
    }
}

/// Slice 21: the generalized dynamic handler for the point, the
/// storages and the controller — the plug handler's shape with the
/// per-kind live derivation (`live_device_sizes`: seeded tier pair
/// for storages, seeded `defaultLimit` pair for point/controller)
/// in place of the plug's inline pair. The plug keeps its slice-20
/// handler byte-stable; this one serves the remaining kinds.
struct DynamicDeviceEnergy {
    side: BlockSide,
    block: &'static str,
}

impl DynamicDeviceEnergy {
    fn entity(&self, host: &dyn ServerHost) -> Option<BlockEntityRef> {
        host.block_entity(self.side.level, self.side.pos)
    }

    /// `(held, live capacity, live limit)`: capacity and the limit
    /// seed from the live `[energy]` config for this block kind;
    /// the limit itself is the persisted BE `limit` int or that seed
    /// (`device_from_energy`'s derivation, per kind).
    fn live(&self, host: &dyn ServerHost) -> Option<(i32, i32, i32)> {
        let entity = self.entity(host)?;
        let nbt = entity.data(host)?;
        let config = server_config_snapshot().energy;
        let (capacity, transfer_seed) = live_device_sizes(&config, self.block)?;
        Some((
            read_int(&nbt, "energy").max(0),
            capacity,
            read_int_or(&nbt, "limit", transfer_seed),
        ))
    }

    fn write(&self, host: &mut dyn ServerHost, after: i32) -> bool {
        let Some(entity) = self.entity(&*host) else {
            return false;
        };
        let mut patch = Compound::new();
        patch.insert("energy".into(), Tag::Int(after));
        entity
            .merge_data(host, patch)
            .ok()
            .is_some_and(|changed| changed)
    }
}

impl EnergyHandler for DynamicDeviceEnergy {
    fn amount(&self, host: &mut dyn ServerHost) -> u32 {
        u32::try_from(self.live(&*host).map_or(0, |(held, _, _)| held)).unwrap_or(0)
    }

    fn capacity(&self, host: &mut dyn ServerHost) -> u32 {
        u32::try_from(
            self.live(&*host)
                .map_or(0, |(_, capacity, _)| capacity.max(0)),
        )
        .unwrap_or(0)
    }

    fn insert(&self, host: &mut dyn ServerHost, _tx: &Transaction, amount: u32) -> u32 {
        let Some((held, capacity, limit)) = self.live(&*host) else {
            return 0;
        };
        let offered = i32::try_from(amount).unwrap_or(i32::MAX);
        let moved = live_buffer_insert(held, capacity, limit, offered);
        if moved > 0 && self.write(host, held.saturating_add(moved)) {
            u32::try_from(moved).unwrap_or(0)
        } else {
            0
        }
    }

    fn extract(&self, host: &mut dyn ServerHost, _tx: &Transaction, amount: u32) -> u32 {
        let Some((held, _, limit)) = self.live(&*host) else {
            return 0;
        };
        let asked = i32::try_from(amount).unwrap_or(i32::MAX);
        let moved = live_buffer_extract(held, limit, asked);
        if moved > 0 && self.write(host, held.saturating_sub(moved)) {
            u32::try_from(moved).unwrap_or(0)
        } else {
            0
        }
    }
}

/// The item keys of the blocks a recipe may name, resolved once in `register` for the
/// host-free match — and for `block_drops`, which compares drops by item key.
static DEVICE_ITEMS: OnceLock<RecipeKeys> = OnceLock::new();

/// One cell of a decoded upgrade, as it crosses the API boundary: plain data, so the value
/// encodes as a `Wire` value and not a game type.
#[derive(Clone, Debug, PartialEq, Eq, mod_api::Wire)]
enum RecipeCell {
    Empty,
    /// An item id.
    Stack(String),
    /// An item tag, without its `#`.
    Tagged(String),
}

impl From<&PatternCell> for RecipeCell {
    fn from(cell: &PatternCell) -> Self {
        match cell {
            PatternCell::Empty => Self::Empty,
            PatternCell::Item(id) => Self::Stack(id.clone()),
            PatternCell::Tagged(tag) => Self::Tagged(tag.clone()),
        }
    }
}

impl From<&RecipeCell> for PatternCell {
    fn from(cell: &RecipeCell) -> Self {
        match cell {
            RecipeCell::Empty => Self::Empty,
            RecipeCell::Stack(id) => Self::Item(id.clone()),
            RecipeCell::Tagged(tag) => Self::Tagged(tag.clone()),
        }
    }
}

/// A decoded storage upgrade as it crosses the API boundary.
#[derive(Clone, Debug, PartialEq, Eq, mod_api::Wire)]
struct StorageValue {
    cells: Vec<RecipeCell>,
    result: String,
    count: u32,
}

impl StorageValue {
    /// The wire value of a decoded recipe.
    fn of(upgrade: &StorageUpgrade) -> Self {
        Self {
            cells: upgrade.cells().iter().map(RecipeCell::from).collect(),
            result: upgrade.result().to_owned(),
            count: upgrade.count(),
        }
    }

    /// The pure recipe this value carries, or `None` when it is malformed (which the decoder
    /// refuses, so this only happens to a hand-made value).
    fn upgrade(&self) -> Option<StorageUpgrade> {
        let cells = self
            .cells
            .iter()
            .map(PatternCell::from)
            .collect::<Vec<_>>()
            .try_into()
            .ok()?;
        StorageUpgrade::new(cells, &self.result, self.count).ok()
    }
}

/// A decoded config wipe as it crosses the API boundary.
#[derive(Clone, Debug, PartialEq, Eq, mod_api::Wire)]
struct WipeValue {
    ingredient: String,
    result: String,
    count: u32,
}

impl WipeValue {
    /// The wire value of a decoded recipe.
    fn of(wipe: &ConfigWipe) -> Self {
        Self {
            ingredient: wipe.ingredient().to_owned(),
            result: wipe.result().to_owned(),
            count: wipe.count(),
        }
    }

    /// The pure recipe this value carries.
    fn wipe(&self) -> Option<ConfigWipe> {
        ConfigWipe::new(&self.ingredient, &self.result, self.count).ok()
    }
}

/// The ingredient a recipe file names, as a string: a bare item id, `#tag`, or the object
/// forms `{"item": …}` / `{"tag": …}` the jar writes.
fn ingredient_string(value: &mod_api::serde_json::Value) -> Result<String, String> {
    use mod_api::serde_json::Value;
    match value {
        Value::String(written) => Ok(written.clone()),
        Value::Object(object) => {
            if let Some(item) = object.get("item").and_then(Value::as_str) {
                Ok(item.to_owned())
            } else if let Some(tag) = object.get("tag").and_then(Value::as_str) {
                Ok(format!("#{tag}"))
            } else {
                Err("an ingredient names neither an item nor a tag".to_owned())
            }
        }
        _ => Err("an ingredient is an item id, a #tag or an object".to_owned()),
    }
}

/// A recipe file's result: its id and count (1 when the file omits it).
fn result_of(value: &mod_api::serde_json::Value) -> Result<(String, u32), String> {
    use mod_api::serde_json::Value;
    let result = value.get("result").ok_or("a recipe needs a result")?;
    let id = result
        .get("id")
        .and_then(Value::as_str)
        .ok_or("a result needs an id")?
        .to_owned();
    let count = result.get("count").and_then(Value::as_u64).unwrap_or(1);
    let count = u32::try_from(count).map_err(|_| "a result count is too large".to_owned())?;
    Ok((id, count))
}

/// Reads a `flux_storage_recipe` file: the jar's shaped pattern, with 26.3's ingredients.
/// The engine hands this the object with its `type` removed, so an absent type is accepted
/// and a wrong one refused.
fn decode_storage_recipe(json: &str) -> Result<StorageValue, String> {
    use mod_api::serde_json::Value;
    let value: Value = mod_api::serde_json::from_str(json).map_err(|error| error.to_string())?;
    if let Some(kind) = value.get("type").and_then(Value::as_str)
        && kind != format!("fluxnetworks:{STORAGE_KIND}")
    {
        return Err(format!("{kind} is not a flux storage upgrade"));
    }
    let rows = value
        .get("pattern")
        .and_then(Value::as_array)
        .ok_or("a storage upgrade needs a pattern")?;
    if rows.len() != 3 {
        return Err(format!(
            "a storage upgrade pattern is 3 rows, not {}",
            rows.len()
        ));
    }
    let key = value
        .get("key")
        .and_then(Value::as_object)
        .ok_or("a storage upgrade needs a key")?;
    let mut cells = Vec::with_capacity(9);
    for row in rows {
        let row = row.as_str().ok_or("a pattern row is a string")?;
        if row.chars().count() != 3 {
            return Err(format!("a pattern row is 3 letters, not {row:?}"));
        }
        for letter in row.chars() {
            if letter == ' ' {
                cells.push(PatternCell::Empty);
                continue;
            }
            let written = key
                .get(&letter.to_string())
                .ok_or_else(|| format!("the pattern names '{letter}', the key does not"))?;
            cells.push(PatternCell::from_ingredient(&ingredient_string(written)?)?);
        }
    }
    let cells: [PatternCell; 9] = cells
        .try_into()
        .map_err(|_| "an upgrade pattern is 3x3".to_owned())?;
    let (result, count) = result_of(&value)?;
    let upgrade = StorageUpgrade::new(cells, &result, count)?;
    Ok(StorageValue::of(&upgrade))
}

/// Reads a `config_wipe_recipe` file: one ingredient item and its result. The engine hands
/// this the object with its `type` removed, so an absent type is accepted.
fn decode_wipe_recipe(json: &str) -> Result<WipeValue, String> {
    use mod_api::serde_json::Value;
    let value: Value = mod_api::serde_json::from_str(json).map_err(|error| error.to_string())?;
    if let Some(kind) = value.get("type").and_then(Value::as_str)
        && kind != format!("fluxnetworks:{WIPE_KIND}")
    {
        return Err(format!("{kind} is not a config wipe"));
    }
    let ingredients = value
        .get("ingredients")
        .and_then(Value::as_array)
        .ok_or("a config wipe needs ingredients")?;
    if ingredients.len() != 1 {
        return Err(format!(
            "a config wipe takes one ingredient, not {}",
            ingredients.len()
        ));
    }
    let ingredient = ingredient_string(&ingredients[0])?;
    if ingredient.starts_with('#') {
        return Err("a config wipe takes one item, not a tag".to_owned());
    }
    let (result, count) = result_of(&value)?;
    let wipe = ConfigWipe::new(&ingredient, &result, count)?;
    Ok(WipeValue::of(&wipe))
}

/// Writes a decoded upgrade back as a recipe file (the value the game syncs to clients):
/// pattern letters assigned per distinct cell, in first-seen order.
fn write_storage(upgrade: &StorageUpgrade) -> String {
    let mut letters: Vec<(PatternCell, char)> = Vec::new();
    let mut rows = Vec::with_capacity(3);
    for row in upgrade.cells().chunks(3) {
        let mut line = String::with_capacity(3);
        for cell in row {
            match cell {
                PatternCell::Empty => line.push(' '),
                occupied => {
                    let letter = match letters.iter().find(|(known, _)| known == occupied) {
                        Some((_, letter)) => *letter,
                        None => {
                            let letter = (b'a' + letters.len() as u8) as char;
                            letters.push((occupied.clone(), letter));
                            letter
                        }
                    };
                    line.push(letter);
                }
            }
        }
        rows.push(line);
    }
    let mut key = String::new();
    for (cell, letter) in &letters {
        let written = match cell {
            PatternCell::Item(id) => format!(r#"{{"item":"{id}"}}"#),
            PatternCell::Tagged(tag) => format!(r#"{{"tag":"{tag}"}}"#),
            PatternCell::Empty => unreachable!("empty cells take no letter"),
        };
        if !key.is_empty() {
            key.push(',');
        }
        key.push_str(&format!(r#""{letter}":{written}"#));
    }
    let pattern = rows
        .iter()
        .map(|row| format!(r#""{row}""#))
        .collect::<Vec<_>>()
        .join(",");
    format!(
        r#"{{"pattern":[{pattern}],"key":{{{key}}},"result":{{"id":"{}","count":{}}}}}"#,
        upgrade.result(),
        upgrade.count()
    )
}

/// Writes a decoded wipe back as a recipe file.
fn write_wipe(wipe: &ConfigWipe) -> String {
    format!(
        r#"{{"ingredients":[{{"item":"{}"}}],"result":{{"id":"{}","count":{}}}}}"#,
        wipe.ingredient(),
        wipe.result(),
        wipe.count()
    )
}

/// The registered `flux_storage_recipe` kind, with the item keys it may name.
struct StorageKind {
    keys: RecipeKeys,
}

impl CraftingRecipeKind for StorageKind {
    type Value = StorageValue;

    fn codec(&self) -> Option<CraftingRecipeCodec<Self::Value>> {
        Some(CraftingRecipeCodec::wire())
    }

    fn decode(&self, json: &str) -> Result<Self::Value, String> {
        decode_storage_recipe(json)
    }

    fn write(&self, value: &Self::Value) -> Result<String, String> {
        let upgrade = value
            .upgrade()
            .ok_or("the upgrade value is not a recipe".to_owned())?;
        Ok(write_storage(&upgrade))
    }

    fn matches(&self, value: &Self::Value, grid: CraftingGrid) -> bool {
        if (grid.width, grid.height) != (3, 3) || grid.cells.len() != 9 {
            return false;
        }
        let Some(upgrade) = value.upgrade() else {
            return false;
        };
        let keys: Vec<Option<ItemKey>> = grid
            .cells
            .iter()
            .map(|cell| cell.as_ref().map(ItemStack::item))
            .collect();
        upgrade.matches(
            &keys,
            |id| self.keys.key(id),
            |tag, key| in_recipe_tag(tag, key, &self.keys),
        )
    }

    fn assemble(&self, value: &Self::Value, grid: CraftingGrid) -> Option<ItemStack> {
        if (grid.width, grid.height) != (3, 3) {
            return None;
        }
        let upgrade = value.upgrade()?;
        let mut out = ItemStack::new(self.keys.key(upgrade.result())?, upgrade.count())?;
        // Upstream sums the stored energy of every input that carries it onto the result,
        // and copies the device configuration from the first such input.
        let energies: Vec<Option<i64>> = grid
            .cells
            .iter()
            .map(|cell| cell.as_ref().and_then(stack_energy))
            .collect();
        if let Some(total) = summed_energy(&energies)
            && !write_stack_energy(&mut out, total)
        {
            return None;
        }
        if let Some(source) = storage_config_source(&energies)
            && let Some(stack) = &grid.cells[source]
        {
            out.copy_component_from(stack, DEVICE_CONFIG_COMPONENT);
        }
        // Slice 4: the crafted stack also carries its block-entity payload (summed energy
        // clamped to the new tier, the copied configuration), so placing it restores the
        // same state a broken device's drop would, as upstream's `setPlacedBy` applies the
        // components. A plain upgrade (no carrier input) stays plain.
        if let Some(total) = summed_energy(&energies) {
            let config = storage_config_source(&energies)
                .and_then(|source| grid.cells[source].as_ref())
                .and_then(stack_config);
            let capacity = live_storage_capacity(upgrade.result());
            let payload = entity_payload(
                upgrade.result(),
                clamp_stored_energy(total, capacity),
                config.as_ref(),
            );
            if !attach_entity_payload(&mut out, payload) {
                return None;
            }
        }
        Some(out)
    }
}

/// The registered `config_wipe_recipe` kind, with the item keys it may name.
struct WipeKind {
    keys: RecipeKeys,
}

impl CraftingRecipeKind for WipeKind {
    type Value = WipeValue;

    fn codec(&self) -> Option<CraftingRecipeCodec<Self::Value>> {
        Some(CraftingRecipeCodec::wire())
    }

    fn decode(&self, json: &str) -> Result<Self::Value, String> {
        decode_wipe_recipe(json)
    }

    fn write(&self, value: &Self::Value) -> Result<String, String> {
        let wipe = value
            .wipe()
            .ok_or("the wipe value is not a recipe".to_owned())?;
        Ok(write_wipe(&wipe))
    }

    fn matches(&self, value: &Self::Value, grid: CraftingGrid) -> bool {
        let Some(wipe) = value.wipe() else {
            return false;
        };
        let keys: Vec<Option<ItemKey>> = grid
            .cells
            .iter()
            .map(|cell| cell.as_ref().map(ItemStack::item))
            .collect();
        wipe.matches(&keys, |id| self.keys.key(id))
    }

    fn assemble(&self, value: &Self::Value, grid: CraftingGrid) -> Option<ItemStack> {
        let wipe = value.wipe()?;
        let mut out = ItemStack::new(self.keys.key(wipe.result())?, wipe.count())?;
        // The result is a fresh stack (the configuration is wiped); a storage keeps the
        // stored energy of the first configured input, as upstream does.
        let source = grid
            .cells
            .iter()
            .flatten()
            .find(|stack| has_device_config(stack));
        let carried = source.and_then(stack_energy);
        let is_storage = matches!(
            wipe.result(),
            BASIC_STORAGE | HERCULEAN_STORAGE | GARGANTUAN_STORAGE
        );
        if wipe_preserves_energy(source.is_some(), is_storage)
            && let Some(total) = carried
            && !write_stack_energy(&mut out, total)
        {
            return None;
        }
        // Slice 4: a wiped storage keeps its energy when placed (the configuration is gone,
        // so the payload names only the type and the clamped energy; the block entity's
        // defaults supply network none, priority 0 and the tier limit).
        if wipe_preserves_energy(source.is_some(), is_storage)
            && let Some(total) = carried
        {
            let capacity = live_storage_capacity(wipe.result());
            let payload = entity_payload(wipe.result(), clamp_stored_energy(total, capacity), None);
            if !attach_entity_payload(&mut out, payload) {
                return None;
            }
        }
        Some(out)
    }
}

/// `FluxConfig`'s numbers as the readout names them.
fn kind_name(kind: DeviceKind) -> &'static str {
    match kind {
        DeviceKind::Plug => "Flux Plug",
        DeviceKind::Point => "Flux Point",
        DeviceKind::Storage => "Flux Storage",
        DeviceKind::Controller => "Flux Controller",
    }
}

fn read_int(nbt: &Compound, key: &str) -> i32 {
    match nbt.get(&key.into()) {
        Some(Tag::Int(value)) => *value,
        _ => 0,
    }
}

/// The int in `nbt`, or `absent` when the key is not there: a device that was never put on a
/// network has no `network_id`, and upstream's default is -1.
fn read_int_or(nbt: &Compound, key: &str, absent: i32) -> i32 {
    match nbt.get(&key.into()) {
        Some(Tag::Int(value)) => *value,
        _ => absent,
    }
}

fn read_flag(nbt: &Compound, key: &str) -> bool {
    match nbt.get(&key.into()) {
        Some(Tag::Byte(value)) => *value != 0,
        _ => false,
    }
}

/// The device owner saved in a compound (upstream `mOwnerUUID` under
/// `FluxConstants.PLAYER_UUID`): a malformed value is no owner.
fn owner_of(nbt: &Compound) -> Option<u128> {
    match nbt.get(&DEVICE_OWNER_KEY.into()) {
        Some(Tag::String(text)) => parse_device_owner(&text.to_string_lossy()),
        _ => None,
    }
}

/// The saved-data patch a player placement merges: the placing player as the
/// device's owner (upstream `TileFluxDevice.setOwnerUUID`).
fn device_owner_patch(uuid: u128) -> Compound {
    let mut patch = Compound::new();
    patch.insert(
        DEVICE_OWNER_KEY.into(),
        Tag::String(format_device_owner(uuid).as_str().into()),
    );
    patch
}

/// One device, read from its block id and its saved compound. The capacity and the default
/// transfer are properties of the block (upstream reads them from the config), so only the
/// settings a player changes are stored.
fn device_from(block: &str, nbt: &Compound) -> Option<Device> {
    device_from_energy(block, nbt, &server_config_snapshot().energy)
}

/// [`device_from`] against an explicit `[energy]` table (slice 11): the
/// capacity and the absent-`limit` default follow the live limits — a
/// fresh plug/point takes `defaultLimit` (upstream's handler starts
/// there), a storage its tier pair, and a storage's capacity is read
/// live exactly as upstream's `getMaxEnergyStorage()` reads
/// `FluxConfig` afresh. A stored `limit` still wins. The declared
/// `block_energy` buffers stay at the upstream defaults (register-time;
/// blocked parts in notes).
fn device_from_energy(block: &str, nbt: &Compound, energy: &EnergyConfig) -> Option<Device> {
    let kind = device_kind(block)?;
    let (capacity, transfer) = match kind {
        DeviceKind::Storage => energy.tier_sizes(block),
        DeviceKind::Plug | DeviceKind::Point | DeviceKind::Controller => {
            (energy.default_limit, energy.default_limit)
        }
    };
    let mut device = Device::new(kind, read_int_or(nbt, "network_id", INVALID_NETWORK));
    device.capacity = capacity;
    device.priority = read_int(nbt, "priority");
    device.surge = read_flag(nbt, "surge_mode");
    device.limit = read_int_or(nbt, "limit", transfer);
    device.buffer = read_int(nbt, "energy");
    device.clamp();
    Some(device)
}

/// A device's status line. `t=` is the world game time, so the e2e can tell a fresh reply from a
/// stale one. Byte-identical to 0.1.0's readout, which the e2e parses.
fn status_line(device: &Device, pos: [i32; 3], time: i64) -> String {
    let network = if device.network == INVALID_NETWORK {
        "none".to_owned()
    } else {
        device.network.to_string()
    };
    let extra = match device.kind {
        DeviceKind::Point | DeviceKind::Controller => format!(", wants {}", device.desired),
        DeviceKind::Plug | DeviceKind::Storage => String::new(),
    };
    format!(
        "{} at {},{},{}: {}/{} FE (comparator {}, network {}, limit {} FE/t, priority {}{}, t={})",
        kind_name(device.kind),
        pos[0],
        pos[1],
        pos[2],
        device.buffer,
        device.capacity,
        comparator_strength(device.buffer, device.capacity),
        network,
        device.limit,
        device.effective_priority(),
        extra,
        time
    )
}

/// The subcommand a literal path names, or `None` for a command that is not ours.
fn subcommand(literals: &[String]) -> Option<Subcommand> {
    if literals.first().map(String::as_str) != Some("fluxnetworks") {
        return None;
    }
    match literals.get(1).map(String::as_str)? {
        "info" => Some(Subcommand::Info),
        "energy" => Some(Subcommand::Energy),
        "network" => Some(Subcommand::Network),
        "priority" => Some(Subcommand::Priority),
        "surge" => Some(Subcommand::Surge),
        "wireless" => Some(Subcommand::Wireless),
        "superadmin" => Some(Subcommand::Superadmin),
        "member" => Some(Subcommand::Member),
        "security" => Some(Subcommand::Security),
        _ => None,
    }
}

/// The usages `/fluxnetworks` answers.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Subcommand {
    /// Read a device back.
    Info,
    /// Set a device's buffer (`/fluxnetworks energy`), a harness control and a repair tool.
    Energy,
    /// Put a device on a network (upstream's configurator does this in its GUI).
    Network,
    /// Set a device's priority (also the configurator's).
    Priority,
    /// Toggle a device's surge mode (`/fluxnetworks surge`), upstream's
    /// configurator switch.
    Surge,
    /// Set the caller's own wireless network/mode (upstream's client packet).
    Wireless,
    /// Toggle super admin for the caller or a named player (upstream's
    /// `/fluxnetworks superadmin`, slice 14).
    Superadmin,
    /// Add, re-level or remove a network member (upstream's member GUI tab,
    /// slice 31).
    Member,
    /// Set a network's security level and password (upstream's network edit
    /// packet, slice 31).
    Security,
}

/// Positions queued for this tick's network pass, by level.
static QUEUE: Mutex<Vec<(LevelRef, [i32; 3])>> = Mutex::new(Vec::new());

/// Connectors whose neighbour set changed since their connection booleans
/// were last recomputed (slice 25): `neighbor_changed` runs on a
/// `LevelWriteHost`, which can neither read capabilities nor write state,
/// so it only queues here and the level pass recomputes. Keyed by
/// dimension (the hook carries no `LevelRef`).
type ConnectionSet = HashSet<(String, [i32; 3])>;

static CONNECTION_DIRTY: LazyLock<Mutex<ConnectionSet>> =
    LazyLock::new(|| Mutex::new(HashSet::new()));

/// Connectors recomputed at least once since load: a first-seen connector
/// is always recomputed in the pass (upstream's `onFirstTick`), covering
/// placement and chunk reload, where no neighbour change fires.
static CONNECTION_KNOWN: LazyLock<Mutex<ConnectionSet>> =
    LazyLock::new(|| Mutex::new(HashSet::new()));

/// The comparator strength each device last announced (slice 56), keyed by
/// dimension and position: the `analog_output` hook sees only a `LevelHost`
/// (it cannot reach a block entity), while the level pass owns the buffers.
/// The pass re-reads every queued member, announces a changed strength with
/// `update_neighbors(OutputSignal)` and remembers it here; the hook answers
/// from this table. Pruned to a level's live members every pass, cleared at
/// world lifecycle, like the connection sets.
/// One device's announced comparator strength, by dimension and position.
type ComparatorSignals = HashMap<(String, [i32; 3]), i32>;

static COMPARATOR: LazyLock<Mutex<ComparatorSignals>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// Remember a device's comparator strength; answers whether it changed, so
/// the caller announces it to the comparators beside the device.
fn remember_comparator(dimension: &str, pos: [i32; 3], strength: i32) -> bool {
    let mut table = COMPARATOR
        .lock()
        .expect("the comparator lock is held for one write");
    let key = (dimension.to_owned(), pos);
    let previous = table.get(&key).copied();
    match runtime::comparator_announce(previous, strength) {
        Some(value) => {
            table.insert(key, value);
            true
        }
        None => false,
    }
}

/// The strength last announced for the device at `pos`, 0 where none was.
fn comparator_signal(dimension: &str, pos: [i32; 3]) -> i32 {
    COMPARATOR
        .lock()
        .expect("the comparator lock is held for one read")
        .get(&(dimension.to_owned(), pos))
        .copied()
        .unwrap_or(0)
}

/// Keep one level's remembered strengths for its live members only: a broken
/// or unloaded device stops answering its comparator.
fn prune_comparators(dimension: &str, live: &[[i32; 3]]) {
    COMPARATOR
        .lock()
        .expect("the comparator lock is held for one prune")
        .retain(|(dim, pos), _| dim != dimension || live.contains(pos));
}

/// `ServerFluxNetwork.mBufferLimiter`: what each network asked for in its last cycle, so a plug
/// does not pull energy nothing wants. Keyed by `(level, network id)`, and bounded: the operator
/// command can move a device to a new network id, so a table keyed by id alone would grow for as
/// long as someone keeps numbering new networks. At most [`LIMITER_CAP`] networks are remembered,
/// oldest first out; a forgotten network simply starts from a full pull again next cycle (the
/// `limiter_of` default, 0, means "no limit yet").
const LIMITER_CAP: usize = 256;

/// A small FIFO-bounded map: one value per key, and at most [`LIMITER_CAP`] keys.
#[derive(Default)]
struct BoundedMap<K, V> {
    entries: Vec<(K, V)>,
}

impl<K: PartialEq, V: Copy + Default> BoundedMap<K, V> {
    fn get(&self, key: &K) -> V {
        self.entries
            .iter()
            .find(|(stored, _)| stored == key)
            .map_or_else(V::default, |(_, value)| *value)
    }

    fn set(&mut self, key: K, value: V) {
        if let Some((_, stored)) = self.entries.iter_mut().find(|(stored, _)| *stored == key) {
            *stored = value;
            return;
        }
        if self.entries.len() >= LIMITER_CAP {
            // Oldest first out: a forgotten network asks for a full pull again.
            self.entries.remove(0);
        }
        self.entries.push((key, value));
    }

    fn clear(&mut self) {
        self.entries.clear();
    }

    #[cfg(test)]
    fn len(&self) -> usize {
        self.entries.len()
    }
}

/// The limiter's table: an `i32` per network.
type BoundedLimiter<K> = BoundedMap<K, i32>;

static LIMITER: Mutex<BoundedLimiter<(LevelRef, i32)>> = Mutex::new(BoundedMap {
    entries: Vec::new(),
});

fn limiter_of(level: LevelRef, network: i32) -> i32 {
    LIMITER
        .lock()
        .expect("the limiter lock is held for one read")
        .get(&(level, network))
}

fn set_limiter(level: LevelRef, network: i32, value: i32) {
    LIMITER
        .lock()
        .expect("the limiter lock is held for one write")
        .set((level, network), value);
}

/// The networks' transfer statistics (slice 27), upstream's
/// `NetworkStatistics` per network: the same key and the same bound as the
/// limiter, since the operator command can number networks indefinitely.
static NETWORK_STATS: Mutex<BoundedMap<(LevelRef, i32), NetworkStatistics>> =
    Mutex::new(BoundedMap {
        entries: Vec::new(),
    });

fn stats_of(level: LevelRef, network: i32) -> NetworkStatistics {
    NETWORK_STATS
        .lock()
        .expect("the statistics lock is held for one read")
        .get(&(level, network))
}

fn set_stats(level: LevelRef, network: i32, stats: NetworkStatistics) {
    NETWORK_STATS
        .lock()
        .expect("the statistics lock is held for one write")
        .set((level, network), stats);
}

/// Per-player persisted records (slice 14): the super-admin flag and
/// the joined networks — the two per-player facts `FluxPlayerData`
/// carries upstream (`:19-21`, serialized `:71-84`), here in one
/// save-file record each, exactly as the wireless setting below rides
/// its own file (slice 8). The joined set is the count
/// `maximumPerPlayer` caps (slice 13, standing in for the
/// owned-networks count at creation, `FluxNetworkData.java:119-123`;
/// this port has no network records, deviation 1 in notes.md) — since
/// this slice it persists with the flag instead of clearing with the
/// world, so a relaunch keeps both. FIFO-bounded by player, exactly
/// as the wireless table is.
const PLAYER_CAP: usize = 256;

/// The persisted records' file inside the save's mod-data folder
/// (`<save>/horizon-mod-data/fluxnetworks/players.tsv`, the slice-8
/// wireless route).
const PLAYER_STORE_FILE: &str = "players.tsv";

static PLAYER_STORE: Mutex<Vec<(u128, PlayerRecord)>> = Mutex::new(Vec::new());

/// One player's record, or the never-configured default (flag unset,
/// nothing joined).
fn player_record(player: u128) -> PlayerRecord {
    PLAYER_STORE
        .lock()
        .expect("the player-store lock is held for one read")
        .iter()
        .find(|(uuid, _)| *uuid == player)
        .map_or_else(PlayerRecord::default, |(_, record)| record.clone())
}

/// Mutate one player's record (creating it, FIFO-evicting the oldest
/// player past the cap); returns whether `apply` changed it.
fn mutate_player_record(player: u128, apply: impl FnOnce(&mut PlayerRecord) -> bool) -> bool {
    let mut store = PLAYER_STORE
        .lock()
        .expect("the player-store lock is held for one write");
    if let Some((_, record)) = store.iter_mut().find(|(uuid, _)| *uuid == player) {
        return apply(record);
    }
    if store.len() >= PLAYER_CAP {
        store.remove(0);
    }
    let mut record = PlayerRecord::default();
    let changed = apply(&mut record);
    store.push((player, record));
    changed
}

#[cfg(test)]
fn joined_networks(player: u128) -> Vec<i32> {
    player_record(player).joined
}

/// Record a join; returns whether the set grew (the caller persists
/// the store on a grow, as the wireless command persists its setting).
fn note_joined_network(player: u128, network: i32) -> bool {
    mutate_player_record(player, |record| record.note_joined(network))
}

/// Set the super-admin flag; returns whether it changed (upstream's
/// `setSuperAdmin` answer, `FluxPlayerData.java:27-33`).
fn set_super_admin_flag(player: u128, flag: bool) -> bool {
    mutate_player_record(player, |record| {
        let changed = record.super_admin != flag;
        record.super_admin = flag;
        changed
    })
}

/// The whole player table as a UUID-ordered map, for the store file.
fn player_snapshot() -> BTreeMap<u128, PlayerRecord> {
    PLAYER_STORE
        .lock()
        .expect("the player-store lock is held for one snapshot")
        .iter()
        .cloned()
        .collect()
}

/// Replace the player table with a loaded store's records (UUID
/// order), dropping the oldest beyond the cap exactly as live writes
/// evict.
fn replace_player_records(records: BTreeMap<u128, PlayerRecord>) {
    let mut table = PLAYER_STORE
        .lock()
        .expect("the player-store lock is held for one replace");
    table.clear();
    table.extend(records);
    while table.len() > PLAYER_CAP {
        table.remove(0);
    }
}

/// Load this world's persisted player records. A missing, unreadable
/// or malformed file is an empty table, never a failed world open
/// (the wireless store rule).
fn load_player_store(host: &dyn ServerHost) -> BTreeMap<u128, PlayerRecord> {
    let Ok(path) = ConfigPath::new(PLAYER_STORE_FILE) else {
        return BTreeMap::new();
    };
    match host.world_data_files().read(&path) {
        Ok(bytes) => parse_player_store(&String::from_utf8_lossy(&bytes)),
        Err(_) => BTreeMap::new(),
    }
}

/// Write the player table to this world's store file, replacing its
/// bytes at once. A refused write keeps the in-memory table; the next
/// flush retries (the wireless store rule).
fn save_player_store(host: &dyn ServerHost) {
    let Ok(path) = ConfigPath::new(PLAYER_STORE_FILE) else {
        return;
    };
    let _ = host
        .world_data_files()
        .write(&path, format_player_store(&player_snapshot()).as_bytes());
}

/// The persisted creation records' file (slice 18), the same
/// world-data route as `players.tsv`: `<save>/horizon-mod-data/
/// fluxnetworks/networks.tsv`, one `<id>\t<owner|->` line per record.
/// Upstream persists its network records in the level SavedData
/// (`FluxNetworkData.java:31,73`); the port's creation moment is a
/// player's first assignment of the id (notes slice 18).
const NETWORKS_STORE_FILE: &str = "networks.tsv";

/// Creation-record bound, the player store's FIFO shape: past the
/// cap the oldest record is evicted and that id next assigns as a
/// fresh creation. Upstream's map is unbounded; the bound only
/// bites on worlds with thousands of distinct network ids.
const NETWORKS_CAP: usize = 4096;

static NETWORK_CREATIONS: Mutex<Vec<NetworkCreation>> = Mutex::new(Vec::new());

/// This world's persisted creation records (empty when the file is
/// missing or unreadable — the store rule, never a failed open).
fn load_network_store(host: &dyn ServerHost) -> Vec<NetworkCreation> {
    let Ok(path) = ConfigPath::new(NETWORKS_STORE_FILE) else {
        return Vec::new();
    };
    match host.world_data_files().read(&path) {
        Ok(bytes) => parse_network_store(&String::from_utf8_lossy(&bytes)),
        Err(_) => Vec::new(),
    }
}

/// Write the creation records to this world's store file at once
/// (the player-store rule; a refused write retries on the next flush).
fn save_network_store(host: &dyn ServerHost) {
    let Ok(path) = ConfigPath::new(NETWORKS_STORE_FILE) else {
        return;
    };
    let records = NETWORK_CREATIONS
        .lock()
        .expect("the network-store lock is held for one write")
        .clone();
    let _ = host
        .world_data_files()
        .write(&path, format_network_store(&records).as_bytes());
}

/// Replace this world's creation records, never merged (the
/// player-store rule), FIFO-evicting the oldest past the cap.
fn replace_network_creations(records: Vec<NetworkCreation>) {
    let mut table = NETWORK_CREATIONS
        .lock()
        .expect("the network-store lock is held for one load");
    *table = records;
    while table.len() > NETWORKS_CAP {
        table.remove(0);
    }
}

/// The creation record for `network`, if one exists.
fn network_creation(network: i32) -> Option<NetworkCreation> {
    NETWORK_CREATIONS
        .lock()
        .expect("the network-store lock is held for one read")
        .iter()
        .find(|r| r.network == network)
        .cloned()
}

/// Record a creation (first wins: an existing record is returned
/// unchanged), FIFO-evicting the oldest past the cap. Returns
/// whether a record was added.
fn note_network_creation(record: NetworkCreation) -> bool {
    let mut table = NETWORK_CREATIONS
        .lock()
        .expect("the network-store lock is held for one write");
    if table.iter().any(|r| r.network == record.network) {
        return false;
    }
    table.push(record);
    while table.len() > NETWORKS_CAP {
        table.remove(0);
    }
    true
}

/// How many creation records `owner` owns (the cap's count,
/// `FluxNetworkData.java:120`).
fn owned_creations(owner: u128) -> usize {
    owned_network_count(
        &NETWORK_CREATIONS
            .lock()
            .expect("the network-store lock is held for one read"),
        owner,
    )
}

/// The persisted security records' file (slice 31), the same world-data
/// route as `networks.tsv`: `<save>/horizon-mod-data/fluxnetworks/
/// security.tsv`, one `<id>\t<security>\t<password|->\t<members|->` line per
/// network. Upstream keeps the same fields in the level SavedData
/// (`ServerFluxNetwork.writeCustomTag`); the owner stays in the creation
/// record, as upstream's member map keeps it as OWNER.
const SECURITY_STORE_FILE: &str = "security.tsv";

/// Security-record bound, the network store's FIFO shape: past the cap the
/// oldest record is evicted and that network reads as public again (the
/// default), exactly as a forgotten creation record reads as a new id.
const SECURITY_CAP: usize = 4096;

static NETWORK_SECURITIES: Mutex<Vec<(i32, NetworkSecurity)>> = Mutex::new(Vec::new());

/// One network's access record, or the public default (a never-touched id).
fn network_security(network: i32) -> NetworkSecurity {
    NETWORK_SECURITIES
        .lock()
        .expect("the security-store lock is held for one read")
        .iter()
        .find(|(id, _)| *id == network)
        .map_or_else(NetworkSecurity::default, |(_, record)| record.clone())
}

/// Replace one network's security record (creating the store entry,
/// FIFO-evicting the oldest past the cap).
fn store_network_security(network: i32, record: NetworkSecurity) {
    let mut store = NETWORK_SECURITIES
        .lock()
        .expect("the security-store lock is held for one write");
    if let Some((_, live)) = store.iter_mut().find(|(id, _)| *id == network) {
        *live = record;
        return;
    }
    if store.len() >= SECURITY_CAP {
        store.remove(0);
    }
    store.push((network, record));
}

/// The whole security table as a network-ordered map, for the store file.
fn security_snapshot() -> BTreeMap<i32, NetworkSecurity> {
    NETWORK_SECURITIES
        .lock()
        .expect("the security-store lock is held for one snapshot")
        .iter()
        .cloned()
        .collect()
}

/// Replace the security table with a loaded store's records, dropping the
/// oldest beyond the cap exactly as live writes evict.
fn replace_security_records(records: BTreeMap<i32, NetworkSecurity>) {
    let mut table = NETWORK_SECURITIES
        .lock()
        .expect("the security-store lock is held for one replace");
    table.clear();
    table.extend(records);
    while table.len() > SECURITY_CAP {
        table.remove(0);
    }
}

/// Load this world's persisted security records. A missing, unreadable or
/// malformed file is an empty table (every network public), never a failed
/// world open (the player store's rule).
fn load_security_store(host: &dyn ServerHost) -> BTreeMap<i32, NetworkSecurity> {
    let Ok(path) = ConfigPath::new(SECURITY_STORE_FILE) else {
        return BTreeMap::new();
    };
    match host.world_data_files().read(&path) {
        Ok(bytes) => parse_security_store(&String::from_utf8_lossy(&bytes)),
        Err(_) => BTreeMap::new(),
    }
}

/// Write the security table to this world's store file at once (the
/// player-store rule: a refused write retries on the next flush).
fn save_security_store(host: &dyn ServerHost) {
    let Ok(path) = ConfigPath::new(SECURITY_STORE_FILE) else {
        return;
    };
    let _ = host.world_data_files().write(
        &path,
        format_security_store(&security_snapshot()).as_bytes(),
    );
}

/// Per-player wireless settings (`FluxPlayerData`'s stand-in): what network
/// a player draws from and which slot classes are on, keyed by player UUID.
/// Persisted per world since slice 8 (below), and FIFO-bounded like the
/// limiter: a forgotten player simply charges nothing until they set it
/// again.
const WIRELESS_CAP: usize = 256;

/// The persisted settings' file inside the save's mod-data folder
/// (`<save>/horizon-mod-data/fluxnetworks/wireless.tsv`, the host's
/// per-world file service — solcarrot's `foods.tsv` route). Upstream
/// rides the player attachment instead; the bytes and lifetime match:
/// keyed by UUID, loaded when the world opens, written on every change.
const WIRELESS_STORE_FILE: &str = "wireless.tsv";

static WIRELESS_SETTINGS: Mutex<Vec<(u128, WirelessSetting)>> = Mutex::new(Vec::new());

fn wireless_setting(player: u128) -> WirelessSetting {
    WIRELESS_SETTINGS
        .lock()
        .expect("the wireless lock is held for one read")
        .iter()
        .find(|(uuid, _)| *uuid == player)
        .map_or_else(WirelessSetting::default, |(_, setting)| *setting)
}

fn set_wireless(player: u128, setting: WirelessSetting) {
    let mut settings = WIRELESS_SETTINGS
        .lock()
        .expect("the wireless lock is held for one write");
    if let Some((_, stored)) = settings.iter_mut().find(|(uuid, _)| *uuid == player) {
        *stored = setting;
        return;
    }
    if settings.len() >= WIRELESS_CAP {
        settings.remove(0);
    }
    settings.push((player, setting));
}

/// The whole wireless table as a UUID-ordered map, for the store file.
fn wireless_snapshot() -> BTreeMap<u128, WirelessSetting> {
    WIRELESS_SETTINGS
        .lock()
        .expect("the wireless lock is held for one snapshot")
        .iter()
        .copied()
        .collect()
}

/// Replace the wireless table with a loaded store's settings (UUID order),
/// dropping the oldest beyond the cap exactly as live writes evict.
fn replace_wireless_settings(settings: BTreeMap<u128, WirelessSetting>) {
    let mut table = WIRELESS_SETTINGS
        .lock()
        .expect("the wireless lock is held for one replace");
    table.clear();
    table.extend(settings);
    while table.len() > WIRELESS_CAP {
        table.remove(0);
    }
}

/// Load this world's persisted wireless settings. A missing, unreadable
/// or malformed file is an empty table, never a failed world open
/// (solcarrot's store rule).
fn load_wireless_store(host: &dyn ServerHost) -> BTreeMap<u128, WirelessSetting> {
    let Ok(path) = ConfigPath::new(WIRELESS_STORE_FILE) else {
        return BTreeMap::new();
    };
    match host.world_data_files().read(&path) {
        Ok(bytes) => parse_wireless_store(&String::from_utf8_lossy(&bytes)),
        Err(_) => BTreeMap::new(),
    }
}

/// Write the wireless table to this world's store file, replacing its
/// bytes at once. A refused write (no world open any more) keeps the
/// in-memory table; the next flush retries (solcarrot's store rule).
fn save_wireless_store(host: &dyn ServerHost) {
    let Ok(path) = ConfigPath::new(WIRELESS_STORE_FILE) else {
        return;
    };
    let _ = host.world_data_files().write(
        &path,
        format_wireless_store(&wireless_snapshot()).as_bytes(),
    );
}

// ---- slice 9: the `[blacklist]` config (`FluxConfig` → `EnergyUtils.reloadBlacklist`) -------
//
// Upstream registers a NeoForge SERVER config (`fluxnetworks-server.toml`:
// the world's `serverconfig/` copy when present, else `config/`), written
// with its defaults when missing and re-read on disk change. At this pin
// that is `register_configs` (Server kind) + `config_loading` /
// `config_reloading` — the crashutilities route. The parsed lists gate the
// neighbour scans exactly where upstream's `EnergyUtils.getConnector`
// returns null: block ids beside a plug or point, item ids a controller
// would charge wirelessly.

/// This mod's id as the config events name it (`ConfigFile.mod_id`).
const MOD_ID: &str = "fluxnetworks";
/// The most blacklist entries kept (upstream's set is unbounded; a config
/// naming more is a typo farm — the first entries are the ones that load).
const BLACKLIST_CAP: usize = 1024;

/// The live registered server config (slice 10: `[general]` press switch
/// plus the slice-9 `[blacklist]` lists, one file; slice 11 adds the
/// `[energy]` limits; slice 13 adds `[networks]`). It starts press-on
/// with empty lists — a `vec!` cannot build the phantom default in a
/// static — and the upstream `[energy]`/`[networks]`/`[general]`
/// defaults, and `config_loading` replaces it before any tick can read
/// it, exactly as slice 9's empty table was replaced (slice 9's
/// deviation 5; the scalar defaults need no load to be correct).
static SERVER_CONFIG: Mutex<ServerConfig> = Mutex::new(ServerConfig {
    enable_flux_recipe: true,
    enable_chunk_loading: true,
    blacklist: BlacklistConfig {
        blocks: Vec::new(),
        items: Vec::new(),
    },
    energy: EnergyConfig::defaults(),
    networks: NetworksConfig::defaults(),
});

fn server_config_snapshot() -> ServerConfig {
    SERVER_CONFIG
        .lock()
        .expect("the server config lock is held for one snapshot")
        .clone()
}

fn blacklist_snapshot() -> BlacklistConfig {
    server_config_snapshot().blacklist
}

/// Replace the live server config with a loaded file's, bounded.
fn replace_server_config(mut config: ServerConfig) {
    config.blacklist.blocks.truncate(BLACKLIST_CAP);
    config.blacklist.items.truncate(BLACKLIST_CAP);
    *SERVER_CONFIG
        .lock()
        .expect("the server config lock is held for one replace") = config;
}

/// Parse one registered config's text and make it live (upstream's
/// `Server.load()` — `enableFluxRecipe` plus `reloadBlacklist` — on every
/// config load and reload).
fn apply_server_config_text(text: &str) {
    replace_server_config(parse_server_config(text));
}

/// Whether the block at `pos` is on the block blacklist: upstream's
/// `getConnector` refusal, read from the block id at the neighbour.
fn block_is_blacklisted(
    config: &BlacklistConfig,
    host: &dyn ServerHost,
    level: LevelRef,
    pos: [i32; 3],
) -> bool {
    block_at(host, level, pos).is_some_and(|block| block_blacklisted(config, &block))
}

/// Whether the stack at `place` is on the item blacklist (the controller's
/// wireless gate). A place with no readable stack blacklists nothing.
fn item_is_blacklisted(
    config: &BlacklistConfig,
    host: &mut dyn ServerHost,
    place: &ItemPlace,
) -> bool {
    place
        .stack(host)
        .is_some_and(|stack| item_blacklisted(config, &stack.item().id(&*host)))
}

/// A controller's last sampled wireless demand (`mDesired`), held between
/// samples as upstream holds it, keyed by level and position.
static CONTROLLER_DESIRED: Mutex<BoundedLimiter<(LevelRef, [i32; 3])>> = Mutex::new(BoundedMap {
    entries: Vec::new(),
});

/// The controllers the last network pass saw, per level:
/// `(level, pos, network, limit)`. The send leg in `player_tick_post`
/// reads it to find the controllers a joined player draws from; the pass
/// rebuilds its level's entries every run.
type ControllerAt = (LevelRef, [i32; 3], i32, i32);

static CONTROLLER_REGISTRY: Mutex<Vec<ControllerAt>> = Mutex::new(Vec::new());

fn queue(level: LevelRef, pos: [i32; 3]) {
    let mut queue = QUEUE.lock().expect("the queue lock is held for one push");
    if !queue
        .iter()
        .any(|(queued, at)| *queued == level && *at == pos)
    {
        queue.push((level, pos));
    }
}

/// Slice 12: this mod's chunk-ticket controller (upstream's
/// `FluxChunkLoading.CONTROLLER`, the NeoForge `TicketController`
/// `fluxnetworks:device` at `FluxChunkLoading.java:11`), resolved once in
/// `register` and kept here because a hook gets no registrar. It registers
/// with a validator, so `validate_tickets` runs when a level loads its
/// saved tickets (upstream's `LoadingValidationCallback`).
static TICKETS: OnceLock<TicketController> = OnceLock::new();

/// The device positions whose chunk this mod currently holds with a
/// ticket of [`TICKETS`], per level. The level pass reconciles it every
/// tick against the devices it actually saw (slice 12): a position that
/// stops qualifying — unlinked, turned into a storage's chunk-mate only,
/// broken, or released by the global key going false — is released at
/// that pass, which is this pin's route to upstream's
/// `setRemoved`-releases-its-ticket (`TileFluxDevice.java:112-125`).
static HELD_CHUNKS: Mutex<Vec<(LevelRef, [i32; 3])>> = Mutex::new(Vec::new());

/// The chunk `[x, z]` holding block `pos` (floor division, so negative
/// coordinates land in the chunk that contains them).
fn chunk_of(pos: [i32; 3]) -> [i32; 2] {
    [pos[0].div_euclid(16), pos[2].div_euclid(16)]
}

/// Plan one pass's ticket changes: the member positions that must newly
/// hold their chunk, and the held positions that must let go. A member
/// holds when [`keeps_chunk_loaded`] says so under the live key; a held
/// position no longer among the qualifying members (broken, unlinked, or
/// the key off) is released. Pure, so the glue test pins the shape.
fn plan_chunk_holds(
    members: &[([i32; 3], Device)],
    held: &[[i32; 3]],
    enable_chunk_loading: bool,
) -> (Vec<[i32; 3]>, Vec<[i32; 3]>) {
    let desired: Vec<[i32; 3]> = members
        .iter()
        .filter(|(_, device)| keeps_chunk_loaded(device.kind, device.network, enable_chunk_loading))
        .map(|(pos, _)| *pos)
        .collect();
    let hold = desired
        .iter()
        .filter(|pos| !held.contains(pos))
        .copied()
        .collect();
    let release = held
        .iter()
        .filter(|pos| !desired.contains(pos))
        .copied()
        .collect();
    (hold, release)
}

/// Set (or clear) this mod's ticket on `pos`'s chunk, upstream's
/// `forceChunk(level, pos, cx, cz, forced, true)` — forced natural
/// spawning included, as both upstream call sites pass `true`
/// (`TileFluxDevice.java:119-120,361-362`).
fn set_chunk_ticket(
    host: &mut dyn ServerHost,
    level: LevelRef,
    controller: TicketController,
    pos: [i32; 3],
    forced: bool,
) {
    if let Some(chunk) = level.chunk_ref(host, chunk_of(pos)) {
        chunk.set_mod_forced(host, controller, TicketOwner::Block(pos), forced, true);
    }
}

/// Reconcile this level's tickets with the devices the pass saw: hold
/// every qualifying member's chunk, release every held position that no
/// longer qualifies. Runs at `level_tick_post`, inside the hook the
/// ticket setter requires, over devices whose tick already queued them.
fn reconcile_chunk_tickets(
    host: &mut dyn ServerHost,
    level: LevelRef,
    members: &[([i32; 3], Device)],
) {
    let Some(controller) = TICKETS.get().copied() else {
        return;
    };
    let mine: Vec<[i32; 3]> = {
        let held = HELD_CHUNKS
            .lock()
            .expect("the held-chunks lock is held for one read");
        held.iter()
            .filter(|(held_level, _)| *held_level == level)
            .map(|(_, pos)| *pos)
            .collect()
    };
    if members.is_empty() && mine.is_empty() {
        return;
    }
    let enabled = server_config_snapshot().enable_chunk_loading;
    let (hold, release) = plan_chunk_holds(members, &mine, enabled);
    {
        let mut held = HELD_CHUNKS
            .lock()
            .expect("the held-chunks lock is held for one write");
        held.retain(|(held_level, pos)| *held_level != level || !release.contains(pos));
        for pos in &hold {
            held.push((level, *pos));
        }
    }
    for pos in release {
        set_chunk_ticket(host, level, controller, pos, false);
    }
    for pos in hold {
        set_chunk_ticket(host, level, controller, pos, true);
    }
}

/// The seven usages `/fluxnetworks` declares. Four are administrative: each reads or writes a
/// device at coordinates the caller chooses, so they are operator diagnostics (level 2), not
/// gameplay. Upstream's own control surface is its configurator GUI, which is not ported.
/// `wireless` sets only the caller's own wireless network/mode (upstream's
/// client packet), and the self form of `superadmin` toggles only the caller's
/// own flag (upstream's command self-branch and GUI packet), so both are
/// self-service at level 0 — the handler enforces who may toggle. The
/// set-others form of `superadmin` names another player, so it registers
/// behind the dispatcher at level 3 (upstream's body gate for others is
/// `hasPermission(3)`, `FluxCommands.java:48`).
fn declare_commands(commands: &mut Vec<Command>) {
    commands.push(Command::op("fluxnetworks info <pos:block_pos>", 2));
    commands.push(Command::op(
        "fluxnetworks energy <amount:integer> <pos:block_pos>",
        2,
    ));
    commands.push(Command::op(
        "fluxnetworks network <id:integer> <pos:block_pos>",
        2,
    ));
    // Slice 31: the optional password of upstream's join request
    // (`Messages.java:407-430`); the same usage with the target's password.
    commands.push(Command::op(
        "fluxnetworks network <id:integer> <pos:block_pos> <password:word>",
        2,
    ));
    commands.push(Command::op(
        "fluxnetworks priority <priority:integer> <pos:block_pos>",
        2,
    ));
    commands.push(Command::op(
        "fluxnetworks surge <enable:word> <pos:block_pos>",
        2,
    ));
    commands.push(Command::new(
        "fluxnetworks wireless <network:integer> <mode:integer>",
    ));
    commands.push(Command::new("fluxnetworks superadmin <enable:word>"));
    commands.push(Command::op(
        "fluxnetworks superadmin <target:word> <enable:word>",
        3,
    ));
    // Slice 31: the member and security edits upstream does in its GUI. Both
    // are self-service registrations whose handler answers for the network's
    // access level (canEdit for an edit, owner for an admin change), exactly
    // as the wireless command enforces its own rule.
    commands.push(Command::new(
        "fluxnetworks member <network:integer> <target:word> <level:word>",
    ));
    commands.push(Command::new(
        "fluxnetworks security <network:integer> <level:word> <password:word>",
    ));
    commands.push(Command::new(
        "fluxnetworks security <network:integer> <level:word>",
    ));
}

/// The mod has no settings; the only state is the two per-world tables above.
#[derive(Default)]
struct Mod;

#[mod_api::horizon_mod]
impl Hooks for Mod {
    /// Declare the five devices' block entity types and energy buffers. A type is declared per
    /// block so the entity's id is the block's id, as the retired `block_entity` hook made it.
    ///
    /// The "creating flux" mechanic's keys are resolved here too: a hook gets no registrar, and a
    /// name lookup is a registration-time act.
    fn register(&self, r: &mut dyn Registrar, _cx: &RegistrationContext) {
        let keys = CreationKeys {
            flux_dust: r.item_key(FLUX_DUST),
            air: r.block_key("minecraft:air"),
            cobblestone: r.block_key("minecraft:cobblestone"),
            obsidian: r.block_key(OBSIDIAN),
            lava: r.particle_key("minecraft:lava"),
        };
        let _ = CREATION_KEYS.set(keys);
        let _ = WATER_KEY.set(r.fluid_key("minecraft:water"));
        // Slice 12: this mod's chunk-ticket controller (upstream's
        // `fluxnetworks:device`, `FluxChunkLoading.java:11`). The bare
        // name takes this mod's namespace; `validates` asks for
        // `validate_tickets` when a level loads the saved tickets.
        let _ = TICKETS.set(r.register_ticket_controller("device", true));
        // Slice 3: the two custom crafting kinds. Registering them under this mod's own
        // namespace reads the eight `flux_storage_recipe` / `config_wipe_recipe` files as
        // this mod's recipes instead of refusing them as an unknown type; the item ids
        // they may name are resolved once, because a craft-time match takes no host.
        let recipe_keys = RecipeKeys {
            keys: RECIPE_ITEMS
                .iter()
                .map(|id| (*id, r.item_key(id)))
                .collect(),
        };
        let _ = DEVICE_ITEMS.set(recipe_keys.clone());
        r.register_crafting_recipe_serializer(
            STORAGE_KIND,
            StorageKind {
                keys: recipe_keys.clone(),
            },
        );
        r.register_crafting_recipe_serializer(WIPE_KIND, WipeKind { keys: recipe_keys });
        for (block, _, _) in DEVICES {
            let block_key = r.block_key(block);
            // The placement hook's item: a player placing a device becomes its
            // owner (upstream `setPlacedBy` -> `setOwnerUUID`).
            let item = r.item_key(block);
            r.item_part(item, DeviceItemPart);
            // Slices 20-21: every device's energy buffer is dynamic
            // (live `[energy]` seeds through `block_entity_capability`);
            // no frozen `block_energy` declarations remain in the loop.
            let kind = r.block_entity_type(block).blocks(&[block]).build();
            // The type was declared on the line above; a refusal here is a programming error.
            r.block_entity_part(&kind, DevicePart)
                .expect("a block entity type this mod declares takes its own part");
            // Slice 50: the device menu (upstream FluxMenu's analogue): one item
            // cell held by the block entity, no automation face reaches it, and
            // the content menu type the cell's menu is.
            r.block_container(&block_key, device_container());
            // Slice 55: the cell is carried by the drop, not scattered beside it
            // (`Containers.dropContents` would otherwise drop it twice).
            r.block_container_keeps_contents(&block_key);
            if block == PLUG {
                r.block_entity_capability(&ENERGY, &kind, |_, _, _, offer| {
                    // The handler re-checks liveness per call (`DynamicPlugEnergy::entity`):
                    // a ticking, unloaded or other-level block entity answers nothing, as
                    // the declaration route refuses it.
                    offer.offer(|_, side| {
                        Box::new(DynamicPlugEnergy { side }) as Box<dyn EnergyHandler>
                    });
                });
            } else {
                r.block_entity_capability(&ENERGY, &kind, move |_, _, _, offer| {
                    offer.offer(move |_, side| {
                        Box::new(DynamicDeviceEnergy { side, block }) as Box<dyn EnergyHandler>
                    });
                });
            }
        }
        // Slice 5: the controller's block entity type — declared per block like the
        // devices', so its payload `id` is its block id. Slice 6: it also declares
        // its wireless demand buffer (`block_energy`, upstream keeps the same
        // buffer internal) and ticks, so it queues for the network pass as a
        // point consumer.
        let controller_block = r.block_key(CONTROLLER);
        let controller_item = r.item_key(CONTROLLER);
        r.item_part(controller_item, DeviceItemPart);
        // Slice 21: the controller's demand buffer is dynamic too
        // (live seeded defaultLimit pair; the cycle reads the same
        // BE `energy` int, so demand accounting is unchanged).
        let controller_kind = r
            .block_entity_type(CONTROLLER)
            .blocks(&[CONTROLLER])
            .build();
        r.block_entity_part(&controller_kind, ControllerPart)
            .expect("a block entity type this mod declares takes its own part");
        // Slice 50: the controller opens the same device menu, as upstream's
        // FluxMenu serves every TileFluxDevice, the controller included.
        r.block_container(&controller_block, device_container());
        r.block_container_keeps_contents(&controller_block);
        r.menu_part(DEVICE_MENU, DeviceMenuPart);
        r.block_entity_capability(&ENERGY, &controller_kind, |_, _, _, offer| {
            offer.offer(|_, side| {
                Box::new(DynamicDeviceEnergy {
                    side,
                    block: CONTROLLER,
                }) as Box<dyn EnergyHandler>
            });
        });
        // Slice 6: the three storage items answer `ITEM_ENERGY` over their
        // payload energy (the gate's deviation) — the chargeable stacks the
        // controller's send path fills, generic over any answering item.
        for block in [BASIC_STORAGE, HERCULEAN_STORAGE, GARGANTUAN_STORAGE] {
            // Slice 19: only the transfer is captured here (register
            // time, before the server config loads — upstream's
            // singleton handlers likewise capture it at
            // construction); the capacity is read live per call.
            if let Some((_capacity, max_insert, max_extract)) = storage_item_buffer(block) {
                r.item_capability(&ITEM_ENERGY, block, move |_, place| {
                    Some(Box::new(StorageEnergy::new(
                        place.clone(),
                        block,
                        max_insert,
                        max_extract,
                    )) as Box<dyn EnergyHandler>)
                });
            }
        }
    }

    /// Before content loads: register the two component ids the crafting kinds carry, so a
    /// stack's `fluxnetworks:stored_energy` / `fluxnetworks:device_config` is a known,
    /// networked component.
    fn component_types(&self, _context: &RegistrationContext, event: &mut ComponentTypesEvent<'_>) {
        for id in [STORED_ENERGY_COMPONENT, DEVICE_CONFIG_COMPONENT] {
            if !event.types.iter().any(|known| known == id) {
                event.types.push(id.to_owned());
            }
        }
    }

    /// Slice 9/10: register the server config as upstream's SERVER config
    /// (`config/fluxnetworks-server.toml`, or the world's `serverconfig/`
    /// copy): the `[general]` press switch above the `[blacklist]` lists,
    /// written with the upstream defaults when the file is missing.
    fn register_configs(&self, _host: HostSide, event: &mut RegisterConfigsEvent<'_>) {
        let default = format_server_config(&ServerConfig::default());
        event
            .configs
            .push(Config::new(MOD_ID, ConfigKind::Server, &default));
    }

    /// The registered config was read: ours is the only one this mod parses
    /// (every mod hears every config, so the id is checked).
    fn config_loading(&self, _host: HostSide, event: &mut ConfigLoadingEvent<'_>) {
        if event.config.mod_id == MOD_ID {
            apply_server_config_text(&event.config.text);
        }
    }

    /// The config file changed on disk: re-read it (upstream's
    /// `ModConfigEvent.Reloading` → `FluxConfig.reload` → `Server.load()`,
    /// press switch and `reloadBlacklist` together).
    fn config_reloading(&self, _host: HostSide, event: &mut ConfigReloadingEvent<'_>) {
        if event.config.mod_id == MOD_ID {
            apply_server_config_text(&event.config.text);
        }
    }

    /// Slice 12: a level loaded this controller's saved tickets
    /// (upstream's `FluxChunkLoading.forceloadChunks`,
    /// `FluxChunkLoading.java:13-38`): while `enableChunkLoading` is off
    /// every ticket goes; otherwise a ticket stays only while its owner
    /// position still holds a device that qualifies under the same rule
    /// the level pass applies.
    fn validate_tickets(&self, host: &mut dyn ServerHost, event: &mut ValidateTicketsEvent<'_>) {
        if TICKETS
            .get()
            .is_some_and(|controller| *controller != event.controller)
        {
            return;
        }
        let enabled = server_config_snapshot().enable_chunk_loading;
        let level = host.level(event.dimension);
        let blocks: Vec<[i32; 3]> = event
            .validation
            .block_tickets()
            .into_iter()
            .map(|(pos, _set)| pos)
            .collect();
        for pos in blocks {
            let keep = enabled
                && level.is_some_and(|level| {
                    member_at(host, level, pos)
                        .is_some_and(|device| keeps_chunk_loaded(device.kind, device.network, true))
                });
            if !keep {
                event.validation.remove_block_tickets(pos);
            }
        }
    }

    /// The merged tags were (re)published: the upgrade recipes' tag cells ask them at
    /// craft time, when no host is available, so keep their members here.
    fn tags_updated(&self, host: HostSide, _event: &mut TagsUpdatedEvent) {
        match host {
            HostSide::Server(host) => refresh_recipe_tags(host),
            HostSide::Client(host) => refresh_recipe_tags(host),
        }
    }

    /// `/fluxnetworks info|energy|network|priority` (upstream's configurator, as commands).
    /// `/fluxnetworks info|energy|network|priority`: operator-only diagnostics (level 2).
    fn register_commands(&self, _host: &mut dyn ServerHost, event: &mut RegisterCommandsEvent<'_>) {
        declare_commands(event.commands);
    }

    /// A click on a device (or the controller) opens its menu
    /// (`device_right_click`): the pin's plain-click path opens no native mod
    /// block menu, so the mod asks for its own, as a chest's `getMenuProvider`
    /// would.
    fn right_click_block(
        &self,
        host: HostSide<'_>,
        event: &mut mod_api::RightClickBlockEvent<'_>,
    ) -> Flow {
        device_right_click(host, event)
    }

    /// The `/fluxnetworks` bodies.
    fn run_mod_command(
        &self,
        host: &mut dyn ServerHost,
        event: &mut RunModCommandEvent<'_>,
    ) -> Flow {
        let Some(subcommand) = subcommand(&event.command.literals) else {
            return Flow::Continue;
        };
        let Some(level) = level_of(host, event.command) else {
            feedback(host, NO_DEVICE);
            return Flow::Cancel;
        };
        match subcommand {
            Subcommand::Info => {
                let Some(pos) = position_argument(event.command.argument("pos")) else {
                    feedback(host, "Usage: /fluxnetworks info <x> <y> <z>");
                    return Flow::Cancel;
                };
                if !may_use_device(host, level, pos) {
                    feedback(host, ACCESS_DENIED);
                    return Flow::Cancel;
                }
                let line = readout(host, level, pos);
                feedback(host, &line);
            }
            Subcommand::Energy => {
                let Some(pos) = position_argument(event.command.argument("pos")) else {
                    feedback(host, "Usage: /fluxnetworks energy <amount> <x> <y> <z>");
                    return Flow::Cancel;
                };
                if !may_use_device(host, level, pos) {
                    feedback(host, ACCESS_DENIED);
                    return Flow::Cancel;
                }
                let Some(amount) = integer_argument(event.command.argument("amount")) else {
                    feedback(host, "The amount must be a whole number of FE.");
                    return Flow::Cancel;
                };
                match set_energy(host, level, pos, amount) {
                    Some(after) => feedback(host, &format!("Energy set to {after} FE.")),
                    None => feedback(host, NO_DEVICE),
                }
            }
            Subcommand::Network => {
                let Some(pos) = position_argument(event.command.argument("pos")) else {
                    feedback(host, "Usage: /fluxnetworks network <id> <x> <y> <z>");
                    return Flow::Cancel;
                };
                let Some(id) = integer_argument(event.command.argument("id")) else {
                    feedback(host, "The network id must be a whole number.");
                    return Flow::Cancel;
                };
                // Slice 31: upstream checks the device (canPlayerAccess) and
                // then the target network (canPlayerAccess with the password)
                // before it connects (`Messages.java:395-430`).
                if !may_use_device(host, level, pos) {
                    feedback(host, ACCESS_DENIED);
                    return Flow::Cancel;
                }
                let password = word_argument(event.command.argument("password")).unwrap_or("");
                if id != INVALID_NETWORK {
                    let owner = network_creation(id).and_then(|record| record.owner);
                    let security = network_security(id);
                    let verdict = match acting_security(host) {
                        None => JoinAccess::Allowed,
                        Some((uuid, super_admin)) => {
                            join_access(owner, &security, uuid, password, super_admin)
                        }
                    };
                    match verdict {
                        JoinAccess::Allowed => {}
                        JoinAccess::PasswordRequired => {
                            feedback(host, &format!("Network {id} requires a password."));
                            return Flow::Cancel;
                        }
                        JoinAccess::WrongPassword => {
                            feedback(host, "The password is invalid");
                            return Flow::Cancel;
                        }
                    }
                }
                // `[networks]` cap (slice 13): upstream counts owned
                // networks at creation (`FluxNetworkData.java:112-124`);
                // this port has no network records, so its join command
                // is the creation surface and a new id is refused once
                // the acting player's joined set reaches
                // `maximumPerPlayer`. Super admins bypass (slice 14):
                // the persisted flag, as upstream reads it
                // (`FluxPlayerData.java:62-67`) — the permission level
                // only gates activating the flag, never bypasses live.
                if member_at(host, level, pos).is_none() {
                    feedback(host, NO_DEVICE);
                    return Flow::Cancel;
                }
                // Slice 18: the cap counts networks this player
                // CREATED (`FluxNetworkData.java:112-124` counts
                // records owned by the creator), recorded at this
                // port's creation moment — the first assignment of
                // the id. Assigning to an id with a record is a join
                // of an existing network and is never capped. A
                // refused creation writes no record and moves no
                // device (the early return below).
                if id != INVALID_NETWORK
                    && let Some(player) = host.players().acting_player()
                {
                    let config = server_config_snapshot();
                    let super_admin = is_player_super_admin(
                        config.networks.enable_super_admin,
                        player_record(player.uuid()).super_admin,
                    );
                    if !may_create_network(
                        config.networks.maximum_per_player,
                        super_admin,
                        network_creation(id).is_some(),
                        owned_creations(player.uuid()),
                    ) {
                        feedback(
                            host,
                            &network_refusal_line(id, config.networks.maximum_per_player),
                        );
                        return Flow::Cancel;
                    }
                }
                let already_joined = device_network(host, level, pos) == Some(id);
                if re_set_device_owner_on_join(host, level, pos, id, already_joined)
                    && set_device_int(host, level, pos, "network_id", id)
                {
                    if id != INVALID_NETWORK {
                        if let Some(player) = host.players().acting_player() {
                            if note_joined_network(player.uuid(), id) {
                                // Persist at once (slice 14): the joined set
                                // must survive a relaunch, as the wireless
                                // setting does (slice 8).
                                save_player_store(&*host);
                            }
                            if note_network_creation(NetworkCreation {
                                network: id,
                                owner: Some(player.uuid()),
                            }) {
                                // Persist at once (slice 18): the creation
                                // record is in the save before the reply.
                                save_network_store(&*host);
                            }
                        } else if note_network_creation(NetworkCreation {
                            network: id,
                            owner: None,
                        }) {
                            // A console assignment also creates the record
                            // (owned by nobody; upstream creation always
                            // comes from a player packet).
                            save_network_store(&*host);
                        }
                    }
                    // Membership is an input to the connection rule and its
                    // write fires no neighbour change (slice 25): queue this
                    // device and its neighbours for a recompute.
                    queue_connection_dirty(level, pos);
                    feedback(host, &format!("Network id set to {id}."));
                } else {
                    feedback(host, NO_DEVICE);
                }
            }
            Subcommand::Priority => {
                let Some(pos) = position_argument(event.command.argument("pos")) else {
                    feedback(host, "Usage: /fluxnetworks priority <priority> <x> <y> <z>");
                    return Flow::Cancel;
                };
                if !may_use_device(host, level, pos) {
                    feedback(host, ACCESS_DENIED);
                    return Flow::Cancel;
                }
                let Some(priority) = integer_argument(event.command.argument("priority")) else {
                    feedback(host, "The priority must be a whole number.");
                    return Flow::Cancel;
                };
                if set_device_int(host, level, pos, "priority", clamp_priority(priority)) {
                    feedback(host, &format!("Priority set to {priority}."));
                } else {
                    feedback(host, NO_DEVICE);
                }
            }
            Subcommand::Surge => {
                // Upstream toggles surge mode in its configurator; this is the
                // port's command surface for the same saved byte.
                let Some(pos) = position_argument(event.command.argument("pos")) else {
                    feedback(host, "Usage: /fluxnetworks surge <on|off> <x> <y> <z>");
                    return Flow::Cancel;
                };
                if !may_use_device(host, level, pos) {
                    feedback(host, ACCESS_DENIED);
                    return Flow::Cancel;
                }
                let Some(enabled) =
                    word_argument(event.command.argument("enable")).and_then(surge_toggle)
                else {
                    feedback(host, "Usage: /fluxnetworks surge <on|off> <x> <y> <z>");
                    return Flow::Cancel;
                };
                if set_device_flag(host, level, pos, enabled) {
                    feedback(
                        host,
                        &format!("Surge mode set to {}.", if enabled { "on" } else { "off" }),
                    );
                } else {
                    feedback(host, NO_DEVICE);
                }
            }
            Subcommand::Wireless => {
                let (Some(network), Some(mode)) = (
                    integer_argument(event.command.argument("network")),
                    integer_argument(event.command.argument("mode")),
                ) else {
                    feedback(host, "Usage: /fluxnetworks wireless <network> <mode>");
                    return Flow::Cancel;
                };
                let Some(player) = host.players().acting_player() else {
                    feedback(host, "Wireless settings are the player's own; use chat.");
                    return Flow::Cancel;
                };
                // Slice 32: upstream validates the requested network in
                // `onWirelessMode` (`Messages.java:642-675`): a valid network
                // needs a usable access level and a member entry, an unknown id
                // is allowed (the setting is cleared), and a rejected enabling
                // request is refused whole while a disabling one still stores
                // the mode and keeps the network.
                let current = wireless_setting(player.uuid());
                let config = server_config_snapshot();
                let super_admin = is_player_super_admin(
                    config.networks.enable_super_admin,
                    player_record(player.uuid()).super_admin,
                );
                let creation = network_creation(network);
                let rejected = wireless_rejected(
                    creation.is_some(),
                    creation.and_then(|record| record.owner),
                    &network_security(network),
                    player.uuid(),
                    super_admin,
                );
                let (setting, change) =
                    change_wireless(current, WirelessSetting { network, mode }, rejected);
                match change {
                    WirelessChange::Refused => feedback(host, ACCESS_DENIED),
                    WirelessChange::Applied | WirelessChange::ModeOnly => {
                        set_wireless(player.uuid(), setting);
                        // Persist at once (slice 8): the setting must survive a
                        // relaunch no command re-issues, as upstream's attachment
                        // survives with the player data.
                        save_wireless_store(&*host);
                        if change == WirelessChange::Applied {
                            feedback(
                                host,
                                &format!("Wireless charging set to network {network} mode {mode}."),
                            );
                        } else {
                            feedback(
                                host,
                                &format!(
                                    "Wireless charging mode set to {mode}; network {} kept.",
                                    setting.network
                                ),
                            );
                        }
                    }
                }
            }
            Subcommand::Superadmin => {
                // Upstream's `/fluxnetworks superadmin` (slice 14):
                // toggle the persisted flag, for the caller (the
                // command's self-branch and the GUI packet's rule) or,
                // behind the level-3 registration, for a named player
                // (the command's others-branch, `FluxCommands.java:48`).
                let Some(enable) =
                    word_argument(event.command.argument("enable")).and_then(|word| match word {
                        "on" | "true" | "1" => Some(true),
                        "off" | "false" | "0" => Some(false),
                        _ => None,
                    })
                else {
                    feedback(host, "Usage: /fluxnetworks superadmin [target] <on|off>");
                    return Flow::Cancel;
                };
                let config = server_config_snapshot();
                let acting = host.players().acting_player();
                let (target_uuid, target_level, is_self, source_level, target_player) =
                    match word_argument(event.command.argument("target")) {
                        None => {
                            let Some(player) = acting else {
                                feedback(
                                    host,
                                    "Super admin settings are the player's own; use chat.",
                                );
                                return Flow::Cancel;
                            };
                            let level = player.permission_level(&*host);
                            (player.uuid(), level, true, level, Some(player))
                        }
                        Some(name) => {
                            let Some(target) = host
                                .players()
                                .server_players()
                                .into_iter()
                                .find(|player| player.name(&*host).as_deref() == Some(name))
                            else {
                                feedback(host, &format!("No player named {name} is online."));
                                return Flow::Cancel;
                            };
                            let (source_uuid, source_level) = match acting {
                                // A console source has every permission
                                // upstream (`hasPermission`), so it
                                // reads as level 4 here.
                                Some(player) => {
                                    (Some(player.uuid()), player.permission_level(&*host))
                                }
                                None => (None, Some(4)),
                            };
                            let target_uuid = target.uuid();
                            (
                                target_uuid,
                                target.permission_level(&*host),
                                source_uuid == Some(target_uuid),
                                source_level,
                                Some(target),
                            )
                        }
                    };
                let current_flag = player_record(target_uuid).super_admin;
                if !may_set_super_admin(
                    current_flag,
                    config.networks.enable_super_admin,
                    config.networks.super_admin_required_permission,
                    target_level,
                    source_level,
                    is_self,
                ) {
                    let shown = target_level
                        .map_or_else(|| "unavailable".to_string(), |level| level.to_string());
                    feedback(
                        host,
                        &format!(
                            "Super admin status refused: permission level {shown} does not \
                             meet superAdminRequiredPermission {}.",
                            config.networks.super_admin_required_permission
                        ),
                    );
                    return Flow::Cancel;
                }
                let changed = set_super_admin_flag(target_uuid, enable);
                if let SuperadminReply::ToTarget(line) = superadmin_reply(changed, enable) {
                    // Persist at once (slice 14, the slice-8 route):
                    // the flag must survive a relaunch no command
                    // re-issues.
                    save_player_store(&*host);
                    // Slice 16: upstream announces the change to the
                    // TARGET player (`player.sendSystemMessage`,
                    // `FluxCommands.java:52-53`), not back to the
                    // command source. `PlayerRef::tell` is the pin's
                    // per-player system line (7ec3f5b
                    // `host/players.rs:918`); the source feedback is
                    // only the fallback when no target handle exists.
                    match target_player {
                        Some(player) => {
                            let _ = player.tell(host, Text::literal(line));
                        }
                        None => feedback(host, line),
                    }
                }
                // Slice 17: an unchanged set is silent — upstream's
                // `sendSystemMessage` sits inside the `setSuperAdmin`
                // success arm (`FluxCommands.java:49-53`), so no line
                // goes to the target, the source or anyone else. The
                // port's already-settled lines are dropped.
            }
            Subcommand::Member => {
                // Slice 31: upstream's member edits (the GUI's member tab,
                // enforced by `ServerFluxNetwork.changeMembership`,
                // `:255-330`): an edit needs canEdit, an ADMIN change needs
                // owner access, and the owner's own entry is immutable.
                let (Some(network), Some(target_word), Some(level_word)) = (
                    integer_argument(event.command.argument("network")),
                    word_argument(event.command.argument("target")),
                    word_argument(event.command.argument("level")),
                ) else {
                    feedback(host, MEMBER_USAGE);
                    return Flow::Cancel;
                };
                let action = match level_word {
                    "remove" => MemberAction::Remove,
                    word => match AccessLevel::from_word(word) {
                        Some(level) => MemberAction::Set(level),
                        None => {
                            feedback(host, MEMBER_USAGE);
                            return Flow::Cancel;
                        }
                    },
                };
                // The target must be online, as upstream's member packet
                // requires (`ServerFluxNetwork.java:270-277`).
                let Some(target_uuid) = host
                    .players()
                    .server_players()
                    .into_iter()
                    .find(|player| player.name(&*host).as_deref() == Some(target_word))
                    .map(|player| player.uuid())
                else {
                    feedback(host, &format!("No player named {target_word} is online."));
                    return Flow::Cancel;
                };
                let actor = acting_access(host, network).unwrap_or(AccessLevel::Owner);
                let owner = network_creation(network).and_then(|record| record.owner);
                let mut record = network_security(network);
                let outcome = change_member(&mut record, owner, actor, target_uuid, action);
                let line = match outcome {
                    MemberChange::Changed => {
                        let stored = record.member(target_uuid);
                        store_network_security(network, record);
                        save_security_store(&*host);
                        match stored {
                            Some(level) => format!(
                                "{target_word} is now a member of network {network} with {} access.",
                                level.word()
                            ),
                            None => {
                                format!("{target_word} is no longer a member of network {network}.")
                            }
                        }
                    }
                    MemberChange::Unchanged => match record.member(target_uuid) {
                        Some(level) => format!(
                            "{target_word} already has {} access on network {network}.",
                            level.word()
                        ),
                        None => format!("{target_word} is not a member of network {network}."),
                    },
                    MemberChange::NoAdmin => {
                        "The operation requires admin access to perform".to_string()
                    }
                    MemberChange::NoOwner => {
                        "The operation requires owner access to perform".to_string()
                    }
                    MemberChange::OwnerImmutable => {
                        "The network owner cannot be changed.".to_string()
                    }
                };
                feedback(host, &line);
            }
            Subcommand::Security => {
                // Slice 31: upstream's network edit packet
                // (`Messages.java:455-485`): canEdit, then the level and
                // (when given) the password.
                let (Some(network), Some(level_word)) = (
                    integer_argument(event.command.argument("network")),
                    word_argument(event.command.argument("level")),
                ) else {
                    feedback(host, SECURITY_USAGE);
                    return Flow::Cancel;
                };
                let Some(level) = SecurityLevel::from_word(level_word) else {
                    feedback(host, SECURITY_USAGE);
                    return Flow::Cancel;
                };
                let password = word_argument(event.command.argument("password"));
                let actor = acting_access(host, network).unwrap_or(AccessLevel::Owner);
                if !actor.can_edit() {
                    feedback(host, ACCESS_DENIED);
                    return Flow::Cancel;
                }
                let mut record = network_security(network);
                record.level = level;
                if let Some(password) = password {
                    if password.is_empty() {
                        feedback(host, "The password cannot be empty.");
                        return Flow::Cancel;
                    }
                    record.password = password.to_string();
                }
                store_network_security(network, record);
                save_security_store(&*host);
                feedback(
                    host,
                    &format!("Network {network} security set to {}.", level.name()),
                );
            }
        }
        Flow::Cancel
    }

    /// Upstream's `EventHandler.onPlayerInteract`: redstone lying between a bedrock (or flux
    /// block) base and an obsidian block becomes flux dust when the player left-clicks the
    /// obsidian. The click is cancelled — the obsidian is not mined — and the press collapses:
    /// the gap below becomes cobblestone or the obsidian, which has slid down one.
    fn left_click_block(&self, host: &mut dyn ServerHost, event: &mut LeftClickBlockEvent) -> Flow {
        // `general.enableFluxRecipe` (slice 10): upstream's early return
        // (`EventHandler.java:74`) — no cancellation, so the click is an
        // ordinary left-click and the redstone in the gap is untouched.
        if !server_config_snapshot().enable_flux_recipe {
            return Flow::Continue;
        }
        let Some(keys) = CREATION_KEYS.get() else {
            return Flow::Continue;
        };
        let Some(level) = level_in_place(host) else {
            return Flow::Continue;
        };
        // The base is two below the click: the gap between them holds the redstone.
        let base = [event.pos[0], event.pos[1].saturating_sub(2), event.pos[2]];
        let Some(base) = level.block(host, base) else {
            return Flow::Continue;
        };
        if !flux_creation_site(&event.state.block().id(host), &base.id(host)) {
            return Flow::Continue;
        }
        let at = [
            f64::from(event.pos[0]) + 0.5,
            f64::from(event.pos[1]),
            f64::from(event.pos[2]) + 0.5,
        ];

        // The three states the mechanic writes, resolved before any of them is used.
        let (air, cobblestone, obsidian) = {
            let states = host.block_states();
            let Ok(air) = BlockState::of(&states, keys.air, &[]) else {
                return Flow::Continue;
            };
            let Ok(cobblestone) = BlockState::of(&states, keys.cobblestone, &[]) else {
                return Flow::Continue;
            };
            let Ok(obsidian) = BlockState::of(&states, keys.obsidian, &[]) else {
                return Flow::Continue;
            };
            (air, cobblestone, obsidian)
        };

        // Only now is the redstone taken: the batch is gone either way, so nothing may be
        // consumed before every block the mechanic writes is known to be resolvable.
        let gap_pos = [event.pos[0], event.pos[1] - 1, event.pos[2]];
        let redstone = take_redstone(host, level, gap_pos);
        let dust = created_dust(redstone);
        if dust == 0 {
            return Flow::Continue;
        }
        // `level.removeBlock(pos, false)`: the obsidian is spent, whatever the roll says. The
        // update goes to the clients too (`Block.UPDATE_ALL`): `ctl block` reads the client's
        // level, and a dig in flight must see the block gone.
        let removal = BlockUpdateFlags::NEIGHBORS | BlockUpdateFlags::CLIENTS;
        let _ = level.set_block(host, event.pos, air, removal);

        // The dust first, so a refused level write never eats the redstone for nothing. One item
        // entity per stack: `spawn_item_with_motion` refuses a stack above the item's limit
        // (512 dust in one stack spawns nothing at all), and a player sees the same eight stacks
        // either way.
        let mut left = dust;
        while left > 0 {
            let count = left.min(DUST_PER_STACK);
            let Some(stack) = ItemStack::new(keys.flux_dust, u32::try_from(count).unwrap_or(1))
            else {
                break;
            };
            let Ok(Some(spawned)) =
                level.spawn_item_with_motion(host, at[0], at[1], at[2], stack, [0.0, 0.2, 0.0], 0)
            else {
                break;
            };
            if let Some(item) = host.item_entity(spawned) {
                let _ = item.set_no_pickup_delay(host);
            }
            left -= count;
        }

        // `nextDouble() > 0.9^(count >> 3)`: cobblestone, else the obsidian one block lower.
        let roll = level
            .with_random(host, |random| random.next_double())
            .unwrap_or(0.0);
        let collapsed = gap_after(dust, roll);
        let gap_block = match collapsed {
            GapAfter::Cobblestone => cobblestone,
            GapAfter::Obsidian => obsidian,
        };
        let _ = level.set_block(
            host,
            gap_pos,
            gap_block,
            BlockUpdateFlags::NEIGHBORS | BlockUpdateFlags::CLIENTS,
        );

        let sound = match collapsed {
            GapAfter::Cobblestone => "minecraft:entity.dragon_fireball.explode",
            GapAfter::Obsidian => "minecraft:entity.generic.explode",
        };
        let _ = level.play_sound(host, sound, at, SoundSource::Blocks, 1.0, 1.0);
        let _ = level.send_particles(
            host,
            &ParticleOptions::simple(keys.lava),
            None,
            at,
            [0.0, 0.0, 0.0],
            0.0,
            creation_particles(dust),
        );

        event.cancelled = true;
        Flow::Cancel
    }

    /// `BlockDropsEvent` (slice 4, gap 7): a broken device's drop carries its energy and
    /// settings, as upstream's loot tables copy `device_config`/`stored_energy` from the
    /// block entity. The saved compound rides as `minecraft:block_entity_data` (vanilla
    /// placement merges it; the payload's `id` is the block id, the type declared for it in
    /// `register`), and the two crafting components ride beside it. An untouched device
    /// carries nothing and drops plain. Slice 5: the controller's drop carries its
    /// configuration (`device_config` + the payload); slice 6 adds its buffer FE
    /// (`stored_energy` + payload `energy`) while it holds any, and an untouched
    /// controller likewise drops plain. Slice 55: the menu's saved cell rides too
    /// ([`saved_cell`] + [`with_cell`]), so a broken device hands its successor the
    /// stack the menu held; an empty cell adds nothing.
    fn block_drops(&self, level: &dyn LevelHost, event: &mut BlockDropsEvent<'_>) -> Flow {
        let Some(block) = level.state_block(event.state).map(str::to_owned) else {
            return Flow::Continue;
        };
        let Some(entity) = event.block_entity else {
            return Flow::Continue;
        };
        let Some(saved) = level.block_entity_data(entity) else {
            return Flow::Continue;
        };
        let live_energy = server_config_snapshot().energy;
        let patch = if block == CONTROLLER {
            let energy =
                read_int(&saved, "energy").clamp(0, live_controller_capacity(&live_energy));
            carried_controller_with(
                &controller_config_from_energy(&saved, &live_energy),
                live_energy.default_limit,
            )
            .map(|carry| controller_carry_patch(&carry, &block, energy))
        } else if device_kind(&block).is_some() {
            match (
                device_from_energy(&block, &saved, &live_energy),
                buffer_of(&block),
            ) {
                (Some(device), Some(_buffer)) => {
                    carried_device(&device, live_energy.transfer_for(&block), owner_of(&saved))
                        .map(|carry| carry_patch(&carry, &block))
                }
                _ => None,
            }
        } else {
            None
        };
        // Slice 55: the menu cell rides the same payload as the settings (a
        // filled cell alone is worth a payload).
        let patch = with_cell(patch, &block, saved_cell(&saved, DEVICE_MENU_SLOTS as u8));
        let Some(patch) = patch else {
            return Flow::Continue;
        };
        let Some(keys) = DEVICE_ITEMS.get() else {
            return Flow::Continue;
        };
        let Some(item) = keys.key(&block) else {
            return Flow::Continue;
        };
        for drop in event.drops.iter_mut() {
            if drop.stack.item() == item {
                let _ = drop.stack.apply_components(&patch);
            }
        }
        Flow::Continue
    }

    /// The worlds are open and the tick loop has not run: load this
    /// world's persisted wireless settings (slice 8; solcarrot's load
    /// point). The table is replaced, never merged — a setting belongs
    /// to the save that wrote it, as upstream's attachment belongs to
    /// the player data in that save.
    fn server_started(&self, host: &mut dyn ServerHost, _event: &mut ServerStartedEvent) {
        replace_wireless_settings(load_wireless_store(&*host));
        // Slice 14: the super-admin flags and joined sets load with
        // the wireless settings, replaced never merged.
        replace_player_records(load_player_store(&*host));
        // Slice 18: the creation records load the same way.
        replace_network_creations(load_network_store(&*host));
        // Slice 31: the security records (members, level, password) too.
        replace_security_records(load_security_store(&*host));
    }

    /// The server begins teardown (worlds still loaded): flush the
    /// wireless settings file (slice 8; solcarrot's flush point). The
    /// command already wrote every change, so this only repeats it.
    fn server_stopping(&self, host: &mut dyn ServerHost, _event: &mut ServerStoppingEvent) {
        save_wireless_store(&*host);
        save_player_store(&*host);
        save_network_store(&*host);
        save_security_store(&*host);
    }

    /// A world opened or closed: the queued positions and the last cycle's requests are per world.
    /// The wireless settings flush on a final close and clear with the
    /// world (slice 8); a failed open clears without saving over the
    /// file a failed open never adopted.
    fn world_lifecycle(&self, host: &mut dyn ServerHost, event: &mut WorldLifecycleEvent<'_>) {
        QUEUE
            .lock()
            .expect("the queue lock is held for one clear")
            .clear();
        CONNECTION_DIRTY
            .lock()
            .expect("the dirty lock is held for one clear")
            .clear();
        CONNECTION_KNOWN
            .lock()
            .expect("the known lock is held for one clear")
            .clear();
        COMPARATOR
            .lock()
            .expect("the comparator lock is held for one clear")
            .clear();
        LIMITER
            .lock()
            .expect("the limiter lock is held for one clear")
            .clear();
        NETWORK_STATS
            .lock()
            .expect("the statistics lock is held for one clear")
            .clear();
        CONTROLLER_DESIRED
            .lock()
            .expect("the desired lock is held for one clear")
            .clear();
        CONTROLLER_REGISTRY
            .lock()
            .expect("the registry lock is held for one clear")
            .clear();
        HELD_CHUNKS
            .lock()
            .expect("the held-chunks lock is held for one clear")
            .clear();
        match event.phase {
            WorldPhase::WorldCloseFinal | WorldPhase::WorldCloseFailed => {
                save_wireless_store(&*host);
                save_player_store(&*host);
                save_network_store(&*host);
                save_security_store(&*host);
                WIRELESS_SETTINGS
                    .lock()
                    .expect("the wireless lock is held for one clear")
                    .clear();
                PLAYER_STORE
                    .lock()
                    .expect("the player-store lock is held for one clear")
                    .clear();
                NETWORK_CREATIONS
                    .lock()
                    .expect("the network-store lock is held for one clear")
                    .clear();
                NETWORK_SECURITIES
                    .lock()
                    .expect("the security-store lock is held for one clear")
                    .clear();
            }
            WorldPhase::WorldOpenFailed => {
                WIRELESS_SETTINGS
                    .lock()
                    .expect("the wireless lock is held for one clear")
                    .clear();
                PLAYER_STORE
                    .lock()
                    .expect("the player-store lock is held for one clear")
                    .clear();
                NETWORK_CREATIONS
                    .lock()
                    .expect("the network-store lock is held for one clear")
                    .clear();
                NETWORK_SECURITIES
                    .lock()
                    .expect("the security-store lock is held for one clear")
                    .clear();
            }
            _ => {}
        }
    }

    /// After a level's tick: every network of that level runs one cycle. A block entity is out of
    /// the world during its own tick, so this is where the neighbour reads and the moves happen.
    fn level_tick_post(&self, host: HostSide, event: &mut LevelTickPostEvent) {
        let HostSide::Server(host) = host else {
            return;
        };
        run_networks(&mut *host, event.level);
    }

    /// After a player's tick: the send half of wireless charging (slice 6).
    /// The player's state is swapped in during their own tick, which is the
    /// only context where a held-stack write lands (probe-wireless.log);
    /// on Send phases the joined controllers of the player's level send
    /// `min(buffer, limit)` into the eligible stacks.
    fn player_tick_post(&self, host: HostSide, event: &mut PlayerTickPostEvent) {
        let HostSide::Server(host) = host else {
            return;
        };
        wireless_send(host, event.player);
    }
}

/// One device's block entity: it ticks, and it queues itself so the network pass can read it back.
struct DevicePart;

#[mod_api::horizon_part]
impl BlockPart for DevicePart {
    /// Upstream `FluxConnectorBlock.getStateForPlacement`: a plug or point
    /// placed into water starts waterlogged (storages are not connectors
    /// and keep vanilla's dry default). Answers only for its own blocks.
    fn state_for_placement(
        &self,
        level: &dyn LevelHost,
        event: &mut StateForPlacementEvent<'_>,
    ) -> Option<Option<BlockState>> {
        let block = level.state_block(event.state)?;
        let kind = device_kind(block)?;
        let in_water =
            !event.fluid.is_empty() && WATER_KEY.get().is_some_and(|key| *key == event.fluid.fluid);
        if !placement_waterlogged(kind, in_water) {
            return None;
        }
        Some(Some(
            level.block_state_id(&format!("{block}[waterlogged=true]"))?,
        ))
    }

    /// Upstream `FluxConnectorBlock.neighborChanged` recomputes the side
    /// transfers; this host can neither read capabilities nor write the
    /// state, so the connector is queued dirty and the level pass (a
    /// `ServerHost`) recomputes its six booleans there.
    fn neighbor_changed(&self, _level: &mut dyn LevelWriteHost, event: &mut NeighborChangedEvent) {
        CONNECTION_DIRTY
            .lock()
            .expect("the dirty lock is held for one insert")
            .insert((
                event.dimension.key().id().to_owned(),
                [event.pos.x, event.pos.y, event.pos.z],
            ));
    }

    /// Slice 56: a device answers a comparator (its buffer is analogue
    /// readable), so the game asks `analog_output` beside it.
    fn has_analog_output(&self, level: &dyn LevelHost, event: &mut mod_api::HasAnalogOutputEvent) {
        if level
            .state_block(event.state)
            .is_some_and(|block| device_kind(block).is_some())
        {
            event.output = true;
        }
    }

    /// Slice 56: the strength the level pass last announced for this device
    /// (`EnergyType.FE.getStorage`'s answer, the readout's comparator column).
    fn analog_output(&self, _level: &dyn LevelHost, event: &mut mod_api::AnalogOutputEvent) {
        event.output = comparator_signal(
            event.dimension.key().id(),
            [event.pos.x, event.pos.y, event.pos.z],
        );
    }
}

#[mod_api::horizon_part]
impl BlockEntityPart for DevicePart {
    /// A fresh device starts with an empty compound: every setting falls back to its default
    /// (`network_id` absent means [`INVALID_NETWORK`], `energy` 0), as 0.1.0's hook made it.
    fn block_entity(
        &self,
        _level: LevelSide,
        _event: &mut BlockEntityEvent<'_>,
    ) -> Option<Compound> {
        Some(Compound::new())
    }

    fn block_entity_ticks(&self, _host: &dyn Host, event: &mut BlockEntityTicksEvent<'_>) {
        event.ticks = true;
    }

    /// A device only says it is here; the tick changes nothing in its own compound, so it answers
    /// `Unchanged` and does not dirty the chunk every tick.
    fn block_entity_tick(&self, host: &mut dyn ServerHost, event: &mut BlockEntityTickEvent<'_>) {
        let Some(level) = level_in_place(host) else {
            return;
        };
        queue(level, event.pos);
        *event.reply = BlockEntityTickReply::Unchanged;
    }

    /// The device menu's layout (slice 50): one cell and the player inventory.
    fn screen(&self, _host: &dyn Host, _event: &mut ScreenEvent<'_>) -> Option<Screen> {
        Some(device_menu_screen())
    }
}

/// The controller's block entity (slice 5): it starts with an empty compound.
/// Slice 6: it ticks and queues its position like a device, so the network
/// pass runs it as a point consumer with its wireless demand buffer.
struct ControllerPart;

#[mod_api::horizon_part]
impl BlockPart for ControllerPart {
    /// Slice 56: the controller's demand buffer is analogue readable too.
    fn has_analog_output(&self, level: &dyn LevelHost, event: &mut mod_api::HasAnalogOutputEvent) {
        if level.state_block(event.state) == Some(CONTROLLER) {
            event.output = true;
        }
    }

    fn analog_output(&self, _level: &dyn LevelHost, event: &mut mod_api::AnalogOutputEvent) {
        event.output = comparator_signal(
            event.dimension.key().id(),
            [event.pos.x, event.pos.y, event.pos.z],
        );
    }
}

#[mod_api::horizon_part]
impl BlockEntityPart for ControllerPart {
    fn block_entity(
        &self,
        _level: LevelSide,
        _event: &mut BlockEntityEvent<'_>,
    ) -> Option<Compound> {
        Some(Compound::new())
    }

    fn block_entity_ticks(&self, _host: &dyn Host, event: &mut BlockEntityTicksEvent<'_>) {
        event.ticks = true;
    }

    fn block_entity_tick(&self, host: &mut dyn ServerHost, event: &mut BlockEntityTickEvent<'_>) {
        let Some(level) = level_in_place(host) else {
            return;
        };
        queue(level, event.pos);
        *event.reply = BlockEntityTickReply::Unchanged;
    }

    /// The controller opens the same device menu (slice 50).
    fn screen(&self, _host: &dyn Host, _event: &mut ScreenEvent<'_>) -> Option<Screen> {
        Some(device_menu_screen())
    }
}

// ---- slice 50: the device menu (upstream FluxMenu's analogue) ----------------

/// The device menu's container: one item cell held by the block entity and no
/// automation face reaches it (upstream's FluxMenu has no item handler at
/// all). `menu` makes the block's right-click open the content menu type.
fn device_container() -> ModContainer {
    ModContainer {
        slots: DEVICE_MENU_SLOTS,
        faces: std::array::from_fn(|_| Vec::new()),
        inputs: Vec::new(),
        outputs: Vec::new(),
        menu: Some(DEVICE_MENU.to_owned()),
        // The cell is reached from every side: the faces are the world's.
        facing: None,
    }
}

/// The device menu's screen: the one cell over the player inventory on
/// upstream's 176 x 166 panel. The engine draws the panel, the cell's frame
/// and the labels (the block's name, "Inventory"); the port draws nothing.
fn device_menu_screen() -> Screen {
    Screen {
        width: 176.0,
        height: 166.0,
        slots: vec![Some(ScreenSlot {
            position: [80.0, 35.0],
            no_item_icon: None,
        })],
        inventory_y: 84.0,
        inventory_x: 8.0,
        ..Screen::default()
    }
}

/// Whether the player whose menu this is may use the device the menu belongs
/// to: the same rule the device commands keep ([`device_access_allowed`]).
/// An unlinked device is unprotected, a joined one admits its device owner or
/// answers its network's access. No known player or block is not refused (the
/// engine answers menus that need no access).
fn menu_access_allowed(host: &dyn Host, context: &mod_api::MenuSlotContext) -> bool {
    let (Some(uuid), Some(pos)) = (context.player, context.pos) else {
        return true;
    };
    let Some(player) = host.player(uuid) else {
        return true;
    };
    let Some(level) = player.level(host) else {
        return true;
    };
    let Some(entity) = host.block_entity(level, pos) else {
        return true;
    };
    let Some(data) = entity.data(host) else {
        return true;
    };
    let (linked, owner, access) = device_access_inputs(&data, uuid);
    device_access_allowed(linked, owner, Some(uuid), access)
}

/// The access inputs of a device for `uuid`, read from its saved compound:
/// whether it is linked to a network, its saved device owner and the player's
/// access to that network (`None` when unlinked). One resolution for the
/// menu's slot rules and its open path.
fn device_access_inputs(data: &Compound, uuid: u128) -> (bool, Option<u128>, Option<AccessLevel>) {
    let network = read_int_or(data, "network_id", INVALID_NETWORK);
    let linked = network != INVALID_NETWORK;
    let access = if linked {
        let config = server_config_snapshot();
        let super_admin = is_player_super_admin(
            config.networks.enable_super_admin,
            player_record(uuid).super_admin,
        );
        let owner = network_creation(network).and_then(|record| record.owner);
        Some(access_of(
            owner,
            &network_security(network),
            uuid,
            super_admin,
        ))
    } else {
        None
    };
    (linked, owner_of(data), access)
}

/// The device menu's slot rules: its one cell takes this mod's own items
/// (`menu_cell_limit`) from a player the device or network admits, and
/// refuses everything else. The 36 player-inventory slots of the menu keep
/// the engine's own answer.
struct DeviceMenuPart;

#[mod_api::horizon_part]
impl MenuPart for DeviceMenuPart {
    fn menu_slot_rules(&self, host: &dyn Host, event: &mut MenuSlotRulesEvent<'_>) {
        if event.menu != DEVICE_MENU || event.container != MenuContainer::Main {
            return;
        }
        if event.slot != DEVICE_MENU_CELL {
            return;
        }
        let is_flux_item = event.stack.item().id(host).starts_with("fluxnetworks:");
        let has_access = menu_access_allowed(host, event.context);
        event.max_stack = menu_cell_limit_for(has_access, is_flux_item, event.max_stack);
        if event.max_stack == 0 {
            event.may_place = false;
        }
    }

    fn menu_slot_pickup(&self, host: &dyn Host, event: &mut mod_api::MenuSlotPickupEvent<'_>) {
        if event.menu != DEVICE_MENU || event.container != MenuContainer::Main {
            return;
        }
        if event.slot != DEVICE_MENU_CELL {
            return;
        }
        event.may_pickup &= menu_cell_pickup(menu_access_allowed(host, event.context));
    }
}

/// A click on a device (or the controller) opens its menu: the pin's
/// plain-click path opens no native mod block menu (measured on bibliocraft's
/// bookcase, and in this port's run 50638411819 where `interact` left
/// `screen: playing`), so the mod asks for its own through `Player::open_menu`
/// against the block entity, as a block's `getMenuProvider` would. A player the
/// device or its network refuses gets upstream's `ACCESS_DENIED` line and no
/// screen ([`device_open_refusal`]). Both sides consume the click so the held
/// item's use is not predicted behind it; only the server opens anything, and
/// a refused open leaves the click to the game.
fn device_right_click(host: HostSide<'_>, event: &mut mod_api::RightClickBlockEvent<'_>) -> Flow {
    if event.cancelled {
        return Flow::Continue;
    }
    let click = event.click;
    let HostSide::Server(server) = host else {
        *event.cancellation_result = mod_api::InteractionResult::Success;
        return Flow::Cancel;
    };
    if click.hand != Hand::Main {
        return Flow::Continue;
    }
    let Some(level) = server.level(server.dimension()) else {
        return Flow::Continue;
    };
    let Some(block) = level.block(&*server, click.pos) else {
        return Flow::Continue;
    };
    let id = block.id(&*server);
    // The menu serves every device type and the controller (`menu_device_kind`,
    // upstream's FluxMenu is every TileFluxDevice); any other block is not ours.
    if crate::runtime::menu_device_kind(&id).is_none() {
        return Flow::Continue;
    }
    let Some(player) = server.player(click.player) else {
        return Flow::Continue;
    };
    let Some(entity) = server.block_entity(level, click.pos) else {
        return Flow::Continue;
    };
    if let Some(data) = entity.data(&*server) {
        let (linked, owner, network) = device_access_inputs(&data, click.player);
        if let Some(line) = device_open_refusal(linked, owner, Some(click.player), network) {
            // Upstream answers the clicking player (`TileFluxDevice.onPlayerInteract`
            // sends `ACCESS_DENIED` to it), never the command source: route the line to
            // that player's own chat through the pin's per-player line surface
            // (`PlayerRef::tell`, the slice-16 superadmin route). A console feedback
            // would leave the player with no message at all (run 50850852578: the
            // line appeared in the server log, zero times in the player's window).
            let _ = player.tell(server, Text::literal(line));
            *event.cancellation_result = mod_api::InteractionResult::Success;
            return Flow::Cancel;
        }
    }
    if player.open_menu(server, entity).unwrap_or(false) {
        *event.cancellation_result = mod_api::InteractionResult::Success;
        return Flow::Cancel;
    }
    Flow::Continue
}

/// A device (or controller) item's Part: the player who places the block becomes
/// the device's owner (upstream `FluxDeviceBlock.setPlacedBy` ->
/// `TileFluxDevice.setOwnerUUID`).
struct DeviceItemPart;

#[mod_api::horizon_part]
impl ItemPart for DeviceItemPart {
    /// Runs once after the stack's block-entity data is applied, so the owner
    /// write cannot be overwritten by a carried compound. A non-player placement
    /// (a dispenser, `placer` None) writes nothing, as upstream's
    /// `instanceof Player` check does.
    fn on_block_placed_by(&self, host: &mut dyn ServerHost, event: &mut OnBlockPlacedByEvent<'_>) {
        let Some(placer) = event.placer else {
            return;
        };
        let Some(level) = host.level(host.dimension()) else {
            return;
        };
        let Some(entity) = host.block_entity(level, event.pos) else {
            return;
        };
        let _ = entity.merge_data(host, device_owner_patch(placer.uuid()));
    }
}

/// Every network of `level` runs one cycle, over the devices queued since their last tick.
fn run_networks(host: &mut dyn ServerHost, level: LevelRef) {
    let queued = {
        let mut queue = QUEUE.lock().expect("the queue lock is held for one take");
        std::mem::take(&mut *queue)
    };
    if queued.is_empty() {
        // Slice 12: even with nothing queued, a held ticket of this level
        // (its last device broken) must still be released.
        reconcile_chunk_tickets(host, level, &[]);
        // Slice 56: and no remembered comparator strength outlives its device.
        prune_comparators(level.dimension_id(), &[]);
        return;
    }
    let mut later = Vec::new();
    let mut members: Vec<([i32; 3], Device)> = Vec::new();
    for (queued_level, pos) in queued {
        if queued_level != level {
            later.push((queued_level, pos));
            continue;
        }
        if let Some(device) = member_at(host, level, pos) {
            members.push((pos, device));
        }
    }
    if !later.is_empty() {
        QUEUE
            .lock()
            .expect("the queue lock is held for one append")
            .extend(later);
    }

    // Slice 12: hold the chunks of the qualifying members (and release
    // the rest) before any cycle runs, so a joined plug's chunk stays
    // loaded — and ticking — with no player in range.
    reconcile_chunk_tickets(host, level, &members);

    // Slice 25: refresh connection booleans for dirty or first-seen
    // connectors, then prune both sets to this level's live connectors.
    {
        let dimension = level.dimension_id().to_owned();
        let mut refresh: Vec<([i32; 3], i32)> = Vec::new();
        {
            let mut dirty = CONNECTION_DIRTY
                .lock()
                .expect("the dirty lock is held for one drain");
            let mut known = CONNECTION_KNOWN
                .lock()
                .expect("the known lock is held for one pass");
            for (pos, device) in &members {
                if !matches!(device.kind, DeviceKind::Plug | DeviceKind::Point) {
                    continue;
                }
                let key = (dimension.clone(), *pos);
                if dirty.remove(&key) || !known.contains(&key) {
                    refresh.push((*pos, device.network));
                }
                known.insert(key);
            }
            let live: HashSet<[i32; 3]> = members
                .iter()
                .filter(|(_, device)| matches!(device.kind, DeviceKind::Plug | DeviceKind::Point))
                .map(|(pos, _)| *pos)
                .collect();
            known.retain(|(dim, pos)| *dim != dimension || live.contains(pos));
            dirty.retain(|(dim, pos)| *dim != dimension || live.contains(pos));
        }
        for (pos, network) in refresh {
            refresh_connections(host, level, pos, network);
        }
    }

    // Refresh the controller registry the `player_tick_post` send leg reads.
    {
        let mut registry = CONTROLLER_REGISTRY
            .lock()
            .expect("the registry lock is held for one rebuild");
        registry.retain(|(queued_level, _, _, _)| *queued_level != level);
        for (pos, device) in &members {
            if device.kind == DeviceKind::Controller {
                registry.push((level, *pos, device.network, device.limit));
            }
        }
    }

    let mut networks: Vec<i32> = members
        .iter()
        .map(|(_, device)| device.network)
        .filter(|network| *network != INVALID_NETWORK)
        .collect();
    networks.sort_unstable();
    networks.dedup();
    for network in networks {
        run_network(host, level, network, &mut members);
    }

    // Slice 56: every member's comparator strength after this tick's moves.
    reconcile_comparators(host, level, &members);
}

/// Announce every member's comparator strength (slice 56): the strength is the
/// readout's comparator column, and a changed one is published to the
/// comparators beside the device with `updateNeighbors(OutputSignal)`, as
/// vanilla's container change does.
fn reconcile_comparators(
    host: &mut dyn ServerHost,
    level: LevelRef,
    members: &[([i32; 3], Device)],
) {
    let dimension = level.dimension_id().to_owned();
    let live: Vec<[i32; 3]> = members.iter().map(|(pos, _)| *pos).collect();
    prune_comparators(&dimension, &live);
    for (pos, _) in members {
        let Some(device) = member_at(host, level, *pos) else {
            continue;
        };
        let strength = comparator_strength(device.buffer, device.capacity);
        if !remember_comparator(&dimension, *pos, strength) {
            continue;
        }
        let Some(state) = level.block_state(host, *pos) else {
            continue;
        };
        let _ = level.update_neighbors(host, *pos, state, mod_api::NeighbourUpdate::OutputSignal);
    }
}

/// One network's cycle, for the devices of `members` whose id is `network`.
fn run_network(
    host: &mut dyn ServerHost,
    level: LevelRef,
    network: i32,
    members: &mut [([i32; 3], Device)],
) {
    let indices: Vec<usize> = members
        .iter()
        .enumerate()
        .filter(|(_, (_, device))| device.network == network)
        .map(|(index, _)| index)
        .collect();
    let mut stats = stats_of(level, network);
    if indices.len() < 2 {
        // No cycle runs for a lone member, but its statistics window still
        // advances and its census stays current (upstream's network tick does
        // not depend on how many devices the network has).
        stats.census(census_rows(members, &indices));
        stats.record_tick(0, 0);
        set_stats(level, network, stats);
        return;
    }
    // Another network of this level may have run before this one and moved energy through a
    // device of this one (a device of another network is an outside block), so read the buffers
    // again before planning.
    for &index in &indices {
        if let Some(device) = member_at(host, level, members[index].0) {
            members[index].1 = device;
        }
    }

    // 1. Every plug pulls from the outside blocks beside it, up to its limit and what the network
    //    asked for last cycle (upstream's `mBufferLimiter`).
    let limiter = limiter_of(level, network);
    // Slice 9: the loaded `[blacklist]` (upstream's `EnergyUtils` sets): a
    // blacklisted neighbour is no outside block for plug or point.
    let blacklist = blacklist_snapshot();
    let mut pulled_total = 0_i32;
    for &index in &indices {
        if members[index].1.kind != DeviceKind::Plug {
            continue;
        }
        let pos = members[index].0;
        let cap = pull_cap(members[index].1.limit, limiter);
        let mut pulled = 0;
        for side in Direction::ALL {
            let neighbour = offset(pos, side);
            if is_same_network(host, level, neighbour, network) {
                continue;
            }
            if block_is_blacklisted(&blacklist, &*host, level, neighbour) {
                continue;
            }
            let Some(offer) = energy_of(host, level, neighbour, side.opposite()) else {
                continue;
            };
            let amount = plug_pull(members[index].1.buffer, cap, offer, pulled);
            if amount == 0 {
                continue;
            }
            let moved = move_fe(
                host,
                level,
                (neighbour, side.opposite()),
                (pos, side),
                amount,
            );
            pulled += moved;
            pulled_total += moved;
            members[index].1.buffer = members[index].1.buffer.saturating_add(moved);
        }
    }

    // 2. Every point says what the blocks beside it can take this cycle.
    for &index in &indices {
        if members[index].1.kind != DeviceKind::Point {
            continue;
        }
        let pos = members[index].0;
        let mut desired = 0_i32;
        for side in Direction::ALL {
            let neighbour = offset(pos, side);
            if is_same_network(host, level, neighbour, network) {
                continue;
            }
            if block_is_blacklisted(&blacklist, &*host, level, neighbour) {
                continue;
            }
            let Some(room) = room_of(host, level, neighbour, side.opposite()) else {
                continue;
            };
            desired = desired.saturating_add(room);
        }
        members[index].1.desired = desired.min(members[index].1.limit);
    }

    // 2b. Slice 6: on a Sample phase, every controller re-samples what its
    // eligible players' stacks can take (`chargeAllItems(limit, true)`);
    // between samples it keeps the last desire, as upstream's `mDesired`.
    let phase = wireless_phase(level.game_time(host).unwrap_or(0));
    if phase == WirelessPhase::Sample {
        for &index in &indices {
            if members[index].1.kind != DeviceKind::Controller {
                continue;
            }
            let sampled = wireless_sample(host, network, members[index].1.limit);
            members[index].1.desired = sampled;
            CONTROLLER_DESIRED
                .lock()
                .expect("the desired lock is held for one write")
                .set((level, members[index].0), sampled);
        }
    }

    // 3. Upstream's cycle: plugs in priority order feed the points that ask.
    let devices: Vec<Device> = indices
        .iter()
        .map(|&index| members[index].1.clone())
        .collect();
    for transfer in plan_cycle(&devices) {
        let from = members[indices[transfer.from]].0;
        let to = members[indices[transfer.to]].0;
        // Every device's buffer declares all six faces for a fill and a drain, so the face the
        // capability is asked through does not matter; 0.1.0 asked through `Up` as well.
        let moved = move_fe(
            host,
            level,
            (from, Direction::Up),
            (to, Direction::Up),
            transfer.amount,
        );
        members[indices[transfer.from]].1.buffer -= moved;
        members[indices[transfer.to]].1.buffer += moved;
    }

    // 4. Every point sends what it holds into the blocks beside it.
    let mut pushed_total = 0_i32;
    for &index in &indices {
        if members[index].1.kind != DeviceKind::Point {
            continue;
        }
        let pos = members[index].0;
        let mut pushed = 0;
        for side in Direction::ALL {
            let neighbour = offset(pos, side);
            if is_same_network(host, level, neighbour, network) {
                continue;
            }
            if block_is_blacklisted(&blacklist, &*host, level, neighbour) {
                continue;
            }
            let Some(room) = room_of(host, level, neighbour, side.opposite()) else {
                continue;
            };
            let amount = point_push(
                members[index].1.buffer,
                members[index].1.limit,
                room,
                pushed,
            );
            if amount == 0 {
                continue;
            }
            let moved = move_fe(
                host,
                level,
                (pos, side),
                (neighbour, side.opposite()),
                amount,
            );
            pushed += moved;
            pushed_total += moved;
            members[index].1.buffer = members[index].1.buffer.saturating_sub(moved);
        }
    }

    // 4b. Slice 6: the send half of the wireless cadence
    // (`sendToConsumers(min(buffer, limit))` on Send phases) runs in
    // `player_tick_post`, not here: measured (probe-wireless.log), an item
    // write through a by-UUID `PlayerHand` place at `level_tick_post`
    // reports success but lands nowhere — the player's state is only
    // swapped in during their own tick. The reads this pass does (demand
    // sampling) work by UUID, so only the send moved.

    // 5. What this network still wants, for the next cycle's pull.
    let wanted = indices
        .iter()
        .map(|&index| {
            let mut device = members[index].1.clone();
            device.clamp();
            device.request()
        })
        .sum();
    set_limiter(level, network, wanted);

    // 6. Slice 27: publish this tick's external moves and the fresh census.
    stats.census(census_rows(members, &indices));
    stats.record_tick(pulled_total, pushed_total);
    set_stats(level, network, stats);
}

/// The census rows of one network's members: kind and buffer each.
fn census_rows<'a>(
    members: &'a [([i32; 3], Device)],
    indices: &'a [usize],
) -> impl Iterator<Item = (DeviceKind, i32)> + 'a {
    indices
        .iter()
        .map(|&index| (members[index].1.kind, members[index].1.buffer))
}

/// Is this click the site of "creating flux"? Upstream's test: the clicked block is obsidian
/// (`crusher.getBlock() == Blocks.OBSIDIAN`) and the block two below is bedrock or a flux block.
fn flux_creation_site(clicked: &str, base: &str) -> bool {
    runtime::is_crusher(clicked) && runtime::creation_base_ok(base)
}

/// Takes the redstone lying in the gap block below the obsidian and answers how much it took:
/// upstream's `getEntitiesOfClass(ItemEntity.class, new AABB(pos.below()))`, counting each
/// redstone stack and discarding it, stopping once 512 have been taken.
///
/// A stack that crosses the cap is consumed whole, as upstream consumes it, so the dust is capped
/// and the rest of that stack is not returned (see notes.md).
fn take_redstone(host: &mut dyn ServerHost, level: LevelRef, gap: [i32; 3]) -> i32 {
    let min = [f64::from(gap[0]), f64::from(gap[1]), f64::from(gap[2])];
    let max = [min[0] + 1.0, min[1] + 1.0, min[2] + 1.0];
    let Some(entities) = level.entities_in(host, min, max) else {
        return 0;
    };
    let mut taken = 0;
    for entity in entities {
        if taken >= runtime::CREATION_CAP {
            break;
        }
        let Some(item) = host.item_entity(entity) else {
            continue;
        };
        let Some(stack) = item.stack(host) else {
            continue;
        };
        if stack.item().id(&*host) != REDSTONE {
            continue;
        }
        taken += i32::try_from(stack.count()).unwrap_or(i32::MAX);
        if !entity.discard(host) {
            // A redstone the game will not remove is left where it is; it is not counted either.
            taken -= i32::try_from(stack.count()).unwrap_or(0);
        }
    }
    taken
}

/// The FE the buffer at `pos`, reached through `side`, holds right now; `None` where the side
/// reaches no buffer.
fn energy_of(
    host: &mut dyn ServerHost,
    level: LevelRef,
    pos: [i32; 3],
    side: Direction,
) -> Option<i32> {
    let buffer = level.capability(host, &ENERGY, pos, Some(side))?;
    Some(i32::try_from(buffer.amount(host)).unwrap_or(i32::MAX))
}

/// The room the buffer at `pos`, reached through `side`, has left; `None` where the side reaches
/// no buffer.
fn room_of(
    host: &mut dyn ServerHost,
    level: LevelRef,
    pos: [i32; 3],
    side: Direction,
) -> Option<i32> {
    let buffer = level.capability(host, &ENERGY, pos, Some(side))?;
    let room = buffer.capacity(host).saturating_sub(buffer.amount(host));
    Some(i32::try_from(room).unwrap_or(i32::MAX))
}

/// Moves up to `max` FE out of the buffer at `from` into the one at `to`, in one transaction so a
/// refused insert leaves both untouched (`EnergyHandlerUtil.move`).
fn move_fe(
    host: &mut dyn ServerHost,
    level: LevelRef,
    from: ([i32; 3], Direction),
    to: ([i32; 3], Direction),
    max: i32,
) -> i32 {
    let Ok(max) = u32::try_from(max) else {
        return 0;
    };
    if max == 0 {
        return 0;
    }
    host.transaction(|host, tx| -> Result<u32, ()> {
        let Some(source) = level.capability(host, &ENERGY, from.0, Some(from.1)) else {
            return Ok(0);
        };
        let Some(target) = level.capability(host, &ENERGY, to.0, Some(to.1)) else {
            return Ok(0);
        };
        move_energy(host, &source, &target, max, tx).map_err(|_| ())
    })
    .unwrap_or(0)
    .min(max) as i32
}

/// The player's selected hotbar slot as a `PlayerSlot` number, or -1 when
/// the pin cannot read it (the hotbar exclusion then excludes nothing,
/// upstream's selected-empty case).
fn player_selected_number(host: &dyn ServerHost, player: mod_api::PlayerRef) -> i32 {
    player
        .selected_slot(host)
        .and_then(|slot| i32::try_from(slot).ok())
        .unwrap_or(-1)
}

/// The `PlayerSlot` a wireless send for `slot` writes through (slice 7):
/// the main hand at the selected number (0 when unreadable, the slice-6
/// fallback), the off hand at -106, hotbar and armor at their own numbers.
fn wireless_place(player: u128, slot: WirelessSlot, selected: i32) -> ItemPlace {
    let number = match slot {
        WirelessSlot::MainHand => {
            if (0..=8).contains(&selected) {
                selected
            } else {
                0
            }
        }
        WirelessSlot::OffHand => -106,
        WirelessSlot::HotBar(number) | WirelessSlot::Armor(number) => number,
    };
    ItemPlace::PlayerSlot {
        player,
        slot: number,
    }
}

/// The demand a controller on `network` samples this cycle:
/// `chargeAllItems(limit, true)` over every online player's eligible
/// stacks in upstream handler order (main, off, hotbar excluding the
/// selected, armor) — each answering stack's room, summed and capped at
/// `limit`. A stack answering no item-energy handler has no room to
/// offer, exactly as upstream's connector-less stack is passed over.
/// Hand reads stay for the hands (proved at the level pass in slice 6);
/// hotbar and armor have no hand place and read by `PlayerSlot`.
fn wireless_sample(host: &mut dyn ServerHost, network: i32, limit: i32) -> i32 {
    let blacklist = blacklist_snapshot();
    let mut rooms: Vec<i32> = Vec::new();
    for player in host.players().server_players() {
        let setting = wireless_setting(player.uuid());
        let selected = player_selected_number(&*host, player);
        for slot in wireless_player_slots(&setting, network, selected) {
            let place = match slot {
                WirelessSlot::MainHand => ItemPlace::PlayerHand {
                    player: player.uuid(),
                    hand: Hand::Main,
                },
                WirelessSlot::OffHand => ItemPlace::PlayerHand {
                    player: player.uuid(),
                    hand: Hand::Off,
                },
                WirelessSlot::HotBar(number) | WirelessSlot::Armor(number) => {
                    ItemPlace::PlayerSlot {
                        player: player.uuid(),
                        slot: number,
                    }
                }
            };
            if item_is_blacklisted(&blacklist, host, &place) {
                continue;
            }
            if let Some(capability) = place.capability(host, &ITEM_ENERGY) {
                let room = capability
                    .capacity(host)
                    .saturating_sub(capability.amount(host));
                rooms.push(i32::try_from(room).unwrap_or(i32::MAX));
            }
        }
    }
    wireless_demand(&rooms, limit)
}

/// Moves up to `max` FE out of the buffer at `from` into the item at
/// `place`, in one transaction so a refused insert leaves both untouched.
fn move_to_item(
    host: &mut dyn ServerHost,
    level: LevelRef,
    from: [i32; 3],
    place: &ItemPlace,
    max: i32,
) -> i32 {
    let Ok(max) = u32::try_from(max) else {
        return 0;
    };
    if max == 0 {
        return 0;
    }
    host.transaction(|host, tx| -> Result<u32, ()> {
        let Some(source) = level.capability(host, &ENERGY, from, Some(Direction::Up)) else {
            return Ok(0);
        };
        let Some(target) = place.capability(host, &ITEM_ENERGY) else {
            return Ok(0);
        };
        move_energy(host, &source, &target, max, tx).map_err(|_| ())
    })
    .unwrap_or(0)
    .min(max) as i32
}

/// Folds a wireless send into its network's statistics window: upstream
/// counts the controller's sends as the point change of its network tick.
fn note_output(level: LevelRef, network: i32, amount: i32) {
    if amount <= 0 {
        return;
    }
    let mut stats = stats_of(level, network);
    stats.record_output(amount);
    set_stats(level, network, stats);
}

/// The send half of wireless charging for one player, in their own tick
/// (their state swapped in): on a Send phase, every registered controller
/// of the player's joined network in their level sends
/// `min(buffer, limit)` into the player's eligible stacks, through the
/// item-energy capability. Spectators draw nothing, as upstream's living
/// member list does (slice 6 deviation: no separate alive read).
fn wireless_send(host: &mut dyn ServerHost, player: mod_api::PlayerRef) {
    let blacklist = blacklist_snapshot();
    let setting = wireless_setting(player.uuid());
    if setting.network == INVALID_NETWORK || setting.mode == 0 {
        return;
    }
    if player.game_mode(host) == Some(GameMode::Spectator) {
        return;
    }
    let Some(dimension) = player.dimension(&*host) else {
        return;
    };
    let Some(level) = host.level(&dimension.to_string()) else {
        return;
    };
    if wireless_phase(level.game_time(host).unwrap_or(0)) != WirelessPhase::Send {
        return;
    }
    let controllers: Vec<([i32; 3], i32, i32)> = CONTROLLER_REGISTRY
        .lock()
        .expect("the registry lock is held for one read")
        .iter()
        .filter(|(queued_level, _, network, _)| {
            *queued_level == level && *network == setting.network
        })
        .map(|(_, pos, network, limit)| (*pos, *network, *limit))
        .collect();
    for (pos, network, limit) in controllers {
        let Some(held) = energy_of(host, level, pos, Direction::Up) else {
            continue;
        };
        let mut budget = held.min(limit.max(0)).max(0);
        // Writes go through the inventory slot, not the hand place:
        // measured (probe-wireless.log, and rftoolsutility's porter
        // note), a `PlayerHand` exchange outside a click transaction
        // reports success but lands nowhere, while `PlayerSlot` writes
        // persist. The demand sample above reads by hand fine. Slots
        // resolve in upstream order with the selected hotbar slot
        // excluded (slice 7); this route stays `player_tick_post` +
        // `PlayerSlot` — do not regress it to by-UUID hand places.
        let selected = player_selected_number(&*host, player);
        for slot in wireless_player_slots(&setting, network, selected) {
            if budget <= 0 {
                break;
            }
            let place = wireless_place(player.uuid(), slot, selected);
            if item_is_blacklisted(&blacklist, host, &place) {
                continue;
            }
            let moved = move_to_item(host, level, pos, &place, budget);
            budget -= moved;
            note_output(level, network, moved);
        }
    }
}

fn offset(pos: [i32; 3], side: Direction) -> [i32; 3] {
    let delta = side.normal();
    [pos[0] + delta[0], pos[1] + delta[1], pos[2] + delta[2]]
}

/// `Direction.get3DDataValue` for `side`: its index in the connection
/// mask and in [`SIDE_PROPERTIES`].
fn side_index(side: Direction) -> usize {
    match side.normal() {
        [0, -1, 0] => 0,
        [0, 1, 0] => 1,
        [0, 0, -1] => 2,
        [0, 0, 1] => 3,
        [-1, 0, 0] => 4,
        _ => 5,
    }
}

/// Queue `pos` and its six neighbours for a connection recompute in the
/// next level pass (a network assignment changes membership without any
/// block change, so no `neighbor_changed` fires for it).
fn queue_connection_dirty(level: LevelRef, pos: [i32; 3]) {
    let dimension = level.dimension_id().to_owned();
    let mut dirty = CONNECTION_DIRTY
        .lock()
        .expect("the dirty lock is held for one queue");
    dirty.insert((dimension.clone(), pos));
    for side in Direction::ALL {
        dirty.insert((dimension.clone(), offset(pos, side)));
    }
}

/// Recompute one connector's six connection booleans from its neighbours
/// and write the state back only when the mask moved (upstream's
/// `sendBlockUpdateIfNeeded`). The write preserves every other property
/// (waterlogged included) by building on the live state.
fn refresh_connections(host: &mut dyn ServerHost, level: LevelRef, pos: [i32; 3], network: i32) {
    let blacklist = blacklist_snapshot();
    let mut sides = [false; 6];
    for side in Direction::ALL {
        let neighbour = offset(pos, side);
        sides[side_index(side)] = side_connected(
            energy_of(host, level, neighbour, side.opposite()).is_some(),
            block_is_blacklisted(&blacklist, &*host, level, neighbour),
            is_same_network(host, level, neighbour, network),
        );
    }
    let Some(state) = level.block_state(host, pos) else {
        return;
    };
    // `ServerHost` carries no state-property accessors (those live on
    // `LevelHost`), so read and rewrite through the canonical state
    // string: every property is named there, waterlogged included.
    let Some(text) = host.block_state_string(state) else {
        return;
    };
    let mut current = [false; 6];
    for (index, name) in SIDE_PROPERTIES.iter().enumerate() {
        current[index] = text.contains(&format!("{name}=true"));
    }
    if connection_mask(current) == connection_mask(sides) {
        return;
    }
    let mut next_text = text;
    for (index, name) in SIDE_PROPERTIES.iter().enumerate() {
        let value = if sides[index] { "true" } else { "false" };
        let other = if sides[index] { "false" } else { "true" };
        next_text = next_text.replace(&format!("{name}={other}"), &format!("{name}={value}"));
    }
    let Some(next) = host.block_state_id(&next_text) else {
        return;
    };
    let _ = level.set_block(host, pos, next, BlockUpdateFlags::CLIENTS);
}

/// Is the block at `pos` a device of this same network? Those are never an outside energy block
/// for the network's own plug or point.
fn is_same_network(host: &dyn ServerHost, level: LevelRef, pos: [i32; 3], network: i32) -> bool {
    let Some(block) = block_at(host, level, pos) else {
        return false;
    };
    if device_kind(&block).is_none() && block != CONTROLLER {
        return false;
    }
    let Some(entity) = host.block_entity(level, pos) else {
        return false;
    };
    let Some(data) = entity.data(host) else {
        return false;
    };
    read_int(&data, "network_id") == network
}

/// The device at `pos`, read from its block id and its saved compound.
fn device_at(host: &dyn ServerHost, level: LevelRef, pos: [i32; 3]) -> Option<Device> {
    let block = block_at(host, level, pos)?;
    let entity = host.block_entity(level, pos)?;
    let data = entity.data(host)?;
    device_from(&block, &data)
}

/// The controller at `pos` as a cycle member (slice 6): a point-kind
/// `Device` over its saved configuration and demand buffer, its last
/// sampled wireless desire carried in `desired`.
fn controller_at(host: &dyn ServerHost, level: LevelRef, pos: [i32; 3]) -> Option<Device> {
    if block_at(host, level, pos)? != CONTROLLER {
        return None;
    }
    let entity = host.block_entity(level, pos)?;
    let data = entity.data(host)?;
    let config = controller_config_from(&data);
    let mut device = Device::new(DeviceKind::Controller, config.network);
    device.capacity = live_controller_capacity(&server_config_snapshot().energy);
    device.priority = config.priority;
    device.surge = config.surge;
    device.limit = config.limit;
    device.buffer = read_int(&data, "energy");
    device.desired = CONTROLLER_DESIRED
        .lock()
        .expect("the desired lock is held for one read")
        .get(&(level, pos));
    device.clamp();
    Some(device)
}

/// The cycle member at `pos`: a device, or the controller.
fn member_at(host: &dyn ServerHost, level: LevelRef, pos: [i32; 3]) -> Option<Device> {
    device_at(host, level, pos).or_else(|| controller_at(host, level, pos))
}

/// The member command's shape, printed for a missing or unknown argument.
const MEMBER_USAGE: &str =
    "Usage: /fluxnetworks member <network> <player> <user|admin|blocked|remove>";

/// The security command's shape, printed for a missing or unknown argument.
const SECURITY_USAGE: &str =
    "Usage: /fluxnetworks security <network> <public|encrypted|private> [password]";

/// The acting player's UUID and super-admin answer (the persisted flag under
/// the config switch), or `None` from the console, which has every permission
/// (the level-4 source the device commands already require op level 2 for).
fn acting_security(host: &dyn ServerHost) -> Option<(u128, bool)> {
    let player = host.players().acting_player()?;
    let config = server_config_snapshot();
    let super_admin = is_player_super_admin(
        config.networks.enable_super_admin,
        player_record(player.uuid()).super_admin,
    );
    Some((player.uuid(), super_admin))
}

/// The acting player's access to `network` (`None`: the console, never
/// refused), from the creation record's owner and the security record.
fn acting_access(host: &dyn ServerHost, network: i32) -> Option<AccessLevel> {
    let (uuid, super_admin) = acting_security(host)?;
    let owner = network_creation(network).and_then(|record| record.owner);
    Some(access_of(
        owner,
        &network_security(network),
        uuid,
        super_admin,
    ))
}

/// The network a device (or the controller) at `pos` is joined to, or `None`
/// when no device is there.
fn device_network(host: &dyn ServerHost, level: LevelRef, pos: [i32; 3]) -> Option<i32> {
    let block = block_at(host, level, pos)?;
    if device_kind(&block).is_none() && block != CONTROLLER {
        return None;
    }
    let data = host
        .block_entity(level, pos)?
        .data(host)
        .unwrap_or_default();
    Some(read_int(&data, "network_id"))
}

/// The device owner saved on the block entity at `pos`, if any.
fn device_owner(host: &dyn ServerHost, level: LevelRef, pos: [i32; 3]) -> Option<u128> {
    let entity = host.block_entity(level, pos)?;
    let data = entity.data(host)?;
    owner_of(&data)
}

/// Whether the acting player may use the device at `pos`: an unlinked device
/// is unprotected (upstream leaves abandoned devices open,
/// `TileFluxDevice.canPlayerAccess`), a joined one admits its device owner or
/// answers its network's access, and the console is never refused.
fn may_use_device(host: &dyn ServerHost, level: LevelRef, pos: [i32; 3]) -> bool {
    let Some(network) = device_network(host, level, pos) else {
        return true;
    };
    let linked = network != INVALID_NETWORK;
    let access = if linked {
        acting_access(host, network)
    } else {
        None
    };
    device_access_allowed(
        linked,
        device_owner(host, level, pos),
        host.players().acting_player().map(|player| player.uuid()),
        access,
    )
}

/// Re-sets the device owner for a join to `target` (upstream
/// `Messages.onTileNetwork`: `e.setOwnerUUID(p.getUUID())` when the target
/// network is valid and not the device's own, `:421`). The rule is
/// [`device_owner_after_join`]; this reads the saved owner and merges the new
/// one. `Ok(false)` from the merge (already that value) is still success.
fn re_set_device_owner_on_join(
    host: &mut dyn ServerHost,
    level: LevelRef,
    pos: [i32; 3],
    target: i32,
    already_joined: bool,
) -> bool {
    let Some(entity) = host.block_entity(level, pos) else {
        return false;
    };
    let current = entity.data(host).and_then(|data| owner_of(&data));
    let joining = host.players().acting_player().map(|player| player.uuid());
    let next = device_owner_after_join(target != INVALID_NETWORK, already_joined, joining, current);
    match next {
        Some(owner) if Some(owner) != current => {
            entity.merge_data(host, device_owner_patch(owner)).is_ok()
        }
        _ => true,
    }
}

/// The block at `pos` in `level`, as its id.
fn block_at(host: &dyn ServerHost, level: LevelRef, pos: [i32; 3]) -> Option<String> {
    Some(level.block(host, pos)?.id(host))
}

/// The level the server ticks now; its block entities and capabilities are the ones a tick may
/// read. A block-entity tick is not told its level.
fn level_in_place(host: &dyn ServerHost) -> Option<LevelRef> {
    host.levels()
        .list_levels()
        .into_iter()
        .find(|level| level.in_place(host))
}

/// The level a command executes in, from the dimension its invocation named.
fn level_of(host: &dyn ServerHost, invocation: &CommandInvocation) -> Option<LevelRef> {
    invocation
        .dimension
        .id(host)
        .and_then(|id| host.level(&id))
        .or_else(|| level_in_place(host))
}

/// A device's status line, or the answer a position that holds no device gives.
fn readout(host: &mut dyn ServerHost, level: LevelRef, pos: [i32; 3]) -> String {
    let Some(block) = block_at(host, level, pos) else {
        return NO_DEVICE.to_owned();
    };
    let time = level.game_time(host).unwrap_or(0);
    let Some(entity) = host.block_entity(level, pos) else {
        return NO_DEVICE.to_owned();
    };
    let data = entity.data(host).unwrap_or_default();
    match device_from(&block, &data) {
        Some(device) => status_line(&device, pos, time),
        None if block == CONTROLLER => {
            let capacity = live_controller_capacity(&server_config_snapshot().energy);
            let buffer = read_int(&data, "energy").clamp(0, capacity.max(0));
            let wants = CONTROLLER_DESIRED
                .lock()
                .expect("the desired lock is held for one read")
                .get(&(level, pos));
            let config = controller_config_from(&data);
            let stats = stats_of(level, config.network);
            controller_status_line(&config, capacity, buffer, wants, &stats, pos, time)
        }
        None => NO_DEVICE.to_owned(),
    }
}

/// Writes a device's buffer directly (`/fluxnetworks energy`): a harness control, not upstream
/// gameplay (the same precedent as `/powah set`). Answers the value the buffer ended up with.
fn set_energy(
    host: &mut dyn ServerHost,
    level: LevelRef,
    pos: [i32; 3],
    amount: i32,
) -> Option<i32> {
    let block = block_at(host, level, pos)?;
    let entity = host.block_entity(level, pos)?;
    let data = entity.data(host).unwrap_or_default();
    let device = device_from(&block, &data)?;
    let after = amount.clamp(0, device.capacity);
    if set_int(host, entity, "energy", after) {
        Some(after)
    } else {
        None
    }
}

/// Writes one int setting of the device at `pos` (`/fluxnetworks network|priority`).
/// The controller joins a network by the same surface (slice 5): it is not an energy
/// device, but its saved compound carries the same `network_id`/`priority` settings.
fn set_device_int(
    host: &mut dyn ServerHost,
    level: LevelRef,
    pos: [i32; 3],
    key: &str,
    value: i32,
) -> bool {
    let Some(block) = block_at(host, level, pos) else {
        return false;
    };
    if device_kind(&block).is_none() && block != CONTROLLER {
        return false;
    }
    let Some(entity) = host.block_entity(level, pos) else {
        return false;
    };
    set_int(host, entity, key, value)
}

/// Merges one int key into a block entity's saved data. `Ok(false)` means "already that value",
/// which is still a successful write: a command that sets a value it already has is not an error.
fn set_int(
    host: &mut dyn ServerHost,
    entity: mod_api::BlockEntityRef,
    key: &str,
    value: i32,
) -> bool {
    let mut patch = Compound::new();
    patch.insert(key.into(), Tag::Int(value));
    entity.merge_data(host, patch).is_ok()
}

/// The saved-data patch `/fluxnetworks surge` merges: upstream's `surge_mode`
/// byte (`TransferHandler.java:227-255`), the key [`read_flag`] reads.
fn surge_patch(enabled: bool) -> Compound {
    let mut patch = Compound::new();
    patch.insert("surge_mode".into(), Tag::Byte(i8::from(enabled)));
    patch
}

/// Writes the surge switch of the device (or controller) at `pos`.
fn set_device_flag(
    host: &mut dyn ServerHost,
    level: LevelRef,
    pos: [i32; 3],
    enabled: bool,
) -> bool {
    let Some(block) = block_at(host, level, pos) else {
        return false;
    };
    if device_kind(&block).is_none() && block != CONTROLLER {
        return false;
    }
    let Some(entity) = host.block_entity(level, pos) else {
        return false;
    };
    entity.merge_data(host, surge_patch(enabled)).is_ok()
}

fn position_argument(value: Option<&CommandArgumentValue>) -> Option<[i32; 3]> {
    match value? {
        CommandArgumentValue::BlockPos(pos) => Some(*pos),
        _ => None,
    }
}

fn integer_argument(value: Option<&CommandArgumentValue>) -> Option<i32> {
    match value? {
        CommandArgumentValue::Integer(value) => Some(*value),
        _ => None,
    }
}

fn word_argument(value: Option<&CommandArgumentValue>) -> Option<&str> {
    match value? {
        CommandArgumentValue::String(word) => Some(word),
        _ => None,
    }
}

fn feedback(host: &mut dyn ServerHost, line: &str) {
    let _ = host.commands().feedback(Text::literal(line));
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Slice 7: every wireless slot class writes through `PlayerSlot` (the
    /// slice-6 route whose writes persist in `player_tick_post`): the main
    /// hand at the selected hotbar number, the off hand at -106, hotbar and
    /// armor at their own numbers.
    #[test]
    fn wireless_send_places_are_player_slots_by_class() {
        assert_eq!(
            wireless_place(42, WirelessSlot::MainHand, 3),
            ItemPlace::PlayerSlot {
                player: 42,
                slot: 3
            }
        );
        assert_eq!(
            wireless_place(42, WirelessSlot::OffHand, 3),
            ItemPlace::PlayerSlot {
                player: 42,
                slot: -106
            }
        );
        assert_eq!(
            wireless_place(42, WirelessSlot::HotBar(5), 3),
            ItemPlace::PlayerSlot {
                player: 42,
                slot: 5
            }
        );
        assert_eq!(
            wireless_place(42, WirelessSlot::Armor(102), 3),
            ItemPlace::PlayerSlot {
                player: 42,
                slot: 102
            }
        );
    }

    /// Slice 8: the table the wireless command writes is the table the
    /// per-world store reloads — replace/snapshot round-trip through the
    /// runtime text format, still bounded by the live table's cap. The
    /// table is restored afterwards, so a parallel reader sees no change.
    #[test]
    fn wireless_settings_round_trip_through_replace_and_snapshot() {
        use std::collections::BTreeMap;
        let saved = wireless_snapshot();
        let mut want = BTreeMap::new();
        want.insert(
            42,
            WirelessSetting {
                network: 77,
                mode: 3,
            },
        );
        want.insert(
            43,
            WirelessSetting {
                network: 78,
                mode: 9,
            },
        );
        replace_wireless_settings(want.clone());
        assert_eq!(wireless_setting(42), want[&42]);
        assert_eq!(wireless_setting(43), want[&43]);
        assert_eq!(
            wireless_setting(44),
            WirelessSetting::default(),
            "an absent player keeps the default (never-configured)"
        );
        assert_eq!(
            crate::runtime::parse_wireless_store(&crate::runtime::format_wireless_store(
                &wireless_snapshot()
            )),
            want,
            "snapshot -> store text -> parse is the map replace loaded"
        );
        let big: BTreeMap<u128, WirelessSetting> = (0..300_u128)
            .map(|uuid| {
                (
                    uuid,
                    WirelessSetting {
                        network: 1,
                        mode: 3,
                    },
                )
            })
            .collect();
        replace_wireless_settings(big);
        let snapshot = wireless_snapshot();
        assert_eq!(
            snapshot.len(),
            WIRELESS_CAP,
            "the cap still bounds the loaded table"
        );
        assert!(
            snapshot.contains_key(&299) && !snapshot.contains_key(&0),
            "the oldest (smallest-UUID) entries drop first"
        );
        replace_wireless_settings(saved);
    }

    /// Slice 31: the security table replace/snapshot round-trips through the
    /// store text, a network with no record reads the public default, and the
    /// cap bounds the loaded table (the wireless table's shape).
    #[test]
    fn security_records_round_trip_through_replace_and_snapshot() {
        use std::collections::BTreeMap;
        let saved = security_snapshot();
        let mut want = BTreeMap::new();
        want.insert(
            7001,
            NetworkSecurity {
                level: SecurityLevel::Encrypted,
                password: "hunter2".to_string(),
                members: vec![(0x4e8e_u128, AccessLevel::User)],
            },
        );
        want.insert(7002, NetworkSecurity::default());
        replace_security_records(want.clone());
        assert_eq!(network_security(7001), want[&7001]);
        assert_eq!(
            network_security(7003),
            NetworkSecurity::default(),
            "a never-touched network is public"
        );
        assert_eq!(
            parse_security_store(&format_security_store(&security_snapshot())),
            want,
            "snapshot -> store text -> parse is the map replace loaded"
        );
        let big: BTreeMap<i32, NetworkSecurity> = (0..SECURITY_CAP as i32 + 1)
            .map(|id| (id, NetworkSecurity::default()))
            .collect();
        replace_security_records(big);
        assert_eq!(
            security_snapshot().len(),
            SECURITY_CAP,
            "the cap still bounds the loaded table"
        );
        replace_security_records(saved);
    }

    /// The device owner's placement patch is the saved key the access guard
    /// reads back: one `player_uuid` string, and nothing on an absent key.
    #[test]
    fn the_device_owner_patch_reads_back_as_the_placing_player() {
        let uuid = 0xbeef_u128;
        assert_eq!(owner_of(&device_owner_patch(uuid)), Some(uuid));
        assert_eq!(owner_of(&Compound::new()), None);
        // A malformed saved value is no owner, never a panic.
        let mut bad = Compound::new();
        bad.insert("player_uuid".into(), Tag::String("nope".into()));
        assert_eq!(owner_of(&bad), None);
    }

    /// Slice 49: a broken device's carry patch puts the saved owner on the payload
    /// vanilla placement merges, beside the configuration and the energy; an unowned
    /// carry writes no owner key at all.
    #[test]
    fn the_carry_patch_carries_the_device_owner() {
        let owner = 0x4041_98aa_cc64_3021_9fdf_8766_c0d0_096c_u128;
        let carry = DeviceCarry {
            energy: 500,
            network: 7001,
            priority: 0,
            surge: false,
            limit: DEFAULT_LIMIT,
            owner: Some(owner),
        };
        let payload = |patch: &Compound| match patch.get(&BLOCK_ENTITY_DATA_COMPONENT.into()) {
            Some(Tag::Compound(payload)) => payload.clone(),
            _ => Compound::new(),
        };
        let patch = carry_patch(&carry, PLUG);
        let carried = payload(&patch);
        assert_eq!(owner_of(&carried), Some(owner));
        assert_eq!(read_int(&carried, "network_id"), 7001);
        assert_eq!(read_int(&carried, "energy"), 500);
        let unowned = payload(&carry_patch(
            &DeviceCarry {
                owner: None,
                ..carry
            },
            PLUG,
        ));
        assert_eq!(
            unowned.get(&DEVICE_OWNER_KEY.into()),
            None,
            "an unowned device carries no player_uuid"
        );
    }

    /// Slice 9/10: the table `config_loading`/`config_reloading` applies
    /// is the table the neighbour scans and the press gate read —
    /// replace/snapshot through the runtime config text, restored
    /// afterwards so a parallel reader sees no change.
    #[test]
    fn server_config_round_trips_through_replace_and_snapshot() {
        let saved = server_config_snapshot();
        apply_server_config_text(
            "[general]\nenableFluxRecipe = false\n\
             blockBlacklistStrings = [\"minecraft:stone\", \"fluxnetworks:basic_flux_storage\"]\n\
             itemBlackListStrings = [\"fluxnetworks:flux_dust\"]\n",
        );
        let live = server_config_snapshot();
        assert!(
            !live.enable_flux_recipe,
            "the press gate reads the loaded [general] switch"
        );
        assert!(block_blacklisted(&live.blacklist, "minecraft:stone"));
        assert!(block_blacklisted(
            &live.blacklist,
            "fluxnetworks:basic_flux_storage"
        ));
        assert!(item_blacklisted(&live.blacklist, "fluxnetworks:flux_dust"));
        assert_eq!(live.blacklist, blacklist_snapshot());
        assert_eq!(
            parse_server_config(&format_server_config(&live)),
            live,
            "snapshot -> config text -> parse is the map replace loaded"
        );
        replace_server_config(saved);
    }

    /// Slice 2: the site of "creating flux" is an obsidian click with a bedrock or flux-block
    /// base two below it (upstream's `EventHandler.onPlayerInteract`). The ids are the jar's and
    /// the base test is the runtime's, so this pins the glue to both.
    #[test]
    fn a_creation_site_is_obsidian_on_a_bedrock_or_flux_block_base() {
        assert!(flux_creation_site(
            "minecraft:obsidian",
            "minecraft:bedrock"
        ));
        assert!(flux_creation_site(
            "minecraft:obsidian",
            "fluxnetworks:flux_block"
        ));
        assert!(
            !flux_creation_site("minecraft:stone", "minecraft:bedrock"),
            "only obsidian is the crusher"
        );
        assert!(
            !flux_creation_site("minecraft:obsidian", "minecraft:stone"),
            "stone is not a base"
        );
        assert!(
            !flux_creation_site("minecraft:obsidian", "minecraft:obsidian"),
            "an obsidian base is not a base"
        );
    }

    /// The review finding (2026-11-18): every usage acts on a device at player-chosen
    /// coordinates, so a level-0 registration let any player create or erase FE and
    /// reassign another player's network. Operator-only is the fix; this test fails on
    /// a `Command::new` registration (level 0). Slice 31 keeps that split: the member
    /// and security edits are upstream's GUI surface, registered self-service and
    /// enforced by the handler's access check instead.
    #[test]
    fn the_device_commands_are_operator_only() {
        let mut commands = Vec::new();
        declare_commands(&mut commands);
        assert_eq!(commands.len(), 12, "every usage is declared");
        for command in &commands {
            assert!(
                command.usage.starts_with("fluxnetworks "),
                "{} is this mod's",
                command.usage
            );
            if command.usage.contains("superadmin <target") {
                assert_eq!(
                    command.level, 3,
                    "{} sets another player's flag: level 3, upstream's \
                     others-branch gate (FluxCommands.java:48)",
                    command.usage
                );
            } else if command.usage.contains("wireless")
                || command.usage.contains("superadmin <enable")
                || command.usage.contains("member")
                || command.usage.contains("security")
            {
                assert_eq!(
                    command.level, 0,
                    "{} sets only the caller's own setting or is gated by the \
                     handler's access check",
                    command.usage
                );
            } else {
                assert_eq!(
                    command.level, 2,
                    "{} is an administrative harness control",
                    command.usage
                );
            }
        }
    }

    /// The review finding (2026-11-18): the limiter kept one entry per network id without
    /// a bound, and the operator command can mint new ids, so the table (and the linear
    /// search over it) grew for as long as someone kept doing that.
    #[test]
    fn the_limiter_table_is_bounded() {
        let mut limiters = BoundedLimiter::default();
        let ids = (LIMITER_CAP as i32) * 4;
        for id in 0..ids {
            limiters.set(id, id);
        }
        assert_eq!(
            limiters.len(),
            LIMITER_CAP,
            "the table keeps at most {LIMITER_CAP} networks"
        );
        assert_eq!(limiters.get(&(ids - 1)), ids - 1, "the newest is kept");
        assert_eq!(limiters.get(&0), 0, "the oldest is forgotten");
        // Updating a remembered network does not grow the table or move its slot.
        limiters.set(3, 99);
        assert_eq!(limiters.len(), LIMITER_CAP);
        assert_eq!(limiters.get(&3), 99);
        limiters.clear();
        assert_eq!(limiters.len(), 0, "a world change drops every entry");
    }

    /// Slice 13: the joined-networks table the cap counts — distinct
    /// ids per player, a re-join of the same id does not grow the set,
    /// and other players are untouched.
    #[test]
    fn the_joined_networks_table_counts_distinct_ids_per_player() {
        const PLAYER: u128 = 0xf17e_0001;
        const OTHER: u128 = 0xf17e_0002;
        note_joined_network(PLAYER, 901);
        note_joined_network(PLAYER, 901);
        note_joined_network(PLAYER, 902);
        note_joined_network(OTHER, 901);
        assert_eq!(joined_networks(PLAYER), vec![901, 902]);
        assert_eq!(joined_networks(OTHER), vec![901]);
        assert!(joined_networks(0xf17e_0003).is_empty());
        PLAYER_STORE
            .lock()
            .expect("the player-store lock is held for one cleanup")
            .retain(|(uuid, _)| *uuid != PLAYER && *uuid != OTHER);
    }

    /// Slice 14: the flag setter answers whether the value changed
    /// (upstream's `setSuperAdmin`, `FluxPlayerData.java:27-33`) — the
    /// activation reply is sent only on a change.
    #[test]
    fn the_flag_setter_reports_only_changes() {
        const PLAYER: u128 = 0xf17e_0004;
        assert!(!player_record(PLAYER).super_admin);
        assert!(set_super_admin_flag(PLAYER, true));
        assert!(!set_super_admin_flag(PLAYER, true));
        assert!(player_record(PLAYER).super_admin);
        assert!(set_super_admin_flag(PLAYER, false));
        assert!(!set_super_admin_flag(PLAYER, false));
        PLAYER_STORE
            .lock()
            .expect("the player-store lock is held for one cleanup")
            .retain(|(uuid, _)| *uuid != PLAYER);
    }

    #[test]
    fn only_the_five_devices_declare_a_buffer() {
        for (block, capacity, transfer) in DEVICES {
            let buffer = buffer_of(block).expect("a device declares a buffer");
            assert_eq!(buffer.capacity, capacity, "{block}'s capacity");
            assert_eq!(buffer.max_insert, transfer, "{block}'s insert per call");
            assert_eq!(buffer.max_extract, transfer, "{block}'s extract per call");
            assert_eq!(
                buffer.insert_faces, [true; 6],
                "{block} takes FE from every face"
            );
            assert_eq!(
                buffer.extract_faces, [true; 6],
                "{block} gives FE from every face"
            );
        }
        assert_eq!(
            buffer_of("othermod:machine"),
            None,
            "a foreign block is never declared"
        );
        assert_eq!(buffer_of("minecraft:furnace"), None, "nor a vanilla one");
    }

    #[test]
    fn a_device_read_from_its_compound_keeps_its_settings() {
        let mut nbt = Compound::new();
        nbt.insert("network_id".into(), Tag::Int(10));
        nbt.insert("priority".into(), Tag::Int(5));
        nbt.insert("surge_mode".into(), Tag::Byte(1));
        nbt.insert("limit".into(), Tag::Int(1234));
        nbt.insert("energy".into(), Tag::Int(4321));
        let device = device_from(PLUG, &nbt).expect("a plug is a device");
        assert_eq!(device.kind, DeviceKind::Plug);
        assert_eq!(device.network, 10);
        assert_eq!(device.priority, 5);
        assert!(device.surge);
        assert_eq!(device.limit, 1234);
        assert_eq!(device.capacity, DEFAULT_LIMIT);
        assert_eq!(device.buffer, 4321);
    }

    #[test]
    fn the_surge_patch_round_trips_into_the_device_priority() {
        let patch = surge_patch(true);
        assert_eq!(patch.get(&"surge_mode".into()), Some(&Tag::Byte(1)));
        let mut nbt = Compound::new();
        for (key, tag) in patch {
            nbt.insert(key, tag);
        }
        let point = device_from(POINT, &nbt).expect("a point is a device");
        assert!(point.surge);
        assert_eq!(
            point.effective_priority(),
            PRI_GAIN_MAX,
            "the surged device answers the gain priority"
        );
        assert_eq!(
            surge_patch(false).get(&"surge_mode".into()),
            Some(&Tag::Byte(0))
        );
    }

    #[test]
    fn a_fresh_device_has_no_network_and_its_tier_defaults() {
        let empty = Compound::new();
        let plug = device_from(POINT, &empty).expect("a point is a device");
        assert_eq!(
            plug.network, INVALID_NETWORK,
            "no network_id means unlinked"
        );
        assert_eq!(plug.priority, 0);
        assert!(!plug.surge);
        assert_eq!(plug.limit, DEFAULT_LIMIT);
        assert_eq!(plug.buffer, 0);

        let herculean = device_from(HERCULEAN_STORAGE, &empty).expect("a storage is a device");
        assert_eq!(herculean.capacity, HERCULEAN_CAPACITY);
        assert_eq!(
            herculean.limit, HERCULEAN_TRANSFER,
            "its tier's transfer by default"
        );
        let gargantuan = device_from(GARGANTUAN_STORAGE, &empty).expect("a storage is a device");
        assert_eq!(gargantuan.capacity, GARGANTUAN_CAPACITY);
        assert_eq!(gargantuan.limit, GARGANTUAN_TRANSFER);
        let basic = device_from(BASIC_STORAGE, &empty).expect("a storage is a device");
        assert_eq!(basic.capacity, BASIC_CAPACITY);
        assert_eq!(basic.limit, BASIC_TRANSFER);

        assert_eq!(
            device_from(CONTROLLER, &empty),
            None,
            "the controller has no network role"
        );
        assert_eq!(device_from("minecraft:furnace", &empty), None);
    }

    #[test]
    fn the_readout_is_the_line_the_e2e_parses() {
        let mut plug = Device::new(DeviceKind::Plug, 1);
        plug.buffer = 120_000;
        plug.limit = 800_000;
        plug.capacity = 800_000;
        assert_eq!(
            status_line(&plug, [1, 100, 0], 412),
            "Flux Plug at 1,100,0: 120000/800000 FE (comparator 3, network 1, limit 800000 FE/t, priority 0, t=412)"
        );

        let mut point = Device::new(DeviceKind::Point, 1);
        point.limit = 800_000;
        point.capacity = 800_000;
        point.desired = 120_000;
        assert_eq!(
            status_line(&point, [3, 100, 0], 413),
            "Flux Point at 3,100,0: 0/800000 FE (comparator 0, network 1, limit 800000 FE/t, priority 0, wants 120000, t=413)"
        );

        let mut storage = Device::new(DeviceKind::Storage, INVALID_NETWORK);
        storage.capacity = HERCULEAN_CAPACITY;
        storage.limit = HERCULEAN_TRANSFER;
        storage.buffer = 15_880_000;
        // Vanilla's container formula: 1 + floor(14 * 15,880,000 / 16,000,000) = 14.
        assert_eq!(
            status_line(&storage, [0, 100, 0], 414),
            "Flux Storage at 0,100,0: 15880000/16000000 FE (comparator 14, network none, limit 120000 FE/t, priority -1000000, t=414)"
        );
    }

    #[test]
    fn a_command_path_is_ours_only_for_the_four_usages() {
        let our = |sub: &str| vec!["fluxnetworks".to_owned(), sub.to_owned()];
        assert_eq!(subcommand(&our("info")), Some(Subcommand::Info));
        assert_eq!(subcommand(&our("energy")), Some(Subcommand::Energy));
        assert_eq!(subcommand(&our("network")), Some(Subcommand::Network));
        assert_eq!(subcommand(&our("priority")), Some(Subcommand::Priority));
        assert_eq!(subcommand(&our("surge")), Some(Subcommand::Surge));
        assert_eq!(subcommand(&our("wireless")), Some(Subcommand::Wireless));
        assert_eq!(subcommand(&our("member")), Some(Subcommand::Member));
        assert_eq!(subcommand(&our("security")), Some(Subcommand::Security));
        assert_eq!(
            subcommand(&our("nothing")),
            None,
            "an unknown subcommand is not ours"
        );
        assert_eq!(
            subcommand(&["othermod".to_owned(), "info".to_owned()]),
            None,
            "another mod's root is not ours"
        );
        assert_eq!(subcommand(&our("")), None);
    }

    /// Slice 3: the jar's storage-upgrade file (shaped pattern, tag ingredient in object
    /// form) decodes to the runtime's pattern; a wrong type, a short pattern or a missing
    /// key refuse the file.
    #[test]
    fn a_jar_storage_upgrade_file_decodes() {
        let json = r#"{"category":"misc","group":"fluxnetworks","pattern":["bbb","g g","bbb"],
            "key":{"b":{"item":"fluxnetworks:basic_flux_storage"},"g":{"tag":"c:glass_panes"}},
            "result":{"id":"fluxnetworks:herculean_flux_storage","count":1}}"#;
        let value = decode_storage_recipe(json).expect("the jar shape decodes");
        let upgrade = value.upgrade().expect("the value is a recipe");
        assert_eq!(upgrade.result(), "fluxnetworks:herculean_flux_storage");
        assert_eq!(upgrade.count(), 1);
        assert_eq!(
            upgrade.cells()[3],
            PatternCell::Tagged("c:glass_panes".to_owned())
        );
        assert_eq!(upgrade.cells()[4], PatternCell::Empty);

        let shipped = r#"{"type":"fluxnetworks:flux_storage_recipe","pattern":["bbb","g g","bbb"],
            "key":{"b":"fluxnetworks:basic_flux_storage","g":"minecraft:glass_pane"},
            "result":{"id":"fluxnetworks:herculean_flux_storage","count":1}}"#;
        assert!(
            decode_storage_recipe(shipped).is_ok(),
            "the shipped string form decodes too"
        );

        let wrong_type = shipped.replace("flux_storage_recipe", "config_wipe_recipe");
        assert!(decode_storage_recipe(&wrong_type).is_err());
        let short = shipped.replace(r#"["bbb","g g","bbb"]"#, r#"["bbb","g g"]"#);
        assert!(decode_storage_recipe(&short).is_err());
        let missing_key = shipped.replace(r#""bbb","g g","bbb""#, r#""bbb","g x","bbb""#);
        assert!(decode_storage_recipe(&missing_key).is_err());
    }

    /// Slice 3: a jar config-wipe file (one object ingredient) decodes; two ingredients or a
    /// tagged ingredient refuse (upstream's files name one item each).
    #[test]
    fn a_jar_config_wipe_file_decodes() {
        let json = r#"{"ingredients":[{"item":"fluxnetworks:flux_plug"}],
            "result":{"id":"fluxnetworks:flux_plug","count":1}}"#;
        let value = decode_wipe_recipe(json).expect("the jar shape decodes");
        let wipe = value.wipe().expect("the value is a recipe");
        assert_eq!(wipe.ingredient(), "fluxnetworks:flux_plug");
        assert_eq!(wipe.result(), "fluxnetworks:flux_plug");

        let two = r#"{"ingredients":[{"item":"fluxnetworks:flux_plug"},{"item":"fluxnetworks:flux_plug"}],
            "result":{"id":"fluxnetworks:flux_plug","count":1}}"#;
        assert!(decode_wipe_recipe(two).is_err());
        let tagged = r#"{"ingredients":[{"tag":"c:glass_panes"}],
            "result":{"id":"fluxnetworks:flux_plug","count":1}}"#;
        assert!(decode_wipe_recipe(tagged).is_err());
    }

    /// Slice 3: the component reads the upgrade/wipe assemble rules need, over a plain patch.
    #[test]
    fn a_patch_answers_stored_energy_and_device_config() {
        let mut patch = Compound::new();
        assert_eq!(energy_in(&patch), None);
        assert!(!patch_has(&patch, DEVICE_CONFIG_COMPONENT));
        patch.insert(STORED_ENERGY_COMPONENT.into(), Tag::Long(1234));
        patch.insert(
            DEVICE_CONFIG_COMPONENT.into(),
            Tag::Compound(Compound::new()),
        );
        assert_eq!(energy_in(&patch), Some(1234));
        assert!(patch_has(&patch, DEVICE_CONFIG_COMPONENT));
        // An int is the same energy in a narrower stack.
        let mut narrow = Compound::new();
        narrow.insert(STORED_ENERGY_COMPONENT.into(), Tag::Int(7));
        assert_eq!(energy_in(&narrow), Some(7));
        // A removal marker is not a value.
        let mut removed = Compound::new();
        removed.insert(
            format!("!{DEVICE_CONFIG_COMPONENT}").as_str().into(),
            Tag::Byte(1),
        );
        assert!(!patch_has(&removed, DEVICE_CONFIG_COMPONENT));
    }

    /// Slice 4: a loaded herculean storage's drop patch carries its saved compound as
    /// `minecraft:block_entity_data` (typed with the block id) plus both crafting components,
    /// and an untouched storage carries nothing at all.
    #[test]
    fn a_broken_devices_patch_carries_its_saved_compound() {
        let tag = |compound: &Compound, key: &str| compound.get(&key.into()).cloned();
        let mut nbt = Compound::new();
        nbt.insert("network_id".into(), Tag::Int(4242));
        nbt.insert("priority".into(), Tag::Int(37));
        nbt.insert("surge_mode".into(), Tag::Byte(1));
        nbt.insert("limit".into(), Tag::Int(HERCULEAN_TRANSFER));
        nbt.insert("energy".into(), Tag::Int(1_234_567));
        let device = device_from(HERCULEAN_STORAGE, &nbt).expect("a storage is a device");
        let carry =
            carried_device(&device, HERCULEAN_TRANSFER, None).expect("a loaded device carries");
        let patch = carry_patch(&carry, HERCULEAN_STORAGE);

        let Some(Tag::Compound(payload)) = tag(&patch, BLOCK_ENTITY_DATA_COMPONENT) else {
            panic!("the drop carries block-entity data: {patch:?}");
        };
        assert_eq!(
            tag(&payload, "id"),
            Some(Tag::String(HERCULEAN_STORAGE.into())),
            "the payload is typed with the block entity's own id"
        );
        assert_eq!(tag(&payload, "energy"), Some(Tag::Int(1_234_567)));
        assert_eq!(tag(&payload, "network_id"), Some(Tag::Int(4242)));
        assert_eq!(tag(&payload, "priority"), Some(Tag::Int(37)));
        assert_eq!(tag(&payload, "surge_mode"), Some(Tag::Byte(1)));
        assert_eq!(
            tag(&patch, STORED_ENERGY_COMPONENT),
            Some(Tag::Long(1_234_567))
        );
        let Some(Tag::Compound(config)) = tag(&patch, DEVICE_CONFIG_COMPONENT) else {
            panic!("the drop carries its device configuration: {patch:?}");
        };
        assert_eq!(tag(&config, "network_id"), Some(Tag::Int(4242)));
        assert_eq!(tag(&config, "limit"), Some(Tag::Int(HERCULEAN_TRANSFER)));

        let empty = device_from(HERCULEAN_STORAGE, &Compound::new()).expect("a storage");
        assert_eq!(
            carried_device(&empty, HERCULEAN_TRANSFER, None),
            None,
            "an untouched storage's drop patch would be nothing: it drops plain"
        );
    }

    /// Slice 4: a crafted payload copies the source configuration's settings, and a wiped
    /// payload (no configuration) names only the type and the kept energy.
    #[test]
    fn a_crafted_payload_copies_config_or_wipes_it() {
        let mut config = Compound::new();
        config.insert("network_id".into(), Tag::Int(9));
        config.insert("priority".into(), Tag::Int(-3));
        config.insert("surge_mode".into(), Tag::Byte(0));
        config.insert("limit".into(), Tag::Int(55));
        config.insert("unrelated".into(), Tag::Int(1));
        let payload = entity_payload(HERCULEAN_STORAGE, 777, Some(&config));
        assert_eq!(
            payload.get(&"network_id".into()).cloned(),
            Some(Tag::Int(9))
        );
        assert_eq!(payload.get(&"priority".into()).cloned(), Some(Tag::Int(-3)));
        assert_eq!(payload.get(&"limit".into()).cloned(), Some(Tag::Int(55)));
        assert_eq!(
            payload.get(&"unrelated".into()),
            None,
            "only the device settings ride along"
        );

        let wiped = entity_payload(BASIC_STORAGE, 42, None);
        assert_eq!(wiped.get(&"energy".into()).cloned(), Some(Tag::Int(42)));
        assert_eq!(
            wiped.get(&"network_id".into()),
            None,
            "a wiped device rejoins no network"
        );
    }

    /// Slice 5: a controller read from its compound keeps its network, priority, surge
    /// and limit at upstream's defaults, and its status line is the line the e2e parses
    /// for `network <id>,`. Slice 6: the controller now declares its demand buffer, so
    /// the line carries its FE and sampled want like a point's — and `buffer_of`
    /// answers for it — while it is still not one of the five cycle devices
    /// `device_from` reads.
    #[test]
    fn a_controller_read_from_its_compound_keeps_its_config() {
        let mut nbt = Compound::new();
        nbt.insert("network_id".into(), Tag::Int(4242));
        nbt.insert("priority".into(), Tag::Int(37));
        nbt.insert("surge_mode".into(), Tag::Byte(1));
        nbt.insert("limit".into(), Tag::Int(800_000));
        nbt.insert("energy".into(), Tag::Int(999));
        let config = controller_config_from(&nbt);
        assert_eq!(config.network, 4242);
        assert_eq!(config.priority, 37);
        assert!(config.surge);
        assert_eq!(config.limit, 800_000);
        assert_eq!(
            controller_status_line(
                &config,
                800_000,
                999,
                120_000,
                &NetworkStatistics::default(),
                [24, 100, 18],
                99
            ),
            "Flux Controller at 24,100,18: 999/800000 FE (network 4242, limit 800000 FE/t, priority 100000, wants 120000, stats in=0 out=0 plugs=0 points=0 controllers=0 storages=0 buffer=0 stored=0, t=99)",
            "surge mode answers the gain priority, as a device's readout does"
        );

        let fresh = controller_config_from(&Compound::new());
        assert_eq!(fresh, ControllerConfig::new(INVALID_NETWORK));
        assert_eq!(
            controller_status_line(
                &fresh,
                800_000,
                0,
                0,
                &NetworkStatistics::default(),
                [24, 100, 18],
                7
            ),
            "Flux Controller at 24,100,18: 0/800000 FE (network none, limit 800000 FE/t, priority 0, wants 0, stats in=0 out=0 plugs=0 points=0 controllers=0 storages=0 buffer=0 stored=0, t=7)"
        );
        assert_eq!(
            device_from(CONTROLLER, &nbt),
            None,
            "the controller is still not one of the five energy devices"
        );
        let buffer =
            buffer_of(CONTROLLER).expect("slice 6: the controller declares its demand buffer");
        assert_eq!(buffer.capacity, DEFAULT_LIMIT);
        assert_eq!(buffer.max_insert, DEFAULT_LIMIT);
        assert_eq!(buffer.max_extract, DEFAULT_LIMIT);
    }

    /// Top-up slice: the controller readout capacity is the live handler's
    /// capacity (`live_device_sizes` for the controller: the seeded
    /// `defaultLimit` pair), below and above the tier default alike — the
    /// frozen 800000 column would print `400000/800000` under a 400000 seed.
    #[test]
    fn a_seeded_controller_reads_its_live_capacity() {
        let below = EnergyConfig {
            default_limit: 400_000,
            ..EnergyConfig::default()
        };
        assert_eq!(live_controller_capacity(&below), 400_000);
        let config = controller_config_from_energy(&Compound::new(), &below);
        assert_eq!(
            controller_status_line(
                &config,
                live_controller_capacity(&below),
                0,
                0,
                &NetworkStatistics::default(),
                [24, 100, 18],
                7
            ),
            "Flux Controller at 24,100,18: 0/400000 FE (network none, limit 400000 FE/t, priority 0, wants 0, stats in=0 out=0 plugs=0 points=0 controllers=0 storages=0 buffer=0 stored=0, t=7)"
        );
        let above = EnergyConfig {
            default_limit: 1_200_000,
            ..EnergyConfig::default()
        };
        assert_eq!(live_controller_capacity(&above), 1_200_000);
        let config = controller_config_from_energy(&Compound::new(), &above);
        assert_eq!(
            controller_status_line(
                &config,
                live_controller_capacity(&above),
                1_200_000,
                0,
                &NetworkStatistics::default(),
                [24, 100, 18],
                7
            ),
            "Flux Controller at 24,100,18: 1200000/1200000 FE (network none, limit 1200000 FE/t, priority 0, wants 0, stats in=0 out=0 plugs=0 points=0 controllers=0 storages=0 buffer=0 stored=0, t=7)"
        );
        assert_eq!(
            live_controller_capacity(&EnergyConfig::default()),
            DEFAULT_LIMIT,
            "unseeded, the controller capacity is the upstream default"
        );
    }

    /// Slice 27: the controller's readout carries the network statistics
    /// columns in one stable shape the e2e parses (`in=`/`out=` FE/t, the
    /// member counts, the summed buffer and stored energy), and `t=` stays the
    /// last field so the existing parsers keep working.
    #[test]
    fn the_controller_line_carries_the_network_statistics() {
        let mut stats = NetworkStatistics::default();
        for _ in 0..crate::runtime::STATS_WINDOW {
            stats.record_tick(120_000, 60_000);
        }
        stats.census(
            [
                (DeviceKind::Plug, 10),
                (DeviceKind::Point, 20),
                (DeviceKind::Storage, 40),
            ]
            .into_iter(),
        );
        let line = controller_status_line(
            &ControllerConfig::new(10),
            800_000,
            100,
            0,
            &stats,
            [1, 100, 0],
            412,
        );
        assert!(
            line.contains(
                "stats in=120000 out=60000 plugs=1 points=1 controllers=0 storages=1 buffer=30 stored=40"
            ),
            "{line}"
        );
        assert!(line.ends_with("t=412)"), "{line}");
    }

    /// Slice 5: a broken joined controller's drop patch carries its configuration as
    /// `device_config` and as the payload vanilla placement applies — and no stored
    /// energy and no payload `energy` while its buffer is empty, because an empty
    /// buffer carries nothing (slice 6 keeps that rule once the buffer exists).
    /// A controller holding FE carries it like a device does (upstream always
    /// writes `stored_energy = getTransferBuffer()`).
    #[test]
    fn a_broken_controllers_patch_carries_config_without_energy() {
        let tag = |compound: &Compound, key: &str| compound.get(&key.into()).cloned();
        let carry = carried_controller_with(&ControllerConfig::new(4242), DEFAULT_LIMIT)
            .expect("a joined controller carries");
        let patch = controller_carry_patch(&carry, CONTROLLER, 0);

        let Some(Tag::Compound(payload)) = tag(&patch, BLOCK_ENTITY_DATA_COMPONENT) else {
            panic!("the drop carries block-entity data: {patch:?}");
        };
        assert_eq!(tag(&payload, "id"), Some(Tag::String(CONTROLLER.into())));
        assert_eq!(tag(&payload, "network_id"), Some(Tag::Int(4242)));
        assert_eq!(
            payload.get(&"energy".into()),
            None,
            "config-only: no energy key"
        );
        let Some(Tag::Compound(config)) = tag(&patch, DEVICE_CONFIG_COMPONENT) else {
            panic!("the drop carries its device configuration: {patch:?}");
        };
        assert_eq!(tag(&config, "network_id"), Some(Tag::Int(4242)));
        assert_eq!(
            patch.get(&STORED_ENERGY_COMPONENT.into()),
            None,
            "config-only: no stored energy rides along"
        );

        // Slice 6: a controller holding FE in its demand buffer carries that
        // FE too, as a device's drop does — otherwise breaking it would
        // destroy the energy the harness reads back.
        let charged = controller_carry_patch(&carry, CONTROLLER, 50_000);
        assert_eq!(
            tag(&charged, STORED_ENERGY_COMPONENT),
            Some(Tag::Long(50_000))
        );
        let Some(Tag::Compound(payload)) = tag(&charged, BLOCK_ENTITY_DATA_COMPONENT) else {
            panic!("the charged drop carries block-entity data: {charged:?}");
        };
        assert_eq!(tag(&payload, "energy"), Some(Tag::Int(50_000)));
        assert_eq!(tag(&payload, "network_id"), Some(Tag::Int(4242)));
    }

    /// Slice 6: rewriting a storage item's held energy preserves the rest of
    /// its placement payload (network, priority, limit), so charging a
    /// carried stack in hand does not wipe its configuration.
    #[test]
    fn a_rewritten_payload_keeps_its_configuration() {
        let mut payload = Compound::new();
        payload.insert("id".into(), Tag::String(HERCULEAN_STORAGE.into()));
        payload.insert("energy".into(), Tag::Int(5));
        payload.insert("network_id".into(), Tag::Int(55));
        payload.insert("priority".into(), Tag::Int(37));
        payload.insert("limit".into(), Tag::Int(120_000));
        assert_eq!(payload_energy(&payload), 5);
        let rewritten = payload_with_energy(&payload, 777);
        assert_eq!(payload_energy(&rewritten), 777);
        assert_eq!(
            rewritten.get(&"network_id".into()).cloned(),
            Some(Tag::Int(55))
        );
        assert_eq!(
            rewritten.get(&"priority".into()).cloned(),
            Some(Tag::Int(37))
        );
        assert_eq!(
            rewritten.get(&"limit".into()).cloned(),
            Some(Tag::Int(120_000))
        );
        assert_eq!(
            payload_energy(&Compound::new()),
            0,
            "a plain stack holds nothing"
        );
    }

    /// Slice 11: a fresh device (no stored `limit`) takes the live
    /// `[energy]` defaults at read — `defaultLimit` for a plug/point/
    /// controller, its tier pair for a storage — while a stored `limit`
    /// (the carry paths write one) still wins, as upstream's per-device
    /// limit does.
    #[test]
    fn a_fresh_device_takes_the_seeded_energy_defaults() {
        let seeded = EnergyConfig {
            default_limit: 400_000,
            herculean_capacity: 20_000_000,
            herculean_transfer: 150_000,
            ..EnergyConfig::default()
        };
        let empty = Compound::new();
        let plug = device_from_energy(PLUG, &empty, &seeded).expect("a plug is a device");
        assert_eq!(plug.limit, 400_000, "fresh plug limit follows defaultLimit");
        assert_eq!(
            plug.capacity, 400_000,
            "fresh plug buffer is one seeded limit"
        );
        let point = device_from_energy(POINT, &empty, &seeded).expect("a point is a device");
        assert_eq!(point.limit, 400_000);
        let storage =
            device_from_energy(HERCULEAN_STORAGE, &empty, &seeded).expect("a storage is a device");
        assert_eq!(storage.capacity, 20_000_000);
        assert_eq!(storage.limit, 150_000);
        let controller = controller_config_from_energy(&empty, &seeded);
        assert_eq!(
            controller.limit, 400_000,
            "a fresh controller starts at the seeded defaultLimit"
        );
        let mut stored = Compound::new();
        stored.insert("limit".into(), Tag::Int(1234));
        let kept = device_from_energy(PLUG, &stored, &seeded).expect("a plug is a device");
        assert_eq!(kept.limit, 1234, "a stored per-device limit still wins");
    }

    /// Slice 12: the chunk of a block position floors both axes, negatives
    /// included (a chunk is the 16x16 square the block stands in).
    #[test]
    fn chunk_of_floors_both_axes() {
        assert_eq!(chunk_of([400, 100, 0]), [25, 0]);
        assert_eq!(chunk_of([415, 100, 15]), [25, 0]);
        assert_eq!(chunk_of([-1, 64, -17]), [-1, -2]);
        assert_eq!(chunk_of([0, 0, 0]), [0, 0]);
    }

    /// Slice 12: one pass's ticket plan — joined plug/point members hold,
    /// a joined storage and an unlinked plug do not, an already-held
    /// position is not re-held, and a stale held position (its device
    /// gone) releases; with the key off, everything held releases.
    #[test]
    fn the_chunk_plan_holds_joined_non_storages_and_releases_the_rest() {
        let plug = ([402, 100, 0], Device::new(DeviceKind::Plug, 88));
        let point = ([404, 100, 0], Device::new(DeviceKind::Point, 88));
        let storage = ([401, 100, 0], Device::new(DeviceKind::Storage, 88));
        let loose = (
            [500, 100, 0],
            Device::new(DeviceKind::Plug, INVALID_NETWORK),
        );
        let members = vec![plug, point, storage, loose];
        let held = vec![[402, 100, 0], [450, 100, 0]];
        let (hold, release) = plan_chunk_holds(&members, &held, true);
        assert_eq!(hold, vec![[404, 100, 0]], "only the point is newly held");
        assert_eq!(
            release,
            vec![[450, 100, 0]],
            "the stale held position releases"
        );
        let (hold, release) = plan_chunk_holds(&members, &held, false);
        assert!(hold.is_empty(), "nothing holds while the key is off");
        assert_eq!(
            release,
            vec![[402, 100, 0], [450, 100, 0]],
            "every held position releases while the key is off"
        );
        let (hold, release) = plan_chunk_holds(&[], &held, true);
        assert!(hold.is_empty());
        assert_eq!(
            release, held,
            "no members seen: every held position releases"
        );
    }

    /// Slice 55: a broken device carries its menu cell. The saved `Items`
    /// entries of the menu's own slots ride the same `block_entity_data`
    /// payload as the settings - or a payload of their own when the device has
    /// no settings to carry - while an empty cell adds nothing (an untouched
    /// device still drops plain) and a saved stack outside the menu is never
    /// smuggled onto the item.
    #[test]
    fn a_broken_device_carries_its_menu_cell() {
        let stack = |slot: i8, id: &str, count: i32| {
            let mut entry = Compound::new();
            entry.insert("Slot".into(), Tag::Byte(slot));
            entry.insert("id".into(), Tag::String(id.into()));
            entry.insert("count".into(), Tag::Int(count));
            Tag::Compound(entry)
        };
        let dust = stack(0, "fluxnetworks:flux_dust", 16);
        let mut saved = Compound::new();
        saved.insert("Items".into(), Tag::List(vec![dust.clone()]));
        assert_eq!(saved_cell(&saved, 1), vec![dust.clone()]);

        let mut outside = Compound::new();
        outside.insert(
            "Items".into(),
            Tag::List(vec![stack(1, "fluxnetworks:flux_dust", 1)]),
        );
        assert!(
            saved_cell(&outside, 1).is_empty(),
            "slot 1 is outside the one-cell menu"
        );
        assert!(saved_cell(&Compound::new(), 1).is_empty());

        let patch = with_cell(None, HERCULEAN_STORAGE, saved_cell(&saved, 1))
            .expect("a filled cell alone is worth carrying");
        let Some(Tag::Compound(payload)) = patch.get(&BLOCK_ENTITY_DATA_COMPONENT.into()) else {
            panic!("the cell-only carry has a block entity payload: {patch:?}");
        };
        assert_eq!(
            payload.get(&"id".into()),
            Some(&Tag::String(HERCULEAN_STORAGE.into())),
            "the payload is typed with the block entity's own id"
        );
        assert_eq!(payload.get(&"Items".into()), Some(&Tag::List(vec![dust])));
        assert_eq!(
            patch.get(&STORED_ENERGY_COMPONENT.into()),
            None,
            "a cell-only carry writes no energy component"
        );

        assert_eq!(
            with_cell(None, HERCULEAN_STORAGE, Vec::new()),
            None,
            "an empty cell adds nothing: the untouched device still drops plain"
        );
        let mut settings = Compound::new();
        settings.insert(
            DEVICE_CONFIG_COMPONENT.into(),
            Tag::Compound(Compound::new()),
        );
        let both = with_cell(Some(settings), HERCULEAN_STORAGE, saved_cell(&saved, 1))
            .expect("settings and a cell ride together");
        assert!(both.contains_key(&DEVICE_CONFIG_COMPONENT.into()));
        assert!(matches!(
            both.get(&BLOCK_ENTITY_DATA_COMPONENT.into()),
            Some(Tag::Compound(payload)) if payload.get(&"Items".into()).is_some()
        ));
    }

    /// Slice 56: the comparator table answers one strength per device and
    /// announces only a change (the level pass calls
    /// `update_neighbors(OutputSignal)` exactly then).
    #[test]
    fn a_comparator_announces_only_a_changed_device_strength() {
        let dimension = "test:comparator_dimension";
        assert!(
            remember_comparator(dimension, [1, 100, 1], 0),
            "the first answer is announced"
        );
        assert!(
            !remember_comparator(dimension, [1, 100, 1], 0),
            "an unchanged answer is not"
        );
        assert!(remember_comparator(dimension, [1, 100, 1], 8));
        assert!(!remember_comparator(dimension, [1, 100, 1], 8));
        assert_eq!(comparator_signal(dimension, [1, 100, 1]), 8);
        assert_eq!(
            comparator_signal(dimension, [2, 100, 1]),
            0,
            "another device reads nothing remembered"
        );
        assert_eq!(
            comparator_signal("test:another_dimension", [1, 100, 1]),
            0,
            "the dimension is part of the key"
        );
        prune_comparators(dimension, &[]);
        assert_eq!(
            comparator_signal(dimension, [1, 100, 1]),
            0,
            "a pruned device is forgotten"
        );
        assert!(remember_comparator(dimension, [3, 100, 1], 15));
        prune_comparators(dimension, &[[3, 100, 1]]);
        assert_eq!(
            comparator_signal(dimension, [3, 100, 1]),
            15,
            "a live device survives the prune"
        );
        prune_comparators(dimension, &[]);
    }
}
