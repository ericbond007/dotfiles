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
POSTS=$W/posts; POSTCODE=204; AFTER=cancelled; AFTERJOBS=""
# a cancel changes what Forgejo then answers for the run (and, if set, for its job list)
api_post() {
  echo "$1" >> "$POSTS"
  if [[ $1 == */cancel && $POSTCODE == 204 ]]; then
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
t "now: …and names the code" "1" "$(grep -c 'FAILED (HTTP 403)' <<<"$out")"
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
t "on serp the token is never read" "1" "$( (me=serp; forge_init() { echo READ >> "$W/tokread"; }; off_step5; cat "$W/tokread" 2>/dev/null) | grep -c 'not read on serp')"
t "…really never" "no" "$([[ -e $W/tokread ]] && echo yes || echo no)"

# --- the job section of status
world pull_request '#12'
t "status: the job is listed" "1" "$(jobs_section | grep -c 'RUNNING on flattop')"
rm -f "$FX/$(key "/repos/eric/a/actions/runs?status=running&limit=50")" "$FX/$(key "/repos/eric/a/actions/runs?status=waiting&limit=50")"
t "status: no run list readable is 'not available', never 'none running'" "1 0" "$(jobs_section | grep -c 'not available: no run list could be read') $(jobs_section | grep -c 'none running')"

# --- rerun
world pull_request '#12'
t "rerun: a bad repository name is refused" "1 1" "$( (cmd_rerun 'eric/a;x' 5) >/dev/null 2>&1; echo $?) $( (cmd_rerun 'eric/a;x' 5) 2>&1 | grep -c '^ci-queue: usage: ci-queue rerun')"
t "rerun: a run that is running is refused" "1 1 " "$( (cmd_rerun eric/a 50) >/dev/null 2>&1; echo $?) $( (cmd_rerun eric/a 50) 2>&1 | grep -c "reads 'running'; only a failed or cancelled run is re-run") $(posts)"
fx "/repos/eric/a/actions/runs/50" '{"id":50,"status":"failure"}'; fx "/repos/eric/a/actions/runs/50/jobs" '[{"id":60,"name":"a","status":"failure","task_id":13},{"id":61,"name":"b","status":"success","task_id":31}]'
out=$( cmd_rerun eric/a 50 2>&1 ); rc=$?
t "rerun: a failed run: its failed job is re-run" "0 /repos/eric/a/actions/jobs/60/rerun" "$rc $(posts)"

echo "passed $pass, failed $fail"; (( fail == 0 ))
