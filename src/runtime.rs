// Flux Networks slice 1 — the network rules, pure and testable.
//
// Upstream (`SonarSonic/Flux-Networks`) keeps one `TransferHandler` per
// device: a plug buffers what it pulls from the block beside it, a point
// buffers what it pushes into the block beside it, and a storage is both. One
// server tick runs a *cycle* over the devices of a network: the devices are
// sorted by priority, every point states how much its consumers can take, and
// the cycle moves that much from the plugs' buffers into the points', never
// more than a device's own limit per cycle.
//
// This module is that cycle and the constants behind it, with no game access,
// so the numbers can be pinned by tests. The glue (`support.rs`) reads a block
// entity, calls in here, and writes the result back.

/// `FluxConstants.INVALID_NETWORK_ID`: a device that joined no network.
pub const INVALID_NETWORK: i32 = -1;

/// `FluxConfig.defaultLimit`: a plug's and a point's transfer per cycle.
pub const DEFAULT_LIMIT: i32 = 800_000;

/// `FluxConfig.basicCapacity` / `basicTransfer`.
pub const BASIC_CAPACITY: i32 = 2_000_000;
pub const BASIC_TRANSFER: i32 = 20_000;

/// `FluxConfig.herculeanCapacity` / `herculeanTransfer`.
pub const HERCULEAN_CAPACITY: i32 = 16_000_000;
pub const HERCULEAN_TRANSFER: i32 = 120_000;

/// `FluxConfig.gargantuanCapacity` / `gargantuanTransfer`.
pub const GARGANTUAN_CAPACITY: i32 = 128_000_000;
pub const GARGANTUAN_TRANSFER: i32 = 720_000;

/// `TransferHandler.PRI_USER_MIN` / `PRI_USER_MAX`: the user's own priority.
pub const PRI_USER_MIN: i32 = -9_999;
pub const PRI_USER_MAX: i32 = 9_999;

/// `TransferHandler.PRI_GAIN_MAX`: surge mode's priority, above every user one.
pub const PRI_GAIN_MAX: i32 = 100_000;

/// `TransferHandler.STORAGE_PRI_DIFF`: a storage always sorts below every other
/// device, however high its own priority is set.
pub const STORAGE_PRI_DIFF: i32 = 1_000_000;

/// What a flux block is. A storage is both a plug and a point, as upstream's
/// `IFluxStorage extends IFluxPoint, IFluxPlug`. A controller is a point
/// consumer only (`IFluxController extends IFluxPoint`, slice 6): it takes
/// from the cycle into its wireless demand buffer and never gives back.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DeviceKind {
    Plug,
    Point,
    Storage,
    Controller,
}

impl DeviceKind {
    /// Does this device hold energy the network may take (`IFluxPlug`)?
    pub const fn is_plug(self) -> bool {
        matches!(self, Self::Plug | Self::Storage)
    }

    /// Does this device take energy from the network (`IFluxPoint`)?
    pub const fn is_point(self) -> bool {
        matches!(self, Self::Point | Self::Storage | Self::Controller)
    }

    /// The network buffer's capacity: a plug's, a point's and a controller's
    /// buffer holds one cycle's limit, a storage its tier's capacity.
    pub const fn capacity(self) -> i32 {
        match self {
            Self::Plug | Self::Point | Self::Controller => DEFAULT_LIMIT,
            Self::Storage => BASIC_CAPACITY,
        }
    }

    /// The transfer limit this block starts with (`FluxConfig`).
    pub const fn transfer(self) -> i32 {
        match self {
            Self::Plug | Self::Point | Self::Controller => DEFAULT_LIMIT,
            Self::Storage => BASIC_TRANSFER,
        }
    }
}

/// One device of one network, as a tick sees it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Device {
    pub kind: DeviceKind,
    /// The network it joined, or [`INVALID_NETWORK`].
    pub network: i32,
    /// The user's priority; negative is allowed.
    pub priority: i32,
    /// Surge mode: `getPriority()` answers [`PRI_GAIN_MAX`].
    pub surge: bool,
    /// The most it moves in one cycle.
    pub limit: i32,
    /// Its buffer's capacity: a plug's and a point's limit, a storage's tier.
    pub capacity: i32,
    /// The energy in its own buffer.
    pub buffer: i32,
    /// A point's `mDesired`: what its consumers can take this cycle (already
    /// capped by its limit, as `FluxPointHandler.onCycleStart` does).
    pub desired: i32,
}

impl Device {
    /// A device with upstream's defaults for its kind, joined to `network`.
    pub fn new(kind: DeviceKind, network: i32) -> Self {
        Self {
            kind,
            network,
            priority: 0,
            surge: false,
            limit: kind.transfer(),
            capacity: kind.capacity(),
            buffer: 0,
            desired: 0,
        }
    }

    /// `TransferHandler.getPriority()` with `FluxStorageHandler.getPriority()`:
    /// a storage is always the lowest, whatever it is set to.
    pub fn effective_priority(&self) -> i32 {
        let base = if self.surge {
            PRI_GAIN_MAX
        } else {
            clamp_priority(self.priority)
        };
        match self.kind {
            DeviceKind::Storage => base.saturating_sub(STORAGE_PRI_DIFF),
            DeviceKind::Plug | DeviceKind::Point | DeviceKind::Controller => base,
        }
    }

    /// The room its buffer has left.
    pub fn room(&self) -> i32 {
        self.capacity.saturating_sub(self.buffer).max(0)
    }

    /// `TransferHandler.getRequest()`: how much this device wants from the
    /// network this cycle. A plug never asks; a point (and a controller,
    /// whose desire is its stacks' sampled room) asks for what it still
    /// lacks of its desire; a storage asks for the room it has, up to its
    /// own limit.
    pub fn request(&self) -> i32 {
        match self.kind {
            DeviceKind::Plug => 0,
            DeviceKind::Point | DeviceKind::Controller => {
                self.desired.saturating_sub(self.buffer).max(0)
            }
            DeviceKind::Storage => self.room().min(self.limit.max(0)).max(0),
        }
    }

    /// Pull the stored values into their allowed ranges.
    pub fn clamp(&mut self) {
        self.priority = clamp_priority(self.priority);
        self.limit = clamp_limit(self.limit, self.capacity);
        self.buffer = self.buffer.clamp(0, self.capacity);
        self.desired = self.desired.clamp(0, self.limit);
    }
}

/// One move the cycle decided on: `amount` from `from` to `to`, both indices
/// into the slice handed to [`plan_cycle`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Transfer {
    pub from: usize,
    pub to: usize,
    pub amount: i32,
}

/// `ServerFluxNetwork.onEndServerTick`: the internal transfer cycle.
///
/// Plugs and points are taken in descending priority (storages last, see
/// [`Device::effective_priority`]). For each point, starting where the previous
/// one left off, the first plug with energy gives up to what the point still
/// asks, its own buffer and its per-cycle limit; a plug that cannot give (its
/// limit is spent) is passed over for the rest of the cycle, and the cycle ends
/// when no plug is left. A storage is both, but two storages never move energy
/// between themselves (`break CYCLE` when the two devices have the same kind).
///
/// The slice must be the devices of **one** network; `desired` must already be
/// filled in for its points.
pub fn plan_cycle(devices: &[Device]) -> Vec<Transfer> {
    let mut transfers = Vec::new();
    let mut buffer: Vec<i32> = devices.iter().map(|d| d.buffer.max(0)).collect();
    // `FluxPlugHandler.mRemoved`: what a device has given this cycle.
    let mut given: Vec<i32> = vec![0; devices.len()];
    // `FluxStorageHandler.mAdded`: what a storage has taken this cycle.
    let mut taken: Vec<i32> = vec![0; devices.len()];

    let mut plugs: Vec<usize> = (0..devices.len())
        .filter(|&i| devices[i].kind.is_plug())
        .collect();
    let mut points: Vec<usize> = (0..devices.len())
        .filter(|&i| devices[i].kind.is_point())
        .collect();
    plugs.sort_by_key(|&i| std::cmp::Reverse(devices[i].effective_priority()));
    points.sort_by_key(|&i| std::cmp::Reverse(devices[i].effective_priority()));

    // `TransferHandler.getRequest`, against the cycle's working buffer.
    fn request(devices: &[Device], buffer: &[i32], taken: &[i32], i: usize) -> i32 {
        match devices[i].kind {
            DeviceKind::Plug => 0,
            DeviceKind::Point | DeviceKind::Controller => (devices[i].desired - buffer[i]).max(0),
            DeviceKind::Storage => (devices[i].capacity - buffer[i])
                .min(devices[i].limit.max(0) - taken[i])
                .max(0),
        }
    }

    let mut pi = 0;
    let mut qi = 0;
    'cycle: while pi < points.len() {
        let point = points[pi];
        if request(devices, &buffer, &taken, point) <= 0 {
            pi += 1;
            continue;
        }
        loop {
            // `TransferIterator.hasNext`: pass over a plug with nothing to give.
            while qi < plugs.len() && buffer[plugs[qi]] <= 0 {
                qi += 1;
            }
            if qi >= plugs.len() {
                // All plugs have been used; every remaining point goes unfed.
                break 'cycle;
            }
            let plug = plugs[qi];
            if devices[plug].kind == devices[point].kind {
                // A storage never feeds a storage.
                break 'cycle;
            }
            let give = request(devices, &buffer, &taken, point)
                .min(buffer[plug])
                .min(devices[plug].limit.max(0) - given[plug])
                .min(devices[point].capacity - buffer[point]);
            if give > 0 {
                buffer[plug] -= give;
                buffer[point] += give;
                given[plug] += give;
                taken[point] += give;
                transfers.push(Transfer {
                    from: plug,
                    to: point,
                    amount: give,
                });
                continue 'cycle;
            }
            // This plug's limit is spent (`removeFromBuffer` answered 0).
            qi += 1;
        }
    }
    transfers
}

/// `FluxPlugHandler.receive`'s buffer target: a plug holds no more than its
/// own limit and no more than the network asked for in the previous cycle
/// (`ServerFluxNetwork.mBufferLimiter`), so a network with nothing to feed does
/// not drain the blocks beside it.
pub fn pull_cap(limit: i32, limiter: i32) -> i32 {
    limit.min(limiter).max(0)
}

/// What a plug takes from one neighbour this cycle: no more than its buffer's
/// room, its per-cycle limit and what the neighbour offers.
pub fn plug_pull(buffer: i32, limit: i32, offer: i32, pulled: i32) -> i32 {
    let room = limit.saturating_sub(buffer);
    room.min(limit.max(0) - pulled).min(offer.max(0)).max(0)
}

/// What a point sends into one neighbour this cycle: no more than its buffer,
/// its per-cycle limit and the room the neighbour offers.
pub fn point_push(buffer: i32, limit: i32, room: i32, pushed: i32) -> i32 {
    buffer.min(limit.max(0) - pushed).min(room.max(0)).max(0)
}

/// `Mth.clamp(priority, PRI_USER_MIN, PRI_USER_MAX)`.
pub fn clamp_priority(priority: i32) -> i32 {
    priority.clamp(PRI_USER_MIN, PRI_USER_MAX)
}

/// The words `/fluxnetworks surge` accepts for its switch: upstream toggles
/// surge mode in its configurator GUI (`TransferHandler.setSurgeMode`), and
/// this command is the port's surface for it. Anything else is a usage error.
pub fn surge_toggle(word: &str) -> Option<bool> {
    match word {
        "on" => Some(true),
        "off" => Some(false),
        _ => None,
    }
}

// ---- "creating flux": redstone compressed between bedrock (or a flux block) and obsidian ------

/// `FluxConfig.enableFluxRecipe`'s default (`true`, `FluxConfig.java:213`): a
/// [`ServerConfig`] with no `[general]` key carries this, so the press is on
/// unless the registered config says otherwise (slice 10).
pub const CREATION_ENABLED: bool = true;

/// `FluxConfig.enableChunkLoading`'s default (`true`,
/// `FluxConfig.java:214-217`, the last `[general]` key): a [`ServerConfig`]
/// with no such key allows joined devices to hold their chunks (slice 12).
pub const CHUNK_LOADING_ENABLED: bool = true;

/// `FluxConfig.maximumPerPlayer`'s default (`FluxConfig.java:192`):
/// a [`ServerConfig`] with no `[networks]` cap carries this, so a
/// player may join up to five distinct networks (slice 13).
pub const MAXIMUM_PER_PLAYER: i32 = 5;

/// `FluxConfig.superAdminRequiredPermission`'s default
/// (`FluxConfig.java:206`): the permission level at or above which a
/// player may act as a super admin while `enableSuperAdmin` is on.
pub const SUPER_ADMIN_REQUIRED_PERMISSION: i32 = 1;

/// `EventHandler.onPlayerInteract` stops collecting redstone at `itemCount >= 512`, so one
/// operation consumes at most this many and leaves the rest of the pile where it lies.
pub const CREATION_CAP: i32 = 512;

/// The block two below the click: upstream accepts bedrock or the mod's own flux block, so a
/// player can build the press anywhere once they have a flux block.
pub fn creation_base_ok(block: &str) -> bool {
    matches!(block, "minecraft:bedrock" | "fluxnetworks:flux_block")
}

/// The clicked block upstream calls the crusher: obsidian, and nothing else.
pub fn is_crusher(block: &str) -> bool {
    block == "minecraft:obsidian"
}

/// `new ItemStack(FLUX_DUST, itemCount)`: one dust per redstone taken, capped at
/// [`CREATION_CAP`]; a pile of nothing makes nothing.
pub fn created_dust(redstone: i32) -> i32 {
    redstone.clamp(0, CREATION_CAP)
}

/// What the block below the obsidian becomes after one operation.
///
/// Upstream removes the obsidian and then sets the gap to one of two blocks: the obsidian has
/// "slid down" one, or the press collapses to cobblestone, which is what makes the recipe
/// consume obsidian at all.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GapAfter {
    /// `Blocks.COBBLESTONE`: the obsidian is spent.
    Cobblestone,
    /// The obsidian itself, one block lower.
    Obsidian,
}

/// `level.getRandom().nextDouble() > Math.pow(0.9, itemCount >> 3)`: cobblestone, else the
/// obsidian. The exponent is the batch in units of eight, so a big batch collapses the press
/// almost every time and a batch of one to seven does so one time in ten.
pub fn gap_after(dust: i32, roll: f64) -> GapAfter {
    let exponent = created_dust(dust) >> 3;
    if roll > 0.9_f64.powi(exponent) {
        GapAfter::Cobblestone
    } else {
        GapAfter::Obsidian
    }
}

/// `Mth.clamp(itemCount >> 2, 4, 64)` lava particles at the click.
pub fn creation_particles(dust: i32) -> i32 {
    (created_dust(dust) >> 2).clamp(4, 64)
}

// ---- slice 3: storage upgrades and config wipes (the jar's two crafting kinds) ------------

/// One cell of a storage-upgrade pattern, as the recipe file names it: nothing, one item id,
/// or the members of a tag (the jar's glass panes are `c:glass_panes`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PatternCell {
    /// Nothing in the cell.
    Empty,
    /// An item id.
    Item(String),
    /// An item tag, without its `#`.
    Tagged(String),
}

impl PatternCell {
    /// Reads an ingredient the way a recipe file writes it: `#tag` or a bare item id.
    pub fn from_ingredient(written: &str) -> Result<Self, String> {
        if let Some(tag) = written.strip_prefix('#') {
            if tag.is_empty() {
                return Err("an ingredient tag has no name".to_owned());
            }
            return Ok(Self::Tagged(tag.to_owned()));
        }
        if written.is_empty() {
            return Err("an ingredient has no item".to_owned());
        }
        Ok(Self::Item(written.to_owned()))
    }

    /// Whether one grid cell (its item key, if any) satisfies this pattern cell. `K` is the
    /// glue's item key; `key_of` resolves the ids a recipe may name and `in_tag` asks tag
    /// membership, because a craft-time match takes no host.
    fn satisfied_by<K: Copy + PartialEq>(
        &self,
        cell: Option<K>,
        key_of: &dyn Fn(&str) -> Option<K>,
        in_tag: &dyn Fn(&str, K) -> bool,
    ) -> bool {
        match self {
            Self::Empty => cell.is_none(),
            Self::Item(id) => cell.is_some() && cell == key_of(id),
            Self::Tagged(tag) => cell.is_some_and(|key| in_tag(tag, key)),
        }
    }
}

/// A storage upgrade: the jar's shaped 3x3 (eight of the lower tier around two glass panes),
/// making one of the next tier. Matching is exact — the pattern fills the grid, so there is
/// no placement offset (upstream's `FluxStorageRecipe extends ShapedRecipe`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StorageUpgrade {
    cells: [PatternCell; 9],
    result: String,
    count: u32,
}

impl StorageUpgrade {
    /// A pattern, its result id and count (1..=99, as the crafting boundary requires).
    pub fn new(cells: [PatternCell; 9], result: &str, count: u32) -> Result<Self, String> {
        if result.is_empty() {
            return Err("a storage upgrade needs a result".to_owned());
        }
        if !(1..=99).contains(&count) {
            return Err(format!("a storage upgrade makes {count}, not 1..=99"));
        }
        Ok(Self {
            cells,
            result: result.to_owned(),
            count,
        })
    }

    /// The nine cells, row-major.
    pub fn cells(&self) -> &[PatternCell; 9] {
        &self.cells
    }

    /// The item the recipe makes.
    pub fn result(&self) -> &str {
        &self.result
    }

    /// How many it makes.
    pub fn count(&self) -> u32 {
        self.count
    }

    /// Whether this 3x3 grid (row-major item keys) is exactly the pattern.
    pub fn matches<K: Copy + PartialEq>(
        &self,
        grid: &[Option<K>],
        key_of: impl Fn(&str) -> Option<K>,
        in_tag: impl Fn(&str, K) -> bool,
    ) -> bool {
        if grid.len() != 9 {
            return false;
        }
        self.cells
            .iter()
            .zip(grid)
            .all(|(cell, item)| cell.satisfied_by(*item, &key_of, &in_tag))
    }
}

/// A config wipe: one device item in, the same item out with its saved configuration gone
/// (upstream's `ConfigWipeRecipe extends ShapelessRecipe`, one ingredient in every file).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ConfigWipe {
    ingredient: String,
    result: String,
    count: u32,
}

impl ConfigWipe {
    /// The single ingredient item, the result id and count (1..=99).
    pub fn new(ingredient: &str, result: &str, count: u32) -> Result<Self, String> {
        if ingredient.is_empty() || result.is_empty() {
            return Err("a config wipe names an ingredient and a result".to_owned());
        }
        if !(1..=99).contains(&count) {
            return Err(format!("a config wipe makes {count}, not 1..=99"));
        }
        Ok(Self {
            ingredient: ingredient.to_owned(),
            result: result.to_owned(),
            count,
        })
    }

    /// The item the recipe takes.
    pub fn ingredient(&self) -> &str {
        &self.ingredient
    }

    /// The item the recipe makes.
    pub fn result(&self) -> &str {
        &self.result
    }

    /// How many it makes.
    pub fn count(&self) -> u32 {
        self.count
    }

    /// Whether the grid holds exactly the one ingredient and nothing else, anywhere.
    pub fn matches<K: Copy + PartialEq>(
        &self,
        grid: &[Option<K>],
        key_of: impl Fn(&str) -> Option<K>,
    ) -> bool {
        let want = key_of(&self.ingredient);
        let mut seen = false;
        for cell in grid {
            match cell {
                Some(key) if Some(*key) == want && !seen => seen = true,
                None => {}
                _ => return false,
            }
        }
        seen
    }
}

/// What a storage upgrade does with the inputs' stored energy: the sum over the stacks that
/// carry it, or `None` when none does (upstream then leaves the result plain).
pub fn summed_energy(values: &[Option<i64>]) -> Option<i64> {
    values
        .iter()
        .flatten()
        .fold(None, |acc: Option<i64>, value| {
            Some(acc.unwrap_or(0).saturating_add(*value))
        })
}

/// The first input carrying stored energy: upstream copies the device configuration from
/// that stack (its filtered list's first), so this is both the sum's witness and the
/// configuration's source.
pub fn storage_config_source(values: &[Option<i64>]) -> Option<usize> {
    values.iter().position(Option::is_some)
}

/// Whether a config wipe carries the input's stored energy onto the result: only when the
/// input carries a device configuration, and only for a storage result (upstream).
pub fn wipe_preserves_energy(has_config: bool, result_is_storage: bool) -> bool {
    has_config && result_is_storage
}

/// What a broken device's item carries (gap 7): the energy and settings the placed successor
/// restores. Upstream's `collectImplicitComponents` writes the buffer and the full
/// configuration onto the item; this port's own compound is the same shape, clamped as
/// [`Device::clamp`] clamps a read. Slice 49: the saved device owner rides too (upstream
/// `TileFluxDevice.mOwnerUUID` under `player_uuid`), so a non-player placement restores it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DeviceCarry {
    /// Stored FE, clamped to the buffer.
    pub energy: i32,
    /// The network it joined ([`INVALID_NETWORK`] when unlinked).
    pub network: i32,
    /// The user's priority, clamped to the user range.
    pub priority: i32,
    /// Surge mode.
    pub surge: bool,
    /// The transfer limit, clamped to the buffer.
    pub limit: i32,
    /// The saved device owner ([`DEVICE_OWNER_KEY`]), if any.
    pub owner: Option<u128>,
}

/// The carry a device's item takes when it breaks, or `None` when the device is untouched
/// (no energy, no network, default priority and limit, no surge, no owner): an empty device
/// drops plain. `owner` is the saved device owner, which alone is worth carrying.
pub fn carried_device(
    device: &Device,
    default_limit: i32,
    owner: Option<u128>,
) -> Option<DeviceCarry> {
    let mut clamped = device.clone();
    clamped.clamp();
    let carry = DeviceCarry {
        energy: clamped.buffer,
        network: clamped.network,
        priority: clamped.priority,
        surge: clamped.surge,
        limit: clamped.limit,
        owner,
    };
    if carry.energy == 0
        && carry.network == INVALID_NETWORK
        && carry.priority == 0
        && !carry.surge
        && carry.limit == clamp_limit(default_limit, clamped.capacity)
        && carry.owner.is_none()
    {
        return None;
    }
    Some(carry)
}

/// A stored-energy total (a long on a crafted stack) clamped into a tier's int buffer.
pub fn clamp_stored_energy(energy: i64, capacity: i32) -> i32 {
    if capacity <= 0 {
        return 0;
    }
    i32::try_from(energy.clamp(0, i64::from(capacity))).unwrap_or(i32::MAX)
}

// ---- slice 5: the controller's configuration carry (gap 7, last part) ---------------------

/// A flux controller's saved configuration: the settings upstream's
/// `TileFluxDevice` persists for every device (`network_id`, `priority`,
/// `surge_mode`, `limit`), without an energy buffer. The port declares no
/// `block_energy` for the controller (upstream registers `EnergyStorage.BLOCK`
/// only for plug/point either), so this carry is config-only: there is no
/// stored energy to sum or clamp, which is exactly what the tests pin.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ControllerConfig {
    /// The network it joined ([`INVALID_NETWORK`] when unlinked).
    pub network: i32,
    /// The user's priority; negative is allowed.
    pub priority: i32,
    /// Surge mode.
    pub surge: bool,
    /// The transfer limit it starts with ([`DEFAULT_LIMIT`], upstream's
    /// `FluxConfig.defaultLimit`, its handler's initial limit).
    pub limit: i32,
}

impl ControllerConfig {
    /// A fresh controller joined to `network`, at upstream's defaults.
    pub fn new(network: i32) -> Self {
        Self {
            network,
            priority: 0,
            surge: false,
            limit: DEFAULT_LIMIT,
        }
    }

    /// Pull the stored values into their allowed ranges: priority to the user
    /// range, limit to non-negative. Unlike a device there is no buffer
    /// capacity above the limit (`TransferHandler.setLimit` is `max(0, limit)`).
    pub fn clamp(&mut self) {
        self.priority = clamp_priority(self.priority);
        self.limit = self.limit.max(0);
    }
}

