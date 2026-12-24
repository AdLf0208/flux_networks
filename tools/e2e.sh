#!/usr/bin/env bash
# In-game check for Flux Networks (flat SDK package): one energy network, the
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
#   SELFTEST=<family>                     flips that family's assertion instead (the named
#                                         inversions, e.g. controller-surge-carry); the run
#                                         must FAIL with "(selftest: must fail)" in its message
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
# `<root>/resources/26.4.1`.
PORT=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$PORT/../.." && pwd)
SHARED=$(cd "$PORT/../_shared" 2>/dev/null && pwd || echo "$PORT/../_shared") # absent in the author repo (hosted runs set CTL)
CTL=${CTL:-$SHARED/bin/horizon-ee172b7/horizon-ctl}   # pin-matched shared ctl (slice 56 recut)
GAME=${GAME:-}
CONTROL_GAME=${CONTROL_GAME:-}
RES=${RES:-${HORIZON_RES:-$ROOT/resources/26.4.1}}
[ -d "$RES/assets" ] || RES=/home/adlf/Desktop/horizon/.local/horizon-client/26.4.1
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
# fail MSG: stop the run. Under SELFTEST=1 a family inversion's message carries the
# marker the hosted workflow greps for - "(selftest, must fail)" for the generic
# SELFTEST=1 inversion - so a non-zero exit elsewhere is retried, never accepted as
# the inverted leg (template-pipeline.yml, the Inverted SELFTEST step).
fail() {
    local msg="$*"
    case "$msg" in
        SELFTEST*)
            if [ "$SELFTEST" = 1 ]; then msg="$msg (selftest, must fail)"; fi
            ;;
    esac
    ctrl logs --lines 120 >&2 || true
    echo "FAIL: $msg" >&2
    exit 1
}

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
    # The floor carries a 4-block margin past the working area: a broken device's
    # drop ejects a few blocks and once landed past the old x=24 edge, on y=83
    # ground, where walking to it walked the player off the platform (run
    # 50460168819 died there and lost its carried basics).
    ctrl command "fill -12 99 -12 28 99 28 minecraft:stone" >/dev/null
    ctrl command "fill -12 100 -12 28 110 28 minecraft:air" >/dev/null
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
host_wait_count() { # LINE COUNT_BEFORE: wait until the host chat holds more, echo the final count
    local want=$1 before=$2 count=""
    for _ in $(seq 1 20); do
        count=$(host_line_count "$want")
        if [ "${count:-0}" -gt "$before" ]; then break; fi
        ctrl wait 4 >/dev/null
    done
    echo "${count:-0}"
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

# ---- slice 18: creation records — the cap counts owned creations ------------------------------
# Upstream's cap counts networks the creator OWNS (FluxNetworkData.java:112-124),
# persisted as records in the save. The port records a creation at a player's first
# assignment of an id (networks.tsv: <id>\t<owner|->). The guest (flag off again,
# owned {907,908} at cap 1) proves both halves below: joining the host-created 901
# is not a creation and is allowed past the cap with no new record; creating 910
# is refused exact with no record written and the device unchanged; then a
# superadmin creation of 910 is allowed past the cap and recorded to the guest.
nc_store_path() { echo "$SCRATCH/saves/$WORLD/horizon-mod-data/fluxnetworks/networks.tsv"; }
nc_owner_of() { awk -F'\t' -v id="$1" '$1==id {print $2}' "$(nc_store_path)"; }
nc_owned_count() { awk -F'\t' -v u="$1" '$2==u {n++} END {print n+0}' "$(nc_store_path)"; }

echo "== NC1: the guest joins the host-created 901 past its creation cap — not a creation =="
nc_file=$(nc_store_path)
[ -s "$nc_file" ] || fail "no network store file at $nc_file: $(find "$SCRATCH/saves" -name networks.tsv 2>/dev/null)"
echo "  network store file $nc_file:"
cat "$nc_file"
[ "$(head -1 "$nc_file")" = "# fluxnetworks networks v1" ] \
    || fail "the network store header is '$(head -1 "$nc_file")'"
nc_host_uuid=$(nc_owner_of 901)
echo "  record 901 owner (parsed): $nc_host_uuid"
[ -n "$nc_host_uuid" ] && [ "$nc_host_uuid" != "-" ] \
    || fail "network 901 has no owner record in the store: $(cat "$nc_file")"
[ "$(nc_owner_of 907)" = "$so_guest_uuid" ] \
    || fail "network 907's record is not owned by the guest $so_guest_uuid: $(cat "$nc_file")"
nc_guest_owned_b=$(nc_owned_count "$so_guest_uuid")
echo "  guest owned creations before: $nc_guest_owned_b"
[ "$nc_guest_owned_b" = 2 ] || fail "the guest does not own exactly {907,908} creations: $(cat "$nc_file")"
nc_sha_b=$(sha256sum "$nc_file" | cut -d' ' -f1)
gsay "fluxnetworks network 901 21 100 18"
guest_text "Network id set to 901."
so_b=$(info 21 100 18)
echo "  plug B after the guest joins existing 901: $so_b"
[ "$(network_of "$so_b")" = "901" ] || fail "the guest's join of existing 901 did not read 901: $so_b"
nc_sha_a=$(sha256sum "$nc_file" | cut -d' ' -f1)
[ "$nc_sha_a" = "$nc_sha_b" ] || fail "joining existing 901 wrote a creation record ($nc_sha_b -> $nc_sha_a): $(cat "$nc_file")"
[ "$(nc_owned_count "$so_guest_uuid")" = 2 ] || fail "joining 901 grew the guest's owned count: $(cat "$nc_file")"
gsay "fluxnetworks network 908 21 100 18"
guest_text "Network id set to 908."
echo "NETCREATE-JOIN-EXISTING: at maximumPerPlayer=1 with the guest owning {907,908} creations and its flag off, assigning plug B to the host-created 901 answered exact in guest chat and read 901 parsed, the networks store sha256 was byte-identical ($nc_sha_b, parsed file), the guest owned count stayed 2, and plug B then re-read 908 on its own record"

echo "== NC2: the capped guest's second creation (910) is refused exact; a superadmin creates past the cap =="
nc_sha_b=$(sha256sum "$nc_file" | cut -d' ' -f1)
nc_guest_owned_b=$(nc_owned_count "$so_guest_uuid")
gsay "fluxnetworks network 910 21 100 18"
guest_text "Network 910 refused: maximumPerPlayer 1 reached."
so_b=$(info 21 100 18)
echo "  plug B after the refused 910 creation: $so_b"
[ "$(network_of "$so_b")" = "908" ] || fail "the refused 910 creation moved plug B: $so_b"
nc_sha_a=$(sha256sum "$nc_file" | cut -d' ' -f1)
nc_guest_owned_a=$(nc_owned_count "$so_guest_uuid")
[ "$nc_sha_a" = "$nc_sha_b" ] || fail "the refused 910 creation wrote a record ($nc_sha_b -> $nc_sha_a): $(cat "$nc_file")"
[ -z "$(nc_owner_of 910)" ] || fail "network 910 has a record after the refusal: $(cat "$nc_file")"
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-created-count: guest owned count read $nc_guest_owned_b -> $nc_guest_owned_a and store sha256 $nc_sha_b -> $nc_sha_a on the refused creation (unchanged, as it should)"
fi
say "fluxnetworks superadmin Guest on"
guest_text "You are now a network super admin"
gsay "fluxnetworks network 910 21 100 18"
guest_text "Network id set to 910."
so_b=$(info 21 100 18)
echo "  plug B after the superadmin creation of 910: $so_b"
[ "$(network_of "$so_b")" = "910" ] || fail "the superadmin creation of 910 did not read 910: $so_b"
[ "$(nc_owner_of 910)" = "$so_guest_uuid" ] \
    || fail "network 910's record is not owned by the guest $so_guest_uuid: $(cat "$nc_file")"
[ "$(nc_owned_count "$so_guest_uuid")" = 3 ] || fail "the guest does not own exactly {907,908,910} after the superadmin creation: $(cat "$nc_file")"
echo "NETCREATE-CREATED: the capped guest's creation of 910 was refused with the exact reply in guest chat while plug B still read 908 parsed, the networks store sha256 was byte-identical and no 910 record existed (parsed); after the host set the guest superadmin on (exact reply in guest chat), the same assignment created 910 past the cap reading 910 exact, with record 910 owned by the guest uuid parsed in networks.tsv and its owned count at 3"

# ---- slice 31: the network security model ---------------------------------------------------
# Upstream: a network has an owner, members with an access level (OWNER,
# ADMIN, USER, BLOCKED) and a security level (PUBLIC, ENCRYPTED with a
# password, PRIVATE). `TileFluxDevice.canPlayerAccess` (device menu) and
# `Messages.java:395-430` (connecting a device) are the checks; here the
# /fluxnetworks device commands are the device menu. The guest is a
# level-2 op, so the dispatcher lets it run them - only the access check
# can refuse it. Upstream's default is PUBLIC (a stranger is USER), so
# the owner makes the network PRIVATE first, exactly as the GUI would.
host_text() { # LINE: waits for the exact reply in the host's own chat
    local want=$1 out
    for _ in $(seq 1 12); do
        out=$(ctrl messages 50)
        if jq -r '.chat[]' <<<"$out" | grep -qx "$want"; then
            echo "  host reply: $want"
            return
        fi
        ctrl wait 4 >/dev/null
    done
    fail "never saw the host reply '$want': $out"
}
guest_new_text() { # LINE COUNT_BEFORE: a NEW exact line beyond the count seen before
    local want=$1 before=$2 out count
    for _ in $(seq 1 12); do
        out=$(gctl messages 50)
        count=$(jq -r '.chat[]' <<<"$out" | awk -v w="$want" '$0==w {n++} END {print n+0}')
        if [ "${count:-0}" -gt "$before" ]; then
            echo "  guest reply: $want ($before -> $count)"
            return
        fi
        gctl wait 4 >/dev/null
    done
    fail "never saw a new guest reply '$want' (before $before): $out"
}
device_priority_of() { sed -nE 's/.*priority (-?[0-9]+),.*/\1/p' <<<"$1"; }
sec_store_path() { echo "$SCRATCH/saves/$WORLD/horizon-mod-data/fluxnetworks/security.tsv"; }
wait_store_flag() { # UUID WANT: poll the player store until that uuid's flag reads WANT
    # The off line is not unique in the guest window (earlier phases sent it),
    # so the chat wait could return on a stale line before the command ran;
    # the store file is the ground truth and is written before the reply.
    local uuid=$1 want=$2 got
    for _ in $(seq 1 30); do
        got=$(so_field "$uuid" 2)
        if [ "$got" = "$want" ]; then
            echo "  guest store flag: $got"
            return
        fi
        sleep 1
    done
    fail "the guest store flag never read $want: $(cat "$(sa_store_path)")"
}

echo "== SEC0: both super flags off, cap lifted (the guest's flag was set on in NC2) =="
rewrite_networks_config -1 true 1
say "fluxnetworks superadmin Guest off"
wait_store_flag "$so_guest_uuid" 0
echo "SECURITY-FLAGS-OFF: the guest's persisted super-admin flag was turned off by the host's command (polled in the player store until it parsed 0) so the next refusals cannot come from the bypass"

echo "== SEC1: the owner's private network refuses the guest on all four commands; state unchanged =="
place 23 100 18 fluxnetworks:herculean_flux_storage
say "fluxnetworks network 7001 23 100 18"
say "fluxnetworks energy 1234567 23 100 18"
say "fluxnetworks priority 33 23 100 18"
say "fluxnetworks security 7001 private"
host_text "Network 7001 security set to Private."
sec_before=$(info 23 100 18)
echo "  owner before: $sec_before"
[ "$(network_of "$sec_before")" = "7001" ] || fail "the owner's device is not on 7001: $sec_before"
[ "$(energy_of "$sec_before")" = 1234567 ] || fail "the owner's device lost its FE: $sec_before"
sec_pri_before=$(device_priority_of "$sec_before")
sec_denied=$(guest_line_count "Access denied: No permission")
echo "  guest 'Access denied' count before: $sec_denied"
gsay "fluxnetworks info 23 100 18"
guest_new_text "Access denied: No permission" "$sec_denied"
gsay "fluxnetworks priority 44 23 100 18"
guest_new_text "Access denied: No permission" "$((sec_denied + 1))"
gsay "fluxnetworks energy 2222 23 100 18"
guest_new_text "Access denied: No permission" "$((sec_denied + 2))"
gsay "fluxnetworks network 7001 23 100 18"
guest_new_text "Access denied: No permission" "$((sec_denied + 3))"
sec_after=$(info 23 100 18)
echo "  owner after: $sec_after"
[ "$(network_of "$sec_after")" = "7001" ] || fail "a refused command moved the owner's device: $sec_after"
[ "$(energy_of "$sec_after")" = 1234567 ] || fail "a refused command changed the owner's FE: $sec_after"
[ "$(device_priority_of "$sec_after")" = "$sec_pri_before" ] || fail "a refused command changed the owner's priority: $sec_after"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the guest's info to have been answered (this must fail)"
    [ "$sec_denied" != 0 ] || fail "SELFTEST inverted-security-refusal: the guest was refused on the owner's private network, as it should"
fi
echo "SECURITY-REFUSED: on the owner's PRIVATE network 7001 the level-2 LAN guest was refused on info, priority, energy and network (four new exact 'Access denied: No permission' lines in its own chat), while the owner's own info still answered and the device still parsed network 7001, 1234567 FE and the same priority"

echo "== SEC2: the owner grants membership; the guest's same command succeeds =="
say "fluxnetworks member 7001 Guest user"
host_text "Guest is now a member of network 7001 with user access."
[ "$(awk -F'\t' -v u="$so_guest_uuid" '$1==7001 {print $4}' "$(sec_store_path)")" = "$so_guest_uuid:2" ] \
    || fail "security.tsv does not hold the guest as USER on 7001: $(cat "$(sec_store_path)")"
gsay "fluxnetworks energy 2222 23 100 18"
guest_text "Energy set to 2222 FE."
sec_granted=$(info 23 100 18)
echo "  owner after the grant: $sec_granted"
[ "$(energy_of "$sec_granted")" = 2222 ] || fail "the guest's granted energy write did not land: $sec_granted"
# A USER may use but not edit: upstream checks edit permission first
# (`ServerFluxNetwork.changeMembership`:255-262), so the answer is the
# admin-access line. Promoted to ADMIN, the same set-admin attempt needs
# owner access.
gsay "fluxnetworks member 7001 Guest admin"
guest_text "The operation requires admin access to perform"
say "fluxnetworks member 7001 Guest admin"
host_text "Guest is now a member of network 7001 with admin access."
gsay "fluxnetworks member 7001 Guest admin"
guest_text "The operation requires owner access to perform"
say "fluxnetworks member 7001 Guest blocked"
host_text "Guest is now a member of network 7001 with blocked access."
sec_blocked=$(guest_line_count "Access denied: No permission")
gsay "fluxnetworks info 23 100 18"
guest_new_text "Access denied: No permission" "$sec_blocked"
say "fluxnetworks member 7001 Guest user"
host_text "Guest is now a member of network 7001 with user access."
echo "SECURITY-GRANTED: after the owner granted USER membership (host reply parsed, security.tsv line parsed uuid:2), the guest's energy command succeeded ('Energy set to 2222 FE.' in its chat, the device parsing 2222 FE); as a USER its set-admin attempt was refused 'The operation requires admin access to perform', as an ADMIN the same attempt was refused 'The operation requires owner access to perform', a BLOCKED membership refused it again, and USER restored"

echo "== PW1: an encrypted network needs its password to connect a device =="
place 24 100 22 fluxnetworks:basic_flux_storage
say "fluxnetworks network 7002 24 100 22"
say "fluxnetworks security 7002 encrypted hunter2"
host_text "Network 7002 security set to Encrypted."
gsay "fluxnetworks network 7002 21 100 18"
guest_text "Network 7002 requires a password."
gsay "fluxnetworks network 7002 21 100 18 wrongpass"
guest_text "The password is invalid"
gsay "fluxnetworks network 7002 21 100 18 hunter2"
guest_text "Network id set to 7002."
pw_b=$(info 21 100 18)
echo "  plug B after the password join: $pw_b"
[ "$(network_of "$pw_b")" = "7002" ] || fail "the password join did not put plug B on 7002: $pw_b"
echo "PASSWORD-JOIN: on the owner's ENCRYPTED network 7002 a guest's device join without a password was answered 'Network 7002 requires a password.', with a wrong one 'The password is invalid', and with the right one it succeeded ('Network id set to 7002.'), the owner parsing plug B on 7002"

gctl quit >/dev/null 2>&1 || true
ctrl lan close >/dev/null 2>&1 || true
sleep 2
rewrite_networks_config -1 true 1

# ---- slice 46: the security records persist across a world relaunch --------------------------
# Slice 31's coverage row read "password persistence across a relaunch | unit-tested | the
# store round-trip; no relaunch leg". `security.tsv` (a network's level, password and members)
# loads at server_started and flushes at close (src/lib.rs, the world-data route); this leg is
# the relaunch. The state is the one SEC2/PW1 left: 7001 PRIVATE with the LAN guest USER,
# 7002 ENCRYPTED with hunter2 and owned by the host (PW1 joins 24,100,22 as the host before the
# guest's password join). After relaunching the SAME world and the LAN guest, with NO security
# or member command re-issued:
#   SP0  both store records parse and the file hashes;
#   SP1  the guest's info on the 7001 device still answers (its USER record was loaded);
#   SP2  the guest's join of 7002 on an unlinked plug asks the password, refuses a wrong one
#        and accepts hunter2 (the level and the password were loaded);
#   SP3  the same connection with its 7001 record removed (a recordless guest: what a fresh
#        player is) is still refused, so SP1 is the membership, not a lost security level.
# A SELFTEST=security-persist inversion flips SP1's post-relaunch membership read.
secp_field() { awk -F'\t' -v n="$1" -v f="$2" '$1==n {print $f}' "$(sec_store_path)"; }
secp_guest_info() { # X Y Z: the guest's info line (or its refusal), a fresh reply only
    # The messages array is newest-first, so the newest matching line is head -1
    # (the host's own info() helper does the same).
    local out line before
    before=$(gctl messages 40 | jq -r '.chat[]' | grep -E " at $1,$2,$3:|Access denied|No Flux Networks device" | head -1)
    gsay "fluxnetworks info $1 $2 $3"
    for _ in $(seq 1 25); do
        gctl wait 4 >/dev/null
        out=$(gctl messages 40)
        line=$(jq -r '.chat[]' <<<"$out" | grep -E " at $1,$2,$3:|Access denied|No Flux Networks device" | head -1)
        if [ -n "$line" ] && [ "$line" != "$before" ]; then
            echo "$line"
            return
        fi
    done
    echo "NO-INFO $(jq -c '.chat' <<<"$out")"
}

echo "== SP0: the security store holds the SEC2/PW1 state; both records parse =="
[ -s "$(sec_store_path)" ] \
    || fail "no security store at $(sec_store_path): $(find "$SCRATCH/saves" -name security.tsv 2>/dev/null)"
echo "  security store before the relaunch:"
cat "$(sec_store_path)"
[ "$(head -1 "$(sec_store_path)")" = "# fluxnetworks security v1" ] \
    || fail "the security store header is '$(head -1 "$(sec_store_path)")'"
[ "$(secp_field 7001 2)" = 2 ] \
    || fail "network 7001's stored level is '$(secp_field 7001 2)', expected 2 (private)"
case ",$(secp_field 7001 4)," in
    *",$so_guest_uuid:2,"*) echo "  store: 7001 private, guest $so_guest_uuid user" ;;
    *) fail "network 7001's members are '$(secp_field 7001 4)', expected the guest $so_guest_uuid at user (2)" ;;
esac
[ "$(secp_field 7002 2)" = 1 ] \
    || fail "network 7002's stored level is '$(secp_field 7002 2)', expected 1 (encrypted)"
[ "$(secp_field 7002 3)" = hunter2 ] \
    || fail "network 7002's stored password is '$(secp_field 7002 3)', expected hunter2"
secp_sha_b=$(sha256sum "$(sec_store_path)" | cut -d' ' -f1)
echo "  store sha256 before the relaunch: $secp_sha_b"

echo "== SP1: relaunch the same world and the LAN guest; NO security or member command re-issued =="
ctrl quit >/dev/null 2>&1 || true
sleep 2
echo "  relaunched world $WORLD; issuing no security or member command from here"
launch
ctrl tp 22.5 100 18.5 >/dev/null
ctrl wait 20 >/dev/null
ctrl messages 20 | jq -e '[.chat[] | select(test("security set to|is now a member of network|is no longer a member of network"))] | length == 0' >/dev/null \
    || fail "a security or member command answer is already in the host chat after the relaunch: $(ctrl messages 20 | jq -c .chat)"
secp_sha_a=$(sha256sum "$(sec_store_path)" | cut -d' ' -f1)
echo "  store sha256 after the relaunch: $secp_sha_a"
[ "$secp_sha_a" = "$secp_sha_b" ] \
    || fail "the security store changed across the relaunch ($secp_sha_b -> $secp_sha_a): $(cat "$(sec_store_path)")"
secp_lan=$(ctrl lan open 0 commands)
SECP_PORT=$(jq -r '.port // empty' <<<"$secp_lan")
echo "  lan open: $secp_lan"
[ -n "$SECP_PORT" ] || fail "the host did not reopen its world to LAN: $secp_lan"
rm -f "$GSOCK"
HORIZON_HOME=$SCRATCH/guest "$CTL" --socket "$GSOCK" launch \
    --game "$GAME" --headless --resources "$RES" --no-pause >/dev/null
sleep 3
gctl connect "127.0.0.1:$SECP_PORT" Guest >/dev/null
secp_joined=false
for _ in $(seq 1 30); do
    if [ "$(gctl status 2>/dev/null | jq -r '.server.joined // false')" = true ] \
        && [ "$(gctl status 2>/dev/null | jq -r '.server.loaded // false')" = true ]; then
        secp_joined=true
        break
    fi
    sleep 2
done
[ "$secp_joined" = true ] || fail "the LAN guest never rejoined the host world after the relaunch"
echo "  guest rejoined as Guest (its 7001 record names $so_guest_uuid)"

echo "== SP2: the guest's info on the 7001 device still answers - its USER record was loaded =="
secp_info=$(secp_guest_info 23 100 18)
echo "  guest info on 7001 after the relaunch: $secp_info"
case "$secp_info" in
    *" at 23,100,18:"*) ;;
    *) fail "the guest's post-relaunch info is not a device line: $secp_info" ;;
esac
[ "$(network_of "$secp_info")" = 7001 ] \
    || fail "the guest's post-relaunch info did not parse the owner's device on 7001: $secp_info"
[ "$(energy_of "$secp_info")" = 2222 ] \
    || fail "the guest's post-relaunch info did not parse the device's 2222 FE: $secp_info"
if [ "$SELFTEST" = "security-persist" ]; then
    echo "  SELFTEST(security-persist): expecting the post-relaunch membership read to be refused (this must fail)"
    case "$secp_info" in
        *"Access denied"*) ;;
        *) fail "SELFTEST inverted-security-persist: the guest's info answered on the owner's private 7001 after the relaunch, as it should (selftest: must fail)" ;;
    esac
fi
echo "SECURITY-PERSISTED: after relaunching the same world and the LAN guest with no security or member command re-issued, the guest's info on the owner's PRIVATE 7001 device answered again (parsed network 7001, 2222 FE) - its USER record was loaded from security.tsv - while the store sha256 was unchanged ($secp_sha_b)"

echo "== SP2b: the guest's join of 7002 asks the loaded password: required, invalid, accepted =="
place 0 120 0 fluxnetworks:flux_plug
secp_pw_b=$(guest_line_count "Network 7002 requires a password.")
gsay "fluxnetworks network 7002 0 120 0"
guest_new_text "Network 7002 requires a password." "$secp_pw_b"
secp_bad_b=$(guest_line_count "The password is invalid")
gsay "fluxnetworks network 7002 0 120 0 wrongpass"
guest_new_text "The password is invalid" "$secp_bad_b"
secp_ok_b=$(guest_line_count "Network id set to 7002.")
gsay "fluxnetworks network 7002 0 120 0 hunter2"
guest_new_text "Network id set to 7002." "$secp_ok_b"
secp_plug=$(info 0 120 0)
echo "  plug at 0,120,0 after the password join: $secp_plug"
[ "$(network_of "$secp_plug")" = 7002 ] \
    || fail "the password join did not put the plug on 7002: $secp_plug"
echo "PASSWORD-PERSISTED: after the relaunch the guest's join of the ENCRYPTED 7002 on an unlinked plug was answered 'Network 7002 requires a password.' with none, 'The password is invalid' with a wrong one, and 'Network id set to 7002.' with hunter2, the plug parsing 7002"

echo "== SP3: a recordless guest is still refused on 7001; USER restored =="
say "fluxnetworks member 7001 Guest remove"
host_text "Guest is no longer a member of network 7001."
secp_denied_b=$(guest_line_count "Access denied: No permission")
gsay "fluxnetworks info 23 100 18"
guest_new_text "Access denied: No permission" "$secp_denied_b"
say "fluxnetworks member 7001 Guest user"
host_text "Guest is now a member of network 7001 with user access."
secp_restored=$(secp_guest_info 23 100 18)
echo "  guest info after USER was restored: $secp_restored"
case "$secp_restored" in
    *" at 23,100,18:"*) ;;
    *) fail "the restored USER record did not answer the 7001 info again: $secp_restored" ;;
esac
[ "$(network_of "$secp_restored")" = 7001 ] \
    || fail "the restored USER record did not answer the 7001 info again: $secp_restored"
echo "SECURITY-FRESH-REFUSED: with its 7001 record removed (the access a fresh player has) the guest's info was refused with a new exact 'Access denied: No permission' line, and after the owner restored USER the same info answered 7001 again"

