#!/bin/bash
# shellcheck disable=SC2034  # variables set here are read inside the checks ok() evals
# Tests for the status line's own usage fetch (claude-usage not installed):
# fake curl, throwaway CLAUDE_CONFIG_DIR and HOME, fake tokens only. Linux
# (GNU date and stat). Takes about 3 minutes: it waits for :00/:30 boundaries.
# Usage: tests/limits-test.sh [statusline.sh]   (default: the repo's)
SL=${1:-$(cd "$(dirname "$0")/.." && pwd)/statusline.sh}
T=$(mktemp -d); fail=0
case "$T" in *[!A-Za-z0-9/._-]*) echo "temp folder $T has unusual characters; set TMPDIR"; rm -rf "$T"; exit 2 ;; esac
trap 'rm -rf "$T"' EXIT
export CLAUDE_CONFIG_DIR=$T/cfg HOME=$T/home; mkdir -p $T/cfg $T/home $T/bin
C=$T/cfg/.credentials.json; S=$T/cfg/.statusline-limits-fetch
cred() { printf '{"claudeAiOauth":{"accessToken":"%s"}}' "$1" > $T/new.json; chmod 600 $T/new.json; mv -f $T/new.json $C; }
cred SECRET-TOKEN-AAA
cat > $T/bin/curl <<'X'
#!/bin/bash
d=$(dirname "$0")/..
printf '%s\n' "$*" >> "$d/argv"; tok=$(cat | sed -n 's/^Authorization: Bearer //p'); echo "$tok" >> "$d/calls"
[ -x "$d/during" ] && "$d/during"            # hook: act while the request is in flight
case "$(cat "$d/mode" 2>/dev/null)" in
  ok) p=30; [ "$tok" = SECRET-TOKEN-BBB ] && p=80
      printf '{"five_hour":{"utilization":%s,"resets_at":"%s"},"seven_day":{"utilization":12,"resets_at":"%s"}}' $p \
        "$(date -u -d '+2 hours' +%Y-%m-%dT%H:%M:%S+00:00)" "$(date -u -d '+3 days' +%Y-%m-%dT%H:%M:%S+00:00)" ;;
  *) printf '{"error":{"type":"rate_limit_error","message":"Rate limited."}}' ;;
esac
X
chmod +x $T/bin/curl
BASE='{"model":{"id":"claude-opus-5-5","display_name":"Opus 5.5"},"context_window":{"context_window_size":200000,"current_usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":1000}},"cwd":"/tmp"}'
IN=$BASE
WITH_RL=$(printf '%s' "$BASE" | jq -c --argjson r $(( $(date +%s) + 86400 )) '.rate_limits={seven_day:{used_percentage:55,resets_at:$r}}')
render() { printf '%s' "$IN" | PATH=$T/bin:$PATH bash "$SL" 2>$T/err | head -1 | sed 's/\x1b\[[0-9;]*m//g'; }
lims() { render | grep -o '\[ \(Session\|Weekly\)[^]]*\]' || echo none; }
calls() { [ -f $T/calls ] && wc -l < $T/calls | tr -d ' ' || echo 0; }
lastcall() { tail -1 $T/calls 2>/dev/null; }
stamp() { stat -L -c '%i.%s.%y' $C | tr -cd '0-9.'; }
store() { printf '\x1f\x1f%s\x1f%s\x1f%s' "$1" $(( $(date +%s) + 86400 )) "$2" > $S; chmod 600 $S; }   # weekly pct, stamp
early() { while [ $(( $(date +%s) % 30 )) -lt 1 ] || [ $(( $(date +%s) % 30 )) -gt 6 ]; do sleep 1; done; }
tried_now() { printf '%s' "$(stamp)" > $S.tried; }   # an attempt with these credentials, just now
ok() { if eval "$2"; then echo "ok    $1"; else fail=$((fail+1)); echo "FAIL  $1   [$2]"; fi; }
mode() { echo "$1" > $T/mode; }
reset() { rm -f $S $S.tried $T/calls $T/argv $T/during; rm -rf $S.lock; cred SECRET-TOKEN-AAA; IN=$BASE; }

echo "== success"
reset; mode ok; early; out=$(lims)
ok "one fetch"                        '[ "$(calls)" = 1 ]'
ok "token not on curl command line"   '! grep -q SECRET-TOKEN $T/argv'
ok "token sent on stdin"              '[ "$(lastcall)" = SECRET-TOKEN-AAA ]'
ok "store 0600, tagged with stamp"    '[ "$(stat -c %a $S)" = 600 ] && [ "$(tr "\037" "\n" < $S | tail -1)" = "$(stamp)" ]'
ok "no temp files left"               '[ -z "$(ls $T/cfg | grep -E "fetch\.[A-Za-z0-9]{6}$")" ]'
ok "badge shows both windows"         'echo "$out" | grep -q "Session 30%" && echo "$out" | grep -q "Weekly 12%"'
ok "no stderr"                        '[ ! -s $T/err ]'
lims >/dev/null; lims >/dev/null
ok "same window: no more fetches"     '[ "$(calls)" = 1 ]'

echo "== failure (429) backs off"
reset; mode fail; store 7 "$(stamp)"; tried_now; touch -d '-1 hour' $S $S.tried; early
o1=$(lims); sleep 6; lims >/dev/null; sleep 6; lims >/dev/null
ok "3 redraws in one window: 1 call"  '[ "$(calls)" = 1 ]'
ok "own old numbers kept on failure"  'echo "$o1" | grep -q "Weekly 7%"'
ok "attempt marker 0600"              '[ "$(stat -c %a $S.tried)" = 600 ]'
while [ $(( $(date +%s) % 30 )) -ne 1 ]; do sleep 1; done; lims >/dev/null
ok "next window: retries once"        '[ "$(calls)" = 2 ]'

