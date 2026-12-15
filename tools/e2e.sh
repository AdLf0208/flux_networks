#!/usr/bin/env bash
# In-game check for Flux Networks (SDK package 0.2.2): one energy network, the
# "creating flux" mechanic that makes flux dust, and every carried shaped recipe
# in a real crafting table.
#
#   GAME=<launcher-built horizon-client>  required: the game with this package compiled in
#   CONTROL_GAME=<a game without it>      optional: proves the arena needs the package (both ids
#                                         unknown there); skipped with a NOTE when unset
#   CTL=<horizon-ctl>                     optional: defaults to the pin-matched shared control
#   SELFTEST=1                            flips an assertion, so the run must FAIL
#
# The leg launches `--offscreen` (not `--headless`): `click-slot`, which the
# crafting phase needs, requires a renderer.
#
#   GAME=<launcher-built horizon-client>  required: the game with this package compiled in
#   CONTROL_GAME=<a game without it>      optional: proves the arena needs the package (both ids
#                                         unknown there); skipped with a NOTE when unset
#   CTL=<horizon-ctl>                     optional: defaults to the pin-matched shared control
#   SELFTEST=1                            flips the "no network id" assertion, so the run must FAIL
#
# The arena is a stone floor at y=100 in the Overworld, so every block read and
# command is in the player's own dimension (the pin's `ctl tp` is reliable
# there).
#
# The network under test (upstream's model, one network id per device):
#
#   (0,100,0) herculean_flux_storage network 10  the source, filled by command
#   (1,100,0) flux_plug             network 1    pulls from the source beside it
#   (3,100,0) flux_point            network 1    two blocks away: not adjacent
#   (4,100,0) herculean_flux_storage network 20  the receiver beside the point
#
# The storages are the herculean tier (16,000,000 FE, 120,000 FE/t) so the
# measurement interval cannot empty the source or fill the receiver.
#
# What it proves:
#  - control "no network id": with every device unlinked the source keeps its
#    1,000,000 FE, the plug and the receiver stay empty;
#  - joined, the plug drains the source at the storage's 120,000 FE/t, the
#    network carries it to the point two blocks away, and the point fills the
#    receiver: neither side moves faster than 120,000 FE/t and the whole
#    network's FE is conserved (source + plug + point + receiver = 16,000,000);
#  - control "disconnected point": with the point moved to another network the
#    receiver stops filling and the source stops draining;
#  - a full receiver (16,000,000 FE, its capacity) refuses more, and because
#    nothing asks for energy the source stops draining too;
#  - the readout reports each device's declared limit and network.
#
set -euo pipefail
export LC_ALL=C

# Self-locating: the same script runs on the campaign box and on the second
# build machine (`tools/e2e-remote.sh`), whose prepared resources live under
# `<root>/resources/26.3`.
PORT=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$PORT/../.." && pwd)
SHARED=$(cd "$PORT/../_shared" 2>/dev/null && pwd || echo "$PORT/../_shared") # absent in the author repo (hosted runs set CTL)
CTL=${CTL:-$SHARED/bin/horizon-7ec3f5b/horizon-ctl}   # pin-matched shared ctl (slice 16 recut)
GAME=${GAME:-}
CONTROL_GAME=${CONTROL_GAME:-}
RES=${RES:-${HORIZON_RES:-$ROOT/resources/26.3}}
[ -d "$RES/assets" ] || RES=/home/adlf/Desktop/horizon/.local/horizon-client/26.3
SOCK=${SOCK:-${E2E_TMP:-/tmp/opencode}/fluxnetworks-e2e.sock}
SELFTEST=${SELFTEST:-0}
KEEP=${KEEP:-0}
WORLD=FluxNetworksE2E
CONTROL_WORLD=FluxNetworksControl

[ -x "$CTL" ] || { echo "missing horizon-ctl: $CTL" >&2; exit 1; }
if [ -z "$GAME" ]; then
    echo "GAME is not set: point it at a game the launcher built with this package" >&2
    echo "  horizon-launcher native-build ports/fluxnetworks --instance <instance> --trust-native-code" >&2
    exit 1
fi
[ -x "$GAME" ] || { echo "missing horizon-client: $GAME" >&2; exit 1; }
[ -d "$RES/assets" ] || { echo "missing prepared resources: $RES" >&2; exit 1; }

SCRATCH=$(mktemp -d "${E2E_TMP:-/tmp/opencode}/fluxnetworks-home.XXXXXX")
export HORIZON_HOME=$SCRATCH/game
export HORIZON_LAUNCHER_HOME=$SCRATCH/launcher
export XDG_DATA_HOME=$SCRATCH/data
export XDG_CONFIG_HOME=$SCRATCH/config
export HORIZON_NO_AUDIO=1
mkdir -p "$(dirname "$SOCK")" "$XDG_CONFIG_HOME"
rm -f "$SOCK"
# Slice 9/10: the registered SERVER config, seeded before the first launch
# (config_loading reads it; the file is the config root, crashutilities'
# route at this pin). Slice 10 adds [general] enableFluxRecipe = true —
# the creating-flux and wireless legs below run enabled; the FR/IB phases
# at the end rewrite this same file mid-run (config_reloading) to prove
# both gates. minecraft:stone is the brief's named entry and
# fluxnetworks:basic_flux_storage is the fail-capable energy neighbour:
# stone itself offers no FE here, so a plug beside stone alone would gain
# 0 with no gate at all. Earlier phases keep flowing because every outside
# block they drain or fill is a herculean storage (unlisted), and no basic
# storage block is ever a plug/point neighbour before the BL phases. The
# item list keeps upstream's default ([""] = none), so wireless legs are
# unaffected.
cat > "$XDG_CONFIG_HOME/fluxnetworks-server.toml" <<'CFG'
[networks]
maximumPerPlayer = -1
enableSuperAdmin = true
superAdminRequiredPermission = 1
[general]
enableFluxRecipe = true
enableChunkLoading = true
[blacklist]
blockBlacklistStrings = ["minecraft:stone", "fluxnetworks:basic_flux_storage"]
itemBlackListStrings = [""]
CFG
echo "  seeded blacklist config: $(cat "$XDG_CONFIG_HOME/fluxnetworks-server.toml" | tr '\n' ' ')"

ctrl() { "$CTL" --socket "$SOCK" "$@"; }
say() { ctrl chat "/$1" >/dev/null; }
fail() { ctrl logs --lines 120 >&2 || true; echo "FAIL: $*" >&2; exit 1; }

cleanup() {
    rc=$?
    ctrl quit >/dev/null 2>&1 || true
    sleep 1
    if [ "$KEEP" = 1 ]; then
        echo "kept scratch: $SCRATCH" >&2
    else
        rm -rf "$SCRATCH" 2>/dev/null || true
    fi
    echo "EXIT:$rc"
}
trap cleanup EXIT

launch() { # launch [WORLD] [GAME]
    local world=${1:-$WORLD} game=${2:-$GAME}
    rm -f "$SOCK"
    cd "$SCRATCH"
    # No --dev-mod: the package's code, assets and data are compiled into the game by the
    # launcher, and a native .hmod cannot load on an unmodded one.
    "$CTL" --socket "$SOCK" launch --game "$game" --world "$world" --seed 20261105 \
        --creative --offscreen --wait --resources "$RES" >/dev/null
    ctrl wait-ready 120
    ctrl wait 40
}

# Optional control: the same scenario on a game the launcher built **without** this package. Both
# the block and the item must be unknown there, so the arena and every assertion below would fail
# without the package: the run is not vacuous. Skipped (with a NOTE) when CONTROL_GAME is unset.
control_leg() {
    if [ -z "$CONTROL_GAME" ] || [ ! -x "$CONTROL_GAME" ]; then
        echo "NOTE: CONTROL_GAME is unset or not executable; the non-vacuous control leg is skipped"
        return
    fi
    echo "== control: a game built without this package must not know the ids =="
    launch "$CONTROL_WORLD" "$CONTROL_GAME"
    arena
    ctrl command "item replace entity @s hotbar.0 with fluxnetworks:flux_plug 1" >/dev/null || true
    ctrl wait 4 >/dev/null
    ctrl inventory | jq -e '[.hotbar[], .main[] | select(.item == "fluxnetworks:flux_plug")] | length == 0' >/dev/null \
        || fail "the control game has the flux_plug item, so the package is not what provided it"
    ctrl command "item replace entity @s hotbar.1 with fluxnetworks:herculean_flux_storage 1" >/dev/null || true
    ctrl wait 4 >/dev/null
    ctrl inventory | jq -e '[.hotbar[], .main[] | select(.item == "fluxnetworks:herculean_flux_storage")] | length == 0' >/dev/null \
        || fail "the control game has the herculean_flux_storage item, so the package is not what provided it"
    ctrl command "setblock 0 100 0 fluxnetworks:herculean_flux_storage" >/dev/null || true
    ctrl wait 4 >/dev/null
    local name
    name=$(ctrl block 0 100 0 | jq -r '.name // .block // empty')
    [ "$name" = "minecraft:air" ] || fail "the control game holds $name, so the block id was known"
    echo "  without the package: no flux_plug item, the block stayed $name"
    ctrl quit >/dev/null 2>&1 || true
}

arena() {
    ctrl tp 0.5 101 3.5 >/dev/null
    ctrl wait 20
    ctrl command "fill -8 99 -8 24 99 24 minecraft:stone" >/dev/null
    ctrl command "fill -8 100 -8 24 110 24 minecraft:air" >/dev/null
    ctrl command "kill @e[type=!player]" >/dev/null
    ctrl tp 0.5 100 3.5 >/dev/null
    ctrl wait 20
    local y feet floor
    y=$(ctrl state | jq -r '.player.position[1] // 0')
    feet=$(ctrl block 0 100 3 | jq -r '.name // .block // empty')
    floor=$(ctrl block 0 99 3 | jq -r '.name // .block // empty')
    echo "  arena: y=$y floor(0,99,3)=$floor feet(0,100,3)=$feet"
    awk -v y="$y" 'BEGIN { exit !(y >= 99.9) }' || fail "the player is not on the arena floor (y=$y)"
    [ "$feet" = "minecraft:air" ] || fail "the arena volume is not clear ($feet at 0,100,3)"
    [ "$floor" = "minecraft:stone" ] || fail "the arena floor is missing ($floor at 0,99,3)"
}

place() { # place X Y Z ID
    ctrl command "setblock $1 $2 $3 $4" >/dev/null
    ctrl wait 4
    local got
    got=$(ctrl block "$1" "$2" "$3" | jq -r '.name // .block // empty')
    echo "  block($1,$2,$3) = $got"
    [ "$got" = "$4" ] || fail "expected $4 at $1,$2,$3, got '$got'"
}

# info X Y Z: this device's status line, after a fresh reply arrives (the t=
# field makes each reply unique).
info() { # info X Y Z
    local out line before
    before=$(ctrl messages 20 | jq -r '.chat[]' | grep -E " at $1,$2,$3:" | head -1)
    say "fluxnetworks info $1 $2 $3"
    for _ in $(seq 1 25); do
        ctrl wait 4 >/dev/null
        out=$(ctrl messages 20)
        line=$(jq -r '.chat[]' <<<"$out" | grep -E " at $1,$2,$3:|No Flux Networks device" | head -1)
        if [ -n "$line" ] && [ "$line" != "$before" ]; then
            echo "$line"
            return
        fi
    done
    echo "NO-INFO $(jq -c '{chat,action_bar}' <<<"$out")"
}
# set_energy X Y Z AMOUNT: the harness control `/fluxnetworks energy`, retried
# until the device reads the value back (chat commands are asynchronous).
set_energy() { # X Y Z AMOUNT
    local want=$4 line
    say "fluxnetworks energy $want $1 $2 $3"
    for _ in $(seq 1 10); do
        line=$(info "$1" "$2" "$3")
        if [ "$(energy_of "$line")" = "$want" ]; then
            echo "  set($1,$2,$3) = $line"
            return
        fi
        say "fluxnetworks energy $want $1 $2 $3"
    done
    fail "could not set $1,$2,$3 to $want FE: $line"
}
# load_energy X Y Z AMOUNT: sets a buffer while the network is flowing, so the
# reply ("Energy set to N FE.") is the evidence, not a later reading of a value
# the network drains as fast as it is written.
load_energy() { # X Y Z AMOUNT
    local want=$4 out
    say "fluxnetworks energy $want $1 $2 $3"
    for _ in $(seq 1 10); do
        ctrl wait 4 >/dev/null
        out=$(ctrl messages 20)
        if jq -r '.chat[]' <<<"$out" | grep -qx "Energy set to $want FE."; then
            echo "  load($1,$2,$3) = $want FE"
            return
        fi
        say "fluxnetworks energy $want $1 $2 $3"
    done
    fail "could not load $1,$2,$3 with $want FE"
}

# join_network X Y Z ID: `/fluxnetworks network`, retried until it reads back.
join_network() { # X Y Z ID
    local want=$4 line
    say "fluxnetworks network $want $1 $2 $3"
    for _ in $(seq 1 10); do
        line=$(info "$1" "$2" "$3")
        if [ "$(network_of "$line")" = "$want" ]; then
            echo "  network($1,$2,$3) = $line"
            return
        fi
        say "fluxnetworks network $want $1 $2 $3"
    done
    fail "could not put $1,$2,$3 on network $want: $line"
}
expect_info() { # expect_info X Y Z SUBSTRING
    local line
    line=$(info "$1" "$2" "$3")
    echo "  info($1,$2,$3): $line"
    case "$line" in
        *"$4"*) ;;
        *) fail "expected /fluxnetworks info to say '$4', got '$line'" ;;
    esac
}

# The energy in an info line: the number before "/<capacity> FE".
energy_of() { sed -nE 's/.* at [-0-9]+,[-0-9]+,[-0-9]+: ([0-9]+)\/[0-9]+ FE.*/\1/p' <<<"$1"; }
# ... the world game time after "t=".
time_of() { sed -nE 's/.* t=([0-9]+)\).*/\1/p' <<<"$1"; }
# ... the network the device reads, "none" when unlinked.
network_of() { sed -nE 's/.*network ([A-Za-z0-9]+),.*/\1/p' <<<"$1"; }
# ... the transfer limit the device reads, after "limit".
limit_of() { sed -nE 's/.*limit ([0-9]+) FE\/t.*/\1/p' <<<"$1"; }
# ... the buffer capacity the device reads, after the "/".
capacity_of() { sed -nE 's/.*: [0-9]+\/([0-9]+) FE.*/\1/p' <<<"$1"; }

echo "== launch (Overworld arena at y=100, package compiled into the game) =="
control_leg
launch
arena

# ---- slice 13: the `[networks]` cap ---------------------------------------------------------
# Upstream caps networks per player at creation
# (`FluxNetworkData.java:112-124`); this port has no network records,
# so the cap rides the join command and counts the distinct networks
# the acting player has joined devices to this session. These phases
# therefore run before every other join in the script and restore
# `maximumPerPlayer = -1` at the end, so later legs join unlimited.
# The super-admin bypass reads the persisted flag here (slice 14):
# with `enableSuperAdmin = false` nobody bypasses (the refusal leg);
# with it on at required level 1 but no activation yet, this player
# still does not bypass (NS3) — activation is the SA phases below,
# right after NS4.
rewrite_networks_config() { # CAP ENABLE REQUIRED: whole-file rewrite + reload wait
    cat > "$XDG_CONFIG_HOME/fluxnetworks-server.toml" <<CFG
[networks]
maximumPerPlayer = $1
enableSuperAdmin = $2
superAdminRequiredPermission = $3
[general]
enableFluxRecipe = true
enableChunkLoading = true
[blacklist]
blockBlacklistStrings = ["minecraft:stone", "fluxnetworks:basic_flux_storage"]
itemBlackListStrings = [""]
CFG
    echo "  rewrote [networks] config (maximumPerPlayer=$1 enableSuperAdmin=$2 superAdminRequiredPermission=$3): $(cat "$XDG_CONFIG_HOME/fluxnetworks-server.toml" | tr '\n' ' ')"
    sleep 3
    ctrl wait 60 >/dev/null
}
refused_text() { # ID CAP: waits for the exact refusal reply in chat
    local want="Network $1 refused: maximumPerPlayer $2 reached." out
    for _ in $(seq 1 10); do
        out=$(ctrl messages 20)
        if jq -r '.chat[]' <<<"$out" | grep -qx "$want"; then
            echo "  refusal: $want"
            return
        fi
        ctrl wait 4 >/dev/null
    done
    fail "never saw the refusal '$want': $out"
}

echo "== NS1: maximumPerPlayer=1 reloaded mid-run (super admin off) — the first join reads 901 exact =="
place 23 100 18 fluxnetworks:flux_plug
place 21 100 18 fluxnetworks:flux_plug
rewrite_networks_config 1 false 1
join_network 23 100 18 901
ns_a901=$(info 23 100 18)
echo "  plug A after the first join: $ns_a901"
[ "$(network_of "$ns_a901")" = "901" ] || fail "the first join under maximumPerPlayer=1 did not read network 901: $ns_a901"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST (NS1): expecting the first join to have been refused (this must fail)"
    [ "$(network_of "$ns_a901")" != "901" ] || fail "SELFTEST inverted-networkscap-first: the first join read network 901 under maximumPerPlayer=1, as it should"
fi

echo "== NS2: a second distinct network (902) is refused — exact reply, device still reads 901 =="
say "fluxnetworks network 902 23 100 18"
refused_text 902 1
ns_a_still=$(info 23 100 18)
echo "  plug A after the refusal: $ns_a_still"
[ "$(network_of "$ns_a_still")" = "901" ] || fail "the refused 902 join moved plug A: $ns_a_still"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the refused join to have read network 902 (this must fail)"
    [ "$(network_of "$ns_a_still")" != "902" ] || fail "SELFTEST inverted-networkscap: the refused join still read network 901, as it should"
fi
echo "NETWORKS-CAP: with maximumPerPlayer=1 reloaded mid-run (enableSuperAdmin=false), the first join read network 901 exact (parsed) and the second distinct join was refused with the exact reply 'Network 902 refused: maximumPerPlayer 1 reached.' while plug A still read network 901 parsed"