# ---- the device owner on a joined device (slice 31's coverage row) ---------------------------
# Upstream `TileFluxDevice.canPlayerAccess` (:397-405): an unlinked device is unprotected;
# otherwise the DEVICE OWNER (the player who placed it, `FluxDeviceBlock.setPlacedBy`) or the
# network's access decides. The placement hook is `ItemPart::on_block_placed_by` at 7ec3f5b.
# The LAN guest places a plug (it becomes the device owner), joins it to the owner's PRIVATE
# 7001 while it still holds USER, the owner blocks it, and:
#   OW1  the placement saved the guest's uuid on the block entity (player_uuid);
#   OW2  the blocked guest's info on its own device still answers (device owner) while the
#        SAME guest is refused on a 7001 device it does not own, and the owner's info on the
#        guest's device answers too (network owner);
#   OW3  a third, recordless player is refused.
# A SELFTEST=device-owner inversion flips OW2's guest read.
ow_block_name() { ctrl block "$1" "$2" "$3" | jq -r '.name // .block // empty'; }
ow_data_get() { # X Y Z PATH: a fresh /data get block reply, the info() pattern
    local before out line
    before=$(ctrl messages 30 | jq -r '.chat[]' | grep -E 'has the following block data' | head -1)
    ctrl command "data get block $1 $2 $3 $4" >/dev/null
    for _ in $(seq 1 12); do
        ctrl wait 4 >/dev/null
        out=$(ctrl messages 30)
        line=$(jq -r '.chat[]' <<<"$out" | grep -E 'has the following block data' | head -1)
        if [ -n "$line" ] && [ "$line" != "$before" ]; then
            echo "$line"
            return
        fi
    done
    echo "NO-DATA $(jq -c .chat <<<"$out")"
}
ow_place_owned() { # ITEM X Y Z: the guest player-places ITEM at an empty arena cell
    local item=$1 x=$2 y=$3 z=$4 reply=""
    gctl close >/dev/null 2>&1 || true
    gctl command "tp @s $(($x - 2)).5 100 $z.5" >/dev/null
    gctl wait 8 >/dev/null
    gctl command "item replace entity @s hotbar.0 with $item 1" >/dev/null
    gctl wait 4 >/dev/null
    gctl select 1 >/dev/null 2>&1 || true
    gctl wait 4 >/dev/null
    [ "$(gctl inventory | jq -r '.held.item // empty')" = "$item" ] \
        || fail "the guest does not hold $item before placing: $(gctl inventory | jq -c '{hotbar,held}')"
    gctl look-at-block "$x" $((y - 1)) "$z" up >/dev/null 2>&1 || true
    gctl wait 2 >/dev/null
    reply=$(gctl place "$x" "$y" "$z" --item "$item" 2>&1 || true)
    gctl wait 8 >/dev/null
    [ "$(ow_block_name "$x" "$y" "$z")" = "$item" ] \
        || fail "the guest did not place $item at $x,$y,$z (reads '$(ow_block_name "$x" "$y" "$z")'): $reply"
}

echo "== OW1: the LAN guest places a plug; its uuid is saved as the device owner =="
ow_place_owned fluxnetworks:flux_plug 26 100 26
ow_saved=$(ow_data_get 26 100 26 player_uuid)
echo "  saved owner: $ow_saved"
case "$ow_saved" in
    *"$so_guest_uuid"*) ;;
    *) fail "the placed plug's saved player_uuid is not the guest's $so_guest_uuid: $ow_saved" ;;
esac
ow_join_b=$(guest_line_count "Network id set to 7001.")
gsay "fluxnetworks network 7001 26 100 26"
guest_new_text "Network id set to 7001." "$ow_join_b"
ow_joined=$(info 26 100 26)
echo "  plug after the guest's join: $ow_joined"
[ "$(network_of "$ow_joined")" = 7001 ] \
    || fail "the guest's join did not put its plug on 7001: $ow_joined"
echo "DEVICE-OWNER-SAVED: the LAN guest's player placement saved its uuid as the plug's player_uuid (parsed from the block entity) and the guest joined it to 7001"

echo "== OW2: the owner blocks the guest; the guest's info on its own device still answers =="
say "fluxnetworks member 7001 Guest blocked"
for _ in $(seq 1 12); do
    case ",$(secp_field 7001 4)," in *",$so_guest_uuid:3,"*) break ;; esac
    ctrl wait 4 >/dev/null
done
case ",$(secp_field 7001 4)," in
    *",$so_guest_uuid:3,"*) echo "  guest BLOCKED on 7001 (store parsed)" ;;
    *) fail "the guest's BLOCKED record never reached security.tsv: $(cat "$(sec_store_path)")" ;;
esac
ow_guest_info=$(secp_guest_info 26 100 26)
echo "  blocked guest info on its own device: $ow_guest_info"
case "$ow_guest_info" in
    *" at 26,100,26:"*) ;;
    *) fail "the device owner's info was refused after the block: $ow_guest_info" ;;
esac
[ "$(network_of "$ow_guest_info")" = 7001 ] \
    || fail "the device owner's info did not parse 7001: $ow_guest_info"
if [ "$SELFTEST" = "device-owner" ]; then
    echo "  SELFTEST(device-owner): expecting the guest's post-join read to be refused (this must fail)"
    case "$ow_guest_info" in
        *"Access denied"*) ;;
        *) fail "SELFTEST inverted-device-owner: the guest's info answered on a device it owns after it was blocked, as it should (selftest: must fail)" ;;
    esac
fi
ow_other_info=$(secp_guest_info 23 100 18)
echo "  same blocked guest on a device it does not own: $ow_other_info"
case "$ow_other_info" in
    *"Access denied"*) ;;
    *) fail "the blocked guest was not refused on a 7001 device it does not own: $ow_other_info" ;;
esac
ow_owner_info=$(info 26 100 26)
echo "  owner info on the same device: $ow_owner_info"
case "$ow_owner_info" in
    *" at 26,100,26:"*) ;;
    *) fail "the network owner's info did not answer on the guest's device: $ow_owner_info" ;;
esac
ctrl tp 28.5 100 26.5 >/dev/null
ctrl look-at-block 26 100 26 up >/dev/null 2>&1 || true
ctrl wait 10 >/dev/null
ctrl screenshot "${SHOT_DIR:-$SCRATCH}/device-owner.png" >/dev/null 2>&1 || true
say "fluxnetworks member 7001 Guest user"
for _ in $(seq 1 12); do
    case ",$(secp_field 7001 4)," in *",$so_guest_uuid:2,"*) break ;; esac
    ctrl wait 4 >/dev/null
done
case ",$(secp_field 7001 4)," in
    *",$so_guest_uuid:2,"*) echo "  guest USER restored (store parsed)" ;;
    *) fail "the guest's USER record was not restored: $(cat "$(sec_store_path)")" ;;
esac
echo "DEVICE-OWNER-INFO: on the guest's own plug (on the owner's PRIVATE 7001) the BLOCKED guest's info still answered (parsed 7001) while the same guest was refused on a 7001 device it does not own, and the owner's info answered too"

# ---- the join re-sets the device owner (slice 47's next-slice line) ---------------------------
# Upstream `Messages.onTileNetwork` (`:396-427`): after the device and the target
# network's access checks, a join to a VALID network re-sets the device owner to
# the joining player (`e.setOwnerUUID(p.getUUID())`, `:421`) - unless the device
# is already on that network (upstream's early return). OW proved the placement
# owner; this proves the join's. The Guest session is still connected here.
#   DJ1  the guest places a plug (owner guest), the HOST joins it to 7001, and the
#        saved player_uuid parses as the host's (the join re-set it);
#   DJ2  the owner blocks the guest on 7001: the guest's info is now REFUSED (it
#        is neither the device owner nor allowed by the network) while the
#        host's info answers (device owner and network owner).
# A SELFTEST=device-owner-join inversion flips DJ2's guest refusal.

echo "== DJ1: the host's join of the guest-placed plug re-sets its saved owner to the host =="
ow_place_owned fluxnetworks:flux_plug 26 100 8
dj_before=$(ow_data_get 26 100 8 player_uuid)
echo "  saved owner before the host's join: $dj_before"
case "$dj_before" in
    *"$so_guest_uuid"*) ;;
    *) fail "the guest-placed plug's saved player_uuid is not the guest's $so_guest_uuid: $dj_before" ;;
esac
dj_host_uuid=$(nc_owner_of 7001)
echo "  network 7001 owner (parsed networks store): $dj_host_uuid"
[ -n "$dj_host_uuid" ] && [ "$dj_host_uuid" != "-" ] \
    || fail "network 7001 has no owner record in the store: $(cat "$(nc_store_path)")"
say "fluxnetworks network 7001 26 100 8"
dj_after=""
for _ in $(seq 1 25); do
    ctrl wait 4 >/dev/null
    dj_after=$(ow_data_get 26 100 8 player_uuid)
    case "$dj_after" in *"$dj_host_uuid"*) break ;; esac
done
echo "  saved owner after the host's join: $dj_after"
case "$dj_after" in
    *"$dj_host_uuid"*) ;;
    *) fail "the join did not re-set the plug's saved owner to the joining host $dj_host_uuid: $dj_after" ;;
esac
dj_joined=$(info 26 100 8)
echo "  plug after the host's join: $dj_joined"
[ "$(network_of "$dj_joined")" = 7001 ] \
    || fail "the host's join did not put the plug on 7001: $dj_joined"
echo "DEVICE-OWNER-JOIN-SAVED: the host's join of the guest-placed plug re-saved player_uuid as the joining host's uuid (parsed from the block entity), so the join, not only the placement, sets the device owner"

echo "== DJ2: the owner blocks the guest; the guest's info is now refused =="
say "fluxnetworks member 7001 Guest blocked"
for _ in $(seq 1 12); do
    case ",$(secp_field 7001 4)," in *",$so_guest_uuid:3,"*) break ;; esac
    ctrl wait 4 >/dev/null
done
case ",$(secp_field 7001 4)," in
    *",$so_guest_uuid:3,"*) echo "  guest BLOCKED on 7001 (store parsed)" ;;
    *) fail "the guest's BLOCKED record never reached security.tsv: $(cat "$(sec_store_path)")" ;;
esac
dj_guest_info=$(secp_guest_info 26 100 8)
echo "  blocked guest info on the host-owned device: $dj_guest_info"
case "$dj_guest_info" in
    *"Access denied"*) ;;
    *) fail "the guest still read the device after the join moved its owner to the host: $dj_guest_info" ;;
esac
if [ "$SELFTEST" = "device-owner-join" ]; then
    echo "  SELFTEST(device-owner-join): expecting the guest's post-join read to answer (this must fail)"
    case "$dj_guest_info" in
        *"Access denied"*) fail "SELFTEST inverted-device-owner-join: the guest's info was refused on a device whose join re-owned it to the host, as it should (selftest: must fail)" ;;
        *) ;;
    esac
fi
dj_host_info=$(info 26 100 8)
echo "  host info on the same device: $dj_host_info"
case "$dj_host_info" in
    *" at 26,100,8:"*) ;;
    *) fail "the host's info did not answer on the device it now owns: $dj_host_info" ;;
esac
ctrl tp 24.5 100 8.5 >/dev/null
ctrl look-at-block 26 100 8 up >/dev/null 2>&1 || true
ctrl wait 10 >/dev/null
ctrl screenshot "${SHOT_DIR:-$SCRATCH}/device-owner-join.png" >/dev/null 2>&1 || true
say "fluxnetworks member 7001 Guest user"
for _ in $(seq 1 12); do
    case ",$(secp_field 7001 4)," in *",$so_guest_uuid:2,"*) break ;; esac
    ctrl wait 4 >/dev/null
done
case ",$(secp_field 7001 4)," in
    *",$so_guest_uuid:2,"*) echo "  guest USER restored (store parsed)" ;;
    *) fail "the guest's USER record was not restored: $(cat "$(sec_store_path)")" ;;
esac
echo "DEVICE-OWNER-JOIN-REFUSED: after the host's join took the device owner, the blocked guest's info was refused with 'Access denied: No permission' while the host's info on the same device answered"

echo "== OW3: a third, recordless player is refused =="
gctl quit >/dev/null 2>&1 || true
sleep 2
rm -f "$GSOCK"
HORIZON_HOME=$SCRATCH/third "$CTL" --socket "$GSOCK" launch \
    --game "$GAME" --headless --resources "$RES" --no-pause >/dev/null
sleep 3
gctl connect "127.0.0.1:$SECP_PORT" Stranger >/dev/null
ow_third_joined=false
for _ in $(seq 1 30); do
    if [ "$(gctl status 2>/dev/null | jq -r '.server.joined // false')" = true ] \
        && [ "$(gctl status 2>/dev/null | jq -r '.server.loaded // false')" = true ]; then
        ow_third_joined=true
        break
    fi
    sleep 2
done
[ "$ow_third_joined" = true ] || fail "the third player never joined the host world"
gsay "fluxnetworks info 26 100 26"
guest_text "Access denied: No permission"
echo "DEVICE-OWNER-THIRD-REFUSED: a third player with no record was refused on the guest-owned 7001 device"
gctl quit >/dev/null 2>&1 || true

ctrl command "setblock 0 120 0 minecraft:air" >/dev/null
gctl quit >/dev/null 2>&1 || true
ctrl lan close >/dev/null 2>&1 || true
sleep 2

# ---- slice 2: "creating flux" ---------------------------------------------------------------
# Upstream's `EventHandler.onPlayerInteract`: an obsidian block with a bedrock (or flux-block)
# base two blocks below it, redstone items lying in the block between, and a left-click on the
# obsidian. The click is cancelled: the obsidian is spent, the redstone becomes one flux dust
# per item (at most 512), and the gap becomes cobblestone or the obsidian that slid down.

block_name() { ctrl block "$1" "$2" "$3" | jq -r '.name // .block // empty'; }
full_state() { ctrl block "$1" "$2" "$3" | jq -r '.state // "unknown"'; }
prop_of() { echo "$1" | grep -o "$2=[a-z]*" | head -1 | cut -d= -f2 || true; }
wl_place() { # ITEM X Y Z: player-place from the hotbar (the placement hook fires)
    local item=$1 x=$2 y=$3 z=$4 reply=""
    ctrl close >/dev/null 2>&1 || true
    ctrl tp "$(($x - 2)).5" 100 "$z.5" >/dev/null
    ctrl wait 6 >/dev/null
    ctrl look-at-block "$x" $((y - 1)) "$z" up >/dev/null 2>&1 || true
    ctrl wait 2 >/dev/null
    reply=$(ctrl place "$x" "$y" "$z" --item "$item" 2>&1 || true)
    ctrl wait 8 >/dev/null
    [ "$(block_name "$x" "$y" "$z")" = "$item" ] \
        || fail "the $item did not player-place at $x,$y,$z (reads '$(block_name "$x" "$y" "$z")'): $reply"
}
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

# ---- slice 27: the controller's network statistics -----------------------------------------
# Upstream's NetworkStatistics is per network, refreshed on its tick: the
# average FE/t received by plugs and sent by points, the member counts and the
# summed buffers/stored energy. The controller is the readout surface (its GUI
# statistics tab upstream; the info line's columns here). The figures are
# compared with an independently measured window of the same rig, and a second
# network's controller is the differential.
stat_field() { sed -nE "s/.* $1=([0-9]+).*/\1/p" <<<"$2"; }
near() { local d=$(( $1 - $2 )); [ $d -ge 0 ] || d=$(( -d )); [ $d -le $3 ]; }

echo "== controller statistics: one network's transfer window =="
place 2 100 2 fluxnetworks:flux_controller
join_network 2 100 2 1
ctrl wait 30 >/dev/null
load_energy 0 100 0 16000000
load_energy 4 100 0 0
stat_before_source=$(info 0 100 0)
stat_before_receiver=$(info 4 100 0)
ctrl wait 25 >/dev/null
stat_after_source=$(info 0 100 0)
stat_after_receiver=$(info 4 100 0)
stat_line=$(info 2 100 2)
stat_src_ticks=$(( $(time_of "$stat_after_source") - $(time_of "$stat_before_source") ))
stat_moved=$(( $(energy_of "$stat_before_source") - $(energy_of "$stat_after_source") ))
stat_rcv_ticks=$(( $(time_of "$stat_after_receiver") - $(time_of "$stat_before_receiver") ))
stat_arrived=$(( $(energy_of "$stat_after_receiver") - $(energy_of "$stat_before_receiver") ))
[ "$stat_src_ticks" -gt 0 ] || fail "the two source reads have the same game time"
[ "$stat_rcv_ticks" -gt 0 ] || fail "the two receiver reads have the same game time"
[ "$stat_moved" -gt 0 ] || fail "the statistics window moved no energy from the source"
[ "$stat_arrived" -gt 0 ] || fail "the statistics window did not fill the receiver"
stat_rate_in=$(( stat_moved / stat_src_ticks ))
stat_rate_out=$(( stat_arrived / stat_rcv_ticks ))
stats_in=$(stat_field in "$stat_line")
stats_out=$(stat_field out "$stat_line")
echo "  controller: $stat_line"
echo "  measured: in $stat_rate_in FE/t (source -$stat_moved in $stat_src_ticks ticks), out $stat_rate_out FE/t (receiver +$stat_arrived in $stat_rcv_ticks ticks)"
[ -n "$stats_in" ] || fail "the controller line carries no statistics: $stat_line"
near "$stats_in" "$stat_rate_in" 24000 \
    || fail "the parsed input statistic $stats_in FE/t is not within 24000 of the measured $stat_rate_in FE/t: $stat_line"
near "$stats_out" "$stat_rate_out" 24000 \
    || fail "the parsed output statistic $stats_out FE/t is not within 24000 of the measured $stat_rate_out FE/t: $stat_line"
[ "$(stat_field plugs "$stat_line")" = 1 ] || fail "the census does not count one plug: $stat_line"
[ "$(stat_field points "$stat_line")" = 1 ] || fail "the census does not count one point: $stat_line"
[ "$(stat_field controllers "$stat_line")" = 1 ] || fail "the census does not count one controller: $stat_line"
[ "$(stat_field storages "$stat_line")" = 0 ] || fail "the census counts a storage on the plug/point network: $stat_line"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the parsed statistics NOT to match the measured rate (this must fail)"
    ! near "$stats_in" "$stat_rate_in" 24000 \
        || fail "SELFTEST inverted-controller-stats: the parsed in total matched the measured rate ($stats_in), as it should"
fi
echo "STATISTICS: the controller of the transfer network parsed in=$stats_in out=$stats_out FE/t (measured $stat_rate_in/$stat_rate_out over its own windows) and the census 1 plug, 1 point, 1 controller, 0 storages"

echo "== controller statistics: the census on a frozen network =="
# A full receiver stops the point pushing, so nothing moves and every buffer
# is stable while the three lines are read back to back.
load_energy 4 100 0 16000000
ctrl wait 10 >/dev/null
frz_plug=$(info 1 100 0)
frz_point=$(info 3 100 0)
frz_controller=$(info 2 100 2)
frz_buffer=$(stat_field buffer "$frz_controller")
frz_sum=$(( $(energy_of "$frz_plug") + $(energy_of "$frz_point") + $(energy_of "$frz_controller") ))
echo "  frozen: plug $(energy_of "$frz_plug") + point $(energy_of "$frz_point") + controller $(energy_of "$frz_controller") = $frz_sum FE; the line says buffer=$frz_buffer stored=$(stat_field stored "$frz_controller")"
[ "$frz_buffer" = "$frz_sum" ] || fail "the summed buffer $frz_buffer is not the members' $frz_sum FE: $frz_controller"
[ "$(stat_field stored "$frz_controller")" = 0 ] || fail "a storage is counted on a network with none: $frz_controller"
[ "$(stat_field plugs "$frz_controller")" = 1 ] || fail "the frozen census does not count one plug: $frz_controller"
[ "$(stat_field points "$frz_controller")" = 1 ] || fail "the frozen census does not count one point: $frz_controller"
echo "CENSUS: with the network frozen, the controller's summed buffer parsed exactly the three member buffers ($frz_sum FE), stored 0, one plug and one point"

echo "== controller statistics: a second network shows its own numbers =="
place 2 100 5 fluxnetworks:flux_controller
place 3 100 5 fluxnetworks:basic_flux_storage
join_network 2 100 5 777
join_network 3 100 5 777
load_energy 3 100 5 500000
ctrl wait 10 >/dev/null
second_line=$(info 2 100 5)
echo "  second network: $second_line"
[ "$(stat_field in "$second_line")" = 0 ] || fail "the second network parsed a nonzero input: $second_line"
[ "$(stat_field out "$second_line")" = 0 ] || fail "the second network parsed a nonzero output: $second_line"
[ "$(stat_field plugs "$second_line")" = 0 ] || fail "the second network counts a plug: $second_line"
[ "$(stat_field controllers "$second_line")" = 1 ] || fail "the second network does not count its controller: $second_line"
[ "$(stat_field storages "$second_line")" = 1 ] || fail "the second network does not count its storage: $second_line"
[ "$(stat_field stored "$second_line")" = 500000 ] || fail "the second network's stored energy is not its storage's 500000 FE: $second_line"
echo "SECOND-NETWORK: the controller of the idle network parsed in=0 out=0 with stored=500000 FE (its storage), while the transfer network's controller parsed in=$stats_in out=$stats_out FE/t"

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
    local want
    want=$(block_name "$1" "$2" "$3")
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
    # Collect the drop: `ctl collect` walks to it, then stand on its cell; retried
    # until the broken device's item count rises. Never chase a drop that fell
    # off the arena: walking there walks the player off the platform (measured:
    # run 50460168819 died at y=83 and lost its carried basics).
    local before after tries dpos dx dy dz
    before=$(in_count "$want")
    for tries in 1 2 3 4 5 6; do
        dpos=$(ctrl entities 12 item | jq -r --arg i "$want" '[.entities[] | select((.item.item // .item) == $i)][0].pos // empty | @tsv' 2>/dev/null || true)
        if [ -n "$dpos" ]; then
            read -r dx dy dz <<<"$dpos"
            if [ "${dy%%.*}" -ge 99 ] && [ "${dx%%.*}" -ge -12 ] && [ "${dx%%.*}" -le 28 ] \
                && [ "${dz%%.*}" -ge -12 ] && [ "${dz%%.*}" -le 28 ]; then
                ctrl collect 8 >/dev/null 2>&1 || true
                ctrl wait 10 >/dev/null
            else
                echo "  the $want drop at $dpos is off the arena; not walking to it" >&2
            fi
        fi
        ctrl tp "$1.5" 100 "$3.5" >/dev/null
        ctrl wait 20 >/dev/null
        after=$(in_count "$want")
        [ "$after" -gt "$before" ] && break
        echo "  $want not collected yet (try $tries): $(ctrl entities 12 item | jq -c '[.entities[] | select(.item)] | map({pos, item})')" >&2
    done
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
    echo "  carried $item: energy=$energy network=$network stored_energy=$stored_energy has_config=$has_config block_entity_data=$has_block_entity_data owner=${owner:-none}"
}
# bk_hold_carried ITEM: get the carried stack into the hotbar and select it (ctl place
# places from the hotbar only), copying the game's own stack with `item ... from`.
bk_hold_carried() { # ITEM
    local item=$1 slot
    if ! ctrl inventory | jq -e --arg i "$item" '[.hotbar[] | select(.item == $i)] | length >= 1' >/dev/null; then
        # Prefer the stack that carries components: a plain leftover of the same id
        # (another rig's item) can sit earlier in the inventory than the carried one.
        slot=$(ctrl inventory | jq -r --arg i "$item" '[.main[] | select(.item == $i and ((.components // {}) | length > 0))][0].slot // ([.main[] | select(.item == $i)][0].slot // empty)')
        [ -n "$slot" ] || fail "the carried $item is in no inventory slot: $(ctrl inventory | jq -c '{hotbar,main}')"
        ctrl command "item replace entity @s hotbar.8 with minecraft:air" >/dev/null
        ctrl wait 4 >/dev/null
        ctrl command "item replace entity @s hotbar.8 from entity @s container.$slot" >/dev/null
        ctrl wait 6 >/dev/null
    fi
    ctrl inventory | jq -e --arg i "$item" '[.hotbar[] | select(.item == $i)] | length >= 1' >/dev/null \
        || fail "the carried $item did not reach the hotbar: $(ctrl inventory | jq -c '{hotbar,main}')"
    # Select by hotbar number (ctl inventory slots are 0-based, `ctl select` is 1-9);
    # among several stacks of the id, the one carrying components is the carried one.
    local hslot
    hslot=$(ctrl inventory | jq -r --arg i "$item" '[.hotbar[] | select(.item == $i and ((.components // {}) | length > 0))][0].slot // ([.hotbar[] | select(.item == $i)][0].slot // empty)')
    [ -n "$hslot" ] && ctrl select $((hslot + 1)) >/dev/null 2>&1 || true
    ctrl wait 4 >/dev/null
    [ "$(ctrl inventory | jq -r '.held.item // empty')" = "$item" ] \
        || fail "the carried $item is not held after selecting hotbar slot $((hslot + 1)): $(ctrl inventory | jq -c '{held}') "
}
# bk_place_kept ITEM X Y Z: place the carried stack from the hand (survival: it consumes).
bk_settle_at() { # X Y Z: put the player there with the tp command and wait until the position reads back
    local tx=$1 ty=$2 tz=$3 i px py pz
    for i in 1 2 3 4 5 6; do
        ctrl command "tp @s $tx $ty $tz" >/dev/null
        ctrl wait 6 >/dev/null
        read -r px py pz <<<"$(ctrl state | jq -r '[.player.position[0], .player.position[1], .player.position[2]] | @tsv' 2>/dev/null)"
        if awk -v px="$px" -v py="$py" -v pz="$pz" -v tx="$tx" -v ty="$ty" -v tz="$tz" \
            'BEGIN{exit !((px-tx)^2 < 0.36 && (py-ty)^2 < 4 && (pz-tz)^2 < 0.36)}'; then
            return 0
        fi
        echo "  position $px,$py,$pz does not read back $tx,$ty,$tz (try $i)" >&2
    done
    return 1
}
bk_place_kept() { # ITEM X Y Z
    local item=$1 x=$2 y=$3 z=$4 attempt name=""
    ctrl close >/dev/null 2>&1 || true
    for attempt in 1 2 3; do
        bk_settle_at "$(($x - 2)).5" 100 "$z.5" \
            || echo "  bk_place: the player did not settle at $(($x - 2)).5,100,$z.5 (attempt $attempt)" >&2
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
# ctl inventory's held-components readback (the same view slice 40 proved
# carries device_config/stored_energy): the wiped storage keeps its stored
# energy and carries no configuration.
bk_hold_carried fluxnetworks:herculean_flux_storage
bk3_components=$(ctrl inventory | jq -r '.held.components // ""')
echo "  wiped storage held components: $bk3_components"
eval "$(python3 "$PORT/tools/parse_carry.py" "$bk3_components" fluxnetworks:herculean_flux_storage componentswiped 7654321)"
[ "${ok:-0}" = 1 ] \
    || fail "the wiped storage's held components do not parse stored_energy 7654321 with no device_config: $bk3_components"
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
    set_priority 24 100 16 37 -999963 >/dev/null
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
# ctl inventory's held-components readback of the crafted stack (slice 3's open
# row): the summed stored energy exact and the copied device configuration's
# network and priority exact.
bk_hold_carried fluxnetworks:herculean_flux_storage
cc_components=$(ctrl inventory | jq -r '.held.components // ""')
echo "  crafted upgrade held components: $cc_components"
eval "$(python3 "$PORT/tools/parse_carry.py" "$cc_components" fluxnetworks:herculean_flux_storage components 600000 55 37)"
[ "${ok:-0}" = 1 ] \
    || fail "the crafted upgrade's held components do not parse stored_energy 600000 / network 55 / priority 37: $cc_components"
cc_upgrade_stored=${stored_energy:-none}
if [ "$SELFTEST" = "craft-components" ]; then
    echo "  SELFTEST(craft-components): expecting the crafted upgrade NOT to read stored_energy 600000 (this must fail)"
    [ "$cc_upgrade_stored" != 600000 ] \
        || fail "SELFTEST inverted-craft-components: the crafted upgrade parsed stored_energy $cc_upgrade_stored from six 100000 basics, as it should (selftest: must fail)"
fi
ctrl command "gamemode survival" >/dev/null
bk_place_kept fluxnetworks:herculean_flux_storage 18 100 20
bk_line=$(info 18 100 20)
echo "  upgraded restored: $bk_line"
[ "$(energy_of "$bk_line")" = 600000 ] || fail "the upgraded successor holds $(energy_of "$bk_line") FE, expected 600000: $bk_line"
[ "$(network_of "$bk_line")" = 55 ] || fail "the upgraded successor reads network $(network_of "$bk_line"), expected 55: $bk_line"
# The limit is the copied basic configuration's (upstream copies device_config whole);
# the tier default applies only to a fresh device.
case "$bk_line" in *"limit 20000 FE/t"*) ;; *) fail "the upgraded successor reads the wrong limit: $bk_line" ;; esac

