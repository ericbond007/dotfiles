#!/usr/bin/env bash
# Tests for the ci-queue command's Forgejo paths (off --now, step 5 of off, rerun).
# Run as any user: ./ci-queue.test.sh <path-to-ci-queue> <dir-holding-forge.sh>
# No network, no token, no ssh, no sudo: H, the API, sleep and the token read are replaced.
set -uo pipefail
cli=${1:?path to ci-queue}; export CIQ_SHARE=${2:?directory holding forge.sh}
pass=0; fail=0
t() { local name=$1 want=$2 got=$3; if [[ $want == "$got" ]]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $name: want '$want' got '$got'"; fi; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
export FORGE_CACHE=$W/cache; FX=$W/fx; mkdir -p "$FX"
# shellcheck source=/dev/null
CIQ_SOURCE_ONLY=1 . "$cli" || { echo "FAIL: cannot source $cli"; exit 1; }
me=flattop
key() { tr -c 'A-Za-z0-9\n' '_' <<<"$1"; }
fx() { printf '%s\n' "$2" > "$FX/$(key "$1")"; }
api_get() { local f; f=$FX/$(key "$1"); [[ -r $f ]] && cat "$f"; }
forge_init() { FORGE_TOK=x; }
sleep() { :; }
POSTS=$W/posts; POSTCODE=204; AFTER=cancelled; AFTERJOBS=""; CANCEL_TAKES=0; SENDCODE=200; SENDBODY='{}'
api_send() { echo "$1 $2 $3" >> "$POSTS"; [[ $SENDCODE == 200 && -n ${ONMERGE:-} ]] && eval "$ONMERGE"; printf '%s\n%s\n' "$SENDBODY" "$SENDCODE"; }
# a cancel changes what Forgejo then answers for the run (and, if set, for its job list)
api_post() {
  echo "$1" >> "$POSTS"
  if [[ $1 == */cancel ]] && [[ $POSTCODE == 204 || $CANCEL_TAKES == 1 ]]; then
    fx "/repos/eric/a/actions/runs/50" "{\"id\":50,\"status\":\"$AFTER\",$RUNFACTS}"
    [[ -n $AFTERJOBS ]] && fx "/repos/eric/a/actions/runs/50/jobs" "$AFTERJOBS"
  fi
  if [[ $1 == */rerun ]]; then echo "${RERUNCODE:-204}"; else echo "$POSTCODE"; fi
}
SERP_RS=serving; FLAT_RS=draining; FLAT_TASKS_OK=1
H() { # the two hosts, replaced
  case "$1 $2" in
    "flattop tasks") (( FLAT_TASKS_OK )) && echo "13 eric/a 100";;
    "serp tasks") echo "31 eric/a 100";;
    "flattop runner-state") echo "$FLAT_RS";;
    "serp runner-state") echo "$SERP_RS";;
    *) return 1;;
  esac
}
world() { # trigger ref : one running run (50) whose job 60 is flattop's task 13
  rm -rf "$FX"; mkdir -p "$FX"; : > "$POSTS"
  fx "/user/repos?limit=50" '[{"full_name":"eric/a","has_actions":true}]'
  fx "/repos/eric/a/actions/runs?status=running&limit=50" "{\"workflow_runs\":[{\"id\":50,\"workflow_id\":\"ci.yml\",\"created\":\"2026-12-08T16:36:43-05:00\"}]}"
  fx "/repos/eric/a/actions/runs?status=waiting&limit=50" '{"workflow_runs":[]}'
  fx "/repos/eric/a/actions/runs/50/jobs" '[{"id":60,"name":"unit tests","status":"running","task_id":13}]'
  RUNFACTS="\"trigger_event\":\"$1\",\"prettyref\":\"$2\",\"repository\":{\"default_branch\":\"master\"}"
  fx "/repos/eric/a/actions/runs/50" "{\"id\":50,\"status\":\"running\",$RUNFACTS}"
}
posts() { tr '\n' ' ' < "$POSTS" | sed 's/ $//'; }
CANCEL=/repos/eric/a/actions/runs/50/cancel

# --- off --now
world pull_request '#12'; AFTERJOBS='[{"id":60,"name":"unit tests","status":"cancelled","task_id":13}]'
out=$( cmd_off_now 2>&1 ); rc=$?
t "now: a pull request's run is cancelled and its job re-run" "$CANCEL /repos/eric/a/actions/jobs/60/rerun" "$(posts)"
t "now: …rc 0" "0" "$rc"
t "now: …and says so" "now: re-run requested: job 'unit tests'" "$(grep 're-run requested' <<<"$out")"