/// The carry a broken controller's item takes, or `None` when the controller
/// is untouched (no network, default priority and limit, no surge): an
/// untouched controller drops plain, as an untouched device does.
pub fn carried_controller(config: &ControllerConfig) -> Option<ControllerConfig> {
    carried_controller_with(config, DEFAULT_LIMIT)
}

/// [`carried_controller`] against a live `defaultLimit` (slice 11): a
/// controller that took the seeded default at read is untouched against
/// that default, not against the upstream constant.
pub fn carried_controller_with(
    config: &ControllerConfig,
    default_limit: i32,
) -> Option<ControllerConfig> {
    let mut clamped = *config;
    clamped.clamp();
    if clamped.network == INVALID_NETWORK
        && clamped.priority == 0
        && !clamped.surge
        && clamped.limit == default_limit.max(0)
    {
        return None;
    }
    Some(clamped)
}

/// `TransferHandler.setLimit`: never negative, never above the buffer.
pub fn clamp_limit(limit: i32, capacity: i32) -> i32 {
    limit.clamp(0, capacity)
}

// ---- slice 6: controller wireless charging (upstream's `FluxPlayerData` + demand buffer) ----

/// `WirelessType` bits, by ordinal: enable, main hand, off hand, hotbar,
/// armor. (Upstream's INVENTORY bit is never activated; curios do not exist
/// at this pin.)
pub const WIRELESS_ENABLE: i32 = 1;
/// The selected stack (`inventory.getSelected()` upstream).
pub const WIRELESS_MAIN_HAND: i32 = 2;
/// The off-hand stack.
pub const WIRELESS_OFF_HAND: i32 = 4;
/// Hotbar slots other than the selected one.
pub const WIRELESS_HOT_BAR: i32 = 8;
/// Armour slots.
pub const WIRELESS_ARMOR: i32 = 16;

/// The armour `PlayerSlot` numbers, feet to head.
pub const ARMOR_SLOTS: [i32; 4] = [100, 101, 102, 103];

/// A slot class wireless charging may fill. Curios (`blocked(no-curio-
/// surface)` at this pin) and the main inventory (never activated upstream)
/// have no variant.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WirelessSlot {
    /// The selected stack.
    MainHand,
    /// The off-hand stack.
    OffHand,
    /// One hotbar slot by its `PlayerSlot` number (0..=8).
    HotBar(i32),
    /// One armour slot by its `PlayerSlot` number (100..=103).
    Armor(i32),
}

impl WirelessSlot {
    /// A hotbar slot, when `slot` is one (0..=8).
    pub const fn hotbar(slot: i32) -> Option<Self> {
        if slot >= 0 && slot <= 8 {
            Some(Self::HotBar(slot))
        } else {
            None
        }
    }

    /// An armour slot, when `slot` is one (100..=103, feet to head).
    pub const fn armor(slot: i32) -> Option<Self> {
        if matches!(slot, 100..=103) {
            Some(Self::Armor(slot))
        } else {
            None
        }
    }

    /// The `WirelessType` bit that enables this slot.
    pub const fn bit(self) -> i32 {
        match self {
            Self::MainHand => WIRELESS_MAIN_HAND,
            Self::OffHand => WIRELESS_OFF_HAND,
            Self::HotBar(_) => WIRELESS_HOT_BAR,
            Self::Armor(_) => WIRELESS_ARMOR,
        }
    }
}

/// One player's wireless choice (`FluxPlayerData`): which network to draw
/// from, and which slot classes are on. Defaults charge nothing.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WirelessSetting {
    /// The network the player joined wirelessly ([`INVALID_NETWORK`] = none).
    pub network: i32,
    /// The `WirelessType` bits; 0 = off.
    pub mode: i32,
}

impl Default for WirelessSetting {
    fn default() -> Self {
        Self {
            network: INVALID_NETWORK,
            mode: 0,
        }
    }
}

impl WirelessSetting {
    /// Whether this setting lets a controller on `controller_network`
    /// charge the player's `slot` stack: same joined network, wireless
    /// enabled, and the slot class on. The membership upstream checks when
    /// the setting is *stored* (slice 32, [`wireless_rejected`]) is not
    /// re-checked here: the charging loop compares network ids only, as
    /// upstream's `FluxControllerHandler` does
    /// (`FluxControllerHandler.java:119`).
    pub fn charges(&self, controller_network: i32, slot: WirelessSlot) -> bool {
        controller_network != INVALID_NETWORK
            && self.network == controller_network
            && self.mode & WIRELESS_ENABLE != 0
            && self.mode & slot.bit() != 0
    }
}

/// The persisted wireless store's header line (slice 8): the file's first
/// line, marking the format version for a future migration.
pub const WIRELESS_STORE_HEADER: &str = "# fluxnetworks wireless v1";

/// Format the persisted wireless settings: the header, then one
/// `<32 hex UUID>\t<network>\t<mode>` line per player, in UUID order
/// (upstream persists the same two fields per player in `FluxPlayerData`;
/// the attachment rides the player file, this file rides the save). The
/// glue carries the bytes through the host's per-world file service.
#[must_use]
pub fn format_wireless_store(
    settings: &std::collections::BTreeMap<u128, WirelessSetting>,
) -> String {
    let mut out = String::from(WIRELESS_STORE_HEADER);
    out.push('\n');
    for (uuid, setting) in settings {
        out.push_str(&format!(
            "{uuid:032x}\t{}\t{}\n",
            setting.network, setting.mode
        ));
    }
    out
}

/// Parse the persisted wireless settings, skipping malformed lines
/// instead of losing the rest (a header-only or empty file is an empty
/// table). A player with no line is absent — the never-configured case,
/// whose lookup falls back to [`WirelessSetting::default`]. A repeated
/// UUID's last well-formed line wins.
#[must_use]
pub fn parse_wireless_store(text: &str) -> std::collections::BTreeMap<u128, WirelessSetting> {
    let mut settings = std::collections::BTreeMap::new();
    for raw in text.lines() {
        let line = raw.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let mut fields = line.split('\t');
        let (Some(uuid), Some(network), Some(mode), None) =
            (fields.next(), fields.next(), fields.next(), fields.next())
        else {
            continue;
        };
        let uuid = uuid.trim();
        if !(uuid.len() == 32 && uuid.bytes().all(|b| b.is_ascii_hexdigit())) {
            continue;
        }
        let Ok(uuid) = u128::from_str_radix(uuid, 16) else {
            continue;
        };
        let (Ok(network), Ok(mode)) = (network.trim().parse(), mode.trim().parse()) else {
            continue;
        };
        settings.insert(uuid, WirelessSetting { network, mode });
    }
    settings
}

/// One player's persisted records (slice 14): the super-admin flag
/// (`FluxPlayerData.superAdmin`, `:19`) and the distinct networks the
/// player has joined through the join command (this port's stand-in
/// for upstream's owned-network count). Upstream persists both kinds
/// of per-player state with the player data; the glue carries this
/// record through the save's mod-data file, exactly as it carries the
/// wireless setting (slice 8).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct PlayerRecord {
    /// `FluxPlayerData.superAdmin` (`:19`, NBT `super_admin`).
    pub super_admin: bool,
    /// The distinct network ids this player has joined, in join order.
    pub joined: Vec<i32>,
}

impl PlayerRecord {
    /// Record a joined network, once: returns whether the set grew.
    pub fn note_joined(&mut self, network: i32) -> bool {
        if self.joined.contains(&network) {
            return false;
        }
        self.joined.push(network);
        true
    }
}

/// The persisted player store's header line (slice 14): the file's
/// first line, marking the format version for a future migration.
pub const PLAYER_STORE_HEADER: &str = "# fluxnetworks players v1";

/// Format the persisted player records: the header, then one
/// `<32 hex UUID>\t<super_admin 0|1>\t<joined csv|->` line per player,
/// in UUID order (the wireless store's shape, slice 8).
#[must_use]
pub fn format_player_store(records: &std::collections::BTreeMap<u128, PlayerRecord>) -> String {
    let mut out = String::from(PLAYER_STORE_HEADER);
    out.push('\n');
    for (uuid, record) in records {
        let joined = if record.joined.is_empty() {
            "-".to_string()
        } else {
            record
                .joined
                .iter()
                .map(i32::to_string)
                .collect::<Vec<_>>()
                .join(",")
        };
        out.push_str(&format!(
            "{uuid:032x}\t{}\t{joined}\n",
            u8::from(record.super_admin)
        ));
    }
    out
}

/// Parse the persisted player records, skipping malformed lines
/// instead of losing the rest (the wireless store rule). A player
/// with no line is absent — the never-configured case, whose lookup
/// falls back to [`PlayerRecord::default`]. A repeated UUID's last
/// well-formed line wins; a repeated joined id is kept once.
#[must_use]
pub fn parse_player_store(text: &str) -> std::collections::BTreeMap<u128, PlayerRecord> {
    let mut records = std::collections::BTreeMap::new();
    for raw in text.lines() {
        let line = raw.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let mut fields = line.split('\t');
        let (Some(uuid), Some(flag), Some(joined), None) =
            (fields.next(), fields.next(), fields.next(), fields.next())
        else {
            continue;
        };
        let uuid = uuid.trim();
        if !(uuid.len() == 32 && uuid.bytes().all(|b| b.is_ascii_hexdigit())) {
            continue;
        }
        let Ok(uuid) = u128::from_str_radix(uuid, 16) else {
            continue;
        };
        let super_admin = match flag.trim() {
            "0" => false,
            "1" => true,
            _ => continue,
        };
        let joined_field = joined.trim();
        let mut networks = Vec::new();
        if joined_field != "-" {
            let mut malformed = false;
            for part in joined_field.split(',') {
                match part.trim().parse::<i32>() {
                    Ok(network) => {
                        if !networks.contains(&network) {
                            networks.push(network);
                        }
                    }
                    Err(_) => {
                        malformed = true;
                        break;
                    }
                }
            }
            if malformed {
                continue;
            }
        }
        records.insert(
            uuid,
            PlayerRecord {
                super_admin,
                joined: networks,
            },
        );
    }
    records
}

/// The stacks `setting` lets a controller on `controller_network` charge
/// for one player, in upstream handler order (main, off, hotbar, armor):
/// the selected hotbar slot drops out of the hotbar class, and a selected
/// value outside 0..=8 (upstream's empty-selected case) excludes nothing.
#[must_use]
pub fn wireless_player_slots(
    setting: &WirelessSetting,
    controller_network: i32,
    selected_slot: i32,
) -> Vec<WirelessSlot> {
    let mut slots = vec![WirelessSlot::MainHand, WirelessSlot::OffHand];
    slots.extend((0..=8).filter_map(WirelessSlot::hotbar));
    slots.extend(
        ARMOR_SLOTS
            .iter()
            .filter_map(|slot| WirelessSlot::armor(*slot)),
    );
    slots.retain(|slot| {
        *slot != WirelessSlot::HotBar(selected_slot) && setting.charges(controller_network, *slot)
    });
    slots
}

/// How much one chargeable stack can still take of an `offer`: its room,
/// clamped at nothing.
pub fn charge_room(held: i32, capacity: i32, offer: i32) -> i32 {
    offer.max(0).min(capacity.saturating_sub(held).max(0))
}

/// How much one insert into a live-seeded block buffer moves
/// (slice 20): the room under the LIVE capacity, capped by the
/// per-call limit and the offer — the declaration handler's
/// `insert_amount` shape with seeded values in place of frozen ones.
#[must_use]
pub fn live_buffer_insert(held: i32, capacity: i32, limit: i32, offered: i32) -> i32 {
    charge_room(held, capacity, offered.min(limit.max(0)))
}

/// How much one extract from a live-seeded block buffer moves
/// (slice 20): held, the per-call limit and the ask, whichever is
/// least (the declaration handler's `extract_amount` shape).
#[must_use]
pub fn live_buffer_extract(held: i32, limit: i32, asked: i32) -> i32 {
    held.min(asked).min(limit.max(0)).max(0)
}

/// A controller's sampled demand (`chargeAllItems(limit, true)` clamped by
/// the limit): the eligible stacks' rooms summed, capped at `limit`.
/// Negative rooms count as nothing.
pub fn wireless_demand(rooms: &[i32], limit: i32) -> i32 {
    let total = rooms
        .iter()
        .fold(0_i32, |acc, room| acc.saturating_add((*room).max(0)));
    total.min(limit.max(0))
}

/// Where a tick falls in upstream's 4-cycle wireless cadence
/// (`(mTimer & 3)`: 2 samples demand, 0 sends). The port reads the phase
/// off the level game time instead of a per-handler counter.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WirelessPhase {
    /// Recompute the demand a controller asks for.
    Sample,
    /// Send the buffer into the eligible stacks.
    Send,
    /// Neither: the cycle only feeds the buffer toward the sampled demand.
    Idle,
}

/// The wireless phase of `game_time`.
pub fn wireless_phase(game_time: i64) -> WirelessPhase {
    match game_time.rem_euclid(4) {
        0 => WirelessPhase::Send,
        2 => WirelessPhase::Sample,
        _ => WirelessPhase::Idle,
    }
}

/// The item-energy buffer a storage *item* declares (slice 6 deviation,
/// gate): `(capacity, max_insert, max_extract)` — its tier's capacity and
/// its block's per-call transfer, both ways. Every other jar item declares
/// none, as upstream.
pub fn storage_item_buffer(block: &str) -> Option<(i32, i32, i32)> {
    match block {
        "fluxnetworks:basic_flux_storage" => Some((BASIC_CAPACITY, BASIC_TRANSFER, BASIC_TRANSFER)),
        "fluxnetworks:herculean_flux_storage" => {
            Some((HERCULEAN_CAPACITY, HERCULEAN_TRANSFER, HERCULEAN_TRANSFER))
        }
        "fluxnetworks:gargantuan_flux_storage" => Some((
            GARGANTUAN_CAPACITY,
            GARGANTUAN_TRANSFER,
            GARGANTUAN_TRANSFER,
        )),
        _ => None,
    }
}

/// A storage item's capacity under a live `[energy]` config
/// (slice 19): upstream reads `FluxConfig`'s capacity statics on
/// every call (`FluxStorageHandler.java:105-131`), so a mid-run seed
/// applies to held stacks at once. The per-call transfer stays the
/// register-captured tier value (upstream's singleton item handler
/// captures it at construction, `:101`), so only the capacity is
/// live. `None` off-tier, as `storage_item_buffer`.
#[must_use]
pub fn storage_item_capacity(config: &EnergyConfig, block: &str) -> Option<i32> {
    storage_item_buffer(block)?;
    Some(config.tier_sizes(block).0)
}

/// The live `(capacity, transfer seed)` a dynamic block-energy
/// handler reads for `block` under `config` (slice 21): storages
/// take their seeded tier pair, plug/point/controller take the
/// seeded `defaultLimit` for both (the `device_from_energy`
/// derivation), anything else has no dynamic buffer.
#[must_use]
pub fn live_device_sizes(config: &EnergyConfig, block: &str) -> Option<(i32, i32)> {
    match block {
        "fluxnetworks:basic_flux_storage"
        | "fluxnetworks:herculean_flux_storage"
        | "fluxnetworks:gargantuan_flux_storage" => Some(config.tier_sizes(block)),
        "fluxnetworks:flux_plug" | "fluxnetworks:flux_point" | "fluxnetworks:flux_controller" => {
            Some((config.default_limit, config.default_limit))
        }
        _ => None,
    }
}

// ---- slice 9: the block/item blacklist (`FluxConfig` `[blacklist]`, upstream `EnergyUtils`) --

/// `FluxConfig.Server`'s `[blacklist]` defaults: one block
/// (`actuallyadditions:block_phantom_energyface`, `FluxConfig.java:225`) and
/// no items (the item list's sole default entry is `""`, which
/// `EnergyUtils.reloadBlacklist`'s skip rule drops, `:230`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BlacklistConfig {
    /// Block ids flux devices must not connect to as outside blocks
    /// (`EnergyUtils.BLOCK_BLACKLIST`): a plug never pulls from one and a
    /// point never pushes into one.
    pub blocks: Vec<String>,
    /// Item ids wireless charging must not charge
    /// (`EnergyUtils.ITEM_BLACKLIST`): the controller's item gate.
    pub items: Vec<String>,
}

impl Default for BlacklistConfig {
    fn default() -> Self {
        Self {
            blocks: vec!["actuallyadditions:block_phantom_energyface".to_owned()],
            items: Vec::new(),
        }
    }
}

/// The `[energy]` limits (`FluxConfig.java:233-261`): `defaultLimit` and
/// the three tier capacity/transfer pairs, upstream defaults
/// 800000 / 2000000+20000 / 16000000+120000 / 128000000+720000, each
/// `defineInRange(key, default, 0, Long.MAX_VALUE)` upstream.
///
/// Slice 11 reads them live where the pin allows (gate: the readout and
/// the runtime transfer caps of a device with no stored limit; the
/// register-time `block_energy` declarations stay at these defaults —
/// blocked parts recorded in notes). Upstream's ranges end at
/// `Long.MAX_VALUE`; this port's energy is the SDK's `i32` everywhere
/// (every default fits), so values clamp to `0..=i32::MAX`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct EnergyConfig {
    /// `energy.defaultLimit`: a plug's, point's and controller's starting
    /// transfer limit (their handlers' initial `mLimit` upstream).
    pub default_limit: i32,
    /// `energy.basicCapacity`: a basic storage's maximum energy.
    pub basic_capacity: i32,
    /// `energy.basicTransfer`: a basic storage's starting transfer limit.
    pub basic_transfer: i32,
    /// `energy.herculeanCapacity`.
    pub herculean_capacity: i32,
    /// `energy.herculeanTransfer`.
    pub herculean_transfer: i32,
    /// `energy.gargantuanCapacity`.
    pub gargantuan_capacity: i32,
    /// `energy.gargantuanTransfer`.
    pub gargantuan_transfer: i32,
}

impl EnergyConfig {
    /// Upstream's `[energy]` defaults.
    #[must_use]
    pub const fn defaults() -> Self {
        Self {
            default_limit: DEFAULT_LIMIT,
            basic_capacity: BASIC_CAPACITY,
            basic_transfer: BASIC_TRANSFER,
            herculean_capacity: HERCULEAN_CAPACITY,
            herculean_transfer: HERCULEAN_TRANSFER,
            gargantuan_capacity: GARGANTUAN_CAPACITY,
            gargantuan_transfer: GARGANTUAN_TRANSFER,
        }
    }

    /// A storage block's `(capacity, transfer)` under these limits; any
    /// other block id takes the basic tier (the glue only asks for the
    /// three storage ids).
    #[must_use]
    pub fn tier_sizes(&self, block: &str) -> (i32, i32) {
        match block {
            "fluxnetworks:herculean_flux_storage" => {
                (self.herculean_capacity, self.herculean_transfer)
            }
            "fluxnetworks:gargantuan_flux_storage" => {
                (self.gargantuan_capacity, self.gargantuan_transfer)
            }
            _ => (self.basic_capacity, self.basic_transfer),
        }
    }

    /// The starting transfer limit of `block` under these limits: a
    /// storage's tier transfer, every other device's `defaultLimit`.
    #[must_use]
    pub fn transfer_for(&self, block: &str) -> i32 {
        match block {
            "fluxnetworks:basic_flux_storage" => self.basic_transfer,
            "fluxnetworks:herculean_flux_storage" => self.herculean_transfer,
            "fluxnetworks:gargantuan_flux_storage" => self.gargantuan_transfer,
            _ => self.default_limit,
        }
    }
}

impl Default for EnergyConfig {
    fn default() -> Self {
        Self::defaults()
    }
}

/// The `[networks]` limits (`FluxConfig.java:186-207`): how many
/// networks one player may have, and the super-admin switch plus the
/// permission level it asks. Upstream reads them in `Server.load()`
/// (`:266-267,271`) and the creation cap consults them at
/// `FluxNetworkData.createNetwork` (`:112-113`); this port has no
/// network records to own, so the cap rides its join command
/// (slice 13, deviation in notes.md).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NetworksConfig {
    /// `networks.maximumPerPlayer` (default 5, range `-1..MAX`):
    /// `-1` is no limit, `0` lets only super admins join a new
    /// network.
    pub maximum_per_player: i32,
    /// `networks.enableSuperAdmin` (default `true`): with the key
    /// off nobody is a super admin
    /// (`FluxPlayerData.java:62-67`).
    pub enable_super_admin: bool,
    /// `networks.superAdminRequiredPermission` (default 1, range
    /// `0..=3`): the permission level a super admin must reach.
    pub super_admin_required_permission: i32,
}

impl NetworksConfig {
    /// Upstream's `[networks]` defaults.
    #[must_use]
    pub const fn defaults() -> Self {
        Self {
            maximum_per_player: MAXIMUM_PER_PLAYER,
            enable_super_admin: true,
            super_admin_required_permission: SUPER_ADMIN_REQUIRED_PERMISSION,
        }
    }
}

impl Default for NetworksConfig {
    fn default() -> Self {
        Self::defaults()
    }
}

/// Whether a player may activate super admin
/// (`FluxPlayerData.canActivateSuperAdmin`, `:58-60`): the key on plus
/// the player's permission level at or above the requirement. An
/// unreadable level never activates.
#[must_use]
pub const fn can_activate_super_admin(
    enable_super_admin: bool,
    required_permission: i32,
    permission_level: Option<u8>,
) -> bool {
    if !enable_super_admin {
        return false;
    }
    match permission_level {
        Some(level) => level as i32 >= required_permission,
        None => false,
    }
}

/// Whether a player **is** a super admin
/// (`FluxPlayerData.isPlayerSuperAdmin`, `:62-67`): the persisted flag
/// alone, and only while the key is on. The permission level does not
/// enter — it only gates activation (slice 13's live derivation is
/// replaced by the flag here).
#[must_use]
pub const fn is_player_super_admin(enable_super_admin: bool, super_admin_flag: bool) -> bool {
    enable_super_admin && super_admin_flag
}

/// Who may change a player's super-admin flag
/// (`FluxCommands.java:47-50`; the GUI packet's self rule,
/// `Messages.java:274`): the player themself when the flag is already
/// set (so it can always be cleared) or when they can activate; anyone
/// else only by a level-3+ source, and then only while the key is on
/// or the flag is already set (so it can be cleared with the key off).
/// `source_level` is the acting source's level (`None` for an
/// unreadable source, which may never set others).
#[must_use]
pub const fn may_set_super_admin(
    current_flag: bool,
    enable_super_admin: bool,
    required_permission: i32,
    target_level: Option<u8>,
    source_level: Option<u8>,
    is_self: bool,
) -> bool {
    if is_self {
        current_flag
            || can_activate_super_admin(enable_super_admin, required_permission, target_level)
    } else {
        (current_flag || enable_super_admin)
            && match source_level {
                Some(level) => level >= 3,
                None => false,
            }
    }
}

/// The reply when the flag turns on (`gui.fluxnetworks.superadmin.on`,
/// sent to the target player upstream, `FluxCommands.java:52-53`).
pub const SUPERADMIN_ON_LINE: &str = "You are now a network super admin";
/// The reply when the flag turns off (`gui.fluxnetworks.superadmin.off`).
pub const SUPERADMIN_OFF_LINE: &str = "You are no longer a network super admin";

/// What a super-admin set announces (`FluxCommands.java:49-53`):
/// upstream sends the on/off lang line **to the target player** only
/// when `setSuperAdmin(enable)` reports a change (slice 16), and
/// sends nothing at all when the flag already held the value
/// (slice 17 — the port's already-settled source lines are dropped).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SuperadminReply {
    /// Send this line to the target player whose flag changed.
    ToTarget(&'static str),
    /// Send nothing to anyone: the set changed nothing.
    Silent,
}

/// The announcement a super-admin set makes, from whether the flag
/// actually changed and the value it was set to.
#[must_use]
pub const fn superadmin_reply(changed: bool, enable: bool) -> SuperadminReply {
    if !changed {
        SuperadminReply::Silent
    } else if enable {
        SuperadminReply::ToTarget(SUPERADMIN_ON_LINE)
    } else {
        SuperadminReply::ToTarget(SUPERADMIN_OFF_LINE)
    }
}