echo "== CC2: a configured plug wiped carries no configuration at all (the non-storage branch) =="
# Upstream's wipe assemble returns a fresh stack; only a storage result keeps the
# input's stored energy. A plug is the non-storage witness: its wipe must carry
# neither device_config nor stored_energy, read back from ctl inventory.
ctrl command "clear @s fluxnetworks:flux_plug" >/dev/null
ctrl wait 4 >/dev/null
[ "$(in_count fluxnetworks:flux_plug)" = 0 ] \
    || fail "could not clear plug items before the wipe leg: $(ctrl inventory | jq -c .counts)"
place 20 100 24 fluxnetworks:flux_plug
join_network 20 100 24 889
set_energy 20 100 24 50000
set_priority 20 100 24 37 37
bk_break 20 100 24
[ "$(in_count fluxnetworks:flux_plug)" -ge 1 ] \
    || fail "the broken configured plug dropped no item: $(ctrl inventory | jq -c .counts)"
bk_parse fluxnetworks:flux_plug loaded 50000 889
ctrl command "gamemode creative" >/dev/null
python3 "$PORT/tools/breakkeep_craft.py" "$SOCK" "$CTL" 17 100 10 wipe fluxnetworks:flux_plug \
    || fail "the wipe of the carried plug did not craft (see the rows above)"
ctrl command "gamemode survival" >/dev/null
bk_hold_carried fluxnetworks:flux_plug
cc_plug_components=$(ctrl inventory | jq -r '.held.components // ""')
echo "  wiped plug held components: $cc_plug_components"
eval "$(python3 "$PORT/tools/parse_carry.py" "$cc_plug_components" fluxnetworks:flux_plug componentsplain)"
[ "${ok:-0}" = 1 ] \
    || fail "the wiped plug still carries components (expected a fresh stack): $cc_plug_components"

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

# ---- slice 30: the break-keep family re-proven on the current pin (BK5-BK8) -----------------
# Slices 4-6 shipped the carry (block_drops writes the saved compound as
# minecraft:block_entity_data), but slices 20-22 then replaced the declared energy
# buffers with dynamic providers, and the notes' next-slice line names assertions
# never run in game: an exact 5000000 FE restore, the plug and point (never
# separately broken in game), a full-capacity restore, and an over-capacity clamp.
# /fluxnetworks energy clamps at capacity, so the only reachable over-capacity
# source is a doctored item given with a component patch (BK8): the device saves
# 99999999 FE and the carried component must be the 16000000 capacity, not the
# saved number (device_from_energy and carried_device both clamp).
# The cells are the free negative-x strip of the arena floor (nothing else is
# placed west of x=0), so no later phase's rig is touched.
bk_frame() { # NAME X Y Z CAMX CAMZ: one offscreen frame from the floor, looking at the block
    local name=$1 x=$2 y=$3 z=$4 cx=$5 cz=$6 file
    ctrl tp "$cx" 100 "$cz" >/dev/null
    ctrl wait 10 >/dev/null
    ctrl look-at-block "$x" "$y" "$z" >/dev/null 2>&1 || true
    ctrl wait 10 >/dev/null
    file="${SHOT_DIR:-$SCRATCH}/$name.png"
    ctrl screenshot "$file" >/dev/null 2>&1 || true
    [ -s "$file" ] || fail "no breakkeep frame was written for $name to $file"
    sha256sum "$file" | cut -d' ' -f1
}
echo "== BK5: a herculean storage keeps exactly 5000000 FE and priority 21 through break and place =="
place -4 100 2 fluxnetworks:herculean_flux_storage
join_network -4 100 2 6060
set_energy -4 100 2 5000000
set_priority -4 100 2 21 -999979
bk_break -4 100 2
[ "$(in_count fluxnetworks:herculean_flux_storage)" -ge 1 ] \
    || fail "the broken herculean storage dropped no item: $(ctrl inventory | jq -c .counts)"
bk_parse fluxnetworks:herculean_flux_storage loadedany 5000000 6060
bk_hold_carried fluxnetworks:herculean_flux_storage
held_components=$(ctrl inventory | jq -r '.held.components // ""')
echo "  held components: $held_components"
case "$held_components" in
    *fluxnetworks:stored_energy*5000000*) ;;
    *) fail "ctl inventory held components do not carry stored_energy 5000000: $held_components" ;;
esac
bk_place_kept fluxnetworks:herculean_flux_storage -2 100 2
bk5_line=$(info -2 100 2)
echo "  restored 5000000: $bk5_line"
[ "$(energy_of "$bk5_line")" = 5000000 ] || fail "the placed successor holds $(energy_of "$bk5_line") FE, expected 5000000: $bk5_line"
[ "$(network_of "$bk5_line")" = 6060 ] || fail "the placed successor reads network $(network_of "$bk5_line"), expected 6060: $bk5_line"
[ "$(priority_of "$bk5_line")" = -999979 ] || fail "the placed successor reads priority $(priority_of "$bk5_line"), expected -999979: $bk5_line"
# The frame differential: the same camera and the same (empty) hand, the block
# placed vs the cell emptied - so the frames can differ only by the block.
bk_restored_sha=$(bk_frame breakkeep-restored -2 100 2 -1.5 5.5)
ctrl command "setblock -2 100 2 minecraft:air" >/dev/null
ctrl wait 10 >/dev/null
bk_empty_sha=$(bk_frame breakkeep-empty -2 100 2 -1.5 5.5)
echo "  breakkeep frames: restored block $bk_restored_sha, emptied cell $bk_empty_sha"
[ "$bk_empty_sha" != "$bk_restored_sha" ] || fail "the empty and restored frames are byte-identical ($bk_empty_sha): the placed block rendered nothing"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the restored storage to be empty (this must fail)"
    [ "$(energy_of "$bk5_line")" != 0 ] || fail "SELFTEST flipped: the restored storage is empty, as it should"
fi
echo "== BK6: a plug and a point keep their FE and settings too (never separately broken before) =="
# A plain leftover of the same item (another rig's) can sit earlier in the inventory
# than the carried stack and ctl inventory does not expose per-slot components to
# tell them apart (measured: the point leg placed the plain one). Clear the id first;
# the block itself is placed with setblock, so nothing needed is removed.
ctrl command "clear @s fluxnetworks:flux_plug" >/dev/null
ctrl command "clear @s fluxnetworks:flux_point" >/dev/null
ctrl wait 4 >/dev/null
[ "$(in_count fluxnetworks:flux_plug)" = 0 ] && [ "$(in_count fluxnetworks:flux_point)" = 0 ] \
    || fail "could not clear plain plug/point items before BK6: $(ctrl inventory | jq -c .counts)"
place -4 100 6 fluxnetworks:flux_plug
join_network -4 100 6 6061
set_energy -4 100 6 400000
set_priority -4 100 6 9 9
bk_break -4 100 6
bk_parse fluxnetworks:flux_plug loadedany 400000 6061
bk_place_kept fluxnetworks:flux_plug -2 100 6
bk6_plug=$(info -2 100 6)
echo "  plug restored: $bk6_plug"
[ "$(energy_of "$bk6_plug")" = 400000 ] || fail "the placed plug holds $(energy_of "$bk6_plug") FE, expected 400000: $bk6_plug"
[ "$(network_of "$bk6_plug")" = 6061 ] || fail "the placed plug reads network $(network_of "$bk6_plug"), expected 6061: $bk6_plug"
[ "$(priority_of "$bk6_plug")" = 9 ] || fail "the placed plug reads priority $(priority_of "$bk6_plug"), expected 9: $bk6_plug"
place -4 100 10 fluxnetworks:flux_point
join_network -4 100 10 6062
set_energy -4 100 10 300000
bk_break -4 100 10
bk_parse fluxnetworks:flux_point loadedany 300000 6062
bk_place_kept fluxnetworks:flux_point -2 100 10
bk6_point=$(info -2 100 10)
echo "  point restored: $bk6_point"
[ "$(energy_of "$bk6_point")" = 300000 ] || fail "the placed point holds $(energy_of "$bk6_point") FE, expected 300000: $bk6_point"
[ "$(network_of "$bk6_point")" = 6062 ] || fail "the placed point reads network $(network_of "$bk6_point"), expected 6062: $bk6_point"
echo "BK6: a plug and a point each kept their FE/network/priority through break and place"
echo "== BK7: a full herculean storage keeps all 16000000 FE =="
place -4 100 14 fluxnetworks:herculean_flux_storage
join_network -4 100 14 6063
set_energy -4 100 14 16000000
bk_break -4 100 14
bk_parse fluxnetworks:herculean_flux_storage loadedany 16000000 6063
bk_place_kept fluxnetworks:herculean_flux_storage -2 100 14
bk7_line=$(info -2 100 14)
echo "  restored full: $bk7_line"
[ "$(energy_of "$bk7_line")" = 16000000 ] || fail "the placed full storage holds $(energy_of "$bk7_line") FE, expected 16000000: $bk7_line"
[ "$(energy_of "$bk7_line")" = "$(capacity_of "$bk7_line")" ] || fail "the placed full storage is not at its capacity: $bk7_line"
echo "BK7: a full storage kept all 16000000 FE (= its capacity)"
echo "== BK8: a storage saved above capacity drops and places at its capacity (the clamp) =="
ctrl command "clear @s fluxnetworks:herculean_flux_storage" >/dev/null
ctrl wait 4 >/dev/null
[ "$(in_count fluxnetworks:herculean_flux_storage)" = 0 ] \
    || fail "could not clear herculean storages before BK8: $(ctrl inventory | jq -c .counts)"
ctrl command 'give @s fluxnetworks:herculean_flux_storage[minecraft:block_entity_data={id:"fluxnetworks:herculean_flux_storage",energy:99999999}]' >/dev/null
ctrl wait 6 >/dev/null
if [ "$(in_count fluxnetworks:herculean_flux_storage)" = 1 ]; then
    bk_place_kept fluxnetworks:herculean_flux_storage -4 100 18
    bk8_line=$(info -4 100 18)
    echo "  doctored placed: $bk8_line"
    [ "$(energy_of "$bk8_line")" = 16000000 ] || fail "the doctored storage reads $(energy_of "$bk8_line") FE, expected the 16000000 capacity (clamped): $bk8_line"
    bk_break -4 100 18
    bk_parse fluxnetworks:herculean_flux_storage loadedany 16000000 -1
    bk_place_kept fluxnetworks:herculean_flux_storage -2 100 18
    bk8_again=$(info -2 100 18)
    echo "  clamped restored: $bk8_again"
    [ "$(energy_of "$bk8_again")" = 16000000 ] || fail "the clamped successor holds $(energy_of "$bk8_again") FE, expected 16000000: $bk8_again"
    echo "BK8: a storage saved with 99999999 FE read, dropped and placed at 16000000 (its capacity), not the saved number"
else
    # The item command refused the component patch (or the item): the over-capacity
    # saved state has no in-game source then - /fluxnetworks energy clamps at capacity -
    # so the carry clamp stays unit-proven, recorded here with the symbol.
    echo "BK8: blocked(no-doctored-item-source) - the component give left no storage: $(ctrl inventory | jq -c '{hotbar,main}')"
fi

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

# ---- slice 45: a charged controller carries its demand buffer through break and place -------
# Slice 6 shipped the charged-buffer carry (controller_carry_patch adds stored_energy and
# the payload energy while the buffer holds FE) but no in-game leg ever broke a charged
# controller (its coverage row: "a charged buffer now also carries its FE (unit-tested
# patch; no in-game charged-break leg)"). controllerJ is full from WC1 and WC2's flip
# leaves it untouched (nothing drains it with the wireless off), so it is the charged
# subject: break it, parse the drop, place it back, read it full again.
echo "== CB3: a charged controller carries its 800000 FE demand buffer through break and place =="
cb3_before=$(info 11 100 20)
echo "  charged controller before the break: $cb3_before"
[ "$(energy_of "$cb3_before")" = 800000 ] \
    || fail "the controller is not charged to 800000 FE before the break: $cb3_before"
[ "$(capacity_of "$cb3_before")" = 800000 ] \
    || fail "the charged controller's parsed capacity is not 800000 FE: $cb3_before"
bk_break 11 100 20
[ "$(in_count fluxnetworks:flux_controller)" -ge 1 ] \
    || fail "the broken charged controller dropped no item: $(ctrl inventory | jq -c .counts)"
bk_parse fluxnetworks:flux_controller configenergy 77 800000
cb3_stored=${stored_energy:-none}
bk_hold_carried fluxnetworks:flux_controller
cb3_components=$(ctrl inventory | jq -r '.held.components // ""')
echo "  charged controller held components: $cb3_components"
eval "$(python3 "$PORT/tools/parse_carry.py" "$cb3_components" fluxnetworks:flux_controller configenergycomponents 77 800000)"
[ "${ok:-0}" = 1 ] \
    || fail "the carried charged controller's held components do not parse device_config network 77 / stored_energy 800000: $cb3_components"
if [ "$SELFTEST" = "controller-charged-carry" ]; then
    echo "  SELFTEST(controller-charged-carry): expecting the carried controller NOT to read stored_energy 800000 (this must fail)"
    [ "$cb3_stored" != 800000 ] || fail "SELFTEST inverted-controller-charged-carry: the carried controller parsed stored_energy 800000, as it should (selftest: must fail)"
fi
bk_place_kept fluxnetworks:flux_controller 11 100 20
cb3_after=$(info 11 100 20)
echo "  restored charged controller: $cb3_after"
[ "$(energy_of "$cb3_after")" = 800000 ] \
    || fail "the placed successor holds $(energy_of "$cb3_after") FE, expected the carried 800000: $cb3_after"
[ "$(network_of "$cb3_after")" = 77 ] \
    || fail "the placed successor reads network $(network_of "$cb3_after"), expected 77: $cb3_after"
echo "CONTROLLER-CHARGED-CARRY: a controller holding 800000 FE in its demand buffer kept it through a survival break - the drop parsed stored_energy 800000 and payload energy 800000 beside device_config (network 77) - and its placed successor parsed 800000/800000 FE again"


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

# ---- slice 36: the OFF_HAND bit is load-bearing (mode 5 charges, mode 1 does not) -------------
# Upstream `FluxControllerHandler.updatePlayers`: the off-hand handler is
# added only when OFF_HAND is activated, and a setting with nothing beyond
# ENABLE adds no handler at all. The tail names `wireless 7001`, but the
# security rig's 7001 device is a storage with no charging buffer; the
# charging controller is controllerJ at 11,100,20 on network 77 (as WC/WS).
echo "== WLS3: ENABLE|OFF_HAND charges the off hand while the selected stack stays 0; ENABLE only charges nothing =="
ctrl command "clear @s fluxnetworks:basic_flux_storage" >/dev/null
ctrl wait 6 >/dev/null
ctrl command "item replace entity @s hotbar.0 with fluxnetworks:basic_flux_storage 1" >/dev/null
ctrl command "item replace entity @s weapon.offhand with fluxnetworks:basic_flux_storage 1" >/dev/null
ctrl wait 6 >/dev/null
ctrl select 1 >/dev/null
ctrl wait 4 >/dev/null
[ "$(ctrl inventory | jq -r '.held.item // empty')" = "fluxnetworks:basic_flux_storage" ] \
    || fail "the selected hotbar.0 basic is not held before WLS3: $(ctrl inventory | jq -c '{held,hotbar,offhand}')"
wls3_sel_before=$(ws_slot_energy 0)
wls3_off_before=$(ws_slot_energy -106)
echo "  selected slot 0 starts at $wls3_sel_before FE; off-hand slot -106 starts at $wls3_off_before FE"
[ "$wls3_sel_before" = 0 ] || fail "the fresh selected basic already holds $wls3_sel_before FE"
[ "$wls3_off_before" = 0 ] || fail "the fresh off-hand basic already holds $wls3_off_before FE"
ws_devices wls3_before
say "fluxnetworks wireless 77 5"
ctrl wait 10 >/dev/null
ctrl messages 12 | jq -r '.chat[]' | grep -qx "Wireless charging set to network 77 mode 5." \
    || fail "the wireless OFF_HAND command did not answer: $(ctrl messages 12 | jq -c .chat)"
ws_poll_gain -106 "$wls3_off_before" >/dev/null
wc_freeze
wls3_off=$(ws_slot_energy -106); wls3_sel=$(ws_slot_energy 0)
ws_devices wls3_after
wls3_off_gain=$((wls3_off - wls3_off_before)); wls3_sel_gain=$((wls3_sel - wls3_sel_before))
wls3_lost=$((wls3_before_src - wls3_after_src))
wls3_settled_delta=$(( (wls3_after_plug + wls3_after_ctrl) - (wls3_before_plug + wls3_before_ctrl) ))
echo "  OFF_HAND: slot-106 +$wls3_off_gain FE ($wls3_off_before -> $wls3_off); selected slot0 +$wls3_sel_gain FE ($wls3_sel_before -> $wls3_sel); sourceJ lost $wls3_lost FE; settled delta $wls3_settled_delta FE"
[ "$wls3_off_gain" -gt 0 ] || fail "the off-hand stack gained nothing under ENABLE|OFF_HAND"
[ $((wls3_off_gain % 20000)) -eq 0 ] || fail "the off-hand stack gained $wls3_off_gain FE, not whole 20000 FE item inserts"
[ "$wls3_sel_gain" -eq 0 ] || fail "the selected stack gained $wls3_sel_gain FE under ENABLE|OFF_HAND only"
[ "$wls3_lost" -eq $((wls3_off_gain + wls3_sel_gain + wls3_settled_delta)) ] \
    || fail "sourceJ lost $wls3_lost FE but the stacks gained $((wls3_off_gain + wls3_sel_gain)) FE and $wls3_settled_delta FE settled in plugJ/controllerJ"
if [ "$SELFTEST" = "wireless-offhand" ]; then
    echo "  SELFTEST(wireless-offhand): expecting the off-hand stack to have gained nothing (this must fail)"
    [ "$wls3_off_gain" = 0 ] || fail "SELFTEST inverted-wireless-offhand: the off-hand stack gained $wls3_off_gain FE under ENABLE|OFF_HAND, as it should (selftest: must fail)"
fi
say "fluxnetworks wireless 77 1"
ctrl wait 10 >/dev/null
ctrl messages 12 | jq -r '.chat[]' | grep -qx "Wireless charging set to network 77 mode 1." \
    || fail "the wireless ENABLE-only command did not answer: $(ctrl messages 12 | jq -c .chat)"
ctrl wait 40 >/dev/null
wls3n_off_from=$(ws_slot_energy -106)
ws_devices wls3n_before
ctrl wait 80 >/dev/null
wls3n_off_after=$(ws_slot_energy -106)
ws_devices wls3n_after
echo "  ENABLE only: off-hand $wls3n_off_from -> $wls3n_off_after FE; sourceJ $wls3n_before_src -> $wls3n_after_src FE; controllerJ $wls3n_before_ctrl -> $wls3n_after_ctrl FE"
[ "$wls3n_off_after" = "$wls3n_off_from" ] \
    || fail "the off-hand stack gained $((wls3n_off_after - wls3n_off_from)) FE under ENABLE only (no OFF_HAND bit)"
[ "$wls3n_after_src" = "$wls3n_before_src" ] \
    || fail "sourceJ moved under ENABLE only: $wls3n_before_src -> $wls3n_after_src FE"
[ "$wls3n_after_ctrl" = "$wls3n_before_ctrl" ] \
    || fail "controllerJ moved under ENABLE only: $wls3n_before_ctrl -> $wls3n_after_ctrl FE"
wc_freeze
echo "OFFHAND-WIRELESS: with ENABLE|OFF_HAND the off-hand stack gained whole 20000 FE inserts while the selected stack stayed exactly 0 and sourceJ's loss was exact; with ENABLE only the same off-hand stack gained nothing over a measured window and sourceJ/controllerJ did not move"

# ---- slice 37: the controller's out= statistic counts its wireless sends ----------------
# Upstream `NetworkStatistics.weakerTick` folds every non-storage POINT's
# `getTransferChange()` into `energyOutput4` (`-= change`; a send is a negative
# change), and the controller registers as a point: its wireless sends are in
# the same `out=` the statistics tab shows. Slice 27 proved the transfer side in
# game; the wireless fold had only its unit test. The send runs on the
# every-fourth-tick cadence (Send phase at game_time % 4 == 0) with one
# 20,000 FE item insert per send, so under steady charging the stack gains
# 5,000 FE/t and the 20-tick window average out= must read the same 5,000 FE/t.
echo "== WLS4: the controller's out= statistic follows the wireless sends it makes =="
ctrl command "clear @s fluxnetworks:basic_flux_storage" >/dev/null
ctrl wait 6 >/dev/null
ctrl command "item replace entity @s weapon.offhand with fluxnetworks:basic_flux_storage 1" >/dev/null
ctrl wait 6 >/dev/null
# Control window: joined to 77 but ENABLE only - no slot bit, so no handler and
# no send (WLS3's rule). Two quiet windows settle the average first.
say "fluxnetworks wireless 77 1"
ctrl wait 60 >/dev/null
wls4_ctrl0=$(info 11 100 20)
wls4_out0=$(stat_field out "$wls4_ctrl0")
wls4_off0=$(ws_slot_energy -106)
ctrl wait 60 >/dev/null
wls4_ctrl1=$(info 11 100 20)
wls4_out1=$(stat_field out "$wls4_ctrl1")
wls4_off1=$(ws_slot_energy -106)
echo "  control (ENABLE only): out $wls4_out0 -> $wls4_out1 FE/t; off-hand $wls4_off0 -> $wls4_off1 FE"
[ "$wls4_out1" = "$wls4_out0" ] \
    || fail "the controller's out= moved with no charging: $wls4_out0 -> $wls4_out1 FE/t ($wls4_ctrl1)"
[ "$wls4_off1" = "$wls4_off0" ] \
    || fail "the off-hand stack gained with no slot bit: $wls4_off0 -> $wls4_off1 FE"
# Charge window: OFF_HAND on. Poll one gain first (a whole 20-tick step), then
# read the controller line and the stack back to back twice. Each stack read
# lags its controller line by the same fixed read cost, so the gain spans
# exactly the t= ticks between the two lines and gain/ticks is the FE/t the
# window average must report.
say "fluxnetworks wireless 77 5"
ctrl wait 10 >/dev/null
ctrl messages 12 | jq -r '.chat[]' | grep -qx "Wireless charging set to network 77 mode 5." \
    || fail "the wireless OFF_HAND command did not answer: $(ctrl messages 12 | jq -c .chat)"
ws_poll_gain -106 "$wls4_off1" >/dev/null
wls4_ctrl_a=$(info 11 100 20); wls4_off_a=$(ws_slot_energy -106)
wls4_ctrl_b=$(info 11 100 20); wls4_off_b=$(ws_slot_energy -106)
wls4_out_a=$(stat_field out "$wls4_ctrl_a")
wls4_out_b=$(stat_field out "$wls4_ctrl_b")
wls4_t_a=$(time_of "$wls4_ctrl_a"); wls4_t_b=$(time_of "$wls4_ctrl_b")
[ -n "$wls4_t_a" ] && [ -n "$wls4_t_b" ] \
    || fail "a controller line carries no t=: $wls4_ctrl_a / $wls4_ctrl_b"