echo "== NS3: enableSuperAdmin=true, required 1, but the flag is not set — 903 is still refused (slice 14: the level alone no longer bypasses) =="
rewrite_networks_config 1 true 1
say "fluxnetworks network 903 21 100 18"
refused_text 903 1
ns_b=$(info 21 100 18)
echo "  plug B after the refusal: $ns_b"
[ "$(network_of "$ns_b")" = "none" ] || fail "the unactivated 903 join moved plug B: $ns_b"
echo "NETWORKS-SUPERADMIN-OFF: with enableSuperAdmin=true reloaded (maximumPerPlayer=1, superAdminRequiredPermission=1) and no activation, the join to network 903 was refused with the exact reply while plug B still read network none parsed — the bypass is the persisted flag, not the level (slice 13's live derivation replaced)"

echo "== NS4: maximumPerPlayer=-1 reloaded mid-run — 902 now joins =="
rewrite_networks_config -1 true 1
join_network 23 100 18 902
ns_a902=$(info 23 100 18)
echo "  plug A after the unlimited join: $ns_a902"
[ "$(network_of "$ns_a902")" = "902" ] || fail "the -1 restore did not let plug A join network 902: $ns_a902"
echo "NETWORKS-UNLIMITED: restoring maximumPerPlayer=-1 mid-run let plug A join network 902, reading 902 exact (parsed)"

# ---- slice 14: super-admin activation + persistence ------------------------------------------
# Upstream's bypass is a persisted per-player flag
# (`FluxPlayerData.java:19,62-67`), set by activation when
# `canActivateSuperAdmin` passes (`:58-60`) or by a level-3+ source for
# others (`FluxCommands.java:48`). The flag and the joined set ride the
# slice-8 world-save store (`players.tsv`), so both survive a relaunch.
superadmin_text() { # LINE: waits for the exact reply in chat
    local want=$1 out
    for _ in $(seq 1 10); do
        out=$(ctrl messages 20)
        if jq -r '.chat[]' <<<"$out" | grep -qx "$want"; then
            echo "  superadmin reply: $want"
            return
        fi
        ctrl wait 4 >/dev/null
    done
    fail "never saw the superadmin reply '$want': $out"
}
sa_store_path() { echo "$SCRATCH/saves/$WORLD/horizon-mod-data/fluxnetworks/players.tsv"; }
sa_check_store() { # EXPECTED_FLAG JOINED_ID: the one record line holds exactly this
    local want_flag=$1 want_joined=$2 file
    file=$(sa_store_path)
    [ -s "$file" ] || fail "no player store file at $file: $(find "$SCRATCH/saves" -name players.tsv 2>/dev/null)"
    echo "  player store file $file:"
    cat "$file"
    [ "$(head -1 "$file")" = "# fluxnetworks players v1" ] \
        || fail "the player store header is '$(head -1 "$file")'"
    [ "$(awk '!/^#/ {n++} END {print n+0}' "$file")" = 1 ] \
        || fail "the player store does not hold exactly one record: $(cat "$file")"
    local sa_flag sa_joined
    sa_flag=$(awk -F'\t' '!/^#/ {print $2}' "$file")
    sa_joined=$(awk -F'\t' '!/^#/ {print $3}' "$file")
    echo "  store record: super_admin=$sa_flag joined=$sa_joined"
    [ "$sa_flag" = "$want_flag" ] || fail "the store flag is $sa_flag, expected $want_flag"
    case ",$sa_joined," in
        *",$want_joined,"*) ;;
        *) fail "the store joined set '$sa_joined' does not contain $want_joined" ;;
    esac
}

echo "== SA1: superAdminRequiredPermission=3 + maximumPerPlayer=1 reloaded mid-run — refused before activation, device still reads 902 =="
rewrite_networks_config 1 true 3
say "fluxnetworks network 904 23 100 18"
refused_text 904 1
sa_a=$(info 23 100 18)
echo "  plug A after the refusal: $sa_a"
[ "$(network_of "$sa_a")" = "902" ] || fail "the pre-activation 904 join moved plug A: $sa_a"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the refused join to have read network 904 (this must fail)"
    [ "$(network_of "$sa_a")" != "904" ] || fail "SELFTEST inverted-superadmin-refused: the refused join still read network 902, as it should"
fi
echo "SUPERADMIN-REFUSED: with superAdminRequiredPermission=3 and maximumPerPlayer=1 reloaded mid-run (enableSuperAdmin=true, flag unset), the join to network 904 was refused with the exact reply 'Network 904 refused: maximumPerPlayer 1 reached.' while plug A still read network 902 parsed"

echo "== SA2: activation — the exact upstream reply =="
say "fluxnetworks superadmin on"
superadmin_text "You are now a network super admin"
echo "SUPERADMIN-ACTIVATED: the activation command answered exactly 'You are now a network super admin' (parsed chat line)"

echo "== SA3: a further join bypasses the cap, and the store holds flag+joined =="
join_network 23 100 18 904
sa_a904=$(info 23 100 18)
echo "  plug A after the bypass join: $sa_a904"
[ "$(network_of "$sa_a904")" = "904" ] || fail "the activated bypass join did not read network 904: $sa_a904"
sa_check_store 1 904
echo "SUPERADMIN-BYPASS: after activation the join to network 904 read 904 exact (parsed) despite maximumPerPlayer=1, and the persisted player store holds super_admin=1 with 904 in the joined set (file parsed)"

echo "== SA4: relaunch the same world, NO superadmin command — the flag and the joined set survive =="
ctrl quit >/dev/null 2>&1 || true
sleep 2
echo "  relaunched world $WORLD; issuing no superadmin command from here"
launch
ctrl tp 22.5 100 19.5 >/dev/null
ctrl wait 10 >/dev/null
ctrl messages 20 | jq -e '[.chat[] | select(test("network super admin"))] | length == 0' >/dev/null \
    || fail "a superadmin reply is already in chat after relaunch: $(ctrl messages 20 | jq -c .chat)"
sa_check_store 1 904
join_network 23 100 18 905
sa_a905=$(info 23 100 18)
echo "  plug A after the relaunched bypass join: $sa_a905"
[ "$(network_of "$sa_a905")" = "905" ] || fail "the post-relaunch bypass join did not read network 905: $sa_a905"
sa_check_store 1 905
echo "SUPERADMIN-RELAUNCHED: after relaunching the same world with no superadmin command re-issued, the join to network 905 read 905 exact (parsed) despite maximumPerPlayer=1 (the persisted flag still bypasses), and the store still holds super_admin=1 with 904 and 905 joined (file parsed)"

echo "== SA5: deactivation restores the refusal (the persisted joined count still binds) =="
say "fluxnetworks superadmin off"
superadmin_text "You are no longer a network super admin"
say "fluxnetworks network 906 23 100 18"
refused_text 906 1
sa_a906=$(info 23 100 18)
echo "  plug A after the post-deactivation refusal: $sa_a906"
[ "$(network_of "$sa_a906")" = "905" ] || fail "the post-deactivation 906 join moved plug A: $sa_a906"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the refused join to have read network 906 (this must fail)"
    [ "$(network_of "$sa_a906")" != "906" ] || fail "SELFTEST inverted-superadmin-deactivated: the refused join still read network 905, as it should"
fi
sa_check_store 0 905
echo "SUPERADMIN-DEACTIVATED: deactivation answered exactly 'You are no longer a network super admin' (parsed), the join to network 906 was refused with the exact reply while plug A still read network 905 parsed (the persisted joined count binds again), and the store holds super_admin=0 with 905 joined (file parsed)"

# ---- slice 15: the set-others superadmin branch, driven by a LAN guest -------------
# Slice 14 gated and implemented set-others (level-3 registration, exact
# online-name lookup, console source as level 4) but only drove the self
# branch. Gate probe first (evidence/fluxnetworks/setothers/gate.md +
# probe2.log): the host opens LAN with guest commands on, so a headless
# guest client joins at level 2 (`lan open 0 commands`); the guest's op-2
# join proves level >= 2, its set-others attempt is refused by the
# dispatcher (level 3), the host player (level 3+) sets the named guest
# on, and the console source reaches the handler as level 4. The config
# is still the SA1 shape (cap 1, key on, required 3); plugs A/B above
# (23/21,100,18) are reused because no later leg reads them.
GSOCK="${E2E_TMP:-/tmp/opencode}/fluxnetworks-e2e-guest.sock"
gctl() { "$CTL" --socket "$GSOCK" "$@"; }
gsay() { gctl chat "/$1" >/dev/null; }
guest_text() { # LINE: the exact reply in the guest's own chat
    local want=$1 out
    for _ in $(seq 1 12); do
        out=$(gctl messages 20)
        if jq -r '.chat[]' <<<"$out" | grep -qx "$want"; then
            echo "  guest reply: $want"
            return
        fi
        gctl wait 4 >/dev/null
    done
    fail "never saw the guest reply '$want': $out"
}
so_field() { # UUID FIELD(2|3): that player's store field, parsed by uuid
    awk -F'\t' -v u="$1" -v f="$2" '$1==u {print $f}' "$(sa_store_path)"
}
host_line_count() { # LINE: exact occurrences in the host's recent chat (slice 16)
    ctrl messages 50 | jq -r '.chat[]' | awk -v w="$1" '$0==w {n++} END {print n+0}'
}
guest_line_count() { # LINE: exact occurrences in the guest's recent chat (slice 17)
    gctl messages 50 | jq -r '.chat[]' | awk -v w="$1" '$0==w {n++} END {print n+0}'
}

echo "== SO1: LAN guest joins at level 2 and takes its first network (907) =="
so_lan_out=$(ctrl lan open 0 commands)
SO_LAN_PORT=$(jq -r '.port // empty' <<<"$so_lan_out")
echo "  lan open: $so_lan_out"
[ -n "$SO_LAN_PORT" ] || fail "the host did not open its world to LAN: $so_lan_out"
SO_HOST_NAME=$(ctrl lan status | jq -r '.host // empty')
echo "  host player (parsed lan status .host): $SO_HOST_NAME"
[ -n "$SO_HOST_NAME" ] && [ "$SO_HOST_NAME" != "Guest" ] \
    || fail "no host player name to target from the guest: '$SO_HOST_NAME'"
rm -f "$GSOCK"
HORIZON_HOME=$SCRATCH/guest "$CTL" --socket "$GSOCK" launch \
    --game "$GAME" --headless --resources "$RES" --no-pause >/dev/null
sleep 3
gctl connect "127.0.0.1:$SO_LAN_PORT" Guest >/dev/null
so_joined=false
for _ in $(seq 1 30); do
    if [ "$(gctl status 2>/dev/null | jq -r '.server.joined // false')" = true ] \
        && [ "$(gctl status 2>/dev/null | jq -r '.server.loaded // false')" = true ]; then
        so_joined=true
        break
    fi
    sleep 2
done
[ "$so_joined" = true ] || fail "the LAN guest never joined the host world"
gctl command "/list" >/dev/null
gctl wait 8 >/dev/null
so_list=$(gctl messages 12 | jq -r '.chat[]' | grep -m1 'players online' || true)
echo "  guest /list: $so_list"
case "$so_list" in
    *"Guest"*) ;;
    *) fail "the guest /list does not name Guest, so its command path is not proved: $so_list" ;;
esac
gsay "fluxnetworks network 907 23 100 18"
guest_text "Network id set to 907."
so_a=$(info 23 100 18)
echo "  plug A after the guest's first join: $so_a"
[ "$(network_of "$so_a")" = "907" ] || fail "the guest's first join did not put plug A on network 907: $so_a"
so_guest_uuid=$(awk -F'\t' '$3 ~ /(^|,)907(,|$)/ {print $1}' "$(sa_store_path)")
echo "  guest uuid (parsed store line joined=907): $so_guest_uuid"
[ -n "$so_guest_uuid" ] || fail "no store line holds the guest's 907 join: $(cat "$(sa_store_path)")"
[ "$(so_field "$so_guest_uuid" 2)" = 0 ] \
    || fail "the guest's fresh store line is not super_admin=0: $(cat "$(sa_store_path)")"
echo "SETOTHERS-GUEST-JOINED: the LAN guest joined at level 2 (its op-2 first join answered 'Network id set to 907.' in its own chat), plug A read network 907 parsed via the host, and the store holds the guest uuid line with super_admin=0 (file parsed)"

echo "== SO2: the unactivated guest's second distinct join (908) is refused exact =="
gsay "fluxnetworks network 908 21 100 18"
guest_text "Network 908 refused: maximumPerPlayer 1 reached."
so_b=$(info 21 100 18)
echo "  plug B after the unactivated refusal: $so_b"
[ "$(network_of "$so_b")" = none ] || fail "the unactivated guest's 908 join moved plug B: $so_b"
echo "SETOTHERS-UNACTIVATED-REFUSED: the guest's second join under maximumPerPlayer=1 was refused with the exact reply in its own chat while plug B still read network none parsed"

echo "== SO3: the sub-level-3 guest cannot set others (dispatcher refusal, store unchanged) =="
so_sha_before=$(sha256sum "$(sa_store_path)" | cut -d' ' -f1)
gsay "fluxnetworks superadmin $SO_HOST_NAME on"
so_refused=false
for _ in $(seq 1 12); do
    if gctl messages 20 | jq -r '.chat[]' | grep -q "Incorrect argument for command"; then
        so_refused=true
        break
    fi
    gctl wait 4 >/dev/null
done
[ "$so_refused" = true ] \
    || fail "the level-2 guest's set-others attempt was not refused by the dispatcher: $(gctl messages 12 | jq -c .chat)"
so_sha_after=$(sha256sum "$(sa_store_path)" | cut -d' ' -f1)
echo "  store sha256 before=$so_sha_before after=$so_sha_after"
[ "$so_sha_before" = "$so_sha_after" ] \
    || fail "the sub-level-3 attempt changed the player store: $(cat "$(sa_store_path)")"
[ "$(so_field "$so_guest_uuid" 2)" = 0 ] \
    || fail "the sub-level-3 attempt set the guest's flag: $(cat "$(sa_store_path)")"
echo "SETOTHERS-SUBLEVEL-REFUSED: the level-2 guest's set-others attempt on the host was refused by the dispatcher ('Incorrect argument for command' in its chat, the level-3 usage unreachable), the player store sha256 was byte-identical before and after, and the guest's flag still parsed 0"

echo "== SO4: the level-3+ host sets the named online guest on =="
# Slice 16: upstream sends the on/off line to the TARGET (FluxCommands.java:52-53),
# so the guest's own chat carries it and the source (host) window does not gain it.
so_host_on_before=$(host_line_count "You are now a network super admin")
echo "  host chat on-line count before: $so_host_on_before"
say "fluxnetworks superadmin Guest on"
guest_text "You are now a network super admin"
so_host_on_after=$(host_line_count "You are now a network super admin")
echo "  host chat on-line count after: $so_host_on_after"
[ "$so_host_on_after" = "$so_host_on_before" ] \
    || fail "the host (source) window gained the on line ($so_host_on_before -> $so_host_on_after); upstream sends it to the target only"
[ "$(so_field "$so_guest_uuid" 2)" = 1 ] \
    || fail "the store does not hold super_admin=1 for the guest uuid $so_guest_uuid: $(cat "$(sa_store_path)")"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the guest's store flag not to read 1 (this must fail)"
    [ "$(so_field "$so_guest_uuid" 2)" != 1 ] || fail "SELFTEST inverted-setothers-store: the guest store line read super_admin=1, as it should"
    fail "SELFTEST inverted-setothers-guest-window: the guest window read the on line, as it should"
fi
echo "SETOTHERS-SET: the host's set-others landed the exact on line in the GUEST's own chat (parsed guest messages), the host/source window gained no on line (count $so_host_on_before unchanged, parsed), and the store holds super_admin=1 on the guest uuid's line (file parsed by uuid)"

echo "== SI1: re-setting the already-on guest is silent in every window (slice 17) =="
# Upstream sends nothing when setSuperAdmin reports no change (FluxCommands.java:49-53):
# no line to the target guest, none to the host source, none to a console source,
# and the persisted store bytes do not move.
si_on="You are now a network super admin"
si_off="You are no longer a network super admin"
si_aon="You are already a network super admin"
si_aoff="You are not a network super admin"
si_g_on_b=$(guest_line_count "$si_on"); si_h_on_b=$(host_line_count "$si_on")
si_g_off_b=$(guest_line_count "$si_off"); si_h_off_b=$(host_line_count "$si_off")
si_g_aon_b=$(guest_line_count "$si_aon"); si_h_aon_b=$(host_line_count "$si_aon")
si_g_aoff_b=$(guest_line_count "$si_aoff"); si_h_aoff_b=$(host_line_count "$si_aoff")
si_sha_b=$(sha256sum "$(sa_store_path)" | cut -d' ' -f1)
echo "  before: guest on=$si_g_on_b off=$si_g_off_b already-on=$si_g_aon_b already-off=$si_g_aoff_b | host on=$si_h_on_b off=$si_h_off_b already-on=$si_h_aon_b already-off=$si_h_aoff_b | store sha256=$si_sha_b"
say "fluxnetworks superadmin Guest on"
gctl wait 6 >/dev/null
si_console_reply=$(ctrl command "fluxnetworks superadmin Guest on")
echo "  console re-set reply: $si_console_reply"
gctl wait 6 >/dev/null
si_g_on_a=$(guest_line_count "$si_on"); si_h_on_a=$(host_line_count "$si_on")
si_g_off_a=$(guest_line_count "$si_off"); si_h_off_a=$(host_line_count "$si_off")
si_g_aon_a=$(guest_line_count "$si_aon"); si_h_aon_a=$(host_line_count "$si_aon")
si_g_aoff_a=$(guest_line_count "$si_aoff"); si_h_aoff_a=$(host_line_count "$si_aoff")
si_sha_a=$(sha256sum "$(sa_store_path)" | cut -d' ' -f1)
echo "  after:  guest on=$si_g_on_a off=$si_g_off_a already-on=$si_g_aon_a already-off=$si_g_aoff_a | host on=$si_h_on_a off=$si_h_off_a already-on=$si_h_aon_a already-off=$si_h_aoff_a | store sha256=$si_sha_a"
[ "$si_g_on_a" = "$si_g_on_b" ] || fail "SI1 guest window gained an on line on re-set ($si_g_on_b -> $si_g_on_a)"
[ "$si_h_on_a" = "$si_h_on_b" ] || fail "SI1 host window gained an on line on re-set ($si_h_on_b -> $si_h_on_a)"
[ "$si_g_aon_a" = "$si_g_aon_b" ] || fail "SI1 guest window gained an already-on line on re-set ($si_g_aon_b -> $si_g_aon_a)"
[ "$si_h_aon_a" = "$si_h_aon_b" ] || fail "SI1 host window gained an already-on line on re-set ($si_h_aon_b -> $si_h_aon_a)"
[ "$si_g_off_a" = "$si_g_off_b" ] || fail "SI1 guest window gained an off line on re-set ($si_g_off_b -> $si_g_off_a)"
[ "$si_h_off_a" = "$si_h_off_b" ] || fail "SI1 host window gained an off line on re-set ($si_h_off_b -> $si_h_off_a)"
[ "$si_g_aoff_a" = "$si_g_aoff_b" ] || fail "SI1 guest window gained an already-off line on re-set ($si_g_aoff_b -> $si_g_aoff_a)"
[ "$si_h_aoff_a" = "$si_h_aoff_b" ] || fail "SI1 host window gained an already-off line on re-set ($si_h_aoff_b -> $si_h_aoff_a)"
for si_line in "$si_on" "$si_off" "$si_aon" "$si_aoff"; do
    if jq -r '.chat[]?' <<<"$si_console_reply" | grep -qx "$si_line"; then
        fail "SI1 console reply carried '$si_line' on an unchanged re-set: $si_console_reply"
    fi