world push master
out=$( cmd_off_now 2>&1 ); rc=$?
t "now: a push to the default branch is not cancelled" "" "$(posts)"
t "now: …rc 0, and it says why" "0 1" "$rc $(grep -c 'NOT cancelled: eric/a run 50 tests a push to master' <<<"$out")"
world push master; fx "/repos/eric/a/actions/runs/50" '{"id":50,"status":"running"}'
out=$( cmd_off_now 2>&1 ); rc=$?
t "now: a run whose trigger and branch cannot be read is NOT cancelled, rc 1" "1  1" "$rc $(posts) $(grep -c 'NOT cancelled: eric/a run 50: its trigger or branch could not be read' <<<"$out")"
world push master; fx "/repos/eric/a/actions/runs/50" '{"id":50,"status":"running","trigger_event":"push","prettyref":"master","repository":{}}'
out=$( cmd_off_now 2>&1 ); rc=$?
t "now: …nor one whose default branch alone is missing" "1 " "$rc $(posts)"
world push master; rm -f "$FX/$(key /repos/eric/a/actions/runs/50)"
out=$( cmd_off_now 2>&1 ); rc=$?
t "now: …nor one whose own answer cannot be read" "1 " "$rc $(posts)"
world pull_request '#12'; fx "/repos/eric/a/actions/runs/50/jobs" '[{"id":60,"name":"unit tests","status":"running","task_id":77}]'
out=$( cmd_off_now 2>&1 ); rc=$?
t "now: a running job on a host nobody knows is never 'holds no job'" "1  0 1" "$rc $(posts) $(grep -c 'holds no job' <<<"$out") $(grep -c "a running job's host is not known" <<<"$out")"
t "step 5: …and step 5 says 'not known' too" "0 1" "$(off_step5 | grep -c 'holds no job') $(off_step5 | grep -c "a running job's host is not known")"
world push feature
( cmd_off_now >/dev/null 2>&1 ); t "now: a push to another branch IS cancelled" "$CANCEL" "$(posts | cut -d' ' -f1)"
world workflow_dispatch master
( cmd_off_now >/dev/null 2>&1 ); t "now: a dispatch on the default branch IS cancelled" "$CANCEL" "$(posts | cut -d' ' -f1)"

world pull_request '#12'; POSTCODE=403
out=$( cmd_off_now 2>&1 ); rc=$?
t "now: a refused cancel: rc 1, nothing re-run" "1 $CANCEL" "$rc $(posts)"
t "now: …and names the code, what the run reads, and what to do if it ends cancelled after all" "1" "$(grep -c "FAILED (HTTP 403); the run reads 'running'; if it ends cancelled: ci-queue rerun eric/a 50" <<<"$out")"
world pull_request '#12'; POSTCODE=000; CANCEL_TAKES=1; AFTERJOBS='[{"id":60,"name":"unit tests","status":"cancelled","task_id":13}]'
out=$( cmd_off_now 2>&1 ); rc=$?
t "now: a cancel with no answer that took effect anyway: the run is re-run" "0 $CANCEL /repos/eric/a/actions/jobs/60/rerun" "$rc $(posts)"
t "now: …and it says the call had no clear answer" "1" "$(grep -c "answered HTTP 000, but the run reads 'cancelled'" <<<"$out")"
CANCEL_TAKES=0
POSTCODE=204

world pull_request '#12'; AFTER=running; AFTERJOBS=""
out=$( cmd_off_now 2>&1 ); rc=$?
t "now: a run that keeps running after the cancel: rc 1, not re-run" "1 $CANCEL" "$rc $(posts)"
t "now: …and tells what to do" "1" "$(grep -c "reads 'running' after the cancel: not re-run; if it ends cancelled: ci-queue rerun eric/a 50" <<<"$out")"
world pull_request '#12'; AFTER=success
out=$( cmd_off_now 2>&1 ); rc=$?
t "now: a run that finished first: rc 0, not re-run" "0 $CANCEL" "$rc $(posts)"
AFTER=cancelled

world pull_request '#12'; AFTERJOBS='[{"id":60,"name":"a","status":"cancelled","task_id":13},{"id":61,"name":"b","status":"success","task_id":31},{"id":62,"name":"c","status":"cancelled","task_id":0}]'
( cmd_off_now >/dev/null 2>&1 ); rc=$?
t "now: of three jobs, the two cancelled ones are re-run, once each" "0 $CANCEL /repos/eric/a/actions/jobs/60/rerun /repos/eric/a/actions/jobs/62/rerun" "$rc $(posts)"
AFTERJOBS='[{"id":60,"name":"unit tests","status":"cancelled","task_id":13}]'