wls4_ticks=$(( wls4_t_b - wls4_t_a ))
wls4_gain=$(( wls4_off_b - wls4_off_a ))
echo "  charged: out $wls4_out0 -> $wls4_out_a -> $wls4_out_b FE/t; off-hand $wls4_off_a -> $wls4_off_b FE over $wls4_ticks ticks (gain $wls4_gain FE)"
[ "$wls4_ticks" -gt 0 ] || fail "the two controller reads carry the same game time: $wls4_ctrl_a / $wls4_ctrl_b"
[ "$wls4_gain" -gt 0 ] || fail "the off-hand stack gained nothing under ENABLE|OFF_HAND: $wls4_off_a -> $wls4_off_b FE"
[ $((wls4_gain % 20000)) -eq 0 ] || fail "the off-hand stack gained $wls4_gain FE, not whole 20000 FE inserts"
wls4_rate=$(( wls4_gain / wls4_ticks ))
[ "$wls4_out_b" -gt "$wls4_out0" ] \
    || fail "the controller's out= did not count the wireless sends: $wls4_out0 -> $wls4_out_b FE/t ($wls4_ctrl_b)"
near "$wls4_out_b" "$wls4_rate" 2000 \
    || fail "the controller's out= $wls4_out_b FE/t is not the measured wireless rate $wls4_rate FE/t ($wls4_gain FE over $wls4_ticks ticks): $wls4_ctrl_b"
if [ "$SELFTEST" = "wireless-stats" ]; then
    echo "  SELFTEST(wireless-stats): expecting the controller's out= NOT to follow the wireless rate (this must fail)"
    ! near "$wls4_out_b" "$wls4_rate" 2000 \
        || fail "SELFTEST inverted-wireless-stats: the controller's out= matched the measured wireless rate ($wls4_out_b vs $wls4_rate FE/t), as it should (selftest: must fail)"
fi
# Charging off: two windows later the published average is the quiet window
# again, and a second measured window proves the stack stands still (the send
# that may land between the last read and this command is not asserted away,
# only its continuation is).
say "fluxnetworks wireless -1 0"
ctrl wait 60 >/dev/null
wls4_ctrl2=$(info 11 100 20)
wls4_out2=$(stat_field out "$wls4_ctrl2")
wls4_off2=$(ws_slot_energy -106)
ctrl wait 40 >/dev/null
wls4_off3=$(ws_slot_energy -106)
echo "  after charging: out $wls4_out_b -> $wls4_out2 FE/t; off-hand $wls4_off_b -> $wls4_off2 -> $wls4_off3 FE"
[ "$wls4_out2" = "$wls4_out0" ] \
    || fail "the controller's out= did not return to its quiet value after charging stopped: $wls4_out0 vs $wls4_out2 FE/t ($wls4_ctrl2)"
[ "$wls4_off3" = "$wls4_off2" ] \
    || fail "the off-hand stack kept charging after the setting was disabled: $wls4_off2 -> $wls4_off3 FE"
echo "WIRELESSSTATS: with ENABLE|OFF_HAND charging the off-hand stack, the controller's parsed out= rose from its quiet value to the measured stack-gain rate ($wls4_out_b vs $wls4_rate FE/t over $wls4_ticks ticks) and returned to the quiet value once charging stopped; with ENABLE only neither out= nor the stack moved"

# ---- slice 38: the controller's out= is the SUM of point pushes and wireless sends ----
# `NetworkStatistics` has ONE `energyOutput4` accumulator: every non-storage
# point's transfer change adds to it, and the controller is a point whose
# wireless sends are the negative of what it sent. Slice 27 observed the
# transfer side on the network-1 rig, slice 37 the wireless side on network 77;
# this leg runs BOTH on network 1 in one window and checks the parsed out=
# against the two rates measured over the same span (line/rcv/stack read twice
# around one fixed wait, so every pair is the same ticks apart).
echo "== WLS5: the controller's out= is the point's pushes PLUS its wireless sends =="
ctrl command "clear @s fluxnetworks:basic_flux_storage" >/dev/null
ctrl wait 6 >/dev/null
ctrl command "item replace entity @s weapon.offhand with fluxnetworks:basic_flux_storage 1" >/dev/null
ctrl wait 6 >/dev/null
ctrl tp 2.5 100 3.5 >/dev/null
ctrl wait 10 >/dev/null
say "fluxnetworks wireless -1 0"
# Quiet: receiver full (the point is idle), no wireless. Two windows settle the average.
load_energy 4 100 0 16000000
load_energy 0 100 0 16000000
ctrl wait 60 >/dev/null
wls5_ctrl0=$(info 2 100 2)
wls5_out0=$(stat_field out "$wls5_ctrl0")
wls5_off0=$(ws_slot_energy -106)
echo "  quiet (receiver full, wireless off): out=$wls5_out0 FE/t; off-hand $wls5_off0 FE"
[ "$(network_of "$wls5_ctrl0")" = 1 ] || fail "the controller is not on network 1: $wls5_ctrl0"
[ -n "$wls5_out0" ] || fail "the controller line carries no out=: $wls5_ctrl0"
[ "$wls5_out0" = 0 ] || fail "the controller's out= is not quiet with the point idle and no wireless: $wls5_ctrl0"
[ "$wls5_off0" = 0 ] || fail "the fresh off-hand stack already carries energy: $wls5_off0 FE"

# Point alone: receiver open, wireless off. The receiver's gain over its own
# ticks is the point's push; out= must be that rate.
load_energy 4 100 0 0
load_energy 0 100 0 16000000
ctrl wait 30 >/dev/null
wls5_ctrl_a=$(info 2 100 2)
wls5_rcv_a=$(info 4 100 0)
wls5_ctrl_b=$(info 2 100 2)
wls5_rcv_b=$(info 4 100 0)
wls5_out_p=$(stat_field out "$wls5_ctrl_b")
wls5_p_ticks=$(( $(time_of "$wls5_rcv_b") - $(time_of "$wls5_rcv_a") ))
wls5_p_gain=$(( $(energy_of "$wls5_rcv_b") - $(energy_of "$wls5_rcv_a") ))
echo "  point alone: out=$wls5_out_p FE/t; receiver +$wls5_p_gain FE over $wls5_p_ticks ticks"
[ "$wls5_p_ticks" -gt 0 ] || fail "the two receiver reads carry the same game time"
[ "$wls5_p_gain" -gt 0 ] || fail "the point pushed nothing with the receiver open"
wls5_point_rate=$(( wls5_p_gain / wls5_p_ticks ))
near "$wls5_out_p" "$wls5_point_rate" 24000 \
    || fail "the controller's out= $wls5_out_p FE/t is not the point's measured $wls5_point_rate FE/t with the wireless off"

# Pre-charge: receiver full again (point idle) and wireless on, so the
# controller's buffer fills before the sum window and the off-hand stack gains.
load_energy 4 100 0 16000000
load_energy 0 100 0 16000000
say "fluxnetworks wireless 1 5"
ctrl wait 40 >/dev/null
ctrl messages 12 | jq -r '.chat[]' | grep -qx "Wireless charging set to network 1 mode 5." \
    || fail "the wireless command did not answer: $(ctrl messages 12 | jq -c .chat)"
wls5_off_c=$(ws_slot_energy -106)
wls5_ctrl_c=$(info 2 100 2)
wls5_off_d=$(ws_slot_energy -106)
wls5_ctrl_d=$(info 2 100 2)
wls5_w_ticks=$(( $(time_of "$wls5_ctrl_d") - $(time_of "$wls5_ctrl_c") ))
wls5_w_gain=$(( wls5_off_d - wls5_off_c ))
echo "  wireless alone (receiver full): off-hand $wls5_off_c -> $wls5_off_d FE over $wls5_w_ticks ticks; out=$(stat_field out "$wls5_ctrl_d") FE/t"
[ "$wls5_w_ticks" -gt 0 ] || fail "the two controller reads carry the same game time"
[ "$wls5_w_gain" -gt 0 ] || fail "the off-hand stack gained nothing while the wireless charged with the receiver full"

# Both in one window: open the receiver while the wireless keeps sending from
# the charged buffer. Every pair of reads below is one fixed sequence apart, so
# out= must be the point's push plus the stack's gain measured over that span.
load_energy 4 100 0 0
load_energy 0 100 0 16000000
ctrl wait 20 >/dev/null
wls5_line_e=$(info 2 100 2); wls5_rcv_e=$(info 4 100 0); wls5_off_e=$(ws_slot_energy -106)
ctrl wait 20 >/dev/null
wls5_line_f=$(info 2 100 2); wls5_rcv_f=$(info 4 100 0); wls5_off_f=$(ws_slot_energy -106)
wls5_out_f=$(stat_field out "$wls5_line_f")
wls5_ticks=$(( $(time_of "$wls5_line_f") - $(time_of "$wls5_line_e") ))
wls5_r_ticks=$(( $(time_of "$wls5_rcv_f") - $(time_of "$wls5_rcv_e") ))
wls5_r_gain=$(( $(energy_of "$wls5_rcv_f") - $(energy_of "$wls5_rcv_e") ))
wls5_s_gain=$(( wls5_off_f - wls5_off_e ))
[ -n "$wls5_out_f" ] || fail "the controller line carries no out=: $wls5_line_f"
[ "$wls5_ticks" -gt 0 ] || fail "the two controller reads carry the same game time"
[ "$wls5_r_ticks" -gt 0 ] || fail "the two receiver reads carry the same game time"
[ "$wls5_r_gain" -gt 0 ] || fail "the point pushed nothing while both ran"
[ "$wls5_s_gain" -gt 0 ] || fail "the wireless sent nothing while the point ran"
wls5_point=$(( wls5_r_gain / wls5_r_ticks ))
wls5_stack=$(( wls5_s_gain / wls5_ticks ))
wls5_sum=$(( wls5_point + wls5_stack ))
echo "  both: out=$wls5_out_f FE/t; point $wls5_point (=$wls5_r_gain/$wls5_r_ticks) + wireless $wls5_stack (=$wls5_s_gain/$wls5_ticks) = $wls5_sum FE/t"
near "$wls5_out_f" "$wls5_sum" 2000 \
    || fail "the controller's out= $wls5_out_f FE/t is not the point plus wireless sum $wls5_sum FE/t ($wls5_point + $wls5_stack)"
if [ "$SELFTEST" = "wireless-stats-sum" ]; then
    echo "  SELFTEST(wireless-stats-sum): expecting the controller's out= NOT to be the point plus wireless sum (this must fail)"
    ! near "$wls5_out_f" "$wls5_sum" 2000 \
        || fail "SELFTEST inverted-wireless-stats-sum: the controller's out= matched the point plus wireless sum ($wls5_out_f vs $wls5_sum FE/t), as it should (selftest: must fail)"
fi
say "fluxnetworks wireless -1 0"
echo "WIRELESSSTATS-SUM: on one network the controller's parsed out= was the point's measured push rate plus the wireless stack-gain rate while both ran ($wls5_out_f vs $wls5_point + $wls5_stack = $wls5_sum FE/t), and the point's rate alone with the wireless off ($wls5_out_p vs $wls5_point_rate FE/t)"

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

db_rewrite_energy_config() { # BASICCAPPACITY: whole-file rewrite + reload wait (rewrite_server_config is defined later, at the FR section)
    cat > "$XDG_CONFIG_HOME/fluxnetworks-server.toml" <<CFG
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
[energy]
defaultLimit = 800000
basicCapacity = $1
CFG
    echo "  rewrote server config (basicCapacity=$1): $(cat "$XDG_CONFIG_HOME/fluxnetworks-server.toml" | tr '\n' ' ')"
    sleep 3
    ctrl wait 60 >/dev/null
}

echo "== DB1: seeded basicCapacity=45000 caps the held basic's item energy live (slice 19) =="
# Upstream getMaxEnergyStorage reads the [energy] statics on every call
# (FluxStorageHandler.java:105-131): a fresh held basic under a mid-run
# basicCapacity=45000 seed must settle at exactly 45000 FE (20000+20000+5000
# inserts), never overshooting toward the frozen 2000000 tier default.
db_rewrite_energy_config 45000
wp_holds_fresh
db_from=$(wc_stack_energy)
echo "  fresh held stack reads $db_from FE right after placing under the seed"
[ "$db_from" -le 45000 ] || fail "the fresh held stack already overshot the seeded basicCapacity: $db_from FE > 45000 FE"
{ [ $((db_from % 20000)) -eq 0 ] || [ "$db_from" = 45000 ]; } \
    || fail "the fresh held stack reads $db_from FE, not whole 20000 FE inserts or the settled seeded 45000 FE"
db_now=$db_from; db_tries=0
while [ "$db_now" != 45000 ]; do
    [ "$db_tries" -lt 60 ] || fail "the held stack never settled at the seeded 45000 FE (last $db_now FE)"
    ctrl wait 20 >/dev/null
    db_now=$(wc_stack_energy)
    [ "$db_now" -le 45000 ] || fail "the held stack overshot the seeded basicCapacity: $db_now FE > 45000 FE (the frozen tier capacity would keep filling)"
    db_tries=$((db_tries + 1))
done
ctrl wait 40 >/dev/null
db_settled=$(wc_stack_energy)
echo "  held basic settled at $db_settled FE under basicCapacity=45000"
[ "$db_settled" = 45000 ] || fail "the held basic settled at $db_settled FE, not the seeded 45000 FE exact"
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-declared-buffer: held basic settled at $db_settled FE under seeded basicCapacity 45000 (exact, as it should)"
fi
echo "DECLARED-BUFFER-ITEM: with basicCapacity=45000 reloaded mid-run, a fresh held basic charged by whole 20000 FE inserts then settled at exactly 45000 FE (parsed payload, stable on re-read), never overshooting toward the frozen 2000000 tier default"
db_rewrite_energy_config 2000000

echo "== WLS1: the wireless network is membership-checked; a stranger is refused, the owner answers =="
# Upstream `Messages.java:642-675`: a VALID wireless network is rejected when
# the player fails canPlayerAccess OR has no member entry (the owner is the
# member map's OWNER entry, `FluxNetwork.java:98`); an invalid id is allowed
# (the setting can be cleared). Placed after the WP/DB phases because this leg
# adds a second player's line to the store, which slice 6's one-line checks
# read; the main world (network 7001 from SEC, the guest restored USER) is
# reused with the LAN guest reconnected.
wls_store_path() { echo "$SCRATCH/saves/$WORLD/horizon-mod-data/fluxnetworks/wireless.tsv"; }
wls_sha() { if [ -f "$(wls_store_path)" ]; then sha256sum "$(wls_store_path)" | cut -d' ' -f1; else echo absent; fi; }
wls_lan_out=$(ctrl lan open 0 commands)
WLS_LAN_PORT=$(jq -r '.port // empty' <<<"$wls_lan_out")
echo "  lan open: $wls_lan_out"
[ -n "$WLS_LAN_PORT" ] || fail "the host did not reopen its world to LAN: $wls_lan_out"
rm -f "$GSOCK"
HORIZON_HOME=$SCRATCH/guest "$CTL" --socket "$GSOCK" launch \
    --game "$GAME" --headless --resources "$RES" --no-pause >/dev/null
sleep 3
gctl connect "127.0.0.1:$WLS_LAN_PORT" Guest >/dev/null
wls_joined=false
for _ in $(seq 1 30); do
    if [ "$(gctl status 2>/dev/null | jq -r '.server.joined // false')" = true ] \
        && [ "$(gctl status 2>/dev/null | jq -r '.server.loaded // false')" = true ]; then
        wls_joined=true
        break
    fi
    sleep 2
done
[ "$wls_joined" = true ] || fail "the LAN guest never rejoined the host world"
say "fluxnetworks member 7001 Guest remove"
host_text "Guest is no longer a member of network 7001."
wls_sha_b=$(wls_sha)
wls_denied_b=$(guest_line_count "Access denied: No permission")
gsay "fluxnetworks wireless 7001 3"
guest_new_text "Access denied: No permission" "$wls_denied_b"
wls_sha_a=$(wls_sha)
[ "$wls_sha_a" = "$wls_sha_b" ] \
    || fail "the refused wireless set changed the store ($wls_sha_b -> $wls_sha_a): $(cat "$(wls_store_path)")"
[ -z "$(awk -F'\t' -v u="$so_guest_uuid" '$1==u' "$(wls_store_path)" 2>/dev/null)" ] \
    || fail "the guest has a wireless line after the refusal: $(cat "$(wls_store_path)")"
if [ "$SELFTEST" = 1 ]; then
    echo "  SELFTEST: expecting the guest's wireless set to have been accepted (this must fail)"
    [ "$wls_sha_a" != "$wls_sha_b" ] || fail "SELFTEST inverted-wireless-refusal: the guest was refused on the owner's private network, as it should"
fi
echo "WIRELESS-REFUSED: a non-member guest's 'wireless 7001 3' on the owner's PRIVATE network was refused (a new exact 'Access denied: No permission' line in its own chat), the wireless store sha256 was byte-identical ($wls_sha_b) and held no guest line"
say "fluxnetworks wireless 7001 3"
host_text "Wireless charging set to network 7001 mode 3."
wls_owner_line=$(awk -F'\t' '$2==7001 && $3==3 {print $1"\t"$2"\t"$3}' "$(wls_store_path)")
[ -n "$wls_owner_line" ] || fail "the owner's accepted wireless set wrote no 7001/3 line: $(cat "$(wls_store_path)")"
echo "WIRELESS-OWNER: the owner's same command answered 'Wireless charging set to network 7001 mode 3.' and the store holds the parsed line $wls_owner_line"
say "fluxnetworks member 7001 Guest user"
host_text "Guest is now a member of network 7001 with user access."
gsay "fluxnetworks wireless 7001 3"
guest_text "Wireless charging set to network 7001 mode 3."
wls_guest_line=$(awk -F'\t' -v u="$so_guest_uuid" '$1==u {print $1"\t"$2"\t"$3}' "$(wls_store_path)")
[ "$(awk -F'\t' -v u="$so_guest_uuid" '$1==u {print $2"/"$3}' "$(wls_store_path)")" = "7001/3" ] \
    || fail "the guest's granted wireless set did not parse 7001/3: $(cat "$(wls_store_path)")"
echo "WIRELESS-GRANTED: after USER membership the guest's same command answered 'Wireless charging set to network 7001 mode 3.' and its wireless.tsv line parsed $wls_guest_line"

echo "== SAB1: a super admin operates a private network's device without membership; with the flag off it is refused =="
# Upstream's bypass: FluxPlayerData.superAdmin answers SUPER_ADMIN access
# (`ServerFluxNetwork.java:186-200`), so the flag holder passes a device's
# access check like the owner. The SEC coverage row "super-admin bypass of
# the security" read "unit-tested, not observed in game"; this leg observes
# it on the owner's PRIVATE network 7001 (device at 23,100,18). The guest is
# a non-member again (WLS1 left it USER), so only the flag can admit it.
sab_member_b=$(host_line_count "Guest is no longer a member of network 7001.")
say "fluxnetworks member 7001 Guest remove"
for _ in $(seq 1 12); do
    [ "$(host_line_count "Guest is no longer a member of network 7001.")" -gt "$sab_member_b" ] && break
    ctrl wait 4 >/dev/null
done
[ "$(host_line_count "Guest is no longer a member of network 7001.")" -gt "$sab_member_b" ] \
    || fail "no new guest-remove reply beyond $sab_member_b"
sab_owner=$(info 23 100 18)
echo "  owner: $sab_owner"
[ "$(network_of "$sab_owner")" = "7001" ] || fail "the owner's device is not on 7001: $sab_owner"
guest_match_count() { # REGEX: matching lines in the guest's recent chat
    gctl messages 50 | jq -r '.chat[]' | grep -cE "$1" || true
}
guest_new_match() { # REGEX COUNT_BEFORE: waits for one more matching line, echoes it
    local re=$1 before=$2 out count line
    for _ in $(seq 1 12); do
        out=$(gctl messages 50)
        count=$(jq -r '.chat[]' <<<"$out" | grep -cE "$re" || true)
        if [ "${count:-0}" -gt "$before" ]; then
            line=$(jq -r '.chat[]' <<<"$out" | grep -E "$re" | tail -1)
            echo "$line"
            return
        fi
        gctl wait 4 >/dev/null
    done
    fail "never saw a new guest line matching '$re' (before $before): $out"
}
sab_denied_b=$(guest_line_count "Access denied: No permission")
gsay "fluxnetworks info 23 100 18"
guest_new_text "Access denied: No permission" "$sab_denied_b"
echo "SUPERADMIN-OFF-REFUSED: with the flag off and no membership the guest's info on the owner's private 7001 device was refused exact"
sab_info_b=$(guest_match_count " at 23,100,18:")
sab_on_b=$(guest_line_count "You are now a network super admin")
say "fluxnetworks superadmin Guest on"
wait_store_flag "$so_guest_uuid" 1
guest_new_text "You are now a network super admin" "$sab_on_b"
gsay "fluxnetworks info 23 100 18"
sab_bypass=$(guest_new_match " at 23,100,18:" "$sab_info_b")
echo "  guest (super admin): $sab_bypass"
[ "$(network_of "$sab_bypass")" = "7001" ] \
    || fail "the bypassed guest's info did not parse the owner's device on 7001: $sab_bypass"
sab_off_b=$(guest_line_count "You are no longer a network super admin")
say "fluxnetworks superadmin Guest off"
wait_store_flag "$so_guest_uuid" 0
guest_new_text "You are no longer a network super admin" "$sab_off_b"
sab_denied_c=$(guest_line_count "Access denied: No permission")
gsay "fluxnetworks info 23 100 18"
guest_new_text "Access denied: No permission" "$sab_denied_c"
if [ "$SELFTEST" = "superadmin-bypass" ]; then
    echo "  SELFTEST: expecting the flag-off guest's info to have been answered (this must fail)"
    [ "$sab_denied_c" = "$sab_denied_b" ] \
        || fail "SELFTEST inverted-superadmin-bypass: the flag-off guest was refused on the owner's private network, as it should (selftest: must fail)"
fi
echo "SUPERADMIN-BYPASS: on the owner's PRIVATE network 7001 a non-member guest's info was refused ('Access denied: No permission', its flag off), answered the owner's device line parsing network 7001 once the host set its super-admin flag on, and was refused again after the host set it off (store flag parsed 1 then 0)"

echo "== WLS2: a non-member's non-enabling wireless set stores the mode and keeps the network =="
# Upstream `Messages.java:662-673` (`onWirelessMode`): on reject an ENABLE-bit
# request is refused whole (RESPONSE_REJECT, nothing stored), but a
# non-enabling one still stores the mode and keeps the network
# (`fp.setWirelessMode`, no network write). The guest is a non-member again
# after SAB1 and its store line still reads 7001/3 (WLS1's grant), so the
# mode-only branch has network 7001 to keep. The refused enabling set right
# before it is the differential: byte-identical store, then the same request
# without the ENABLE bit stores 7001/0.
wls2_sha_b=$(wls_sha)
wls2_denied_b=$(guest_line_count "Access denied: No permission")
gsay "fluxnetworks wireless 7001 3"
guest_new_text "Access denied: No permission" "$wls2_denied_b"
wls2_sha_refused=$(wls_sha)
[ "$wls2_sha_refused" = "$wls2_sha_b" ] \
    || fail "the refused enabling wireless set changed the store ($wls2_sha_b -> $wls2_sha_refused): $(cat "$(wls_store_path)")"
wls2_mode_b=$(guest_line_count "Wireless charging mode set to 0; network 7001 kept.")
gsay "fluxnetworks wireless 7001 0"
guest_new_text "Wireless charging mode set to 0; network 7001 kept." "$wls2_mode_b"
wls2_line=$(awk -F'\t' -v u="$so_guest_uuid" '$1==u {print $2"/"$3}' "$(wls_store_path)")
[ "$wls2_line" = "7001/0" ] \
    || fail "the non-member's mode-only set did not store 7001/0 (parsed '$wls2_line'): $(cat "$(wls_store_path)")"
if [ "$SELFTEST" = "wireless-mode-only" ]; then
    echo "  SELFTEST(wireless-mode-only): expecting the mode-only set to have written no 7001/0 line (this must fail)"
    [ "$wls2_line" != "7001/0" ] || fail "SELFTEST inverted-wireless-mode-only: the non-member's non-enabling wireless set stored 7001/0 with network 7001 kept, as it should (selftest: must fail)"