done
[ "$si_sha_a" = "$si_sha_b" ] || fail "SI1 re-set changed the player store bytes ($si_sha_b -> $si_sha_a)"
[ "$(so_field "$so_guest_uuid" 2)" = 1 ] || fail "SI1 re-set did not leave the guest flag on: $(cat "$(sa_store_path)")"
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-silence-guest-count: guest on-line count read $si_g_on_b -> $si_g_on_a and already-on $si_g_aon_b -> $si_g_aon_a (unchanged, as it should)"
fi
echo "SILENCE-RESET-ON: re-setting the already-on guest by host and by console added no exact on/off/already line to the guest, host or console windows (counts $si_g_on_b/$si_h_on_b/$si_g_aon_b/$si_h_aon_b before = after, parsed) and the player store sha256 was byte-identical ($si_sha_b)"

echo "== SO5: the target joins past the cap (908) =="
gsay "fluxnetworks network 908 21 100 18"
guest_text "Network id set to 908."
so_b=$(info 21 100 18)
echo "  plug B after the target's bypass join: $so_b"
[ "$(network_of "$so_b")" = "908" ] || fail "the target's bypass join did not put plug B on network 908: $so_b"
case ",$(so_field "$so_guest_uuid" 3)," in
    *",908,"*) ;;
    *) fail "the guest's joined set does not hold 908: $(cat "$(sa_store_path)")" ;;
esac
echo "SETOTHERS-BYPASS: after being set on, the guest's join to network 908 answered exact in its chat, plug B read 908 parsed via the host despite maximumPerPlayer=1, and the guest's store line holds super_admin=1 with 908 joined (file parsed)"

echo "== SO6: the console source (level 4) sets the guest off again =="
so_host_off_before=$(host_line_count "You are no longer a network super admin")
so_console_reply=$(ctrl command "fluxnetworks superadmin Guest off")
echo "  console reply: $so_console_reply"
# Slice 16: the off line goes to the target guest, not back to the console source.
guest_text "You are no longer a network super admin"
if jq -r '.chat[]?' <<<"$so_console_reply" | grep -qx "You are no longer a network super admin"; then
    fail "the console (source) reply carried the off line; upstream sends it to the target only: $so_console_reply"
fi
so_host_off_after=$(host_line_count "You are no longer a network super admin")
[ "$so_host_off_after" = "$so_host_off_before" ] \
    || fail "the host window gained an off line from the console set-off ($so_host_off_before -> $so_host_off_after)"
[ "$(so_field "$so_guest_uuid" 2)" = 0 ] \
    || fail "the console set-off did not clear the guest's flag: $(cat "$(sa_store_path)")"
echo "SETOTHERS-CONSOLE-OFF: the console-source set-others off landed the exact off line in the GUEST's own chat (parsed guest messages), neither the console reply nor the host window carried it (parsed), and the guest's store line read super_admin=0 again (file parsed)"

echo "== SI2: re-setting the already-off guest is silent in every window (slice 17) =="
si2_g_on_b=$(guest_line_count "$si_on"); si2_h_on_b=$(host_line_count "$si_on")
si2_g_off_b=$(guest_line_count "$si_off"); si2_h_off_b=$(host_line_count "$si_off")
si2_g_aon_b=$(guest_line_count "$si_aon"); si2_h_aon_b=$(host_line_count "$si_aon")
si2_g_aoff_b=$(guest_line_count "$si_aoff"); si2_h_aoff_b=$(host_line_count "$si_aoff")
si2_sha_b=$(sha256sum "$(sa_store_path)" | cut -d' ' -f1)
echo "  before: guest on=$si2_g_on_b off=$si2_g_off_b already-on=$si2_g_aon_b already-off=$si2_g_aoff_b | host on=$si2_h_on_b off=$si2_h_off_b already-on=$si2_h_aon_b already-off=$si2_h_aoff_b | store sha256=$si2_sha_b"
say "fluxnetworks superadmin Guest off"
gctl wait 6 >/dev/null
si2_console_reply=$(ctrl command "fluxnetworks superadmin Guest off")
echo "  console re-set reply: $si2_console_reply"
gctl wait 6 >/dev/null
si2_g_on_a=$(guest_line_count "$si_on"); si2_h_on_a=$(host_line_count "$si_on")
si2_g_off_a=$(guest_line_count "$si_off"); si2_h_off_a=$(host_line_count "$si_off")
si2_g_aon_a=$(guest_line_count "$si_aon"); si2_h_aon_a=$(host_line_count "$si_aon")
si2_g_aoff_a=$(guest_line_count "$si_aoff"); si2_h_aoff_a=$(host_line_count "$si_aoff")
si2_sha_a=$(sha256sum "$(sa_store_path)" | cut -d' ' -f1)
echo "  after:  guest on=$si2_g_on_a off=$si2_g_off_a already-on=$si2_g_aon_a already-off=$si2_g_aoff_a | host on=$si2_h_on_a off=$si2_h_off_a already-on=$si2_h_aon_a already-off=$si2_h_aoff_a | store sha256=$si2_sha_a"
[ "$si2_g_off_a" = "$si2_g_off_b" ] || fail "SI2 guest window gained an off line on re-set ($si2_g_off_b -> $si2_g_off_a)"
[ "$si2_h_off_a" = "$si2_h_off_b" ] || fail "SI2 host window gained an off line on re-set ($si2_h_off_b -> $si2_h_off_a)"
[ "$si2_g_aoff_a" = "$si2_g_aoff_b" ] || fail "SI2 guest window gained an already-off line on re-set ($si2_g_aoff_b -> $si2_g_aoff_a)"
[ "$si2_h_aoff_a" = "$si2_h_aoff_b" ] || fail "SI2 host window gained an already-off line on re-set ($si2_h_aoff_b -> $si2_h_aoff_a)"
[ "$si2_g_on_a" = "$si2_g_on_b" ] || fail "SI2 guest window gained an on line on re-set ($si2_g_on_b -> $si2_g_on_a)"
[ "$si2_h_on_a" = "$si2_h_on_b" ] || fail "SI2 host window gained an on line on re-set ($si2_h_on_b -> $si2_h_on_a)"
[ "$si2_g_aon_a" = "$si2_g_aon_b" ] || fail "SI2 guest window gained an already-on line on re-set ($si2_g_aon_b -> $si2_g_aon_a)"
[ "$si2_h_aon_a" = "$si2_h_aon_b" ] || fail "SI2 host window gained an already-on line on re-set ($si2_h_aon_b -> $si2_h_aon_a)"
for si_line in "$si_on" "$si_off" "$si_aon" "$si_aoff"; do
    if jq -r '.chat[]?' <<<"$si2_console_reply" | grep -qx "$si_line"; then
        fail "SI2 console reply carried '$si_line' on an unchanged re-set: $si2_console_reply"
    fi
done
[ "$si2_sha_a" = "$si2_sha_b" ] || fail "SI2 re-set changed the player store bytes ($si2_sha_b -> $si2_sha_a)"
[ "$(so_field "$so_guest_uuid" 2)" = 0 ] || fail "SI2 re-set did not leave the guest flag off: $(cat "$(sa_store_path)")"
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-silence-off-guest-count: guest off-line count read $si2_g_off_b -> $si2_g_off_a and already-off $si2_g_aoff_b -> $si2_g_aoff_a (unchanged, as it should)"
fi
echo "SILENCE-RESET-OFF: re-setting the already-off guest by host and by console added no exact on/off/already line to the guest, host or console windows (counts guest-off $si2_g_off_b, host-off $si2_h_off_b, already-off $si2_g_aoff_b/$si2_h_aoff_b before = after, parsed) and the player store sha256 was byte-identical ($si2_sha_b)"

echo "== SO7: with the flag off the guest is refused again (909) =="
gsay "fluxnetworks network 909 21 100 18"
guest_text "Network 909 refused: maximumPerPlayer 1 reached."
so_b=$(info 21 100 18)
echo "  plug B after the post-console refusal: $so_b"
[ "$(network_of "$so_b")" = "908" ] || fail "the post-console 909 join moved plug B: $so_b"
echo "SETOTHERS-REFUSED-AGAIN: the guest's join to 909 after the console set-off was refused with the exact reply in its chat while plug B still read network 908 parsed"
gctl quit >/dev/null 2>&1 || true
ctrl lan close >/dev/null 2>&1 || true
sleep 2
rewrite_networks_config -1 true 1

# ---- slice 2: "creating flux" ---------------------------------------------------------------
# Upstream's `EventHandler.onPlayerInteract`: an obsidian block with a bedrock (or flux-block)
# base two blocks below it, redstone items lying in the block between, and a left-click on the
# obsidian. The click is cancelled: the obsidian is spent, the redstone becomes one flux dust
# per item (at most 512), and the gap becomes cobblestone or the obsidian that slid down.

block_name() { ctrl block "$1" "$2" "$3" | jq -r '.name // .block // empty'; }
dust() { ctrl inventory | jq -r '.counts["fluxnetworks:flux_dust"] // 0'; }
# The redstone item entities **in one press's column** (a previous press's pile is still on the
# ground a few blocks away, so a radius around the player would count it); plus a whole-radius
# count, for the cap phase, where the press's own pile is the only redstone left in the world.
redstone_at() { # X Z: the matching items, one JSON object per line
    ctrl entities 12 item | jq -c --argjson x "$1" --argjson z "$2" '
        .entities[]
        | select(.kind == "item" and .item.item == "minecraft:redstone")
        | select((.pos[0] - $x) < 0.9 and (.pos[0] - $x) > -0.9)
        | select((.pos[2] - $z) < 0.9 and (.pos[2] - $z) > -0.9)'
}
redstone_stacks() { redstone_at "$1" "$2" | grep -c . || true; }
redstone_items() { redstone_at "$1" "$2" | jq -s 'map(.item.count) | add // 0'; }
redstone_near() {
    ctrl entities 12 item \
        | jq '[.entities[] | select(.kind == "item" and .item.item == "minecraft:redstone") | .item.count] | add // 0'
}
redstone_near_stacks() {
    ctrl entities 12 item \
        | jq '[.entities[] | select(.kind == "item" and .item.item == "minecraft:redstone")] | length'
}
# Drop every item at a press: used after a control that must *leave* its redstone, so later
# phases count only their own pile.
clear_at() { # X Z
    ctrl command "execute positioned $1 101 $2 run kill @e[type=minecraft:item,distance=..2]" >/dev/null
    ctrl wait 4
}
# press_base X Z BASE: the base block at y=100, air in the gap, obsidian at y=102.
press_base() {
    ctrl command "setblock $1 100 $2 $3" >/dev/null
    ctrl command "setblock $1 101 $2 minecraft:air" >/dev/null
    ctrl command "setblock $1 102 $2 minecraft:obsidian" >/dev/null
    ctrl wait 4
}
# stand_by X Z: two blocks from the press, out of item-pickup range (a player one block away
# would swallow the redstone before the click and the assertion would count nothing), and well
# inside the reach of the obsidian at y=102.
stand_by() { ctrl tp "$(( $1 + 2 )).5" 100 "$2.5" >/dev/null; ctrl wait 6; }
# collect X Z: step next to the press and take what the click dropped.
collect() { ctrl tp "$(( $1 + 1 )).5" 100 "$2.5" >/dev/null; ctrl wait 20; }
# summon_redstone X Z TOTAL: whole stacks of 64, in the gap block at y=101.
summon_redstone() {
    local left=$3 stack
    while [ "$left" -gt 0 ]; do
        stack=$(( left > 64 ? 64 : left ))
        ctrl command "summon minecraft:item $1.5 101.0 $2.5 {Item:{id:\"minecraft:redstone\",count:$stack}}" >/dev/null
        left=$(( left - stack ))
    done
    ctrl wait 6
}
# click_obsidian X Z: left-click the press's obsidian until it is gone (a cancelled click removes
# it; a plain mine breaks it). `break` waits for that, so it returns as soon as the block is air.
click_obsidian() { ctrl break "$1" 102 "$2" >/dev/null 2>&1 || true; ctrl wait 20; }

echo "== creating flux: a stone base is refused (the differential) =="
stand_by 6 6
press_base 6 6 minecraft:stone
summon_redstone 6 6 8
before_dust=$(dust)
echo "  redstone in the gap: $(redstone_items 6 6) in $(redstone_stacks 6 6) stack(s); dust $before_dust"
click_obsidian 6 6
after_dust=$(dust)
gap=$(block_name 6 101 6)
echo "  after the click: obsidian at 6,102,6 is '$(block_name 6 102 6)', gap '$gap', redstone left $(redstone_items 6 6), dust $after_dust"
[ "$(redstone_items 6 6)" = 8 ] || fail "a stone base consumed the redstone ($(redstone_items 6 6) left)"
[ "$after_dust" = "$before_dust" ] || fail "a stone base made flux dust ($before_dust -> $after_dust)"
[ "$(block_name 6 102 6)" = "minecraft:air" ] || fail "the stone-based obsidian was not mined, so the click was cancelled anyway"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the stone base to have eaten the redstone (this must fail)"
    [ "$(redstone_items 6 6)" != 8 ] || fail "SELFTEST flipped: the redstone survived a stone base, as it should"
fi
# This control keeps its pile on purpose; the later phases count their own press only.
clear_at 6 6

echo "== creating flux: 8 redstone between bedrock and obsidian =="
stand_by 8 8
press_base 8 8 minecraft:bedrock
summon_redstone 8 8 8
before_dust=$(dust)
click_obsidian 8 8
left=$(redstone_items 8 8)
gap=$(block_name 8 101 8)
echo "  redstone left $left; obsidian at 8,102,8 is '$(block_name 8 102 8)'; gap '$gap'"
[ "$left" = 0 ] || fail "the redstone was not consumed ($left left)"
[ "$(block_name 8 102 8)" = "minecraft:air" ] || fail "the obsidian was not consumed"
case "$gap" in
    minecraft:cobblestone | minecraft:obsidian) ;;
    *) fail "the gap below became '$gap', not cobblestone or the obsidian" ;;
esac
collect 8 8
after_dust=$(dust)
echo "  dust $before_dust -> $after_dust"
[ $(( after_dust - before_dust )) -eq 8 ] || fail "8 redstone made $(( after_dust - before_dust )) flux dust"

echo "== creating flux: no redstone, nothing happens =="
stand_by 10 10
press_base 10 10 minecraft:bedrock
before_dust=$(dust)
click_obsidian 10 10
after_dust=$(dust)
echo "  dust $before_dust -> $after_dust; gap '$(block_name 10 101 10)'; redstone $(redstone_items 10 10)"
[ "$after_dust" = "$before_dust" ] || fail "an empty press made flux dust"
[ "$(block_name 10 101 10)" = "minecraft:air" ] || fail "an empty press wrote a block into the gap"

echo "== creating flux: a flux block is the other base =="
stand_by 12 12
press_base 12 12 fluxnetworks:flux_block
summon_redstone 12 12 8
before_dust=$(dust)
click_obsidian 12 12
[ "$(redstone_items 12 12)" = 0 ] || fail "a flux-block press did not consume its redstone"
collect 12 12
after_dust=$(dust)
echo "  dust $before_dust -> $after_dust; gap '$(block_name 12 101 12)'"
[ $(( after_dust - before_dust )) -eq 8 ] || fail "a flux-block base made $(( after_dust - before_dust )) flux dust"

echo "== creating flux: 576 redstone gives 512 dust and leaves a stack =="
stand_by 14 14
press_base 14 14 minecraft:bedrock
summon_redstone 14 14 576
before_dust=$(dust)
echo "  redstone in the gap: $(redstone_items 14 14) in $(redstone_stacks 14 14) stacks"
click_obsidian 14 14
left=$(redstone_near)
stacks=$(redstone_near_stacks)
echo "  redstone left $left in $stacks stack(s)"
[ "$left" = 64 ] || fail "the cap left $left redstone, not the ninth stack"
[ "$stacks" = 1 ] || fail "the cap left $stacks stacks, not one"
collect 14 14
after_dust=$(dust)
echo "  dust $before_dust -> $after_dust"
[ $(( after_dust - before_dust )) -eq 512 ] || fail "576 redstone made $(( after_dust - before_dust )) dust, not the 512 cap"

echo "== the seven carried shaped recipes, in a real crafting table =="
place 17 100 10 minecraft:crafting_table
python3 "$PORT/tools/craft_check.py" "$SOCK" "$CTL" 17 100 10 "$PORT" \
    || fail "a carried recipe did not craft (see the rows above)"

echo "== the two custom recipe kinds (storage upgrades, config wipes), in a real crafting table =="
python3 "$PORT/tools/recipe_types_check.py" "$SOCK" "$CTL" 17 100 10 "$PORT" \
    || fail "a custom-kind recipe did not craft (see the rows above)"

echo "== place the source, the plug, the point and the receiver =="
place 0 100 0 fluxnetworks:herculean_flux_storage
place 1 100 0 fluxnetworks:flux_plug
place 3 100 0 fluxnetworks:flux_point
place 4 100 0 fluxnetworks:herculean_flux_storage
air=$(ctrl block 2 100 0 | jq -r '.name // .block // empty')
echo "  block(2,100,0) = $air (the plug and the point are not adjacent)"
[ "$air" = "minecraft:air" ] || fail "the gap between the plug and the point is not air ($air)"