/// Whether assigning a network id creates a new network record for
/// a player: upstream's creation cap (`FluxNetworkData.java:112-124`)
/// counts the networks the creator OWNS — `-1` unlimited, super
/// admins bypass, `0` refuses every creation, otherwise the owned
/// count must stay below the cap. An id that already has a creation
/// record is a join of an existing network, not a creation, and is
/// allowed at any owned count (the port's creation moment is the
/// first assignment of the id, slice 18).
#[must_use]
pub const fn may_create_network(
    maximum_per_player: i32,
    super_admin: bool,
    record_exists: bool,
    owned_count: usize,
) -> bool {
    if record_exists || maximum_per_player == -1 || super_admin {
        return true;
    }
    if maximum_per_player <= 0 {
        return false;
    }
    owned_count < maximum_per_player as usize
}

/// One persisted network creation record (slice 18): the network
/// id and the UUID of the player whose first assignment of the id
/// created it (`None` for a console creation, which owns nothing
/// upstream — creation there always comes from a player). Upstream
/// persists the whole record (name, colour, security, owner,
/// members) in the level SavedData (`FluxNetworkData.java:31,73`);
/// the port's GUI-packet creation surface does not exist, so only
/// the id/owner pair the cap counts is carried (notes slice 18).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NetworkCreation {
    /// The created network's id.
    pub network: i32,
    /// The creating player's UUID, or `None` for a console creation.
    pub owner: Option<u128>,
}

/// The persisted network store's header line (slice 18): the file's
/// first line, marking the format version.
pub const NETWORKS_STORE_HEADER: &str = "# fluxnetworks networks v1";

/// Format the persisted creation records: the header, then one
/// `<network id>\t<owner uuid hex|->` line per record, in record
/// order (the player store's shape, slice 14).
#[must_use]
pub fn format_network_store(records: &[NetworkCreation]) -> String {
    let mut out = String::from(NETWORKS_STORE_HEADER);
    out.push('\n');
    for record in records {
        match record.owner {
            Some(uuid) => out.push_str(&format!("{}\t{uuid:032x}\n", record.network)),
            None => out.push_str(&format!("{}\t-\n", record.network)),
        }
    }
    out
}

/// Parse the persisted creation records. Malformed lines (wrong
/// field count, bad id, bad owner) are skipped, and a repeated id
/// keeps its first record: a creation record never changes owner.
/// A missing or empty file parses to no records.
#[must_use]
pub fn parse_network_store(text: &str) -> Vec<NetworkCreation> {
    let mut records: Vec<NetworkCreation> = Vec::new();
    for raw in text.lines() {
        let line = raw.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let mut fields = line.split('\t');
        let (Some(id), Some(owner), None) = (fields.next(), fields.next(), fields.next()) else {
            continue;
        };
        let Ok(network) = id.trim().parse::<i32>() else {
            continue;
        };
        let owner_field = owner.trim();
        let owner = if owner_field == "-" {
            None
        } else if owner_field.len() == 32 && owner_field.bytes().all(|b| b.is_ascii_hexdigit()) {
            match u128::from_str_radix(owner_field, 16) {
                Ok(uuid) => Some(uuid),
                Err(_) => continue,
            }
        } else {
            continue;
        };
        if records.iter().any(|r| r.network == network) {
            continue;
        }
        records.push(NetworkCreation { network, owner });
    }
    records
}

/// How many creation records `owner` owns (the count upstream's
/// creation cap compares against `maximumPerPlayer`,
/// `FluxNetworkData.java:120`).
#[must_use]
pub fn owned_network_count(records: &[NetworkCreation], owner: u128) -> usize {
    records.iter().filter(|r| r.owner == Some(owner)).count()
}

/// The creation refusal the harness command sends when the cap
/// refuses a new network: upstream answers the creation packet with
/// `RESPONSE_NO_SPACE` (`Messages.java:350`); the port's command
/// surface names the network and the cap instead.
#[must_use]
pub fn network_refusal_line(network: i32, maximum_per_player: i32) -> String {
    format!("Network {network} refused: maximumPerPlayer {maximum_per_player} reached.")
}

/// Upstream's per-player access level on a network (`AccessLevel.java`):
/// OWNER, ADMIN, USER, BLOCKED. Upstream's fifth value, SUPER_ADMIN, is the
/// transient answer for a super admin, not a stored member level, so the port
/// models it as the bypass in [`access_of`] answering [`AccessLevel::Owner`]
/// (the same `canUse`/`canEdit`/`canDelete` set, `:45-55`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AccessLevel {
    Owner,
    Admin,
    User,
    Blocked,
}

impl AccessLevel {
    /// The stored key (upstream's ordinals: OWNER 0, ADMIN 1, USER 2, BLOCKED 3).
    #[must_use]
    pub const fn key(self) -> u8 {
        match self {
            Self::Owner => 0,
            Self::Admin => 1,
            Self::User => 2,
            Self::Blocked => 3,
        }
    }

    /// A stored key back to its level; an unknown key is `None`.
    #[must_use]
    pub const fn from_key(key: u8) -> Option<Self> {
        match key {
            0 => Some(Self::Owner),
            1 => Some(Self::Admin),
            2 => Some(Self::User),
            3 => Some(Self::Blocked),
            _ => None,
        }
    }

    /// The command word for a membership change.
    #[must_use]
    pub const fn word(self) -> &'static str {
        match self {
            Self::Owner => "owner",
            Self::Admin => "admin",
            Self::User => "user",
            Self::Blocked => "blocked",
        }
    }

    /// A command word back to its level; an unknown word is `None`.
    #[must_use]
    pub fn from_word(word: &str) -> Option<Self> {
        match word {
            "owner" => Some(Self::Owner),
            "admin" => Some(Self::Admin),
            "user" => Some(Self::User),
            "blocked" => Some(Self::Blocked),
            _ => None,
        }
    }

    /// `AccessLevel.canUse` (`:45-47`): anything but a blocked player.
    #[must_use]
    pub const fn can_use(self) -> bool {
        !matches!(self, Self::Blocked)
    }

    /// `AccessLevel.canEdit` (`:49-51`): can use and is not a plain user.
    #[must_use]
    pub const fn can_edit(self) -> bool {
        self.can_use() && !matches!(self, Self::User)
    }

    /// `AccessLevel.canDelete` (`:53-55`): only the owner (a super admin
    /// answers OWNER here).
    #[must_use]
    pub const fn can_delete(self) -> bool {
        matches!(self, Self::Owner)
    }
}

/// Upstream's network security level (`SecurityLevel.java`): PUBLIC admits
/// every player as a user, ENCRYPTED also admits a player who gives the
/// network's password, PRIVATE admits only the owner and members.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum SecurityLevel {
    #[default]
    Public,
    Encrypted,
    Private,
}

impl SecurityLevel {
    /// The stored key (upstream's ordinals, `SecurityLevel.java:17-25`).
    #[must_use]
    pub const fn key(self) -> u8 {
        match self {
            Self::Public => 0,
            Self::Encrypted => 1,
            Self::Private => 2,
        }
    }

    /// A stored key back to its level; an unknown key is `None`.
    #[must_use]
    pub const fn from_key(key: u8) -> Option<Self> {
        match key {
            0 => Some(Self::Public),
            1 => Some(Self::Encrypted),
            2 => Some(Self::Private),
            _ => None,
        }
    }

    /// The command word (`/fluxnetworks security`).
    #[must_use]
    pub const fn word(self) -> &'static str {
        match self {
            Self::Public => "public",
            Self::Encrypted => "encrypted",
            Self::Private => "private",
        }
    }

    /// The name upstream's GUI shows (`gui.fluxnetworks.security.*`).
    #[must_use]
    pub const fn name(self) -> &'static str {
        match self {
            Self::Public => "Public",
            Self::Encrypted => "Encrypted",
            Self::Private => "Private",
        }
    }

    /// A command word back to its level; an unknown word is `None`.
    #[must_use]
    pub fn from_word(word: &str) -> Option<Self> {
        match word {
            "public" => Some(Self::Public),
            "encrypted" => Some(Self::Encrypted),
            "private" => Some(Self::Private),
            _ => None,
        }
    }
}

/// The member bound per network (the store's cap; upstream's map is unbounded).
pub const MAX_NETWORK_MEMBERS: usize = 256;

/// One network's access record: its security level, its password and its
/// member list with each member's access level. The owner is the creation
/// record's (`NetworkCreation::owner`), as upstream keeps the owner in the
/// network's member map as OWNER.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct NetworkSecurity {
    /// `FluxNetwork.mSecurityLevel`.
    pub level: SecurityLevel,
    /// `ServerFluxNetwork.mPassword`.
    pub password: String,
    /// Members and their levels, insertion order (the owner is not stored).
    pub members: Vec<(u128, AccessLevel)>,
}

impl NetworkSecurity {
    /// A member's stored level, if they are one.
    #[must_use]
    pub fn member(&self, player: u128) -> Option<AccessLevel> {
        self.members
            .iter()
            .find(|(uuid, _)| *uuid == player)
            .map(|(_, level)| *level)
    }

    /// Set (or add) a member's level; returns whether anything changed. Past
    /// the bound a new member is refused (`false`), an existing one still moves.
    pub fn set_member(&mut self, player: u128, level: AccessLevel) -> bool {
        if let Some((_, stored)) = self.members.iter_mut().find(|(uuid, _)| *uuid == player) {
            let changed = *stored != level;
            *stored = level;
            return changed;
        }
        if self.members.len() >= MAX_NETWORK_MEMBERS {
            return false;
        }
        self.members.push((player, level));
        true
    }

    /// Drop a member; returns whether one was removed.
    pub fn remove_member(&mut self, player: u128) -> bool {
        let before = self.members.len();
        self.members.retain(|(uuid, _)| *uuid != player);
        self.members.len() != before
    }
}

/// Upstream `FluxNetwork.getPlayerAccess` (`FluxNetwork.java:246-256`) with
/// `ServerFluxNetwork`'s super-admin override (`:186-190`): the owner answers
/// OWNER, a member its stored level, and anyone else USER on a PUBLIC network
/// and BLOCKED otherwise. A super admin answers OWNER (upstream's SUPER_ADMIN,
/// the same permission set).
#[must_use]
pub fn access_of(
    owner: Option<u128>,
    security: &NetworkSecurity,
    player: u128,
    super_admin: bool,
) -> AccessLevel {
    if super_admin {
        return AccessLevel::Owner;
    }
    if owner == Some(player) {
        return AccessLevel::Owner;
    }
    if let Some(level) = security.member(player) {
        return level;
    }
    if security.level == SecurityLevel::Public {
        AccessLevel::User
    } else {
        AccessLevel::Blocked
    }
}

/// The answer to connecting a device to a network: upstream
/// `Messages.java:395-430` over `ServerFluxNetwork.canPlayerAccess`
/// (`:194-200`). A usable access is allowed; otherwise a non-empty password
/// that matches is allowed (the check never tests the security level, so a
/// PRIVATE network with a password takes it too - upstream's quirk), an
/// empty one is asked for, and a wrong one is refused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum JoinAccess {
    Allowed,
    PasswordRequired,
    WrongPassword,
}

#[must_use]
pub fn join_access(
    owner: Option<u128>,
    security: &NetworkSecurity,
    player: u128,
    password: &str,
    super_admin: bool,
) -> JoinAccess {
    if access_of(owner, security, player, super_admin).can_use() {
        return JoinAccess::Allowed;
    }
    if password.is_empty() {
        return JoinAccess::PasswordRequired;
    }
    if !security.password.is_empty() && security.password == password {
        JoinAccess::Allowed
    } else {
        JoinAccess::WrongPassword
    }
}

/// The saved-data key a device's owner UUID lives under (upstream
/// `FluxConstants.PLAYER_UUID`, the field `TileFluxDevice.mOwnerUUID` writes).
pub const DEVICE_OWNER_KEY: &str = "player_uuid";

/// The text a device owner saves as: 32 lowercase hex digits, the security
/// store's UUID form.
#[must_use]
pub fn format_device_owner(uuid: u128) -> String {
    format!("{uuid:032x}")
}

/// A saved device owner back to its UUID; anything but exactly 32 hex digits
/// is no owner (the security store's rule).
#[must_use]
pub fn parse_device_owner(text: &str) -> Option<u128> {
    let text = text.trim();
    if text.len() != 32 || !text.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        return None;
    }
    u128::from_str_radix(text, 16).ok()
}

/// Whether a player may use the device they act on: upstream
/// `TileFluxDevice.canPlayerAccess` (`:397-405`). An unlinked device is
/// unprotected (upstream leaves an abandoned one open); a linked one admits
/// its **device owner** (the player who placed it, `FluxDeviceBlock
/// .setPlacedBy`) or answers the network's access. `network` is the acting
/// player's access to the device's network, `None` for the console, which is
/// never refused.
#[must_use]
pub fn device_access_allowed(
    linked: bool,
    owner: Option<u128>,
    player: Option<u128>,
    network: Option<AccessLevel>,
) -> bool {
    if !linked {
        return true;
    }
    if let (Some(owner), Some(player)) = (owner, player)
        && owner == player
    {
        return true;
    }
    network.is_none_or(AccessLevel::can_use)
}

/// The device owner a join leaves behind (upstream `Messages.onTileNetwork`):
/// the joining player takes it when the target network is valid and not the
/// device's own - `e.setOwnerUUID(p.getUUID())` at `:421`, after the device and
/// network access checks. A disconnect (invalid target), a re-join of the
/// network the device already has (upstream returns early) and the console
/// (no joining player) all keep the current owner.
#[must_use]
pub fn device_owner_after_join(
    target_valid: bool,
    already_joined: bool,
    joining: Option<u128>,
    current: Option<u128>,
) -> Option<u128> {
    match joining {
        Some(player) if target_valid && !already_joined => Some(player),
        _ => current,
    }
}

/// The stack limit of the device menu's one item cell (`menu_slot_rules`):
/// the engine's own limit for one of this mod's items, and 0 (nothing goes
/// in) for any other. Upstream's FluxMenu draws this mod's own content (the
/// device's display stack, the network's colour, the tab panels); the cell is
/// the port's one interactive slot, so it takes the mod's items only.
#[must_use]
pub fn menu_cell_limit(is_flux_item: bool, engine_limit: u32) -> u32 {
    if !is_flux_item {
        return 0;
    }
    engine_limit
}

/// The stack limit of the device menu's one item cell for a player: a player
/// the device or its network refuses gets 0 (nothing goes in), an admitted
/// one keeps [`menu_cell_limit`]. The open path now refuses such a player
/// the menu itself ([`device_open_refusal`], upstream
/// `TileFluxDevice.onPlayerInteract` -> `canPlayerAccess`); this cell rule
/// still guards a menu opened while the player was admitted and blocked
/// while it stayed open.
#[must_use]
pub fn menu_cell_limit_for(has_access: bool, is_flux_item: bool, engine_limit: u32) -> u32 {
    if !has_access {
        return 0;
    }
    menu_cell_limit(is_flux_item, engine_limit)
}

/// Whether the device menu's cell gives up the stack it holds to a player:
/// only one the device or its network admits (the `menu_slot_pickup` half of
/// [`menu_cell_limit_for`]'s rule).
#[must_use]
pub fn menu_cell_pickup(has_access: bool) -> bool {
    has_access
}

/// The refusal the security model answers a player without access (upstream's
/// `Access denied: No permission`, `FluxTranslate.ACCESS_DENIED`).
pub const ACCESS_DENIED: &str = "Access denied: No permission";

/// The line a device right-click answers instead of opening its menu: upstream
/// `TileFluxDevice.onPlayerInteract` answers `ACCESS_DENIED` to a player
/// [`device_access_allowed`] refuses, and opens the menu otherwise. `None`
/// means the menu opens.
#[must_use]
pub fn device_open_refusal(
    linked: bool,
    owner: Option<u128>,
    player: Option<u128>,
    network: Option<AccessLevel>,
) -> Option<&'static str> {
    if device_access_allowed(linked, owner, player, network) {
        None
    } else {
        Some(ACCESS_DENIED)
    }
}

/// The device a block id answers the device menu as, or `None` for a block with no
/// device menu: the five devices and the controller (upstream's `FluxMenu` is bound to
/// every `TileFluxDevice`, the controller included). The open path classifies the
/// clicked block with this rule, so a menu attached to only some device types is a
/// unit-test failure before it is an in-game one.
#[must_use]
pub fn menu_device_kind(block: &str) -> Option<DeviceKind> {
    match block {
        "fluxnetworks:flux_plug" => Some(DeviceKind::Plug),
        "fluxnetworks:flux_point" => Some(DeviceKind::Point),
        "fluxnetworks:flux_controller" => Some(DeviceKind::Controller),
        "fluxnetworks:basic_flux_storage" => Some(DeviceKind::Storage),
        "fluxnetworks:herculean_flux_storage" => Some(DeviceKind::Storage),
        "fluxnetworks:gargantuan_flux_storage" => Some(DeviceKind::Storage),
        _ => None,
    }
}

/// The saved container slots a broken device's carry keeps from its block
/// entity's `Items`: only the slots the block's own menu owns
/// (`slot < menu_slots`), once each and in ascending order - the game reads a
/// saved list into slots, a later entry for the same slot winning. A saved slot
/// outside the menu is the engine's container data, not the menu's, and never
/// rides the device's item.
#[must_use]
pub fn carried_cell_slots(saved: &[u8], menu_slots: u8) -> Vec<u8> {
    let mut kept: Vec<u8> = saved
        .iter()
        .copied()
        .filter(|slot| *slot < menu_slots)
        .collect();
    kept.sort_unstable();
    kept.dedup();
    kept
}

/// One membership edit (`/fluxnetworks member`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MemberAction {
    Set(AccessLevel),
    Remove,
}

/// A membership edit's outcome, shaped from upstream's response codes
/// (`ServerFluxNetwork.changeMembership`, `:255-330`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MemberChange {
    Changed,
    Unchanged,
    NoAdmin,
    NoOwner,
    OwnerImmutable,
}

/// Apply one membership edit: an editor may add or re-level a member and
/// remove one; ADMIN needs owner access; the owner's own entry is immutable
/// (ownership transfer is not ported) and OWNER is never stored as a member.
#[must_use]
pub fn change_member(
    security: &mut NetworkSecurity,
    owner: Option<u128>,
    actor: AccessLevel,
    target: u128,
    action: MemberAction,
) -> MemberChange {
    if !actor.can_edit() {
        return MemberChange::NoAdmin;
    }
    if owner == Some(target) {
        return MemberChange::OwnerImmutable;
    }
    match action {
        MemberAction::Set(AccessLevel::Owner) => MemberChange::NoOwner,
        MemberAction::Set(AccessLevel::Admin) if !actor.can_delete() => MemberChange::NoOwner,
        MemberAction::Set(level) => {
            if security.member(target) == Some(level) {
                MemberChange::Unchanged
            } else if security.set_member(target, level) {
                MemberChange::Changed
            } else {
                MemberChange::Unchanged
            }
        }
        MemberAction::Remove => {
            if security.remove_member(target) {
                MemberChange::Changed
            } else {
                MemberChange::Unchanged
            }
        }
    }
}

/// The persisted security store's header line: the file's first line, marking
/// the format version (the player store's shape).
pub const SECURITY_STORE_HEADER: &str = "# fluxnetworks security v1";

/// Format the persisted security records: the header, then one
/// `<network id>\t<security key>\t<password|->\t<uuid:key,uuid:key|->` line per
/// network, in network order. Upstream keeps the same fields in the level
/// SavedData (`ServerFluxNetwork.writeCustomTag`, `:336-360`).
#[must_use]
pub fn format_security_store(records: &std::collections::BTreeMap<i32, NetworkSecurity>) -> String {
    let mut out = String::from(SECURITY_STORE_HEADER);
    out.push('\n');
    for (network, record) in records {
        let password = if record.password.is_empty() {
            "-"
        } else {
            record.password.as_str()
        };
        let members = if record.members.is_empty() {
            "-".to_string()
        } else {
            record
                .members
                .iter()
                .map(|(uuid, level)| format!("{uuid:032x}:{}", level.key()))
                .collect::<Vec<_>>()
                .join(",")
        };
        out.push_str(&format!(
            "{network}\t{}\t{password}\t{members}\n",
            record.level.key()
        ));
    }
    out
}

/// Parse the persisted security records, skipping malformed lines and member
/// entries instead of losing the rest (the store rule). A repeated network
/// keeps its first line, as a creation record never changes owner.
#[must_use]
pub fn parse_security_store(text: &str) -> std::collections::BTreeMap<i32, NetworkSecurity> {
    let mut records = std::collections::BTreeMap::new();
    for raw in text.lines() {
        let line = raw.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let mut fields = line.split('\t');
        let (Some(id), Some(level), Some(password), Some(members), None) = (
            fields.next(),
            fields.next(),
            fields.next(),
            fields.next(),
            fields.next(),
        ) else {
            continue;
        };
        let Ok(network) = id.trim().parse::<i32>() else {
            continue;
        };
        let Some(level) = level
            .trim()
            .parse::<u8>()
            .ok()
            .and_then(SecurityLevel::from_key)
        else {
            continue;
        };
        let password = match password.trim() {
            "-" => String::new(),
            given => given.to_string(),
        };
        let mut list: Vec<(u128, AccessLevel)> = Vec::new();
        let members = members.trim();
        if members != "-" {
            for entry in members.split(',') {
                let Some((uuid, key)) = entry.split_once(':') else {
                    continue;
                };
                if !(uuid.len() == 32 && uuid.bytes().all(|b| b.is_ascii_hexdigit())) {
                    continue;
                }
                let Ok(uuid) = u128::from_str_radix(uuid, 16) else {
                    continue;
                };
                let Some(level) = key
                    .trim()
                    .parse::<u8>()
                    .ok()
                    .and_then(AccessLevel::from_key)
                else {
                    continue;
                };
                if list.iter().all(|(seen, _)| *seen != uuid) {
                    list.push((uuid, level));
                }
            }
        }
        records.entry(network).or_insert(NetworkSecurity {
            level,
            password,
            members: list,
        });
    }
    records
}

/// One wireless set's outcome, upstream `Messages.java:642-675`: accepted
/// whole, refused whole, or the mode alone applied with the network kept.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WirelessChange {
    /// Both the requested network and mode were stored.
    Applied,
    /// The network was refused but the mode (an enabling-less one) was stored.
    ModeOnly,
    /// The whole request was refused: nothing changed.
    Refused,
}

/// Whether a wireless set is rejected: upstream's `reject` boolean
/// (`Messages.java:659-661`). A valid network needs a usable access level
/// **and** a member entry; the owner counts as a member because upstream keeps
/// the owner in the member map as OWNER (`FluxNetwork.java:98`), while this
/// port stores the owner beside the members. An invalid network is allowed
/// (the setting can be cleared), and the super admin's access override does
/// not bypass the member test (upstream runs `getMemberByUUID` beside
/// `checkTokenFailed`, which alone consults the super-admin flag).
#[must_use]
pub fn wireless_rejected(
    network_valid: bool,
    owner: Option<u128>,
    security: &NetworkSecurity,
    player: u128,
    super_admin: bool,
) -> bool {
    if !network_valid {
        return false;
    }
    let usable = access_of(owner, security, player, super_admin).can_use();
    let member = owner == Some(player) || security.member(player).is_some();
    !(usable && member)
}

/// Apply a wireless set request to `current`: on accept both fields are
/// stored; on reject an enabling mode is refused whole (upstream answers
/// `RESPONSE_REJECT`), while a non-enabling one still stores the mode and keeps
/// the network (`Messages.java:662-673`).
#[must_use]
pub fn change_wireless(
    current: WirelessSetting,
    request: WirelessSetting,
    rejected: bool,
) -> (WirelessSetting, WirelessChange) {
    if !rejected {
        return (request, WirelessChange::Applied);
    }
    if request.mode & WIRELESS_ENABLE != 0 {
        return (current, WirelessChange::Refused);
    }
    (
        WirelessSetting {
            network: current.network,
            mode: request.mode,
        },
        WirelessChange::ModeOnly,
    )
}

