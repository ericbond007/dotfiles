#!/usr/bin/env bash
# Tests for forge.sh. Run as any user: ./forge.test.sh [path-to-forge.sh]. No network, no token.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); lib=${1:-$here/../forge.sh}
pass=0; fail=0
t() { local name=$1 want=$2 got=$3; if [[ $want == "$got" ]]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $name: want '$want' got '$got'"; fi; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
export FORGE_CACHE=$W/cache; FX=$W/fx; mkdir -p "$FX"
# shellcheck source=/dev/null
. "$lib" || { echo "FAIL: cannot source $lib"; exit 1; }

# The API, replaced: fx PATH JSON stores an answer; a path with no answer fails like a 404.
key() { tr -c 'A-Za-z0-9\n' '_' <<<"$1"; }
fx() { printf '%s\n' "$2" > "$FX/$(key "$1")"; }
api_get() { local f; f=$FX/$(key "$1"); [[ -r $f ]] && cat "$f"; }
POSTS=$W/posts; POSTCODE=204
api_post() { echo "$1" >> "$POSTS"; echo "$POSTCODE"; }
S=$'\x1f'

# --- small helpers
t "fmt_dur 0" "0:00" "$(fmt_dur 0)"
t "fmt_dur 125" "2:05" "$(fmt_dur 125)"
t "fmt_dur negative" "0:00" "$(fmt_dur -5)"
t "median odd" "20" "$(printf '30\n10\n20\n' | median)"
t "median even" "25" "$(printf '40\n10\n20\n30\n' | median)"
t "median of nothing fails" "1" "$(median </dev/null >/dev/null; echo $?)"
t "iso_epoch with an offset" "1796765804" "$(iso_epoch 2026-12-08T16:36:44-05:00)"
t "iso_epoch of nothing fails" "1" "$(iso_epoch "" >/dev/null; echo $?)"
T_FLATTOP=$'11\n13\n15\n35'; T_SERP=$'12\n14\n31'
t "host_of flattop" "flattop" "$(host_of 13)"
t "host_of serp" "serp" "$(host_of 31)"
t "host_of an unknown task" "unknown" "$(host_of 99)"
t "host_of 0 (no runner yet)" "unknown" "$(host_of 0)"
t "host_of does not match a prefix" "unknown" "$(host_of 1)"
t "host_of a task both hosts claim is unknown" "unknown" "$(T_SERP+=$'\n13'; host_of 13)"
t "est_text with a number" "left about 0:40 (median of 3 on flattop)" "$(est_text "left 40 3" flattop)"
t "est_text unknown" "time left unknown (2 earlier successful runs on serp; 3 needed)" "$(est_text "unknown 2" serp)"

# --- reads (shapes as recorded 2026-12-08, evidence/phase2b2b0/api)
fx "/user/repos?limit=50" '[{"full_name":"eric/a","has_actions":true},{"full_name":"eric/noact","has_actions":false}]'
t "repos with Actions only" "eric/a" "$(forge_repos)"
fx "/repos/eric/a/actions/runs?status=running&limit=50" '{"total_count":1,"workflow_runs":[{"id":26,"workflow_id":"ci.yml","created":"2026-12-08T16:36:43-05:00","trigger_event":"","prettyref":"master","repository":{"default_branch":"master"},"status":"running"}]}'
fx "/repos/eric/a/actions/runs?status=waiting&limit=50" '{"total_count":1,"workflow_runs":[{"id":28,"workflow_id":"ci.yml","created":"2026-12-08T16:38:01-05:00","trigger_event":"push","prettyref":"master","repository":{"default_branch":"master"},"status":"waiting"}]}'
t "runs_in keeps an empty field in place" "26${S}ci.yml${S}2026-12-08T16:36:43-05:00${S}${S}master${S}master" "$(runs_in eric/a running)"
fx "/repos/eric/a/actions/runs/26/jobs" '[{"id":32,"name":"unit tests","status":"running","task_id":31},{"id":33,"name":"lint","status":"success","task_id":12}]'
fx "/repos/eric/a/actions/runs/28/jobs" '[{"id":34,"name":"unit tests","status":"waiting","task_id":0}]'
t "jobs_of keeps a name with a space (fields: job, task, status, needs, name)" "32${S}31${S}running${S}0${S}unit tests" "$(jobs_of eric/a 26 | head -1)"
rows=$(forge_jobs eric/a)
t "forge_jobs: two rows (the finished job is left out)" "2" "$(grep -c . <<<"$rows")"
t "forge_jobs: the running job, attributed to serp" "eric/a${S}26${S}32${S}31${S}running${S}unit tests${S}ci.yml${S}serp${S}2026-12-08T16:36:43-05:00${S}${S}master${S}master" "$(sed -n 1p <<<"$rows")"
t "forge_jobs: the waiting job has no host" "unknown" "$(sed -n 2p <<<"$rows" | cut -d"$S" -f8)"
t "forge_jobs: the waiting run's trigger" "push" "$(sed -n 2p <<<"$rows" | cut -d"$S" -f10)"
fx "/repos/eric/a/actions/runs/26/jobs" '[{"id":32,"name":"x\u001fwf\u001fflattop\nz\u001b[31m","status":"running","task_id":31}]'
t "jobs_of: control characters in a name add no field and no row" "1 5" "$(jobs_of eric/a 26 | grep -c .) $(jobs_of eric/a 26 | awk -F"$S" '{print NF}')"
t "jobs_of: …and no escape character reaches the terminal" "0" "$(jobs_of eric/a 26 | grep -c $'\x1b')"
fx "/repos/eric/a/actions/runs/26/jobs" '[{"id":32,"name":"unit tests","status":"running","task_id":31},{"id":33,"name":"lint","status":"success","task_id":12}]'
fx "/repos/eric/b/actions/runs?status=running&limit=50" '{"total_count":0,"workflow_runs":null}'
fx "/repos/eric/b/actions/runs?status=waiting&limit=50" '{"total_count":0,"workflow_runs":[]}'
t "forge_jobs: a repository with nothing running gives no row and succeeds" "0 0" "$(forge_jobs eric/b | grep -c .) $(forge_jobs eric/b >/dev/null 2>&1; echo $?)"
mv "$FX/$(key "/repos/eric/a/actions/runs?status=waiting&limit=50")" "$W/held"
t "forge_jobs fails when a runs list cannot be read, after printing what it could" "1 1" "$(forge_jobs eric/a | grep -c .) $(forge_jobs eric/a >/dev/null; echo $?)"
mv "$W/held" "$FX/$(key "/repos/eric/a/actions/runs?status=waiting&limit=50")"
mv "$FX/$(key /repos/eric/a/actions/runs/28/jobs)" "$W/held"
t "forge_jobs fails when a job list cannot be read" "1" "$(forge_jobs eric/a >/dev/null; echo $?)"
mv "$W/held" "$FX/$(key /repos/eric/a/actions/runs/28/jobs)"
FORGE_DEADLINE=0; t "api_get refuses once the caller's deadline has passed" "1" "$( ( unset -f api_get; . "$lib"; _curl() { printf 'ok\n200'; }; api_get /x >/dev/null; echo $? ) )"; unset FORGE_DEADLINE
t "…and answers while time is left" "ok" "$( ( unset -f api_get; . "$lib"; _curl() { printf 'ok\n200'; }; api_get /x ) )"
fx "/repos/eric/a/actions/runs/26" '{"id":26,"status":"running","trigger_event":"push","prettyref":"master","repository":{"default_branch":"master"}}'
t "run_status" "running" "$(run_status eric/a 26)"
t "run_facts: trigger, ref, default branch of one run" "push${S}master${S}master" "$(run_facts eric/a 26)"
fx "/repos/eric/a/pulls/7" '{"state":"open","merged":false,"draft":false,"mergeable":true,"head":{"sha":"1111111111111111111111111111111111111111"},"base":{"ref":"master"}}'
t "pr_facts: state, merged, draft, head, base, mergeable (false stays 'false')" "open${S}false${S}false${S}1111111111111111111111111111111111111111${S}master${S}true" "$(pr_facts eric/a 7)"
t "pr_facts of an unreadable pull request fails" "1" "$(pr_facts eric/a 99 >/dev/null 2>&1; echo $?)"
fx "/repos/eric/a/commits/1111111111111111111111111111111111111111/status?limit=50" '{"state":"success","total_count":2,"statuses":[{"status":"success","context":"ci / check (pull_request)"},{"status":"success","context":"lint\u001b[31m"}]}'
t "commit_checks: the combined line, then one line per check, names cleaned" "success${S}2|success${S}ci / check (pull_request)|success${S}lint?[31m" "$(commit_checks eric/a 1111111111111111111111111111111111111111 | paste -sd'|')"
fx "/repos/eric/a/commits/2222222222222222222222222222222222222222/status?limit=50" '{"state":"","total_count":0,"statuses":null}'
t "commit_checks with no check at all" "${S}0" "$(commit_checks eric/a 2222222222222222222222222222222222222222)"
fx "/repos/eric/a/branches/master" '{"name":"master","protected":true,"enable_status_check":true,"status_check_contexts":["ci / check (pull_request)","lint\u001b[0m"]}'
t "branch_rules: protected and status-check flags, then one required check per line, cleaned" "true${S}true|ci / check (pull_request)|lint?[0m" "$(branch_rules eric/a master | paste -sd'|')"
fx "/repos/eric/a/branches/release/1.0" '{"name":"release/1.0","protected":false,"enable_status_check":false,"status_check_contexts":null}'
t "branch_rules: a branch name with a slash keeps it in the path; no protection" "false${S}false" "$(branch_rules eric/a release/1.0 | paste -sd'|')"
fx "/repos/eric/a/branches/a%20b%3Fc" '{"protected":true,"enable_status_check":true,"status_check_contexts":["x"]}'
t "branch_rules: other characters of a branch name are encoded" "true${S}true|x" "$(branch_rules eric/a 'a b?c' | paste -sd'|')"
t "branch_rules of an unreadable branch fails" "1" "$(branch_rules eric/a nope >/dev/null 2>&1; echo $?)"
t "run_facts of an unreadable run fails" "1" "$(run_facts eric/a 999 >/dev/null 2>&1; echo $?)"
t "run_status of an unreadable run fails" "1" "$(run_status eric/a 999 >/dev/null 2>&1; echo $?)"
fx "/repos/eric/a/actions/jobs/32" '{"id":32,"status":"running","task_id":31,"steps":[{"number":0,"status":"success","started":"2026-12-08T16:36:44-05:00","stopped":"2026-12-08T16:36:44-05:00"},{"number":1,"status":"running","started":"2026-12-08T16:36:44-05:00","stopped":null}]}'
t "job_started" "1796765804" "$(job_started eric/a 32)"

# --- job_seconds
job() { # id task status start stop
  fx "/repos/eric/a/actions/jobs/$1" "{\"id\":$1,\"status\":\"$3\",\"task_id\":$2,\"steps\":[{\"started\":\"$4\",\"stopped\":\"$4\"},{\"started\":\"$4\",\"stopped\":\"$5\"},{\"started\":\"$5\",\"stopped\":\"$5\"}]}"
}
job 101 11 success 2026-12-08T10:00:00-05:00 2026-12-08T10:01:00-05:00
t "job_seconds of a 60 s job" "60" "$(job_seconds eric/a 101 11)"
rm -f "$FX/$(key /repos/eric/a/actions/jobs/101)"
t "job_seconds answers from its cache" "60" "$(job_seconds eric/a 101 11)"
job 101 11 success 2026-12-08T10:00:00-05:00 2026-12-08T10:01:00-05:00
t "job_seconds refuses another task of the same job (a re-run)" "1" "$(job_seconds eric/a 101 77 >/dev/null; echo $?)"
t "job_seconds refuses a job still running" "1" "$(job_seconds eric/a 32 31 >/dev/null; echo $?)"
job 109 19 failure 2026-12-08T10:00:00-05:00 2026-12-08T10:01:00-05:00
t "job_seconds refuses a failed job" "1" "$(job_seconds eric/a 109 19 >/dev/null; echo $?)"

# --- job_history / estimate: per job AND per host
# five successful runs of ci.yml, newest first; tasks 11, 13, 15 were flattop's, 12 and 14 serp's
fx "/repos/eric/a/actions/runs?status=success&workflow_id=ci.yml&limit=50" '{"workflow_runs":[{"id":5,"workflow_id":"ci.yml"},{"id":4,"workflow_id":"ci.yml"},{"id":9,"workflow_id":"other.yml"},{"id":3,"workflow_id":"ci.yml"},{"id":2,"workflow_id":"ci.yml"},{"id":1,"workflow_id":"ci.yml"}]}'
run() { fx "/repos/eric/a/actions/runs/$1/jobs" "[{\"id\":$2,\"name\":\"unit tests\",\"status\":\"success\",\"task_id\":$3},{\"id\":$(($2+500)),\"name\":\"lint\",\"status\":\"success\",\"task_id\":$3}]"; }
run 5 105 15; job 105 15 success 2026-12-08T10:00:00-05:00 2026-12-08T10:01:10-05:00   # flattop 70
run 4 104 14; job 104 14 success 2026-12-08T10:00:00-05:00 2026-12-08T10:05:00-05:00   # serp 300
run 3 103 13; job 103 13 success 2026-12-08T10:00:00-05:00 2026-12-08T10:01:20-05:00   # flattop 80
run 2 102 12; job 102 12 success 2026-12-08T10:00:00-05:00 2026-12-08T10:04:00-05:00   # serp 240
run 1 101 11                                                                            # flattop 60 (above)
run 9 199 15
t "history on flattop: its three runs, newest first" "70 80 60" "$(job_history eric/a ci.yml "unit tests" flattop | tr '\n' ' ' | sed 's/ $//')"
t "history on serp: its two runs" "300 240" "$(job_history eric/a ci.yml "unit tests" serp | tr '\n' ' ' | sed 's/ $//')"
t "history of a job nobody ran" "" "$(job_history eric/a ci.yml "nope" flattop)"
t "estimate on flattop: median 70, 30 s in" "left 40 3" "$(estimate eric/a ci.yml "unit tests" flattop 30)"
t "estimate never goes below zero" "left 0 3" "$(estimate eric/a ci.yml "unit tests" flattop 500)"
t "estimate with two samples is unknown" "unknown 2" "$(estimate eric/a ci.yml "unit tests" serp 30)"
t "estimate with no samples is unknown" "unknown 0" "$(estimate eric/a ci.yml "nope" serp 30)"
t "a successful run's job list is cached" "1" "$(ls "$FORGE_CACHE/eric_a/" | grep -c '^run-5.jobs$')"
rm -f "$FX/$(key "/repos/eric/a/actions/runs?status=success&workflow_id=ci.yml&limit=50")"
t "history when the API does not answer: nothing, so unknown" "unknown 0" "$(estimate eric/a ci.yml "unit tests" flattop 30)"

# --- rerun_jobs
fx "/repos/eric/a/actions/runs/40/jobs" '[{"id":41,"name":"a","status":"cancelled","task_id":1},{"id":42,"name":"b","status":"success","task_id":2},{"id":43,"name":"c","status":"cancelled","task_id":3},{"id":44,"name":"d","status":"failure","task_id":4}]'
: > "$POSTS"; out=$(rerun_jobs eric/a 40 cancelled); rc=$?
t "rerun: only the cancelled jobs, each once, even if the list never changes" "/repos/eric/a/actions/jobs/41/rerun /repos/eric/a/actions/jobs/43/rerun" "$(tr '\n' ' ' < "$POSTS" | sed 's/ $//')"
t "rerun: succeeds" "0" "$rc"
t "rerun: says what it did" "re-run requested: job 'a'" "$(head -1 <<<"$out")"
: > "$POSTS"; rerun_jobs eric/a 40 'failure|cancelled' >/dev/null
t "rerun: failed or cancelled" "3" "$(grep -c . "$POSTS")"
: > "$POSTS"; t "rerun: nothing matching fails" "1" "$(rerun_jobs eric/a 40 blocked >/dev/null; echo $?)"
t "rerun: …and posts nothing" "0" "$(grep -c . "$POSTS")"
POSTCODE=400; : > "$POSTS"; out=$(rerun_jobs eric/a 40 cancelled); rc=$?
t "rerun: a refused call stops it" "1 1" "$rc $(grep -c . "$POSTS")"
t "rerun: …and names the job and the code" "re-run of job 'a' FAILED (HTTP 400)" "$out"
POSTCODE=204; : > "$POSTS"; t "rerun: an unreadable run fails" "1" "$(rerun_jobs eric/a 999 cancelled >/dev/null; echo $?)"
# a job that needs another is re-run after the job it needs, whatever their order in the list
fx "/repos/eric/a/actions/runs/45/jobs" '[{"id":51,"name":"test","status":"cancelled","task_id":1,"needs":["build"]},{"id":52,"name":"build","status":"cancelled","task_id":2,"needs":[]}]'
: > "$POSTS"; rerun_jobs eric/a 45 cancelled >/dev/null
t "rerun: the job without needs goes first" "/repos/eric/a/actions/jobs/52/rerun /repos/eric/a/actions/jobs/51/rerun" "$(tr '\n' ' ' < "$POSTS" | sed 's/ $//')"
fx "/repos/eric/a/actions/runs/46/jobs" "$(jq -cn '[range(1;206) | {id: ., name: "j\(.)", status: "cancelled", task_id: .}]')"
: > "$POSTS"; out=$(rerun_jobs eric/a 46 cancelled); rc=$?
t "rerun: more than 200 jobs: stops at 200, fails, and says more remain" "1 200 1" "$rc $(grep -c . "$POSTS") $(grep -c 'more jobs remain' <<<"$out")"
# the job list becomes unreadable after the first re-run: that is a failure, not a success
api_post() { echo "$1" >> "$POSTS"; rm -f "$FX/$(key /repos/eric/a/actions/runs/40/jobs)"; echo 204; }
: > "$POSTS"; out=$(rerun_jobs eric/a 40 cancelled); rc=$?
t "rerun: a list that turns unreadable part-way fails" "1 1" "$rc $(grep -c . "$POSTS")"
t "rerun: …and says more may be needed" "the job list of run 40 could not be read again: other jobs may still need 'ci-queue rerun eric/a 40'" "$(tail -1 <<<"$out")"

echo "passed $pass, failed $fail"; (( fail == 0 ))