echo "== control: no network id, nothing moves =="
set_energy 0 100 0 1000000
ctrl wait 40
source_line=$(info 0 100 0)
plug_line=$(info 1 100 0)
receiver_line=$(info 4 100 0)
echo "  source:   $source_line"
echo "  plug:     $plug_line"
echo "  receiver: $receiver_line"
[ "$(network_of "$plug_line")" = none ] || fail "the plug reads a network before one was set: $plug_line"
[ "$(energy_of "$source_line")" = 1000000 ] || fail "the unlinked source lost energy: $source_line"
[ "$(energy_of "$plug_line")" = 0 ] || fail "the unlinked plug holds energy: $plug_line"
[ "$(energy_of "$receiver_line")" = 0 ] || fail "the unlinked receiver holds energy: $receiver_line"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the unlinked network to have moved energy (this must fail)"
    [ "$(energy_of "$receiver_line")" != 0 ] || fail "SELFTEST flipped: an unlinked network moved no energy, as it should"
fi

echo "== join the network and let it run =="
join_network 0 100 0 10
join_network 1 100 0 1
join_network 3 100 0 1
join_network 4 100 0 20
expect_info 1 100 0 "limit 800000 FE/t"
expect_info 0 100 0 "limit 120000 FE/t"

# The joins above take a while, so the flow has already run: empty both ends,
# let the plug and the point drain into the receiver, then load the source
# again. The network then holds exactly 16,000,000 FE.
load_energy 0 100 0 0
ctrl wait 10
load_energy 4 100 0 0
load_energy 0 100 0 16000000

# The rates first: each device is measured over its own pair of reads, which
# take about 40 ticks each. The source (16,000,000 FE at 120,000 FE/t) lasts
# ~133 ticks, so both windows are measured while it is still flowing.
before_source=$(info 0 100 0)
after_source=$(info 0 100 0)
before_receiver=$(info 4 100 0)
after_receiver=$(info 4 100 0)
plug_line=$(info 1 100 0)
point_line=$(info 3 100 0)
# ... then the whole network with the flow stopped, for conservation: reads are
# ~8 ticks apart, so a running network would double-count what moved between
# them. Moving the point off the network freezes every buffer.
join_network 3 100 0 99
ctrl wait 8
sum_source=$(info 0 100 0)
sum_receiver=$(info 4 100 0)
sum_plug=$(info 1 100 0)
sum_point=$(info 3 100 0)
echo "  source before: $before_source"
echo "  source after:  $after_source"
echo "  receiver after: $after_receiver"
echo "  plug:  $plug_line"
echo "  point: $point_line"

source_ticks=$(( $(time_of "$after_source") - $(time_of "$before_source") ))
moved=$(( $(energy_of "$before_source") - $(energy_of "$after_source") ))
receiver_ticks=$(( $(time_of "$after_receiver") - $(time_of "$before_receiver") ))
arrived=$(( $(energy_of "$after_receiver") - $(energy_of "$before_receiver") ))
held=$(( $(energy_of "$sum_source") + $(energy_of "$sum_receiver") \
       + $(energy_of "$sum_plug") + $(energy_of "$sum_point") ))
echo "  source: -$moved FE in $source_ticks ticks; receiver: +$arrived FE in $receiver_ticks ticks; network holds $held FE"

[ "$source_ticks" -gt 0 ] || fail "the two source reads have the same game time"
[ "$receiver_ticks" -gt 0 ] || fail "the two receiver reads have the same game time"
[ "$moved" -gt 0 ] || fail "the network moved no energy from the source"
[ "$arrived" -gt 0 ] || fail "the receiver was not filled"
[ "$moved" -le $(( 120000 * source_ticks )) ] || fail "$moved FE in $source_ticks ticks is faster than the storage's 120,000 FE/t"
[ "$moved" -ge $(( 120000 * (source_ticks - 2) )) ] || fail "$moved FE in $source_ticks ticks is slower than the storage's 120,000 FE/t"
[ "$arrived" -le $(( 120000 * receiver_ticks )) ] || fail "$arrived FE in $receiver_ticks ticks is faster than the storage's 120,000 FE/t"
[ "$arrived" -ge $(( 120000 * (receiver_ticks - 2) )) ] || fail "$arrived FE in $receiver_ticks ticks is slower than the storage's 120,000 FE/t"
[ "$held" -eq 16000000 ] || fail "the network's energy is not conserved: $held FE, not 16000000"
[ "$(energy_of "$plug_line")" -le 800000 ] || fail "the plug holds more than its 800,000 FE buffer: $plug_line"
join_network 3 100 0 1

echo "== control: a point on another network carries nothing =="
join_network 3 100 0 2
# load both ends, so "nothing moved" is not true by accident
set_energy 0 100 0 16000000
set_energy 4 100 0 0
held_source=$(info 0 100 0)
held_receiver=$(info 4 100 0)
ctrl wait 40
still_source=$(info 0 100 0)
still_receiver=$(info 4 100 0)
echo "  disconnected: source $held_source -> $still_source"
echo "                receiver $held_receiver -> $still_receiver"
[ "$(energy_of "$still_source")" = "$(energy_of "$held_source")" ] \
    || fail "the source drained while the point was on another network: $still_source"
[ "$(energy_of "$still_receiver")" = "$(energy_of "$held_receiver")" ] \
    || fail "the receiver filled while the point was on another network: $still_receiver"
join_network 3 100 0 1

echo "== a full receiver refuses more =="
load_energy 4 100 0 16000000
ctrl wait 20
# the source was drained by the measurement above: load it again, so "the
# source did not drain" is not true by accident
load_energy 0 100 0 16000000
ctrl wait 20
full_source=$(info 0 100 0)
ctrl wait 40
after_full_source=$(info 0 100 0)
full_receiver=$(info 4 100 0)
echo "  full receiver: $full_receiver"
echo "  source: $full_source -> $after_full_source"
[ "$(energy_of "$full_receiver")" = 16000000 ] || fail "a full storage did not stay full: $full_receiver"
[ "$(energy_of "$after_full_source")" = "$(energy_of "$full_source")" ] \
    || fail "the source drained into a network with nothing to fill: $after_full_source"

# ---- slice 4: breaking a device keeps its energy/settings (gap 7) --------------------------
# A survival break (the block_drops path does not fire for a creative break) drops an item
# carrying the device's saved compound as minecraft:block_entity_data plus the slice-3
# crafting components; placing it restores the same FE and network, read back through
# /fluxnetworks info. An untouched device drops plain. A wipe keeps a storage's energy with
# its configuration gone; an upgrade sums the six carried basics of the jar pattern
# (bbb / g g / bbb: six storage, two glass panes, empty centre) into the herculean.

priority_of() { sed -nE 's/.*priority (-?[0-9]+)[,)].*/\1/p' <<<"$1"; }
# set_priority X Y Z WANT_EFFECTIVE: the storage's effective priority is its user's minus
# 1,000,000, which is what the readout prints.
set_priority() { # X Y Z USER WANT_EFFECTIVE
    local line
    say "fluxnetworks priority $4 $1 $2 $3"
    for _ in $(seq 1 10); do
        line=$(info "$1" "$2" "$3")
        if [ "$(priority_of "$line")" = "$5" ]; then
            echo "  priority($1,$2,$3) = $line"
            return
        fi
        say "fluxnetworks priority $4 $1 $2 $3"
    done
    fail "could not set $1,$2,$3 priority to $4 (effective $5): $line"
}
in_count() { ctrl inventory | jq -r --arg i "$1" '.counts[$i] // 0'; }
# bk_break X Y Z: survival-break the block as the player, pickaxe in hand, from two blocks
# west; the drop is collected by stepping onto its cell.
bk_break() { # X Y Z
    ctrl close >/dev/null 2>&1 || true
    ctrl command "gamemode survival" >/dev/null
    # No `clear @s`: BK4 breaks eight devices in a row and keeps every carried drop.
    ctrl wait 6 >/dev/null
    local attempt reply=""
    for attempt in 1 2 3; do
        block_name "$1" "$2" "$3" >/dev/null
        [ "$(block_name "$1" "$2" "$3")" = "minecraft:air" ] && break
        ctrl command "tp @s $(($1 - 2)).5 100 $3.5" >/dev/null
        ctrl wait 6 >/dev/null
        ctrl command "item replace entity @s hotbar.0 with minecraft:iron_pickaxe" >/dev/null
        ctrl wait 4 >/dev/null
        ctrl select 1 >/dev/null
        ctrl wait 2 >/dev/null
        ctrl look-at-block "$1" "$2" "$3" >/dev/null 2>&1 || true
        ctrl wait 2 >/dev/null
        if reply=$(ctrl break "$1" "$2" "$3" 2>&1); then
            ctrl wait 10 >/dev/null
            [ "$(block_name "$1" "$2" "$3")" = "minecraft:air" ] && break
        fi
        echo "  bk_break attempt $attempt at $1,$2,$3 refused: $(tr -d '\n' <<<"$reply" | cut -c1-240)" >&2
        ctrl wait 10 >/dev/null
    done
    [ "$(block_name "$1" "$2" "$3")" = "minecraft:air" ] \
        || fail "the block at $1,$2,$3 is '$(block_name "$1" "$2" "$3")' after the break, expected air (inventory: $(ctrl inventory | jq -c '{hotbar,main}'))"
    # Collect the drop: walk to it (`ctl collect`), then stand on its cell as the fallback.
    ctrl collect 8 >/dev/null 2>&1 || true
    ctrl wait 10 >/dev/null
    ctrl tp "$1.5" 100 "$3.5" >/dev/null
    ctrl wait 20 >/dev/null
    if ! ctrl inventory | jq -e '[.hotbar[], .main[] | select(.item != null)] | length >= 2' >/dev/null; then
        echo "  items near $1,$2,$3 after break: $(ctrl entities 12 item | jq -c '[.entities[] | select(.item)] | map({pos, item})')" >&2
    fi
}
# bk_parse ITEM MODE [ARGS]: the newest /data get Inventory reply, parsed exactly.
bk_parse() { # ITEM MODE [ARGS...]
    local item=$1 line
    shift
    ctrl command "data get entity @s Inventory" >/dev/null
    ctrl wait 6 >/dev/null
    line=$(ctrl messages 12 | jq -r '.chat[]' | grep -m1 'has the following entity data' || true)
    [ -n "$line" ] || fail "no /data get reply for the carried $item: $(ctrl messages 12 | jq -c .chat)"
    echo "  $line" >&2
    eval "$(python3 "$PORT/tools/parse_carry.py" "$line" "$item" "$@")" \
        || fail "the carried $item did not parse as $*: $line"
    [ "${ok:-0}" = 1 ] || fail "the carried $item did not parse as $*: $line"
    echo "  carried $item: energy=$energy network=$network stored_energy=$stored_energy has_config=$has_config block_entity_data=$has_block_entity_data"
}
# bk_hold_carried ITEM: get the carried stack into the hotbar and select it (ctl place
# places from the hotbar only), copying the game's own stack with `item ... from`.
bk_hold_carried() { # ITEM
    local item=$1 slot
    if ! ctrl inventory | jq -e --arg i "$item" '[.hotbar[] | select(.item == $i)] | length >= 1' >/dev/null; then
        slot=$(ctrl inventory | jq -r --arg i "$item" '[.main[] | select(.item == $i)][0].slot // empty')
        [ -n "$slot" ] || fail "the carried $item is in no inventory slot: $(ctrl inventory | jq -c '{hotbar,main}')"
        ctrl command "item replace entity @s hotbar.8 with minecraft:air" >/dev/null
        ctrl wait 4 >/dev/null
        ctrl command "item replace entity @s hotbar.8 from entity @s container.$slot" >/dev/null
        ctrl wait 6 >/dev/null
    fi
    ctrl inventory | jq -e --arg i "$item" '[.hotbar[] | select(.item == $i)] | length >= 1' >/dev/null \
        || fail "the carried $item did not reach the hotbar: $(ctrl inventory | jq -c '{hotbar,main}')"
    # Select by hotbar number (ctl inventory slots are 0-based, `ctl select` is 1-9).
    local hslot
    hslot=$(ctrl inventory | jq -r --arg i "$item" '[.hotbar[] | select(.item == $i)][0].slot // empty')
    [ -n "$hslot" ] && ctrl select $((hslot + 1)) >/dev/null 2>&1 || true
    ctrl wait 4 >/dev/null
    [ "$(ctrl inventory | jq -r '.held.item // empty')" = "$item" ] \
        || fail "the carried $item is not held after selecting hotbar slot $((hslot + 1)): $(ctrl inventory | jq -c '{held}') "
}
# bk_place_kept ITEM X Y Z: place the carried stack from the hand (survival: it consumes).
bk_place_kept() { # ITEM X Y Z
    local item=$1 x=$2 y=$3 z=$4 attempt name=""
    ctrl close >/dev/null 2>&1 || true
    for attempt in 1 2 3; do
        ctrl tp "$(($x - 2)).5" 100 "$z.5" >/dev/null
        ctrl wait 6 >/dev/null
        bk_hold_carried "$item"
        ctrl look-at-block "$x" $((y - 1)) "$z" up >/dev/null 2>&1 || true
        ctrl wait 2 >/dev/null
        local reply=""
        reply=$(ctrl place "$x" "$y" "$z" --item "$item" 2>&1 || true)
        ctrl wait 8 >/dev/null
        name=$(block_name "$x" "$y" "$z")
        [ "$name" = "$item" ] && return
        echo "  bk_place attempt $attempt at $x,$y,$z reads '$name': $reply" >&2
        ctrl command "execute positioned $x $y $z run kill @e[type=minecraft:item,distance=..2]" >/dev/null
        ctrl wait 4 >/dev/null
    done
    fail "the carried $item did not place at $x,$y,$z (last '$name')"
}

echo "== breaking a device keeps its energy and settings (gap 7) =="
echo "== BK1: a loaded herculean storage keeps 1234567 FE on network 4242 through break and place =="
place 18 100 16 fluxnetworks:herculean_flux_storage
set_energy 18 100 16 1234567
join_network 18 100 16 4242
set_priority 18 100 16 37 -999963
bk_break 18 100 16
[ "$(in_count fluxnetworks:herculean_flux_storage)" -ge 1 ] \
    || fail "the broken herculean storage dropped no item: $(ctrl inventory | jq -c .counts)"
bk_parse fluxnetworks:herculean_flux_storage loaded 1234567 4242
bk_hold_carried fluxnetworks:herculean_flux_storage
held_components=$(ctrl inventory | jq -r '.held.components // ""')
echo "  held components: $held_components"
case "$held_components" in
    *fluxnetworks:stored_energy*1234567*) ;;
    *) fail "ctl inventory held components do not carry stored_energy 1234567: $held_components" ;;
esac
bk_place_kept fluxnetworks:herculean_flux_storage 18 100 18
bk_line=$(info 18 100 18)
echo "  restored: $bk_line"
[ "$(energy_of "$bk_line")" = 1234567 ] || fail "the placed successor holds $(energy_of "$bk_line") FE, expected 1234567: $bk_line"
[ "$(network_of "$bk_line")" = 4242 ] || fail "the placed successor reads network $(network_of "$bk_line"), expected 4242: $bk_line"
[ "$(priority_of "$bk_line")" = -999963 ] || fail "the placed successor reads priority $(priority_of "$bk_line"), expected -999963: $bk_line"
case "$bk_line" in *"limit 120000 FE/t"*) ;; *) fail "the placed successor reads the wrong limit: $bk_line" ;; esac
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the restored storage to be empty (this must fail)"
    [ "$(energy_of "$bk_line")" != 0 ] || fail "SELFTEST flipped: the restored storage is empty, as it should"
fi

echo "== BK2: an untouched basic storage drops plain =="
place 20 100 16 fluxnetworks:basic_flux_storage
bk_line=$(info 20 100 16)
[ "$(energy_of "$bk_line")" = 0 ] && [ "$(network_of "$bk_line")" = none ] \
    || fail "the fresh basic storage is not empty/unlinked: $bk_line"
bk_break 20 100 16
[ "$(in_count fluxnetworks:basic_flux_storage)" -ge 1 ] \
    || fail "the broken basic storage dropped no item: $(ctrl inventory | jq -c .counts)"
bk_parse fluxnetworks:basic_flux_storage plain
bk_place_kept fluxnetworks:basic_flux_storage 20 100 18
bk_line=$(info 20 100 18)
echo "  restored plain: $bk_line"
[ "$(energy_of "$bk_line")" = 0 ] || fail "the placed plain successor holds $(energy_of "$bk_line") FE, expected 0: $bk_line"
[ "$(network_of "$bk_line")" = none ] || fail "the placed plain successor reads network $(network_of "$bk_line"), expected none: $bk_line"

echo "== BK3: a wiped herculean storage keeps its energy, config gone =="
place 22 100 16 fluxnetworks:herculean_flux_storage
set_energy 22 100 16 7654321
join_network 22 100 16 777
bk_break 22 100 16
bk_parse fluxnetworks:herculean_flux_storage loaded 7654321 777
ctrl command "gamemode creative" >/dev/null
python3 "$PORT/tools/breakkeep_craft.py" "$SOCK" "$CTL" 17 100 10 wipe \
    || fail "the wipe of the carried herculean storage did not craft (see the rows above)"
bk_parse fluxnetworks:herculean_flux_storage wiped 7654321
ctrl command "gamemode survival" >/dev/null
bk_place_kept fluxnetworks:herculean_flux_storage 22 100 20
bk_line=$(info 22 100 20)
echo "  wiped restored: $bk_line"
[ "$(energy_of "$bk_line")" = 7654321 ] || fail "the wiped successor holds $(energy_of "$bk_line") FE, expected 7654321: $bk_line"
[ "$(network_of "$bk_line")" = none ] || fail "the wiped successor reads network $(network_of "$bk_line"), expected none: $bk_line"