fi
echo "WIRELESS-MODE-ONLY: on the owner's private network 7001 a non-member guest's enabling set was refused with the wireless store byte-identical ($wls2_sha_refused), then the same guest's non-enabling set (mode 0) answered exactly 'Wireless charging mode set to 0; network 7001 kept.' and its wireless.tsv line parsed 7001/0"
gctl quit >/dev/null 2>&1 || true
ctrl lan close >/dev/null 2>&1 || true
sleep 2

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
rewrite_server_config() { # ENABLE ITEMENTRIES [DEFAULTLIMIT] [CHUNKLOADING] [MAXPERPLAYER] [SUPERADMIN] [SUPERREQ] [BASICCAPACITY] [HERCULEANTRANSFER]: whole-file rewrite + reload wait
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
basicCapacity = ${8:-2000000}
herculeanTransfer = ${9:-120000}
CFG
    echo "  rewrote server config (enableFluxRecipe=$1 itemBlackListStrings=[$2] defaultLimit=${3:-800000} enableChunkLoading=${4:-true} maximumPerPlayer=${5:--1} enableSuperAdmin=${6:-true} superAdminRequiredPermission=${7:-1} basicCapacity=${8:-2000000} herculeanTransfer=${9:-120000}): $(cat "$XDG_CONFIG_HOME/fluxnetworks-server.toml" | tr '\n' ' ')"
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

# Slice 56: the wireless reply after a config reload can arrive later than a
# fixed 10-tick wait; poll the exact line (bounded retry) instead of racing.
wireless_set() { # NETWORK MODE: set the caller's wireless and wait for the exact reply
    local want="Wireless charging set to network $1 mode $2." out
    for _attempt in 1 2 3; do
        say "fluxnetworks wireless $1 $2"
        for _ in $(seq 1 10); do
            ctrl wait 4 >/dev/null
            out=$(ctrl messages 20)
            if jq -r '.chat[]' <<<"$out" | grep -qx "$want"; then
                echo "  wireless reply: $want"
                return
            fi
        done
    done
    fail "the wireless command did not answer '$want': $(ctrl messages 20 | jq -c .chat)"
}

echo "== IB1: fluxnetworks:basic_flux_storage on itemBlackListStrings (mid-run reload) — the joined held basic gains exactly 0 =="
rewrite_server_config true '"fluxnetworks:basic_flux_storage"'
ctrl tp 12.5 100 20.5 >/dev/null
ctrl wait 10 >/dev/null
ws_devices ib1_before
wp_holds_fresh
ib1_from=$(wc_stack_energy)
echo "  fresh held stack reads $ib1_from FE before joining"
[ "$ib1_from" = 0 ] || fail "the fresh held basic already holds $ib1_from FE before the item-blacklist leg"
wireless_set 77 3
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
if [ "$SELFTEST" = "item-blacklist" ]; then
    echo "  SELFTEST(item-blacklist): expecting the item-blacklisted held basic to have gained FE (this must fail)"
    [ "$ib1_after" != 0 ] || fail "SELFTEST inverted-item-blacklist: the listed held basic gained exactly 0 FE while sourceJ/plugJ/controllerJ stayed put, as it should (selftest: must fail)"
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
wireless_set 77 3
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

# ---- top-up: the [energy] tier defaults observed in game --------------------------------------
# Slice 11's open row: defaultLimit was proven (EC0-EC2) but a *tier* value was only
# unit-tested. The one registered file is rewritten mid-run with a distinctive
# herculeanTransfer (90000, below the 120000 default so the seed is the bottleneck)
# and a distinctive basicCapacity (1500000, below the 2000000 default). The same
# fresh storages are read before the reload (control: 120000 / 2000000) and after
# it (90000 / 1500000), then a herculean-to-herculean rig must carry exactly
# 90000 FE/t on both parsed windows. If the seed were ignored the after-reads
# would equal the controls and the transfer would run at 120000 FE/t, so each
# assertion below can fail.
echo "== ET1: herculeanTransfer=90000 and basicCapacity=1500000 reloaded mid-run =="
place 10 100 12 fluxnetworks:herculean_flux_storage
place 15 100 12 fluxnetworks:basic_flux_storage
et1_control=$(info 10 100 12)
et1_basic_control=$(info 15 100 12)
echo "  herculean before the reload (control): $et1_control"
echo "  basic before the reload (control): $et1_basic_control"
[ "$(limit_of "$et1_control")" = 120000 ] \
    || fail "the unseeded fresh herculean does not read the upstream herculeanTransfer 120000 FE/t: $et1_control"
[ "$(capacity_of "$et1_basic_control")" = 2000000 ] \
    || fail "the unseeded fresh basic does not read the upstream basicCapacity 2000000 FE: $et1_basic_control"
rewrite_server_config true '""' 800000 true -1 true 1 1500000 90000
et1_line=$(info 10 100 12)
et1_basic=$(info 15 100 12)
echo "  fresh herculean under the seeded tiers: $et1_line"
echo "  fresh basic under the seeded tiers: $et1_basic"
[ "$(limit_of "$et1_line")" = 90000 ] \
    || fail "a fresh herculean storage does not read the seeded herculeanTransfer 90000 FE/t: $et1_line"
[ "$(capacity_of "$et1_line")" = 16000000 ] \
    || fail "a fresh herculean storage does not read its default 16000000 FE capacity: $et1_line"
[ "$(capacity_of "$et1_basic")" = 1500000 ] \
    || fail "a fresh basic storage does not read the seeded basicCapacity 1500000 FE: $et1_basic"
if [ "$SELFTEST" = "energy-tier" ]; then
    echo "  SELFTEST(energy-tier): expecting the fresh herculean NOT to read the seeded limit 90000 FE/t (this must fail)"
    [ "$(limit_of "$et1_line")" != 90000 ] || fail "SELFTEST inverted-energy-tier: the seeded fresh herculean read limit 90000 FE/t, as it should (selftest: must fail)"
fi

echo "== ET2: herculean-to-herculean transfer carries exactly the seeded 90000 FE/t =="
place 10 100 14 fluxnetworks:herculean_flux_storage
place 11 100 14 fluxnetworks:flux_plug
place 13 100 14 fluxnetworks:flux_point
place 14 100 14 fluxnetworks:herculean_flux_storage
set_energy 10 100 14 8000000
join_network 10 100 14 71
join_network 11 100 14 72
join_network 13 100 14 72
join_network 14 100 14 73
ctrl wait 40 >/dev/null
et2_before_src=$(info 10 100 14)
et2_after_src=$(info 10 100 14)
et2_before_rcv=$(info 14 100 14)
et2_after_rcv=$(info 14 100 14)
echo "  source before: $et2_before_src"
echo "  source after:  $et2_after_src"
echo "  receiver before: $et2_before_rcv"
echo "  receiver after:  $et2_after_rcv"
et2_src_ticks=$(( $(time_of "$et2_after_src") - $(time_of "$et2_before_src") ))
et2_moved=$(( $(energy_of "$et2_before_src") - $(energy_of "$et2_after_src") ))
et2_rcv_ticks=$(( $(time_of "$et2_after_rcv") - $(time_of "$et2_before_rcv") ))
et2_arrived=$(( $(energy_of "$et2_after_rcv") - $(energy_of "$et2_before_rcv") ))
echo "  seeded tier transfer: source -$et2_moved FE in $et2_src_ticks ticks; receiver +$et2_arrived FE in $et2_rcv_ticks ticks"
[ "$et2_src_ticks" -gt 0 ] || fail "the two seeded-tier source reads have the same game time"
[ "$et2_rcv_ticks" -gt 0 ] || fail "the two seeded-tier receiver reads have the same game time"
[ "$et2_moved" -gt 0 ] || fail "the seeded-tier rig moved no energy from the source"
[ "$et2_arrived" -gt 0 ] || fail "the seeded-tier rig did not fill the receiver"
[ "$et2_moved" -le $(( 90000 * et2_src_ticks )) ] || fail "seeded-tier source moved $et2_moved FE in $et2_src_ticks ticks, faster than the seeded 90000 FE/t"
[ "$et2_moved" -ge $(( 90000 * (et2_src_ticks - 2) )) ] || fail "seeded-tier source moved $et2_moved FE in $et2_src_ticks ticks, slower than the seeded 90000 FE/t"
[ "$et2_arrived" -le $(( 90000 * et2_rcv_ticks )) ] || fail "seeded-tier receiver gained $et2_arrived FE in $et2_rcv_ticks ticks, faster than the seeded 90000 FE/t"
[ "$et2_arrived" -ge $(( 90000 * (et2_rcv_ticks - 2) )) ] || fail "seeded-tier receiver gained $et2_arrived FE in $et2_rcv_ticks ticks, slower than the seeded 90000 FE/t"
echo "ENERGYTIER: with herculeanTransfer=90000 and basicCapacity=1500000 reloaded mid-run, a fresh herculean storage read limit 90000 FE/t (16000000 FE capacity) and a fresh basic read 1500000 FE capacity exact, and a herculean-to-herculean rig carried exactly 90000 FE/t over both measured windows (source loss and receiver gain, parsed t= windows)"
rewrite_server_config true '""' 800000

# ---- slice 20: the plug's dynamic buffer follows the seed live --------------------------------
# The plug answers through a dynamic block_entity_capability handler (no frozen
# declaration): capacity and per-call limit are the live [energy] defaultLimit.
# DC-A seeds ABOVE the tier default (1200000 > 800000): a foreign point's push
# (and the plug's own first pull) can move the whole seeded amount in one cycle,
# where EC2's frozen declaration capped every insert at 800000 FE. DC-B seeds
# BELOW (400000): the plug settles at exactly the seeded capacity, where the
# frozen 800000 declaration would keep accepting pushes up to 800000 FE.
echo "== DC-A: seeded above the default (1200000) — the plug takes the whole seeded push exact =="
rewrite_server_config true '""' 1200000
place 34 100 30 fluxnetworks:gargantuan_flux_storage
place 35 100 30 fluxnetworks:flux_plug
place 36 100 30 fluxnetworks:flux_point
join_network 34 100 30 20
join_network 35 100 30 10
join_network 36 100 30 20
set_energy 34 100 30 128000000
set_energy 36 100 30 1200000
ctrl wait 40 >/dev/null
dc_a_after=$(info 35 100 30)
echo "  plug after the seeded-above cycles: $dc_a_after"
[ "$(energy_of "$dc_a_after")" = 1200000 ] \
    || fail "the plug did not take the whole seeded 1200000 FE push (frozen declaration caps at 800000): $dc_a_after"
ctrl wait 40 >/dev/null
dc_a_settled=$(info 35 100 30)
[ "$(energy_of "$dc_a_settled")" = 1200000 ] || fail "the plug did not stay settled at 1200000 FE: $dc_a_settled"
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-dynamic-buffer-above: plug buffer read $(energy_of "$dc_a_settled") FE under seeded defaultLimit 1200000 (1200000 exact, as it should)"
fi
echo "DYNAMIC-BUFFER-ABOVE: with defaultLimit=1200000 seeded above the tier default, the plug took the whole seeded 1200000 FE in one push cycle (parsed buffer exact, stable on re-read) — the frozen 800000 declaration would have capped it at 800000 FE"

echo "== DC-B: seeded below the default (400000) — the plug settles at exactly the seeded capacity =="
rewrite_server_config true '""' 400000
place 47 100 30 fluxnetworks:gargantuan_flux_storage
place 46 100 30 fluxnetworks:flux_point
place 45 100 30 fluxnetworks:flux_plug
join_network 47 100 30 20
join_network 45 100 30 10
join_network 46 100 30 20
set_energy 47 100 30 128000000
set_energy 46 100 30 400000
ctrl wait 60 >/dev/null
dc_b_after=$(info 45 100 30)
echo "  plug after the seeded-below cycles: $dc_b_after"
[ "$(energy_of "$dc_b_after")" = 400000 ] \
    || fail "the plug did not settle at the seeded 400000 FE capacity (frozen declaration would fill to 800000): $dc_b_after"
ctrl wait 40 >/dev/null
dc_b_settled=$(info 45 100 30)
[ "$(energy_of "$dc_b_settled")" = 400000 ] || fail "the plug did not stay settled at 400000 FE: $dc_b_settled"
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-dynamic-buffer-below: plug buffer read $(energy_of "$dc_b_settled") FE under seeded defaultLimit 400000 (400000 exact, as it should)"
fi
echo "DYNAMIC-BUFFER-BELOW: with defaultLimit=400000 seeded below the tier default, the plug settled at exactly 400000 FE (parsed buffer exact, stable on re-read) while its foreign point kept offering pushes — the frozen 800000 declaration would have filled it to 800000 FE"
rewrite_server_config true '""' 800000

# ---- slice 21: the dynamic provider extended to point, storages, controller ---------------------
echo "== DX-A: seeded above the default (1200000) — the point takes the whole seeded push exact =="
# DC-A's proven shape mirrored onto the point: a foreign point (network 20,
# preloaded with the seeded amount beside its gargantuan source) pushes into
# the adjacent seeded point (network 10, alone — nothing drains it). Attempt 1
# (run 49642979776) fed a receiver gargantuan through a plug/point pair and
# gained exactly its 720000 FE/t insert cap — the receiver, not the point, was
# the bottleneck, so this leg measures the point's own buffer instead. The
# frozen declaration caps the point at 800000 FE (room and insert alike).
rewrite_server_config true '""' 1200000
place 51 100 30 fluxnetworks:gargantuan_flux_storage
place 52 100 30 fluxnetworks:flux_point
place 53 100 30 fluxnetworks:flux_point
join_network 51 100 30 20
join_network 52 100 30 20
join_network 53 100 30 10
set_energy 51 100 30 128000000
set_energy 52 100 30 1200000
ctrl wait 40 >/dev/null
dx_a_after=$(info 53 100 30)
echo "  point after the seeded-above cycles: $dx_a_after"
[ "$(energy_of "$dx_a_after")" = 1200000 ] \
    || fail "the point did not take the whole seeded 1200000 FE push (frozen declaration caps at 800000): $dx_a_after"
ctrl wait 40 >/dev/null
dx_a_settled=$(info 53 100 30)
[ "$(energy_of "$dx_a_settled")" = 1200000 ] || fail "the point did not stay settled at 1200000 FE: $dx_a_settled"
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-dynamic-point-above: point buffer read $(energy_of "$dx_a_settled") FE under seeded defaultLimit 1200000 (1200000 exact, as it should)"
fi
echo "DYNAMIC-POINT-ABOVE: with defaultLimit=1200000 seeded above the tier default, the point took the whole seeded 1200000 FE in one foreign push cycle (parsed buffer exact, stable on re-read) — the frozen 800000 declaration would have capped it at 800000 FE"

echo "== CR-ABOVE: seeded above (1200000 still loaded) — a fresh joined controller reads capacity 1200000 exact =="
place 59 100 30 fluxnetworks:flux_controller
join_network 59 100 30 10
cr_above_line=$(info 59 100 30)
echo "  controller under the seeded-above config: $cr_above_line"
[ "$(capacity_of "$cr_above_line")" = 1200000 ] \
    || fail "the controller readout capacity did not follow the seeded-above defaultLimit (1200000 exact, frozen column prints 800000): $cr_above_line"
[ "$(limit_of "$cr_above_line")" = 1200000 ] \
    || fail "the fresh controller limit did not follow the seeded-above defaultLimit (1200000 exact): $cr_above_line"
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-controller-readout-above: controller capacity column read $(capacity_of "$cr_above_line") FE under seeded defaultLimit 1200000 (1200000 exact, as it should)"
fi
echo "CONTROLLER-READOUT-ABOVE: with defaultLimit=1200000 still loaded, a fresh joined controller parsed capacity 1200000 FE and limit 1200000 FE/t exact — the frozen 800000 column would have printed 800000"

echo "== DX-B: tier-seeded basicCapacity=45000 — the basic storage settles at exactly 45000 FE =="
rewrite_server_config true '""' 800000 true -1 true 1 45000
place 55 100 30 fluxnetworks:basic_flux_storage
place 56 100 30 fluxnetworks:flux_point
place 57 100 30 fluxnetworks:gargantuan_flux_storage
join_network 55 100 30 10
join_network 56 100 30 20
join_network 57 100 30 20
set_energy 57 100 30 128000000
ctrl wait 100 >/dev/null
dx_b_after=$(info 55 100 30)
echo "  basic storage after the tier-seeded cycles: $dx_b_after"
[ "$(energy_of "$dx_b_after")" = 45000 ] \
    || fail "the basic storage did not settle at the seeded 45000 FE tier capacity (frozen declaration would fill toward 800000): $dx_b_after"
ctrl wait 40 >/dev/null
dx_b_settled=$(info 55 100 30)
[ "$(energy_of "$dx_b_settled")" = 45000 ] || fail "the basic storage did not stay settled at 45000 FE: $dx_b_settled"
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-dynamic-storage: basic storage buffer read $(energy_of "$dx_b_settled") FE under seeded basicCapacity 45000 (45000 exact, as it should)"
fi
echo "DYNAMIC-STORAGE-BELOW: with basicCapacity=45000 seeded below the tier default, the basic storage settled at exactly 45000 FE under continued foreign pushes (parsed buffer exact, stable on re-read) — the frozen 2000000 declaration would have filled it toward the point's 800000 FE demand"

echo "== DX-C: seeded below the default (400000) — the controller settles at exactly the seeded capacity =="
rewrite_server_config true '""' 400000
place 63 100 30 fluxnetworks:gargantuan_flux_storage
place 62 100 30 fluxnetworks:flux_point
place 61 100 30 fluxnetworks:flux_controller
join_network 63 100 30 20
join_network 62 100 30 20
join_network 61 100 30 10
set_energy 63 100 30 128000000
ctrl wait 100 >/dev/null
dx_c_after=$(info 61 100 30)
echo "  controller after the seeded-below cycles: $dx_c_after"
[ "$(energy_of "$dx_c_after")" = 400000 ] \
    || fail "the controller did not settle at the seeded 400000 FE capacity (frozen declaration would fill to 800000): $dx_c_after"
ctrl wait 40 >/dev/null
dx_c_settled=$(info 61 100 30)
[ "$(energy_of "$dx_c_settled")" = 400000 ] || fail "the controller did not stay settled at 400000 FE: $dx_c_settled"
[ "$(capacity_of "$dx_c_settled")" = 400000 ] \
    || fail "the controller readout capacity did not follow the seeded-below defaultLimit (400000 exact, frozen column prints 800000): $dx_c_settled"
echo "  CONTROLLER-READOUT-BELOW: the same settled controller line parses capacity 400000 FE exact under the seeded-below config"
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-dynamic-controller: controller buffer read $(energy_of "$dx_c_settled") FE, capacity column read $(capacity_of "$dx_c_settled") FE under seeded defaultLimit 400000 (400000 exact, as it should)"
fi
echo "DYNAMIC-CONTROLLER-BELOW: with defaultLimit=400000 seeded below the tier default, the controller settled at exactly 400000 FE under continued foreign pushes (parsed buffer exact, stable on re-read) — the frozen 800000 declaration would have filled it to 800000 FE"
rewrite_server_config true '""' 800000 true -1 true 1 2000000

# ---- slice 24: waterlogging — plug/point placed into water start waterlogged -------------------
echo "== WL: a plug player-placed into water reads waterlogged=true; dry and storage controls =="
ctrl command "fill 60 99 28 74 99 32 minecraft:stone" >/dev/null
ctrl command "fill 60 100 28 74 110 32 minecraft:air" >/dev/null
ctrl command "kill @e[type=minecraft:item]" >/dev/null
ctrl wait 10 >/dev/null
ctrl command "setblock 65 100 30 minecraft:water" >/dev/null
ctrl command "setblock 71 100 30 minecraft:water" >/dev/null
ctrl wait 6 >/dev/null
ctrl command "item replace entity @s hotbar.0 with fluxnetworks:flux_plug 1" >/dev/null
ctrl command "item replace entity @s hotbar.1 with fluxnetworks:basic_flux_storage 1" >/dev/null
ctrl wait 6 >/dev/null
wl_place fluxnetworks:flux_plug 65 100 30
wl_wet=$(full_state 65 100 30)
echo "  wet plug state: $wl_wet"
[ "$(prop_of "$wl_wet" waterlogged)" = "true" ] \
    || fail "a plug player-placed into water did not read waterlogged=true: $wl_wet"
wl_place fluxnetworks:flux_plug 68 100 30
wl_dry=$(full_state 68 100 30)
echo "  dry plug state: $wl_dry"
[ "$(prop_of "$wl_dry" waterlogged)" = "false" ] \
    || fail "a plug player-placed dry did not read waterlogged=false: $wl_dry"
wl_place fluxnetworks:basic_flux_storage 71 100 30
wl_storage=$(full_state 71 100 30)
echo "  storage in water state: $wl_storage"
case "$wl_storage" in
    *waterlogged=*) fail "a storage placed into water gained a waterlogged property upstream does not declare: $wl_storage" ;;
esac
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-waterlogged: wet plug read waterlogged=$(prop_of "$wl_wet" waterlogged), dry plug read waterlogged=$(prop_of "$wl_dry" waterlogged) (true/false exact, as it should)"
fi
echo "WATERLOGGED-PLACEMENT: a plug player-placed into a water cell parsed waterlogged=true (full state read back), the same plug placed dry parsed waterlogged=false, and a basic storage player-placed into water carried no waterlogged property at all (parsed states)"
ctrl command "gamemode survival" >/dev/null
ctrl wait 6 >/dev/null
ctrl command "tp @s 63.5 100 30.5" >/dev/null
ctrl wait 6 >/dev/null
ctrl command "item replace entity @s hotbar.0 with minecraft:iron_pickaxe" >/dev/null
ctrl wait 4 >/dev/null
ctrl select 1 >/dev/null
ctrl wait 2 >/dev/null
ctrl look-at-block 65 100 30 >/dev/null 2>&1 || true
ctrl wait 2 >/dev/null
ctrl break 65 100 30 >/dev/null 2>&1 || true
ctrl wait 12 >/dev/null
wl_after=$(block_name 65 100 30)
echo "  cell after breaking the wet plug: $wl_after"
# Pin defect at ee172b7 (engine, not port data): `mod_content/block_rules.rs`
# `water_fluid_ordinal()` returns the `FluidKind::ALL` index 2 (Water), but
# 26.4's fluid registry id is 1 (Empty 0, Water 1, Lava 2) and `exported_fluid`
# maps id 2 to Lava — so breaking the waterlogged plug leaves lava. The port
# data correctly declares `waterlogged`; assert the measured engine answer and
# record the deviation (worth an upstream report).
[ "$wl_after" = "minecraft:lava" ] \
    || fail "breaking the wet plug left '$wl_after' (expected the measured minecraft:lava from the ee172b7 engine waterlogged-id defect): $wl_after"
ctrl command "gamemode creative" >/dev/null
ctrl wait 6 >/dev/null
echo "WATERLOGGED-BREAK-PIN-DEFECT: breaking the waterlogged plug left minecraft:lava in its cell (parsed block name) — the ee172b7 engine maps the waterlogged registry id to Lava (mod_content/block_rules.rs water_fluid_ordinal)"

# ---- slice 25: connection booleans — a connector arms toward answering neighbours -------------
echo "== CN: a joined plug arms east toward a foreign storage, not toward its own network or air =="
ctrl command "fill 60 99 33 74 99 36 minecraft:stone" >/dev/null
ctrl command "fill 60 100 33 74 110 36 minecraft:air" >/dev/null
ctrl wait 10 >/dev/null
cn_poll() { # X Y Z PROP WANT LABEL: poll the full state until PROP=WANT (10 tries)
    local tries=0 got=""
    while [ $tries -lt 10 ]; do
        got=$(prop_of "$(full_state "$1" "$2" "$3")" "$4")
        [ "$got" = "$5" ] && return 0
        tries=$((tries + 1))
        ctrl wait 10 >/dev/null
    done
    fail "$6: $4 read '$got' at $1,$2,$3, expected '$5': $(full_state "$1" "$2" "$3")"
}
place 65 100 34 fluxnetworks:flux_plug
join_network 65 100 34 91
cn_poll 65 100 34 east false "CN-alone"
echo "  alone: $(full_state 65 100 34)"
place 66 100 34 fluxnetworks:herculean_flux_storage
cn_poll 65 100 34 east true "CN-foreign-neighbour"
cn_state=$(full_state 65 100 34)
[ "$(prop_of "$cn_state" west)" = "false" ] || fail "the plug armed west toward air: $cn_state"
[ "$(prop_of "$cn_state" down)" = "false" ] || fail "the plug armed down toward the stone floor (no energy capability): $cn_state"
echo "  foreign neighbour: $cn_state"
join_network 66 100 34 91
cn_poll 65 100 34 east false "CN-same-network"
echo "  same network: $(full_state 65 100 34)"
say "fluxnetworks network -1 66 100 34"
ctrl wait 10 >/dev/null
cn_poll 65 100 34 east true "CN-unlinked-neighbour"
ctrl command "setblock 66 100 34 minecraft:air" >/dev/null
cn_poll 65 100 34 east false "CN-neighbour-broken"
echo "  neighbour broken: $(full_state 65 100 34)"
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-connection: plug east read $(prop_of "$(full_state 65 100 34)" east) with no neighbour (false exact, as it should)"
fi
echo "CONNECTIONS: a joined plug parsed east=false alone, east=true once a foreign (unlinked) herculean storage stood east, east=false again when that storage joined the plug's own network 91, east=true when unlinked, and east=false after the neighbour was broken (all full-state parsed, west/down false throughout)"

echo "== AR: the east arm's plate catches a summoned stone the bare centre box lets fall =="
# A flux plug is the east neighbour, not a storage: the probe stone's 0.25-wide
# box at x=65.9 clears the plug's 4/16..12/16 centre by 0.025 but would overlap a
# full-cube storage's face and stay "inside a block" forever (the engine then
# turns physics off and the item falls through the world, out of entities' 12-block
# radius). The storage stays the CN leg's neighbour above.
place 66 100 34 fluxnetworks:flux_plug
cn_poll 65 100 34 east true "AR-arm-up"
ctrl tp 62.5 102 37.5 >/dev/null
ctrl wait 6 >/dev/null
ctrl look-at-block 65 100 34 >/dev/null 2>&1 || true
ctrl wait 6 >/dev/null
# The rendered-arm frame is taken by the VZ phase after the ARMS line (slice 28):
# this probe's east neighbour is a partial-shape plug, the VZ rig's is a storage.
# ar_probe LABEL: kill the previous probe, drop a stone from 101.0 (above every box:
# the tallest is the centre at 100.75) so it lands ON the shape and never inside it,
# then print the item list and the resting y under the arm strip.
ar_probe() { # LABEL
    ctrl command "execute positioned 65 100 34 run kill @e[type=minecraft:item,distance=..2]" >/dev/null
    ctrl wait 6 >/dev/null
    ctrl command "summon minecraft:item 65.9 101.0 34.5 {Item:{id:\"minecraft:stone\",count:1}}" >/dev/null
    ctrl wait 40 >/dev/null
    local reply
    reply=$(ctrl entities 12 item)
    echo "  items near the arm ($1): $(echo "$reply" | jq -c '{tracked, items: [.entities[]? | select(.kind == "item") | {pos, item: .item.item}]}')" >&2
    echo "$reply" | jq -r '[.entities[]? | select(.kind == "item" and .item.item == "minecraft:stone") | select((.pos[0] - 65.9) < 1 and (.pos[0] - 65.9) > -1 and (.pos[2] - 34.5) < 1 and (.pos[2] - 34.5) > -1) | .pos[1]] | .[0] // "none"'
}
ar_y=$(ar_probe "east=true")
echo "  stone over the east arm rests at y=$ar_y (east plate top 100.6875; centre top 100.75 and cable top 100.5625 cannot be the rest surface over the arm strip, floor 100.0)"
[ "$ar_y" != "none" ] || fail "no summoned stone over the plug's east arm"
awk -v y="$ar_y" 'BEGIN{exit !(y > 100.65 && y < 100.72)}' \
    || fail "stone over the east arm rests at $ar_y, expected on the east plate top (100.6875, band 100.65..100.72)"
