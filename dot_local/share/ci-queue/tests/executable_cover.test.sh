#!/usr/bin/env bash
# Tests for serp's cover and stand-down rules (lib.sh: decide_inactive_serp, absent_track,
# view_flattop), with the exact thresholds. No root, no network. usage: cover.test.sh [lib.sh]
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
pass=0; fail=0
t() { local name=$1 want=$2 got=$3; if [[ $want == "$got" ]]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $name: want '$want' got '$got'"; fi; }
export CIQ_DIR; CIQ_DIR=$(mktemp -d); trap 'find "$CIQ_DIR" -depth -delete' EXIT
export CIQ_HOST=serp CIQ_FRESH=180
# shellcheck source=/dev/null
. "${1:-$here/../lib.sh}" || { echo "FAIL: cannot source"; exit 1; }
d() { decide_inactive_serp "$@"; }
# the clock stands still in this file (it reads no file times), so no test straddles a second
NOW=$(command date +%s); date() { if [[ ${1:-} == +%s ]]; then echo "$NOW"; else command date "$@"; fi; }

# --- standing down (serp serving, state flattop)
t "(i) flattop says serving -> drain"                         drain "$(d serving serving unknown 0 0 0)"
t "flattop draining -> keeps serving"                         none  "$(d serving draining active 100 100 0)"
t "flattop HEARD draining and listed for long -> keeps serving ((ii) needs it unheard)" none "$(d serving draining active 400 400 0)"
t "flattop heard stopped and listed for long -> keeps serving"  none  "$(d serving stopped idle 400 400 400)"
t "flattop stopped (heard, not running) -> keeps serving"     none  "$(d serving stopped offline 5000 0 5000)"
t "(ii) unheard, listed idle for 5 min -> drain"              drain "$(d serving stale idle 300 300 300)"
t "(ii) unheard, listed active for an hour -> drain"          drain "$(d serving stale active 3600 3600 3600)"
t "(ii) unheard, listed for 4 min 59 -> not yet"              none  "$(d serving stale idle 299 299 299)"
t "(ii) counts time listed, not time in one status"           drain "$(d serving stale active 10 400 400)"
t "unheard and offline -> keeps serving (it is covering)"     none  "$(d serving stale offline 5000 0 5000)"
t "unheard and the view unreadable -> keeps serving"          none  "$(d serving stale unknown 0 0 5000)"
# --- covering (serp stopped, state flattop)
t "absent and offline for 15 min -> start"                    start "$(d stopped stale offline 900 0 900)"
t "absent 15 min but offline only 14:59 -> not yet"           none  "$(d stopped stale offline 899 0 900)"
t "offline 15 min but watched only 14:59 -> not yet"          none  "$(d stopped stale offline 900 0 899)"
t "heard and stopped for 15 min, offline -> start (up but cannot run its runner)" start "$(d stopped stopped offline 2000 0 2000)"
t "absent but its runner is listed -> no cover (it lost only its path to serp)" none "$(d stopped stale idle 2000 2000 2000)"
t "absent, view unreadable -> no cover"                       none  "$(d stopped stale unknown 0 0 5000)"
t "serp's own runner still draining -> waits"                 none  "$(d draining stale offline 5000 0 5000)"
t "flattop serving and serp stopped -> nothing to do"         none  "$(d stopped serving idle 100 100 0)"

# --- absent_track
t "a serving heartbeat clears the count" "0" "$(absent_track serving)"
t "first sight of an absent flattop counts from now" "0" "$(absent_track stale)"
now=$NOW; echo "$((now - 600)) $((now - 60))" > "$CIQ_DIR/flattop-absent"
t "watched a minute ago: the count goes on" "600" "$(absent_track stopped)"
echo "$((now - 600)) $((now - 400))" > "$CIQ_DIR/flattop-absent"
t "a gap in watching restarts the count" "0" "$(absent_track stale)"
echo "garbage" > "$CIQ_DIR/flattop-absent"; t "a malformed file restarts the count" "0" "$(absent_track stale)"
absent_track draining >/dev/null; t "a draining heartbeat removes the file" "no" "$([[ -e $CIQ_DIR/flattop-absent ]] && echo yes || echo no)"

# --- view_flattop
t "no view file" "unknown 0 0" "$(view_flattop)"
printf 'flattop offline %s 0\nserp idle %s %s\nwritten %s\n' "$((now - 1000))" "$((now - 50))" "$((now - 50))" "$((now - 30))" > "$CIQ_DIR/forgejo-view"
t "offline for 1000 s" "offline 1000 0" "$(view_flattop)"
printf 'flattop active %s %s\nwritten %s\n' "$((now - 20))" "$((now - 400))" "$((now - 30))" > "$CIQ_DIR/forgejo-view"
t "active for 20 s, listed for 400 s" "active 20 400" "$(view_flattop)"
printf 'flattop idle %s %s\nwritten %s\n' "$((now - 20))" "$((now - 400))" "$((now - 181))" > "$CIQ_DIR/forgejo-view"
t "a view older than 3 minutes says nothing" "unknown 0 0" "$(view_flattop)"
printf 'flattop sleeping 1 1\nwritten %s\n' "$((now - 30))" > "$CIQ_DIR/forgejo-view"
t "a status it does not know" "unknown 0 0" "$(view_flattop)"
printf 'flattop idle x\nwritten %s\n' "$((now - 30))" > "$CIQ_DIR/forgejo-view"
t "a view from the older writer (no fourth field)" "unknown 0 0" "$(view_flattop)"

# --- the exact limits of "watching" and of a fresh view
n=$NOW; echo "$(( n - 600 )) $(( n - 170 ))" > "$CIQ_DIR/flattop-absent"; t "watched 170 s ago: the count goes on" "600" "$(absent_track stale)"
n=$NOW; echo "$(( n - 600 )) $(( n - 190 ))" > "$CIQ_DIR/flattop-absent"; t "watched 190 s ago: a gap, the count restarts" "0" "$(absent_track stale)"
n=$NOW; echo "$(( n - 600 )) $(( n - 30 ))" > "$CIQ_DIR/flattop-absent"; t "an old count and a serving heartbeat: 0, and the file goes" "0 no" "$(absent_track serving) $([[ -e $CIQ_DIR/flattop-absent ]] && echo yes || echo no)"
n=$NOW; printf 'flattop offline %s 0\nwritten %s\n' "$(( n - 1000 ))" "$(( n - 170 ))" > "$CIQ_DIR/forgejo-view"; t "a view written 170 s ago still counts" "offline 1000 0" "$(view_flattop)"
n=$NOW; printf 'flattop offline %s 0\nwritten %s\n' "$(( n - 1000 ))" "$(( n - 185 ))" > "$CIQ_DIR/forgejo-view"; t "a view written 185 s ago says nothing" "unknown 0 0" "$(view_flattop)"
n=$NOW; echo "$(( n - 600 )) $(( n - 170 ))" > "$CIQ_DIR/flattop-absent"; absent_track stale >/dev/null; t "a run moves 'last' to now" "yes" "$( (( $(cut -d' ' -f2 "$CIQ_DIR/flattop-absent") >= n )) && echo yes || echo no)"
n=$NOW; printf 'flattop offline %s 0\nwritten %s\n' "$(( n - 1000 ))" "$(( n - 180 ))" > "$CIQ_DIR/forgejo-view"; t "a view written exactly 180 s ago says nothing" "unknown 0 0" "$(view_flattop)"
t "serp's own runner draining while flattop serves -> no second signal" none "$(d draining serving idle 100 100 0)"
# --- times from the future (a clock that stepped back) are not believed
n=$NOW; printf 'flattop offline %s 0\nwritten %s\n' "$(( n - 1000 ))" "$(( n + 100 ))" > "$CIQ_DIR/forgejo-view"; t "a view written in the future says nothing" "unknown 0 0" "$(view_flattop)"
n=$NOW; printf 'flattop idle %s %s\nwritten %s\n' "$(( n + 100 ))" "$(( n - 400 ))" "$(( n - 10 ))" > "$CIQ_DIR/forgejo-view"; t "a status since the future says nothing" "unknown 0 0" "$(view_flattop)"
n=$NOW; printf 'flattop idle %s %s\nwritten %s\n' "$(( n - 400 ))" "$(( n + 100 ))" "$(( n - 10 ))" > "$CIQ_DIR/forgejo-view"; t "listed since the future says nothing" "unknown 0 0" "$(view_flattop)"
n=$NOW; echo "$(( n - 600 )) $(( n + 50 ))" > "$CIQ_DIR/flattop-absent"; t "last watched in the future: the count restarts" "0" "$(absent_track stale)"
n=$NOW; echo "$(( n + 50 )) $(( n - 30 ))" > "$CIQ_DIR/flattop-absent"; t "absent since the future: the count restarts" "0" "$(absent_track stale)"

echo "passed $pass, failed $fail"; (( fail == 0 ))