echo "== BK4: six carried basics upgrade to a herculean holding their summed energy =="
# Break-and-collect the pattern's six loaded basics, asserting the count after each: a lost
# drop retries with a fresh block instead of silently crafting short.
bk_have=$(in_count fluxnetworks:basic_flux_storage)
bk_tries=0
while [ "$bk_have" -lt 6 ] && [ "$bk_tries" -lt 14 ]; do
    bk_tries=$((bk_tries + 1))
    place 24 100 16 fluxnetworks:basic_flux_storage >/dev/null
    set_energy 24 100 16 100000 >/dev/null
    join_network 24 100 16 55 >/dev/null
    bk_break 24 100 16
    bk_now=$(in_count fluxnetworks:basic_flux_storage)
    echo "  carried basics after try $bk_tries: $bk_now"
    bk_have=$bk_now
done
[ "$(in_count fluxnetworks:basic_flux_storage)" -ge 6 ] \
    || fail "expected 6 carried basics, inventory holds $(in_count fluxnetworks:basic_flux_storage): $(ctrl inventory | jq -c .counts)"
bk_parse fluxnetworks:basic_flux_storage loaded 100000 55
ctrl command "gamemode creative" >/dev/null
python3 "$PORT/tools/breakkeep_craft.py" "$SOCK" "$CTL" 17 100 10 upgrade \
    || fail "the upgrade from carried basics did not craft (see the rows above)"
bk_parse fluxnetworks:herculean_flux_storage loaded 600000 55
ctrl command "gamemode survival" >/dev/null
bk_place_kept fluxnetworks:herculean_flux_storage 18 100 20
bk_line=$(info 18 100 20)
echo "  upgraded restored: $bk_line"
[ "$(energy_of "$bk_line")" = 600000 ] || fail "the upgraded successor holds $(energy_of "$bk_line") FE, expected 600000: $bk_line"
[ "$(network_of "$bk_line")" = 55 ] || fail "the upgraded successor reads network $(network_of "$bk_line"), expected 55: $bk_line"
# The limit is the copied basic configuration's (upstream copies device_config whole);
# the tier default applies only to a fresh device.
case "$bk_line" in *"limit 20000 FE/t"*) ;; *) fail "the upgraded successor reads the wrong limit: $bk_line" ;; esac

# ---- slice 5: the controller's configuration carry (gap 7, last part) ------------------------
# The controller declares a block entity for its configuration but no energy buffer:
# joined to network 4242 through the command surface, a survival break drops it with
# device_config{network_id:4242} (and no stored energy), and placing the drop reads
# network 4242 back. An untouched controller drops plain. The CB cells sit inside the
# arena floor (fill -8..24) with margin, because a break's drop ejects east off the
# cell and falls off the floor edge at x=24 (measured: probe + two failed runs).

echo "== CB1: a joined controller keeps network 4242 through break and place (config only) =="
ctrl command "clear @s fluxnetworks:flux_controller" >/dev/null
ctrl wait 6 >/dev/null
[ "$(in_count fluxnetworks:flux_controller)" = 0 ] \
    || fail "could not clear controller items before CB1: $(ctrl inventory | jq -c .counts)"
place 18 100 22 fluxnetworks:flux_controller
cb_line=$(info 18 100 22)
echo "  fresh: $cb_line"
case "$cb_line" in *"Flux Controller at 18,100,22:"*) ;; *) fail "the fresh controller does not read back as a controller: $cb_line" ;; esac
[ "$(network_of "$cb_line")" = none ] || fail "the fresh controller reads a network before one was set: $cb_line"
join_network 18 100 22 4242
bk_break 18 100 22
if [ "$(in_count fluxnetworks:flux_controller)" -lt 1 ]; then
    # The drop ejects east of the cell (probe-controller.sh: on ground at x+1.08); if the
    # first collect missed it, say where it is and collect again before failing.
    echo "  controller drop not collected yet; entities: $(ctrl entities 12 item | jq -c '[.entities[] | select(.item)] | map({pos, item})')" >&2
    ctrl collect 8 >/dev/null 2>&1 || true
    ctrl wait 10 >/dev/null
    ctrl tp 18.5 100 22.5 >/dev/null
    ctrl wait 20 >/dev/null
    ctrl collect 8 >/dev/null 2>&1 || true
    ctrl wait 10 >/dev/null
fi
[ "$(in_count fluxnetworks:flux_controller)" -ge 1 ] \
    || fail "the broken controller dropped no item: $(ctrl inventory | jq -c .counts)"
bk_parse fluxnetworks:flux_controller config 4242
bk_hold_carried fluxnetworks:flux_controller
held_components=$(ctrl inventory | jq -r '.held.components // ""')
echo "  held components: $held_components"
case "$held_components" in
    *fluxnetworks:device_config*network_id:4242*) ;;
    *) fail "held components do not carry device_config network_id 4242: $held_components" ;;
esac
bk_place_kept fluxnetworks:flux_controller 20 100 22
cb_line=$(info 20 100 22)
echo "  restored: $cb_line"
case "$cb_line" in *"Flux Controller at 20,100,22:"*) ;; *) fail "the placed successor does not read back as a controller: $cb_line" ;; esac
[ "$(network_of "$cb_line")" = 4242 ] || fail "the placed successor reads network $(network_of "$cb_line"), expected 4242: $cb_line"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the restored controller to be unlinked (this must fail)"
    [ "$(network_of "$cb_line")" != none ] || fail "SELFTEST flipped: the restored controller reads network none, as it should"
fi

echo "== CB2: an untouched controller drops plain =="
ctrl command "clear @s fluxnetworks:flux_controller" >/dev/null
ctrl wait 6 >/dev/null
[ "$(in_count fluxnetworks:flux_controller)" = 0 ] \
    || fail "could not clear controller items before CB2: $(ctrl inventory | jq -c .counts)"
place 22 100 22 fluxnetworks:flux_controller
bk_break 22 100 22
if [ "$(in_count fluxnetworks:flux_controller)" -lt 1 ]; then
    echo "  untouched controller drop not collected yet; entities: $(ctrl entities 12 item | jq -c '[.entities[] | select(.item)] | map({pos, item})')" >&2
    ctrl collect 8 >/dev/null 2>&1 || true
    ctrl wait 10 >/dev/null
    ctrl tp 22.5 100 22.5 >/dev/null
    ctrl wait 20 >/dev/null
    ctrl collect 8 >/dev/null 2>&1 || true
    ctrl wait 10 >/dev/null
fi
[ "$(in_count fluxnetworks:flux_controller)" -ge 1 ] \
    || fail "the broken untouched controller dropped no item: $(ctrl inventory | jq -c .counts)"
bk_parse fluxnetworks:flux_controller plain
echo "CONTROLLERBE: a joined controller kept network 4242 config-only through break and place, an untouched controller dropped plain"
ctrl command "gamemode creative" >/dev/null
echo "BREAKKEEP: a loaded storage kept its exact FE/network/priority through break and place, an empty device dropped plain, a wipe kept 7654321 FE with its config gone, and six carried basics upgraded to a herculean holding 600000 FE on network 55"

# ---- slice 6: controller wireless charging (the demand buffer) ------------------------------
# Two little networks side by side on z=20, the player standing between the two
# controllers holding one plain basic storage item (the chargeable stack: its
# payload energy is its buffer, slice 6's item declaration):
#   (8,100,20)  herculean source network 10     (15,100,20) herculean source network 99
#   (9,100,20)  flux_plug    network 77         (14,100,20) flux_plug    network 78
#   (11,100,20) flux_controller network 77      (13,100,20) flux_controller network 78
# The player's wireless setting (`/fluxnetworks wireless <net> <mode>`, mode 3 =
# ENABLE|MAIN_HAND) names one network at a time, as upstream's FluxPlayerData
# does. Joined to 77, the held stack gains exactly what sourceJ loses minus
# what settles in plugJ/controllerJ buffers, while the foreign network 78 —
# player beside its controller too — moves nothing. Flipped to 78, the held
# stack gains from sourceF instead and controllerJ's buffer does not move.

wc_stack_energy() { # the held basic's payload energy (0 when it carries none)
    local line
    ctrl command "data get entity @s Inventory" >/dev/null
    ctrl wait 6 >/dev/null
    line=$(ctrl messages 12 | jq -r '.chat[]' | grep -m1 'has the following entity data' || true)
    [ -n "$line" ] || fail "no /data get reply for the held basic storage: $(ctrl messages 12 | jq -c .chat)"
    eval "$(python3 "$PORT/tools/parse_carry.py" "$line" fluxnetworks:basic_flux_storage energyonly)" \
        || fail "the held basic storage did not parse: $line"
    if [ "$energy" = none ]; then echo 0; else echo "$energy"; fi
}
wc_poll_gain() { # WC_FROM: wait until the held stack exceeds WC_FROM (echoes the new total)
    local tries=0 now
    while [ "$tries" -lt 40 ]; do
        ctrl wait 20 >/dev/null
        now=$(wc_stack_energy)
        if [ "$now" -gt "$WC_FROM" ]; then echo "$now"; return; fi
        tries=$((tries + 1))
    done
    fail "the held stack stayed at $WC_FROM FE through wireless charging"
}
wc_freeze() { # wireless off, then let the last sampled demand settle out
    say "fluxnetworks wireless -1 0"
    ctrl wait 40 >/dev/null
}

echo "== WC1: a player joined to network 77 charges the held stack from sourceJ; the foreign network 78 beside them moves nothing =="
ctrl command "clear @s fluxnetworks:basic_flux_storage" >/dev/null
ctrl wait 6 >/dev/null
place 8 100 20 fluxnetworks:herculean_flux_storage
place 9 100 20 fluxnetworks:flux_plug
place 11 100 20 fluxnetworks:flux_controller
place 13 100 20 fluxnetworks:flux_controller
place 14 100 20 fluxnetworks:flux_plug
place 15 100 20 fluxnetworks:herculean_flux_storage
join_network 8 100 20 10
join_network 9 100 20 77
join_network 11 100 20 77
join_network 15 100 20 99
join_network 14 100 20 78
join_network 13 100 20 78
set_energy 8 100 20 16000000
set_energy 15 100 20 16000000
ctrl tp 12.5 100 20.5 >/dev/null
ctrl command "item replace entity @s hotbar.0 with fluxnetworks:basic_flux_storage 1" >/dev/null
ctrl wait 6 >/dev/null
ctrl select 1 >/dev/null
ctrl wait 4 >/dev/null
[ "$(ctrl inventory | jq -r '.held.item // empty')" = "fluxnetworks:basic_flux_storage" ] \
    || fail "the basic storage is not held: $(ctrl inventory | jq -c '{held}') "
wc_from=$(wc_stack_energy)
echo "  held stack starts at $wc_from FE"
[ "$wc_from" = 0 ] || fail "the plain held basic already holds $wc_from FE"
# Join wireless to network 77 (mode 3 = ENABLE|MAIN_HAND) and let it charge.
say "fluxnetworks wireless 77 3"
ctrl wait 10 >/dev/null
ctrl messages 12 | jq -r '.chat[]' | grep -qx "Wireless charging set to network 77 mode 3." \
    || fail "the wireless command did not answer: $(ctrl messages 12 | jq -c .chat)"
WC_FROM=$wc_from
wc_after=$(wc_poll_gain)
echo "  held stack: $wc_from -> $wc_after FE"
wc_freeze
wc_stack1=$(wc_stack_energy)
srcJ_line=$(info 8 100 20); plugJ_line=$(info 9 100 20); ctrlJ_line=$(info 11 100 20)
srcF_line=$(info 15 100 20); plugF_line=$(info 14 100 20); ctrlF_line=$(info 13 100 20)
wc_gain=$((wc_stack1 - wc_from))
wc_lost=$((16000000 - $(energy_of "$srcJ_line")))
wc_settled=$(( $(energy_of "$plugJ_line") + $(energy_of "$ctrlJ_line") ))
echo "  joined: held +$wc_gain FE; sourceJ lost $wc_lost FE; settled plugJ+controllerJ $wc_settled FE"
echo "    sourceJ: $srcJ_line"; echo "    plugJ: $plugJ_line"; echo "    controllerJ: $ctrlJ_line"
echo "  foreign: sourceF $(energy_of "$srcF_line") FE, plugF $(energy_of "$plugF_line") FE, controllerF $(energy_of "$ctrlF_line") FE (after)"
[ "$wc_gain" -gt 0 ] || fail "the held stack gained nothing beside the joined controller"
[ $((wc_gain % 20000)) -eq 0 ] || fail "the held stack gained $wc_gain FE, not whole 20000 FE item inserts"
[ "$wc_lost" -eq $((wc_gain + wc_settled)) ] \
    || fail "sourceJ lost $wc_lost FE but the stack gained $wc_gain FE and $wc_settled FE settled in plugJ/controllerJ"
[ "$(energy_of "$srcF_line")" = 16000000 ] || fail "the foreign source moved while the player was joined to 77: $srcF_line"
[ "$(energy_of "$plugF_line")" = 0 ] || fail "the foreign plug holds FE while the player was joined to 77: $plugF_line"
[ "$(energy_of "$ctrlF_line")" = 0 ] || fail "the foreign controller holds FE while the player was joined to 77: $ctrlF_line"
case "$ctrlJ_line" in *"wants 0,"*) ;; *) fail "controllerJ still wants FE after the freeze: $ctrlJ_line" ;; esac
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the held stack to have gained nothing (this must fail)"
    [ "$wc_gain" = 0 ] || fail "SELFTEST flipped: the held stack gained $wc_gain FE beside the joined controller, as it should"
fi

echo "== WC2: flipped to network 78, the held stack gains from sourceF and controllerJ does not move =="
ctrlJ_before=$(energy_of "$ctrlJ_line")
say "fluxnetworks wireless 78 3"
ctrl wait 10 >/dev/null
ctrl messages 12 | jq -r '.chat[]' | grep -qx "Wireless charging set to network 78 mode 3." \
    || fail "the wireless flip did not answer: $(ctrl messages 12 | jq -c .chat)"
WC_FROM=$wc_stack1
wc_after2=$(wc_poll_gain)
echo "  held stack: $wc_stack1 -> $wc_after2 FE"
wc_freeze
wc_stack2=$(wc_stack_energy)
srcF_line=$(info 15 100 20); plugF_line=$(info 14 100 20); ctrlF_line=$(info 13 100 20)
ctrlJ_line=$(info 11 100 20)
wc_gain2=$((wc_stack2 - wc_stack1))
wc_lost2=$((16000000 - $(energy_of "$srcF_line")))
wc_settled2=$(( $(energy_of "$plugF_line") + $(energy_of "$ctrlF_line") ))
echo "  flipped: held +$wc_gain2 FE; sourceF lost $wc_lost2 FE; settled plugF+controllerF $wc_settled2 FE"
echo "    sourceF: $srcF_line"; echo "    plugF: $plugF_line"; echo "    controllerF: $ctrlF_line"; echo "    controllerJ now: $ctrlJ_line"
[ "$wc_gain2" -gt 0 ] || fail "the held stack gained nothing after flipping to network 78"
[ $((wc_gain2 % 20000)) -eq 0 ] || fail "the held stack gained $wc_gain2 FE, not whole 20000 FE item inserts"
[ "$wc_lost2" -eq $((wc_gain2 + wc_settled2)) ] \
    || fail "sourceF lost $wc_lost2 FE but the stack gained $wc_gain2 FE and $wc_settled2 FE settled in plugF/controllerF"
[ "$(energy_of "$ctrlJ_line")" = "$ctrlJ_before" ] \
    || fail "controllerJ's buffer moved after the flip to 78: $ctrlJ_line (was $ctrlJ_before FE)"
echo "WIRELESSCHARGING: holding a basic storage beside a joined controller charged it by whole 20000 FE inserts exactly as sourceJ lost (settled plug/controller buffers counted), the foreign network's source/plug/controller stayed at 16000000/0/0 FE, and flipping the player's wireless join to 78 charged from sourceF instead while controllerJ's buffer stood still"

# ---- slice 7: wireless slot classes (hotbar excluding selected, armor, off hand) ----------
# Same joined network 77 rig as WC (sourceJ/plugJ/controllerJ at z=20). Each
# leg enables exactly one slot-class bit (modes: 9 = ENABLE|HOT_BAR,
# 17 = ENABLE|ARMOR, 5 = ENABLE|OFF_HAND) against fresh basic-storage stacks
# in distinct Inventory slots (hotbar 0 selected / 1, armor head 103,
# off hand -106), and reads every slot's payload energy back parsed by slot
# (`parse_carry.py slotenergy`), so a gain in the enabled slot must be exact
# whole 20000 FE inserts, the other slots must gain exactly 0, and sourceJ's
# loss must equal the enabled gain plus the settled plug/controller delta.

ws_slot_energy() { # SLOT: the basic in that slot's payload energy (0 when none).
    # Hotbar slots read from the Inventory list; armor.head (103) and the off
    # hand (-106) save under the `equipment` compound at this pin (measured:
    # the Inventory list holds slots 0..35 only), so they read from there.
    local slot=$1 line path mode arg
    case "$slot" in
        103) path="equipment"; mode="equipenergy"; arg="head" ;;
        -106) path="equipment"; mode="equipenergy"; arg="offhand" ;;
        *) path="Inventory"; mode="slotenergy"; arg="$slot" ;;
    esac
    ctrl command "data get entity @s $path" >/dev/null
    ctrl wait 6 >/dev/null
    line=$(ctrl messages 12 | jq -r '.chat[]' | grep -m1 'has the following entity data' || true)
    [ -n "$line" ] || fail "no /data get $path reply for the basic in slot $slot: $(ctrl messages 12 | jq -c .chat)"
    echo "  slot $slot ($path): $line" >&2
    eval "$(python3 "$PORT/tools/parse_carry.py" "$line" fluxnetworks:basic_flux_storage "$mode" "$arg")" \
        || fail "no basic_flux_storage in slot $slot ($path $arg): $line"
    [ "${ok:-0}" = 1 ] || fail "no basic_flux_storage in slot $slot ($path $arg): $line"
    if [ "$energy" = none ]; then echo 0; else echo "$energy"; fi
}
ws_poll_gain() { # SLOT FROM: wait until that slot's stack exceeds FROM (echoes the new total)
    local slot=$1 from=$2 tries=0 now
    while [ "$tries" -lt 40 ]; do
        ctrl wait 20 >/dev/null
        now=$(ws_slot_energy "$slot")
        if [ "$now" -gt "$from" ]; then echo "$now"; return; fi
        tries=$((tries + 1))
    done
    fail "the stack in slot $slot stayed at $from FE through wireless charging"
}
# ws_devices PREFIX: snapshot sourceJ/plugJ/controllerJ energies into PREFIX_src/_plug/_ctrl
ws_devices() {
    local p=$1
    eval "${p}_src=$(energy_of "$(info 8 100 20)")"
    eval "${p}_plug=$(energy_of "$(info 9 100 20)")"
    eval "${p}_ctrl=$(energy_of "$(info 11 100 20)")"
}