world pull_request '#12'; fx "/repos/eric/a/actions/runs/50/jobs" '[{"id":60,"name":"unit tests","status":"running","task_id":13}]'
# the job ends between the listing and the cancel: the second read of the job list shows success
n=0; api_get() { local f; f=$FX/$(key "$1"); if [[ $1 == */runs/50/jobs ]]; then echo x >> "$W/reads"; (( $(grep -c . "$W/reads") > 1 )) && { echo '[{"id":60,"name":"unit tests","status":"success","task_id":13}]'; return 0; }; fi; [[ -r $f ]] && cat "$f"; }
: > "$W/reads"; out=$( cmd_off_now 2>&1 ); rc=$?
t "now: a job that ended meanwhile is not cancelled" "0  1" "$rc $(posts) $(grep -c 'no longer running: nothing cancelled' <<<"$out")"
api_get() { local f; f=$FX/$(key "$1"); [[ -r $f ]] && cat "$f"; }
world pull_request '#12'; : > "$W/reads"
api_get() { local f; f=$FX/$(key "$1"); if [[ $1 == */runs/50/jobs ]]; then echo x >> "$W/reads"; (( $(grep -c . "$W/reads") > 1 )) && return 1; fi; [[ -r $f ]] && cat "$f"; }
out=$( cmd_off_now 2>&1 ); rc=$?
t "now: a job list unreadable at the re-check: rc 1, nothing cancelled, and it says so" "1  1" "$rc $(posts) $(grep -c 'could not be read again: nothing cancelled' <<<"$out")"
api_get() { local f; f=$FX/$(key "$1"); [[ -r $f ]] && cat "$f"; }
world pull_request '#12'; out=$( RERUNCODE=400; cmd_off_now 2>&1 ); rc=$?
t "now: a refused re-run: rc 1, and it says so" "1 1" "$rc $(grep -c "now: re-run of job 'unit tests' FAILED (HTTP 400)" <<<"$out")"

world pull_request '#12'
out=$( OFF_FLAG=1; cmd_off_now 2>&1 ); rc=$?
t "now: refused when serp did not record the state" "1  1" "$rc $(posts) $(grep -c 'serp did not record the state' <<<"$out")"
out=$( SERP_RS=stopped; cmd_off_now 2>&1 ); rc=$?
t "now: refused when serp's runner is not serving" "1  1" "$rc $(posts) $(grep -c "serp's runner is 'stopped'" <<<"$out")"
out=$( FLAT_TASKS_OK=0; cmd_off_now 2>&1 ); rc=$?
t "now: refused when flattop's task list cannot be read" "1  1" "$rc $(posts) $(grep -c 'its job cannot be identified' <<<"$out")"
out=$( forge_init() { return 1; }; cmd_off_now 2>&1 ); rc=$?
t "now: refused when the token cannot be read" "1  1" "$rc $(posts) $(grep -c "nothing was cancelled: the sessions' token could not be read from 1Password" <<<"$out")"
rm -f "$FX/$(key "/repos/eric/a/actions/runs?status=running&limit=50")"
out=$( cmd_off_now 2>&1 ); rc=$?
t "now: refused when a runs list cannot be read (never 'holds no job')" "1  0 1" "$rc $(posts) $(grep -c 'holds no job' <<<"$out") $(grep -c "nothing was cancelled: Forgejo's API did not answer" <<<"$out")"
world pull_request '#12'; fx "/repos/eric/a/actions/runs/50/jobs" '[{"id":60,"name":"unit tests","status":"running","task_id":31}]'
out=$( cmd_off_now 2>&1 ); rc=$?
t "now: a job that is serp's is left alone" "0  1" "$rc $(posts) $(grep -c 'flattop holds no job: nothing to cancel' <<<"$out")"

# --- step 5 of off
world pull_request '#12'
t "step 5 names flattop's job" "1" "$(off_step5 | grep -c '^step 5: flattop is finishing: eric/a  ci.yml / unit tests  run 50  RUNNING on flattop')"
t "step 5 with the token unreadable" "1" "$( (forge_init() { return 1; }; off_step5) | grep -c 'is not known')"
t "step 5 with flattop's task list unreadable" "1" "$( (FLAT_TASKS_OK=0; off_step5) | grep -c 'is not known')"
rm -f "$FX/$(key "/repos/eric/a/actions/runs?status=running&limit=50")"
t "step 5 with a runs list unreadable: 'not known', never 'draining'" "1 0" "$(off_step5 | grep -c "Forgejo's API did not answer") $(off_step5 | grep -c 'still draining')"
world pull_request '#12'
fx "/repos/eric/a/actions/runs/50/jobs" '[{"id":60,"name":"unit tests","status":"running","task_id":31}]'
t "step 5: no job of flattop's while it still drains is NOT 'holds no job'" "0 1" "$(off_step5 | grep -c 'holds no job') $(off_step5 | grep -c 'still draining')"
t "step 5: no job and the runner stopped" "1" "$( (FLAT_RS=stopped; off_step5) | grep -c 'flattop holds no job')"
t "on serp the token is read as on any host (serp has the service account since 2026-12-09)" "yes 0" "$( (me=serp; forge_init() { echo READ >> "$W/tokread"; FORGE_TOK=x; }; off_step5 | grep -c 'not read on serp' > "$W/n"); echo "$([[ -e $W/tokread ]] && echo yes || echo no) $(cat "$W/n")")"

# --- the job section of status
world pull_request '#12'
t "status: the job is listed" "1" "$(jobs_section | grep -c 'RUNNING on flattop')"
rm -f "$FX/$(key "/repos/eric/a/actions/runs?status=running&limit=50")" "$FX/$(key "/repos/eric/a/actions/runs?status=waiting&limit=50")"
t "status: no run list readable is 'not available', never 'none running'" "1 0" "$(jobs_section | grep -c 'not available: no run list could be read') $(jobs_section | grep -c 'none running')"

