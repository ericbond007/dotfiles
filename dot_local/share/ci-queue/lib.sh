#!/usr/bin/env bash
# ci-queue library (fleet CI, design section 6). Sourced by ciq and by the tests; sourcing
# it has no side effects. State lives under $CIQ_DIR (default /var/lib/ci-queue).
CIQ_DIR=${CIQ_DIR:-/var/lib/ci-queue}
CIQ_LIB=${CIQ_LIB:-/usr/local/lib/ci-queue}
CIQ_UNIT=${CIQ_UNIT:-forgejo-runner.service}
CIQ_FRESH=${CIQ_FRESH:-180}                 # a heartbeat older than this says nothing
CIQ_SERP_SSH=${CIQ_SERP_SSH:-serpentii}     # never the bare name "serp" (it resolves to the WAN)

ciq_host() { local h=${CIQ_HOST:-$(hostname -s)}; [[ $h == serpentii ]] && h=serp; echo "$h"; }
ciq_log() { echo "ci-queue: $*" >&2; }
# Flattop alone (design change 75): while flattop holds this marker there is no second host.
# flattop's runner follows its own off record and nothing else, and serp is never called.
# No marker (or any other host): the two-host rules below, unchanged.
ciq_solo() { [[ $(ciq_host) == flattop && -e $CIQ_DIR/solo ]]; }

# ---- the recorded state (serp): one line "host counter epoch" ---------------------------
state_valid() { [[ $1 =~ ^(flattop|serp)\ [0-9]+\ [0-9]+$ ]]; }
# Missing, unreadable, more than one line, or not exactly that shape: reads as serp, with a
# fourth word "invalid" so callers can say so loudly.
state_read_local() {
  local f=$CIQ_DIR/active-host l=""
  if [[ -r $f ]] && (( $(grep -c '' "$f") <= 1 )); then l=$(head -n1 "$f"); fi
  if state_valid "$l"; then echo "$l"; else echo "serp 0 0 invalid"; fi
}
state_write() { # host counter
  local t; t=$(mktemp "$CIQ_DIR/.active-host.XXXXXX") || return 1
  if echo "$1 $2 $(date +%s)" > "$t" && chmod 0644 "$t" && mv -f "$t" "$CIQ_DIR/active-host"; then return 0; fi
  rm -f "$t"; return 1
}
# Unconditional: counter + 1. Prints the new line. (On a missing or invalid file the count
# starts again at 1.)
state_set() {
  [[ $1 == flattop || $1 == serp ]] || return 2
  local c; c=$(state_read_local | awk '{print $2}'); state_write "$1" $((c + 1)) && state_read_local
}
# Only if the counter still equals $2 (and the file is valid). Prints "set <line>" or
# "skipped <line>". This is what keeps an older, held-back `off` from undoing a newer `on`.
state_set_if() {
  [[ $1 == flattop || $1 == serp ]] || return 2
  local cur c; cur=$(state_read_local); c=$(awk '{print $2}' <<<"$cur")
  if [[ $c == "$2" && $cur != *" invalid" ]]; then state_write "$1" $((c + 1)) && echo "set $(state_read_local)"
  else echo "skipped $cur"; fi
}

# ---- heartbeats (files on serp; freshness = the file's age by serp's clock) -------------
hb_put() { # host value
  [[ $1 == flattop || $1 == serp ]] && [[ $2 == serving || $2 == draining || $2 == stopped ]] || return 2
  echo "$2" > "$CIQ_DIR/.hb-$1.tmp" && mv -f "$CIQ_DIR/.hb-$1.tmp" "$CIQ_DIR/hb-$1"
}
hb_age() { local f=$CIQ_DIR/hb-$1 m; m=$(stat -c %Y "$f" 2>/dev/null) || { echo -1; return; }; echo $(( $(date +%s) - m )); }
hb_get() { # host -> serving|draining|stopped|stale
  local a; a=$(hb_age "$1")
  if (( a >= 0 && a < CIQ_FRESH )); then head -n1 "$CIQ_DIR/hb-$1"; else echo stale; fi
}