echo "== WS1: ENABLE|HOT_BAR only charges the non-selected hotbar stack while the selected stack gains exactly 0 =="
ctrl command "clear @s fluxnetworks:basic_flux_storage" >/dev/null
ctrl wait 6 >/dev/null
ctrl command "item replace entity @s hotbar.0 with fluxnetworks:basic_flux_storage 1" >/dev/null
ctrl command "item replace entity @s hotbar.1 with fluxnetworks:basic_flux_storage 1" >/dev/null
ctrl wait 6 >/dev/null
ctrl select 1 >/dev/null
ctrl wait 4 >/dev/null
[ "$(ctrl inventory | jq -r '.held.item // empty')" = "fluxnetworks:basic_flux_storage" ] \
    || fail "the selected hotbar.0 basic is not held: $(ctrl inventory | jq -c '{held,hotbar}')"
ctrl inventory | jq -e '[.hotbar[] | select(.slot == 1 and .item == "fluxnetworks:basic_flux_storage")] | length == 1' >/dev/null \
    || fail "no basic in hotbar slot 1 before WS1: $(ctrl inventory | jq -c '{hotbar}')"
ws_s0_before=$(ws_slot_energy 0)
ws_s1_before=$(ws_slot_energy 1)
echo "  selected slot 0 starts at $ws_s0_before FE; non-selected slot 1 starts at $ws_s1_before FE"
ws_devices ws1_before
say "fluxnetworks wireless 77 9"
ctrl wait 10 >/dev/null
ctrl messages 12 | jq -r '.chat[]' | grep -qx "Wireless charging set to network 77 mode 9." \
    || fail "the wireless HOT_BAR command did not answer: $(ctrl messages 12 | jq -c .chat)"
ws_poll_gain 1 "$ws_s1_before" >/dev/null
wc_freeze
ws_s0=$(ws_slot_energy 0); ws_s1=$(ws_slot_energy 1)
ws_devices ws1_after
ws1_s0_gain=$((ws_s0 - ws_s0_before)); ws1_s1_gain=$((ws_s1 - ws_s1_before))
ws1_lost=$((ws1_before_src - ws1_after_src))
ws1_settled_delta=$(( (ws1_after_plug + ws1_after_ctrl) - (ws1_before_plug + ws1_before_ctrl) ))
echo "  HOT_BAR: slot1 +$ws1_s1_gain FE ($ws_s1_before -> $ws_s1), selected slot0 +$ws1_s0_gain FE ($ws_s0_before -> $ws_s0); sourceJ lost $ws1_lost FE; settled plugJ+controllerJ delta $ws1_settled_delta FE"
[ "$ws1_s1_gain" -gt 0 ] || fail "the non-selected hotbar stack gained nothing under ENABLE|HOT_BAR"
[ $((ws1_s1_gain % 20000)) -eq 0 ] || fail "the non-selected hotbar stack gained $ws1_s1_gain FE, not whole 20000 FE item inserts"
[ "$ws1_s0_gain" -eq 0 ] || fail "the selected stack gained $ws1_s0_gain FE under ENABLE|HOT_BAR only (upstream excludes it)"
[ "$ws1_lost" -eq $((ws1_s1_gain + ws1_s0_gain + ws1_settled_delta)) ] \
    || fail "sourceJ lost $ws1_lost FE but the hotbar stacks gained $((ws1_s1_gain + ws1_s0_gain)) FE and $ws1_settled_delta FE settled in plugJ/controllerJ"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the non-selected hotbar stack to have gained nothing (this must fail)"
    [ "$ws1_s1_gain" = 0 ] || fail "SELFTEST flipped: the non-selected hotbar stack gained $ws1_s1_gain FE under ENABLE|HOT_BAR, as it should"
fi

echo "== WS2: ENABLE|ARMOR only charges the armor-slot stack, hotbar stacks standing still =="
# armor.head, not armor.feet: at this pin the item command's slot predicate
# refuses a non-equippable stack in chest/legs/feet but takes anything in
# the head slot (commands/items.rs equipment_slot_accepts), and head is a
# real armor slot upstream (PlayerSlot 103).
ctrl command "item replace entity @s armor.head with fluxnetworks:basic_flux_storage 1" >/dev/null
ctrl wait 6 >/dev/null
echo "  armor/offhand after placing: $(ctrl inventory | jq -c '{armor,offhand}')"
ctrl inventory | jq -e '[.armor[] | select(.part == "head" and .item == "fluxnetworks:basic_flux_storage")] | length == 1' >/dev/null \
    || fail "the basic did not land in armor.head: $(ctrl inventory | jq -c '{armor,offhand}')"
ws_a_before=$(ws_slot_energy 103)
ws_s0_before=$(ws_slot_energy 0); ws_s1_before=$(ws_slot_energy 1)
echo "  armor slot 103 starts at $ws_a_before FE; hotbar slots at $ws_s0_before/$ws_s1_before FE"
ws_devices ws2_before
say "fluxnetworks wireless 77 17"
ctrl wait 10 >/dev/null
ctrl messages 12 | jq -r '.chat[]' | grep -qx "Wireless charging set to network 77 mode 17." \
    || fail "the wireless ARMOR command did not answer: $(ctrl messages 12 | jq -c .chat)"
ws_poll_gain 103 "$ws_a_before" >/dev/null
wc_freeze
ws_a=$(ws_slot_energy 103); ws_s0=$(ws_slot_energy 0); ws_s1=$(ws_slot_energy 1)
ws_devices ws2_after
ws2_a_gain=$((ws_a - ws_a_before)); ws2_s0_gain=$((ws_s0 - ws_s0_before)); ws2_s1_gain=$((ws_s1 - ws_s1_before))
ws2_lost=$((ws2_before_src - ws2_after_src))
ws2_settled_delta=$(( (ws2_after_plug + ws2_after_ctrl) - (ws2_before_plug + ws2_before_ctrl) ))
echo "  ARMOR: slot103 +$ws2_a_gain FE ($ws_a_before -> $ws_a); hotbar slot0 +$ws2_s0_gain FE, slot1 +$ws2_s1_gain FE; sourceJ lost $ws2_lost FE; settled delta $ws2_settled_delta FE"
[ "$ws2_a_gain" -gt 0 ] || fail "the armor-slot stack gained nothing under ENABLE|ARMOR"
[ $((ws2_a_gain % 20000)) -eq 0 ] || fail "the armor-slot stack gained $ws2_a_gain FE, not whole 20000 FE item inserts"
[ "$ws2_s0_gain" -eq 0 ] || fail "the selected hotbar stack gained $ws2_s0_gain FE under ENABLE|ARMOR only"
[ "$ws2_s1_gain" -eq 0 ] || fail "the non-selected hotbar stack gained $ws2_s1_gain FE under ENABLE|ARMOR only"
[ "$ws2_lost" -eq $((ws2_a_gain + ws2_settled_delta)) ] \
    || fail "sourceJ lost $ws2_lost FE but the armor stack gained $ws2_a_gain FE and $ws2_settled_delta FE settled in plugJ/controllerJ"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the armor stack to have gained nothing (this must fail)"
    [ "$ws2_a_gain" = 0 ] || fail "SELFTEST flipped: the armor stack gained $ws2_a_gain FE under ENABLE|ARMOR, as it should"
fi

echo "== WS3: ENABLE|OFF_HAND only — the off-hand stack's first in-game observation =="
ctrl command "item replace entity @s weapon.offhand with fluxnetworks:basic_flux_storage 1" >/dev/null
ctrl wait 6 >/dev/null
echo "  armor/offhand after placing: $(ctrl inventory | jq -c '{armor,offhand}')"
ws_o_before=$(ws_slot_energy -106)
ws_a_before=$(ws_slot_energy 103)
echo "  off-hand slot -106 starts at $ws_o_before FE; armor slot 103 at $ws_a_before FE"
ws_devices ws3_before
say "fluxnetworks wireless 77 5"
ctrl wait 10 >/dev/null
ctrl messages 12 | jq -r '.chat[]' | grep -qx "Wireless charging set to network 77 mode 5." \
    || fail "the wireless OFF_HAND command did not answer: $(ctrl messages 12 | jq -c .chat)"
ws_poll_gain -106 "$ws_o_before" >/dev/null
wc_freeze
ws_o=$(ws_slot_energy -106); ws_a=$(ws_slot_energy 103)
ws_devices ws3_after
ws3_o_gain=$((ws_o - ws_o_before)); ws3_a_gain=$((ws_a - ws_a_before))
ws3_lost=$((ws3_before_src - ws3_after_src))
ws3_settled_delta=$(( (ws3_after_plug + ws3_after_ctrl) - (ws3_before_plug + ws3_before_ctrl) ))
echo "  OFF_HAND: slot-106 +$ws3_o_gain FE ($ws_o_before -> $ws_o); armor slot103 +$ws3_a_gain FE; sourceJ lost $ws3_lost FE; settled delta $ws3_settled_delta FE"
[ "$ws3_o_gain" -gt 0 ] || fail "the off-hand stack gained nothing under ENABLE|OFF_HAND (first observation)"
[ $((ws3_o_gain % 20000)) -eq 0 ] || fail "the off-hand stack gained $ws3_o_gain FE, not whole 20000 FE item inserts"
[ "$ws3_a_gain" -eq 0 ] || fail "the armor stack gained $ws3_a_gain FE under ENABLE|OFF_HAND only"
[ "$ws3_lost" -eq $((ws3_o_gain + ws3_settled_delta)) ] \
    || fail "sourceJ lost $ws3_lost FE but the off-hand stack gained $ws3_o_gain FE and $ws3_settled_delta FE settled in plugJ/controllerJ"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the off-hand stack to have gained nothing (this must fail)"
    [ "$ws3_o_gain" = 0 ] || fail "SELFTEST flipped: the off-hand stack gained $ws3_o_gain FE under ENABLE|OFF_HAND, as it should"
fi
echo "WIRELESSSLOTS: ENABLE|HOT_BAR charged the non-selected hotbar stack by whole 20000 FE inserts while the selected stack gained exactly 0, ENABLE|ARMOR charged the armor-head stack while both hotbar stacks stood still, and ENABLE|OFF_HAND charged the off-hand stack (its first in-game observation), each gain exactly sourceJ's loss minus the settled plug/controller delta"

# ---- slice 8: the wireless setting persists per world --------------------------
# Upstream's setting rides the player's saved attachment
# (`FluxPlayerData.wirelessNetwork`/`wirelessMode`); here it rides
# <save>/horizon-mod-data/fluxnetworks/wireless.tsv, loaded at
# server_started and written on every wireless command.
#   WP1 joins ENABLE|MAIN_HAND (mode 3) to network 77: a fresh held basic
#       fills to its 2,000,000 FE capacity (flow then stops on its own, so
#       the settled buffers are exact), and the store file holds exactly
#       one line — this player's UUID, network 77, mode 3 — read back while
#       the game is still running.
#   WP2 quits and relaunches the SAME world and issues NO wireless
#       command: the loaded setting charges a fresh held basic to full
#       again, with sourceJ's loss exact. The full stack WP1 left in hand
#       keeps the flow stopped across the relaunch snapshot, so both
#       snapshots are static reads.
#   WP3 launches a FRESH world (that save's profile never configured a
#       mode: no store file) beside the same joined rig: the held stack
#       gains exactly 0 and sourceJ does not move.