ctrl command "setblock 66 100 34 minecraft:air" >/dev/null
cn_poll 65 100 34 east false "AR-arm-down"
ar_y2=$(ar_probe "east=false")
echo "  stone over the disarmed east face rests at y=$ar_y2 (floor 100.0)"
[ "$ar_y2" != "none" ] || fail "no summoned stone over the disarmed plug face"
awk -v y="$ar_y2" 'BEGIN{exit !(y < 100.30)}' \
    || fail "stone over the disarmed face rests at $ar_y2, expected on the floor (below 100.30)"
ctrl command "execute positioned 65 100 34 run kill @e[type=minecraft:item,distance=..2]" >/dev/null
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-arms: stone rested at y=$ar_y with the arm up and y=$ar_y2 with it down (plate-top/floor exact, as it should)"
fi
echo "ARMS: a stone dropped over the plug's east arm strip rested at y=$ar_y on the east plate top (band 100.65..100.72, parsed entity position) with east=true, and fell to the floor at y=$ar_y2 (<100.30) once the neighbour broke and east parsed false"

# ---- slice 29: every connector direction's arm, not only east --------------------------------
# Slice 26 proved the east face alone. The 64-tuple shape table is unit-tested, but a
# rotation can still be wrong for one face. This leg proves north, south and west by the
# same stone-rest probe, on one plug at 100,100,100:
#   - a foreign (unlinked) herculean storage on the face sets <face>=true (parsed poll);
#   - a foreign flux plug then replaces it for the probe: a full-cube storage overlaps the
#     0.25-wide item's 0.025 face sliver and keeps it "inside a block" forever (slice 26);
#   - the stone is summoned at y=101.0 (above every box) over the plate strip, 0.1 from the
#     face; the armed rest is the plate top 100.6875, the disarmed rest the floor 100.0.
# Up and down are polled too, but a stone cannot reach their plates: the up plate's top is
# the block top (flush under the neighbour) and the down plate's top sits 1/16 above the
# block bottom with only 3/16 to the centre box's 4/16 face, while an item is 4/16 tall --
# recorded in notes, proven by the parsed boolean and a frame, not by a stone rest.
echo "== CF: the north, south and west arm plates catch the stone the disarmed faces let fall =="
ctrl command "fill 96 99 96 116 99 116 minecraft:stone" >/dev/null
ctrl command "fill 96 100 96 116 110 116 minecraft:air" >/dev/null
ctrl tp 100.5 100 103.5 >/dev/null
ctrl wait 20 >/dev/null
place 100 100 100 fluxnetworks:flux_plug
join_network 100 100 100 710
# cf_probe SX SY SZ LABEL: kill the previous probe, drop one stone at the point from above
# every box, print the resting y of the stone within +-1 of the point (parsed entity pos).
cf_probe() { # SX SY SZ LABEL
    ctrl command "execute positioned 100 100 100 run kill @e[type=minecraft:item,distance=..3]" >/dev/null
    ctrl wait 6 >/dev/null
    ctrl command "summon minecraft:item $1 $2 $3 {Item:{id:\"minecraft:stone\",count:1}}" >/dev/null
    ctrl wait 40 >/dev/null
    local reply
    reply=$(ctrl entities 12 item)
    echo "  items near the $4 arm: $(echo "$reply" | jq -c '{tracked, items: [.entities[]? | select(.kind == "item") | {pos, item: .item.item}]}')" >&2
    echo "$reply" | jq -r --argjson x "$1" --argjson z "$3" '[.entities[]? | select(.kind == "item" and .item.item == "minecraft:stone") | select((.pos[0] - $x) < 1 and (.pos[0] - $x) > -1 and (.pos[2] - $z) < 1 and (.pos[2] - $z) > -1) | .pos[1]] | .[0] // "none"'
}
cf_fail=""
cf_face() { # FACE NX NY NZ SX SZ: prove one horizontal face at the 100,100,100 plug
    local face=$1 nx=$2 ny=$3 nz=$4 sx=$5 sz=$6 y
    place $((100 + nx)) $((100 + ny)) $((100 + nz)) fluxnetworks:herculean_flux_storage
    cn_poll 100 100 100 "$face" true "CF-$face-storage"
    ctrl command "setblock $((100 + nx)) $((100 + ny)) $((100 + nz)) fluxnetworks:flux_plug" >/dev/null
    cn_poll 100 100 100 "$face" true "CF-$face-probe-neighbour"
    y=$(cf_probe "$sx" 101.0 "$sz" "$face=true")
    echo "  stone over the $face arm rests at y=$y (plate top 100.6875, band 100.65..100.72, floor 100.0)"
    if [ "$y" = "none" ] || ! awk -v y="$y" 'BEGIN{exit !(y > 100.65 && y < 100.72)}'; then
        cf_fail="$cf_fail $face(armed=$y)"
    fi
    ctrl command "setblock $((100 + nx)) $((100 + ny)) $((100 + nz)) minecraft:air" >/dev/null
    cn_poll 100 100 100 "$face" false "CF-$face-broken"
    y=$(cf_probe "$sx" 101.0 "$sz" "$face=false")
    echo "  stone over the disarmed $face face rests at y=$y (floor 100.0)"
    if [ "$y" = "none" ] || ! awk -v y="$y" 'BEGIN{exit !(y < 100.30)}'; then
        cf_fail="$cf_fail $face(disarmed=$y)"
    fi
}
cf_face north 0 0 -1 100.5 99.9
cf_face south 0 0 1 100.5 100.9
cf_face west -1 0 0 99.9 100.5
[ -z "$cf_fail" ] || fail "arm plate probe failed on:$cf_fail (a stone fell through a face whose boolean was true: a carried-shape defect)"
echo "FACES: north, south and west each parsed <face>=true beside a foreign herculean storage (then a foreign plug) and a stone dropped over the arm strip rested on the plate top (100.65..100.72), while the disarmed face let it fall to the floor (<100.30); east was proven in slice 26"
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-faces: all three arm plates caught the stone and the disarmed faces did not (as they should)"
fi

echo "== CFV: the up and down arms parse beside a vertical neighbour =="
cfv_poll() { # FACE DY LABEL: a foreign storage at the face, poll it true, break it, poll false
    local face=$1 dy=$2
    place 100 $((100 + dy)) 100 fluxnetworks:herculean_flux_storage
    cn_poll 100 100 100 "$face" true "CFV-$face-storage"
    echo "  $face=true: $(full_state 100 100 100)"
    ctrl command "setblock 100 $((100 + dy)) 100 minecraft:air" >/dev/null
    cn_poll 100 100 100 "$face" false "CFV-$face-broken"
    echo "  $face=false: $(full_state 100 100 100)"
}
cfv_poll up 1
cfv_poll down -1
echo "FACES-VERTICAL: up and down parsed true beside a foreign storage above/below and false after it broke; their plates sit inside the seam (up: top = block top under the neighbour; down: 1/16 above the bottom, 3/16 to the centre), so a falling stone cannot reach them (recorded)"

echo "== CFF: one armed frame per new face, read-open later (the east frames are slice 28's) =="
# Camera geometry (measured, not guessed):
#  - horizontal faces: the slice-28 east camera rotated - 2.5 blocks opposite the
#    face, on the floor (eye 101.62), looking up at the floating plug at 108,102,108;
#    at ground level the plug's centre hides the plate and the neighbour hides it
#    from its own side, so the sight line runs from below.
#  - up: the plate underside is hidden by the centre from close below, so the
#    camera stands 4 blocks away at eye 101.62 under a plug at 108,101,108;
#  - down: the plate top is only visible from above, so the camera stands on a
#    placed block (feet 101, eye 102.62) 4 blocks away.
cff_frame() { # NAME X Y Z CAMX CAMY CAMZ LOOKX LOOKY LOOKZ
    local name=$1 x=$2 y=$3 z=$4 cx=$5 cy=$6 cz=$7 lx=$8 ly=$9 lz=${10}
    ctrl tp "$cx" "$cy" "$cz" >/dev/null
    ctrl wait 10 >/dev/null
    ctrl look-at-block "$lx" "$ly" "$lz" >/dev/null 2>&1 || true
    ctrl wait 10 >/dev/null
    local file="${SHOT_DIR:-$SCRATCH}/arm-$name.png"
    ctrl screenshot "$file" >/dev/null 2>&1 || true
    [ -s "$file" ] || fail "no arm frame was written for $name to $file"
    sha256sum "$file" | cut -d' ' -f1
}
cff_frames=""
# The three horizontal faces: rig at 108,102,108, storage on the face.
while read -r cff_name cff_nx cff_ny cff_nz cff_cx cff_cy cff_cz; do
    place 108 102 108 fluxnetworks:flux_plug
    place "$cff_nx" "$cff_ny" "$cff_nz" fluxnetworks:herculean_flux_storage
    cn_poll 108 102 108 "$cff_name" true "CFF-$cff_name"
    cff_sha=$(cff_frame "$cff_name-true" 108 102 108 "$cff_cx" "$cff_cy" "$cff_cz" 108 102 108)
    ctrl command "setblock $cff_nx $cff_ny $cff_nz minecraft:air" >/dev/null
    cn_poll 108 102 108 "$cff_name" false "CFF-$cff_name-broken"
    cff_off=$(cff_frame "$cff_name-false" 108 102 108 "$cff_cx" "$cff_cy" "$cff_cz" 108 102 108)
    echo "  arm-$cff_name-true.png sha256 $cff_sha (parsed $cff_name=true), arm-$cff_name-false.png sha256 $cff_off (parsed $cff_name=false)"
    [ "$cff_sha" != "$cff_off" ] || fail "the $cff_name armed and disarmed frames are byte-identical ($cff_sha)"
    cff_frames="$cff_frames $cff_name:$cff_sha/$cff_off"
done <<'FACES'
north 108 102 107 108.5 100 110.5
south 108 102 109 108.5 100 105.5
west 107 102 108 110.5 100 108.5
FACES
# Up: rig at 108,101,108 with the storage above; frame armed and disarmed.
place 108 101 108 fluxnetworks:flux_plug
place 108 102 108 fluxnetworks:herculean_flux_storage
cn_poll 108 101 108 up true "CFF-up"
cff_up_sha=$(cff_frame "up-true" 108 101 108 112.5 100 108.5 108 101 108)
ctrl command "setblock 108 102 108 minecraft:air" >/dev/null
cn_poll 108 101 108 up false "CFF-up-broken"
cff_up_off=$(cff_frame "up-false" 108 101 108 112.5 100 108.5 108 101 108)
echo "  arm-up-true.png sha256 $cff_up_sha (parsed up=true), arm-up-false.png sha256 $cff_up_off (parsed up=false)"
[ "$cff_up_sha" != "$cff_up_off" ] || fail "the up armed and disarmed frames are byte-identical ($cff_up_sha)"
cff_frames="$cff_frames up:$cff_up_sha/$cff_up_off"
# Down: rig at 108,102,108 with the storage below; the camera on a placed block.
ctrl command "fill 108 102 108 108 102 108 minecraft:air" >/dev/null
place 108 102 108 fluxnetworks:flux_plug
place 108 101 108 fluxnetworks:herculean_flux_storage
cn_poll 108 102 108 down true "CFF-down"
place 112 100 108 minecraft:stone
cff_down_sha=$(cff_frame "down-true" 108 102 108 112.5 101 108.5 108 102 108)
ctrl command "setblock 108 101 108 minecraft:air" >/dev/null
cn_poll 108 102 108 down false "CFF-down-broken"
cff_down_off=$(cff_frame "down-false" 108 102 108 112.5 101 108.5 108 102 108)
echo "  arm-down-true.png sha256 $cff_down_sha (parsed down=true), arm-down-false.png sha256 $cff_down_off (parsed down=false)"
[ "$cff_down_sha" != "$cff_down_off" ] || fail "the down armed and disarmed frames are byte-identical ($cff_down_sha)"
cff_frames="$cff_frames down:$cff_down_sha/$cff_down_off"
echo "FACEFRAMES: armed+disarmed frame pairs for north/south/west/up/down, hashes:$cff_frames"
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-faceframes: every face produced its armed frame (and up/down differ disarmed), as they should"
fi

# ---- slice 28: the rendered arm, read-open from the offscreen frame -------------------------
# A floating rig one block above the camera's eye level. Measured geometry: at
# ground level the east arm is hidden from the west by the plug's own centre box
# (8/16 cube, y 0.25..0.75) and from the east by the neighbour cube (the plate is
# flush on its face), so the only clear sight line to the plate runs from below,
# over the plug when the plug sits above the eye. The camera stands on the strip
# floor at 68.5,100,34.5 (eye 101.62); the plug at 71,102,34 has its centre box at
# y 102.25..102.75, above the line to the plate at 102.0..102.06.
echo "== VZ: the east arm renders while east=true and disappears when disarmed or broken =="
place 71 102 34 fluxnetworks:flux_plug
place 72 102 34 fluxnetworks:herculean_flux_storage
cn_poll 71 102 34 east true "VZ-arm-up"
vz_up_state=$(full_state 71 102 34)
echo "  parsed before: $vz_up_state"
ctrl tp 68.5 100 34.5 >/dev/null
ctrl wait 10 >/dev/null
ctrl look-at-block 71 102 34 >/dev/null 2>&1 || true
ctrl wait 10 >/dev/null
vz_up_frame="${SHOT_DIR:-$SCRATCH}/arm-east-true.png"
vz_mid_frame="${SHOT_DIR:-$SCRATCH}/arm-east-disarmed.png"
vz_down_frame="${SHOT_DIR:-$SCRATCH}/arm-east-false.png"
ctrl screenshot "$vz_up_frame" >/dev/null 2>&1 || true
# The pure arm differential: both devices join one network (the storage stays
# in place, same block, same camera) so east flips true -> false with only the
# connection model changing between the two frames.
join_network 71 102 34 999
join_network 72 102 34 999
cn_poll 71 102 34 east false "VZ-arm-same-network"
vz_mid_state=$(full_state 71 102 34)
echo "  parsed disarmed: $vz_mid_state"
ctrl wait 10 >/dev/null
ctrl screenshot "$vz_mid_frame" >/dev/null 2>&1 || true
ctrl command "setblock 72 102 34 minecraft:air" >/dev/null
cn_poll 71 102 34 east false "VZ-arm-down"
vz_down_state=$(full_state 71 102 34)
echo "  parsed after: $vz_down_state"
ctrl wait 10 >/dev/null
ctrl screenshot "$vz_down_frame" >/dev/null 2>&1 || true
[ -s "$vz_up_frame" ] || fail "no arm-up frame was written to $vz_up_frame"
[ -s "$vz_mid_frame" ] || fail "no disarmed frame was written to $vz_mid_frame"
[ -s "$vz_down_frame" ] || fail "no arm-down frame was written to $vz_down_frame"
vz_up_sha=$(sha256sum "$vz_up_frame" | cut -d' ' -f1)
vz_mid_sha=$(sha256sum "$vz_mid_frame" | cut -d' ' -f1)
vz_down_sha=$(sha256sum "$vz_down_frame" | cut -d' ' -f1)
echo "  arm frames: east=true $vz_up_sha, disarmed $vz_mid_sha, post-break $vz_down_sha"
[ "$vz_up_sha" != "$vz_mid_sha" ] || fail "the armed and disarmed frames are byte-identical ($vz_up_sha): the arm model rendered nothing"
[ "$vz_mid_sha" != "$vz_down_sha" ] || fail "the disarmed and post-break frames are byte-identical ($vz_mid_sha): the neighbour was not rendered"
if [ "$SELFTEST" = 1 ]; then
    fail "SELFTEST inverted-armframes: the armed and disarmed frames differed ($vz_up_sha vs $vz_mid_sha), as they should"
fi
echo "ARMFRAMES: with a foreign storage beside the plug the east arm's frame hashes $vz_up_sha (parsed east=true), the disarmed frame with the same storage in place hashes $vz_mid_sha (parsed east=false: the pure arm differential), and the post-break frame hashes $vz_down_sha (parsed east=false); all three were written in this run for the read-open verdict"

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

# ---- surge-mode transfer ordering (the surge bit was never set in game) ---------------------
# The surge bit answers PRI_GAIN_MAX (100000) as a device's effective priority, above every
# user priority (max 9999): upstream keeps it in the handler NBT (`surge_mode`,
# TransferHandler.java:132-133,248) and sorts the cycle's points by getPriority() descending
# (ServerFluxNetwork.java:22-24,112), so a surged point is served first. The only route to a
# surged device is a carried component: /give with a minecraft:block_entity_data payload (the
# BK8 route) merges surge_mode into the placed block entity's compound, which device_from
# reads. Rig at z=40 (floor strip 76..90 x 38..44):
#   (78,100,40) herculean source (unlinked)        (79,100,40) plug network 5150
#   (81,100,40) surge point -> (82,100,40) receiver A
#   (84,100,40) plain point, user priority 9999 -> (85,100,40) receiver B
# SG1: the surged point (user priority -9999) is served first - A gains, B stays exactly 0.
# SG2 control: the same cell replaced by a plain point at -9999 - B gains, A stays exactly 0.
# A SELFTEST=surge-priority inversion flips SG1's B-stayed-0 assertion.
echo "== SG1: a surge-carrying point is served before a plain point at a higher user priority =="
ctrl command "fill 76 99 38 90 99 44 minecraft:stone" >/dev/null
ctrl command "fill 76 100 38 90 110 44 minecraft:air" >/dev/null
ctrl command "gamemode creative" >/dev/null
ctrl tp 80.5 100 42.5 >/dev/null
ctrl wait 40 >/dev/null
place 78 100 40 fluxnetworks:herculean_flux_storage
place 82 100 40 fluxnetworks:herculean_flux_storage
place 85 100 40 fluxnetworks:herculean_flux_storage
ctrl command "clear @s fluxnetworks:flux_point" >/dev/null
ctrl wait 4 >/dev/null
ctrl command 'give @s fluxnetworks:flux_point[minecraft:block_entity_data={id:"fluxnetworks:flux_point",surge_mode:1b}]' >/dev/null
ctrl wait 6 >/dev/null
[ "$(in_count fluxnetworks:flux_point)" -ge 1 ] \
    || fail "the surge component give left no flux point: $(ctrl inventory | jq -c '{hotbar,main}') (blocked(no-surge-route) if the item command refuses the payload)"
bk_hold_carried fluxnetworks:flux_point
# ctl inventory's held.components view omits minecraft:block_entity_data (measured:
# the earlier carries show only device_config/stored_energy), so the surge bit is
# asserted on the placed device's parsed priority and its stored NBT below.
sg_held_components=$(ctrl inventory | jq -r '.held.components // ""')
echo "  held components: $sg_held_components (block_entity_data not shown by ctl)"
bk_place_kept fluxnetworks:flux_point 81 100 40
ctrl tp 80.5 100 42.5 >/dev/null
ctrl wait 10 >/dev/null
place 79 100 40 fluxnetworks:flux_plug
place 84 100 40 fluxnetworks:flux_point
set_priority 84 100 40 9999 9999
say "fluxnetworks priority -9999 81 100 40"
ctrl wait 6 >/dev/null
ctrl command "data get block 81 100 40 priority" >/dev/null
ctrl wait 6 >/dev/null
sg_stored_pri=$(ctrl messages 12 | jq -r '.chat[]' | grep 'has the following block data' | tail -1 || true)
echo "  stored priority read: $sg_stored_pri"
case "$sg_stored_pri" in
    *-9999*) ;;
    *) fail "the surged point's stored priority is not -9999: $sg_stored_pri" ;;
esac
set_energy 78 100 40 16000000
join_network 79 100 40 5150
join_network 81 100 40 5150
join_network 84 100 40 5150
sg_p0=$(info 81 100 40)
echo "  surged point: $sg_p0"
[ "$(priority_of "$sg_p0")" = 100000 ] \
    || fail "the surge-carrying point does not answer the gain priority 100000: $sg_p0"
ctrl wait 20 >/dev/null
sg_a0=$(info 82 100 40); sg_b0=$(info 85 100 40)
ctrl wait 60 >/dev/null
sg_a1=$(info 82 100 40); sg_b1=$(info 85 100 40)
sg_a_ticks=$(( $(time_of "$sg_a1") - $(time_of "$sg_a0") ))
sg_a_gain=$(( $(energy_of "$sg_a1") - $(energy_of "$sg_a0") ))
sg_b_ticks=$(( $(time_of "$sg_b1") - $(time_of "$sg_b0") ))
sg_b_gain=$(( $(energy_of "$sg_b1") - $(energy_of "$sg_b0") ))
echo "  surge window: A +$sg_a_gain FE in $sg_a_ticks ticks; B +$sg_b_gain FE in $sg_b_ticks ticks"
[ "$sg_a_ticks" -gt 0 ] && [ "$sg_b_ticks" -gt 0 ] \
    || fail "the surge window reads carry no tick span: A $sg_a_ticks, B $sg_b_ticks"
[ "$sg_a_gain" -gt 0 ] || fail "the surged point's receiver gained nothing: A $sg_a0 -> $sg_a1"
[ "$sg_a_gain" -le $(( 120000 * sg_a_ticks )) ] \
    || fail "the surged receiver gained $sg_a_gain FE in $sg_a_ticks ticks, faster than the herculean 120000 FE/t"
[ "$sg_a_gain" -ge $(( 120000 * (sg_a_ticks - 2) )) ] \
    || fail "the surged receiver gained $sg_a_gain FE in $sg_a_ticks ticks, slower than 120000 FE/t"
[ "$sg_b_gain" = 0 ] \
    || fail "the plain point's receiver gained $sg_b_gain FE in the surge window (the surged point is served first, expected exactly 0): B $sg_b0 -> $sg_b1"
if [ "$SELFTEST" = "surge-priority" ]; then
    echo "  SELFTEST(surge-priority): expecting the plain point's receiver to have gained in the surge window (this must fail)"
    [ "$sg_b_gain" != 0 ] || fail "SELFTEST inverted-surge-priority: the surged point's receiver gained while the plain point's gained exactly 0, as it should (selftest: must fail)"
fi
echo "SURGE-ORDER: the surge-carrying point (parsed priority 100000) was served before the plain point at user priority 9999 - its receiver gained $sg_a_gain FE in $sg_a_ticks ticks at the herculean rate while the plain point's receiver gained exactly 0"

echo "== SG2: the same cell without the bit splits by user priority (the control) =="
ctrl command "setblock 81 100 40 minecraft:air" >/dev/null
ctrl wait 10 >/dev/null
place 81 100 40 fluxnetworks:flux_point
set_priority 81 100 40 -9999 -9999
join_network 81 100 40 5150
ctrl wait 20 >/dev/null
# The surge window already spent most of the source; reload it with the
# reply-based helper (the rig drains as it is written) so the control window
# has energy to move.
load_energy 78 100 40 16000000
ctrl wait 10 >/dev/null
sg2_src=$(info 78 100 40)
echo "  source reloaded: $sg2_src"
[ "$(energy_of "$sg2_src")" -ge 8000000 ] \
    || fail "the source was not reloaded for the control window: $sg2_src"
sg2_a0=$(info 82 100 40); sg2_b0=$(info 85 100 40)
ctrl wait 60 >/dev/null
sg2_a1=$(info 82 100 40); sg2_b1=$(info 85 100 40)
sg2_a_ticks=$(( $(time_of "$sg2_a1") - $(time_of "$sg2_a0") ))
sg2_a_gain=$(( $(energy_of "$sg2_a1") - $(energy_of "$sg2_a0") ))
sg2_b_ticks=$(( $(time_of "$sg2_b1") - $(time_of "$sg2_b0") ))
sg2_b_gain=$(( $(energy_of "$sg2_b1") - $(energy_of "$sg2_b0") ))
echo "  control window: A +$sg2_a_gain FE in $sg2_a_ticks ticks; B +$sg2_b_gain FE in $sg2_b_ticks ticks"
[ "$sg2_b_ticks" -gt 0 ] || fail "the control window reads carry no tick span: B $sg2_b_ticks"
[ "$sg2_b_gain" -gt 0 ] || fail "the higher-priority plain point's receiver gained nothing in the control window: B $sg2_b0 -> $sg2_b1"
[ "$sg2_a_gain" = 0 ] \
    || fail "the lower-priority plain point's receiver gained $sg2_a_gain FE in the control window (priority split, expected exactly 0): A $sg2_a0 -> $sg2_a1"
echo "SURGE-CONTROL: with the same cell holding a plain point at -9999 (parsed) against the 9999 point, the higher-priority receiver gained $sg2_b_gain FE in $sg2_b_ticks ticks while the lower-priority one gained exactly 0 - the split by user priority"

# ---- the surge command (slice 5 deviation: "No surge command exists") -----------------------
# Upstream toggles a device's surge mode in its configurator GUI; this port's
# command surface is /fluxnetworks surge <on|off> <pos> (the /priority
# precedent), writing the same BE `surge_mode` Byte a carried payload writes.
# Rig: the SG cells (81 the toggled point, 84 the 9999 point, 82/85 receivers,
# 78 source, 79 plug, network 5150).
set_surge() { # X Y Z ON|OFF WANT_PRIORITY
    local line
    say "fluxnetworks surge $4 $1 $2 $3"
    for _ in $(seq 1 10); do
        line=$(info "$1" "$2" "$3")
        if [ "$(priority_of "$line")" = "$5" ]; then
            echo "  surge($1,$2,$3) = $line"
            return
        fi
        say "fluxnetworks surge $4 $1 $2 $3"
    done
    fail "could not set $1,$2,$3 surge $4 (want priority $5): $line"
}
echo "== SC1: /fluxnetworks surge on raises the point to the gain priority and it is served first =="
set_surge 81 100 40 on 100000
load_energy 78 100 40 16000000
load_energy 82 100 40 0
load_energy 85 100 40 0
sc_src=$(info 78 100 40)
echo "  source before the surge-command window: $sc_src"
[ "$(energy_of "$sc_src")" -ge 4000000 ] \
    || fail "the source is too low for the surge-command window: $sc_src"