# ---- flattop's off record: "counter flag" (flag 1 = serp's state still has to be set) ----
# A record that exists but does not parse still counts as present (flattop stays off).
offrec_get() {
  local f=$CIQ_DIR/off-record l
  [[ -e $f ]] || { echo none; return; }
  l=$(head -n1 "$f" 2>/dev/null); [[ $l =~ ^[0-9]+\ [01]$ ]] && echo "$l" || echo "0 0"
}
offrec_write() { [[ $1 =~ ^[0-9]+$ && $2 =~ ^[01]$ ]] || return 2; echo "$1 $2" > "$CIQ_DIR/.off-record.tmp" && mv -f "$CIQ_DIR/.off-record.tmp" "$CIQ_DIR/off-record"; }
offrec_clear() { rm -f "$CIQ_DIR/off-record"; }
# solo_enable: set the marker (flattop only). It never switches flattop ON: with no off
# record it writes one first, so the runner stays off (or drains) until `ci-queue on`.
solo_enable() {
  [[ $(ciq_host) == flattop ]] || return 2
  if [[ $(offrec_get) == none ]]; then offrec_write 0 0 || return 1; fi
  touch "$CIQ_DIR/solo"
}

# ---- the runner on this host -------------------------------------------------------------
unit_prop() { systemctl show "$CIQ_UNIT" -p "$1" --value 2>/dev/null; }      # replaced in the tests
runner_state() { # serving | draining | stopped   (serving = running and not draining)
  local a i d; a=$(unit_prop ActiveState); i=$(unit_prop InvocationID)
  case $a in
    active|reloading|refreshing)
      d=$(cat "$CIQ_DIR/draining" 2>/dev/null)
      if [[ -n $i && $i == "$d" ]]; then echo draining; else echo serving; fi;;
    deactivating) echo draining;;
    *) echo stopped;;   # inactive, failed, and activating (start check, start-up clean-up, the
                        # 60 s wait before a restart after a crash): it is not fetching jobs
  esac
}
runner_start() { systemctl start --no-block "$CIQ_UNIT"; }                   # replaced in the tests
runner_drain() { # TERM to the main process only; mark the run ONLY if it was really signalled
  local i; i=$(unit_prop InvocationID)
  systemctl kill --kill-whom=main -s TERM "$CIQ_UNIT" && echo "$i" > "$CIQ_DIR/draining"
}
run_doctor() { "$CIQ_LIB/doctor" >/dev/null 2>&1 9>&-; }                           # replaced in the tests

# ---- the tasks this host's runner has taken: "task-id owner/repo epoch", one per line ------
# The runner logs a task's start (never its end) as: … msg="task 31 repo is eric/x https://…".
# The reconciler copies those lines out of the journal before the journal rotates; ci-queue
# uses them to tell which host ran which job. The cursor file makes each call continue
# where the last one stopped; with no cursor file the whole journal is read once.
# Only lines journald itself attributes to the runner binary (to fake one a job would have
# to run the runner binary on a journal stream of its own), 20 s at most, and the file is
# kept under 20000 lines.
# (journalctl takes --cursor-file or --since, not both, so a first read is the whole journal:
# measured at 5 to 21 ms on both hosts. A read that timed out writes no cursor and is tried
# again in full next time; `ciq tasks` fails meanwhile, which makes `off --now` refuse.)
journal_new() { timeout 20 journalctl _SYSTEMD_UNIT="$CIQ_UNIT" _EXE=/usr/bin/forgejo-runner --cursor-file="$CIQ_DIR/task-cursor" -o short-unix --no-pager -q 2>/dev/null 9>&-; }   # replaced in the tests
# Fails (after keeping what it did read) when the journal read failed. A cursor journalctl
# refuses (exit 1) is removed: the next read starts over, and duplicates are dropped on read.
tasks_collect() {
  local f=$CIQ_DIR/tasks out jr um
  out=$(journal_new); jr=$?
  um=$(umask); umask 077
  sed -n 's|^\([0-9]\+\)\.[0-9]* [^ ]* forgejo-runner\[[0-9]*\]: .*msg="task \([0-9]\+\) repo is \([A-Za-z0-9._-]\+/[A-Za-z0-9._-]\+\) .*|\2 \3 \1|p' <<<"$out" >> "$f"
  if [[ -f $f ]] && (( $(wc -l < "$f") > 20000 )); then tail -n 5000 "$f" > "$f.tmp" && mv -f "$f.tmp" "$f"; fi
  chmod 0600 "$f" 2>/dev/null          # read only through `sudo ciq tasks`: a job must not see which repositories ran here
  umask "$um"
  (( jr == 1 )) && rm -f "$CIQ_DIR/task-cursor"
  (( jr == 0 )) && touch "$CIQ_DIR/tasks-ok"      # its age is what the metric writer reports
  return "$jr"
}
# Under a lock of its own, so reading the journal never holds the switch's lock.
tasks_collect_locked() { ( flock -w 20 8 || exit 1; tasks_collect ) 8>"$CIQ_DIR/tasks.lock"; }
tasks_get() { tail -n 5000 "$CIQ_DIR/tasks" 2>/dev/null | sort -un; }   # one line per task id, oldest first