echo "== account switch (mv: new inode)"
reset; mode ok; early; lims >/dev/null; sleep 5; cred SECRET-TOKEN-BBB; out=$(lims)
ok "switch fetches at once"           '[ "$(calls)" = 2 ] && [ "$(lastcall)" = SECRET-TOKEN-BBB ]'
ok "new account numbers shown"        'echo "$out" | grep -q "Session 80%"'
ok "store retagged"                   '[ "$(tr "\037" "\n" < $S | tail -1)" = "$(stamp)" ]'
lims >/dev/null
ok "only one fetch per switch"        '[ "$(calls)" = 2 ]'

echo "== switch, then the fetch fails"
reset; mode ok; early; lims >/dev/null; sleep 5; mode fail; cred SECRET-TOKEN-BBB; out=$(lims)
ok "old account's numbers hidden"     '[ "$out" = none ]'
IN=$WITH_RL; out=$(lims)
ok "falls back to Claude Code's"      'echo "$out" | grep -q "Weekly 55%"'
ok "no retry storm (1 try per stamp)" '[ "$(calls)" = 2 ]'

echo "== swap back with cp -p (same inode, old mtime)"
reset; mode ok; cp -p $C $T/saved-a.json; sleep 1; early
cred SECRET-TOKEN-BBB; lims >/dev/null; sleep 5
cp -p $T/saved-a.json $C; out=$(lims)
ok "restored file detected"           '[ "$(lastcall)" = SECRET-TOKEN-AAA ]'
ok "account A numbers again"          'echo "$out" | grep -q "Session 30%"'

echo "== in-place rewrite, same size (token refresh)"
reset; mode ok; early; lims >/dev/null; sleep 5
printf '{"claudeAiOauth":{"accessToken":"%s"}}' SECRET-TOKEN-CCC > $C; n=$(calls); lims >/dev/null
ok "refresh: one extra fetch"         '[ "$(calls)" = $((n+1)) ]'
lims >/dev/null
ok "then quiet again"                 '[ "$(calls)" = $((n+1)) ]'

echo "== switch while a fetch is in flight"
reset; mode ok; early
printf '#!/bin/bash\nprintf %s > %s/new.json && mv -f %s/new.json %s; rm -f %s/during\n' \
  "'{\"claudeAiOauth\":{\"accessToken\":\"SECRET-TOKEN-BBB\"}}'" $T $T $C $T/during > $T/during; chmod +x $T/during
lims >/dev/null
ok "store tagged with the OLD stamp"  '[ "$(tr "\037" "\n" < $S | tail -1)" != "$(stamp)" ]'
sleep 5; out=$(lims)
ok "next redraw hides it and refetches" '[ "$(calls)" = 2 ] && [ "$(lastcall)" = SECRET-TOKEN-BBB ] && echo "$out" | grep -q "Session 80%"'

echo "== logout"
reset; mode ok; store 9 "$(stamp)"; tried_now; rm -f $C; early; out=$(lims)
ok "store hidden after logout"        '[ "$out" = none ]'
ok "no curl without credentials"      '[ "$(calls)" = 0 ]'

echo "== upgrade from v1.3.2 (4-field store, empty marker)"
reset; mode fail; printf '\x1f\x1f7\x1f%s' $(( $(date +%s) + 86400 )) > $S; : > $S.tried; touch -d '-10 seconds' $S $S.tried; early; out=$(lims)
ok "unstamped store not shown"        '[ "$out" = none ]'
ok "fetched at once"                  '[ "$(calls)" = 1 ]'

echo "== symlinked credentials (dotfile manager)"
reset; mode ok; mkdir -p $T/dot; mv $C $T/dot/creds.json; ln -s $T/dot/creds.json $C; early; lims >/dev/null; sleep 5
printf '{"claudeAiOauth":{"accessToken":"%s"}}' SECRET-TOKEN-BBB > $T/dot/new.json; mv -f $T/dot/new.json $T/dot/creds.json; out=$(lims)
ok "switch behind a symlink detected" '[ "$(lastcall)" = SECRET-TOKEN-BBB ] && echo "$out" | grep -q "Session 80%"'
rm -f $C

echo "== symlinks refused"
reset; mode ok; echo keep > $T/target; ln -s $T/target $S.tried; early; lims >/dev/null
ok "symlinked marker not written"     '[ "$(cat $T/target)" = keep ] && [ -L $S.tried ]'
reset; mode fail; printf '\x1f\x1f99\x1f\x1f%s' "$(stamp)" > $T/evil; ln -s $T/evil $S; tried_now; early; out=$(lims)
ok "symlinked store not read"         '! echo "$out" | grep -q "Weekly 99%"'

echo "== uninstall cleanup"
reset; touch $S $S.tried $S.AbC123; mkdir $S.lock
bash "$(dirname "$SL")/uninstall.sh" --force >/dev/null 2>&1
ok "store, marker, temp, lock removed" '[ ! -e $S ] && [ ! -e $S.tried ] && [ ! -e $S.AbC123 ] && [ ! -e $S.lock ]'

echo "failures: $fail"
[ "$fail" = 0 ]