wp_holds_fresh() { # a fresh basic in hotbar.0, selected (wp_holds in WC1's shape)
    ctrl command "clear @s fluxnetworks:basic_flux_storage" >/dev/null
    ctrl wait 6 >/dev/null
    ctrl command "item replace entity @s hotbar.0 with fluxnetworks:basic_flux_storage 1" >/dev/null
    ctrl wait 6 >/dev/null
    ctrl select 1 >/dev/null
    ctrl wait 4 >/dev/null
    [ "$(ctrl inventory | jq -r '.held.item // empty')" = "fluxnetworks:basic_flux_storage" ] \
        || fail "the basic storage is not held before WP: $(ctrl inventory | jq -c '{held}')"
}
wp_poll_full() { # wait until the held stack holds its full 2,000,000 FE (echoes it)
    local tries=0 now=0
    while [ "$tries" -lt 100 ]; do
        ctrl wait 20 >/dev/null
        now=$(wc_stack_energy)
        if [ "$now" -eq 2000000 ]; then echo "$now"; return; fi
        tries=$((tries + 1))
    done
    fail "the held stack never filled (last $now FE): the wireless setting did not charge it"
}
wp_store_path() { echo "$SCRATCH/saves/$WORLD/horizon-mod-data/fluxnetworks/wireless.tsv"; }
wp_check_store() { # EXPECTED_NETWORK EXPECTED_MODE: the file holds exactly this player's line
    local want_net=$1 want_mode=$2 file
    file=$(wp_store_path)
    [ -s "$file" ] || fail "no wireless store file at $file: $(find "$SCRATCH/saves" -name wireless.tsv 2>/dev/null)"
    echo "  store file $file:"
    cat "$file"
    [ "$(head -1 "$file")" = "# fluxnetworks wireless v1" ] \
        || fail "the store header is '$(head -1 "$file")'"
    [ "$(awk '!/^#/ {n++} END {print n+0}' "$file")" = 1 ] \
        || fail "the store does not hold exactly one setting: $(cat "$file")"
    wp_uuid=$(awk -F'\t' '!/^#/ {print $1}' "$file")
    wp_net=$(awk -F'\t' '!/^#/ {print $2}' "$file")
    wp_mode=$(awk -F'\t' '!/^#/ {print $3}' "$file")
    echo "  store line: uuid=$wp_uuid network=$wp_net mode=$wp_mode"
    case "$wp_uuid" in
        *[!0-9a-f]*|"") fail "the store uuid '$wp_uuid' is not 32 lowercase hex digits" ;;
    esac
    [ ${#wp_uuid} -eq 32 ] || fail "the store uuid '$wp_uuid' is not 32 hex digits"
    [ "$wp_net" = "$want_net" ] || fail "the store network is $wp_net, expected $want_net"
    [ "$wp_mode" = "$want_mode" ] || fail "the store mode is $wp_mode, expected $want_mode"
    wp_state_uuid=$(ctrl state | jq -r '.player.uuid // empty')
    echo "  ctl state player keys: $(ctrl state | jq -c '.player | keys') (uuid: ${wp_state_uuid:-none exposed})"
    if [ -n "$wp_state_uuid" ]; then
        wp_norm=$(printf '%s' "$wp_state_uuid" | tr -d '-' | tr 'A-F' 'a-f')
        [ "$wp_norm" = "$wp_uuid" ] \
            || fail "the store uuid $wp_uuid is not the player's uuid $wp_state_uuid"
    fi
}

echo "== WP1: join ENABLE|MAIN_HAND to 77 — the held stack fills exact and the store file holds this player's line =="
ctrl tp 12.5 100 20.5 >/dev/null
ctrl wait 10 >/dev/null
ws_devices wp1_before
wp_holds_fresh
wp_from=$(wc_stack_energy)
echo "  fresh held stack reads $wp_from FE right after placing"
[ $((wp_from % 20000)) -eq 0 ] || fail "the fresh held stack reads $wp_from FE, not whole 20000 FE inserts"
say "fluxnetworks wireless 77 3"
ctrl wait 10 >/dev/null
ctrl messages 12 | jq -r '.chat[]' | grep -qx "Wireless charging set to network 77 mode 3." \
    || fail "the WP1 wireless command did not answer: $(ctrl messages 12 | jq -c .chat)"
wp_check_store 77 3
wp_full=$(wp_poll_full)
ctrl wait 40 >/dev/null
ws_devices wp1_after
wp1_gain=$((wp_full - 0))
wp1_lost=$((wp1_before_src - wp1_after_src))
wp1_settled_delta=$(( (wp1_after_plug + wp1_after_ctrl) - (wp1_before_plug + wp1_before_ctrl) ))
echo "  JOINED PERSISTED: held +$wp1_gain FE (to full); sourceJ lost $wp1_lost FE; settled plugJ+controllerJ delta $wp1_settled_delta FE"
[ "$wp1_lost" -eq $((wp1_gain + wp1_settled_delta)) ] \
    || fail "sourceJ lost $wp1_lost FE but the held stack gained $wp1_gain FE and the settled delta was $wp1_settled_delta FE"

echo "== WP2: relaunch the same world, NO wireless command — the loaded setting charges the fresh held stack to full again =="
ctrl quit >/dev/null 2>&1 || true
sleep 2
echo "  relaunched world $WORLD; issuing no wireless command from here"
launch
ctrl tp 12.5 100 20.5 >/dev/null
ctrl wait 10 >/dev/null
ctrl messages 20 | jq -e '[.chat[] | select(test("Wireless charging set"))] | length == 0' >/dev/null \
    || fail "a wireless command answer is already in chat after relaunch: $(ctrl messages 20 | jq -c .chat)"
ws_devices wp2_before
wp_holds_fresh
wp_from=$(wc_stack_energy)
echo "  fresh held stack reads $wp_from FE right after placing (gains before this read are whole inserts already counted in the full 2000000)"
[ $((wp_from % 20000)) -eq 0 ] || fail "the fresh held stack reads $wp_from FE, not whole 20000 FE inserts"
wp_full=$(wp_poll_full)
ctrl wait 40 >/dev/null
ws_devices wp2_after
wp2_gain=2000000
wp2_lost=$((wp2_before_src - wp2_after_src))
wp2_settled_delta=$(( (wp2_after_plug + wp2_after_ctrl) - (wp2_before_plug + wp2_before_ctrl) ))
echo "  RELAUNCHED CHARGED: held +$wp2_gain FE (0 -> full, no wireless command issued); sourceJ lost $wp2_lost FE; settled plugJ+controllerJ delta $wp2_settled_delta FE"
[ "$wp2_lost" -eq $((wp2_gain + wp2_settled_delta)) ] \
    || fail "sourceJ lost $wp2_lost FE but the held stack gained $wp2_gain FE and the settled delta was $wp2_settled_delta FE"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the setting to be forgotten after relaunch (this must fail)"
    [ "$wp2_gain" = 0 ] || fail "SELFTEST inverted-forgotten: the held stack gained $wp2_gain FE after relaunch with no wireless command, as it should"
fi
wp_check_store 77 3

echo "== WP3: a fresh world (never-configured profile) beside the same rig gains exactly 0 =="
ctrl quit >/dev/null 2>&1 || true
sleep 2
WORLD=FluxNetworksWPFresh
launch "$WORLD"
arena
place 8 100 20 fluxnetworks:herculean_flux_storage
place 9 100 20 fluxnetworks:flux_plug
place 11 100 20 fluxnetworks:flux_controller
join_network 8 100 20 10
join_network 9 100 20 77
join_network 11 100 20 77
set_energy 8 100 20 16000000
ctrl tp 12.5 100 20.5 >/dev/null
ws_devices wp3_before
wp_holds_fresh
wp_from=$(wc_stack_energy)
[ "$wp_from" = 0 ] || fail "the fresh held basic in the fresh world already holds $wp_from FE"
ctrl wait 80 >/dev/null
wp_after=$(wc_stack_energy)
ws_devices wp3_after
echo "  NEVER-CONFIGURED: held $wp_from -> $wp_after FE; sourceJ $wp3_before_src -> $wp3_after_src FE; plugJ $wp3_before_plug -> $wp3_after_plug FE; controllerJ $wp3_before_ctrl -> $wp3_after_ctrl FE"
[ "$wp_after" = 0 ] || fail "the never-configured held stack gained $wp_after FE"
[ "$wp3_after_src" = "$wp3_before_src" ] || fail "sourceJ moved in the never-configured world: $wp3_before_src -> $wp3_after_src FE"
[ "$wp3_after_plug" = "$wp3_before_plug" ] || fail "plugJ moved in the never-configured world"
[ "$wp3_after_ctrl" = "$wp3_before_ctrl" ] || fail "controllerJ moved in the never-configured world"
wp_fresh_file=$(wp_store_path)
[ ! -e "$wp_fresh_file" ] || fail "the fresh world has a store file that a never-configured profile never wrote: $(cat "$wp_fresh_file")"
echo "WIRELESSPERSIST: joined ENABLE|MAIN_HAND with the store holding exactly this player's 77/3 line, relaunching the same world charged a fresh held stack to full again with no wireless command issued and sourceJ's loss exact, and a fresh world's never-configured profile gained exactly 0 with no store file written"

# ---- slice 9: the block blacklist (`FluxConfig` `[blacklist]`) --------------------------------
# Seeded config (above): blockBlacklistStrings = [minecraft:stone,
# fluxnetworks:basic_flux_storage]. Upstream's gate is EnergyUtils.getConnector:
# a blacklisted block is no outside energy block for a plug (receive) or a
# point (send). BL1 puts a plug beside a full basic storage on another network
# (and beside a literal stone block) with a point wanting into an unlisted
# receiver: with the gate the plug gains exactly 0 and nothing moves; without
# it the plug pulls the basic's 20,000 FE/t and the receiver fills. BL2 is the
# control beside an unlisted herculean source: both sides move at exactly
# 120,000 FE/t over their own measured windows, and stopping the plug freezes
# the rig with FE conserved.
echo "== BL1: a plug beside a blacklisted basic storage (and stone) gains exactly 0 =="
ctrl tp 15.5 100 16.5 >/dev/null
ctrl wait 10 >/dev/null
place 14 100 16 fluxnetworks:basic_flux_storage
place 15 100 16 fluxnetworks:flux_plug
place 15 100 17 minecraft:stone
place 17 100 16 fluxnetworks:flux_point
place 18 100 16 fluxnetworks:herculean_flux_storage
join_network 14 100 16 30
join_network 15 100 16 31
join_network 17 100 16 31
join_network 18 100 16 32
load_energy 14 100 16 2000000
ctrl wait 80 >/dev/null
bl1_src=$(info 14 100 16); echo "  source1: $bl1_src"
bl1_plug=$(info 15 100 16); echo "  plug1: $bl1_plug"
bl1_rcv=$(info 18 100 16); echo "  receiver1: $bl1_rcv"
echo "  BLACKLISTED: source1 $(energy_of "$bl1_src") FE; plug1 $(energy_of "$bl1_plug") FE; receiver1 $(energy_of "$bl1_rcv") FE"
[ "$(energy_of "$bl1_src")" = 2000000 ] || fail "the blacklisted basic source moved: $bl1_src"
[ "$(energy_of "$bl1_plug")" = 0 ] || fail "the plug beside the blacklisted basic gained $(energy_of "$bl1_plug") FE: $bl1_plug"
[ "$(energy_of "$bl1_rcv")" = 0 ] || fail "the receiver filled past the blacklisted plug: $bl1_rcv"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the blacklisted plug to have gained FE (this must fail)"
    [ "$(energy_of "$bl1_plug")" != 0 ] || fail "SELFTEST inverted-blacklist: the plug beside the blacklisted basic gained exactly 0 FE, as it should"
fi

echo "== BL2: the control plug beside an unlisted herculean drains at exactly 120000 FE/t =="
ctrl tp 15.5 100 20.5 >/dev/null
ctrl wait 10 >/dev/null
place 14 100 20 fluxnetworks:herculean_flux_storage
place 15 100 20 fluxnetworks:flux_plug
place 17 100 20 fluxnetworks:flux_point
place 18 100 20 fluxnetworks:herculean_flux_storage
join_network 14 100 20 33
join_network 15 100 20 34
join_network 17 100 20 34
join_network 18 100 20 35
load_energy 14 100 20 16000000
ctrl wait 60 >/dev/null
bl2_src_b=$(info 14 100 20); bl2_rcv_b=$(info 18 100 20)
ctrl wait 12 >/dev/null
bl2_src_a=$(info 14 100 20); bl2_rcv_a=$(info 18 100 20)
bl2_src_loss=$(( $(energy_of "$bl2_src_b") - $(energy_of "$bl2_src_a") ))
bl2_src_dt=$(( $(time_of "$bl2_src_a") - $(time_of "$bl2_src_b") ))
bl2_rcv_gain=$(( $(energy_of "$bl2_rcv_a") - $(energy_of "$bl2_rcv_b") ))
bl2_rcv_dt=$(( $(time_of "$bl2_rcv_a") - $(time_of "$bl2_rcv_b") ))
echo "  CONTROL: source lost $bl2_src_loss FE in $bl2_src_dt ticks; receiver gained $bl2_rcv_gain FE in $bl2_rcv_dt ticks"
echo "    source before: $bl2_src_b"
echo "    source after:  $bl2_src_a"
echo "    receiver after: $bl2_rcv_a"
[ "$bl2_src_dt" -gt 0 ] || fail "the source window has no ticks: $bl2_src_b -> $bl2_src_a"
[ "$bl2_rcv_dt" -gt 0 ] || fail "the receiver window has no ticks: $bl2_rcv_b -> $bl2_rcv_a"
[ "$bl2_src_loss" -eq $((120000 * bl2_src_dt)) ] \
    || fail "the control source lost $bl2_src_loss FE in $bl2_src_dt ticks, not exactly 120000 FE/t"
[ "$bl2_rcv_gain" -eq $((120000 * bl2_rcv_dt)) ] \
    || fail "the control receiver gained $bl2_rcv_gain FE in $bl2_rcv_dt ticks, not exactly 120000 FE/t"
say "fluxnetworks network -1 15 100 20"
ctrl wait 10 >/dev/null
expect_info 15 100 20 "network none"
ctrl wait 20 >/dev/null
bl2_src_f=$(info 14 100 20); bl2_plug_f=$(info 15 100 20); bl2_point_f=$(info 17 100 20); bl2_rcv_f=$(info 18 100 20)
bl2_total=$(( $(energy_of "$bl2_src_f") + $(energy_of "$bl2_plug_f") + $(energy_of "$bl2_point_f") + $(energy_of "$bl2_rcv_f") ))
echo "  settled: source $(energy_of "$bl2_src_f") + plug $(energy_of "$bl2_plug_f") + point $(energy_of "$bl2_point_f") + receiver $(energy_of "$bl2_rcv_f") = $bl2_total FE"
[ "$bl2_total" = 16000000 ] || fail "the control rig conserved $bl2_total FE, expected 16000000"
echo "BLACKLIST: with minecraft:stone and fluxnetworks:basic_flux_storage on the block blacklist, the plug beside the full basic gained exactly 0 FE (source unmoved at 2000000, receiver 0) while the control plug beside an unlisted herculean drained its source and filled its receiver at exactly 120000 FE/t over both measured windows, FE conserved at 16000000"

# ---- slice 10: enableFluxRecipe gate + item blacklist, reloaded mid-run -----------------------
# The seeded config above ran enabled/unlisted through every leg so far.
# These phases rewrite the one registered file mid-run; the pin polls its
# mtime once a second and hands the new text to config_reloading, which
# re-parses [general] and [blacklist] together (Server.load() upstream).
# Each flip waits out the poll, and the leg's own behaviour is the proof
# the reload landed: a press that must stay inert, then work again; a
# held basic that must gain exactly 0 listed, then charge unlisted at
# the proved whole-insert rate with sourceJ's loss exact.
rewrite_server_config() { # ENABLE ITEMENTRIES [DEFAULTLIMIT] [CHUNKLOADING] [MAXPERPLAYER] [SUPERADMIN] [SUPERREQ]: whole-file rewrite + reload wait
    cat > "$XDG_CONFIG_HOME/fluxnetworks-server.toml" <<CFG
[networks]
maximumPerPlayer = ${5:--1}
enableSuperAdmin = ${6:-true}
superAdminRequiredPermission = ${7:-1}
[general]
enableFluxRecipe = $1
enableChunkLoading = ${4:-true}
[blacklist]
blockBlacklistStrings = ["minecraft:stone", "fluxnetworks:basic_flux_storage"]
itemBlackListStrings = [$2]
[energy]
defaultLimit = ${3:-800000}
CFG
    echo "  rewrote server config (enableFluxRecipe=$1 itemBlackListStrings=[$2] defaultLimit=${3:-800000} enableChunkLoading=${4:-true} maximumPerPlayer=${5:--1} enableSuperAdmin=${6:-true} superAdminRequiredPermission=${7:-1}): $(cat "$XDG_CONFIG_HOME/fluxnetworks-server.toml" | tr '\n' ' ')"
    sleep 3
    ctrl wait 60 >/dev/null
}

echo "== FR1: enableFluxRecipe=false reloaded mid-run — the bedrock press leaves the redstone and makes no dust =="
rewrite_server_config false '""'
stand_by 20 6
press_base 20 6 minecraft:bedrock
summon_redstone 20 6 8
fr_before_dust=$(dust)
echo "  before the click: redstone $(redstone_items 20 6) in the gap; dust $fr_before_dust"
click_obsidian 20 6
fr_left=$(redstone_items 20 6)
fr_after_dust=$(dust)
fr_gap=$(block_name 20 101 6)
echo "  after the click: redstone left $fr_left; obsidian at 20,102,6 is '$(block_name 20 102 6)'; gap '$fr_gap'; dust $fr_before_dust -> $fr_after_dust"
[ "$fr_left" = 8 ] || fail "enableFluxRecipe=false still consumed the redstone ($fr_left of 8 left)"
[ "$fr_after_dust" = "$fr_before_dust" ] || fail "a disabled press made flux dust ($fr_before_dust -> $fr_after_dust)"
[ "$(block_name 20 102 6)" = "minecraft:air" ] || fail "a disabled press cancelled the click anyway (the obsidian is still there)"
[ "$fr_gap" = "minecraft:air" ] || fail "a disabled press wrote '$fr_gap' into the gap"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the disabled press to have eaten the redstone (this must fail)"
    [ "$fr_left" != 8 ] || fail "SELFTEST inverted-fluxrecipe: the redstone survived a disabled press, as it should"
fi
clear_at 20 6

echo "== FR2: enableFluxRecipe restored true (mid-run again) — the same press works again =="
rewrite_server_config true '""'
stand_by 22 6
press_base 22 6 minecraft:bedrock
summon_redstone 22 6 8
fr2_before_dust=$(dust)
click_obsidian 22 6
fr2_left=$(redstone_items 22 6)
fr2_gap=$(block_name 22 101 6)
echo "  after the click: redstone left $fr2_left; obsidian at 22,102,6 is '$(block_name 22 102 6)'; gap '$fr2_gap'"
[ "$fr2_left" = 0 ] || fail "the re-enabled press did not consume its redstone ($fr2_left left)"
[ "$(block_name 22 102 6)" = "minecraft:air" ] || fail "the re-enabled press did not consume the obsidian"
case "$fr2_gap" in
    minecraft:cobblestone | minecraft:obsidian) ;;
    *) fail "the re-enabled press left '$fr2_gap' in the gap, not cobblestone or the obsidian" ;;
esac
collect 22 6
fr2_after_dust=$(dust)
echo "  dust $fr2_before_dust -> $fr2_after_dust"
[ $(( fr2_after_dust - fr2_before_dust )) -eq 8 ] || fail "the re-enabled press made $(( fr2_after_dust - fr2_before_dust )) flux dust, not 8"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the re-enabled press to have made no dust (this must fail)"
    [ $(( fr2_after_dust - fr2_before_dust )) -ne 8 ] || fail "SELFTEST inverted-fluxrecipe-restore: the re-enabled press made exactly 8 dust, as it should"
fi
echo "FLUXRECIPE: with enableFluxRecipe=false reloaded mid-run, the bedrock press left all 8 redstone in the gap, made no dust (parsed counts unchanged), mined the obsidian as an ordinary click and wrote nothing into the gap; restoring true mid-run made the same press consume its redstone and the obsidian and yield exactly 8 dust again"

echo "== IB1: fluxnetworks:basic_flux_storage on itemBlackListStrings (mid-run reload) — the joined held basic gains exactly 0 =="
rewrite_server_config true '"fluxnetworks:basic_flux_storage"'
ctrl tp 12.5 100 20.5 >/dev/null
ctrl wait 10 >/dev/null
ws_devices ib1_before
wp_holds_fresh
ib1_from=$(wc_stack_energy)
echo "  fresh held stack reads $ib1_from FE before joining"
[ "$ib1_from" = 0 ] || fail "the fresh held basic already holds $ib1_from FE before the item-blacklist leg"
say "fluxnetworks wireless 77 3"
ctrl wait 10 >/dev/null
ctrl messages 12 | jq -r '.chat[]' | grep -qx "Wireless charging set to network 77 mode 3." \
    || fail "the IB1 wireless command did not answer: $(ctrl messages 12 | jq -c .chat)"
ctrl wait 80 >/dev/null
ib1_after=$(wc_stack_energy)
ws_devices ib1_after
ib1_ctrl_line=$(info 11 100 20)
echo "  LISTED: held $ib1_from -> $ib1_after FE; sourceJ $ib1_before_src -> $ib1_after_src FE; plugJ $ib1_before_plug -> $ib1_after_plug FE; controllerJ $ib1_before_ctrl -> $ib1_after_ctrl FE"
echo "    controllerJ: $ib1_ctrl_line"
[ "$ib1_after" = 0 ] || fail "the item-blacklisted held basic gained $ib1_after FE beside the joined controller"
[ "$ib1_after_src" = "$ib1_before_src" ] || fail "sourceJ moved while the held basic was item-blacklisted: $ib1_before_src -> $ib1_after_src FE"
[ "$ib1_after_plug" = "$ib1_before_plug" ] || fail "plugJ moved while the held basic was item-blacklisted"
[ "$ib1_after_ctrl" = "$ib1_before_ctrl" ] || fail "controllerJ's buffer moved while the held basic was item-blacklisted"
case "$ib1_ctrl_line" in *"wants 0,"*) ;; *) fail "controllerJ still wants FE with the held basic item-blacklisted: $ib1_ctrl_line" ;; esac
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the item-blacklisted held basic to have gained FE (this must fail)"
    [ "$ib1_after" != 0 ] || fail "SELFTEST inverted-itemblacklist: the listed held basic gained exactly 0 FE, as it should"
fi

echo "== IB2: the item unlisted again (mid-run reload) — the same joined rig charges at the proved rate =="
# Freeze first, so nothing charges during the reload wait (a gain before
# the baseline read would vanish into the fresh-stack replace and skew
# the exact delta); the join is re-issued after the read, as in WC1.
wc_freeze
rewrite_server_config true '""'
ws_devices ib2_before
wp_holds_fresh
ib2_from=$(wc_stack_energy)
echo "  fresh held stack reads $ib2_from FE while wireless is off"
[ "$ib2_from" = 0 ] || fail "the fresh held basic already holds $ib2_from FE before the unlisted leg"
say "fluxnetworks wireless 77 3"
ctrl wait 10 >/dev/null
ctrl messages 12 | jq -r '.chat[]' | grep -qx "Wireless charging set to network 77 mode 3." \
    || fail "the IB2 wireless command did not answer: $(ctrl messages 12 | jq -c .chat)"
WC_FROM=$ib2_from
ib2_poll=$(wc_poll_gain)
echo "  held stack: $ib2_from -> $ib2_poll FE"
wc_freeze
ib2_after=$(wc_stack_energy)
ws_devices ib2_after
ib2_gain=$((ib2_after - ib2_from))
ib2_lost=$((ib2_before_src - ib2_after_src))
ib2_settled_delta=$(( (ib2_after_plug + ib2_after_ctrl) - (ib2_before_plug + ib2_before_ctrl) ))
echo "  UNLISTED: held +$ib2_gain FE; sourceJ lost $ib2_lost FE; settled plugJ+controllerJ delta $ib2_settled_delta FE"
[ "$ib2_gain" -gt 0 ] || fail "the unlisted held basic gained nothing after the item came off the blacklist"
[ $((ib2_gain % 20000)) -eq 0 ] || fail "the unlisted held basic gained $ib2_gain FE, not whole 20000 FE item inserts"
[ "$ib2_lost" -eq $((ib2_gain + ib2_settled_delta)) ] \
    || fail "sourceJ lost $ib2_lost FE but the unlisted stack gained $ib2_gain FE and the settled delta was $ib2_settled_delta FE"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the unlisted held basic to have gained nothing (this must fail)"
    [ "$ib2_gain" = 0 ] || fail "SELFTEST inverted-itemblacklist-restore: the unlisted held basic gained $ib2_gain FE, as it should"