# --- flattop alone (flattop answers "solo" to `mode`)
HLOG=$W/hlog; OFFREC=none; RECRC=0; WRITERC=0
H() {
  echo "$*" >> "$HLOG"
  case "$1 $2" in
    "flattop mode") echo solo;;
    "flattop tasks") echo "13 eric/a 100";;
    "flattop runner-state") echo "$FLAT_RS";;
    "flattop offrec-write") return "$WRITERC";;
    "flattop offrec-clear") return 0;;
    "flattop reconcile") echo "flattop state=flattop off=1 action=drain runner=draining mode=solo"; return "$RECRC";;
    "flattop facts") printf 'host=flattop\nrunner=%s\noffrec=%s\nmode=solo\ndoctor=%s\ntimer=%s\n' "$FLAT_RS" "$OFFREC" "${DOCTOR:-ok}" "${TIMER:-active}";;
    "flattop doctor") echo "ok    command git";;
    *) return 1;;
  esac
}
hcalls() { grep -c "^$1" "$HLOG"; }
MODE=""; : > "$HLOG"; world pull_request '#12'; FLAT_RS=draining
out=$( cmd_off 2>&1 ); rc=$?
t "solo off: writes the off record, reconciles, reports steps 1 to 5" "0 1 1 1 1 1" "$rc $(grep -c '^step 1: flattop runs alone' <<<"$out") $(grep -c '^step 2: flattop: flattop state=flattop off=1' <<<"$out") $(grep -c "^step 3: flattop's runner is draining" <<<"$out") $(grep -c '^step 4: skipped' <<<"$out") $(grep -c '^step 5: flattop is finishing: eric/a' <<<"$out")"
t "solo off: …the record is '0 0', and serp is never asked" "1 0" "$(hcalls 'flattop offrec-write 0 0') $(hcalls serp)"
MODE=""; FLAT_RS=serving
out=$( cmd_off 2>&1 ); rc=$?
t "solo off: a runner still serving after the reconcile fails step 3" "1 1" "$rc $(grep -c "step 3 FAILED: flattop's runner is 'serving'" <<<"$out")"
MODE=""; FLAT_RS=draining; WRITERC=1
out=$( cmd_off 2>&1 ); rc=$?
t "solo off: an off record that was not taken fails step 2 and says nothing changed" "1 1" "$rc $(grep -c 'step 2 FAILED.*Nothing was changed' <<<"$out")"
WRITERC=0
MODE=""; : > "$HLOG"; world pull_request '#12'; AFTERJOBS='[{"id":60,"name":"unit tests","status":"cancelled","task_id":13}]'
out=$( cmd_off_now 2>&1 ); rc=$?
t "solo off --now: the run is cancelled and its job queued again, without asking serp" "0 $CANCEL /repos/eric/a/actions/jobs/60/rerun 0" "$rc $(posts) $(hcalls serp)"
t "solo off --now: …and says the jobs wait for 'ci-queue on'" "1" "$(grep -c "queued again and start after 'ci-queue on'" <<<"$out")"
MODE=""; world push master
out=$( cmd_off_now 2>&1 ); rc=$?
t "solo off --now: a push to the default branch is still not cancelled, and nothing is said about queueing again" "0  0" "$rc $(posts) $(grep -c 'queued again' <<<"$out")"
MODE=""; : > "$HLOG"
out=$( cmd_on 2>&1 ); rc=$?
t "solo on: clears the off record, reconciles, never asks serp" "0 1 1 0 1" "$rc $(hcalls 'flattop offrec-clear') $(hcalls 'flattop reconcile') $(hcalls serp) $(grep -c '^step 5: check with: ci-queue status' <<<"$out")"
MODE=""; RECRC=1
out=$( cmd_on 2>&1 ); rc=$?
t "solo on: a reconcile that fails is step 4 FAILED" "1 1" "$rc $(grep -c 'step 4 FAILED' <<<"$out")"
RECRC=0
world pull_request '#12'
MODE=""; OFFREC="0 0"; FLAT_RS=stopped; out=$( cmd_status 2>&1 ); rc=$?
t "solo status: switched off and stopped is consistent (rc 0), and says jobs wait" "0 1 1 0" "$rc $(grep -c "switched off (off record: 0 0): jobs wait until 'ci-queue on'" <<<"$out") $(grep -c '^  consistent' <<<"$out") $(grep -c '!!' <<<"$out")"
MODE=""; OFFREC=none; FLAT_RS=serving; : > "$HLOG"; out=$( cmd_status 2>&1 ); rc=$?
t "solo status: switched on and serving is consistent; serp is not asked" "0 1 1 0" "$rc $(grep -c 'switched on and its runner is serving' <<<"$out") $(grep -c '^  runner=serving' <<<"$out") $(hcalls serp)"
MODE=""; FLAT_RS=stopped; out=$( cmd_status 2>&1 ); rc=$?
t "solo status: switched on but not serving is a !! and rc 1" "1 1" "$rc $(grep -c "!! flattop is switched on but its runner is 'stopped'" <<<"$out")"
MODE=""; OFFREC="0 0"; FLAT_RS=serving; out=$( cmd_status 2>&1 ); rc=$?
t "solo status: serving although switched off is a !! and rc 1" "1 1" "$rc $(grep -c "!! flattop's runner is serving although flattop is switched off" <<<"$out")"
MODE=""; OFFREC=none; DOCTOR=FAIL; out=$( cmd_status 2>&1 ); rc=$?
t "solo status: a failing doctor is a !!" "1 1" "$rc $(grep -c '!! doctor fails on flattop' <<<"$out")"
DOCTOR=ok
out=$( MODE=solo; H() { [[ "$1 $2" == "flattop facts" ]] && printf 'host=flattop\nrunner=stopped\nmode=solo\ndoctor=ok\ntimer=active\n'; }; cmd_status 2>&1 ); rc=$?
t "solo status: facts without the off record are never 'consistent'" "1 1 0" "$rc $(grep -c "!! flattop's facts are incomplete" <<<"$out") $(grep -c consistent <<<"$out")"
out=$( MODE=solo; H() { [[ "$1 $2" == "flattop facts" ]] && printf 'host=flattop\nrunner=stopped\noffrec=none\ncache=serp 23 1\ndoctor=ok\ntimer=active\n'; }; cmd_status 2>&1 ); rc=$?
t "solo status: two-host facts (the marker went away meanwhile) are never 'consistent'" "1 0" "$rc $(grep -c consistent <<<"$out")"
out=$( MODE=""; FLAT_TASKS_OK=0; H() { case "$1 $2" in "flattop mode") echo solo;; "flattop runner-state") echo draining;; *) return 1;; esac; }; cmd_off_now 2>&1 ); rc=$?
t "solo off --now: flattop's task list unreadable: refuses, cancels nothing" "1  1" "$rc $(posts) $(grep -c "flattop's task list could not be read" <<<"$out")"
MODE=""; TIMER=inactive; out=$( cmd_status 2>&1 ); rc=$?
t "solo status: a stopped reconciler timer is a !!" "1 1" "$rc $(grep -c "!! flattop's reconciler timer is not active" <<<"$out")"
TIMER=active; MODE=""; : > "$HLOG"; out=$( cmd_doctor 2>&1 ); rc=$?
t "solo doctor: flattop only" "0 1 0" "$rc $(grep -c '^== flattop' <<<"$out") $(grep -c '^== serp' <<<"$out")"
# flattop does not answer `mode` (unreachable, or an older helper): the two-host rules, as before
H() { echo "$*" >> "$HLOG"; return 1; }
MODE=""; : > "$HLOG"; out=$( cmd_status 2>&1 ); rc=$?
t "no answer to 'mode': the two-host status, which asks serp and reports both unreachable" "1 1 1" "$rc $(grep -c '!! SERP UNREACHABLE' <<<"$out") $(grep -c '!! FLATTOP UNREACHABLE' <<<"$out")"
MODE=""; : > "$HLOG"; out=$( cmd_off 2>&1 ); rc=$?
t "no answer to 'mode': off goes the two-host way (it asks serp to record the state)" "1" "$(hcalls 'serp state-set serp')"
MODE=""; SERP_RS=serving; FLAT_RS=draining; FLAT_TASKS_OK=1
H() { # the two hosts again, as at the top of this file
  case "$1 $2" in
    "flattop tasks") (( FLAT_TASKS_OK )) && echo "13 eric/a 100";;
    "serp tasks") echo "31 eric/a 100";;
    "flattop runner-state") echo "$FLAT_RS";;
    "serp runner-state") echo "$SERP_RS";;
    *) return 1;;
  esac
}