# ---- flattop's path to serp ---------------------------------------------------------------
# As root on flattop: eric's key, 5 s to connect, 25 s in all, never a prompt. Replaced in the tests.
remote() { sudo -n -u eric timeout 25 ssh -n -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=5 -o ServerAliveCountMax=2 "$CIQ_SERP_SSH" sudo -n "$CIQ_LIB/ciq" "$@" 9>&-; }
cache_put() { echo "$1" > "$CIQ_DIR/.state-cache.tmp" && mv -f "$CIQ_DIR/.state-cache.tmp" "$CIQ_DIR/state-cache"; }
cache_get() { local l; l=$(head -n1 "$CIQ_DIR/state-cache" 2>/dev/null); state_valid "$l" && echo "$l" || echo "serp 0 0 nocache"; }

# ---- serp and an absent flattop (design section 6: D12 and rule (ii)) ----------------------
CIQ_COVER_AFTER=${CIQ_COVER_AFTER:-900}          # D12: absent and offline this long before serp covers
CIQ_STANDDOWN_AFTER=${CIQ_STANDDOWN_AFTER:-300}  # rule (ii): flattop's runner listed this long before serp stands down
CIQ_VIEW_FRESH=${CIQ_VIEW_FRESH:-180}            # an older view file says nothing

# Times from the future (serp's clock stepped back) are never believed: they read as no view
# and as a count that starts again.
# view_flattop: "status for_seconds up_for_seconds" of flattop's runner as Forgejo lists it,
# from the writer's view file; "unknown 0 0" when the file is missing, stale or malformed.
view_flattop() {
  local f=$CIQ_DIR/forgejo-view now w st since up
  now=$(date +%s)
  w=$(awk '$1 == "written" { print $2; exit }' "$f" 2>/dev/null)
  [[ $w =~ ^[0-9]+$ ]] && (( w <= now && now - w < CIQ_VIEW_FRESH )) || { echo "unknown 0 0"; return; }
  read -r st since up < <(awk '$1 == "flattop" { print $2, $3, $4; exit }' "$f" 2>/dev/null) || true
  [[ ${st:-} =~ ^(offline|idle|active)$ && ${since:-} =~ ^[0-9]+$ && ${up:-} =~ ^[0-9]+$ ]] && (( since <= now && up <= now )) || { echo "unknown 0 0"; return; }
  echo "$st $(( now - since )) $(( up > 0 ? now - up : 0 ))"
}

# absent_track HB_FLATTOP: seconds flattop's heartbeat has said neither serving nor draining,
# counted only while this reconciler has been watching without a break of CIQ_FRESH seconds
# (so serp booting after an outage of its own starts the count again).
absent_track() {
  local f=$CIQ_DIR/flattop-absent now since last
  now=$(date +%s)
  if [[ $1 == serving || $1 == draining ]]; then rm -f "$f"; echo 0; return; fi
  [[ -r $f ]] && read -r since last < "$f" || true
  [[ ${since:-} =~ ^[0-9]+$ && ${last:-} =~ ^[0-9]+$ ]] && (( since <= now && last <= now && now - last < CIQ_FRESH )) || since=$now
  echo "$since $now" > "$f.tmp" && mv -f "$f.tmp" "$f"
  echo $(( now - since ))
}