fi
echo "ITEMBLACKLIST: with fluxnetworks:basic_flux_storage on itemBlackListStrings (reloaded mid-run), the joined controller's held basic gained exactly 0 FE (sourceJ/plugJ/controllerJ unmoved, wants 0, all parsed); removing it from the list (reloaded again) charged the same rig at the proved whole-20000-insert rate with sourceJ's loss exact"

# ---- slice 11: the [energy] defaultLimit seeded mid-run ------------------------------
# The config rewritten so far carries no [energy] key, so every device read
# the upstream defaultLimit 800000. EC0 parses that control on a fresh plug
# placed now; EC1 rewrites the one file with defaultLimit = 400000 and
# places a fresh plug *after* the reload (upstream's handler takes the
# current defaultLimit at construction): its parsed readout must say
# limit 400000 FE/t and a 400000 FE buffer exact. The transfer leg then
# runs gargantuan-to-gargantuan through that seeded plug and point, whose
# 400000 limits are the bottleneck under the gargantuan tier's 720000:
# both measured windows must carry exactly 400000 FE/t.
echo "== EC0: the unseeded fresh plug reads limit 800000 FE/t (control) =="
place 20 100 24 fluxnetworks:flux_plug
ec0_line=$(info 20 100 24)
echo "  control plug: $ec0_line"
[ "$(limit_of "$ec0_line")" = 800000 ] || fail "the unseeded fresh plug does not read limit 800000 FE/t: $ec0_line"
[ "$(capacity_of "$ec0_line")" = 800000 ] || fail "the unseeded fresh plug does not read an 800000 FE buffer: $ec0_line"

echo "== EC1: defaultLimit=400000 reloaded mid-run — a fresh plug reads limit 400000 FE/t exact =="
rewrite_server_config true '""' 400000
place 19 100 22 fluxnetworks:gargantuan_flux_storage
place 20 100 22 fluxnetworks:flux_plug
place 22 100 22 fluxnetworks:flux_point
place 23 100 22 fluxnetworks:gargantuan_flux_storage
set_energy 19 100 22 128000000
ec1_line=$(info 20 100 22)
echo "  fresh seeded plug: $ec1_line"
[ "$(limit_of "$ec1_line")" = 400000 ] || fail "a fresh plug after seeding defaultLimit=400000 does not read limit 400000 FE/t: $ec1_line"
[ "$(capacity_of "$ec1_line")" = 400000 ] || fail "a fresh plug after seeding defaultLimit=400000 does not read a 400000 FE buffer: $ec1_line"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the seeded fresh plug to still read limit 800000 FE/t (this must fail)"
    [ "$(limit_of "$ec1_line")" != 800000 ] || fail "SELFTEST inverted-energyconfig: the seeded fresh plug read limit 800000 FE/t, as it should"
fi

echo "== EC2: transfer through the seeded plug/point carries exactly 400000 FE/t on both windows =="
join_network 19 100 22 61
join_network 20 100 22 66
join_network 22 100 22 66
join_network 23 100 22 62
ctrl wait 40 >/dev/null
ec_before_src=$(info 19 100 22)
ec_after_src=$(info 19 100 22)
ec_before_rcv=$(info 23 100 22)
ec_after_rcv=$(info 23 100 22)
echo "  source before: $ec_before_src"
echo "  source after:  $ec_after_src"
echo "  receiver before: $ec_before_rcv"
echo "  receiver after:  $ec_after_rcv"
ec_src_ticks=$(( $(time_of "$ec_after_src") - $(time_of "$ec_before_src") ))
ec_moved=$(( $(energy_of "$ec_before_src") - $(energy_of "$ec_after_src") ))
ec_rcv_ticks=$(( $(time_of "$ec_after_rcv") - $(time_of "$ec_before_rcv") ))
ec_arrived=$(( $(energy_of "$ec_after_rcv") - $(energy_of "$ec_before_rcv") ))
echo "  seeded transfer: source -$ec_moved FE in $ec_src_ticks ticks; receiver +$ec_arrived FE in $ec_rcv_ticks ticks"
[ "$ec_src_ticks" -gt 0 ] || fail "the two seeded source reads have the same game time"
[ "$ec_rcv_ticks" -gt 0 ] || fail "the two seeded receiver reads have the same game time"
[ "$ec_moved" -gt 0 ] || fail "the seeded rig moved no energy from the source"
[ "$ec_arrived" -gt 0 ] || fail "the seeded rig did not fill the receiver"
[ "$ec_moved" -le $(( 400000 * ec_src_ticks )) ] || fail "seeded source moved $ec_moved FE in $ec_src_ticks ticks, faster than the seeded 400000 FE/t"
[ "$ec_moved" -ge $(( 400000 * (ec_src_ticks - 2) )) ] || fail "seeded source moved $ec_moved FE in $ec_src_ticks ticks, slower than the seeded 400000 FE/t"
[ "$ec_arrived" -le $(( 400000 * ec_rcv_ticks )) ] || fail "seeded receiver gained $ec_arrived FE in $ec_rcv_ticks ticks, faster than the seeded 400000 FE/t"
[ "$ec_arrived" -ge $(( 400000 * (ec_rcv_ticks - 2) )) ] || fail "seeded receiver gained $ec_arrived FE in $ec_rcv_ticks ticks, slower than the seeded 400000 FE/t"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the seeded transfer to have carried at the unseeded 800000 FE/t (this must fail)"
    [ "$ec_moved" -ne $(( 800000 * ec_src_ticks )) ] || fail "SELFTEST inverted-energyconfig-transfer: the seeded rig carried exactly 800000 FE/t, as it should"
fi
echo "ENERGYCONFIG: with defaultLimit=400000 reloaded mid-run, a fresh plug read limit 400000 FE/t and a 400000 FE buffer exact (parsed; the unseeded control fresh plug read 800000 exact before), and a gargantuan-to-gargantuan rig through that seeded plug and point carried exactly 400000 FE/t over both measured windows (source loss and receiver gain, parsed t= windows)"

# ---- slice 12: enableChunkLoading — a joined plug holds its chunk ---------------------------
# A whole rig in ONE far chunk (x 400-415, z 0-15): a herculean source, the
# joined plug, a joined point and a herculean receiver, all beside each other,
# so the plug's ticket holds the storages' chunk too (storages themselves
# never hold one, upstream's !isStorage()). The differential is an UNLINKED
# plug in another far chunk (x 496-511): with no ticket its chunk unloads
# once the player leaves render range, and /fluxnetworks info — a server-side
# read that refuses unloaded chunks — answers exactly "No Flux Networks
# device there." while the joined rig's plug still reads its device line
# (and keeps transferring) from the arena, hundreds of blocks away.
ch_line=""
ch_poll_loaded() { # X Y Z: poll info until a device line reads; CH_LINE holds it
    local tries=0
    CH_LINE=""
    while [ $tries -lt 8 ]; do
        CH_LINE=$(info "$1" "$2" "$3")
        case "$CH_LINE" in
            "Flux "*) return 0 ;;
        esac
        tries=$((tries + 1))
        ctrl wait 20 >/dev/null
    done
    return 0
}
ch_poll_unloaded() { # X Y Z: poll info until the no-device line reads; CH_LINE holds it
    local tries=0
    CH_LINE=""
    while [ $tries -lt 10 ]; do
        CH_LINE=$(info "$1" "$2" "$3")
        [ "$CH_LINE" = "No Flux Networks device there." ] && return 0
        tries=$((tries + 1))
        ctrl wait 20 >/dev/null
    done
    return 0
}

echo "== CH0: a joined rig in one far chunk and an unlinked off-rig plug in another =="
rewrite_server_config true '""' 800000 true
ctrl command "fill 400 99 0 415 99 15 minecraft:stone" >/dev/null
ctrl command "fill 400 100 0 415 110 15 minecraft:air" >/dev/null
ctrl tp 408.5 100 8.5 >/dev/null
ctrl wait 60 >/dev/null
place 401 100 0 fluxnetworks:herculean_flux_storage
place 402 100 0 fluxnetworks:flux_plug
place 404 100 0 fluxnetworks:flux_point
place 405 100 0 fluxnetworks:herculean_flux_storage
set_energy 401 100 0 16000000
join_network 401 100 0 88
join_network 402 100 0 88
# The point stays UNLINKED for now: with no point on network 88 nothing
# transfers, so the rig cannot saturate (16,000,000 FE at 120,000 FE/t is
# only ~134 ticks) while the harness travels to the off-rig and back.
# CH1 joins it from the arena, which also proves the far reads and writes
# both cross the distance. (First CH1 attempt recorded in the notes:
# the rig drained itself dry during the travel and the far window read
# source 0 / receiver 16000000 — conserved, but with nothing left to move.)
join_network 405 100 0 89
ctrl wait 40 >/dev/null
ctrl command "fill 496 99 0 511 99 15 minecraft:stone" >/dev/null
ctrl command "fill 496 100 0 511 110 15 minecraft:air" >/dev/null
ctrl tp 504.5 100 8.5 >/dev/null
ctrl wait 60 >/dev/null
place 501 100 0 fluxnetworks:herculean_flux_storage
place 502 100 0 fluxnetworks:flux_plug
set_energy 501 100 0 16000000
off0_line=$(info 502 100 0)
echo "  off-rig plug near: $off0_line"
[ "$(network_of "$off0_line")" = "none" ] || fail "the off-rig plug is not unlinked: $off0_line"
rig0_line=$(info 402 100 0)
echo "  rig plug near: $rig0_line"
[ "$(network_of "$rig0_line")" = "88" ] || fail "the rig plug is not joined to network 88 near: $rig0_line"

echo "== CH1: from the arena (out of render range) the joined rig stays loaded and works; the unlinked off-rig chunk unloads =="
ctrl tp 0.5 100 3.5 >/dev/null
ctrl wait 20 >/dev/null
ctrl wait 120 >/dev/null
ch_poll_loaded 402 100 0
ch1_plug="$CH_LINE"
echo "  joined plug from far: $ch1_plug"
case "$ch1_plug" in
    "Flux Plug at 402,100,0:"*) ;;
    *) fail "the joined plug did not read as a loaded device from far: $ch1_plug" ;;
esac
[ "$(network_of "$ch1_plug")" = "88" ] || fail "the far joined plug reads the wrong network: $ch1_plug"
join_network 404 100 0 88
ctrl wait 20 >/dev/null
ch1_src_before=$(info 401 100 0)
ch1_rcv_before=$(info 405 100 0)
ctrl wait 60 >/dev/null
ch1_src_after=$(info 401 100 0)
ch1_rcv_after=$(info 405 100 0)
echo "  source from far: $ch1_src_before -> $ch1_src_after"
echo "  receiver from far: $ch1_rcv_before -> $ch1_rcv_after"
ch1_src_ticks=$(( $(time_of "$ch1_src_after") - $(time_of "$ch1_src_before") ))
ch1_moved=$(( $(energy_of "$ch1_src_before") - $(energy_of "$ch1_src_after") ))
ch1_rcv_ticks=$(( $(time_of "$ch1_rcv_after") - $(time_of "$ch1_rcv_before") ))
ch1_arrived=$(( $(energy_of "$ch1_rcv_after") - $(energy_of "$ch1_rcv_before") ))
echo "  far transfer: source -$ch1_moved FE in $ch1_src_ticks ticks; receiver +$ch1_arrived FE in $ch1_rcv_ticks ticks"
[ "$ch1_moved" -gt 0 ] || fail "the far joined rig moved no energy from its source (its chunk is not ticking)"
[ "$ch1_arrived" -gt 0 ] || fail "the far joined rig delivered no energy to its receiver"
[ "$ch1_moved" -le $(( 120000 * ch1_src_ticks )) ] || fail "far source moved $ch1_moved FE in $ch1_src_ticks ticks, faster than the herculean 120000 FE/t"
[ "$ch1_moved" -ge $(( 120000 * (ch1_src_ticks - 2) )) ] || fail "far source moved $ch1_moved FE in $ch1_src_ticks ticks, slower than the herculean 120000 FE/t"
[ "$ch1_arrived" -le $(( 120000 * ch1_rcv_ticks )) ] || fail "far receiver gained $ch1_arrived FE in $ch1_rcv_ticks ticks, faster than 120000 FE/t"
[ "$ch1_arrived" -ge $(( 120000 * (ch1_rcv_ticks - 2) )) ] || fail "far receiver gained $ch1_arrived FE in $ch1_rcv_ticks ticks, slower than 120000 FE/t"
ch_poll_unloaded 502 100 0
ch1_off="$CH_LINE"
echo "  off-rig plug from far: $ch1_off"
[ "$ch1_off" = "No Flux Networks device there." ] || fail "the unlinked off-rig plug still reads as loaded from far: $ch1_off"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the joined plug to read as unloaded from far (this must fail)"
    [ "$ch1_plug" = "No Flux Networks device there." ] || fail "SELFTEST inverted-loaded-read: the joined plug still read loaded from far, as it should"
fi
echo "CHUNKLOADING: with enableChunkLoading=true reloaded, a joined plug 400 blocks away still read its exact device line (network 88, parsed) from the arena and its rig kept transferring at the herculean 120000 FE/t over both far windows, while the unlinked off-rig plug in another far chunk read exactly 'No Flux Networks device there.' (its chunk unloaded)"

echo "== CH2: enableChunkLoading=false reloaded mid-run releases the held chunk =="
rewrite_server_config true '""' 800000 false
ch_poll_unloaded 402 100 0
ch2_plug="$CH_LINE"
echo "  joined plug after the false reload: $ch2_plug"
[ "$ch2_plug" = "No Flux Networks device there." ] || fail "the released plug still reads as loaded after enableChunkLoading=false: $ch2_plug"
ch2_src=$(info 401 100 0)
echo "  rig source after the false reload: $ch2_src"
[ "$ch2_src" = "No Flux Networks device there." ] || fail "the rig source chunk did not unload after the release: $ch2_src"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the released plug to still read loaded (this must fail)"
    case "$ch2_plug" in
        "Flux "*) ;;
        *) fail "SELFTEST inverted-loaded-read-release: the released plug read unloaded, as it should" ;;
    esac
fi
echo "CHUNKLOADING-RELEASE: with enableChunkLoading=false reloaded mid-run, the held plug's ticket released at the next level pass and its whole chunk unloaded (plug and source both read exactly 'No Flux Networks device there.' parsed, from far)"

echo "== CH3: enableChunkLoading restored true re-holds the chunk =="
rewrite_server_config true '""' 800000 true
ctrl tp 408.5 100 8.5 >/dev/null
ctrl wait 60 >/dev/null
ch3_near=$(info 402 100 0)
echo "  joined plug near again: $ch3_near"
case "$ch3_near" in
    "Flux Plug at 402,100,0:"*) ;;
    *) fail "the rig plug did not read near after the restore: $ch3_near" ;;
esac
ctrl tp 0.5 100 3.5 >/dev/null
ctrl wait 20 >/dev/null
ctrl wait 120 >/dev/null
ch_poll_loaded 402 100 0
ch3_plug="$CH_LINE"
echo "  joined plug from far again: $ch3_plug"
case "$ch3_plug" in
    "Flux Plug at 402,100,0:"*) ;;
    *) fail "the restored joined plug did not stay loaded from far: $ch3_plug" ;;
esac
[ "$(network_of "$ch3_plug")" = "88" ] || fail "the restored far plug reads the wrong network: $ch3_plug"
ch3_off=$(info 502 100 0)
echo "  off-rig plug from far again: $ch3_off"
[ "$ch3_off" = "No Flux Networks device there." ] || fail "the off-rig plug read loaded again: $ch3_off"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the restored joined plug to read as unloaded from far (this must fail)"
    [ "$ch3_plug" = "No Flux Networks device there." ] || fail "SELFTEST inverted-loaded-read-restore: the restored plug still read loaded from far, as it should"
fi
echo "CHUNKLOADING-RESTORED: restoring enableChunkLoading=true mid-run re-held the joined plug's chunk (exact device line, network 88, from far again) while the unlinked off-rig chunk stayed unloaded exact"

echo "PASS: redstone between bedrock or a flux block and obsidian becomes flux dust on a left-click (a stone base is refused, an empty press does nothing, 576 redstone gives 512 dust and leaves a stack), all seven carried shaped recipes craft with their declared id and count and consume their ingredients (two wrong patterns stay empty), the two storage upgrades and six config wipes craft with their declared ids and counts and consume their ingredients (four wrong patterns stay empty), an unlinked network moved nothing; joined, the plug drained the source at 120,000 FE/t, the network carried it two blocks to the point, the point filled the receiver, FE was conserved, a point on another network carried nothing, a full receiver refused more, breaking a device keeps its energy/settings (loaded 1234567 FE on network 4242 restored exactly, empty plain, wipe kept energy, upgrade summed six carried basics, and a joined controller kept network 4242 config-only through break and place), a player holding a chargeable stack beside a joined controller gained whole item inserts exactly as the source lost them while a foreign-network controller beside them gained nothing, and wireless slot classes charged the non-selected hotbar, armor and off-hand stacks exactly while the selected stack gained nothing under HOT_BAR only, and the wireless setting persisted per world (store line parsed exact, relaunch charged again with no wireless command re-issued, a never-configured fresh-world profile gained exactly 0), and the block blacklist refused a listed basic storage beside a plug (plug gained exactly 0, source unmoved) while the unlisted control beside it drained and filled at exactly 120,000 FE/t with FE conserved, and the mid-run-reloaded config gates held in game (enableFluxRecipe=false left all 8 redstone in the gap and made no dust while restoring true made the press yield exactly 8 again, and basic_flux_storage on itemBlackListStrings held a joined basic at exactly 0 FE while unlisting it charged the same rig at the proved rate with sourceJ's loss exact, and the [energy] defaultLimit seeded mid-run made a fresh plug read limit 400000 FE/t exact (unseeded control 800000 parsed) while a gargantuan-to-gargantuan rig through it carried exactly 400000 FE/t over both measured windows), and enableChunkLoading held a joined plug's far chunk loaded and transferring at 120000 FE/t with the player out of render range while an unlinked off-rig chunk unloaded exact, released it on a mid-run false reload (exact no-device reads), and re-held it on restoring true, and the set-others superadmin branch held in game (a level-2 LAN guest refused unactivated at the cap and refused as a sub-level-3 source with the store byte-unchanged, set on by the level-3+ host by exact online name with its uuid store line at super_admin=1, joining past maximumPerPlayer=1 to read its network exact, and set off again by the console source)"
