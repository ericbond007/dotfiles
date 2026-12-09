#!/usr/bin/env bash
# Tests for fj-hal. Run as any user: ./fj-hal.test.sh <path-to-fj-hal>. No network, no real
# token, no real fj: `fj`, `op` and `findmnt` are replaced by scripts on a private PATH.
set -uo pipefail
cmd=${1:?path to fj-hal}
pass=0; fail=0
t() { local name=$1 want=$2 got=$3; if [[ $want == "$got" ]]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $name: want '$want' got '$got'"; fi; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/run" "$W/home/.local/share/forgejo-cli"
TOK=abcdefabcdefabcdefabcdefabcdefabcdefabcd
echo '{"hosts":{"git.ericbond.net":{"type":"Application","name":"eric","token":"REAL-STORED"},"codeberg.org":{"type":"Application","name":"eric","token":"REAL-STORED-2"}},"aliases":{"x":"y"},"default_ssh":[]}' > "$W/home/.local/share/forgejo-cli/keys.json"
cat > "$W/bin/op" <<EOF
#!/bin/bash
[[ \${OP_FAIL:-0} == 1 ]] && exit 1
[[ \${OP_BAD:-0} == 1 ]] && { echo "not-a-token"; exit 0; }
echo "op \$*" >> "$W/log"; echo "$TOK"
EOF
cat > "$W/bin/fj" <<EOF
#!/bin/bash
# records: arguments, where XDG_DATA_HOME points, what the key file there holds, and stdin for add-token
echo "fj args: \$*" >> "$W/log"; echo "fj data: \$XDG_DATA_HOME" >> "$W/log"; echo "fj fallback: \${FJ_FALLBACK_HOST:-}" >> "$W/log"
[[ -r \$XDG_DATA_HOME/forgejo-cli/keys.json ]] && grep -c REAL-STORED "\$XDG_DATA_HOME/forgejo-cli/keys.json" | sed 's/^/fj real tokens: /' >> "$W/log"
if [[ "\$*" == *"auth add-token"* ]]; then
  [[ \${FJ_ADD_FAIL:-0} == 1 ]] && exit 1
  read -r got; echo "fj stdin: \$got" >> "$W/log"; echo "fj cwd: \$PWD" >> "$W/log"
  jq --arg t "\$got" '.hosts["git.ericbond.net"] = {token: \$t}' "\$XDG_DATA_HOME/forgejo-cli/keys.json" > "\$XDG_DATA_HOME/forgejo-cli/k2" && mv "\$XDG_DATA_HOME/forgejo-cli/k2" "\$XDG_DATA_HOME/forgejo-cli/keys.json"
  echo -n "new key:"; exit 0
fi
echo "fj keyfile: \$(jq -c '{hosts: (.hosts|keys), aliases}' "\$XDG_DATA_HOME/forgejo-cli/keys.json")" >> "$W/log"
echo "fj output"; exit \${FJ_RC:-0}
EOF
printf '#!/bin/bash\necho tmpfs\n' > "$W/bin/findmnt"
chmod +x "$W/bin/"*
run() { : > "$W/log"; env -i PATH="$W/bin:/usr/bin:/bin" HOME="$W/home" XDG_RUNTIME_DIR="$W/run" OP_FAIL="${OP_FAIL:-0}" OP_BAD="${OP_BAD:-0}" FJ_ADD_FAIL="${FJ_ADD_FAIL:-0}" FJ_RC="${FJ_RC:-0}" bash "$cmd" "$@"; }
before=$(sha256sum "$W/home/.local/share/forgejo-cli/keys.json")

out=$(run pr view 7 2>&1); rc=$?
t "passes fj's output and exit status through" "fj output 0" "$out $rc"
t "the token reaches fj on standard input" "fj stdin: $TOK" "$(grep '^fj stdin' "$W/log")"
t "…and never as an argument of anything" "0" "$(grep -E '^(fj args|op )' "$W/log" | grep -c "$TOK")"
t "add-token is run from /, for the fixed host" "fj args: -H git.ericbond.net auth add-token|fj cwd: /" "$(grep -E '^fj args: -H|^fj cwd' "$W/log" | paste -sd'|')"
t "the real command gets the user's arguments unchanged" "fj args: pr view 7" "$(grep '^fj args' "$W/log" | tail -1)"
t "both fj calls use a directory under the runtime directory" "2" "$(grep -c "^fj data: $W/run/fj-hal\." "$W/log")"
t "the temporary key file has the user's aliases and only the sessions' login" '{"hosts":["git.ericbond.net"],"aliases":{"x":"y"}}' "$(sed -n 's/^fj keyfile: //p' "$W/log")"
t "no stored token of the user's ever reaches the temporary key file" "fj real tokens: 0|fj real tokens: 0" "$(grep '^fj real tokens' "$W/log" | paste -sd'|')"
t "the real call falls back to the fleet's Forgejo when no host is given" "fj fallback: https://git.ericbond.net/" "$(grep '^fj fallback' "$W/log" | tail -1)"
t "the temporary directory is gone afterwards" "0" "$(find "$W/run" -mindepth 1 | wc -l)"
t "the user's real key file is untouched" "$before" "$(sha256sum "$W/home/.local/share/forgejo-cli/keys.json")"
out=$(FJ_RC=3 run pr view 7 2>&1); t "fj's failure is passed through" "3" "$?"
# a directory an earlier call left behind (it was ended with no chance to clean up)
mkdir -p "$W/run/fj-hal.OLDOLD/forgejo-cli" "$W/run/fj-hal.NEWNEW/forgejo-cli"; echo tok > "$W/run/fj-hal.OLDOLD/forgejo-cli/keys.json"; echo tok > "$W/run/fj-hal.NEWNEW/forgejo-cli/keys.json"
mkdir -p "$W/run/other" "$W/run/fj-hal.OLDOLDX"
touch -d '20 minutes ago' "$W/run/fj-hal.OLDOLD" "$W/run/other" "$W/run/fj-hal.OLDOLDX"
out=$(run whoami 2>&1)
t "…and nothing else in the runtime directory is touched, however old" "there there" "$([[ -e $W/run/other ]] && echo there || echo gone) $([[ -e $W/run/fj-hal.OLDOLDX ]] && echo there || echo gone)"
rmdir "$W/run/other" "$W/run/fj-hal.OLDOLDX"
t "a left-over directory older than 10 minutes is removed, a fresh one (a call still running) is not" "gone there" "$([[ -e $W/run/fj-hal.OLDOLD ]] && echo there || echo gone) $([[ -e $W/run/fj-hal.NEWNEW ]] && echo there || echo gone)"
find "$W/run/fj-hal.NEWNEW" -depth -delete
out=$(OP_FAIL=1 run pr view 7 2>&1); rc=$?
t "no token: exit 1, fj is not run at all" "1 0" "$rc $(grep -c '^fj args' "$W/log")"
t "…and the directory is gone" "0" "$(find "$W/run" -mindepth 1 | wc -l)"
out=$(OP_BAD=1 run pr view 7 2>&1); rc=$?
t "a token that is not 40 hex digits: exit 1, fj is not run at all" "1 0" "$rc $(grep -c '^fj args' "$W/log")"
out=$(FJ_ADD_FAIL=1 run pr view 7 2>&1); rc=$?
t "fj refusing the token: exit 1, the real command is not run" "1 1" "$rc $(grep -c '^fj args' "$W/log")"
t "…and the directory is gone" "0" "$(find "$W/run" -mindepth 1 | wc -l)"
out=$(run pr merge 7 2>&1); rc=$?
t "pr merge is refused, nothing is read or run" "2 0" "$rc $(grep -c . "$W/log")"
t "…and it points at ci-queue merge" "1" "$(grep -c "ci-queue merge" <<<"$out")"
out=$(run -H git.ericbond.net pr -R origin merge 7 2>&1); t "pr … merge with options in between is refused too" "2" "$?"
out=$(run -C /tmp --style minimal pr merge 7 2>&1); t "…also after the values of -C and --style" "2" "$?"
out=$(run repo view merge 2>&1); t "a command that merely contains the word merge is not refused" "0" "$?"
out=$(run pr create --title x --body "safe to merge once green" 2>&1); t "a pull request body that says merge is not refused" "0" "$?"
out=$(run issue create "pr merge is broken" 2>&1); t "an issue title that says pr merge is not refused" "0" "$?"
rm "$W/home/.local/share/forgejo-cli/keys.json"
out=$(run whoami 2>&1); t "works with no key file of the user's at all" "0" "$?"
printf '#!/bin/bash\necho ext4\n' > "$W/bin/findmnt"
out=$(run whoami 2>&1); rc=$?
t "a runtime directory that is not tmpfs: refused before the token is read" "1 0" "$rc $(grep -c . "$W/log")"
printf '#!/bin/bash\necho tmpfs\n' > "$W/bin/findmnt"; rm "$W/bin/fj"
# a PATH with no fj anywhere: only the tools the script needs, linked into a private directory
mkdir "$W/sys"; for x in bash id mktemp rm rmdir mkdir jq timeout tr env find; do ln -s "$(command -v $x)" "$W/sys/$x"; done
: > "$W/log"; out=$(env -i PATH="$W/bin:$W/sys" HOME="$W/home" XDG_RUNTIME_DIR="$W/run" "$W/sys/bash" "$cmd" whoami 2>&1); rc=$?
t "no fj on the host: exit 127, the token is not read" "127 0" "$rc $(grep -c . "$W/log")"

echo "passed $pass, failed $fail"; (( fail == 0 ))
