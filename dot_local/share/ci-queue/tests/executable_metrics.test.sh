#!/usr/bin/env bash
# Tests for the metric writer. Run as any user: ./metrics.test.sh <path-to-metrics> <dir-holding-lib.sh>
# No root, no network, no token, no nft: adm_get and reach_ok are replaced.
set -uo pipefail
cmd=${1:?path to metrics}; export CIQ_LIB=${2:?directory holding lib.sh}
pass=0; fail=0
t() { local name=$1 want=$2 got=$3; if [[ $want == "$got" ]]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $name: want '$want' got '$got'"; fi; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
export CIQ_DIR=$W/ciq CIQ_TFDIR=$W/tf CIQ_HOST=serp; mkdir -p "$CIQ_DIR" "$CIQ_TFDIR"
# shellcheck source=/dev/null
CIQ_SOURCE_ONLY=1 . "$cmd" || { echo "FAIL: cannot source $cmd"; exit 1; }
eval "real_$(declare -f adm_get)"     # the real one, kept for the tests of what it logs
RJ='[]'; JJ='[]'; API=1; REACH=1
adm_get() { (( API )) || return 1; case $1 in /admin/actions/runners/jobs) echo "$JJ";; /admin/actions/runners*) echo "$RJ";; *) return 1;; esac; }
reach_ok() { (( REACH )); }
m() { grep -E "^$1 " <<<"$OUT" | awk '{print $2}'; }     # value of one exact series
BOTH='[{"name":"flattop","status":"offline","labels":["fleet:host"]},{"name":"serp","status":"idle","labels":["fleet:host"]}]'