# --- rerun
world pull_request '#12'
t "rerun: a bad repository name is refused" "1 1" "$( (cmd_rerun 'eric/a;x' 5) >/dev/null 2>&1; echo $?) $( (cmd_rerun 'eric/a;x' 5) 2>&1 | grep -c '^ci-queue: usage: ci-queue rerun')"
t "rerun: a run that is running is refused" "1 1 " "$( (cmd_rerun eric/a 50) >/dev/null 2>&1; echo $?) $( (cmd_rerun eric/a 50) 2>&1 | grep -c "reads 'running'; only a failed or cancelled run is re-run") $(posts)"
fx "/repos/eric/a/actions/runs/50" '{"id":50,"status":"failure"}'; fx "/repos/eric/a/actions/runs/50/jobs" '[{"id":60,"name":"a","status":"failure","task_id":13},{"id":61,"name":"b","status":"success","task_id":31}]'
out=$( cmd_rerun eric/a 50 2>&1 ); rc=$?
t "rerun: a failed run: its failed job is re-run" "0 /repos/eric/a/actions/jobs/60/rerun" "$rc $(posts)"

# --- checks and merge
SHA=1111111111111111111111111111111111111111
pr() { fx "/repos/eric/a/pulls/7" "{\"state\":\"$1\",\"merged\":$2,\"draft\":$3,\"mergeable\":true,\"head\":{\"sha\":\"$SHA\"},\"base\":{\"ref\":\"master\"}}"; }
chk() { fx "/repos/eric/a/commits/$SHA/status?limit=50" "$1"; }
GREEN='{"state":"success","total_count":2,"statuses":[{"status":"success","context":"ci / check (pull_request)"},{"status":"success","context":"ci / lint (pull_request)"}]}'
prot() { fx "/repos/eric/a/branches/master" "$1"; }
PROT='{"protected":true,"enable_status_check":true,"status_check_contexts":["ci / check (pull_request)"]}'
mworld() { rm -rf "$FX"; mkdir -p "$FX"; : > "$POSTS"; pr open false false; chk "$GREEN"; prot "$PROT"; SENDCODE=200; SENDBODY='{}'; ONMERGE=""; }
mworld; out=$( cmd_checks eric/a 7 2>&1 ); rc=$?
t "checks: green is exit 0 and lists each check" "0 2" "$rc $(grep -c '^  success  ci / ' <<<"$out")"
mworld; out=$( cmd_merge eric/a 7 2>&1 ); rc=$?
t "merge: green: one merge call, pinned to the commit that was checked" "0 POST /repos/eric/a/pulls/7/merge {\"Do\":\"merge\",\"head_commit_id\":\"$SHA\"}" "$rc $(posts)"
t "merge: …and says what it merged" "1" "$(grep -c "^merged: eric/a pull request 7 at 1111111111 into master (merge)" <<<"$out")"
mworld; ( cmd_merge eric/a 7 squash >/dev/null 2>&1 ); t "merge: the style is passed on" "1" "$(grep -c '"Do":"squash"' "$POSTS")"
mworld; chk '{"state":"failure","total_count":2,"statuses":[{"status":"success","context":"a"},{"status":"failure","context":"b"}]}'
out=$( cmd_merge eric/a 7 2>&1 ); rc=$?
t "merge: a failed check: nothing is sent, rc 1" "1 " "$rc $(posts)"
t "merge: …and it says so" "1" "$(grep -c "merge: a check of 1111111111 failed. Nothing was merged." <<<"$out")"
t "checks: a failed check is exit 1" "1" "$( (cmd_checks eric/a 7) >/dev/null 2>&1; echo $?)"
mworld; chk '{"state":"pending","total_count":1,"statuses":[{"status":"pending","context":"a"}]}'
t "merge: a pending check: nothing is sent" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
t "checks: pending is exit 2" "2" "$( (cmd_checks eric/a 7) >/dev/null 2>&1; echo $?)"
mworld; chk '{"state":"","total_count":0,"statuses":null}'
t "merge: no check at all is not green" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
t "checks: no check at all is exit 2" "2" "$( (cmd_checks eric/a 7) >/dev/null 2>&1; echo $?)"
mworld; chk '{"state":"success","total_count":0,"statuses":[]}'
t "merge: a combined 'success' with no check behind it is not green" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; chk '{"state":"success","total_count":2,"statuses":[{"status":"success","context":"a"},{"status":"failure","context":"b"}]}'
t "merge: a combined 'success' with a failed check inside is not green" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; rm -f "$FX/$(key "/repos/eric/a/commits/$SHA/status?limit=50")"
t "merge: checks unreadable: nothing is sent" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
t "checks: unreadable is exit 3" "3" "$( (cmd_checks eric/a 7) >/dev/null 2>&1; echo $?)"
mworld; pr closed false false; t "merge: a closed pull request" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; pr open true false;   t "merge: an already merged pull request" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; pr open false true;   t "merge: a draft" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; rm -f "$FX/$(key /repos/eric/a/pulls/7)"; t "merge: an unreadable pull request" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; t "merge: a bad style is refused before anything is read" "1 " "$( (cmd_merge eric/a 7 force) >/dev/null 2>&1; echo $?) $(posts)"
mworld; t "merge: a bad repository name is refused" "1 " "$( (cmd_merge 'eric/a b' 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; SENDCODE=405; SENDBODY='{"message":"not allowed to merge [reason: Not all required status checks successful]"}'
out=$( cmd_merge eric/a 7 2>&1 ); rc=$?
t "merge: Forgejo's refusal: rc 1 and its reason shown" "1 1" "$rc $(grep -c 'Forgejo refused (HTTP 405): not allowed to merge' <<<"$out")"
mworld; SENDCODE=409; SENDBODY='{"message":"head out of date"}'
t "merge: the head moved after the check (409): rc 1" "1" "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?)"
mworld; SENDCODE=000; SENDBODY=''
out=$( cmd_merge eric/a 7 2>&1 ); rc=$?
t "merge: no answer and the pull request still open: 'NOT known', never 'Nothing was merged'" "1 1 0" "$rc $(grep -c 'answered HTTP 000 and pull request 7 still reads not merged after 30 s: whether it was merged is NOT known' <<<"$out") $(grep -c 'Nothing was merged' <<<"$out")"
mworld; SENDCODE=504; SENDBODY=''
out=$( cmd_merge eric/a 7 2>&1 ); rc=$?
t "merge: a 504 from the proxy and the pull request still open: 'NOT known' too" "1 1 0" "$rc $(grep -c 'answered HTTP 504 .* NOT known' <<<"$out") $(grep -c 'Nothing was merged' <<<"$out")"
mworld; : > "$W/n"; api_send() { echo "$1 $2 $3" >> "$POSTS"; printf '\n504\n'; }
api_get() { local f; f=$FX/$(key "$1"); if [[ $1 == */pulls/7 ]]; then echo x >> "$W/n"; (( $(grep -c . "$W/n") >= 4 )) && pr closed true false; fi; [[ -r $f ]] && cat "$f"; }
out=$( cmd_merge eric/a 7 2>&1 ); rc=$?
t "merge: a 504, and the pull request reads merged a few seconds later: reported as merged" "0 1" "$rc $(grep -c '^merged: ' <<<"$out")"
api_get() { local f; f=$FX/$(key "$1"); [[ -r $f ]] && cat "$f"; }
api_send() { echo "$1 $2 $3" >> "$POSTS"; [[ $SENDCODE == 200 && -n ${ONMERGE:-} ]] && eval "$ONMERGE"; printf '%s\n%s\n' "$SENDBODY" "$SENDCODE"; }
mworld; SENDCODE=405; SENDBODY='{"message":"no"}'; : > "$W/n"
api_get() { local f; f=$FX/$(key "$1"); [[ $1 == */pulls/7 ]] && echo x >> "$W/n"; [[ -r $f ]] && cat "$f"; }
( cmd_merge eric/a 7 >/dev/null 2>&1 ); t "merge: a 4xx refusal is read once more, not ten times" "2" "$(grep -c . "$W/n")"
api_get() { local f; f=$FX/$(key "$1"); [[ -r $f ]] && cat "$f"; }
mworld; SENDCODE=000; SENDBODY=''; api_send() { echo "$1 $2 $3" >> "$POSTS"; pr closed true false; printf '\n000\n'; }
out=$( cmd_merge eric/a 7 2>&1 ); rc=$?
t "merge: no answer but the pull request reads merged: reported as merged" "0 1" "$rc $(grep -c '^merged: ' <<<"$out")"