sc_a0=$(info 82 100 40); sc_b0=$(info 85 100 40)
ctrl wait 60 >/dev/null
sc_a1=$(info 82 100 40); sc_b1=$(info 85 100 40)
sc_a_ticks=$(( $(time_of "$sc_a1") - $(time_of "$sc_a0") ))
sc_a_gain=$(( $(energy_of "$sc_a1") - $(energy_of "$sc_a0") ))
sc_b_ticks=$(( $(time_of "$sc_b1") - $(time_of "$sc_b0") ))
sc_b_gain=$(( $(energy_of "$sc_b1") - $(energy_of "$sc_b0") ))
echo "  surge-command window: A +$sc_a_gain FE in $sc_a_ticks ticks; B +$sc_b_gain FE in $sc_b_ticks ticks"
[ "$sc_a_ticks" -gt 0 ] && [ "$sc_b_ticks" -gt 0 ] \
    || fail "the surge-command window reads carry no tick span: A $sc_a_ticks, B $sc_b_ticks"
[ "$sc_a_gain" -gt 0 ] || fail "the surged point's receiver gained nothing after the command: A $sc_a0 -> $sc_a1"
[ "$sc_a_gain" -le $(( 120000 * sc_a_ticks )) ] \
    || fail "the surged receiver gained $sc_a_gain FE in $sc_a_ticks ticks, faster than the herculean 120000 FE/t"
[ "$sc_a_gain" -ge $(( 120000 * (sc_a_ticks - 2) )) ] \
    || fail "the surged receiver gained $sc_a_gain FE in $sc_a_ticks ticks, slower than 120000 FE/t"
[ "$sc_b_gain" = 0 ] \
    || fail "the higher-user-priority receiver gained $sc_b_gain FE after the surge command (expected exactly 0): B $sc_b0 -> $sc_b1"
if [ "$SELFTEST" = "surge-command" ]; then
    echo "  SELFTEST(surge-command): expecting the higher-user-priority receiver to have gained after surge on (this must fail)"
    [ "$sc_b_gain" != 0 ] || fail "SELFTEST inverted-surge-command: the surged point's receiver gained while the higher-user-priority receiver gained exactly 0, as it should (selftest: must fail)"
fi
echo "SURGE-COMMAND-ON: /fluxnetworks surge on raised the point to the parsed gain priority 100000 - its receiver gained $sc_a_gain FE in $sc_a_ticks ticks at the herculean rate while the higher-user-priority (9999) receiver gained exactly 0"

echo "== SC2: /fluxnetworks surge off drops the priority and the split reverses =="
set_surge 81 100 40 off -9999
load_energy 78 100 40 16000000
load_energy 82 100 40 0
load_energy 85 100 40 0
sc2_src=$(info 78 100 40)
echo "  source before the surge-off window: $sc2_src"
[ "$(energy_of "$sc2_src")" -ge 4000000 ] \
    || fail "the source is too low for the surge-off window: $sc2_src"
sc2_a0=$(info 82 100 40); sc2_b0=$(info 85 100 40)
ctrl wait 60 >/dev/null
sc2_a1=$(info 82 100 40); sc2_b1=$(info 85 100 40)
sc2_a_ticks=$(( $(time_of "$sc2_a1") - $(time_of "$sc2_a0") ))
sc2_a_gain=$(( $(energy_of "$sc2_a1") - $(energy_of "$sc2_a0") ))
sc2_b_ticks=$(( $(time_of "$sc2_b1") - $(time_of "$sc2_b0") ))
sc2_b_gain=$(( $(energy_of "$sc2_b1") - $(energy_of "$sc2_b0") ))
echo "  surge-off window: A +$sc2_a_gain FE in $sc2_a_ticks ticks; B +$sc2_b_gain FE in $sc2_b_ticks ticks"
[ "$sc2_b_ticks" -gt 0 ] || fail "the surge-off window reads carry no tick span: B $sc2_b_ticks"
[ "$sc2_b_gain" -gt 0 ] || fail "the higher-user-priority receiver gained nothing after surge off: B $sc2_b0 -> $sc2_b1"
[ "$sc2_a_gain" = 0 ] \
    || fail "the toggled-off point's receiver gained $sc2_a_gain FE after surge off (expected exactly 0): A $sc2_a0 -> $sc2_a1"
echo "SURGE-COMMAND-OFF: /fluxnetworks surge off dropped the point to the parsed user priority -9999 - the higher-user-priority receiver gained $sc2_b_gain FE in $sc2_b_ticks ticks while the toggled-off point's receiver gained exactly 0, the reverse of the on window"

# ---- controller surge (slice 40's row: "same path, not isolated in game") -------------------
# The controller is not one of the five energy devices, but its saved compound
# carries the same `priority`/`surge_mode` settings that /priority already
# writes into it, and set_device_flag accepts it the same way. This leg isolates
# it in game: CS1 a joined controller at user priority 37 answers the gain
# priority 100000 after surge on and 37 again after off; CS2 leaves it surged,
# quits and relaunches the SAME world with NO surge command re-issued, and the
# parsed priority still answers the saved surge_mode byte (100000), then off
# restores 37. A SELFTEST=controller-surge inversion flips the on-read.
echo "== CS1: /fluxnetworks surge on|off on a controller answers the gain then the user priority =="
ctrl tp 6.5 100 21.5 >/dev/null
ctrl wait 10 >/dev/null
place 6 100 20 fluxnetworks:flux_controller
join_network 6 100 20 4343
set_priority 6 100 20 37 37
cs_user=$(info 6 100 20)
echo "  controller user priority: $cs_user"
[ "$(priority_of "$cs_user")" = 37 ] || fail "the controller did not take user priority 37: $cs_user"
set_surge 6 100 20 on 100000
cs_on=$(info 6 100 20)
cs_on_pri=$(priority_of "$cs_on")
echo "  controller surged priority: $cs_on_pri"
[ "$cs_on_pri" = 100000 ] || fail "surge on did not answer the gain priority on the controller: $cs_on"
if [ "$SELFTEST" = "controller-surge" ]; then
    echo "  SELFTEST(controller-surge): expecting the controller NOT to read the gain priority 100000 after surge on (this must fail)"
    [ "$cs_on_pri" != 100000 ] || fail "SELFTEST inverted-controller-surge: the controller read priority 100000 after surge on, as it should (selftest: must fail)"
fi
echo "CONTROLLER-SURGE-ON: /fluxnetworks surge on raised the joined controller from the parsed user priority 37 to the gain priority 100000"
set_surge 6 100 20 off 37
cs_off=$(info 6 100 20)
echo "  controller restored priority: $cs_off"
[ "$(priority_of "$cs_off")" = 37 ] || fail "surge off did not restore the controller's user priority 37: $cs_off"
echo "CONTROLLER-SURGE-OFF: /fluxnetworks surge off dropped the controller back to the parsed user priority 37"

echo "== CS2: relaunch the same world, NO surge command - the controller answers the saved byte =="
set_surge 6 100 20 on 100000
ctrl quit >/dev/null 2>&1 || true
sleep 2
echo "  relaunched world $WORLD; issuing no surge command from here"
launch
ctrl tp 6.5 100 21.5 >/dev/null
ctrl wait 10 >/dev/null
ctrl messages 20 | jq -e '[.chat[] | select(test("Surge mode set"))] | length == 0' >/dev/null \
    || fail "a surge command answer is already in chat after relaunch: $(ctrl messages 20 | jq -c .chat)"
cs_saved=$(info 6 100 20)
echo "  controller after the relaunch: $cs_saved"
[ "$(priority_of "$cs_saved")" = 100000 ] \
    || fail "the saved surge_mode byte did not answer 100000 after the relaunch: $cs_saved"
set_surge 6 100 20 off 37
echo "CONTROLLER-SURGE-PERSISTED: after relaunching the same world with no surge command re-issued, the controller still parsed priority 100000 (its saved surge_mode byte), and surge off restored the user priority 37"

# ---- controller surge carry (slice 43's next-slice line) ------------------------------------
# CS1/CS2 proved /fluxnetworks surge toggles a controller's saved surge_mode byte and the
# readout answers it. What no leg proved is the CARRY: a surged controller broken in
# survival drops an item whose device_config holds the surge bit (1b) and the USER
# priority (37, never the derived gain 100000), and placing that drop restores the
# surged readout. The carry rule is unit-tested (controller_carry_patch); this is its
# in-game leg. A SELFTEST=controller-surge-carry inversion flips the parsed surge_mode read.
echo "== CS3: a surged controller carries surge_mode 1b and its user priority through break and place =="
ctrl command "clear @s fluxnetworks:flux_controller" >/dev/null
ctrl wait 6 >/dev/null
[ "$(in_count fluxnetworks:flux_controller)" = 0 ] \
    || fail "could not clear controller items before CS3: $(ctrl inventory | jq -c .counts)"
place 4 100 20 fluxnetworks:flux_controller
join_network 4 100 20 4545
set_priority 4 100 20 37 37
set_surge 4 100 20 on 100000
cs3_on=$(info 4 100 20)
echo "  surged controller before the break: $cs3_on"
[ "$(priority_of "$cs3_on")" = 100000 ] \
    || fail "the controller does not answer the gain priority before the break: $cs3_on"
bk_break 4 100 20
[ "$(in_count fluxnetworks:flux_controller)" -ge 1 ] \
    || fail "the broken surged controller dropped no item: $(ctrl inventory | jq -c .counts)"
bk_parse fluxnetworks:flux_controller config 4545 37 1
bk_hold_carried fluxnetworks:flux_controller
csc_components=$(ctrl inventory | jq -r '.held.components // ""')
echo "  surged controller held components: $csc_components"
eval "$(python3 "$PORT/tools/parse_carry.py" "$csc_components" fluxnetworks:flux_controller configcomponents 4545 37 1)"
[ "${ok:-0}" = 1 ] \
    || fail "the carried surged controller's held components do not parse device_config network 4545 / priority 37 / surge_mode 1: $csc_components"
csc_surge=${surge_mode:-none}
if [ "$SELFTEST" = "controller-surge-carry" ]; then
    echo "  SELFTEST(controller-surge-carry): expecting the carried controller NOT to read surge_mode 1 (this must fail)"
    [ "$csc_surge" != 1 ] || fail "SELFTEST inverted-controller-surge-carry: the carried controller parsed surge_mode 1b, as it should (selftest: must fail)"
fi
bk_place_kept fluxnetworks:flux_controller 2 100 20
cs3_restored=$(info 2 100 20)
echo "  restored surged controller: $cs3_restored"
[ "$(network_of "$cs3_restored")" = 4545 ] \
    || fail "the placed successor reads network $(network_of "$cs3_restored"), expected 4545: $cs3_restored"
[ "$(priority_of "$cs3_restored")" = 100000 ] \
    || fail "the placed successor does not answer the gain priority 100000 (surge bit lost in the carry): $cs3_restored"
echo "CONTROLLER-SURGE-CARRY: a controller surged at user priority 37 kept surge_mode 1b and priority 37 in its drop's parsed device_config (network 4545), and the placed successor answered priority 100000 again"

# ---- the device owner through a break (slice 48's deviation 2 of slice 47) ----------------
# Slice 47/48 proved the placement owner and the join re-set; the drop did not carry the owner
# (carry_patch kept network/priority/surge/limit/energy). Upstream persists mOwnerUUID in the
# block entity's saved compound (TileFluxDevice.java:286-298); this port's drop is that saved
# compound as minecraft:block_entity_data, so the slice puts player_uuid in it:
#   OW4  a plug joined to 7001 (owner = the host) is survival-broken and the drop's parsed
#        payload carries the host's player_uuid. The successor read is blocked: the pin has
#        no non-player block placement (a dispenser drops a plain BlockItem), and a player
#        placement re-sets the owner from the placer (OW1).
# A SELFTEST=device-owner-carry inversion flips the parsed drop owner.
echo "== OW4: the device owner rides a survival break =="
ctrl command "clear @s fluxnetworks:flux_plug" >/dev/null
ctrl wait 4 >/dev/null
place 22 100 6 fluxnetworks:flux_plug
join_network 22 100 6 7001
ow4_host=$(nc_owner_of 7001)
[ -n "$ow4_host" ] && [ "$ow4_host" != "-" ] \
    || fail "network 7001 has no owner record in the store: $(cat "$(nc_store_path)")"
ow4_before=$(ow_data_get 22 100 6 player_uuid)
echo "  saved owner before the break: $ow4_before"
case "$ow4_before" in
    *"$ow4_host"*) ;;
    *) fail "the joined plug's saved player_uuid is not the host's $ow4_host: $ow4_before" ;;
esac
bk_break 22 100 6
[ "$(in_count fluxnetworks:flux_plug)" -ge 1 ] \
    || fail "the broken plug dropped no item: $(ctrl inventory | jq -c .counts)"
bk_parse fluxnetworks:flux_plug owner "$ow4_host"
ow4_drop_owner=${owner:-none}
if [ "$SELFTEST" = "device-owner-carry" ]; then
    echo "  SELFTEST(device-owner-carry): expecting the drop NOT to carry the host's player_uuid (this must fail)"
    [ "$ow4_drop_owner" != "$ow4_host" ] || fail "SELFTEST inverted-device-owner-carry: the drop parsed the host's player_uuid, as it should (selftest: must fail)"
fi
ctrl tp 24.5 100 6.5 >/dev/null
ctrl look-at-block 22 100 6 up >/dev/null 2>&1 || true
ctrl wait 10 >/dev/null
ctrl screenshot "${SHOT_DIR:-$SCRATCH}/device-owner-carry.png" >/dev/null 2>&1 || true
echo "DEVICE-OWNER-CARRY: the survival break's drop carried player_uuid (parsed as the host's) in minecraft:block_entity_data; the successor read is blocked(no-non-player-block-placement) because a dispenser drops a plain BlockItem and a player placement re-sets the owner from the placer"
ctrl command "gamemode creative" >/dev/null
ctrl wait 10 >/dev/null

# ---- slice 50: the device menu (upstream FluxMenu's analogue) --------------------------------
# The port declared no menu or screen; this slice gives every device and the
# controller the pin's block menu with one item cell held by its block entity.
# Upstream's FluxMenu adds no item slots at all (FluxMenu.java has no slots.add,
# and the jar's only item handler is Curios' accessory integration), so the cell
# is the port's one interactive slot and its rule is the mod's own content: a
# flux item goes in, a vanilla item is refused.
#   MN1  a storage opens its menu; a vanilla item click is refused (container
#        empty, cursor keeps the stack)
#   MN2  the same click with flux dust lands (container 16, cursor empty)
#   MN3  close and reopen: the container still reads 16 (saved by the block entity)
# A SELFTEST=menu-surface inversion flips MN1's cursor assertion.
# The pin numbers a mod menu's own container slots from 300 in the ctl view
# (`native_screen_slots`: 300 + the slot's index), the player's inventory 0-35.
menu_carried() { ctrl screen | jq -r '.carried as $c | if $c == null then "empty" else "\($c.item) x\($c.count)" end'; }
menu_item_slot() { ctrl screen | jq -r --arg i "$1" '[.slots[]? | select(.slot < 36 and (.item // "") == $i) | .slot] | first // ""'; }
# The container slot's readback is the block entity's own storage
# (`ctl container`): the client's screen slot list shows a mod block menu's
# container slots empty at this pin even after the server took the stack
# (measured in run 50649173977: the screen cell read empty while the server's
# container held 16 dust), so the slot is read where the click writes it.
menu_box_at() { ctrl container "$1" "$2" "$3" | jq -r '([.slots[]? | select(. != null) | "\(.item) x\(.count)"] | first) // "empty"'; }
menu_box() { menu_box_at 26 100 26; }

echo "== MN1: a storage opens its device menu; the cell refuses a vanilla item =="
ctrl close >/dev/null 2>&1 || true
# An empty main hand, so the menu click cannot place a block instead of using the device.
ctrl command "item replace entity @s weapon.mainhand with minecraft:air" >/dev/null
# Exact inventory slots (container.9/10 = the main inventory's first two), so the
# click target is known: the display id the menu lists is the internal id there.
ctrl command "item replace entity @s container.9 with minecraft:dirt 4" >/dev/null
ctrl command "item replace entity @s container.10 with fluxnetworks:flux_dust 16" >/dev/null
ctrl wait 6 >/dev/null
place 26 100 26 fluxnetworks:herculean_flux_storage
ctrl tp 26.5 100 24.5 >/dev/null
ctrl wait 10 >/dev/null
ctrl interact 26 100 26 >/dev/null || fail "the storage took no menu click"
ctrl wait 6 >/dev/null
mn1_screen=$(ctrl screen)
echo "  menu: $(jq -c '{screen, slots: (.slots | length), carried}' <<<"$mn1_screen")"
echo "  menu items: $(jq -c '[.slots[]? | select(.item != null) | {slot, item, count}]' <<<"$mn1_screen")"
[ "$(jq -r '.screen' <<<"$mn1_screen")" = container ] \
    || fail "the storage opened no container screen: $(jq -c .screen <<<"$mn1_screen")"
mn1_src=9
ctrl click-slot "$mn1_src" >/dev/null
ctrl wait 4 >/dev/null
[ "$(menu_carried)" = "minecraft:dirt x4" ] \
    || fail "the dirt was not picked up from slot $mn1_src: carried $(menu_carried)"
ctrl click-slot 300 >/dev/null
ctrl wait 4 >/dev/null
mn1_carried=$(menu_carried); mn1_box=$(menu_box)
echo "  after the vanilla click: container '$mn1_box', carried '$mn1_carried'"
[ "$mn1_box" = empty ] || fail "the cell took a vanilla item: $mn1_box"
[ "$mn1_carried" = "minecraft:dirt x4" ] || fail "the refused click lost the carried dirt: $mn1_carried"
if [ "$SELFTEST" = "menu-surface" ]; then
    echo "  SELFTEST(menu-surface): expecting the cell to have taken the vanilla item (this must fail)"
    [ "$mn1_carried" != "minecraft:dirt x4" ] || fail "SELFTEST inverted-menu-surface: the cell refused the vanilla item and the cursor kept it, as it should (selftest: must fail)"
fi
ctrl click-slot "$mn1_src" >/dev/null
ctrl wait 2 >/dev/null
echo "MENU-VANILLA-REFUSED: the device menu opened and its cell refused a carried vanilla item (cell empty, cursor kept 4 dirt)"

echo "== MN2: the same click with flux dust lands in the cell =="
mn2_src=10
[ "$(menu_item_slot fluxnetworks:flux_dust)" = "$mn2_src" ] \
    || fail "the seeded dust is not at slot $mn2_src: $(ctrl screen | jq -c '[.slots[]? | select(.item != null) | {slot, item, count}]')"
ctrl click-slot "$mn2_src" >/dev/null
ctrl wait 4 >/dev/null
mn2_picked=$(menu_carried)
echo "  carried after the pickup from $mn2_src: $mn2_picked"
[ "$mn2_picked" = "fluxnetworks:flux_dust x16" ] \
    || fail "the menu did not pick the dust up from slot $mn2_src: $mn2_picked"
ctrl click-slot 300 >/dev/null
ctrl wait 6 >/dev/null
mn2_carried=$(menu_carried); mn2_box=$(menu_box)
echo "  after the dust click: container '$mn2_box', carried '$mn2_carried'"
[ "$mn2_box" = "fluxnetworks:flux_dust x16" ] \
    || fail "the cell did not take the dust: container $mn2_box carried $mn2_carried"
[ "$mn2_carried" = empty ] || fail "the cursor is not empty after the dust click: $mn2_carried"
echo "MENU-FLUX-ACCEPTED: the same click with 16 flux dust filled the cell and emptied the cursor"

echo "== MN3: closing and reopening reads the cell back from the block entity =="
ctrl close >/dev/null 2>&1 || true
ctrl wait 4 >/dev/null
ctrl interact 26 100 26 >/dev/null || fail "the storage took no reopen click"
ctrl wait 6 >/dev/null
mn3_box=$(menu_box)
echo "  container after the reopen: $mn3_box"
[ "$mn3_box" = "fluxnetworks:flux_dust x16" ] || fail "the reopened menu lost the cell: $mn3_box"
ctrl screenshot "${SHOT_DIR:-$SCRATCH}/menu-surface.png" >/dev/null 2>&1 || true
echo "MENU-PERSISTED: the reopened device menu read the same 16 flux dust from its saved cell"
ctrl close >/dev/null 2>&1 || true

# ---- slices 51-52: the device access rule on the menu -----------------------------------------
# Upstream `TileFluxDevice.onPlayerInteract` gates the menu on `canPlayerAccess`:
# a refused player gets ACCESS_DENIED and no screen at all (slice 52, MA1), and a
# menu already open when the player is blocked can move no items (slice 51,
# MA4/MA6; the pin's MenuPart can only refuse slots).
# The blocked player is the host, and the LAN guest is the network's owner: the
# guest joins the storage to a fresh network 7100 (its creation record is the
# guest's), makes it private and blocks the host; the guest then flips the
# host's member entry for the controls. `ctrl command` acts as the host player,
# not as an owner console (measured run 50766684100), which is why the owner has
# to be the guest.
# A LAN guest's own menu open is not drivable at this pin (measured run
# 50728033583: the guest's `interact` on a device answered ok:true with
# `screen: playing`, no menu, though the host's same click opens it), so the
# guest only runs commands; the player-generic rule is proven on the host.
# The security store commits after the chat reply (measured), so every flip is
# polled on wall time.
#   MA0  the cell MN3 left filled is emptied
#   MA1  host BLOCKED: interact is refused - the screen stays playing and the chat
#        gains exactly one "Access denied: No permission" line
#   MA2  host USER:    interact opens the device menu (container, 37 slots)
#   MA3  host USER:    the carried dust click lands in the cell (16, cursor empty)
#   MA4  host BLOCKED: the take from the filled cell moves nothing
#   MA5  host USER:    the take empties the cell into the cursor
#   MA6  host BLOCKED: the carried dust click is refused with the menu still open
# A SELFTEST=menu-open-access inversion flips MA1's screen read.
ma_wait_carried() { # WANT: wait until the host cursor reads WANT, echo the last read
    local want=$1 got=""
    for _ in $(seq 1 15); do
        got=$(menu_carried)
        if [ "$got" = "$want" ]; then break; fi
        ctrl wait 4 >/dev/null
    done
    echo "$got"
}
wait_security_member() { # SUFFIX (:2 user | :3 blocked): wall-time poll of 7100's member field
    local suffix=$1 members=""
    for _ in $(seq 1 60); do
        members=$(secp_field 7100 4)
        case ",$members," in *"$suffix,"*) break ;; esac
        sleep 1
    done
    echo "  security.tsv members of 7100: $members"
    case ",$members," in
        *"$suffix,"*) ;;
        *) fail "no $suffix member on 7100 in security.tsv: $(cat "$(sec_store_path)")" ;;
    esac
}

echo "== MA0: empty the cell MN3 left filled =="
ctrl tp 26.5 100 24.5 >/dev/null
ctrl command "item replace entity @s container.9 with minecraft:air" >/dev/null
ctrl wait 4 >/dev/null
ctrl interact 26 100 26 >/dev/null || fail "the storage took no menu click at MA0"
ctrl wait 6 >/dev/null
ctrl click-slot 300 >/dev/null
ctrl wait 4 >/dev/null
ma0_taken=$(menu_carried)
echo "  took from the cell: $ma0_taken"
[ "$ma0_taken" = "fluxnetworks:flux_dust x16" ] || fail "the 16 dust MN3 left were not taken: $ma0_taken"
ctrl click-slot 9 >/dev/null
ctrl wait 4 >/dev/null
[ "$(menu_box)" = empty ] || fail "the cell is not empty after MA0: $(menu_box)"
ctrl close >/dev/null 2>&1 || true
echo "MENU-EMPTIED: the 16 flux dust MN3 left in the cell went back to the inventory"

echo "== MA1: the LAN guest owns 7100 and blocks the host; the host's open is refused =="
rewrite_networks_config -1 true 1
ma_lan_out=$(ctrl lan open 0 commands)
MA_LAN_PORT=$(jq -r '.port // empty' <<<"$ma_lan_out")
echo "  lan open: $ma_lan_out"
[ -n "$MA_LAN_PORT" ] || fail "the host did not reopen its world to LAN: $ma_lan_out"
rm -f "$GSOCK"
HORIZON_HOME=$SCRATCH/guest "$CTL" --socket "$GSOCK" launch \
    --game "$GAME" --headless --resources "$RES" --no-pause >/dev/null
sleep 3
gctl connect "127.0.0.1:$MA_LAN_PORT" Guest >/dev/null
ma_joined=false
for _ in $(seq 1 30); do
    if [ "$(gctl status 2>/dev/null | jq -r '.server.joined // false')" = true ] \
        && [ "$(gctl status 2>/dev/null | jq -r '.server.loaded // false')" = true ]; then
        ma_joined=true
        break
    fi
    sleep 2
