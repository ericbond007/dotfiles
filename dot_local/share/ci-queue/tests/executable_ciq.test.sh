#!/usr/bin/env bash
# Tests for lib.sh. Run as any user: ./ciq.test.sh [path-to-lib.sh]. No root, no network, no systemd.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); lib=${1:-$here/../lib.sh}
pass=0; fail=0
t() { local name=$1 want=$2 got=$3; if [[ $want == "$got" ]]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $name: want '$want' got '$got'"; fi; }
export CIQ_DIR; CIQ_DIR=$(mktemp -d); trap 'rm -rf "$CIQ_DIR"' EXIT
export CIQ_HOST=serp CIQ_FRESH=180
# shellcheck source=/dev/null
. "$lib" || { echo "FAIL: cannot source $lib"; exit 1; }
journal_new() { :; }     # never the real journal in these tests

# --- the tasks a host's runner has taken
journal_new() { cat <<'J'
1796417501.278360 flattop forgejo-runner[1133937]: time="2026-12-04T15:51:41-05:00" level=info msg="task 1 repo is eric/ci-scratch https://data.forgejo.org https://git.ericbond.net/"
1796417502.000001 flattop forgejo-runner[1133937]: time="2026-12-04T15:51:42-05:00" level=info msg="runner: flattop, declared successfully"
1796417577.253856 flattop forgejo-runner[1133937]: time="2026-12-04T15:52:57-05:00" level=info msg="task 2 repo is eric/fire.Lake_2 https://data.forgejo.org https://git.ericbond.net/"
1796417578.000000 flattop sudo[55]: msg="task 9 repo is eric/not-the-runner https://x"
1796417579.000000 flattop forgejo-runner[1133937]: time="x" level=info msg="task 10 repo is eric/bad;name https://x"
1796417580.000000 flattop forgejo-runner[1133937]: time="x" level=info msg="task x repo is eric/a https://x"
J
}
tasks_collect
t "collect: the two task lines, as id repo epoch" "1 eric/ci-scratch 1796417501|2 eric/fire.Lake_2 1796417577" "$(paste -sd'|' "$CIQ_DIR/tasks")"
t "collect: the file is root's alone (jobs must not read which repositories ran here)" "600" "$(stat -c %a "$CIQ_DIR/tasks")"
for _ in $(seq 1 20001); do echo "5 eric/x 1"; done >> "$CIQ_DIR/tasks"; tasks_collect
t "collect: a file over 20000 lines is cut to its newest 5000" "5000" "$(grep -c . "$CIQ_DIR/tasks")"
printf '1 eric/ci-scratch 1796417501
2 eric/fire.Lake_2 1796417577
' > "$CIQ_DIR/tasks"; tasks_collect
t "collect twice: the file has duplicates…" "4" "$(grep -c . "$CIQ_DIR/tasks")"
t "…tasks_get does not" "1 eric/ci-scratch 1796417501|2 eric/fire.Lake_2 1796417577" "$(tasks_get | paste -sd'|')"
journal_new() { return 1; }
echo junk > "$CIQ_DIR/task-cursor"
t "collect reports a journal that cannot be read" "1" "$(tasks_collect; echo $?)"
tasks_collect; t "…and removes a cursor journalctl refused, so the next read starts over" "gone" "$([[ -e $CIQ_DIR/task-cursor ]] && echo there || echo gone)"
journal_new() { echo '1796417501.278360 flattop forgejo-runner[1]: time="x" level=info msg="task 8 repo is eric/a https://x"'; return 124; }
echo keep > "$CIQ_DIR/task-cursor"; rm -f "$CIQ_DIR/tasks"
t "collect on a timeout: fails, keeps what was read and keeps the cursor" "124 8 eric/a 1796417501 keep" "$(tasks_collect; echo "$? $(tasks_get) $(cat "$CIQ_DIR/task-cursor")")"
rm -f "$CIQ_DIR/task-cursor"
journal_new() { :; }
find "$CIQ_DIR" -name tasks-ok -delete; tasks_collect
t "a good collection leaves its mark for the metric writer" "yes" "$([[ -e $CIQ_DIR/tasks-ok ]] && echo yes || echo no)"
find "$CIQ_DIR" -name tasks-ok -delete; ( journal_new() { return 1; }; tasks_collect )
t "…a failed one does not" "no" "$([[ -e $CIQ_DIR/tasks-ok ]] && echo yes || echo no)"
t "collect under its own lock" "0" "$(tasks_collect_locked; echo $?)"
t "…and a failed read comes back through the lock" "1" "$(journal_new() { return 1; }; tasks_collect_locked; echo $?)"
t "…which is not the switch's lock" "1" "$(ls "$CIQ_DIR" | grep -c '^tasks.lock$')"
rm -f "$CIQ_DIR/tasks"; t "tasks_get with no file prints nothing" "" "$(tasks_get)"
journal_new() { :; }

# --- state file
t "missing state reads serp+invalid" "serp 0 0 invalid" "$(state_read_local)"
echo "garbage" > "$CIQ_DIR/active-host";        t "garbage is invalid" "serp 0 0 invalid" "$(state_read_local)"
printf 'flattop 3 100\nx\n' > "$CIQ_DIR/active-host"; t "two lines is invalid" "serp 0 0 invalid" "$(state_read_local)"
echo "wanda 1 1" > "$CIQ_DIR/active-host";      t "unknown host is invalid" "serp 0 0 invalid" "$(state_read_local)"
rm -f "$CIQ_DIR/active-host"
t "first set gives counter 1" "serp 1" "$(state_set serp | cut -d' ' -f1,2)"
t "second set gives counter 2" "flattop 2" "$(state_set flattop | cut -d' ' -f1,2)"
t "set rejects another host" "2" "$(state_set wanda >/dev/null 2>&1; echo $?)"
t "set-if with the right counter" "set serp 3" "$(state_set_if serp 2 | cut -d' ' -f1-3)"
t "set-if with a stale counter is skipped" "skipped serp 3" "$(state_set_if flattop 2 | cut -d' ' -f1-3)"
t "…and the file is unchanged" "serp 3" "$(state_read_local | cut -d' ' -f1,2)"
t "file mode is 0644" "644" "$(stat -c %a "$CIQ_DIR/active-host")"
printf 'flattop 3 100\nx' > "$CIQ_DIR/active-host"; t "two lines without a final newline is invalid" "serp 0 0 invalid" "$(state_read_local)"
t "set-if on an invalid file is skipped" "skipped serp 0" "$(state_set_if serp 0 | cut -d' ' -f1-3)"
t "set on an invalid file starts again at 1" "serp 1" "$(state_set serp | cut -d' ' -f1,2)"

# --- heartbeats
t "no heartbeat is stale" "stale" "$(hb_get flattop)"
hb_put flattop serving;                          t "fresh heartbeat" "serving" "$(hb_get flattop)"
touch -d '4 minutes ago' "$CIQ_DIR/hb-flattop";  t "old heartbeat is stale" "stale" "$(hb_get flattop)"
t "hb_put rejects a bad value" "2" "$(hb_put flattop idle >/dev/null 2>&1; echo $?)"

# --- off record
t "no off record" "none" "$(offrec_get)"
offrec_write 5 1;                                t "off record round trip" "5 1" "$(offrec_get)"
echo "junk" > "$CIQ_DIR/off-record";             t "unparsable off record still counts as present" "0 0" "$(offrec_get)"
offrec_clear;                                    t "cleared" "none" "$(offrec_get)"

# --- runner_state
A=inactive; I=""; unit_prop() { [[ $1 == ActiveState ]] && echo "$A" || echo "$I"; }
t "inactive is stopped" "stopped" "$(runner_state)"
A=failed;  t "failed is stopped" "stopped" "$(runner_state)"
A=active; I=aaa; t "active with no drain marker is serving" "serving" "$(runner_state)"
echo aaa > "$CIQ_DIR/draining"; t "active and the marked invocation is draining" "draining" "$(runner_state)"
I=bbb; t "a NEW invocation is serving again" "serving" "$(runner_state)"
A=deactivating; t "deactivating is draining" "draining" "$(runner_state)"
A=activating; I=ccc; t "activating (start check, clean-up, waiting to restart) is NOT serving" "stopped" "$(runner_state)"
rm -f "$CIQ_DIR/draining"; systemctl() { return 1; }; runner_drain
t "a drain that signalled nothing leaves no marker" "" "$(cat "$CIQ_DIR/draining" 2>/dev/null)"
systemctl() { return 0; }; A=active; runner_drain
t "a drain that signalled marks that run" "draining" "$(runner_state)"
unset -f systemctl; rm -f "$CIQ_DIR/draining"

# --- decide: HOST STATE OFF RUNNER HB_FLATTOP
t "flattop active stopped -> start"       start "$(decide flattop flattop 0 stopped stale)"
t "flattop active serving -> none"        none  "$(decide flattop flattop 0 serving stale)"
t "flattop active draining -> wait"       wait  "$(decide flattop flattop 0 draining stale)"
t "flattop with off record -> drain"      drain "$(decide flattop flattop 1 serving stale)"
t "flattop state serp serving -> drain"   drain "$(decide flattop serp 0 serving stale)"
t "flattop state serp stopped -> none"    none  "$(decide flattop serp 0 stopped stale)"
t "flattop off, draining -> none"         none  "$(decide flattop serp 1 draining stale)"
t "serp active stopped -> start"          start "$(decide serp serp 0 stopped stale)"
t "serp active draining -> wait"          wait  "$(decide serp serp 0 draining serving)"
t "serp not active, flattop serving -> drain" drain "$(decide serp flattop 0 serving serving)"
t "serp not active, flattop draining -> keeps serving" none "$(decide serp flattop 0 serving draining)"
t "serp not active, flattop stopped -> keeps serving"  none "$(decide serp flattop 0 serving stopped)"
t "serp not active, heartbeat stale -> keeps serving"  none "$(decide serp flattop 0 serving stale)"
t "serp not active and stopped -> none (no cover yet)" none "$(decide serp flattop 0 stopped stale)"

# --- start_allowed: HOST STATE OFF HB_FLATTOP
ok() { "$@" && echo yes || echo no; }
t "flattop may start when active"            yes "$(ok start_allowed flattop flattop 0 stale)"
t "flattop refused with an off record"       no  "$(ok start_allowed flattop flattop 1 stale)"
t "flattop refused when state is serp"       no  "$(ok start_allowed flattop serp 0 stale)"
t "serp may start when active"               yes "$(ok start_allowed serp serp 0 serving)"
t "serp refused while flattop serves"        no  "$(ok start_allowed serp flattop 0 serving)"
t "serp may restart while flattop drains"    yes "$(ok start_allowed serp flattop 0 draining)"
t "serp may restart with a stale heartbeat"  yes "$(ok start_allowed serp flattop 0 stale)"

# --- reconcile on serp (stubs record what was done)
log=$CIQ_DIR/did; : > "$log"
runner_start() { echo start >> "$log"; A=active; I=new1; }
runner_drain() { echo drain >> "$log"; echo "$I" > "$CIQ_DIR/draining"; }
DOC=0; run_doctor() { return $DOC; }
rm -f "$CIQ_DIR/draining" "$CIQ_DIR/active-host" "$CIQ_DIR/hb-flattop"; A=inactive; I=""
state_set serp >/dev/null
t "serp reconcile starts its runner"      "serp state=serp off=0 action=start runner=serving" "$(reconcile 2>/dev/null)"
t "…and writes its heartbeat"             "serving" "$(hb_get serp)"
A=active; I=new1          # $(…) ran the stub in a subshell: carry its effect over
state_set flattop >/dev/null; hb_put flattop draining
t "serp keeps serving while flattop only drains" "action=none" "$(reconcile 2>/dev/null | grep -o 'action=[a-z]*')"
hb_put flattop serving
t "serp drains once flattop serves"       "action=drain runner=draining" "$(reconcile 2>/dev/null | grep -o 'action=.*')"
A=inactive; DOC=1; state_set serp >/dev/null; : > "$log"
t "a failing doctor blocks the start"     "action=start runner=stopped" "$(reconcile 2>/dev/null | grep -o 'action=.*')"
t "…nothing was started"                  "" "$(cat "$log")"
DOC=0

# --- serp and an absent flattop: cover (D12) and standing down for a flattop it cannot hear (rule ii)
view() { local n; n=$(date +%s); printf 'flattop %s %s %s\nserp idle 1 1\nwritten %s\n' "$1" "$(( n - $2 ))" "$(( $3 > 0 ? n - $3 : 0 ))" "$(( n - ${4:-10} ))" > "$CIQ_DIR/forgejo-view"; }
absent() { local n; n=$(date +%s); echo "$(( n - $1 )) $(( n - ${2:-30} ))" > "$CIQ_DIR/flattop-absent"; }
cover_world() { rm -f "$CIQ_DIR/draining" "$CIQ_DIR/hb-flattop" "$CIQ_DIR/forgejo-view" "$CIQ_DIR/flattop-absent"; A=inactive; I=""; : > "$log"; state_set flattop >/dev/null; }
act() { reconcile 2>"$CIQ_DIR/err" | grep -o 'action=[a-z]*'; }
cover_world; view offline 1000 0; absent 950
t "cover: flattop absent and offline in Forgejo for 15 minutes: serp starts" "action=start" "$(act)"
t "…and says that it covers, with both counts" "1" "$(grep -cE 'COVERING for flattop, absent 95[0-9]s, offline in Forgejo 100[0-9]s' "$CIQ_DIR/err")"
cover_world; view offline 1000 0; absent 100
t "cover: absent only briefly: nothing" "action=none" "$(act)"
cover_world; view offline 100 0; absent 1000
t "cover: offline in Forgejo only briefly: nothing" "action=none" "$(act)"
cover_world; absent 1000
t "cover: no view of Forgejo: nothing" "action=none" "$(act)"
cover_world; view offline 1000 0 500; absent 1000
t "cover: a stale view of Forgejo: nothing" "action=none" "$(act)"
cover_world; view idle 1000 1000; absent 1000
t "cover: Forgejo lists flattop's runner: nothing" "action=none" "$(act)"
cover_world; view offline 1000 0; absent 1000 400; n=$(date +%s)
t "cover: this reconciler was not watching (a gap): the count starts again" "action=none yes" "$(act) $( (( $(cut -d' ' -f1 "$CIQ_DIR/flattop-absent") >= n )) && echo yes || echo no)"
cover_world; view offline 1000 0
t "cover: the first look counts from now" "action=none" "$(act)"
cover_world; view offline 1000 0; absent 1000; hb_put flattop draining
t "cover: flattop reports draining: not absent, and the count is dropped" "action=none no" "$(act) $([[ -e $CIQ_DIR/flattop-absent ]] && echo yes || echo no)"
cover_world; view offline 1000 0; absent 1000; hb_put flattop stopped
t "cover: flattop reports stopped (up, but not serving) and is offline in Forgejo: serp starts" "action=start" "$(act)"
cover_world; view offline 1000 0; absent 1000; DOC=1
t "cover: a failing doctor still blocks the start" "action=start " "$(act) $(cat "$log")"; DOC=0
cover_world; A=active; I=new1; view offline 2000 0; absent 2000
t "covering: serp keeps serving while flattop stays away" "action=none" "$(act)"
cover_world; A=active; I=new1; view idle 400 400
t "stand down (ii): flattop unheard but listed by Forgejo for 5 minutes: serp drains" "action=drain" "$(act)"
cover_world; A=active; I=new1; view active 100 400
t "stand down (ii): idle then active counts as listed without a break" "action=drain" "$(act)"
t "…and the log gives the time listed, not the time in one status" "1" "$(grep -cE 'Forgejo lists flattop active for 40[0-9]s' "$CIQ_DIR/err")"
cover_world; A=active; I=new1; view idle 100 100
t "stand down (ii): listed only briefly: nothing" "action=none" "$(act)"
cover_world; A=active; I=new1; view idle 400 400 500
t "stand down (ii): a stale view: nothing" "action=none" "$(act)"
cover_world; A=active; I=new1; view idle 400 400; hb_put flattop stopped
t "stand down (ii) needs flattop UNHEARD: a flattop that reports stopped is believed" "action=none" "$(act)"
state_set serp >/dev/null; rm -f "$CIQ_DIR/draining"; A=active; I=new1; view idle 400 400; rm -f "$CIQ_DIR/hb-flattop"
rm -f "$CIQ_DIR/flattop-absent"
t "state serp: none of this applies, and nothing is counted" "action=none no" "$(act) $([[ -e $CIQ_DIR/flattop-absent ]] && echo yes || echo no)"

# --- reconcile on flattop (the path to serp is a stub over a second directory)
CIQ_HOST=flattop; S=$(mktemp -d); F=$CIQ_DIR; UP=1; GARB=0
remote() { (( UP )) || return 255; ( CIQ_DIR=$S; case $1 in state-get) state_read_local;; state-set-if) if (( GARB )); then echo "weird"; else state_set_if "$2" "$3"; fi;; hb-put) hb_put "$2" "$3";; esac ); }
( CIQ_DIR=$S; state_set flattop >/dev/null ); A=inactive; I=""; : > "$log"; rm -f "$F/draining"
t "flattop starts when the state is flattop" "flattop state=flattop off=0 action=start runner=serving" "$(reconcile 2>/dev/null)"
t "…cached the state"                     "flattop 1" "$(cache_get | cut -d' ' -f1,2)"
t "…and its heartbeat reached serp"       "serving" "$(CIQ_DIR=$S hb_get flattop)"
A=active; I=new1
UP=0; offrec_write 1 1
t "off with serp unreachable drains from the off record" "action=drain runner=draining" "$(reconcile 2>/dev/null | grep -o 'action=.*')"
t "…the flag is still set"                "1 1" "$(offrec_get)"
UP=1; A=inactive
t "serp back: the held-back off is applied" "state=serp" "$(reconcile 2>/dev/null | grep -o 'state=[a-z]*')"
t "…serp's state is serp, counter 2"      "serp 2" "$(CIQ_DIR=$S state_read_local | cut -d' ' -f1,2)"
t "…flag cleared, record kept"            "2 0" "$(offrec_get)"
( CIQ_DIR=$S; state_set flattop >/dev/null ); offrec_write 2 1     # a newer `on` happened: counter is now 3
reconcile >/dev/null 2>&1
t "a held-back off does NOT undo a newer on" "flattop 3" "$(CIQ_DIR=$S state_read_local | cut -d' ' -f1,2)"
t "…and is not retried"                   "2 0" "$(offrec_get)"
offrec_write 2 1; GARB=1; reconcile >/dev/null 2>&1; GARB=0
t "an answer that is neither 'set' nor 'skipped' keeps the flag" "2 1" "$(offrec_get)"
offrec_clear; echo "flattop 9 9" > "$F/state-cache"; echo junk > "$S/active-host"; A=inactive
t "serp's state invalid: flattop reads serp" "state=serp" "$(reconcile 2>/dev/null | grep -o 'state=[a-z]*')"
t "…and its cache no longer says flattop"  "serp 0" "$(cache_get | cut -d' ' -f1,2)"
rm -f "$F/state-cache"; UP=0; offrec_clear
t "no cache and serp unreachable: assumes serp" "state=serp" "$(reconcile 2>/dev/null | grep -o 'state=[a-z]*')"
rm -rf "$S"

# --- reconcile collects the tasks
journal_new() { echo '1796417501.278360 flattop forgejo-runner[1]: time="x" level=info msg="task 7 repo is eric/a https://x"'; }
rm -f "$CIQ_DIR/tasks"; reconcile >/dev/null 2>&1
t "reconcile collects the journal's task lines" "7 eric/a 1796417501" "$(tasks_get)"
journal_new() { return 1; }
t "reconcile succeeds and still prints its line when the journal cannot be read" "0 1" "$(reconcile >"$CIQ_DIR/out" 2>/dev/null; echo "$? $(grep -c 'state=' "$CIQ_DIR/out")")"
journal_new() { :; }

echo "passed $pass, failed $fail"; (( fail == 0 ))