mworld; chk '{"state":"warning","total_count":1,"statuses":[{"status":"warning","context":"a"}]}'
t "checks: a state that is neither success nor pending is exit 1, not 'still running'" "1" "$( (cmd_checks eric/a 7) >/dev/null 2>&1; echo $?)"
mworld; chk '{"state":"failure","total_count":1,"statuses":[{"status":"success","context":"a"}]}'
t "merge: a combined 'failure' over checks that read success is not green" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; fx "/repos/eric/a/pulls/7" '{"state":"open","merged":false,"draft":false,"mergeable":true,"head":{"sha":null},"base":{"ref":"master"}}'
t "merge: a pull request whose head cannot be read: nothing is sent, rc 1" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; api_send() { echo "$1 $2 $3" >> "$POSTS"; fx "/repos/eric/a/pulls/7" '{"state":"closed","merged":true,"draft":false,"mergeable":true,"head":{"sha":"2222222222222222222222222222222222222222"},"base":{"ref":"master"}}'; printf '\n000\n'; }
out=$( cmd_merge eric/a 7 2>&1 ); rc=$?
t "merge: no answer, and the pull request reads merged at ANOTHER head: not reported as merged" "1 0" "$rc $(grep -c '^merged: ' <<<"$out")"
mworld; api_send() { echo "$1 $2 $3" >> "$POSTS"; fx "/repos/eric/a/pulls/7" 'not json'; printf '\n000\n'; }
out=$( cmd_merge eric/a 7 2>&1 ); rc=$?
t "merge: no answer, and the pull request cannot be read again: 'NOT known', never 'Nothing was merged'" "1 1 0" "$rc $(grep -c 'whether it was merged is NOT known' <<<"$out") $(grep -c 'Nothing was merged' <<<"$out")"
mworld; chk '{"state":"success","total_count":2,"statuses":[{"status":"success","context":"ci / check (pull_request)"},{"status":"skipped","context":"ci / deploy (pull_request)"}]}'
t "checks: a skipped job beside a green one is green" "0" "$( (cmd_checks eric/a 7) >/dev/null 2>&1; echo $?)"
mworld; chk '{"state":"success","total_count":1,"statuses":[{"status":"skipped","context":"a"}]}'
t "checks: only skipped checks are not green" "1" "$( (cmd_checks eric/a 7) >/dev/null 2>&1; echo $?)"
mworld; chk "$(jq -cn '{state:"success", total_count:50, statuses:[range(0;50) | {status:"success", context:"c\(.)"}]}')"
t "checks: 50 checks or more may be cut off: exit 3, and merge sends nothing" "3 1 " "$( (cmd_checks eric/a 7) >/dev/null 2>&1; echo $?) $( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; chk "$(jq -cn '{state:"success", total_count:49, statuses:[range(0;49) | {status:"success", context:"c\(.)"}]}')"
t "checks: 49 checks are all read: green" "0" "$( (cmd_checks eric/a 7) >/dev/null 2>&1; echo $?)"
# --- the base branch must require a check, and each required check must have succeeded
api_send() { echo "$1 $2 $3" >> "$POSTS"; [[ $SENDCODE == 200 && -n ${ONMERGE:-} ]] && eval "$ONMERGE"; printf '%s\n%s\n' "$SENDBODY" "$SENDCODE"; }   # the plain stand-in again
mworld; prot '{"protected":false,"enable_status_check":false,"status_check_contexts":null}'
out=$( cmd_merge eric/a 7 2>&1 ); rc=$?
t "merge: a base branch with no protection: nothing is sent, rc 1" "1 " "$rc $(posts)"
t "merge: …and it says why and whom to tell" "1" "$(grep -c "master has no required checks.*Nothing was merged. Tell Dave" <<<"$out")"
mworld; prot '{"protected":true,"enable_status_check":false,"status_check_contexts":["ci / check (pull_request)"]}'
t "merge: a protection with its status check switched off is no gate" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; prot '{"protected":true,"enable_status_check":true,"status_check_contexts":[]}'
out=$( cmd_merge eric/a 7 2>&1 ); rc=$?
t "merge: a protection that names no check is refused as having none" "1  1" "$rc $(posts) $(grep -c "master has no required checks" <<<"$out")"
mworld; prot '{"protected":false,"enable_status_check":true,"status_check_contexts":["ci / check (pull_request)"]}'
t "merge: a branch that does not read protected is no gate, whatever else it reads" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; prot '{"protected":true,"enable_status_check":true,"status_check_contexts":["ci / lint (pull_request)","build [x]"]}'; chk '{"state":"success","total_count":2,"statuses":[{"status":"success","context":"ci / lint (pull_request)"},{"status":"success","context":"build [x]"}]}'
t "merge: a required check whose name has pattern characters matches itself as written" "0" "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?)"
mworld; prot '{"protected":true,"enable_status_check":true,"status_check_contexts":["ci / check (pull_request)","build / image (pull_request)"]}'
out=$( cmd_merge eric/a 7 2>&1 ); rc=$?
t "merge: a required check that never ran: nothing is sent, and it is named" "1  1" "$rc $(posts) $(grep -c "the required check 'build / image (pull_request)' of master has no successful run on 1111111111. Nothing was merged." <<<"$out")"
mworld; chk '{"state":"success","total_count":2,"statuses":[{"status":"skipped","context":"ci / check (pull_request)"},{"status":"success","context":"ci / lint (pull_request)"}]}'
t "merge: a required check that was only skipped does not count" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; prot '{"protected":true,"enable_status_check":true,"status_check_contexts":["ci / * (pull_request)"]}'
t "merge: a required check written as a pattern is matched" "0" "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?)"
mworld; prot '{"protected":true,"enable_status_check":true,"status_check_contexts":["deploy / *"]}'
t "merge: …and a pattern nothing matches refuses" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; prot '{"protected":true,"enable_status_check":true,"status_check_contexts":["!(nothing)"]}'
t "merge: a required name holding one of bash's own pattern operators is compared as written only" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; prot '{"protected":true,"enable_status_check":true,"status_check_contexts":["ci / @(check|nothing) (pull_request)"]}'
t "merge: …also when the operator sits inside the name" "1 " "$( (cmd_merge eric/a 7) >/dev/null 2>&1; echo $?) $(posts)"
mworld; rm -f "$FX/$(key /repos/eric/a/branches/master)"
out=$( cmd_merge eric/a 7 2>&1 ); rc=$?
t "merge: a protection that cannot be read: nothing is sent" "1  1" "$rc $(posts) $(grep -c "the protection of master could not be read. Nothing was merged." <<<"$out")"
mworld; out=$( cmd_checks eric/a 7 2>&1 )
t "checks: names what the base branch requires" "1" "$(grep -c "^  required on master: ci / check (pull_request)$" <<<"$out")"
mworld; prot '{"protected":true,"enable_status_check":true,"status_check_contexts":["a, b","c"]}'; out=$( cmd_checks eric/a 7 2>&1 )
t "checks: …joined with commas, a comma inside a name left alone" "1" "$(grep -c "^  required on master: a, b, c$" <<<"$out")"
mworld; prot '{"protected":false,"enable_status_check":false,"status_check_contexts":null}'; out=$( cmd_checks eric/a 7 2>&1 ); rc=$?
t "checks: says when the base branch requires nothing (its exit code is about the checks only)" "0 1" "$rc $(grep -c "^  required on master: NOTHING (ci-queue merge will refuse)$" <<<"$out")"
t "checks: bad arguments are exit 3 (not 1, which means a failed check)" "3" "$( (cmd_checks eric/a) >/dev/null 2>&1; echo $?)"
mworld; chk '{"state":"","total_count":0,"statuses":null}'
t "checks: with no check: the header and the required line, no empty line" "2 0" "$( (cmd_checks eric/a 7) 2>/dev/null | grep -c '') $( (cmd_checks eric/a 7) 2>/dev/null | grep -c '^$')"

echo "passed $pass, failed $fail"; (( fail == 0 ))