done
[ "$ma_joined" = true ] || fail "the LAN guest never rejoined the host world"
ctrl tp 26.5 100 24.5 >/dev/null
ma_host_name=$(ctrl command "list" | jq -r '.chat[]' | sed -nE 's/.*players online: ([^,]+).*/\1/p' | head -1)
echo "  host player name (parsed /list): $ma_host_name"
[ -n "$ma_host_name" ] || fail "no online player name to block"
gsay "fluxnetworks network 7100 26 100 26"
guest_text "Network id set to 7100."
ma_device=$(info 26 100 26)
echo "  the storage after the guest's join: $ma_device"
[ "$(network_of "$ma_device")" = 7100 ] || fail "the storage is not on 7100: $ma_device"
gsay "fluxnetworks security 7100 private"
guest_text "Network 7100 security set to Private."
gsay "fluxnetworks member 7100 $ma_host_name blocked"
guest_text "$ma_host_name is now a member of network 7100 with blocked access."
wait_security_member :3
ma_denied="Access denied: No permission"
ma1_before=$(host_line_count "$ma_denied")
ctrl command "item replace entity @s weapon.mainhand with minecraft:air" >/dev/null
ctrl wait 4 >/dev/null
ctrl interact 26 100 26 >/dev/null || fail "the storage took no click at MA1"
ctrl wait 8 >/dev/null
ma1_after=$(host_wait_count "$ma_denied" "$ma1_before")
ma1_screen=$(ctrl screen | jq -r '.screen')
echo "  blocked click: screen $ma1_screen, '$ma_denied' lines $ma1_before -> $ma1_after"
[ "$ma1_screen" = playing ] || fail "the blocked player's click opened a screen: $ma1_screen"
[ "$((ma1_after - ma1_before))" -eq 1 ] \
    || fail "the blocked click answered $((ma1_after - ma1_before)) access-denied lines, not exactly one"
if [ "$SELFTEST" = "menu-open-access" ]; then
    echo "  SELFTEST(menu-open-access): expecting the blocked click to have opened the menu (this must fail)"
    [ "$ma1_screen" != playing ] || fail "SELFTEST inverted-menu-open-access: the blocked player's click opened no menu, as it should (selftest: must fail)"
fi
ctrl screenshot "${SHOT_DIR:-$SCRATCH}/menu-open-refused.png" >/dev/null 2>&1 || true
echo "MENU-OPEN-REFUSED: a player BLOCKED on the private 7100 was refused the device menu open (the screen stayed playing) with exactly one 'Access denied: No permission' line"

echo "== MA2: as a USER, the same click opens the device menu =="
gsay "fluxnetworks member 7100 $ma_host_name user"
guest_text "$ma_host_name is now a member of network 7100 with user access."
wait_security_member :2
ctrl interact 26 100 26 >/dev/null || fail "the storage took no user click at MA2"
ctrl wait 6 >/dev/null
ma2_screen=$(ctrl screen)
echo "  menu: $(jq -c '{screen, slots: (.slots | length), carried}' <<<"$ma2_screen")"
[ "$(jq -r '.screen' <<<"$ma2_screen")" = container ] \
    || fail "the user opened no container screen: $(jq -c .screen <<<"$ma2_screen")"
[ "$(jq -r '.slots | length' <<<"$ma2_screen")" = 37 ] \
    || fail "the device menu is not 37 slots (1 cell + 36 player): $(jq -r '.slots | length' <<<"$ma2_screen")"
ctrl screenshot "${SHOT_DIR:-$SCRATCH}/menu-open-access.png" >/dev/null 2>&1 || true
echo "MENU-OPEN-USER: the same player as a USER opened the device menu (container screen, 37 slots) where its blocked click had been refused"

echo "== MA3: as a USER, the carried dust click lands in the cell =="
ctrl command "item replace entity @s container.9 with fluxnetworks:flux_dust 16" >/dev/null
ctrl wait 4 >/dev/null
ctrl click-slot 9 >/dev/null
ctrl wait 4 >/dev/null
ma3_picked=$(menu_carried)
echo "  carried after the pickup from 9: $ma3_picked"
[ "$ma3_picked" = "fluxnetworks:flux_dust x16" ] \
    || fail "the dust was not picked up: $ma3_picked"
ctrl click-slot 300 >/dev/null
ctrl wait 6 >/dev/null
ma3_box=$(menu_box); ma3_carried=$(menu_carried)
echo "  after the user click: container '$ma3_box', carried '$ma3_carried'"
[ "$ma3_box" = "fluxnetworks:flux_dust x16" ] \
    || fail "the user click did not land: container $ma3_box carried $ma3_carried"
[ "$ma3_carried" = empty ] || fail "the cursor is not empty after the user click: $ma3_carried"
echo "MENU-PLACE-USER: the same player as a USER put the 16 flux dust in the cell (container 16, cursor empty)"

echo "== MA4: blocked again, the take from the filled cell moves nothing =="
gsay "fluxnetworks member 7100 $ma_host_name blocked"
guest_text "$ma_host_name is now a member of network 7100 with blocked access."
wait_security_member :3
ctrl click-slot 300 >/dev/null
ctrl wait 10 >/dev/null
ma4_carried=$(menu_carried); ma4_box=$(menu_box)
echo "  after the blocked take click: container '$ma4_box', carried '$ma4_carried'"
[ "$ma4_box" = "fluxnetworks:flux_dust x16" ] || fail "the blocked player took the cell's stack: $ma4_box"
[ "$ma4_carried" = empty ] || fail "the refused take filled the cursor: $ma4_carried"
ctrl screenshot "${SHOT_DIR:-$SCRATCH}/menu-access.png" >/dev/null 2>&1 || true
echo "MENU-ACCESS-PICKUP-REFUSED: the blocked player's take click on the filled cell moved nothing (the cell kept its 16 and the cursor stayed empty)"

echo "== MA5: as a USER, the take empties the cell into the cursor =="
gsay "fluxnetworks member 7100 $ma_host_name user"
guest_text "$ma_host_name is now a member of network 7100 with user access."
wait_security_member :2
ctrl click-slot 300 >/dev/null
ctrl wait 6 >/dev/null
ma5_carried=$(menu_carried); ma5_box=$(menu_box)
echo "  after the user take click: container '$ma5_box', carried '$ma5_carried'"
[ "$ma5_box" = empty ] || fail "the user take left the cell filled: $ma5_box"
[ "$ma5_carried" = "fluxnetworks:flux_dust x16" ] || fail "the user take did not fill the cursor: $ma5_carried"
ctrl click-slot 9 >/dev/null
ctrl wait 4 >/dev/null
echo "MENU-ACCESS-PICKUP-ALLOWED: as a USER the same take click emptied the cell into the cursor (16 flux dust), the fail-capable pair of MA4"

echo "== MA6: blocked, the carried dust click is refused with the menu still open =="
gsay "fluxnetworks member 7100 $ma_host_name blocked"
guest_text "$ma_host_name is now a member of network 7100 with blocked access."
wait_security_member :3
ctrl click-slot 9 >/dev/null
ctrl wait 4 >/dev/null
ma6_picked=$(menu_carried)
echo "  carried after the pickup from 9: $ma6_picked"
[ "$ma6_picked" = "fluxnetworks:flux_dust x16" ] || fail "the dust was not picked up for the blocked place: $ma6_picked"
ctrl click-slot 300 >/dev/null
ma6_carried=$(ma_wait_carried "fluxnetworks:flux_dust x16")
ma6_box=$(menu_box)
echo "  after the blocked click: container '$ma6_box', carried '$ma6_carried'"
[ "$ma6_box" = empty ] || fail "the blocked player placed its dust in the cell: $ma6_box"
[ "$ma6_carried" = "fluxnetworks:flux_dust x16" ] \
    || fail "the refused click changed the cursor: $ma6_carried"
ctrl click-slot 9 >/dev/null
ctrl wait 4 >/dev/null
echo "MENU-PLACE-REFUSED: the blocked player's carried click left the cell empty with the cursor still holding the dust"
ctrl close >/dev/null 2>&1 || true
gctl quit >/dev/null 2>&1 || true
ctrl lan close >/dev/null 2>&1 || true

# ---- slice 53: the device menu on every device type ------------------------------------------
# Every menu leg so far (MN, MA) drives one herculean storage: the pin attaches the menu
# to the block's own container, so a regression that attached it to the storage only
# would pass them all. This phase clicks each device type and the controller, and a
# plain stone block as the differential (it opens none). A SELFTEST=menu-every-device
# inversion flips the controller's screen read.
me_screen() { # NAME X Z WANT: click the block and assert the open screen (37 slots for a menu)
    local name=$1 x=$2 z=$3 want=$4 out screen slots rc=0
    ctrl close >/dev/null 2>&1 || true
    ctrl tp "$(( x )).5" 100 "$(( z - 1 )).5" >/dev/null
    ctrl wait 6 >/dev/null
    ctrl interact "$x" 100 "$z" >/dev/null 2>&1 || rc=$?
    ctrl wait 6 >/dev/null
    out=$(ctrl screen)
    screen=$(jq -r '.screen' <<<"$out")
    slots=$(jq -r '.slots | length' <<<"$out")
    echo "  $name: screen $screen, $slots slots (interact exit $rc)"
    [ "$screen" = "$want" ] || fail "the $name click opened '$screen', expected '$want' (interact exit $rc)"
    if [ "$want" = container ]; then
        [ "$slots" = 37 ] || fail "the $name menu is not 37 slots (1 cell + 36 player): $slots"
    fi
    me_last_screen=$screen
}
me_one() { # NAME ID X: place the device at z=-7 and assert its menu
    place "$3" 100 -7 "$2"
    me_screen "$1" "$3" -7 container
}

echo "== ME: every device type and the controller open the device menu; stone opens none =="
ctrl command "fill 0 100 -8 12 102 -6 minecraft:air" >/dev/null
ctrl command "item replace entity @s weapon.mainhand with minecraft:air" >/dev/null
ctrl wait 4 >/dev/null
me_one plug fluxnetworks:flux_plug 0
me_one point fluxnetworks:flux_point 2
me_one controller fluxnetworks:flux_controller 4
me_controller_screen=$me_last_screen
ctrl screenshot "${SHOT_DIR:-$SCRATCH}/menu-every-device.png" >/dev/null 2>&1 || true
me_one basic fluxnetworks:basic_flux_storage 6
me_one gargantuan fluxnetworks:gargantuan_flux_storage 8
place 10 100 -7 minecraft:stone
me_screen stone 10 -7 playing
if [ "$SELFTEST" = "menu-every-device" ]; then
    echo "  SELFTEST(menu-every-device): expecting the controller to have opened no menu (this must fail)"
    [ "$me_controller_screen" != container ] || fail "SELFTEST inverted-menu-every-device: the controller opened its device menu, as it should (selftest: must fail)"
fi
ctrl close >/dev/null 2>&1 || true
echo "MENU-EVERY-DEVICE: the plug, the point, the controller, a basic and a gargantuan storage each opened a 37-slot container menu, while a plain stone block opened none"

# ---- slice 55: the menu cell rides a device break --------------------------------------------
# The cell is held by the block entity and the device's drop carries the saved compound as
# minecraft:block_entity_data (proved for energy/config/owner), so a stack put in the menu cell
# must survive a break and a placement. block_container_keeps_contents keeps the cell from
# scattering beside the device item; the drop's payload carries its Items.
#   MC1  a storage's cell holds 16 flux dust; survival-break, place the drop, reopen: same 16
#   MC2  an emptied cell: break, place, reopen reads empty
# A SELFTEST=menu-cell-carry inversion flips MC1's reopened read.

echo "== MC1: a menu cell rides a survival break and placement =="
# A clean slate for the device id: the break-keep phases above left carried herculean
# storages (with their own components) in the inventory, and bk_hold_carried picks by id.
ctrl command "clear @s fluxnetworks:herculean_flux_storage" >/dev/null
ctrl wait 4 >/dev/null
place 14 100 -7 fluxnetworks:herculean_flux_storage
ctrl tp 14.5 100 -8.5 >/dev/null
ctrl wait 6 >/dev/null
ctrl interact 14 100 -7 >/dev/null || fail "the storage took no menu click at MC1"
ctrl wait 6 >/dev/null
ctrl command "item replace entity @s container.9 with fluxnetworks:flux_dust 16" >/dev/null
ctrl wait 4 >/dev/null
ctrl click-slot 9 >/dev/null
ctrl wait 4 >/dev/null
ctrl click-slot 300 >/dev/null
ctrl wait 6 >/dev/null
mc1_before=$(menu_box_at 14 100 -7)
echo "  cell before the break: $mc1_before"
[ "$mc1_before" = "fluxnetworks:flux_dust x16" ] \
    || fail "the dust did not land in the menu cell: $mc1_before"
ctrl close >/dev/null 2>&1 || true
bk_break 14 100 -7
bk_place_kept fluxnetworks:herculean_flux_storage 16 100 -7
ctrl tp 16.5 100 -8.5 >/dev/null
ctrl wait 6 >/dev/null
ctrl interact 16 100 -7 >/dev/null || fail "the placed successor took no reopen click at MC1"
ctrl wait 6 >/dev/null
mc1_box=$(menu_box_at 16 100 -7)
echo "  cell after the break and place: $mc1_box"
ctrl screenshot "${SHOT_DIR:-$SCRATCH}/menu-cell-carry.png" >/dev/null 2>&1 || true
if [ "$SELFTEST" = "menu-cell-carry" ]; then
    echo "  SELFTEST(menu-cell-carry): expecting the reopened cell to be empty (this must fail)"
    [ "$mc1_box" != "fluxnetworks:flux_dust x16" ] || fail "SELFTEST inverted-menu-cell-carry: the reopened menu still read the carried 16 flux dust, as it should (selftest: must fail)"
fi
[ "$mc1_box" = "fluxnetworks:flux_dust x16" ] \
    || fail "the menu cell did not ride the break and place: $mc1_box"

echo "== MC2: an emptied cell comes back empty =="
# The menu is open on the successor: take the 16 back out, then break and place again.
ctrl click-slot 300 >/dev/null
ctrl wait 4 >/dev/null
ctrl click-slot 9 >/dev/null
ctrl wait 4 >/dev/null
mc2_before=$(menu_box_at 16 100 -7)
echo "  cell before the second break: $mc2_before"
[ "$mc2_before" = empty ] || fail "the cell is not empty after taking the dust out: $mc2_before"
ctrl close >/dev/null 2>&1 || true
bk_break 16 100 -7
bk_place_kept fluxnetworks:herculean_flux_storage 18 100 -7
ctrl tp 18.5 100 -8.5 >/dev/null
ctrl wait 6 >/dev/null
ctrl interact 18 100 -7 >/dev/null || fail "the placed successor took no reopen click at MC2"
ctrl wait 6 >/dev/null
mc2_box=$(menu_box_at 18 100 -7)
echo "  cell after the second break and place: $mc2_box"
[ "$mc2_box" = empty ] || fail "an emptied menu cell came back filled: $mc2_box"
ctrl close >/dev/null 2>&1 || true
ctrl command "gamemode creative" >/dev/null
echo "MENU-CELL-CARRY: the 16 flux dust in a device's menu cell survived a survival break and placement (the reopened menu read the same 16), and an emptied cell came back empty"

# ---- slice 56: the device's comparator signal -------------------------------------------------
# A comparator beside a device reads it through has_analog_output/analog_output. The
# answer is EnergyType.FE.getStorage's strength over the device buffer -- the same number
# the readout's comparator column prints. The level pass owns the buffers, so it announces
# a changed strength with update_neighbors(OutputSignal) and the comparator re-reads.
#   CMP1  a basic storage at 0 / 1000000 / 2000000 FE -> wire 0 / 8 / 15, lamp off/on/on,
#         the readout's comparator column equal to the wire at every step
#   CMP2  a vanilla chest differential on the same rig: empty 0, one diamond 1
# A SELFTEST=comparator inversion flips the half-full read.

prop_num() { echo "$1" | grep -o "$2=[0-9]*" | head -1 | cut -d= -f2; }
comparator_of() { sed -nE 's/.*comparator ([0-9]+).*/\1/p' <<<"$1"; }
wire_power() { prop_num "$(full_state "$1" "$2" "$3")" power; }
lamp_lit() { prop_of "$(full_state "$1" "$2" "$3")" lit; }

echo "== CMP1: a storage's comparator signal follows its buffer =="
for pos in "24 100 -10" "25 100 -10" "26 100 -10" "27 100 -10" \
           "24 100 -12" "25 100 -12" "26 100 -12" "27 100 -12"; do
    # shellcheck disable=SC2086
    [ "$(block_name $pos)" = minecraft:air ] || fail "the comparator rig cell $pos is not empty: $(block_name $pos)"
done
ctrl command "setblock 24 100 -10 fluxnetworks:basic_flux_storage" >/dev/null
ctrl command "setblock 25 100 -10 minecraft:comparator[facing=west]" >/dev/null
ctrl command "setblock 26 100 -10 minecraft:redstone_wire" >/dev/null
ctrl command "setblock 27 100 -10 minecraft:redstone_lamp" >/dev/null
ctrl wait 6 >/dev/null
cmp_power=; cmp_lit=; cmp_col=
cmp_read() { # ENERGY: set the storage, then read the wire, the lamp and the readout back
    set_energy 24 100 -10 "$1" >/dev/null
    ctrl wait 6 >/dev/null
    cmp_col=$(comparator_of "$(info 24 100 -10)")
    cmp_power=$(wire_power 26 100 -10)
    cmp_lit=$(lamp_lit 27 100 -10)
    echo "  energy $1: wire power ${cmp_power:-none}, lamp lit ${cmp_lit:-none}, readout comparator ${cmp_col:-none}"
    [ -n "$cmp_power" ] || fail "the wire at 26,100,-10 has no power property at $1 FE: $(full_state 26 100 -10)"
    [ "$cmp_col" = "$cmp_power" ] \
        || fail "the readout's comparator column ($cmp_col) does not match the wire ($cmp_power) at $1 FE"
}
cmp_read 0
[ "$cmp_power" = 0 ] || fail "an empty storage gave wire power $cmp_power, expected 0"
[ "$cmp_lit" = false ] || fail "the lamp beside an empty storage is lit ($cmp_lit)"
cmp_read 1000000
if [ "$SELFTEST" = "comparator" ]; then
    echo "  SELFTEST(comparator): expecting the half-full storage to read 0 (this must fail)"
    [ "$cmp_power" != 8 ] || fail "SELFTEST inverted-comparator: the half-full storage read 8, as it should (selftest: must fail)"
fi
[ "$cmp_power" = 8 ] || fail "a half-full storage gave wire power $cmp_power, expected 8"
[ "$cmp_lit" = true ] || fail "the lamp beside a half-full storage is dark ($cmp_lit)"
cmp_read 2000000
[ "$cmp_power" = 15 ] || fail "a full storage gave wire power $cmp_power, expected 15"
[ "$cmp_lit" = true ] || fail "the lamp beside a full storage is dark ($cmp_lit)"
ctrl screenshot "${SHOT_DIR:-$SCRATCH}/comparator.png" >/dev/null 2>&1 || true

echo "== CMP2: the same rig reads a vanilla chest (the differential) =="
ctrl command "setblock 24 100 -12 minecraft:chest" >/dev/null
ctrl command "setblock 25 100 -12 minecraft:comparator[facing=west]" >/dev/null
ctrl command "setblock 26 100 -12 minecraft:redstone_wire" >/dev/null
ctrl command "setblock 27 100 -12 minecraft:redstone_lamp" >/dev/null
ctrl wait 6 >/dev/null
chest_empty=$(wire_power 26 100 -12)
[ "$chest_empty" = 0 ] || fail "an empty chest gave wire power $chest_empty, expected 0"
ctrl command "item replace block 24 100 -12 container.0 with minecraft:diamond 1" >/dev/null
ctrl wait 6 >/dev/null
chest_one=$(wire_power 26 100 -12)
[ "$chest_one" = 1 ] || fail "a chest with one diamond gave wire power $chest_one, expected 1"
echo "  chest differential: empty $chest_empty, one diamond $chest_one"
echo "COMPARATOR: a basic storage's comparator read 0/8/15 on the wire at 0/1000000/2000000 FE with the readout's comparator column equal at every step (lamp off/on/on), and the same rig read a vanilla chest 0 empty and 1 with one diamond"

echo "PASS: redstone between bedrock or a flux block and obsidian becomes flux dust on a left-click (a stone base is refused, an empty press does nothing, 576 redstone gives 512 dust and leaves a stack), all seven carried shaped recipes craft with their declared id and count and consume their ingredients (two wrong patterns stay empty), the two storage upgrades and six config wipes craft with their declared ids and counts and consume their ingredients (four wrong patterns stay empty), an unlinked network moved nothing; joined, the plug drained the source at 120,000 FE/t, the network carried it two blocks to the point, the point filled the receiver, FE was conserved, a point on another network carried nothing, a full receiver refused more, breaking a device keeps its energy/settings (loaded 1234567 FE on network 4242 restored exactly, empty plain, wipe kept energy with its config gone in the parsed held components, upgrade summed six carried basics (each 100000 FE, network 55, priority 37) into a stack whose parsed held components read stored_energy 600000 and device_config network 55 / priority 37, a wiped plug carried no components, and a joined controller kept network 4242 config-only through break and place), a player holding a chargeable stack beside a joined controller gained whole item inserts exactly as the source lost them while a foreign-network controller beside them gained nothing, and wireless slot classes charged the non-selected hotbar, armor and off-hand stacks exactly while the selected stack gained nothing under HOT_BAR only, and the wireless setting persisted per world (store line parsed exact, relaunch charged again with no wireless command re-issued, a never-configured fresh-world profile gained exactly 0), and the block blacklist refused a listed basic storage beside a plug (plug gained exactly 0, source unmoved) while the unlisted control beside it drained and filled at exactly 120,000 FE/t with FE conserved, and the mid-run-reloaded config gates held in game (enableFluxRecipe=false left all 8 redstone in the gap and made no dust while restoring true made the press yield exactly 8 again, and basic_flux_storage on itemBlackListStrings held a joined basic at exactly 0 FE while unlisting it charged the same rig at the proved rate with sourceJ's loss exact, and the [energy] defaultLimit seeded mid-run made a fresh plug read limit 400000 FE/t exact (unseeded control 800000 parsed) while a gargantuan-to-gargantuan rig through it carried exactly 400000 FE/t over both measured windows), and enableChunkLoading held a joined plug's far chunk loaded and transferring at 120000 FE/t with the player out of render range while an unlinked off-rig chunk unloaded exact, released it on a mid-run false reload (exact no-device reads), and re-held it on restoring true, and the set-others superadmin branch held in game (a level-2 LAN guest refused unactivated at the cap and refused as a sub-level-3 source with the store byte-unchanged, set on by the level-3+ host by exact online name with its uuid store line at super_admin=1, joining past maximumPerPlayer=1 to read its network exact, and set off again by the console source, and the controller readout capacity followed the live seed in both directions (1200000 above and 400000 below, parsed capacity columns exact), and a plug player-placed into water read waterlogged=true parsed with the dry control false and a storage in water carrying no such property, and breaking the waterlogged plug left the measured minecraft:lava (ee172b7 engine waterlogged registry-id defect recorded), and a joined plug armed east toward a foreign storage and disarmed for its own network, air and a broken neighbour (parsed connection booleans), its east arm catching a summoned stone on the cable top where the disarmed face lets it fall to the floor (parsed resting heights), and the controller's network statistics parsed its transfer network's average FE/t within the measured rate band with exact member counts and summed buffers (a second network's controller reading zeros while its storage held 500000 FE), and the controller's out= statistic followed its wireless sends (parsed rate matched the measured stack-gain rate, a no-charge window left out= and the stack unmoved, and out= returned to its quiet value once charging stopped), and the controller's out= statistic summed the point's measured push rate and its wireless stack-gain rate on one network in one window (and the point's rate alone with the wireless off), and a surge-carrying point was served before a plain point at a higher user priority (its parsed priority the gain 100000, its receiver gaining at the herculean rate while the plain receiver stayed at exactly 0, and the same cell without the bit reversing the split by user priority), and /fluxnetworks surge toggled a point's surge mode in game (surge on parsed priority 100000 with its receiver gaining at the herculean rate while the higher-user-priority 9999 receiver stayed at exactly 0, and surge off parsed -9999 with the split reversed), and the [energy] tier defaults seeded mid-run made a fresh herculean storage read limit 90000 FE/t and a fresh basic read 1500000 FE capacity exact while a herculean-to-herculean rig carried exactly 90000 FE/t over both measured windows, and /fluxnetworks surge toggled a controller's surge mode in game (surge on parsed priority 100000 from user 37, the saved byte still answered 100000 after a relaunch with no command re-issued, and off restored 37), and a surged controller carried surge_mode 1b with its user priority 37 through a survival break (parsed device_config, network 4545) and its placed successor answered priority 100000 again, and a charged controller carried its 800000 FE demand buffer through a survival break (the drop parsed stored_energy 800000 and payload energy 800000 beside device_config) with its placed successor parsing 800000/800000 FE again), and the security records persisted across a world relaunch (the store sha256 unchanged with no security or member command re-issued, the LAN guest's USER record answering its 7001 info again, a recordless guest still refused, and the encrypted 7002 still asking, refusing and accepting hunter2), and the device owner on a joined device held in game (the LAN guest's placement saved its uuid as the plug's player_uuid, and after the owner BLOCKED it on the private 7001 the guest's info on its own device still answered while the same guest was refused on a 7001 device it did not own and a third, recordless player was refused), and the join re-sets the device owner held in game (the host's join of the guest-placed plug re-saved player_uuid as the joining host's, and the blocked guest's info was then refused while the host's info answered), and the device owner rode a survival break (the drop's parsed block_entity_data carried the host's player_uuid), and a storage's device menu opened in game (its cell refused a carried vanilla item with the cursor keeping it, took 16 flux dust from the same click and emptied the cursor, and a reopened menu read the same 16 from the saved block entity), and the device menu kept its access rule (a player BLOCKED on the private 7100 was refused the open with exactly one access-denied line and the screen stayed playing, the same player as a USER opened the 37-slot menu, its carried dust click landed 16, a blocked take moved nothing, a USER take emptied the cell, and a blocked carried click with the menu still open placed nothing), and every device type (plug, point, controller, basic and gargantuan storage) opened its 37-slot device menu while a plain stone block opened none, and a device menu's item cell rode a survival break and placement (the reopened menu read the same 16 flux dust, and an emptied cell came back empty, and a device's comparator signal followed its buffer (wire 0/8/15 at 0/1000000/2000000 FE, the readout's comparator column equal at every step, and a vanilla chest differential read 0 empty and 1 with one diamond))"