# --- small parts
rows=$(runner_rows "$BOTH")
t "runner_rows: name, status, labels without their kind" "flattop offline fleet|serp idle fleet" "$(paste -sd'|' <<<"$rows")"
t "status_of a listed runner" "idle" "$(status_of serp "$rows")"
t "status_of a runner that is not registered" "unknown" "$(status_of wanda "$rows")"
dup=$(runner_rows '[{"name":"flattop","status":"offline","labels":[]},{"name":"flattop","status":"active","labels":[]}]')
t "status_of a name registered twice: the live one counts" "active" "$(status_of flattop "$dup")"
t "status_of a name registered twice, idle and active: active" "active" "$(status_of flattop "$(runner_rows '[{"name":"flattop","status":"idle","labels":[]},{"name":"flattop","status":"active","labels":[]}]')")"
t "status_of a name registered twice, offline and idle: idle" "idle" "$(status_of flattop "$(runner_rows '[{"name":"flattop","status":"offline","labels":[]},{"name":"flattop","status":"idle","labels":[]}]')")"
t "status_of a status it does not know" "unknown" "$(status_of serp "$(runner_rows '[{"name":"serp","status":"sleeping","labels":[]}]')")"
t "runner_rows cuts odd characters out of a name" "serpx idle fleet" "$(runner_rows '[{"name":"serp\u001b[x","status":"idle","labels":["fleet"]}]')"
J2='[{"id":7,"status":"waiting","runs_on":["fleet"]},{"id":8,"status":"waiting","runs_on":["self-hosted","jailbird"]},{"id":9,"status":"running","runs_on":["nope"]}]'
t "unrunnable: a waiting job whose labels no runner offers" "1" "$(unrunnable "$J2" "$rows")"
t "unrunnable: none when every job fits a runner" "0" "$(unrunnable '[{"id":7,"status":"waiting","runs_on":["fleet"]}]' "$rows")"
t "unrunnable: with no runner registered every waiting job is" "2" "$(unrunnable "$J2" "")"
t "unrunnable: a job with no labels and no runner registered" "1" "$(unrunnable '[{"id":1,"status":"waiting","runs_on":[]}]' "")"
t "unrunnable: a job with no labels and a runner registered can run" "0" "$(unrunnable '[{"id":1,"status":"waiting","runs_on":[]}]' "$rows")"
t "unrunnable: a job needs ALL its labels from ONE runner" "1" "$(unrunnable '[{"id":1,"status":"waiting","runs_on":["a","b"]}]' "$(runner_rows '[{"name":"x","status":"idle","labels":["a"]},{"name":"y","status":"idle","labels":["b"]}]')")"
t "oldest_waiting: first sight counts from now" "0" "$(oldest_waiting "$J2" 1000)"
t "oldest_waiting: …and is remembered" "500" "$(oldest_waiting "$J2" 1500)"
t "oldest_waiting: a job that left and a new one: the new one counts from now" "0" "$(oldest_waiting '[{"id":20,"status":"waiting","runs_on":["fleet"]}]' 2000)"
t "oldest_waiting: nothing waiting" "0" "$(oldest_waiting '[]' 3000)"
view_write "$rows" 1000; view_write "$rows" 1060
t "view: since is kept while the status stays; up-since is 0 when offline" "flattop offline 1000 0|serp idle 1000 1000|written 1060" "$(paste -sd'|' "$CIQ_DIR/forgejo-view")"
view_write "$(runner_rows '[{"name":"flattop","status":"idle","labels":[]},{"name":"serp","status":"idle","labels":[]}]')" 1120
t "view: since restarts when the status changes; up-since starts when a runner is listed" "flattop idle 1120 1120|serp idle 1000 1000|written 1120" "$(paste -sd'|' "$CIQ_DIR/forgejo-view")"
view_write "$(runner_rows '[{"name":"flattop","status":"active","labels":[]},{"name":"serp","status":"idle","labels":[]}]')" 1180
t "view: idle to active restarts since, keeps up-since" "flattop active 1180 1120|serp idle 1000 1000|written 1180" "$(paste -sd'|' "$CIQ_DIR/forgejo-view")"
view_write "$(runner_rows '[{"name":"serp","status":"idle","labels":[]}]')" 1240
t "view: a runner that is no longer listed reads unknown, up-since 0" "flattop unknown 1240 0" "$(head -1 "$CIQ_DIR/forgejo-view")"
view_write "$(runner_rows '[{"name":"serp","status":"idle","labels":[]}]')" 1500
t "view: a gap in the readings is a break (since and up-since restart)" "serp idle 1500 1500" "$(sed -n 2p "$CIQ_DIR/forgejo-view")"
printf 'serp idle 1500 1500\nwritten 99999999999\n' > "$CIQ_DIR/forgejo-view"; view_write "$(runner_rows '[{"name":"serp","status":"idle","labels":[]}]')" 1560
t "view: a last reading from the future is a break" "serp idle 1560 1560" "$(sed -n 2p "$CIQ_DIR/forgejo-view")"
printf 'flattop unknown 1 0\nserp idle 5000 5000\nwritten 1560\n' > "$CIQ_DIR/forgejo-view"; view_write "$(runner_rows '[{"name":"serp","status":"idle","labels":[]}]')" 1600
t "view: since and up-since from the future are not kept" "serp idle 1600 1600" "$(sed -n 2p "$CIQ_DIR/forgejo-view")"
# --- a failed read says why in the journal (stderr), never with the token
export CREDENTIALS_DIRECTORY=$W/cred; mkdir -p "$CREDENTIALS_DIRECTORY"; echo "0123456789abcdef0123456789abcdef01234567" > "$CREDENTIALS_DIRECTORY/forgejo-metrics-token"
curl() { cat > "$W/curl.in"; printf '{"message":"no"}\n403'; }
t "adm_get: an HTTP error is logged with its code, without the query" "ci-queue metrics: GET /admin/actions/runners: HTTP 403" "$(real_adm_get '/admin/actions/runners?limit=50' 2>&1 >/dev/null)"
t "adm_get: the token went to curl on stdin and is not in what is logged" "1 0" "$(real_adm_get /x >/dev/null 2>"$W/err"; echo "$(grep -c 0123456789abcdef "$W/curl.in") $(grep -c 0123456789abcdef "$W/err")")"
curl() { cat > /dev/null; return 28; }
t "adm_get: a curl failure is logged with its exit status" "ci-queue metrics: GET /admin/actions/runners/jobs: curl exit 28" "$(real_adm_get /admin/actions/runners/jobs 2>&1 >/dev/null)"
unset -f curl
RJ='{"message":"x"}'; t "render: an answer that is not a list is logged" "ci-queue metrics: an answer from Forgejo is not a JSON list" "$(render 1600 2>&1 >/dev/null)"; RJ='[]'
t "view: the file is world-readable (status reads it)" "644" "$(stat -c %a "$CIQ_DIR/forgejo-view")"

# --- the whole file
rm -f "$CIQ_DIR"/forgejo-view "$CIQ_DIR"/waiting-seen
echo "serp 21 5000" > "$CIQ_DIR/active-host"; hb_put serp serving; touch "$CIQ_DIR/tasks-ok"
RJ=$BOTH; JJ='[]'; OUT=$(render "$(date +%s)")
t "state: valid, serp recorded, change time" "1 0 1 5000" "$(m ci_queue_state_valid) $(m 'ci_queue_state\{active="flattop"\}') $(m 'ci_queue_state\{active="serp"\}') $(m ci_queue_state_change_seconds)"
t "heartbeats: serp serving and fresh, flattop stale with a huge age" "1 0 1 999999999" "$(m 'ci_queue_heartbeat_state\{runner_host="serp",state="serving"\}') $(m 'ci_queue_heartbeat_state\{runner_host="serp",state="stale"\}') $(m 'ci_queue_heartbeat_state\{runner_host="flattop",state="stale"\}') $(m 'ci_queue_heartbeat_age_seconds\{runner_host="flattop"\}')"
t "Forgejo's view: flattop offline, serp idle, nobody active" "1 1 1 0" "$(m ci_queue_forgejo_api_ok) $(m 'ci_queue_forgejo_runner_status\{runner="flattop",status="offline"\}') $(m 'ci_queue_forgejo_runner_status\{runner="serp",status="idle"\}') $(m ci_queue_active_runners)"
t "queue: nothing waiting" "0 0 0" "$(m ci_queue_waiting_jobs) $(m ci_queue_unrunnable_jobs) $(m ci_queue_oldest_waiting_seconds)"
t "reach rules and task collection read fine" "1 1" "$(m ci_queue_reach_rules_ok) $([[ $(m 'ci_queue_tasks_collected_age_seconds\{runner_host="serp"\}') -lt 5 ]] && echo 1 || echo 0)"
t "every line is a comment or 'name[{labels}] number'" "0" "$(grep -vcE '^(# .*|[a-z_]+(\{[a-z_]+="[a-z]+"(,[a-z_]+="[a-z]+")*\})? -?[0-9]+)$' <<<"$OUT")"
t "no series twice" "0" "$(grep -v '^#' <<<"$OUT" | awk '{print $1}' | sort | uniq -d | wc -l)"

RJ='[{"name":"flattop","status":"active","labels":["fleet:host"]},{"name":"serp","status":"active","labels":["fleet:host"]}]'; JJ=$J2; OUT=$(render 9000)
t "two active runners, two waiting jobs, one nobody can run" "2 2 1" "$(m ci_queue_active_runners) $(m ci_queue_waiting_jobs) $(m ci_queue_unrunnable_jobs)"
OUT=$(render 9600); t "the waiting age grows between runs" "600" "$(m ci_queue_oldest_waiting_seconds)"
t "a good run stamps the last success" "9600 9600" "$(m ci_queue_metrics_last_success_seconds) $(m ci_queue_metrics_last_run_seconds)"

# --- Forgejo unreadable: say so, keep the last success time, keep the local metrics
printf '%s\n' "$OUT" > "$CIQ_TFDIR/ci_queue.prom"; API=0; before=$(cat "$CIQ_DIR/forgejo-view"); OUT=$(render 9700)
t "API down: api_ok 0, no runner or queue series, last success kept, last run moves on" "0 0 0 9600 9700" "$(m ci_queue_forgejo_api_ok) $(grep -c '^ci_queue_forgejo_runner_status' <<<"$OUT") $(grep -c '^ci_queue_waiting_jobs' <<<"$OUT") $(m ci_queue_metrics_last_success_seconds) $(m ci_queue_metrics_last_run_seconds)"
t "API down: the local metrics are still there" "1 1" "$(m ci_queue_state_valid) $(m ci_queue_reach_rules_ok)"
t "API down: the view file is left as it was (the reconciler sees it go stale)" "$before" "$(cat "$CIQ_DIR/forgejo-view")"
API=1; JJ=null; OUT=$(render 9750)
t "an empty list sent as null is an empty list" "1 0" "$(m ci_queue_forgejo_api_ok) $(m ci_queue_waiting_jobs)"
JJ='{"message":"token is required"}'; OUT=$(render 9800)
t "an answer that is not a list counts as API down" "0" "$(m ci_queue_forgejo_api_ok)"
JJ='[]'

# --- local trouble
echo garbage > "$CIQ_DIR/active-host"; REACH=0; touch -d '30 minutes ago' "$CIQ_DIR/tasks-ok"; OUT=$(render "$(date +%s)")
t "an invalid state file, missing reach rules" "0 0" "$(m ci_queue_state_valid) $(m ci_queue_reach_rules_ok)"
t "an old task collection shows its age" "1" "$([[ $(m 'ci_queue_tasks_collected_age_seconds\{runner_host="serp"\}') -ge 1790 ]] && echo 1 || echo 0)"
rm -f "$CIQ_DIR/tasks-ok"; OUT=$(render 5000); t "no collection ever: the age is the whole clock" "5000" "$(m 'ci_queue_tasks_collected_age_seconds\{runner_host="serp"\}')"

echo "passed $pass, failed $fail"; (( fail == 0 ))