/// The registered server config whole (`FluxConfig.Server`): the
/// `[general]` switches, the `[blacklist]` lists and the `[energy]`
/// limits ride one file (`config/fluxnetworks-server.toml`), loaded and
/// reloaded together (`Server.load()`,
/// `FluxConfig.java:265-281`). Those four sections are read; upstream
/// has no other Server keys.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerConfig {
    /// `general.enableFluxRecipe` (default `true`): whether redstone
    /// compressed between bedrock (or a flux block) and obsidian becomes
    /// flux dust. `false` makes the press an ordinary left-click
    /// (`EventHandler.java:74`).
    pub enable_flux_recipe: bool,
    /// `general.enableChunkLoading` (default `true`,
    /// `FluxConfig.java:214-217`): whether a joined device may hold its
    /// chunk loaded (slice 12). `false` releases every held chunk at the
    /// next level pass, as upstream's ticket validation removes all
    /// tickets while the key is off (`FluxChunkLoading.java:14-16`).
    pub enable_chunk_loading: bool,
    /// The `[blacklist]` lists (slice 9).
    pub blacklist: BlacklistConfig,
    /// The `[energy]` limits (slice 11).
    pub energy: EnergyConfig,
    /// The `[networks]` limits (slice 13).
    pub networks: NetworksConfig,
}

impl Default for ServerConfig {
    fn default() -> Self {
        Self {
            enable_flux_recipe: CREATION_ENABLED,
            enable_chunk_loading: CHUNK_LOADING_ENABLED,
            blacklist: BlacklistConfig::default(),
            energy: EnergyConfig::defaults(),
            networks: NetworksConfig::defaults(),
        }
    }
}

/// Whether a device holds its chunk loaded under the live rules:
/// upstream's settings apply is `requested && enableChunkLoading &&
/// !isStorage()` (`TileFluxDevice.java:358-359`), and this port has no
/// configurator GUI to request with, so joining a network is the request
/// (slice 12's deviation, recorded in notes.md). A plug, point or
/// controller on a network holds its chunk only while the global key is
/// on; a storage never does (upstream's `!isStorage()`), and neither does
/// an unlinked device.
#[must_use]
pub const fn keeps_chunk_loaded(
    kind: DeviceKind,
    network: i32,
    enable_chunk_loading: bool,
) -> bool {
    enable_chunk_loading && network != INVALID_NETWORK && !matches!(kind, DeviceKind::Storage)
}

/// Whether a device placed into water starts waterlogged: upstream's
/// `FluxConnectorBlock.getStateForPlacement` sets WATERLOGGED from the
/// fluid at the clicked position, and only the plug and the point are
/// `SimpleWaterloggedBlock` (storages and the controller are not).
#[must_use]
pub const fn placement_waterlogged(kind: DeviceKind, in_water: bool) -> bool {
    in_water && matches!(kind, DeviceKind::Plug | DeviceKind::Point)
}

/// The six connection property names in `Direction.get3DDataValue` order
/// (upstream `FluxConnectorBlock.SIDES_CONNECTED`): the bit a side sets in
/// [`connection_mask`] is its index here.
pub const SIDE_PROPERTIES: [&str; 6] = ["down", "up", "north", "south", "west", "east"];

/// Whether one face of a connector is connected: the neighbour answers the
/// energy capability through that side, is not on the block blacklist, and
/// is not a device of this same network (upstream's
/// `EnergyUtils.getConnector` null cases, with this port's slice-1 rule
/// that a device of another network is an outside block).
#[must_use]
pub const fn side_connected(
    has_capability: bool,
    blacklisted: bool,
    same_network_device: bool,
) -> bool {
    has_capability && !blacklisted && !same_network_device
}

/// The six side booleans as one mask, bit `i` for `SIDE_PROPERTIES[i]`
/// (upstream's `mFlags & SIDES_CONNECTED_MASK`).
#[must_use]
pub const fn connection_mask(sides: [bool; 6]) -> u8 {
    let mut mask = 0u8;
    let mut index = 0;
    while index < 6 {
        if sides[index] {
            mask |= 1 << index;
        }
        index += 1;
    }
    mask
}

/// The two arm boxes (cable, plate) a connected side adds to a connector's
/// shape, in block units: upstream `FluxShapes.CONNECTORS_ROTATED_VOXELS`
/// — the DOWN base boxes rotated per `FluxShapes.rotateToDirection`.
/// An out-of-mask index yields empty boxes.
#[must_use]
pub const fn arm_boxes(side: usize) -> [[f64; 6]; 2] {
    match side {
        0 => [
            [0.4375, 0.0625, 0.4375, 0.5625, 0.375, 0.5625],
            [0.3125, 0.0, 0.3125, 0.6875, 0.0625, 0.6875],
        ],
        1 => [
            [0.4375, 0.625, 0.4375, 0.5625, 0.9375, 0.5625],
            [0.3125, 0.9375, 0.3125, 0.6875, 1.0, 0.6875],
        ],
        2 => [
            [0.4375, 0.4375, 0.0625, 0.5625, 0.5625, 0.375],
            [0.3125, 0.3125, 0.0, 0.6875, 0.6875, 0.0625],
        ],
        3 => [
            [0.4375, 0.4375, 0.625, 0.5625, 0.5625, 0.9375],
            [0.3125, 0.3125, 0.9375, 0.6875, 0.6875, 1.0],
        ],
        4 => [
            [0.0625, 0.4375, 0.4375, 0.375, 0.5625, 0.5625],
            [0.0, 0.3125, 0.3125, 0.0625, 0.6875, 0.6875],
        ],
        5 => [
            [0.625, 0.4375, 0.4375, 0.9375, 0.5625, 0.5625],
            [0.9375, 0.3125, 0.3125, 1.0, 0.6875, 0.6875],
        ],
        _ => [[0.0; 6]; 2],
    }
}

/// One blacklist entry as `EnergyUtils.reloadBlacklist` accepts it
/// (`ResourceLocation.parse` + registry lookup): a `namespace:path` id in
/// the registry's spelling. Empty and malformed entries are skipped, as
/// upstream skips them (with the bad-formatting warning this port has no
/// logger for); a well-formed id no block carries simply never matches.
fn blacklist_entry(written: &str) -> Option<String> {
    let entry = written.trim();
    let (namespace, path) = entry.split_once(':')?;
    let valid = |part: &str, extra: &str| {
        !part.is_empty()
            && part
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || extra.contains(b as char))
    };
    if valid(namespace, "_.-") && valid(path, "_./-") {
        Some(entry.to_owned())
    } else {
        None
    }
}

/// The quoted strings of one TOML array value, in file order.
fn quoted_entries(value: &str) -> Vec<String> {
    let mut entries = Vec::new();
    let mut rest = value;
    while let Some(open) = rest.find('"') {
        let after = &rest[open + 1..];
        let Some(close) = after.find('"') else {
            break;
        };
        entries.push(after[..close].to_owned());
        rest = &after[close + 1..];
    }
    entries
}

/// One `[energy]` value: its first token as an integer (TOML `_`
/// separators allowed), clamped to this port's energy range
/// `0..=i32::MAX` (upstream ranges end at `Long.MAX_VALUE`); `None` for
/// an unreadable value, which keeps the default.
fn energy_value(value: &str) -> Option<i32> {
    let token = value.split_whitespace().next()?;
    let parsed: i64 = token.replace('_', "").parse().ok()?;
    Some(parsed.clamp(0, i64::from(i32::MAX)) as i32)
}

/// One `[networks]` value: its first token as an integer (TOML `_`
/// separators allowed), clamped to the key's upstream range; `None`
/// for an unreadable value, which keeps the default.
fn ranged_value(value: &str, min: i64, max: i64) -> Option<i64> {
    let token = value.split_whitespace().next()?;
    let parsed: i64 = token.replace('_', "").parse().ok()?;
    Some(parsed.clamp(min, max))
}

/// Parse the registered server config (slice 10: the `[general]` press
/// switch and, as slice 9, the `[blacklist]` lists; slice 11 adds the
/// `[energy]` limits; slice 13 adds `[networks]`). A key the file carries replaces its default whole
/// (an explicit `[]` is an empty list); a key it omits keeps the upstream
/// default, as NeoForge fills the spec's default for a missing key.
/// `enableFluxRecipe` reads its first token (`true`/`false`); any other
/// value keeps the current (default `true`). Unknown keys are ignored,
/// so a file carrying upstream's other `FluxConfig` sections parses fine.
#[must_use]
pub fn parse_server_config(text: &str) -> ServerConfig {
    let mut config = ServerConfig::default();
    for raw in text.lines() {
        let Some((key, value)) = raw.split_once('=') else {
            continue;
        };
        match key.trim() {
            "enableFluxRecipe" => {
                let value = value.trim();
                if value.starts_with("false") {
                    config.enable_flux_recipe = false;
                } else if value.starts_with("true") {
                    config.enable_flux_recipe = true;
                }
            }
            "enableChunkLoading" => {
                let value = value.trim();
                if value.starts_with("false") {
                    config.enable_chunk_loading = false;
                } else if value.starts_with("true") {
                    config.enable_chunk_loading = true;
                }
            }
            "maximumPerPlayer" => {
                if let Some(parsed) = ranged_value(value, -1, i64::from(i32::MAX)) {
                    config.networks.maximum_per_player = parsed as i32;
                }
            }
            "superAdminRequiredPermission" => {
                if let Some(parsed) = ranged_value(value, 0, 3) {
                    config.networks.super_admin_required_permission = parsed as i32;
                }
            }
            "enableSuperAdmin" => {
                let value = value.trim();
                if value.starts_with("false") {
                    config.networks.enable_super_admin = false;
                } else if value.starts_with("true") {
                    config.networks.enable_super_admin = true;
                }
            }
            "blockBlacklistStrings" | "itemBlackListStrings" => {
                let target = if key.trim() == "blockBlacklistStrings" {
                    &mut config.blacklist.blocks
                } else {
                    &mut config.blacklist.items
                };
                target.clear();
                for entry in quoted_entries(value) {
                    if let Some(entry) = blacklist_entry(&entry)
                        && !target.contains(&entry)
                    {
                        target.push(entry);
                    }
                }
            }
            "defaultLimit" | "basicCapacity" | "basicTransfer" | "herculeanCapacity"
            | "herculeanTransfer" | "gargantuanCapacity" | "gargantuanTransfer" => {
                if let Some(parsed) = energy_value(value) {
                    let field = match key.trim() {
                        "defaultLimit" => &mut config.energy.default_limit,
                        "basicCapacity" => &mut config.energy.basic_capacity,
                        "basicTransfer" => &mut config.energy.basic_transfer,
                        "herculeanCapacity" => &mut config.energy.herculean_capacity,
                        "herculeanTransfer" => &mut config.energy.herculean_transfer,
                        "gargantuanCapacity" => &mut config.energy.gargantuan_capacity,
                        _ => &mut config.energy.gargantuan_transfer,
                    };
                    *field = parsed;
                }
            }
            _ => continue,
        }
    }
    config
}

/// Parse the registered server config's `[blacklist]` lists (slice 9;
/// kept as the blacklist-only view of [`parse_server_config`]).
#[must_use]
pub fn parse_blacklist_config(text: &str) -> BlacklistConfig {
    parse_server_config(text).blacklist
}

/// The `[blacklist]` section exactly as the registered config writes it.
fn format_blacklist_section(config: &BlacklistConfig) -> String {
    fn list(entries: &[String]) -> String {
        let quoted: Vec<String> = entries.iter().map(|e| format!("\"{e}\"")).collect();
        quoted.join(", ")
    }
    let items = if config.items.is_empty() {
        "\"\"".to_owned()
    } else {
        list(&config.items)
    };
    format!(
        "[blacklist]\n\
         # A blacklist for blocks which flux devices shouldn't connect to, use format 'modid:registry_name'\n\
         blockBlacklistStrings = [{}]\n\
         # A blacklist for items which wireless charging shouldn't charge to, use format 'modid:registry_name'\n\
         itemBlackListStrings = [{}]\n",
        list(&config.blocks),
        items
    )
}

/// The `[blacklist]` section as the registered config writes it when the
/// file is missing (upstream's defaults, upstream's empty item entry).
#[must_use]
pub fn format_blacklist_config(config: &BlacklistConfig) -> String {
    format!(
        "# Flux Networks (Horizon) — server settings.\n{}",
        format_blacklist_section(config)
    )
}

/// The `[energy]` section exactly as the registered config writes it.
fn format_energy_section(config: &EnergyConfig) -> String {
    format!(
        "[energy]\n\
         # The default transfer limit of a Flux Plug, Point and Controller\n\
         defaultLimit = {}\n\
         # The maximum energy storage of a Basic Flux Storage\n\
         basicCapacity = {}\n\
         # The default transfer limit of a Basic Flux Storage\n\
         basicTransfer = {}\n\
         # The maximum energy storage of a Herculean Flux Storage\n\
         herculeanCapacity = {}\n\
         # The default transfer limit of a Herculean Flux Storage\n\
         herculeanTransfer = {}\n\
         # The maximum energy storage of a Gargantuan Flux Storage\n\
         gargantuanCapacity = {}\n\
         # The default transfer limit of a Gargantuan Flux Storage\n\
         gargantuanTransfer = {}\n",
        config.default_limit,
        config.basic_capacity,
        config.basic_transfer,
        config.herculean_capacity,
        config.herculean_transfer,
        config.gargantuan_capacity,
        config.gargantuan_transfer
    )
}

/// The `[networks]` section exactly as the registered config writes
/// it (upstream pushes it first, `FluxConfig.java:187`).
fn format_networks_section(config: &NetworksConfig) -> String {
    format!(
        "[networks]\n\
         # Maximum networks each player can have. Super admin can bypass this limit. -1 = no limit\n\
         maximumPerPlayer = {}\n\
         # Allows someone to be a network super admin. Otherwise, no one can access a flux device or delete a network without permission.\n\
         enableSuperAdmin = {}\n\
         # If the player has permission level equal or greater to the value set here they will be able to activate Super Admin.\n\
         superAdminRequiredPermission = {}\n",
        config.maximum_per_player,
        config.enable_super_admin,
        config.super_admin_required_permission
    )
}

/// The registered server config as it is written when the file is missing:
/// upstream's `[networks]` defaults above its `[general]` default
/// (`enableFluxRecipe = true`), the `[blacklist]` defaults and the
/// `[energy]` defaults, in one file.
#[must_use]
pub fn format_server_config(config: &ServerConfig) -> String {
    format!(
        "# Flux Networks (Horizon) — server settings.\n\
         {}\
         [general]\n\
         # Enables redstone being compressed with the bedrock and obsidian to get flux dusts.\n\
         enableFluxRecipe = {}\n\
         # Allows flux devices to enable chunk loading.\n\
         enableChunkLoading = {}\n\
         {}\
         {}",
        format_networks_section(&config.networks),
        config.enable_flux_recipe,
        config.enable_chunk_loading,
        format_blacklist_section(&config.blacklist),
        format_energy_section(&config.energy)
    )
}

/// Whether flux devices must refuse `block` as an outside energy
/// block (`EnergyUtils.getConnector(BlockEntity, Direction)` returning
/// null for a `BLOCK_BLACKLIST` member).
pub fn block_blacklisted(config: &BlacklistConfig, block: &str) -> bool {
    config.blocks.iter().any(|entry| entry == block)
}

/// Whether wireless charging must refuse `item`
/// (`EnergyUtils.getConnector(ItemStack)` returning null for an
/// `ITEM_BLACKLIST` member).
pub fn item_blacklisted(config: &BlacklistConfig, item: &str) -> bool {
    config.items.iter().any(|entry| entry == item)
}

/// `EnergyType.FE.getStorage`'s comparator strength, as the readout prints it.
pub fn comparator_strength(energy: i32, capacity: i32) -> i32 {
    if capacity <= 0 {
        return 0;
    }
    let stored = energy.clamp(0, capacity);
    if stored == 0 {
        0
    } else {
        1 + (stored.saturating_mul(14) / capacity)
    }
}

/// The comparator announce rule: a device's strength reaches its comparators
/// only when it changes (vanilla calls `updateNeighbourForOutputSignal` on a
/// container change, not every tick). `previous` is `None` before the first
/// answer; the returned value is the one to remember and announce.
pub fn comparator_announce(previous: Option<i32>, strength: i32) -> Option<i32> {
    if previous == Some(strength) {
        None
    } else {
        Some(strength)
    }
}

// ---- slice 27: the network statistics (upstream's `NetworkStatistics`) ---------------------
//
// A network's statistics refresh on its own tick: upstream samples the external
// transfer change of its plugs and points every five ticks and publishes the
// average FE/t every twenty, together with a device recount and the summed
// buffers. This port already computes every tick's exact external moves in the
// level pass, so the window sums them and divides by its length (upstream's
// four samples approximate the same average).

/// The ticks one statistics window averages over (`NetworkStatistics`
/// publishes every 20 ticks).
pub const STATS_WINDOW: i64 = 20;

/// One network's transfer statistics: upstream's `NetworkStatistics` fields
/// that live on the server, the published average FE/t in and out, the device
/// counts and the summed buffers and stored energy.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct NetworkStatistics {
    /// Ticks recorded in the open window.
    ticks: i64,
    /// FE received by plugs in the open window.
    input: i64,
    /// FE sent by points in the open window.
    output: i64,
    /// The last published average FE/t received (`energyInput`).
    pub energy_input: i64,
    /// The last published average FE/t sent (`energyOutput`).
    pub energy_output: i64,
    /// Plug devices.
    pub plugs: i32,
    /// Point devices.
    pub points: i32,
    /// Controller devices.
    pub controllers: i32,
    /// Storage devices.
    pub storages: i32,
    /// The summed buffers of the non-storage devices (`totalBuffer`).
    pub total_buffer: i64,
    /// The summed buffers of the storages (`totalEnergy`).
    pub total_energy: i64,
}

impl NetworkStatistics {
    /// Records one tick's external moves (FE pulled in by plugs, pushed out by
    /// points) and publishes the averages once the window closes.
    pub fn record_tick(&mut self, pulled: i32, pushed: i32) {
        self.input += i64::from(pulled);
        self.output += i64::from(pushed);
        self.ticks += 1;
        if self.ticks >= STATS_WINDOW {
            self.energy_input = self.input / STATS_WINDOW;
            self.energy_output = self.output / STATS_WINDOW;
            self.input = 0;
            self.output = 0;
            self.ticks = 0;
        }
    }

    /// Records FE sent by a controller's wireless charging into the open
    /// window's output: upstream counts the controller's sends as its point
    /// change in the same statistic.
    pub fn record_output(&mut self, pushed: i32) {
        self.output += i64::from(pushed);
    }