# decide_inactive_serp RUNNER HB_FLATTOP FJ FJ_FOR FJ_UP_FOR ABSENT_FOR -> drain | start | none
# serp is NOT the recorded host. (i) and (ii): when it stands down. Cover: when it starts.
decide_inactive_serp() {
  local rs=$1 hbf=$2 fj=$3 fjfor=$4 upfor=$5 absent=$6
  if [[ $rs == serving ]]; then
    # (i) flattop reports that it serves
    [[ $hbf == serving ]] && { echo drain; return; }
    # (ii) flattop cannot be heard, but Forgejo has listed its runner for 5 minutes: it is
    #      working and only its path to serp is broken
    if [[ $hbf == stale && ( $fj == idle || $fj == active ) ]] && (( upfor >= CIQ_STANDDOWN_AFTER )); then echo drain; return; fi
    echo none; return
  fi
  # cover (D12): flattop has been absent AND offline in Forgejo for 15 minutes without a break.
  # A view that is stale or unreadable reads "unknown": no cover (that only delays jobs).
  if [[ $rs == stopped && $fj == offline ]] && (( absent >= CIQ_COVER_AFTER && fjfor >= CIQ_COVER_AFTER )); then echo start; return; fi
  echo none
}

# ---- the two rules -------------------------------------------------------------------------
# decide HOST STATE OFFREC(0|1) RUNNER HB_FLATTOP [FJ FJ_FOR FJ_UP_FOR ABSENT_FOR] -> start | drain | wait | none
# The last four (serp only, from the metric writer's view of Forgejo) default to "nothing known".
decide() {
  local host=$1 state=$2 off=$3 rs=$4 hbf=$5 active=0
  if [[ $host == flattop ]]; then [[ $state == flattop && $off == 0 ]] && active=1
  else [[ $state == serp ]] && active=1; fi
  if (( active )); then
    case $rs in stopped) echo start;; draining) echo wait;; *) echo none;; esac
  elif [[ $host == flattop ]]; then
    [[ $rs == serving ]] && echo drain || echo none          # Dave's CPU comes first
  else
    decide_inactive_serp "$rs" "$hbf" "${6:-unknown}" "${7:-0}" "${8:-0}" "${9:-0}"
  fi
}
# start_allowed HOST STATE OFFREC HB_FLATTOP  (the unit's ExecCondition; exit status)
# serp's rule is deliberately wider than decide's: a serp runner that crashed while it was
# legitimately carrying on may be restarted by systemd.
start_allowed() {
  if [[ $1 == flattop ]]; then [[ $2 == flattop && $3 == 0 ]]
  else [[ $2 == serp || $4 != serving ]]; fi
}

# reach_refusal HOST: succeeds, printing nothing, when the job-reach rules (table inet fleetci)
# are in force; otherwise prints the first thing wrong and fails. flattop's table also confines
# the containers: serp does that in its own firewall, which this does not look at.
reach_refusal() {
  # each listing is read whole before it is searched: a pipe into `grep -q` ends nft with a
  # closed pipe when grep leaves early, and under the caller's pipefail that reads as a refusal
  local out u
  out=$(nft list chain inet fleetci output 2>/dev/null) || { echo "table inet fleetci is not loaded"; return 1; }
  u=$(id -u forgejo-runner 2>/dev/null) || { echo "account forgejo-runner not found"; return 1; }
  grep -q "meta skuid $u jump runner_out" <<<"$out" || { echo "the output chain does not send uid $u's packets to runner_out"; return 1; }
  out=$(nft list chain inet fleetci runner_out 2>/dev/null)
  grep -q 'c_out_rej.*jump out_rej' <<<"$out" || { echo "runner_out does not end in its reject"; return 1; }
  nft list chain inet fleetci runner_lo >/dev/null 2>&1 || { echo "chain runner_lo is missing"; return 1; }
  out=$(nft list set inet fleetci allowed_cg 2>/dev/null)
  grep -q '"system.slice/docker.service"' <<<"$out" || { echo "docker's cgroup is not in the allowed set"; return 1; }
  [[ $1 == flattop ]] || return 0
  out=$(nft list chain inet fleetci forward 2>/dev/null)
  grep -q 'docker0.*jump containers' <<<"$out" || { echo "the forward chain does not send the containers' packets to their rules"; return 1; }
  out=$(nft list chain inet fleetci containers 2>/dev/null)
  grep -q 'c_ct_rej.*jump out_rej' <<<"$out" || { echo "the containers' rules do not end in their reject"; return 1; }
}
# start_check_flattop: the unit's start check on flattop (exit status; says why it refuses).
# Alone: allowed exactly when there is no off record. Otherwise the cached state decides too.
start_check_flattop() {
  local state off=0
  if ciq_solo; then state="flattop 0 0"; else state=$(cache_get); fi
  [[ $(offrec_get) == none ]] || off=1
  start_allowed flattop "${state%% *}" "$off" stale || { ciq_log "start refused on flattop: state '${state%% *}', off record $off"; return 1; }
}

