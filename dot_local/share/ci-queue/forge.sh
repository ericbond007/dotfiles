#!/usr/bin/env bash
# ci-queue's view of Forgejo (design section 6): which jobs run or wait, on which host, and
# how long a job usually takes on that host. Sourced by ci-queue and by the tests; sourcing
# it has no side effects. Everything here runs as the calling user with the SESSIONS'
# account's token (D16), read from 1Password once per ci-queue call and never written to a
# command line, a file or a log.
FORGE_URL=${FORGE_URL:-https://git.ericbond.net/api/v1}
FORGE_REF=${FORGE_REF:-op://vault.ericbond.net/Forgejo sessions hal/token}
FORGE_CACHE=${FORGE_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/ci-queue}
FORGE_TOK=""
T_FLATTOP=${T_FLATTOP:-}; T_SERP=${T_SERP:-}     # task ids each host's runner has taken, one per line
SEP=$'\x1f'                                      # field separator: never collapses empty fields

forge_init() {
  [[ -n $FORGE_TOK ]] && return 0
  FORGE_TOK=$(timeout 30 op read "$FORGE_REF" </dev/null 2>/dev/null | tr -d '\n')
  [[ $FORGE_TOK =~ ^[0-9a-f]{40}$ ]] || { FORGE_TOK=""; return 1; }
}
_curl() { printf 'header = "Authorization: token %s"\n' "$FORGE_TOK" | curl -sS -m 30 -H 'Accept: application/json' -K - "$@" 2>/dev/null; }
# api_get PATH: the body on stdout; fails unless the answer is 2xx. Replaced in the tests.
api_get() {
  (( SECONDS < ${FORGE_DEADLINE:-1000000000} )) || return 1     # the caller's time budget is used up
  local out code; out=$(_curl -w '\n%{http_code}' "$FORGE_URL$1") || return 1
  code=${out##*$'\n'}; [[ $code == 2* ]] || return 1
  printf '%s\n' "${out%$'\n'*}"
}
# api_post PATH: prints the HTTP code (000 if the call itself failed). Replaced in the tests.
api_post() { local c; c=$(_curl -o /dev/null -w '%{http_code}' -X POST "$FORGE_URL$1"); echo "${c:-000}"; }

# api_send METHOD PATH JSON: prints the body, then the HTTP code on a last line of its own
# (000 if the call itself failed). Replaced in the tests.
api_send() {
  local out
  out=$(printf 'header = "Authorization: token %s"\n' "$FORGE_TOK" | curl -sS -m 30 -H 'Accept: application/json' -H 'Content-Type: application/json' -K - -X "$1" --data "$3" -w '\n%{http_code}' "$FORGE_URL$2" 2>/dev/null) || out=$'\n000'
  printf '%s\n' "$out"
}

# ---- small pure helpers ---------------------------------------------------------------------
iso_epoch() { [[ -n ${1:-} ]] && date -d "$1" +%s 2>/dev/null; }
fmt_dur() { local s=$1; (( s < 0 )) && s=0; printf '%d:%02d\n' $((s / 60)) $((s % 60)); }
median() { sort -n | awk '{a[NR]=$1} END{ if (!NR) exit 1; if (NR % 2) print a[(NR+1)/2]; else print int((a[NR/2] + a[NR/2+1]) / 2) }'; }
host_of() { # task id -> flattop | serp | unknown
  [[ ${1:-0} =~ ^[1-9][0-9]*$ ]] || { echo unknown; return; }
  local f=0 s=0; grep -qx "$1" <<<"$T_FLATTOP" && f=1; grep -qx "$1" <<<"$T_SERP" && s=1
  if (( f && !s )); then echo flattop; elif (( s && !f )); then echo serp; else echo unknown; fi     # in both lists: unknown
}
est_text() { # "left SECONDS N" | "varies N" | "spread N SECONDS" | "unknown N", host
  local k s n; read -r k s n <<<"$1"
  if [[ $k == left ]]; then echo "left about $(fmt_dur "$s") (median of $n on $2)"
  elif [[ $k == spread ]]; then echo "time left unknown (the median of the $s earlier successful runs on $2 that took longer than this one has so far says under 2 minutes are left, but the longest of them took $(fmt_dur "$n") longer than this one has so far)"
  elif [[ $k == varies ]]; then echo "time left unknown (the $s earlier successful runs on $2 that took longer than this one has so far differ too much: the longest took more than 3 times the shortest; ask again when it has run longer)"
  else echo "time left unknown (${s:-0} earlier successful runs on $2 that took longer than this one has so far; 3 needed)"; fi
}

# ---- reads (every string from the API has its control characters replaced by "?") ----------------------------------------------------------------------------------
forge_repos() { api_get "/user/repos?limit=50" | jq -r '.[] | select(.has_actions) | .full_name'; }
runs_in() { # repo status -> id, workflow_id, created, trigger_event, prettyref, default branch
  api_get "/repos/$1/actions/runs?status=$2&limit=50" |
    jq -r '(.workflow_runs // [])[] | [.id, .workflow_id, .created, .trigger_event, .prettyref, .repository.default_branch] | map(. // "" | tostring | gsub("[\u0000-\u001f\u007f-\u009f]"; "?")) | join("\u001f")'
}
jobs_of() { # repo run -> job id, task id, status, how many jobs it needs, name
  api_get "/repos/$1/actions/runs/$2/jobs" | jq -r '.[] | [.id, .task_id, .status, (.needs // [] | length), .name] | map(. // "" | tostring | gsub("[\u0000-\u001f\u007f-\u009f]"; "?")) | join("\u001f")'
}
run_status() { api_get "/repos/$1/actions/runs/$2" | jq -r '.status'; }
run_facts() { # repo run -> trigger_event, prettyref, default branch, from the run itself (never from a list)
  api_get "/repos/$1/actions/runs/$2" | jq -r '[.trigger_event, .prettyref, .repository.default_branch] | map(. // "" | tostring | gsub("[\u0000-\u001f\u007f-\u009f]"; "?")) | join("\u001f")'
}
pr_facts() { # repo number -> state, merged, draft, head commit, base branch, mergeable
  api_get "/repos/$1/pulls/$2" | jq -r '[.state, .merged, .draft, .head.sha, .base.ref, .mergeable] | map((if . == null then "" else tostring end) | gsub("[\u0000-\u001f\u007f-\u009f]"; "?")) | join("\u001f")'
}
# commit_checks REPO SHA: first line the combined state and the number of checks, then one
# line per check: its state and its name. One page of at most 50 checks is read: the caller
# treats 50 lines as "may be cut off".
commit_checks() {
  api_get "/repos/$1/commits/$2/status?limit=50" | jq -r '([.state, .total_count] | map((if . == null then "" else tostring end) | gsub("[\u0000-\u001f\u007f-\u009f]"; "?")) | join("\u001f")), ((.statuses // [])[] | [.status, .context] | map((if . == null then "" else tostring end) | gsub("[\u0000-\u001f\u007f-\u009f]"; "?")) | join("\u001f"))'
}
# branch_rules REPO BRANCH: first line whether the branch is protected and whether its
# status check is switched on; then one line per required check (a name or a pattern).
branch_rules() {
  local b; b=$(jq -rn --arg b "$2" '$b | @uri | gsub("%2F"; "/")')
  api_get "/repos/$1/branches/$b" | jq -r '([.protected, .enable_status_check] | map((if . == null then "" else tostring end) | gsub("[\u0000-\u001f\u007f-\u009f]"; "?")) | join("\u001f")), ((.status_check_contexts // [])[] | [.] | map((if . == null then "" else tostring end) | gsub("[\u0000-\u001f\u007f-\u009f]"; "?")) | join("\u001f"))'
}
job_started() { # repo job -> epoch of its first step's start
  local j; j=$(api_get "/repos/$1/actions/jobs/$2") || return 1
  iso_epoch "$(jq -r '[.steps[]?.started | select(.)] | first // empty' <<<"$j")"
}
# forge_jobs REPO…: one row per running, waiting or blocked job, fields joined by $SEP:
# repo run job task status name workflow host created trigger ref default-branch
# Fails (after printing what it could read) if any list could not be read.
forge_jobs() {
  local repo st run wf created trig ref def jid tid jst nd jn runs jobs rc=0
  for repo in "$@"; do
    for st in running waiting; do
      runs=$(runs_in "$repo" "$st") || { rc=1; continue; }
      while IFS="$SEP" read -r run wf created trig ref def; do
        [[ -n $run ]] || continue
        jobs=$(jobs_of "$repo" "$run") || { rc=1; continue; }
        while IFS="$SEP" read -r jid tid jst nd jn; do
          [[ $jst == running || $jst == waiting || $jst == blocked ]] || continue
          printf '%s\n' "$repo$SEP$run$SEP$jid$SEP$tid$SEP$jst$SEP$jn$SEP$wf$SEP$(host_of "$tid")$SEP$created$SEP$trig$SEP$ref$SEP$def"
        done <<<"$jobs"
      done <<<"$runs"
    done
  done
  return $rc
}

# ---- how long a job takes on a host (Dave, 2026-12-09: per job AND per host) -----------------
# job_seconds REPO JOB TASK: seconds from the first step's start to the last step's stop of
# a job that ended in success as that task. Cached: a finished task never changes.
job_seconds() {
  local c=$FORGE_CACHE/${1//\//_}/job-$2-$3.sec j s e
  [[ -s $c ]] && { cat "$c"; return 0; }
  j=$(api_get "/repos/$1/actions/jobs/$2") || return 1
  [[ $(jq -r '"\(.status) \(.task_id)"' <<<"$j") == "success $3" ]] || return 1
  s=$(iso_epoch "$(jq -r '[.steps[]?.started | select(.)] | first // empty' <<<"$j")") || return 1
  e=$(iso_epoch "$(jq -r '[.steps[]?.stopped | select(.)] | last // empty' <<<"$j")") || return 1
  (( e >= s )) || return 1
  mkdir -p "${c%/*}" && echo $((e - s)) > "$c"; echo $((e - s))
}
# job_history REPO WORKFLOW JOBNAME HOST [MIN]: up to 10 durations, newest first, of that job's
# successful runs whose task THAT host's runner took; with MIN, only durations longer than
# MIN seconds (and the 10 are counted among those). Looks at no more than the 30 newest
# successful runs of the workflow (a run counts only if the WHOLE run succeeded; the list is
# taken as newest first: INFERRED). A successful run's job list is cached.
job_history() {
  local repo=$1 wf=$2 name=$3 host=$4 min=${5:--1} n=0 scanned=0 run c jid tid st nd jn d
  while read -r run; do
    (( n >= 10 || scanned >= 30 )) && break; scanned=$((scanned + 1))
    c=$FORGE_CACHE/${repo//\//_}/run-$run.jobs
    if [[ ! -s $c ]]; then
      mkdir -p "${c%/*}"
      if jobs_of "$repo" "$run" > "$c.tmp" && [[ -s $c.tmp ]]; then mv -f "$c.tmp" "$c"; else rm -f "$c.tmp"; continue; fi
    fi
    while IFS="$SEP" read -r jid tid st nd jn; do
      [[ $jn == "$name" && $st == success && $(host_of "$tid") == "$host" ]] || continue
      (( n >= 10 )) && break
      if d=$(job_seconds "$repo" "$jid" "$tid") && [[ $d =~ ^[0-9]+$ ]] && (( 10#$d > min )); then echo "$((10#$d))"; n=$((n + 1)); fi
    done < "$c"
  done < <(api_get "/repos/$repo/actions/runs?status=success&workflow_id=$(jq -rn --arg w "$wf" '$w | @uri')&limit=50" | jq -r --arg wf "$wf" '(.workflow_runs // [])[] | select(.workflow_id == $wf) | .id')
}
# estimate REPO WORKFLOW JOBNAME HOST ELAPSED -> "left SECONDS N" | "varies N" | "spread N SECONDS" | "unknown N"
# Only earlier runs that took LONGER than this one has so far are samples (N counts those):
# a job that is ELAPSED seconds in is not one of the runs that ended sooner. That keeps a
# gate's 2-second "nothing to test" successes out of a full run's estimate (fireLake,
# 2026-12-10), and a job that has outrun all its earlier runs reads unknown, not 0:00.
# Fewer than 3 samples: unknown, never a number (design section 6). Samples whose longest
# is more than 3 times their shortest: "varies", also never a number: while a run is younger
# than the short runs, they are still samples, and a median among them would be far too
# small (a too-small number makes a session tell Dave to wait; unknown makes it ask).
# "varies" does not cover two kinds of run less than 3 times apart (cache hit and miss), so
# also: a median that leaves under 2 minutes while the longest sample would leave 4 minutes
# or more is "spread" (SECONDS = longest less elapsed), again never a number.
estimate() {
  local h n m lo hi; h=$(job_history "$1" "$2" "$3" "$4" "$5"); n=$(grep -c . <<<"$h")
  (( n < 3 )) && { echo "unknown $n"; return; }
  lo=$(sort -n <<<"$h" | head -1); hi=$(sort -n <<<"$h" | tail -1)
  (( hi > 3 * lo )) && { echo "varies $n"; return; }
  m=$(median <<<"$h")
  if (( m - $5 < 120 && hi - $5 >= 240 )); then echo "spread $n $(( hi - $5 ))"; else echo "left $(( m - $5 )) $n"; fi
}

# ---- writes ---------------------------------------------------------------------------------
# rerun_jobs REPO RUN STATUSES: re-run every job of the run whose status matches the regex
# (e.g. 'cancelled' or 'failure|cancelled'), one at a time, re-reading the job list after
# each, because re-running a job also re-runs the jobs that need it. Never the same job
# twice; a job that needs no other job goes before one that does (jobs that need each other
# over two or more levels are taken in list order: a known limit); 200 jobs at most.
rerun_jobs() {
  local repo=$1 run=$2 want=$3 posted=" " jid tid st nd jn code hit hn later ln n=0 i listed
  for i in $(seq 1 200); do
    hit=""; later=""
    listed=$(jobs_of "$repo" "$run") || { echo "the job list of run $run could not be read$( (( n > 0 )) && echo " again: other jobs may still need 'ci-queue rerun $repo $run'")"; return 1; }
    while IFS="$SEP" read -r jid tid st nd jn; do
      [[ $st =~ ^($want)$ && $posted != *" $jid "* ]] || continue
      if [[ $nd == 0 ]]; then hit=$jid; hn=$jn; break; fi
      [[ -z $later ]] && { later=$jid; ln=$jn; }
    done <<<"$listed"
    [[ -z $hit && -n $later ]] && { hit=$later; hn=$ln; }
    [[ -z $hit ]] && break
    code=$(api_post "/repos/$repo/actions/jobs/$hit/rerun")
    [[ $code == 204 ]] || { echo "re-run of job '$hn' FAILED (HTTP $code)"; return 1; }
    echo "re-run requested: job '$hn'"; posted+="$hit "; n=$((n + 1)); hit=""
  done
  if (( n == 200 )); then
    listed=$(jobs_of "$repo" "$run") || { echo "the job list of run $run could not be read after 200 re-runs: run 'ci-queue rerun $repo $run' again"; return 1; }
    while IFS="$SEP" read -r jid tid st nd jn; do
      if [[ $st =~ ^($want)$ && $posted != *" $jid "* ]]; then echo "more jobs remain after 200 re-runs: run 'ci-queue rerun $repo $run' again"; return 1; fi
    done <<<"$listed"
  fi
  (( n > 0 )) || { echo "no job of run $run reads $want"; return 1; }
}