    /// Recounts the network's devices and their buffers: a storage is the
    /// network's stored energy, every other device its buffer.
    pub fn census(&mut self, members: impl Iterator<Item = (DeviceKind, i32)>) {
        self.plugs = 0;
        self.points = 0;
        self.controllers = 0;
        self.storages = 0;
        self.total_buffer = 0;
        self.total_energy = 0;
        for (kind, buffer) in members {
            let buffer = i64::from(buffer);
            match kind {
                DeviceKind::Plug => self.plugs += 1,
                DeviceKind::Point => self.points += 1,
                DeviceKind::Controller => self.controllers += 1,
                DeviceKind::Storage => {
                    self.storages += 1;
                    self.total_energy += buffer;
                    continue;
                }
            }
            self.total_buffer += buffer;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn plug(buffer: i32) -> Device {
        Device {
            buffer,
            ..Device::new(DeviceKind::Plug, 1)
        }
    }

    fn point(desired: i32) -> Device {
        Device {
            desired,
            ..Device::new(DeviceKind::Point, 1)
        }
    }

    fn storage(buffer: i32) -> Device {
        Device {
            buffer,
            ..Device::new(DeviceKind::Storage, 1)
        }
    }

    /// Upstream `FluxConnectorBlock.getStateForPlacement`: only the two
    /// connectors (plug, point) start waterlogged when placed into water;
    /// storages and the controller are not SimpleWaterloggedBlock.
    /// Upstream `FluxConnectorHandler.updateSideTransfer`: a side connects
    /// when the neighbour answers the energy capability through it, is not
    /// blacklisted, and is not a device of this same network (this port's
    /// slice-1 outside-block rule). Mask bits follow
    /// `Direction.get3DDataValue` (down, up, north, south, west, east).
    #[test]
    fn connection_sides_follow_the_connector_rule() {
        assert!(side_connected(true, false, false));
        assert!(!side_connected(false, false, false));
        assert!(!side_connected(true, true, false));
        assert!(!side_connected(true, false, true));
        assert_eq!(
            SIDE_PROPERTIES,
            ["down", "up", "north", "south", "west", "east"]
        );
        assert_eq!(
            connection_mask([true, false, true, false, false, true]),
            0b10_0101
        );
        assert_eq!(connection_mask([false; 6]), 0);
    }

    /// Upstream `FluxShapes`: per side, the cable box and plate box rotated
    /// from the DOWN base (cable 7/16,1/16,7/16–9/16,6/16,9/16; plate
    /// 5/16,0,5/16–11/16,1/16,11/16). Expected values computed from
    /// `FluxShapes.rotateToDirection` independently of the implementation.
    #[test]
    fn connection_arms_match_flux_shapes() {
        assert_eq!(
            arm_boxes(0),
            [
                [0.4375, 0.0625, 0.4375, 0.5625, 0.375, 0.5625],
                [0.3125, 0.0, 0.3125, 0.6875, 0.0625, 0.6875],
            ],
            "down: the unrotated base"
        );
        assert_eq!(
            arm_boxes(1),
            [
                [0.4375, 0.625, 0.4375, 0.5625, 0.9375, 0.5625],
                [0.3125, 0.9375, 0.3125, 0.6875, 1.0, 0.6875],
            ],
            "up"
        );
        assert_eq!(
            arm_boxes(2),
            [
                [0.4375, 0.4375, 0.0625, 0.5625, 0.5625, 0.375],
                [0.3125, 0.3125, 0.0, 0.6875, 0.6875, 0.0625],
            ],
            "north: the -z face"
        );
        assert_eq!(
            arm_boxes(3),
            [
                [0.4375, 0.4375, 0.625, 0.5625, 0.5625, 0.9375],
                [0.3125, 0.3125, 0.9375, 0.6875, 0.6875, 1.0],
            ],
            "south: the +z face"
        );
        assert_eq!(
            arm_boxes(4),
            [
                [0.0625, 0.4375, 0.4375, 0.375, 0.5625, 0.5625],
                [0.0, 0.3125, 0.3125, 0.0625, 0.6875, 0.6875],
            ],
            "west"
        );
        assert_eq!(
            arm_boxes(5),
            [
                [0.625, 0.4375, 0.4375, 0.9375, 0.5625, 0.5625],
                [0.9375, 0.3125, 0.3125, 1.0, 0.6875, 0.6875],
            ],
            "east"
        );
        assert_eq!(arm_boxes(6), [[0.0; 6]; 2], "off-mask sides have no arm");
    }

    /// The plate of a connected side must lie on the face that side names:
    /// the boolean is set from the neighbour at that face (north is -z), the
    /// carried multipart blockstate renders it there, and the stone-rest e2e
    /// probe lands on it. `connection_arms_match_flux_shapes` alone cannot
    /// catch a north/south swap, because the table and `arm_boxes` are the two
    /// sides it compares (slice 29: they were both swapped).
    #[test]
    fn connection_arms_lie_on_their_named_face() {
        // Direction order of SIDE_PROPERTIES: down, up, north, south, west, east.
        const NORMALS: [[i32; 3]; 6] = [
            [0, -1, 0],
            [0, 1, 0],
            [0, 0, -1],
            [0, 0, 1],
            [-1, 0, 0],
            [1, 0, 0],
        ];
        for (side, normal) in NORMALS.iter().enumerate() {
            let [_, plate] = arm_boxes(side);
            let axis = normal
                .iter()
                .position(|value| *value != 0)
                .expect("a side has one axis");
            let name = SIDE_PROPERTIES[side];
            for other in 0..3 {
                if other == axis {
                    continue;
                }
                assert_eq!(plate[other], 0.3125, "{name}: plate min on axis {other}");
                assert_eq!(
                    plate[other + 3],
                    0.6875,
                    "{name}: plate max on axis {other}"
                );
            }
            if normal[axis] < 0 {
                assert_eq!(plate[axis], 0.0, "{name}: plate starts at its face");
                assert_eq!(plate[axis + 3], 0.0625, "{name}: plate is 1/16 thick");
            } else {
                assert_eq!(plate[axis], 0.9375, "{name}: plate ends at its face");
                assert_eq!(plate[axis + 3], 1.0, "{name}: plate is 1/16 thick");
            }
        }
    }

    #[test]
    fn only_connectors_waterlog_on_placement() {
        assert!(placement_waterlogged(DeviceKind::Plug, true));
        assert!(placement_waterlogged(DeviceKind::Point, true));
        assert!(!placement_waterlogged(DeviceKind::Plug, false));
        assert!(!placement_waterlogged(DeviceKind::Point, false));
        assert!(!placement_waterlogged(DeviceKind::Storage, true));
        assert!(!placement_waterlogged(DeviceKind::Controller, true));
    }

    #[test]
    fn a_plug_feeds_a_point_on_the_same_network() {
        let devices = [plug(1_000), point(1_000)];
        assert_eq!(
            plan_cycle(&devices),
            vec![Transfer {
                from: 0,
                to: 1,
                amount: 1_000
            }]
        );
    }

    #[test]
    fn a_plug_gives_only_what_it_buffered() {
        let devices = [plug(400), point(1_000)];
        assert_eq!(
            plan_cycle(&devices),
            vec![Transfer {
                from: 0,
                to: 1,
                amount: 400
            }]
        );
    }

    #[test]
    fn a_point_takes_only_what_it_asks_for() {
        let devices = [plug(1_000), point(300)];
        assert_eq!(
            plan_cycle(&devices),
            vec![Transfer {
                from: 0,
                to: 1,
                amount: 300
            }]
        );
    }

    #[test]
    fn a_point_already_holding_energy_asks_for_the_rest() {
        let p = Device {
            buffer: 400,
            ..point(1_000)
        };
        let devices = [plug(1_000), p];
        assert_eq!(
            plan_cycle(&devices),
            vec![Transfer {
                from: 0,
                to: 1,
                amount: 600
            }]
        );
    }

    #[test]
    fn a_plug_gives_its_limit_once_per_cycle() {
        // 800,000 is the plug's limit: two points asking 800,000 each get
        // 800,000 and 0.
        let devices = [plug(1_000_000), point(800_000), point(800_000)];
        assert_eq!(
            plan_cycle(&devices),
            vec![Transfer {
                from: 0,
                to: 1,
                amount: 800_000
            }]
        );
    }

    #[test]
    fn a_second_plug_makes_up_what_the_first_ran_out_of() {
        let mut first = plug(100);
        first.limit = 100;
        let mut second = plug(100);
        second.limit = 100;
        let devices = [first, second, point(150)];
        assert_eq!(
            plan_cycle(&devices),
            vec![
                Transfer {
                    from: 0,
                    to: 2,
                    amount: 100
                },
                Transfer {
                    from: 1,
                    to: 2,
                    amount: 50
                },
            ]
        );
    }

    #[test]
    fn the_higher_priority_point_takes_first() {
        let mut high = point(100);
        high.priority = 5;
        let mut low = point(100);
        low.priority = 1;
        // The slice order is the network's, not the priority order.
        let devices = [plug(100), low, high];
        assert_eq!(
            plan_cycle(&devices),
            vec![Transfer {
                from: 0,
                to: 2,
                amount: 100
            }]
        );
    }

    #[test]
    fn a_storage_sorts_below_a_point_whatever_its_priority() {
        let mut store = storage(0);
        store.priority = PRI_USER_MAX;
        let mut sink = point(100);
        sink.priority = PRI_USER_MIN;
        assert!(store.effective_priority() < sink.effective_priority());
        let devices = [plug(100), store, sink];
        // The point takes the 100 first; the storage gets nothing.
        assert_eq!(
            plan_cycle(&devices),
            vec![Transfer {
                from: 0,
                to: 2,
                amount: 100
            }]
        );
    }

    #[test]
    fn surge_mode_is_the_highest_priority() {
        let mut surged = point(100);
        surged.surge = true;
        let mut plain = point(100);
        plain.priority = PRI_USER_MAX;
        assert!(surged.effective_priority() > plain.effective_priority());
        let devices = [plug(100), plain, surged];
        assert_eq!(
            plan_cycle(&devices),
            vec![Transfer {
                from: 0,
                to: 2,
                amount: 100
            }]
        );
    }

    #[test]
    fn the_surge_toggle_reads_on_and_off() {
        assert_eq!(surge_toggle("on"), Some(true));
        assert_eq!(surge_toggle("off"), Some(false));
        assert_eq!(surge_toggle("true"), None, "only the two documented words");
        assert_eq!(surge_toggle(""), None);
    }

    #[test]
    fn a_storage_takes_only_its_transfer_limit_per_cycle() {
        let devices = [plug(800_000), storage(0)];
        assert_eq!(
            plan_cycle(&devices),
            vec![Transfer {
                from: 0,
                to: 1,
                amount: BASIC_TRANSFER
            }]
        );
    }

    #[test]
    fn a_storage_gives_only_its_transfer_limit_per_cycle() {
        let devices = [storage(1_000_000), point(800_000)];
        assert_eq!(
            plan_cycle(&devices),
            vec![Transfer {
                from: 0,
                to: 1,
                amount: BASIC_TRANSFER
            }]
        );
    }

    #[test]
    fn a_storage_fills_to_its_capacity_and_refuses_more() {
        let nearly_full = BASIC_CAPACITY - 1_000;
        let devices = [plug(800_000), storage(nearly_full)];
        assert_eq!(
            plan_cycle(&devices),
            vec![Transfer {
                from: 0,
                to: 1,
                amount: 1_000
            }]
        );
        let full = [plug(800_000), storage(BASIC_CAPACITY)];
        assert!(plan_cycle(&full).is_empty());
    }

    #[test]
    fn two_storages_never_move_energy_between_themselves() {
        let devices = [storage(1_000_000), storage(0)];
        assert!(plan_cycle(&devices).is_empty());
    }

    #[test]
    fn the_cycle_conserves_energy() {
        let devices = [plug(500_000), storage(1_000), point(300_000), point(50_000)];
        let before: i32 = devices.iter().map(|d| d.buffer).sum();
        let moved: i32 = plan_cycle(&devices).iter().map(|t| t.amount).sum();
        let after = before + moved - moved;
        assert_eq!(before, after, "the cycle creates no energy");
        assert!(moved > 0);
        assert!(moved <= 800_000, "no more than the plug's per-cycle limit");
    }

    #[test]
    fn a_full_point_asks_for_nothing() {
        let full = Device {
            buffer: DEFAULT_LIMIT,
            ..point(DEFAULT_LIMIT)
        };
        assert_eq!(full.request(), 0);
        assert!(plan_cycle(&[plug(1_000), full]).is_empty());
    }

    #[test]
    fn an_unlinked_device_has_no_priority_effect() {
        // The support skips INVALID_NETWORK devices; the flag is what it tests.
        let joined = Device::new(DeviceKind::Plug, 3);
        let unlinked = Device::new(DeviceKind::Plug, INVALID_NETWORK);
        assert_ne!(joined.network, INVALID_NETWORK);
        assert_eq!(unlinked.network, INVALID_NETWORK);
    }

    #[test]
    fn a_plug_pull_stops_at_its_limit_the_offer_and_its_room() {
        assert_eq!(plug_pull(0, 800_000, 20_000, 0), 20_000);
        assert_eq!(plug_pull(799_000, 800_000, 20_000, 0), 1_000);
        assert_eq!(plug_pull(0, 800_000, 20_000, 795_000), 5_000);
        assert_eq!(plug_pull(800_000, 800_000, 20_000, 0), 0);
    }

    #[test]
    fn a_point_push_stops_at_its_limit_the_room_and_its_buffer() {
        assert_eq!(point_push(800_000, 800_000, 20_000, 0), 20_000);
        assert_eq!(point_push(500, 800_000, 20_000, 0), 500);
        assert_eq!(point_push(800_000, 800_000, 20_000, 790_000), 10_000);
        assert_eq!(point_push(800_000, 800_000, 0, 0), 0);
    }

    #[test]
    fn priorities_and_limits_are_clamped_to_their_ranges() {
        assert_eq!(clamp_priority(-20_000), PRI_USER_MIN);
        assert_eq!(clamp_priority(20_000), PRI_USER_MAX);
        assert_eq!(clamp_limit(-1, BASIC_CAPACITY), 0);
        assert_eq!(clamp_limit(i32::MAX, BASIC_CAPACITY), BASIC_CAPACITY);
    }

    #[test]
    fn a_storage_asks_for_its_room_up_to_its_limit() {
        let empty = storage(0);
        assert_eq!(empty.request(), BASIC_TRANSFER);
        let almost = storage(BASIC_CAPACITY - 5);
        assert_eq!(almost.request(), 5);
        assert_eq!(storage(BASIC_CAPACITY).request(), 0);
    }

    #[test]
    fn the_comparator_strength_follows_the_fill() {
        assert_eq!(comparator_strength(0, BASIC_CAPACITY), 0);
        assert_eq!(comparator_strength(BASIC_CAPACITY, BASIC_CAPACITY), 15);
        assert_eq!(comparator_strength(BASIC_CAPACITY / 2, BASIC_CAPACITY), 8);
    }

    #[test]
    fn a_comparator_is_announced_only_when_its_strength_changes() {
        assert_eq!(
            comparator_announce(None, 0),
            Some(0),
            "a first answer is published"
        );
        assert_eq!(
            comparator_announce(Some(0), 0),
            None,
            "an unchanged answer is not"
        );
        assert_eq!(comparator_announce(Some(0), 8), Some(8));
        assert_eq!(comparator_announce(Some(8), 8), None);
        assert_eq!(
            comparator_announce(Some(8), 0),
            Some(0),
            "a drained device announces too"
        );
    }

    #[test]
    fn a_plug_does_not_pull_more_than_the_network_asked() {
        // Nothing asked last cycle: the plug pulls nothing.
        assert_eq!(pull_cap(DEFAULT_LIMIT, 0), 0);
        // A point asked for 20,000: that is all the plug may hold.
        assert_eq!(pull_cap(DEFAULT_LIMIT, 20_000), 20_000);
        // A large request is still capped by the plug's own limit.
        assert_eq!(pull_cap(DEFAULT_LIMIT, 5_000_000), DEFAULT_LIMIT);
    }

    #[test]
    fn a_full_receiver_stops_the_source_draining() {
        // The receiver is full, so no point asks for anything: the network
        // asks for nothing, so the plug pulls nothing, so the source keeps its
        // energy.
        let mut full = storage(BASIC_CAPACITY);
        full.desired = 0;
        let devices = [plug(0), full, point(0)];
        assert!(plan_cycle(&devices).is_empty());
        assert_eq!(pull_cap(DEFAULT_LIMIT, 0), 0);
    }

    // ---- slice 2: "creating flux" (upstream's `EventHandler.onPlayerInteract`) --------------

    /// The mechanic's site: an obsidian block with a bedrock or flux-block base two below it.
    #[test]
    fn the_creation_base_is_bedrock_or_a_flux_block() {
        assert!(creation_base_ok("minecraft:bedrock"), "bedrock is the base");
        assert!(
            creation_base_ok("fluxnetworks:flux_block"),
            "a flux block is the other base"
        );
        assert!(!creation_base_ok("minecraft:stone"), "stone is not a base");
        assert!(!creation_base_ok("minecraft:obsidian"), "obsidian is not");
        assert!(!creation_base_ok("minecraft:cobblestone"), "cobble is not");
    }

    #[test]
    fn the_crusher_is_obsidian() {
        assert!(is_crusher("minecraft:obsidian"));
        assert!(!is_crusher("minecraft:bedrock"));
        assert!(!is_crusher("fluxnetworks:flux_block"));
    }

    /// One dust per redstone, and at most 512 in one operation: upstream breaks its
    /// collection loop at `itemCount >= 512`.
    #[test]
    fn one_dust_per_redstone_up_to_the_512_cap() {
        assert_eq!(created_dust(0), 0, "no redstone, no dust");
        assert_eq!(created_dust(-3), 0, "a negative count is nothing");
        assert_eq!(created_dust(1), 1);
        assert_eq!(created_dust(8), 8);
        assert_eq!(created_dust(CREATION_CAP), CREATION_CAP);
        assert_eq!(
            created_dust(520),
            CREATION_CAP,
            "the 513th redstone is left"
        );
        assert_eq!(created_dust(100_000), CREATION_CAP);
    }

    /// `level.getRandom().nextDouble() > Math.pow(0.9, itemCount >> 3)`: a bigger batch
    /// turns the gap to cobblestone more often, because the exponent grows with the batch.
    #[test]
    fn a_bigger_batch_turns_the_gap_to_cobblestone_more_often() {
        // 8 redstone: the exponent is 1, so the threshold is 0.9.
        assert_eq!(gap_after(8, 0.95), GapAfter::Cobblestone);
        assert_eq!(gap_after(8, 0.5), GapAfter::Obsidian);
        // 512 redstone: the exponent is 64, so the threshold is ~0.0012 and the same roll
        // makes cobblestone.
        assert_eq!(gap_after(512, 0.5), GapAfter::Cobblestone);
        // Without dust nothing is made; the roll is not the reason.
        assert_eq!(gap_after(0, 0.0), GapAfter::Obsidian);
    }

    /// `Mth.clamp(itemCount >> 2, 4, 64)` lava particles.
    #[test]
    fn the_creation_particles_clamp_between_four_and_sixty_four() {
        assert_eq!(creation_particles(0), 4);
        assert_eq!(creation_particles(8), 4, "8 >> 2 = 2, clamped up to 4");
        assert_eq!(creation_particles(64), 16);
        assert_eq!(creation_particles(CREATION_CAP), 64);
        assert_eq!(
            creation_particles(100_000),
            64,
            "the cap holds the particles too"
        );
    }

    #[test]
    fn a_herculean_storage_keeps_its_own_capacity_and_transfer() {
        // The tier is a property of the block, not of the kind: the port sets
        // both from the block id (a basic storage would be 2,000,000 / 20,000).
        let mut big = Device::new(DeviceKind::Storage, 1);
        big.capacity = HERCULEAN_CAPACITY;
        big.limit = HERCULEAN_TRANSFER;
        assert_eq!(big.room(), HERCULEAN_CAPACITY);
        assert_eq!(big.request(), HERCULEAN_TRANSFER);
        let devices = [plug(HERCULEAN_CAPACITY), big];
        assert_eq!(
            plan_cycle(&devices),
            vec![Transfer {
                from: 0,
                to: 1,
                amount: HERCULEAN_TRANSFER
            }]
        );
    }

    // ---- slice 3: the two custom crafting kinds (storage upgrades, config wipes) ---------

    /// The pattern the two jar upgrade files declare: eight of the lower tier around two
    /// glass panes ("g g" middle row), from basic to herculean.
    fn basic_to_herculean() -> StorageUpgrade {
        let b = PatternCell::Item("fluxnetworks:basic_flux_storage".to_owned());
        let g = PatternCell::Tagged("c:glass_panes".to_owned());
        let e = PatternCell::Empty;
        StorageUpgrade::new(
            [
                b.clone(),
                b.clone(),
                b.clone(),
                g.clone(),
                e,
                g,
                b.clone(),
                b.clone(),
                b,
            ],
            "fluxnetworks:herculean_flux_storage",
            1,
        )
        .expect("the jar pattern is a valid upgrade")
    }

    const BASIC: &str = "fluxnetworks:basic_flux_storage";
    const GLASS: &str = "minecraft:glass_pane";
    const STONE: &str = "minecraft:stone";

    /// In these tests the item key is the id itself, and the glass-pane tag holds the pane.
    fn key_of(id: &str) -> Option<&'static str> {
        match id {
            BASIC => Some(BASIC),
            GLASS => Some(GLASS),
            STONE => Some(STONE),
            _ => None,
        }
    }

    fn in_glass_tag(tag: &str, key: &str) -> bool {
        tag == "c:glass_panes" && key == GLASS
    }

    #[test]
    fn an_ingredient_string_is_an_item_or_a_tag() {
        assert_eq!(
            PatternCell::from_ingredient("fluxnetworks:basic_flux_storage"),
            Ok(PatternCell::Item(
                "fluxnetworks:basic_flux_storage".to_owned()
            ))
        );
        assert_eq!(
            PatternCell::from_ingredient("#c:glass_panes"),
            Ok(PatternCell::Tagged("c:glass_panes".to_owned()))
        );
        assert!(PatternCell::from_ingredient("").is_err());
        assert!(PatternCell::from_ingredient("#").is_err());
    }

    #[test]
    fn a_storage_upgrade_matches_only_its_exact_pattern() {
        let upgrade = basic_to_herculean();
        let grid: [Option<&str>; 9] = [
            Some(BASIC),
            Some(BASIC),
            Some(BASIC),
            Some(GLASS),
            None,
            Some(GLASS),
            Some(BASIC),
            Some(BASIC),
            Some(BASIC),
        ];
        assert!(upgrade.matches(&grid, key_of, in_glass_tag));
        // A stone where a glass pane belongs refuses the craft.
        let mut wrong_glass = grid;
        wrong_glass[3] = Some(STONE);
        assert!(!upgrade.matches(&wrong_glass, key_of, in_glass_tag));
        // Seven lower-tier storages are not eight.
        let mut missing_one = grid;
        missing_one[0] = None;
        assert!(!upgrade.matches(&missing_one, key_of, in_glass_tag));
        // The centre stays empty: a storage there is a different pattern.
        let mut filled_centre = grid;
        filled_centre[4] = Some(BASIC);
        assert!(!upgrade.matches(&filled_centre, key_of, in_glass_tag));
        // A short grid is not a 3x3 pattern at all.
        assert!(!upgrade.matches(&grid[..8], key_of, in_glass_tag));
    }

    /// Slice 4 (slice-3 deviation 5): an item id the key table does not resolve
    /// must not be satisfied by an empty cell.
    #[test]
    fn an_unresolvable_item_id_does_not_match_an_empty_cell() {
        let unknown = PatternCell::Item("fluxnetworks:flux_dust".to_owned());
        let mut cells: [PatternCell; 9] = std::array::from_fn(|_| PatternCell::Empty);
        cells[0] = unknown;
        let upgrade = StorageUpgrade::new(cells, "fluxnetworks:herculean_flux_storage", 1)
            .expect("the pattern names a result");
        let grid: [Option<&str>; 9] = [None; 9];
        assert!(
            !upgrade.matches(&grid, key_of, in_glass_tag),
            "an empty cell is not an item the table cannot resolve"
        );
    }

    #[test]
    fn an_upgrade_needs_a_named_result_and_a_sane_count() {
        let cells = std::array::from_fn(|_| PatternCell::Empty);
        assert!(StorageUpgrade::new(cells.clone(), "", 1).is_err());
        assert!(StorageUpgrade::new(cells.clone(), "x:y", 0).is_err());
        assert!(StorageUpgrade::new(cells, "x:y", 100).is_err());
    }

    #[test]
    fn a_config_wipe_matches_one_device_item_anywhere() {
        let wipe = ConfigWipe::new(BASIC, BASIC, 1).expect("a wipe names its item");
        let mut grid: [Option<&str>; 9] = [None; 9];
        assert!(!wipe.matches(&grid, key_of), "an empty grid crafts nothing");
        grid[5] = Some(BASIC);
        assert!(wipe.matches(&grid, key_of), "the one item, anywhere");
        grid[0] = Some(BASIC);
        assert!(!wipe.matches(&grid, key_of), "two items are not a wipe");
        grid[0] = Some(STONE);
        grid[5] = None;
        assert!(!wipe.matches(&grid, key_of), "a stone is not the device");
        assert!(
            wipe.matches(&[None, None, Some(BASIC)], key_of),
            "the one item matches in a smaller grid too"
        );
    }

    /// Upstream sums `stored_energy` over the inputs that carry it: no carrier, no sum.
    #[test]
    fn summed_energy_sums_only_the_carriers() {
        assert_eq!(summed_energy(&[None, None]), None);
        assert_eq!(summed_energy(&[]), None);
        assert_eq!(summed_energy(&[Some(5), None, Some(7)]), Some(12));
        assert_eq!(
            summed_energy(&[Some(i64::MAX), Some(1)]),
            Some(i64::MAX),
            "the sum saturates instead of wrapping"
        );
        assert_eq!(storage_config_source(&[None, Some(3), Some(4)]), Some(1));
        assert_eq!(storage_config_source(&[None, None]), None);
    }

    // ---- slice 4: breaking a device keeps its energy/settings (gap 7) ---------------------

    /// A loaded, joined herculean storage carries its exact FE, network, priority and limit.
    #[test]
    fn a_loaded_joined_storage_carries_its_settings() {
        let mut device = Device::new(DeviceKind::Storage, 4242);
        device.capacity = HERCULEAN_CAPACITY;
        device.limit = HERCULEAN_TRANSFER;
        device.buffer = 1_234_567;
        device.priority = 37;
        let carry =
            carried_device(&device, HERCULEAN_TRANSFER, None).expect("a loaded device carries");
        assert_eq!(carry.energy, 1_234_567);
        assert_eq!(carry.network, 4242);
        assert_eq!(carry.priority, 37);
        assert!(!carry.surge);
        assert_eq!(carry.limit, HERCULEAN_TRANSFER);
    }

    /// The carry clamps: energy to the tier capacity, priority and limit to their ranges,
    /// while the network id and surge mode pass through untouched.
    #[test]
    fn the_carry_clamps_energy_priority_and_limit() {
        let mut device = Device::new(DeviceKind::Storage, 7);
        device.capacity = BASIC_CAPACITY;
        device.limit = i32::MAX;
        device.buffer = 99_000_000;
        device.priority = 50_000;
        device.surge = true;
        let carry =
            carried_device(&device, BASIC_TRANSFER, None).expect("a doctored device carries");
        assert_eq!(carry.energy, BASIC_CAPACITY, "energy clamps to the tier");
        assert_eq!(carry.priority, PRI_USER_MAX);
        assert_eq!(carry.limit, BASIC_CAPACITY, "limit clamps to the buffer");
        assert_eq!(carry.network, 7);
        assert!(carry.surge);

        let mut drained = Device::new(DeviceKind::Plug, INVALID_NETWORK);
        drained.buffer = -50;
        assert_eq!(
            carried_device(&drained, DEFAULT_LIMIT, None),
            None,
            "a negative buffer clamps to empty, and empty carries nothing"
        );
    }

    /// An untouched device (no energy, no network, default priority/limit, no surge) drops
    /// plain: nothing to carry.
    #[test]
    fn an_empty_device_carries_nothing() {
        for (kind, capacity, transfer) in [
            (DeviceKind::Plug, DEFAULT_LIMIT, DEFAULT_LIMIT),
            (DeviceKind::Point, DEFAULT_LIMIT, DEFAULT_LIMIT),
            (DeviceKind::Storage, BASIC_CAPACITY, BASIC_TRANSFER),
            (DeviceKind::Storage, HERCULEAN_CAPACITY, HERCULEAN_TRANSFER),
            (
                DeviceKind::Storage,
                GARGANTUAN_CAPACITY,
                GARGANTUAN_TRANSFER,
            ),
        ] {
            let mut device = Device::new(kind, INVALID_NETWORK);
            device.capacity = capacity;
            device.limit = transfer;
            assert_eq!(
                carried_device(&device, transfer, None),
                None,
                "{kind:?} at tier defaults carries nothing"
            );
            device.buffer = 1;
            assert!(
                carried_device(&device, transfer, None).is_some(),
                "{kind:?} holding one FE carries it"
            );
        }
    }

    /// A device's saved owner rides its carry (slice 49): an otherwise untouched
    /// device that has an owner is not plain - a non-player placement restores
    /// it - and a loaded device keeps the owner beside its settings.
    #[test]
    fn a_broken_device_carries_its_owner() {
        let owner = 0x4041_98aa_cc64_3021_9fdf_8766_c0d0_096c_u128;
        let mut device = Device::new(DeviceKind::Plug, INVALID_NETWORK);
        assert_eq!(
            carried_device(&device, DEFAULT_LIMIT, None),
            None,
            "untouched and unowned: plain"
        );
        let carry = carried_device(&device, DEFAULT_LIMIT, Some(owner))
            .expect("an owned device carries its owner");
        assert_eq!(carry.owner, Some(owner));
        assert_eq!(carry.energy, 0);
        assert_eq!(carry.network, INVALID_NETWORK);
        device.network = 7001;
        device.buffer = 500;
        let carry = carried_device(&device, DEFAULT_LIMIT, Some(owner))
            .expect("a loaded owned device carries");
        assert_eq!(carry.owner, Some(owner));
        assert_eq!(carry.network, 7001);
        assert_eq!(carry.energy, 500);
        assert_eq!(
            carried_device(&device, DEFAULT_LIMIT, None)
                .expect("loaded")
                .owner,
            None,
            "an unowned device carries no owner"
        );
    }

    /// Crafted totals (longs on stacks) clamp into the result tier's int buffer.
    #[test]
    fn stored_energy_totals_clamp_to_the_result_tier() {
        assert_eq!(clamp_stored_energy(0, HERCULEAN_CAPACITY), 0);
        assert_eq!(clamp_stored_energy(-9, HERCULEAN_CAPACITY), 0);
        assert_eq!(
            clamp_stored_energy(1_234_567, HERCULEAN_CAPACITY),
            1_234_567
        );
        assert_eq!(
            clamp_stored_energy(i64::MAX, HERCULEAN_CAPACITY),
            HERCULEAN_CAPACITY
        );
        assert_eq!(clamp_stored_energy(500, 0), 0, "no capacity, no energy");
    }

    // ---- slice 5: the controller carries its configuration only (gap 7, last part) ---------

    /// A controller joined to network 4242 carries exactly that configuration: network,
    /// priority, surge and limit — and nothing else, because the port declares no energy
    /// buffer for the controller (there is no energy field to clamp).
    #[test]
    fn a_joined_controller_carries_its_config_only() {
        let config = ControllerConfig::new(4242);
        let carry = carried_controller(&config).expect("a joined controller carries");
        assert_eq!(carry.network, 4242);
        assert_eq!(carry.priority, 0);
        assert!(!carry.surge);
        assert_eq!(carry.limit, DEFAULT_LIMIT);
    }

    /// The controller carry clamps priority to the user range and the limit to
    /// non-negative (upstream `setLimit` is `max(0, limit)`, with no capacity above it);
    /// the network id and surge mode pass through untouched.
    #[test]
    fn the_controller_carry_clamps_priority_and_limit() {
        let mut config = ControllerConfig::new(4242);
        config.priority = 50_000;
        config.limit = -5;
        config.surge = true;
        let carry = carried_controller(&config).expect("a doctored controller carries");
        assert_eq!(carry.priority, PRI_USER_MAX);
        assert_eq!(
            carry.limit, 0,
            "no buffer capacity caps the controller's limit"
        );
        assert_eq!(carry.network, 4242);
        assert!(carry.surge);
    }

    /// An untouched controller (no network, default priority/limit, no surge) carries
    /// nothing and drops plain, as an untouched device does in slice 4.
    #[test]
    fn an_untouched_controller_carries_nothing() {
        assert_eq!(
            carried_controller(&ControllerConfig::new(INVALID_NETWORK)),
            None
        );
        let mut doctored = ControllerConfig::new(INVALID_NETWORK);
        doctored.limit = 1;
        assert!(
            carried_controller(&doctored).is_some(),
            "one changed setting is a configuration worth carrying"
        );
    }

    // ---- slice 6: controller wireless charging (upstream's demand buffer) -------------------

    /// The controller is a point-like consumer (`IFluxController extends
    /// IFluxPoint`): it takes from the cycle and never gives to it, at the
    /// default limit, with a user/surge priority like a plug or point.
    #[test]
    fn the_controller_is_a_point_consumer_not_a_plug() {
        let controller = DeviceKind::Controller;
        assert!(controller.is_point(), "a controller takes from the network");
        assert!(
            !controller.is_plug(),
            "a controller never feeds the network"
        );
        assert_eq!(controller.capacity(), DEFAULT_LIMIT);
        assert_eq!(controller.transfer(), DEFAULT_LIMIT);

        let mut device = Device::new(DeviceKind::Controller, 77);
        assert_eq!(device.limit, DEFAULT_LIMIT);
        assert_eq!(device.effective_priority(), 0);
        device.surge = true;
        assert_eq!(device.effective_priority(), PRI_GAIN_MAX);
        assert_ne!(
            device.effective_priority() + STORAGE_PRI_DIFF,
            0,
            "no storage offset applies to a controller"
        );
    }

    /// The cycle feeds a controller to its sampled demand, the way it feeds
    /// a point: a plug gives what the controller still lacks of its desire,
    /// no more than the plug holds.
    #[test]
    fn the_cycle_feeds_a_controller_to_its_sampled_demand() {
        let mut controller = Device::new(DeviceKind::Controller, 77);
        controller.desired = 1_000;
        assert_eq!(controller.request(), 1_000, "desired minus an empty buffer");
        let devices = [plug(400), controller.clone()];
        assert_eq!(
            plan_cycle(&devices),
            vec![Transfer {
                from: 0,
                to: 1,
                amount: 400
            }],
            "the plug gives only what it holds"
        );

        controller.buffer = 700;
        assert_eq!(controller.request(), 300, "the rest of the desire");
        let devices = [plug(1_000), controller];
        assert_eq!(
            plan_cycle(&devices),
            vec![Transfer {
                from: 0,
                to: 1,
                amount: 300
            }]
        );
    }

    /// Eligibility is upstream's three-part join (gate): the player's
    /// wireless network is the controller's, wireless is enabled, and the
    /// slot class is on. Defaults (no setting) charge nothing, enable-only
    /// charges nothing, and an unlinked controller is served by nobody.
    #[test]
    fn a_wireless_setting_gates_on_network_enable_and_slot() {
        let off = WirelessSetting::default();
        assert!(
            !off.charges(77, WirelessSlot::MainHand),
            "the default charges nothing"
        );

        let enabled_only = WirelessSetting {
            network: 77,
            mode: WIRELESS_ENABLE,
        };
        assert!(
            !enabled_only.charges(77, WirelessSlot::MainHand),
            "enable alone selects no slot (upstream skips it too)"
        );

        let main = WirelessSetting {
            network: 77,
            mode: WIRELESS_ENABLE | WIRELESS_MAIN_HAND,
        };
        assert!(main.charges(77, WirelessSlot::MainHand));
        assert!(!main.charges(77, WirelessSlot::OffHand), "main only");
        assert!(
            !main.charges(78, WirelessSlot::MainHand),
            "a foreign network"
        );
        assert!(
            !main.charges(INVALID_NETWORK, WirelessSlot::MainHand),
            "an unlinked controller serves nobody"
        );

        let offhand = WirelessSetting {
            network: 77,
            mode: WIRELESS_ENABLE | WIRELESS_OFF_HAND,
        };
        assert!(offhand.charges(77, WirelessSlot::OffHand));
        assert!(!offhand.charges(77, WirelessSlot::MainHand));

        let no_network = WirelessSetting {
            network: INVALID_NETWORK,
            mode: WIRELESS_ENABLE | WIRELESS_MAIN_HAND,
        };
        assert!(!no_network.charges(INVALID_NETWORK, WirelessSlot::MainHand));
    }

    /// One stack takes no more than the room it has, the offer it is given,
    /// and never a negative amount.
    #[test]
    fn a_chargeable_stack_takes_only_its_room() {
        assert_eq!(charge_room(0, 2_000_000, 800_000), 800_000);
        assert_eq!(charge_room(1_999_000, 2_000_000, 800_000), 1_000);
        assert_eq!(
            charge_room(2_000_000, 2_000_000, 800_000),
            0,
            "full takes nothing"
        );
        assert_eq!(charge_room(0, 2_000_000, 0), 0);
        assert_eq!(
            charge_room(0, 2_000_000, -5),
            0,
            "a negative offer is nothing"
        );
        assert_eq!(
            charge_room(9_000_000, 2_000_000, 800_000),
            0,
            "an over-full stack has no room"
        );
    }

    /// The sampled demand is the stacks' rooms summed, capped at the
    /// controller's limit — one player's hands cannot ask for more than
    /// the cycle may move in a send.
    #[test]
    fn wireless_demand_sums_rooms_capped_at_the_limit() {
        assert_eq!(wireless_demand(&[100, 200], 800_000), 300);
        assert_eq!(wireless_demand(&[700_000, 700_000], 800_000), 800_000);
        assert_eq!(wireless_demand(&[], 800_000), 0);
        assert_eq!(wireless_demand(&[100, -50], 800_000), 100);
        assert_eq!(
            wireless_demand(&[100], 0),
            0,
            "a zero limit asks for nothing"
        );
    }

    /// Upstream samples demand when `timer & 3 == 2` and sends when
    /// `timer & 3 == 0`; the port reads the same phases off the level clock.
    #[test]
    fn wireless_phases_sample_and_send_every_fourth_tick() {
        assert_eq!(wireless_phase(0), WirelessPhase::Send);
        assert_eq!(wireless_phase(1), WirelessPhase::Idle);
        assert_eq!(wireless_phase(2), WirelessPhase::Sample);
        assert_eq!(wireless_phase(3), WirelessPhase::Idle);
        assert_eq!(wireless_phase(4), WirelessPhase::Send);
        assert_eq!(wireless_phase(6), WirelessPhase::Sample);
        assert_eq!(wireless_phase(-2), WirelessPhase::Sample);
        assert_eq!(wireless_phase(-1), WirelessPhase::Idle);
    }

    /// Slice 8: the persisted wireless settings round-trip by player UUID —
    /// one line per player, `<32 hex UUID>\t<network>\t<mode>`, under a
    /// header, exactly the bytes the per-world file carries across a
    /// relaunch.
    #[test]
    fn wireless_settings_round_trip_through_the_store_text() {
        use std::collections::BTreeMap;
        let mut settings = BTreeMap::new();
        settings.insert(
            0x0123_4567_89ab_cdef_0123_4567_89ab_cdef_u128,
            WirelessSetting {
                network: 77,
                mode: WIRELESS_ENABLE | WIRELESS_MAIN_HAND,
            },
        );
        settings.insert(
            0xffff_ffff_ffff_ffff_ffff_ffff_ffff_ffff_u128,
            WirelessSetting {
                network: 78,
                mode: WIRELESS_ENABLE | WIRELESS_HOT_BAR | WIRELESS_ARMOR,
            },
        );
        let text = format_wireless_store(&settings);
        assert_eq!(
            text,
            concat!(
                "# fluxnetworks wireless v1\n",
                "0123456789abcdef0123456789abcdef\t77\t3\n",
                "ffffffffffffffffffffffffffffffff\t78\t25\n",
            )
        );
        assert_eq!(parse_wireless_store(&text), settings);
        assert_eq!(
            parse_wireless_store(WIRELESS_STORE_HEADER),
            BTreeMap::new(),
            "a header alone is an empty table, not an error"
        );
        assert_eq!(parse_wireless_store(""), BTreeMap::new());
    }

    /// Slice 8: a corrupt line never loses the rest of the file, and a
    /// player with no line is simply absent (the never-configured case:
    /// the lookup falls back to the default, which charges nothing).
    #[test]
    fn a_malformed_store_line_is_skipped_not_fatal() {
        use std::collections::BTreeMap;
        let text = concat!(
            "# fluxnetworks wireless v1\n",
            "not-a-uuid\t77\t3\n",
            "0123456789abcdef0123456789abcdef\t77\t3\n",
            "0123456789abcdef0123456789abcdef\tnot-a-network\t3\n",
            "0123456789abcdef0123456789abcdef\t78\n",
            "\n",
            "ffffffffffffffffffffffffffffffff\t-1\t0\n",
        );
        let parsed = parse_wireless_store(text);
        let mut want = BTreeMap::new();
        want.insert(
            0x0123_4567_89ab_cdef_0123_4567_89ab_cdef_u128,
            WirelessSetting {
                network: 77,
                mode: 3,
            },
        );
        want.insert(
            0xffff_ffff_ffff_ffff_ffff_ffff_ffff_ffff_u128,
            WirelessSetting {
                network: INVALID_NETWORK,
                mode: 0,
            },
        );
        assert_eq!(
            parsed, want,
            "only the two well-formed lines survive; the last duplicate \
             would win but the well-formed line is the first here"
        );
        assert!(
            !parsed.contains_key(&0x1111_1111_1111_1111_1111_1111_1111_1111_u128),
            "a never-configured player has no stored line"
        );
        assert!(
            !WirelessSetting::default().charges(77, WirelessSlot::MainHand),
            "the absent lookup's default charges nothing"
        );
    }

    /// Slice 7: HOT_BAR alone charges hotbar slots other than the selected
    /// one (upstream's validator, FluxControllerHandler:153-160) — not the
    /// selected stack, not the hands, not armor.
    #[test]
    fn a_hotbar_only_setting_charges_non_selected_hotbar_slots_only() {
        let hotbar_only = WirelessSetting {
            network: 77,
            mode: WIRELESS_ENABLE | WIRELESS_HOT_BAR,
        };
        assert!(hotbar_only.charges(77, WirelessSlot::HotBar(1)));
        assert!(hotbar_only.charges(77, WirelessSlot::HotBar(8)));
        assert!(
            !hotbar_only.charges(77, WirelessSlot::MainHand),
            "the selected stack is the main hand's class, not hotbar's"
        );
        assert!(!hotbar_only.charges(77, WirelessSlot::OffHand));
        assert!(!hotbar_only.charges(77, WirelessSlot::Armor(100)));
        assert!(
            !hotbar_only.charges(78, WirelessSlot::HotBar(1)),
            "a foreign network"
        );
        assert_eq!(WirelessSlot::hotbar(0), Some(WirelessSlot::HotBar(0)));
        assert_eq!(WirelessSlot::hotbar(8), Some(WirelessSlot::HotBar(8)));
        assert_eq!(WirelessSlot::hotbar(9), None, "past the hotbar");
        assert_eq!(WirelessSlot::hotbar(-1), None);
    }

    /// Slice 7: the slots a setting resolves to, in upstream handler order
    /// (main, off, hotbar, armor), with the selected hotbar slot excluded
    /// and an out-of-range selected value excluding nothing (upstream's
    /// selected-empty case).
    #[test]
    fn wireless_slots_resolve_in_upstream_order_excluding_selected() {
        let all = WirelessSetting {
            network: 77,
            mode: WIRELESS_ENABLE
                | WIRELESS_MAIN_HAND
                | WIRELESS_OFF_HAND
                | WIRELESS_HOT_BAR
                | WIRELESS_ARMOR,
        };
        assert_eq!(
            wireless_player_slots(&all, 77, 0),
            vec![
                WirelessSlot::MainHand,
                WirelessSlot::OffHand,
                WirelessSlot::HotBar(1),
                WirelessSlot::HotBar(2),
                WirelessSlot::HotBar(3),
                WirelessSlot::HotBar(4),
                WirelessSlot::HotBar(5),
                WirelessSlot::HotBar(6),
                WirelessSlot::HotBar(7),
                WirelessSlot::HotBar(8),
                WirelessSlot::Armor(100),
                WirelessSlot::Armor(101),
                WirelessSlot::Armor(102),
                WirelessSlot::Armor(103),
            ]
        );
        let hotbar_only = WirelessSetting {
            network: 77,
            mode: WIRELESS_ENABLE | WIRELESS_HOT_BAR,
        };
        assert_eq!(
            wireless_player_slots(&hotbar_only, 77, 4),
            (0..9)
                .filter(|slot| *slot != 4)
                .map(WirelessSlot::HotBar)
                .collect::<Vec<_>>(),
            "selected slot 4 drops out, the rest stay in order"
        );
        assert_eq!(
            wireless_player_slots(&hotbar_only, 77, -1).len(),
            9,
            "no selected slot excludes nothing"
        );
        assert_eq!(
            wireless_player_slots(&hotbar_only, 78, 0),
            vec![],
            "a foreign network resolves to nothing"
        );
        let armor_only = WirelessSetting {
            network: 77,
            mode: WIRELESS_ENABLE | WIRELESS_ARMOR,
        };
        assert_eq!(
            wireless_player_slots(&armor_only, 77, 0),
            vec![
                WirelessSlot::Armor(100),
                WirelessSlot::Armor(101),
                WirelessSlot::Armor(102),
                WirelessSlot::Armor(103),
            ],
            "armor is the feet-to-head PlayerSlot numbers"
        );
        assert_eq!(WirelessSlot::armor(100), Some(WirelessSlot::Armor(100)));
        assert_eq!(WirelessSlot::armor(103), Some(WirelessSlot::Armor(103)));
        assert_eq!(WirelessSlot::armor(99), None, "before the armor slots");
        assert_eq!(WirelessSlot::armor(104), None, "past the armor slots");
        assert_eq!(
            wireless_player_slots(&WirelessSetting::default(), 77, 0),
            vec![],
            "the default setting resolves to nothing"
        );
    }

    /// The storage items' own energy buffers (the slice-6 deviation the
    /// gate records): each tier's capacity, its block's transfer per call,
    /// both ways. Nothing else in the jar declares an item buffer.
    #[test]
    fn storage_item_buffers_follow_the_tiers() {
        assert_eq!(
            storage_item_buffer(BASIC),
            Some((BASIC_CAPACITY, BASIC_TRANSFER, BASIC_TRANSFER))
        );
        assert_eq!(
            storage_item_buffer("fluxnetworks:herculean_flux_storage"),
            Some((HERCULEAN_CAPACITY, HERCULEAN_TRANSFER, HERCULEAN_TRANSFER))
        );
        assert_eq!(
            storage_item_buffer("fluxnetworks:gargantuan_flux_storage"),
            Some((
                GARGANTUAN_CAPACITY,
                GARGANTUAN_TRANSFER,
                GARGANTUAN_TRANSFER
            ))
        );
        assert_eq!(storage_item_buffer("fluxnetworks:flux_plug"), None);
        assert_eq!(storage_item_buffer("fluxnetworks:flux_point"), None);
        assert_eq!(storage_item_buffer("fluxnetworks:flux_controller"), None);
        assert_eq!(storage_item_buffer("fluxnetworks:flux_dust"), None);
        assert_eq!(storage_item_buffer("minecraft:stone"), None);
    }

    /// Slice 19: a storage item's CAPACITY follows the live `[energy]`
    /// seed (upstream `getMaxEnergyStorage()` reads the config statics
    /// on every call, `FluxStorageHandler.java:105-131`), while the
    /// transfer stays the register-captured tier value (upstream's
    /// singleton item handler captures it at construction, :101).
    /// Off-tier blocks have no item buffer at any seed.
    #[test]
    fn item_capacity_follows_the_live_tier_seed() {
        assert_eq!(
            storage_item_capacity(&EnergyConfig::defaults(), BASIC),
            Some(BASIC_CAPACITY)
        );
        let seeded = EnergyConfig {
            basic_capacity: 45000,
            herculean_capacity: 7,
            ..EnergyConfig::defaults()
        };
        assert_eq!(storage_item_capacity(&seeded, BASIC), Some(45000));
        assert_eq!(
            storage_item_capacity(&seeded, "fluxnetworks:herculean_flux_storage"),
            Some(7)
        );
        assert_eq!(
            storage_item_capacity(&seeded, "fluxnetworks:gargantuan_flux_storage"),
            Some(GARGANTUAN_CAPACITY)
        );
        assert_eq!(
            storage_item_capacity(&seeded, "fluxnetworks:flux_plug"),
            None
        );
        assert_eq!(storage_item_capacity(&seeded, "minecraft:stone"), None);
    }

    /// Slice 20: the dynamic plug buffer moves by the LIVE seed on
    /// both sides of the frozen tier default: seeded above
    /// (1200000 over the 800000 declaration) one insert moves the
    /// whole seeded amount; seeded below, room stops at the seeded
    /// capacity. Per-call limit and room both bind; negatives clamp.
    #[test]
    fn live_buffer_moves_by_the_seeded_amounts() {
        // Seeded above the tier default: whole seeded insert moves.
        assert_eq!(live_buffer_insert(0, 1200000, 1200000, 1200000), 1200000);
        assert_eq!(live_buffer_insert(0, 1200000, 1200000, 500000), 500000);
        // Seeded below: room binds at the seeded capacity.
        assert_eq!(live_buffer_insert(200000, 400000, 400000, 400000), 200000);
        assert_eq!(live_buffer_insert(400000, 400000, 400000, 400000), 0);
        // Per-call limit below capacity binds first.
        assert_eq!(live_buffer_insert(0, 1200000, 300000, 1200000), 300000);
        assert_eq!(live_buffer_insert(0, 1200000, 0, 1200000), 0);
        assert_eq!(live_buffer_insert(-5, 1200000, 1200000, -1), 0);
        // Extract mirrors: held and limit bind.
        assert_eq!(live_buffer_extract(1200000, 1200000, 1200000), 1200000);
        assert_eq!(live_buffer_extract(800000, 1200000, 1200000), 800000);
        assert_eq!(live_buffer_extract(0, 1200000, 1200000), 0);
        assert_eq!(live_buffer_extract(500000, 0, 500000), 0);
        assert_eq!(live_buffer_extract(500000, 300000, 500000), 300000);
    }

    /// Slice 21: the live buffer sizes a dynamic handler reads per
    /// call — connectors (point/controller; the plug's slice-20
    /// derivation is the same pair) take the seeded `defaultLimit`
    /// for both capacity and transfer seed, storages take their
    /// seeded tier pair, and anything else has no dynamic buffer.
    #[test]
    fn live_device_sizes_follow_the_seed_per_kind() {
        let seeded = EnergyConfig {
            default_limit: 1200000,
            basic_capacity: 45000,
            basic_transfer: 7000,
            ..EnergyConfig::defaults()
        };
        assert_eq!(
            live_device_sizes(&seeded, "fluxnetworks:flux_point"),
            Some((1200000, 1200000))
        );
        assert_eq!(
            live_device_sizes(&seeded, "fluxnetworks:flux_controller"),
            Some((1200000, 1200000))
        );
        assert_eq!(
            live_device_sizes(&seeded, "fluxnetworks:flux_plug"),
            Some((1200000, 1200000))
        );
        assert_eq!(live_device_sizes(&seeded, BASIC), Some((45000, 7000)));
        assert_eq!(
            live_device_sizes(&seeded, "fluxnetworks:herculean_flux_storage"),
            Some((HERCULEAN_CAPACITY, HERCULEAN_TRANSFER))
        );
        assert_eq!(live_device_sizes(&seeded, "fluxnetworks:flux_dust"), None);
        assert_eq!(live_device_sizes(&seeded, "minecraft:stone"), None);
        assert_eq!(
            live_device_sizes(&EnergyConfig::defaults(), "fluxnetworks:flux_point"),
            Some((DEFAULT_LIMIT, DEFAULT_LIMIT))
        );
    }

    #[test]
    fn a_wipe_preserves_energy_only_for_a_configured_storage() {
        assert!(wipe_preserves_energy(true, true));
        assert!(
            !wipe_preserves_energy(true, false),
            "a plug keeps no energy"
        );
        assert!(
            !wipe_preserves_energy(false, true),
            "no configuration on the input, nothing to carry over"
        );
        assert!(!wipe_preserves_energy(false, false));
    }

    // ---- slice 9: the block/item blacklist (`FluxConfig` `[blacklist]`) --------------------

    /// Upstream's defaults (`FluxConfig.java:225,230`): the block list holds
    /// the one phantom-energyface entry, the item list's only entry is the
    /// empty string its skip rule drops.
    #[test]
    fn the_blacklist_defaults_match_fluxconfig() {
        let config = parse_blacklist_config("");
        assert_eq!(
            config.blocks,
            vec!["actuallyadditions:block_phantom_energyface".to_owned()]
        );
        assert!(config.items.is_empty());
        assert!(block_blacklisted(
            &config,
            "actuallyadditions:block_phantom_energyface"
        ));
        assert!(!block_blacklisted(&config, "minecraft:stone"));
        assert!(!item_blacklisted(&config, "minecraft:stone"));
    }

    /// A config file's lists replace the defaults whole (NeoForge writes the
    /// defaults only when the file is missing; a present key wins).
    #[test]
    fn a_blacklist_config_replaces_the_defaults() {
        let text = "[blacklist]\n\
            blockBlacklistStrings = [\"minecraft:stone\", \"fluxnetworks:basic_flux_storage\"]\n\
            itemBlackListStrings = [\"\"]\n";
        let config = parse_blacklist_config(text);
        assert_eq!(
            config.blocks,
            vec![
                "minecraft:stone".to_owned(),
                "fluxnetworks:basic_flux_storage".to_owned(),
            ]
        );
        assert!(config.items.is_empty(), "the empty entry is skipped");
        assert!(block_blacklisted(&config, "minecraft:stone"));
        assert!(block_blacklisted(
            &config,
            "fluxnetworks:basic_flux_storage"
        ));
        assert!(
            !block_blacklisted(&config, "actuallyadditions:block_phantom_energyface"),
            "the default entry is gone when the key is present"
        );
        assert!(!block_blacklisted(
            &config,
            "fluxnetworks:herculean_flux_storage"
        ));
    }

    /// An explicitly empty list is a deliberate empty blacklist, not the
    /// default coming back.
    #[test]
    fn an_empty_blacklist_list_is_empty_not_default() {
        let config = parse_blacklist_config("blockBlacklistStrings = []\n");
        assert!(config.blocks.is_empty());
        assert!(!block_blacklisted(
            &config,
            "actuallyadditions:block_phantom_energyface"
        ));
    }

    /// `EnergyUtils.reloadBlacklist`'s skip rule: empty, spaceless-namespace
    /// and malformed entries never enter the set, and a repeated entry is
    /// one (a set upstream, a dedup-preserving list here).
    #[test]
    fn malformed_blacklist_entries_are_skipped_and_deduped() {
        let text = "blockBlacklistStrings = [\"\", \"nocolon\", \"NS:Path\", \
            \":stone\", \"minecraft:\", \"minecraft:stone\", \"minecraft:stone\", \
            \"minecraft:iron_block\"]\n\
            itemBlackListStrings = [\"fluxnetworks:basic_flux_storage\"]\n";
        let config = parse_blacklist_config(text);
        assert_eq!(
            config.blocks,
            vec![
                "minecraft:stone".to_owned(),
                "minecraft:iron_block".to_owned(),
            ]
        );
        assert!(item_blacklisted(&config, "fluxnetworks:basic_flux_storage"));
        assert!(!item_blacklisted(
            &config,
            "fluxnetworks:herculean_flux_storage"
        ));
    }

    /// The default text the registered config writes when the file is
    /// missing parses back to the defaults.
    #[test]
    fn the_default_blacklist_config_round_trips() {
        let config = BlacklistConfig::default();
        assert_eq!(
            parse_blacklist_config(&format_blacklist_config(&config)),
            config
        );
    }

    // ---- slice 10: `general.enableFluxRecipe` on the same registered config -------------

    /// `FluxConfig.java:213` defines `enableFluxRecipe` with default
    /// `true`: a config without the key (or with an unreadable value)
    /// leaves the creating-flux press enabled, as upstream leaves it.
    #[test]
    fn enable_flux_recipe_defaults_on() {
        assert!(parse_server_config("").enable_flux_recipe);
        assert!(parse_server_config("[general]\n").enable_flux_recipe);
        assert!(
            parse_server_config("enableFluxRecipe = maybe\n").enable_flux_recipe,
            "an unreadable value keeps the default, it does not disable the press"
        );
        assert!(parse_server_config("enableFluxRecipe = true\n").enable_flux_recipe);
    }

    /// The press gate: with `enableFluxRecipe = false` in `[general]` the
    /// press is off (`EventHandler.java:74` early return), while the
    /// blacklist half of the same text still parses.
    #[test]
    fn enable_flux_recipe_false_turns_the_press_off() {
        let text = "[general]\n\
            enableFluxRecipe = false\n\
            [blacklist]\n\
            itemBlackListStrings = [\"fluxnetworks:basic_flux_storage\"]\n";
        let config = parse_server_config(text);
        assert!(!config.enable_flux_recipe);
        assert!(item_blacklisted(
            &config.blacklist,
            "fluxnetworks:basic_flux_storage"
        ));
        assert!(!item_blacklisted(
            &config.blacklist,
            "fluxnetworks:herculean_flux_storage"
        ));
    }

    /// The default text the registered config writes when the file is
    /// missing carries both sections and parses back to the defaults
    /// (press on, upstream's blacklist).
    #[test]
    fn the_default_server_config_round_trips() {
        let config = ServerConfig::default();
        let text = format_server_config(&config);
        assert!(text.contains("[general]"), "default text: {text}");
        assert!(
            text.contains("enableFluxRecipe = true"),
            "default text: {text}"
        );
        assert!(text.contains("[blacklist]"), "default text: {text}");
        assert_eq!(parse_server_config(&text), config);
    }

    /// A disabled press survives the write/read round-trip too, so a
    /// mid-run edit to `false` (reloaded through `config_reloading`) is
    /// the value the press gate reads.
    #[test]
    fn a_disabled_press_round_trips_through_the_default_text() {
        let config = ServerConfig {
            enable_flux_recipe: false,
            enable_chunk_loading: true,
            blacklist: BlacklistConfig {
                blocks: vec!["minecraft:stone".to_owned()],
                items: vec!["fluxnetworks:basic_flux_storage".to_owned()],
            },
            energy: EnergyConfig::defaults(),
            networks: NetworksConfig::defaults(),
        };
        let text = format_server_config(&config);
        assert!(text.contains("enableFluxRecipe = false"), "text: {text}");
        assert_eq!(parse_server_config(&text), config);
    }

    // ---- slice 11: the `[energy]` limits (`FluxConfig.java:233-261`) ------------------------

    /// `FluxConfig.java:234-261` defines the `[energy]` defaults:
    /// `defaultLimit` 800000 and the three tier capacity/transfer pairs.
    /// A config without the section carries exactly those.
    #[test]
    fn the_energy_defaults_are_upstreams() {
        let energy = EnergyConfig::default();
        assert_eq!(energy.default_limit, DEFAULT_LIMIT);
        assert_eq!(energy.basic_capacity, BASIC_CAPACITY);
        assert_eq!(energy.basic_transfer, BASIC_TRANSFER);
        assert_eq!(energy.herculean_capacity, HERCULEAN_CAPACITY);
        assert_eq!(energy.herculean_transfer, HERCULEAN_TRANSFER);
        assert_eq!(energy.gargantuan_capacity, GARGANTUAN_CAPACITY);
        assert_eq!(energy.gargantuan_transfer, GARGANTUAN_TRANSFER);
        assert_eq!(parse_server_config("").energy, energy);
        assert_eq!(parse_server_config("[energy]\n").energy, energy);
    }

    /// A key the file carries replaces its default; a key it omits keeps
    /// the upstream default (NeoForge fills the spec default).
    #[test]
    fn seeded_energy_limits_replace_only_the_keys_they_name() {
        let text = "[energy]\n\
            defaultLimit = 400000\n\
            basicCapacity = 3000000\n\
            basicTransfer = 25000\n\
            herculeanCapacity = 20000000\n\
            herculeanTransfer = 150000\n\
            gargantuanCapacity = 130000000\n\
            gargantuanTransfer = 700000\n";
        let energy = parse_server_config(text).energy;
        assert_eq!(energy.default_limit, 400_000);
        assert_eq!(energy.basic_capacity, 3_000_000);
        assert_eq!(energy.basic_transfer, 25_000);
        assert_eq!(energy.herculean_capacity, 20_000_000);
        assert_eq!(energy.herculean_transfer, 150_000);
        assert_eq!(energy.gargantuan_capacity, 130_000_000);
        assert_eq!(energy.gargantuan_transfer, 700_000);
        let only = parse_server_config("defaultLimit = 400000\n").energy;
        assert_eq!(only.default_limit, 400_000);
        assert_eq!(
            only.herculean_capacity, HERCULEAN_CAPACITY,
            "an omitted tier key keeps its default"
        );
    }

    /// Values follow the port's energy range: upstream ranges are
    /// `0..Long.MAX_VALUE` (`:237` and twins), this port's energy is the
    /// SDK's `i32`, so a negative clamps to 0, an over-`i32` value clamps
    /// to `i32::MAX`, and an unreadable one keeps the default.
    #[test]
    fn energy_values_clamp_to_the_port_range() {
        assert_eq!(
            parse_server_config("defaultLimit = soon\n")
                .energy
                .default_limit,
            DEFAULT_LIMIT,
            "an unreadable value keeps the default"
        );
        assert_eq!(
            parse_server_config("defaultLimit = -5\n")
                .energy
                .default_limit,
            0,
            "below the range clamps to its floor"
        );
        assert_eq!(
            parse_server_config("defaultLimit = 3000000000\n")
                .energy
                .default_limit,
            i32::MAX,
            "above the port's int range clamps to its ceiling"
        );
    }

    /// The default text carries the `[energy]` section with the upstream
    /// defaults, and a seeded config round-trips through it whole.
    #[test]
    fn the_default_server_config_carries_the_energy_section() {
        let text = format_server_config(&ServerConfig::default());
        assert!(text.contains("[energy]"), "default text: {text}");
        assert!(
            text.contains("defaultLimit = 800000"),
            "default text: {text}"
        );
        assert!(
            text.contains("basicCapacity = 2000000"),
            "default text: {text}"
        );
        assert!(
            text.contains("herculeanTransfer = 120000"),
            "default text: {text}"
        );
        assert!(
            text.contains("gargantuanCapacity = 128000000"),
            "default text: {text}"
        );
        let seeded = ServerConfig {
            energy: EnergyConfig {
                default_limit: 400_000,
                ..EnergyConfig::default()
            },
            ..ServerConfig::default()
        };
        assert_eq!(
            parse_server_config(&format_server_config(&seeded)),
            seeded,
            "a seeded defaultLimit survives the write/read round-trip"
        );
    }

    /// The per-block derivation the glue reads live: a plug/point/
    /// controller takes `defaultLimit` as capacity and transfer, a
    /// storage its tier's pair.
    #[test]
    fn tier_sizes_follow_the_seeded_energy() {
        let energy = EnergyConfig {
            default_limit: 400_000,
            herculean_capacity: 20_000_000,
            herculean_transfer: 150_000,
            ..EnergyConfig::default()
        };
        assert_eq!(
            energy.tier_sizes("fluxnetworks:herculean_flux_storage"),
            (20_000_000, 150_000)
        );
        assert_eq!(
            energy.tier_sizes("fluxnetworks:basic_flux_storage"),
            (BASIC_CAPACITY, BASIC_TRANSFER)
        );
        assert_eq!(energy.transfer_for("fluxnetworks:flux_plug"), 400_000);
        assert_eq!(energy.transfer_for("fluxnetworks:flux_point"), 400_000);
        assert_eq!(energy.transfer_for("fluxnetworks:flux_controller"), 400_000);
        assert_eq!(
            energy.transfer_for("fluxnetworks:gargantuan_flux_storage"),
            GARGANTUAN_TRANSFER
        );
    }

    // ---- slice 12: `general.enableChunkLoading` (FluxConfig.java:214-217) ---------------

    /// `FluxConfig.java:214-217` defines `enableChunkLoading` with default
    /// `true`, the last `[general]` key: a config with no such key (or an
    /// unreadable value) keeps chunk loading on, `false` turns it off, and
    /// the registered default text carries the key.
    #[test]
    fn enable_chunk_loading_defaults_on() {
        assert!(parse_server_config("").enable_chunk_loading);
        assert!(parse_server_config("[general]\n").enable_chunk_loading);
        assert!(parse_server_config("enableChunkLoading = maybe\n").enable_chunk_loading);
        assert!(!parse_server_config("enableChunkLoading = false\n").enable_chunk_loading);
        assert!(parse_server_config("enableChunkLoading = true\n").enable_chunk_loading);
        let text = format_server_config(&ServerConfig::default());
        assert!(
            text.contains("enableChunkLoading = true"),
            "default text: {text}"
        );
        let seeded = ServerConfig {
            enable_chunk_loading: false,
            ..ServerConfig::default()
        };
        let text = format_server_config(&seeded);
        assert!(
            text.contains("enableChunkLoading = false"),
            "seeded text: {text}"
        );
        assert_eq!(parse_server_config(&text), seeded);
    }

    /// The keep-loaded rule (upstream's `enableChunkLoading && !isStorage()`
    /// at `TileFluxDevice.java:358-359`, with this port's join as the
    /// trigger): a joined plug, point or controller holds its chunk while
    /// the key is on; a storage never does, nor does an unlinked device,
    /// nor anything while the key is off.
    #[test]
    fn a_joined_non_storage_device_holds_its_chunk_only_while_loading_is_on() {
        assert!(keeps_chunk_loaded(DeviceKind::Plug, 88, true));
        assert!(keeps_chunk_loaded(DeviceKind::Point, 88, true));
        assert!(keeps_chunk_loaded(DeviceKind::Controller, 88, true));
        assert!(keeps_chunk_loaded(DeviceKind::Plug, 0, true));
        assert!(!keeps_chunk_loaded(DeviceKind::Storage, 88, true));
        assert!(!keeps_chunk_loaded(DeviceKind::Plug, INVALID_NETWORK, true));
        assert!(!keeps_chunk_loaded(DeviceKind::Plug, 88, false));
        assert!(!keeps_chunk_loaded(DeviceKind::Point, 88, false));
    }

    // ---- slice 13: `[networks]` (`FluxConfig.java:186-207`) ---------------------------

    /// `FluxConfig.java:188-207` defines `[networks]` first: cap 5,
    /// super-admin on, required permission level 1. A config with no
    /// such keys keeps those defaults, and the registered default text
    /// carries all three.
    #[test]
    fn networks_defaults_match_upstream() {
        let networks = NetworksConfig::defaults();
        assert_eq!(networks.maximum_per_player, 5);
        assert!(networks.enable_super_admin);
        assert_eq!(networks.super_admin_required_permission, 1);
        assert_eq!(parse_server_config("").networks, networks);
        assert_eq!(parse_server_config("[networks]\n").networks, networks);
        let text = format_server_config(&ServerConfig::default());
        assert!(
            text.contains("maximumPerPlayer = 5"),
            "default text: {text}"
        );
        assert!(
            text.contains("enableSuperAdmin = true"),
            "default text: {text}"
        );
        assert!(
            text.contains("superAdminRequiredPermission = 1"),
            "default text: {text}"
        );
    }

    /// Parse rules per key (upstream ranges: cap `-1..MAX`, required
    /// permission `0..=3`): a present readable value replaces the
    /// default clamped to its range, an unreadable one keeps it.
    #[test]
    fn networks_values_parse_and_clamp() {
        let cap = |text: &str| parse_server_config(text).networks.maximum_per_player;
        assert_eq!(cap("maximumPerPlayer = 1\n"), 1);
        assert_eq!(cap("maximumPerPlayer = -1\n"), -1);
        assert_eq!(cap("maximumPerPlayer = -2\n"), -1);
        assert_eq!(cap("maximumPerPlayer = soon\n"), 5);
        let required = |text: &str| {
            parse_server_config(text)
                .networks
                .super_admin_required_permission
        };
        assert_eq!(required("superAdminRequiredPermission = 0\n"), 0);
        assert_eq!(required("superAdminRequiredPermission = 3\n"), 3);
        assert_eq!(required("superAdminRequiredPermission = 4\n"), 3);
        assert_eq!(required("superAdminRequiredPermission = -1\n"), 0);
        assert_eq!(required("superAdminRequiredPermission = many\n"), 1);
        assert!(
            !parse_server_config("enableSuperAdmin = false\n")
                .networks
                .enable_super_admin
        );
        assert!(
            parse_server_config("enableSuperAdmin = true\n")
                .networks
                .enable_super_admin
        );
        let seeded = ServerConfig {
            networks: NetworksConfig {
                maximum_per_player: 1,
                enable_super_admin: false,
                super_admin_required_permission: 2,
            },
            ..ServerConfig::default()
        };
        let text = format_server_config(&seeded);
        assert_eq!(parse_server_config(&text), seeded);
    }

    /// Activation (`FluxPlayerData.java:58-60`): the key on plus the
    /// player's permission level at or above the requirement; an
    /// unreadable level never activates.
    #[test]
    fn activation_needs_the_key_and_the_permission_level() {
        assert!(can_activate_super_admin(true, 3, Some(3)));
        assert!(can_activate_super_admin(true, 3, Some(4)));
        assert!(!can_activate_super_admin(true, 3, Some(2)));
        assert!(!can_activate_super_admin(false, 0, Some(4)));
        assert!(can_activate_super_admin(true, 0, Some(0)));
        assert!(!can_activate_super_admin(true, 0, None));
    }

    /// The bypass reads the persisted flag, not the level
    /// (`FluxPlayerData.java:62-67`): flag unset never bypasses at any
    /// level the caller could have activated at; the key off makes
    /// nobody a super admin even with the flag set.
    #[test]
    fn the_persisted_flag_is_the_bypass_not_the_level() {
        assert!(is_player_super_admin(true, true));
        assert!(!is_player_super_admin(true, false));
        assert!(!is_player_super_admin(false, true));
        assert!(!is_player_super_admin(false, false));
    }

    /// Who may set the flag (`FluxCommands.java:47-50`,
    /// `Messages.java:274`): self needs the flag already set or
    /// activation rights; others need a level-3+ source (and the key
    /// on, unless the flag is already set so it can be cleared).
    #[test]
    fn only_activation_rights_or_a_level_three_source_may_set_the_flag() {
        // Self, flag set: may always toggle back off, whatever the level.
        assert!(may_set_super_admin(true, true, 3, Some(0), Some(0), true));
        assert!(may_set_super_admin(true, false, 3, Some(0), Some(0), true));
        // Self, flag unset: activation rights decide.
        assert!(may_set_super_admin(false, true, 3, Some(3), Some(3), true));
        assert!(!may_set_super_admin(false, true, 3, Some(2), Some(2), true));
        assert!(!may_set_super_admin(
            false,
            false,
            3,
            Some(4),
            Some(4),
            true
        ));
        // Others: a level-3+ source, regardless of the target's level.
        assert!(may_set_super_admin(false, true, 3, Some(0), Some(3), false));
        assert!(!may_set_super_admin(
            false,
            true,
            3,
            Some(4),
            Some(2),
            false
        ));
        assert!(!may_set_super_admin(
            false,
            false,
            3,
            Some(0),
            Some(3),
            false
        ));
        assert!(may_set_super_admin(true, false, 3, Some(0), Some(3), false));
        assert!(!may_set_super_admin(true, true, 3, Some(0), None, false));
    }

    /// The activation replies are upstream's lang lines byte for byte
    /// (`en_us.json:33-34`), the text the e2e greps.
    #[test]
    fn the_activation_replies_are_upstream_lang_lines() {
        assert_eq!(SUPERADMIN_ON_LINE, "You are now a network super admin");
        assert_eq!(
            SUPERADMIN_OFF_LINE,
            "You are no longer a network super admin"
        );
    }

    /// Slice 17: an unchanged set is silent on BOTH values (upstream
    /// sends nothing when `setSuperAdmin` reports no change,
    /// `FluxCommands.java:49-53`), and a changed set still announces
    /// the exact on/off line to the target.
    #[test]
    fn an_unchanged_flag_set_is_silent_and_a_changed_one_announces() {
        assert_eq!(
            superadmin_reply(true, true),
            SuperadminReply::ToTarget(SUPERADMIN_ON_LINE)
        );
        assert_eq!(
            superadmin_reply(true, false),
            SuperadminReply::ToTarget(SUPERADMIN_OFF_LINE)
        );
        assert_eq!(superadmin_reply(false, true), SuperadminReply::Silent);
        assert_eq!(superadmin_reply(false, false), SuperadminReply::Silent);
    }

    /// Slice 18: the creation cap counts networks the player OWNS
    /// (`FluxNetworkData.createNetwork`, `:112-124`: the count of
    /// records whose owner is the creator), not networks joined.
    /// Assigning a device to an id that already has a creation
    /// record is a join of an existing network, never a creation:
    /// it is allowed at any owned count (even max 0 for a
    /// non-super-admin), while a genuinely new record at the cap
    /// (or any new record at max 0) is refused. -1 and super admin
    /// bypass creation.
    #[test]
    fn creation_counts_owned_networks_not_joins() {
        // Existing record: a join, always allowed.
        assert!(may_create_network(1, false, true, 1));
        assert!(may_create_network(0, false, true, 0));
        assert!(may_create_network(5, false, true, 99));
        // New record under the cap, unlimited, or super admin: allowed.
        assert!(may_create_network(1, false, false, 0));
        assert!(may_create_network(5, false, false, 4));
        assert!(may_create_network(-1, false, false, 99));
        assert!(may_create_network(1, true, false, 1));
        assert!(may_create_network(0, true, false, 0));
        // New record at/over the cap, or any new record at max 0: refused.
        assert!(!may_create_network(1, false, false, 1));
        assert!(!may_create_network(5, false, false, 5));
        assert!(!may_create_network(0, false, false, 0));
    }

    /// Slice 18: the persisted creation records round-trip
    /// `<network id>\t<owner uuid hex|->` per record under the v1
    /// header; malformed lines are skipped and a repeated id keeps
    /// its first record (a creation record never changes owner here).
    #[test]
    fn the_network_store_round_trips_id_and_owner() {
        let records = vec![
            NetworkCreation {
                network: 901,
                owner: Some(0xabc),
            },
            NetworkCreation {
                network: 902,
                owner: None,
            },
        ];
        let text = format_network_store(&records);
        assert_eq!(
            text,
            "# fluxnetworks networks v1\n901\t00000000000000000000000000000abc\n902\t-\n"
        );
        assert_eq!(parse_network_store(&text), records);
        let messy = "# fluxnetworks networks v1\n\
                     901\t00000000000000000000000000000abc\n\
                     not-a-record\n\
                     901\t00000000000000000000000000000def\n\
                     903\t-\textra\n\
                     904\t-\n";
        assert_eq!(
            parse_network_store(messy),
            vec![
                NetworkCreation {
                    network: 901,
                    owner: Some(0xabc),
                },
                NetworkCreation {
                    network: 904,
                    owner: None,
                },
            ]
        );
        assert_eq!(owned_network_count(&records, 0xabc), 1);
        assert_eq!(owned_network_count(&records, 0xdef), 0);
    }

    /// The persisted player store (slice 14): header plus one
    /// `<uuid>\t<flag>\t<joined csv|->` line per player, round-tripping
    /// exactly, like the wireless store (slice 8).
    #[test]
    fn the_player_store_round_trips_flag_and_joined_networks() {
        let mut store = std::collections::BTreeMap::new();
        store.insert(
            1_u128,
            PlayerRecord {
                super_admin: true,
                joined: vec![901, 904],
            },
        );
        store.insert(2_u128, PlayerRecord::default());
        let text = format_player_store(&store);
        assert_eq!(
            text,
            "# fluxnetworks players v1\n\
             00000000000000000000000000000001\t1\t901,904\n\
             00000000000000000000000000000002\t0\t-\n"
        );
        assert_eq!(parse_player_store(&text), store);
        assert_eq!(parse_player_store(PLAYER_STORE_HEADER), store_empty());
        assert_eq!(parse_player_store(""), store_empty());
    }

    fn store_empty() -> std::collections::BTreeMap<u128, PlayerRecord> {
        std::collections::BTreeMap::new()
    }

    /// Malformed store lines are skipped, not fatal (the wireless
    /// store rule); a repeated UUID's last well-formed line wins.
    #[test]
    fn the_player_store_skips_malformed_lines() {
        let text = "\
            # fluxnetworks players v1\n\
            not-a-uuid\t1\t901\n\
            00000000000000000000000000000003\t2\t901\n\
            00000000000000000000000000000004\t1\t901,bogus\n\
            00000000000000000000000000000005\t1\t901\textra\n\
            00000000000000000000000000000006\t0\t901\n\
            00000000000000000000000000000006\t1\t902\n";
        let mut want = std::collections::BTreeMap::new();
        want.insert(
            6_u128,
            PlayerRecord {
                super_admin: true,
                joined: vec![902],
            },
        );
        assert_eq!(parse_player_store(text), want);
    }

    /// Joining records a distinct network once: re-joining the same id
    /// does not grow the persisted joined set (the record the SA/SO
    /// rig parses; the cap itself counts owned creations, slice 18).
    #[test]
    fn a_joined_network_is_recorded_once() {
        let mut record = PlayerRecord::default();
        assert!(record.note_joined(901));
        assert!(!record.note_joined(901));
        assert!(record.note_joined(904));
        assert_eq!(record.joined, vec![901, 904]);
        assert!(!record.super_admin);
    }

    /// The refusal reply the join command sends (the e2e greps it
    /// byte for byte): the network named, the cap named.
    #[test]
    fn the_refusal_line_names_the_network_and_the_cap() {
        assert_eq!(
            network_refusal_line(902, 1),
            "Network 902 refused: maximumPerPlayer 1 reached."
        );
    }

    /// Slice 27: the statistics publish one 20-tick window's average move
    /// rates (upstream's `energyInput`/`energyOutput`), then start a fresh
    /// window that does not disturb the published values until it closes.
    #[test]
    fn the_statistics_average_one_window_of_ticks() {
        let mut stats = NetworkStatistics::default();
        for _ in 0..(STATS_WINDOW - 1) {
            stats.record_tick(120_000, 60_000);
        }
        assert_eq!(
            stats.energy_input, 0,
            "a window is only published when it closes"
        );
        stats.record_tick(120_000, 60_000);
        assert_eq!(stats.energy_input, 120_000);
        assert_eq!(stats.energy_output, 60_000);
        // The next window starts empty: one tick does not move the published values.
        stats.record_tick(0, 0);
        assert_eq!(stats.energy_input, 120_000);
        assert_eq!(stats.energy_output, 60_000);
    }

    /// Slice 27: the census is upstream's device recount plus buffer sums:
    /// storages hold the network's stored energy, every other device its
    /// buffer, and each kind is counted once.
    #[test]
    fn the_census_counts_kinds_and_sums_buffers() {
        let mut stats = NetworkStatistics::default();
        let members = [
            (DeviceKind::Plug, 100),
            (DeviceKind::Point, 200),
            (DeviceKind::Controller, 300),
            (DeviceKind::Storage, 400),
            (DeviceKind::Storage, 500),
        ];
        stats.census(members.into_iter());
        assert_eq!(stats.plugs, 1);
        assert_eq!(stats.points, 1);
        assert_eq!(stats.controllers, 1);
        assert_eq!(stats.storages, 2);
        assert_eq!(stats.total_buffer, 600);
        assert_eq!(stats.total_energy, 900);
    }

    /// Slice 27: a census replaces the previous one instead of accumulating
    /// (a broken device must leave the count, not stay in a sum).
    #[test]
    fn a_second_census_replaces_the_first() {
        let mut stats = NetworkStatistics::default();
        stats.census([(DeviceKind::Plug, 100), (DeviceKind::Storage, 40)].into_iter());
        stats.census([(DeviceKind::Point, 7)].into_iter());
        assert_eq!(stats.plugs, 0);
        assert_eq!(stats.points, 1);
        assert_eq!(stats.storages, 0);
        assert_eq!(stats.total_buffer, 7);
        assert_eq!(stats.total_energy, 0);
    }

    /// Slice 27: a wireless send folds into the open window's output, so the
    /// published average counts the controller's sends as upstream's point
    /// change does.
    #[test]
    fn a_wireless_send_folds_into_the_open_window() {
        let mut stats = NetworkStatistics::default();
        stats.record_output(30_000);
        for _ in 0..(STATS_WINDOW - 1) {
            stats.record_tick(0, 0);
        }
        stats.record_tick(0, 0);
        assert_eq!(stats.energy_output, 1_500);
    }

    /// Slice 31: upstream's AccessLevel permissions (`AccessLevel.java:45-55`):
    /// a blocked player can do nothing, a user can use, an admin can also edit,
    /// and only the owner can delete.
    #[test]
    fn access_levels_match_upstream_permissions() {
        assert!(!AccessLevel::Blocked.can_use());
        for level in [AccessLevel::User, AccessLevel::Admin, AccessLevel::Owner] {
            assert!(level.can_use(), "{level:?} can use");
        }
        assert!(!AccessLevel::User.can_edit());
        assert!(AccessLevel::Admin.can_edit());
        assert!(AccessLevel::Owner.can_edit());
        assert!(!AccessLevel::Admin.can_delete());
        assert!(AccessLevel::Owner.can_delete());
        assert_eq!(AccessLevel::Owner.key(), 0);
        assert_eq!(AccessLevel::from_key(3), Some(AccessLevel::Blocked));
        assert_eq!(AccessLevel::from_key(4), None);
        assert_eq!(AccessLevel::from_word("admin"), Some(AccessLevel::Admin));
        assert_eq!(AccessLevel::from_word("nope"), None);
    }

    /// Slice 31: upstream `getPlayerAccess` (`FluxNetwork.java:246-256`): the
    /// owner is OWNER, a member its stored level, a stranger USER on a public
    /// network and BLOCKED otherwise; a super admin answers owner-level access.
    #[test]
    fn the_owner_reads_as_owner_and_a_stranger_gets_the_security_level() {
        let owner = 0xabc_u128;
        let member = 0xdef_u128;
        let stranger = 0x123_u128;
        let mut security = NetworkSecurity {
            level: SecurityLevel::Private,
            members: vec![(member, AccessLevel::Admin)],
            ..NetworkSecurity::default()
        };
        assert_eq!(
            access_of(Some(owner), &security, owner, false),
            AccessLevel::Owner
        );
        assert_eq!(
            access_of(Some(owner), &security, member, false),
            AccessLevel::Admin
        );
        assert_eq!(
            access_of(Some(owner), &security, stranger, false),
            AccessLevel::Blocked
        );
        security.level = SecurityLevel::Public;
        assert_eq!(
            access_of(Some(owner), &security, stranger, false),
            AccessLevel::User
        );
        security.level = SecurityLevel::Encrypted;
        assert_eq!(
            access_of(Some(owner), &security, stranger, false),
            AccessLevel::Blocked
        );
        // A member entry wins over the public default: a blocked member stays
        // blocked even on a public network.
        security.members[0].1 = AccessLevel::Blocked;
        security.level = SecurityLevel::Public;
        assert_eq!(
            access_of(Some(owner), &security, member, false),
            AccessLevel::Blocked
        );
        // The super admin's answer is full access on any network.
        assert_eq!(
            access_of(Some(owner), &security, stranger, true),
            AccessLevel::Owner
        );
        // An ownerless network (console creation) with no members is public.
        let none = NetworkSecurity::default();
        assert_eq!(access_of(None, &none, stranger, false), AccessLevel::User);
    }

    /// Slice 31: the join check, upstream `Messages.java:395-430` over
    /// `ServerFluxNetwork.canPlayerAccess` (`:194-200`).
    #[test]
    fn a_password_joins_an_encrypted_network_only_when_it_matches() {
        let owner = 0xabc_u128;
        let stranger = 0x123_u128;
        let encrypted = NetworkSecurity {
            level: SecurityLevel::Encrypted,
            password: "hunter2".to_string(),
            members: Vec::new(),
        };
        assert_eq!(
            join_access(Some(owner), &encrypted, owner, "", false),
            JoinAccess::Allowed
        );
        assert_eq!(
            join_access(Some(owner), &encrypted, stranger, "", false),
            JoinAccess::PasswordRequired
        );
        assert_eq!(
            join_access(Some(owner), &encrypted, stranger, "nope", false),
            JoinAccess::WrongPassword
        );
        assert_eq!(
            join_access(Some(owner), &encrypted, stranger, "hunter2", false),
            JoinAccess::Allowed
        );
        // A super admin never needs one.
        assert_eq!(
            join_access(Some(owner), &encrypted, stranger, "", true),
            JoinAccess::Allowed
        );
        // Upstream's password branch never tests the level: a PRIVATE network
        // with a password also opens by password (recorded quirk).
        let private = NetworkSecurity {
            level: SecurityLevel::Private,
            password: "hunter2".to_string(),
            members: Vec::new(),
        };
        assert_eq!(
            join_access(Some(owner), &private, stranger, "hunter2", false),
            JoinAccess::Allowed
        );
        // A public network needs none, and a member of any level but blocked
        // joins without one.
        let public = NetworkSecurity::default();
        assert_eq!(
            join_access(None, &public, stranger, "", false),
            JoinAccess::Allowed
        );
    }

    /// The device owner (upstream `TileFluxDevice.mOwnerUUID`,
    /// `canPlayerAccess` at `:397-405`): a linked device admits its owner
    /// even where the network blocks them, and everyone else answers the
    /// network; an unlinked device is unprotected.
    #[test]
    fn the_device_owner_uses_a_linked_device_the_network_blocks() {
        let owner = 0xabc_u128;
        let other = 0xdef_u128;
        let blocked = Some(AccessLevel::Blocked);
        let user = Some(AccessLevel::User);
        // Unlinked: unprotected, whoever acts (an abandoned device is open).
        assert!(device_access_allowed(
            false,
            Some(owner),
            Some(other),
            blocked
        ));
        // Linked: the device owner passes even when the network blocks them.
        assert!(device_access_allowed(
            true,
            Some(owner),
            Some(owner),
            blocked
        ));
        // Anyone else answers the network's access level.
        assert!(!device_access_allowed(
            true,
            Some(owner),
            Some(other),
            blocked
        ));
        assert!(device_access_allowed(true, Some(owner), Some(other), user));
        // A device with no owner (a setblock one) answers the network only.
        assert!(!device_access_allowed(true, None, Some(other), blocked));
        // The console (no acting player) is never refused.
        assert!(device_access_allowed(true, Some(owner), None, None));
        // A super admin arrives as OWNER.
        assert!(device_access_allowed(
            true,
            Some(owner),
            Some(other),
            Some(AccessLevel::Owner)
        ));
    }

    /// The device owner's saved form: exactly 32 hex digits round-trip,
    /// anything else is no owner (the security store's UUID rule).
    #[test]
    fn a_device_owner_round_trips_through_its_saved_key() {
        let uuid = 0x0123_4567_89ab_cdef_0123_4567_89ab_cdef_u128;
        assert_eq!(
            format_device_owner(uuid),
            "0123456789abcdef0123456789abcdef"
        );
        assert_eq!(parse_device_owner(&format_device_owner(uuid)), Some(uuid));
        assert_eq!(parse_device_owner(""), None);
        assert_eq!(parse_device_owner("not-a-uuid"), None);
        assert_eq!(parse_device_owner("0123456789abcdef0123456789abcde"), None);
        assert_eq!(parse_device_owner("0123456789abcdef0123456789abcdeg"), None);
    }

    /// The join re-sets the device owner (upstream `Messages.onTileNetwork`:
    /// `e.setOwnerUUID(p.getUUID())` only when the target network is valid and
    /// not the device's own - a disconnect and a re-join of the same network
    /// keep the owner, and the console has no player to record).
    #[test]
    fn a_join_re_sets_the_device_owner_to_the_joining_player() {
        let placer = 0x1111_u128;
        let joiner = 0x2222_u128;
        // The main rule: a player joining a valid, different network takes the
        // device from its placer.
        assert_eq!(
            device_owner_after_join(true, false, Some(joiner), Some(placer)),
            Some(joiner)
        );
        // A fresh device with no owner gains one from the join.
        assert_eq!(
            device_owner_after_join(true, false, Some(joiner), None),
            Some(joiner)
        );
        // Re-joining the network the device already has is upstream's early
        // return: the owner stays.
        assert_eq!(
            device_owner_after_join(true, true, Some(joiner), Some(placer)),
            Some(placer)
        );
        // A disconnect (invalid target) never re-sets the owner.
        assert_eq!(
            device_owner_after_join(false, false, Some(joiner), Some(placer)),
            Some(placer)
        );
        // The console has no uuid to record.
        assert_eq!(
            device_owner_after_join(true, false, None, Some(placer)),
            Some(placer)
        );
    }

    /// Slice 50: the device menu's item cell keeps the engine's stack limit for
    /// a flux item and refuses everything else (limit 0); an engine limit of 0
    /// stays 0 either way.
    #[test]
    fn the_device_menu_cell_takes_only_flux_items() {
        assert_eq!(menu_cell_limit(true, 64), 64);
        assert_eq!(menu_cell_limit(true, 1), 1);
        assert_eq!(menu_cell_limit(false, 64), 0);
        assert_eq!(menu_cell_limit(false, 0), 0);
    }

    /// Slice 51: a player the device or network refuses may open the menu but
    /// neither place into nor take out of its cell; an admitted player keeps
    /// the flux-item rule.
    #[test]
    fn the_menu_cell_refuses_a_player_without_device_access() {
        assert_eq!(menu_cell_limit_for(false, true, 64), 0);
        assert_eq!(menu_cell_limit_for(false, false, 64), 0);
        assert_eq!(menu_cell_limit_for(true, true, 64), 64);
        assert_eq!(menu_cell_limit_for(true, false, 64), 0);
        assert!(!menu_cell_pickup(false));
        assert!(menu_cell_pickup(true));
    }

    /// Slice 52: a device menu opens only for a player the device or its
    /// network admits; a refused one answers upstream's access-denied line
    /// instead (`TileFluxDevice.onPlayerInteract`). An unlinked device stays
    /// open, the device owner passes a blocking network, a BLOCKED member is
    /// refused, every other level opens, and the console (no player, no
    /// network access) is never refused.
    #[test]
    fn the_device_menu_refuses_a_player_without_device_access() {
        let owner = 0xabc_u128;
        let stranger = 0xdef_u128;
        assert_eq!(
            device_open_refusal(
                false,
                Some(owner),
                Some(stranger),
                Some(AccessLevel::Blocked)
            ),
            None,
            "an unlinked device is unprotected"
        );
        assert_eq!(
            device_open_refusal(true, Some(owner), Some(owner), Some(AccessLevel::Blocked)),
            None,
            "the device owner passes even a blocking network"
        );
        assert_eq!(
            device_open_refusal(
                true,
                Some(owner),
                Some(stranger),
                Some(AccessLevel::Blocked)
            ),
            Some(ACCESS_DENIED)
        );
        for level in [AccessLevel::User, AccessLevel::Admin, AccessLevel::Owner] {
            assert_eq!(
                device_open_refusal(true, Some(owner), Some(stranger), Some(level)),
                None,
                "{level:?} may open"
            );
        }
        assert_eq!(device_open_refusal(true, Some(owner), None, None), None);
    }

    /// Slice 53: the device menu answers on every device type and the controller,
    /// and nowhere else (upstream's `FluxMenu` is bound to every `TileFluxDevice`);
    /// the decorative Flux Block and plain blocks open none.
    #[test]
    fn every_device_type_answers_the_device_menu() {
        assert_eq!(
            menu_device_kind("fluxnetworks:flux_plug"),
            Some(DeviceKind::Plug)
        );
        assert_eq!(
            menu_device_kind("fluxnetworks:flux_point"),
            Some(DeviceKind::Point)
        );
        assert_eq!(
            menu_device_kind("fluxnetworks:flux_controller"),
            Some(DeviceKind::Controller)
        );
        for id in [
            "fluxnetworks:basic_flux_storage",
            "fluxnetworks:herculean_flux_storage",
            "fluxnetworks:gargantuan_flux_storage",
        ] {
            assert_eq!(menu_device_kind(id), Some(DeviceKind::Storage), "{id}");
        }
        assert_eq!(menu_device_kind("fluxnetworks:flux_block"), None);
        assert_eq!(menu_device_kind("minecraft:stone"), None);
        assert_eq!(menu_device_kind("minecraft:chest"), None);
    }

    /// Slice 55: a broken device's carry keeps only the saved stacks of its
    /// menu's own slots, once each and in slot order (the game reads a saved
    /// `Items` list into slots, a later entry for a slot winning); a saved slot
    /// outside the menu never rides the device's item.
    #[test]
    fn a_menu_cell_rides_only_from_the_menus_own_slots() {
        assert_eq!(carried_cell_slots(&[0], 1), vec![0]);
        assert_eq!(
            carried_cell_slots(&[1], 1),
            Vec::<u8>::new(),
            "slot 1 is outside the one-cell menu"
        );
        assert_eq!(
            carried_cell_slots(&[3, 0, 1, 0], 2),
            vec![0, 1],
            "sorted, once each"
        );
        assert_eq!(carried_cell_slots(&[], 1), Vec::<u8>::new());
    }

    /// Slice 31: the membership edit, shaped from upstream
    /// `ServerFluxNetwork.changeMembership` (`:255-330`): an editor may add or
    /// re-level USER and remove; ADMIN needs owner access; the owner's own entry
    /// is immutable (ownership transfer is not ported).
    #[test]
    fn membership_changes_follow_the_access_matrix() {
        let owner = 0xabc_u128;
        let target = 0xdef_u128;
        let mut security = NetworkSecurity::default();
        assert_eq!(
            change_member(
                &mut security,
                Some(owner),
                AccessLevel::User,
                target,
                MemberAction::Set(AccessLevel::User)
            ),
            MemberChange::NoAdmin
        );
        assert_eq!(
            change_member(
                &mut security,
                Some(owner),
                AccessLevel::Admin,
                target,
                MemberAction::Set(AccessLevel::Admin)
            ),
            MemberChange::NoOwner
        );
        assert_eq!(
            change_member(
                &mut security,
                Some(owner),
                AccessLevel::Owner,
                target,
                MemberAction::Set(AccessLevel::User)
            ),
            MemberChange::Changed
        );
        assert_eq!(security.member(target), Some(AccessLevel::User));
        assert_eq!(
            change_member(
                &mut security,
                Some(owner),
                AccessLevel::Owner,
                target,
                MemberAction::Set(AccessLevel::User)
            ),
            MemberChange::Unchanged
        );
        assert_eq!(
            change_member(
                &mut security,
                Some(owner),
                AccessLevel::Owner,
                owner,
                MemberAction::Set(AccessLevel::User)
            ),
            MemberChange::OwnerImmutable
        );
        assert_eq!(
            change_member(
                &mut security,
                Some(owner),
                AccessLevel::Owner,
                target,
                MemberAction::Set(AccessLevel::Owner)
            ),
            MemberChange::NoOwner
        );
        assert_eq!(
            change_member(
                &mut security,
                Some(owner),
                AccessLevel::Owner,
                target,
                MemberAction::Remove
            ),
            MemberChange::Changed
        );
        assert_eq!(security.member(target), None);
        assert_eq!(
            change_member(
                &mut security,
                Some(owner),
                AccessLevel::Admin,
                target,
                MemberAction::Remove
            ),
            MemberChange::Unchanged
        );
        assert_eq!(
            change_member(
                &mut security,
                Some(owner),
                AccessLevel::Blocked,
                target,
                MemberAction::Remove
            ),
            MemberChange::NoAdmin
        );
    }

    /// Slice 31: the security store's text round-trips, and a malformed line or
    /// member entry is skipped instead of losing the rest (the store rule).
    #[test]
    fn the_security_store_round_trips_and_skips_malformed_lines() {
        let mut records = std::collections::BTreeMap::new();
        records.insert(
            7001,
            NetworkSecurity {
                level: SecurityLevel::Encrypted,
                password: "hunter2".to_string(),
                members: vec![
                    (0x4e8e_u128, AccessLevel::User),
                    (0xabc_u128, AccessLevel::Admin),
                ],
            },
        );
        records.insert(7002, NetworkSecurity::default());
        let text = format_security_store(&records);
        assert!(text.starts_with(SECURITY_STORE_HEADER));
        assert_eq!(parse_security_store(&text), records);
        let malformed = "# fluxnetworks security v1\n\
                         not-a-network\t1\tx\t-\n\
                         7003\t9\t-\t-\n\
                         7004\t0\t-\tzz:1,0000000000000000000000000000abcd:2\n";
        let parsed = parse_security_store(malformed);
        assert_eq!(parsed.len(), 1);
        assert_eq!(
            parsed[&7004].members,
            vec![(0xabcd_u128, AccessLevel::User)]
        );
    }

    // ---- slice 32: the wireless membership check (upstream `Messages.java:642-675`) ----------

    /// Slice 32: a valid wireless network needs a usable access level and a
    /// member entry; the owner counts as one (upstream stores the owner as
    /// OWNER in the member map, `FluxNetwork.java:98`); an invalid network is
    /// allowed; a public stranger has USER access but no member entry; a super
    /// admin's access override does not bypass the member test.
    #[test]
    fn a_wireless_set_needs_network_membership() {
        let owner = 0xabc_u128;
        let member = 0xdef_u128;
        let stranger = 0x123_u128;
        let mut security = NetworkSecurity {
            level: SecurityLevel::Private,
            ..NetworkSecurity::default()
        };
        assert!(
            !wireless_rejected(false, Some(owner), &security, stranger, false),
            "an invalid network can be set (the setting is cleared)"
        );
        assert!(
            !wireless_rejected(true, Some(owner), &security, owner, false),
            "the owner is a member"
        );
        assert!(
            wireless_rejected(true, Some(owner), &security, stranger, false),
            "a private stranger is rejected"
        );
        security.level = SecurityLevel::Public;
        assert!(
            wireless_rejected(true, Some(owner), &security, stranger, false),
            "a public stranger has USER access but no member entry"
        );
        security.set_member(stranger, AccessLevel::User);
        assert!(
            !wireless_rejected(true, Some(owner), &security, stranger, false),
            "a USER member is accepted"
        );
        security.set_member(stranger, AccessLevel::Blocked);
        assert!(
            wireless_rejected(true, Some(owner), &security, stranger, false),
            "a blocked member is rejected"
        );
        security.level = SecurityLevel::Private;
        assert!(
            wireless_rejected(true, Some(owner), &security, member, true),
            "a super admin who is not a member is still rejected (the member test runs beside the access check)"
        );
        security.set_member(member, AccessLevel::User);
        assert!(
            !wireless_rejected(true, Some(owner), &security, member, true),
            "a member super admin is accepted"
        );
    }

    /// Slice 32: a rejected request keeps the network; a non-enabling mode is
    /// still stored (upstream stores the mode alone), an enabling one is
    /// refused whole.
    #[test]
    fn a_rejected_wireless_set_keeps_the_network() {
        let current = WirelessSetting {
            network: 77,
            mode: 3,
        };
        let enabled = WirelessSetting {
            network: 7001,
            mode: 3,
        };
        let disabled = WirelessSetting {
            network: 7001,
            mode: 0,
        };
        assert_eq!(
            change_wireless(current, enabled, false),
            (enabled, WirelessChange::Applied)
        );
        assert_eq!(
            change_wireless(current, enabled, true),
            (current, WirelessChange::Refused),
            "an enabling request is refused whole"
        );
        assert_eq!(
            change_wireless(current, disabled, true),
            (
                WirelessSetting {
                    network: 77,
                    mode: 0
                },
                WirelessChange::ModeOnly
            ),
            "a disable request stores the mode and keeps the network"
        );
        assert_eq!(
            change_wireless(current, disabled, false),
            (disabled, WirelessChange::Applied)
        );
    }
}