# ---- one reconciler run ---------------------------------------------------------------------
reconcile() {
  local host line state off=0 offc flag rs act hbf=stale r fj=unknown fjfor=0 upfor=0 absent=0 solo=0
  host=$(ciq_host); ciq_solo && solo=1          # asked once: the whole run follows one answer
  if (( solo )); then
    state=flattop; [[ $(offrec_get) == none ]] || off=1     # alone: the off record is the whole state
  elif [[ $host == flattop ]]; then
    if line=$(remote state-get 2>/dev/null) && state_valid "${line% invalid}"; then
      # serp reads an invalid state as serp: so must flattop, also later from its cache
      if [[ $line == *" invalid" ]]; then cache_put "serp 0 0"; else cache_put "$line"; fi
    else line=$(cache_get); fi
    state=${line%% *}
    r=$(offrec_get)
    if [[ $r != none ]]; then
      off=1; read -r offc flag <<<"$r"
      if [[ $flag == 1 ]] && r=$(remote state-set-if serp "$offc" 2>/dev/null) && [[ -n $r ]]; then
        case $r in
          "set "*)     read -r _ _ offc _ <<<"$r"; offrec_write "$offc" 0; cache_put "${r#set }"; state=serp
                       ciq_log "held-back off: serp's state is now set (${r#set })";;
          "skipped "*) offrec_write "$offc" 0
                       ciq_log "held-back off NOT applied: the state was changed meanwhile (${r#skipped })";;
        esac
      fi
    fi
  else
    line=$(state_read_local); state=${line%% *}
    [[ $line == *" invalid" ]] && ciq_log "state file missing or invalid: reading it as serp"
    hbf=$(hb_get flattop)
    if [[ $state != serp ]]; then read -r fj fjfor upfor < <(view_flattop) || true; absent=$(absent_track "$hbf"); fi
  fi
  rs=$(runner_state)
  act=$(decide "$host" "$state" "$off" "$rs" "$hbf" "$fj" "$fjfor" "$upfor" "$absent")
  case $act in
    start) if run_doctor; then ciq_log "starting the runner (state $state$([[ $host == serp && $state != serp ]] && echo ": COVERING for flattop, absent ${absent}s, offline in Forgejo ${fjfor}s"))"; runner_start || ciq_log "start failed"
             # let the start settle (start check, clean-up), so the heartbeat below is the outcome
             for _ in 1 2 3 4 5 6 7 8 9 10; do [[ $(unit_prop ActiveState) == activating ]] || break; sleep 1; done
           else ciq_log "doctor FAILS on $host: not starting the runner"; fi;;
    drain) ciq_log "draining the runner (state $state, off record $off$( (( solo )) || echo ", flattop heartbeat $hbf")$([[ $host == serp && $state != serp ]] && echo ", Forgejo lists flattop $fj for ${upfor}s"))"; runner_drain || ciq_log "drain signal failed";;
  esac
  rs=$(runner_state)
  if (( solo )); then :                                     # alone: nobody reads a heartbeat
  elif [[ $host == flattop ]]; then remote hb-put flattop "$rs" >/dev/null 2>&1 || ciq_log "heartbeat not written: serp unreachable"
  else hb_put serp "$rs"; fi
  echo "$host state=$state off=$off action=$act runner=$rs$( (( solo )) && echo " mode=solo")"
  flock -u 9 2>/dev/null     # the switch's work is done: give its lock back before the journal is read
  tasks_collect_locked || ciq_log "the runner's task lines were not collected (journal read failed or timed out)"
  return 0
}
