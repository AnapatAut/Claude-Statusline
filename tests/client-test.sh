#!/bin/bash
# shellcheck disable=SC2034  # variables set here are read inside the checks ok() evals
# Tests for statusline.sh as a claude-usage client: fake claude-usage and fake
# curl, throwaway CLAUDE_CONFIG_DIR and HOME, fake tokens only. Linux (GNU date
# and stat). Takes about 1 minute.
# Usage: tests/client-test.sh [statusline.sh]   (default: the repo's)
SL=${1:-$(cd "$(dirname "$0")/.." && pwd)/statusline.sh}
T=$(mktemp -d); fail=0; E=$'\033'
case "$T" in *[!A-Za-z0-9/._-]*) echo "temp folder $T has unusual characters; set TMPDIR"; rm -rf "$T"; exit 2 ;; esac
trap 'rm -rf "$T"' EXIT
export CLAUDE_CONFIG_DIR=$T/cfg HOME=$T/home; mkdir -p $T/cfg $T/home/.local/bin $T/bin
C=$T/cfg/.credentials.json; S=$T/cfg/.statusline-limits-fetch; CU=$T/home/.local/bin/claude-usage
printf '{"claudeAiOauth":{"accessToken":"SECRET-TOKEN-AAA"}}' > $C; chmod 600 $C
# fake curl: counts calls, answers like the endpoint
cat > $T/bin/curl <<'X'
#!/bin/bash
d=$(dirname "$0")/..; cat >/dev/null; echo x >> "$d/calls"
printf '{"five_hour":{"utilization":66,"resets_at":"%s"},"seven_day":{"utilization":77,"resets_at":"%s"}}' \
  "$(date -u -d '+2 hours' +%Y-%m-%dT%H:%M:%S+00:00)" "$(date -u -d '+3 days' +%Y-%m-%dT%H:%M:%S+00:00)"
X
chmod +x $T/bin/curl
# fake claude-usage: records its arguments, stdin and env, then runs $T/cu.sh
cat > $T/cu-real <<'X'
#!/bin/bash
d=${0%/home/.local/bin/claude-usage}
printf '%s\n' "$*" > "$d/cu-args"; printf '%s' "$CLAUDE_CONFIG_DIR" > "$d/cu-env"
if read -t 0.2 -r l; then echo "stdin:$l" > "$d/cu-stdin"; else echo "stdin:none" > "$d/cu-stdin"; fi
echo x >> "$d/cu-calls"
. "$d/cu.sh"
X
install_cu() { rm -f $CU; cp $T/cu-real $CU; chmod 755 $CU; }
now=$(date +%s); H=$((now + 7200)); W=$((now + 259200))
cu() { printf '%s\n' "$1" > $T/cu.sh; }            # body of the fake: shell code
cuj() { cu "printf '%s' '$1'"; }                    # fake prints this JSON
GOOD="{\"schema\":0,\"fetched_at\":$now,\"error\":null,\"windows\":{\"five_hour\":{\"pct\":30.4,\"resets_at\":$H},\"seven_day\":{\"pct\":12,\"resets_at\":$W}}}"
BASE='{"model":{"id":"claude-opus-5-5","display_name":"Opus 5.5"},"context_window":{"context_window_size":200000,"current_usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":1000}},"cwd":"/tmp"}'
RL=$(printf '%s' "$BASE" | jq -c --argjson h $((now + 3600)) --argjson w $((now + 86400)) \
  '.rate_limits={five_hour:{used_percentage:44,resets_at:$h},seven_day:{used_percentage:55,resets_at:$w}}')
IN=$BASE; XPATH=$T/bin:$PATH
raw() { printf '%s' "$IN" | PATH=$XPATH bash "$SL" 2>$T/err | head -1; }
render() { raw | sed 's/\x1b\[[0-9;]*m//g'; }
lims() { render | grep -o '\[ \(Session\|Weekly\)[^]]*\]' || echo none; }
n() { [ -f "$T/$1" ] && wc -l < "$T/$1" | tr -d ' ' || echo 0; }
ok() { if eval "$2"; then echo "ok    $1"; else fail=$((fail+1)); echo "FAIL  $1   [$2]  out=[$out]"; fi; }
reset() { rm -f $S $S.tried $T/calls $T/cu-calls $T/cu-args $T/cu-stdin $T/cu-env; rm -rf $S.lock; IN=$BASE; XPATH=$T/bin:$PATH; install_cu; cuj "$GOOD"; }

echo "== detection"
reset; rm -f $CU; out=$(lims)
ok "missing: own fetch (fallback)"         '[ "$(n calls)" = 1 ] && echo "$out" | grep -q "Session 66%"'
reset; mv $CU $T/home/cu-target; ln -s $T/home/cu-target $CU; out=$(lims)
ok "symlink: not used, own fetch"          '[ "$(n cu-calls)" = 0 ] && [ "$(n calls)" = 1 ]'
rm -f $CU $T/home/cu-target
reset; chmod 644 $CU; out=$(lims)
ok "not executable: not used, own fetch"   '[ "$(n cu-calls)" = 0 ] && [ "$(n calls)" = 1 ]'
reset; rm -f $CU; mkdir $CU; out=$(lims); rmdir $CU
ok "a folder: not used, own fetch"         '[ "$(n calls)" = 1 ]'
reset; rm -f $CU; mkdir -p $T/pathbin; cp $T/cu-real $T/pathbin/claude-usage; chmod 755 $T/pathbin/claude-usage
XPATH=$T/pathbin:$T/bin:$PATH; out=$(lims)
ok "on PATH only: never used"              '[ "$(n cu-calls)" = 0 ] && [ "$(n calls)" = 1 ]'

echo "== client mode, good answer"
reset; out=$(lims)
ok "claude-usage asked once"               '[ "$(n cu-calls)" = 1 ]'
ok "args: get --refresh"                   '[ "$(cat $T/cu-args)" = "get --refresh" ]'
ok "stdin closed (not our JSON)"           '[ "$(cat $T/cu-stdin)" = "stdin:none" ]'
ok "CLAUDE_CONFIG_DIR passed through"      '[ "$(cat $T/cu-env)" = "$T/cfg" ]'
ok "pct rounded, both windows"             'echo "$out" | grep -q "Session 30% ↻ [12]h[0-9]*m" && echo "$out" | grep -q "Weekly 12% ↻ [23]d[0-9]*h"'
ok "no curl call"                          '[ "$(n calls)" = 0 ]'
ok "no store, marker or lock written"      '[ ! -e $S ] && [ ! -e $S.tried ] && [ ! -e $S.lock ]'
ok "no stderr"                             '[ ! -s $T/err ]'
ok "fresh numbers bold"                    'raw | grep -q "Session ${E}\[1;38;5;114m30%"'
reset; rm -f $C; out=$(lims)
ok "no credentials: still asks claude-usage, no curl"  '[ "$(n cu-calls)" = 1 ] && [ "$(n calls)" = 0 ]'
printf '{"claudeAiOauth":{"accessToken":"SECRET-TOKEN-AAA"}}' > $C; chmod 600 $C

echo "== pct values"
reset; cuj "{\"schema\":0,\"fetched_at\":$now,\"error\":null,\"windows\":{\"five_hour\":{\"pct\":150,\"resets_at\":$H},\"seven_day\":{\"pct\":-5,\"resets_at\":$W}}}"; out=$(lims)
ok "pct over 100 shown, negative as 0"     'echo "$out" | grep -q "Session 150%" && echo "$out" | grep -q "Weekly 0%"'
reset; cuj "{\"schema\":1,\"fetched_at\":$now,\"error\":null,\"windows\":{\"five_hour\":{\"pct\":1e300,\"resets_at\":$H},\"seven_day\":{\"pct\":89.5,\"resets_at\":$W}}}"; out=$(lims)
ok "huge pct capped 999; schema 1 ok"      'echo "$out" | grep -q "Session 999%" && echo "$out" | grep -q "Weekly 90%" && [ ! -s $T/err ]'
reset; cuj "{\"schema\":0,\"fetched_at\":$now,\"error\":null,\"windows\":{\"five_hour\":{\"pct\":\"30\",\"resets_at\":$H},\"seven_day\":{\"pct\":12,\"resets_at\":\"$W\"}}}"; IN=$RL; out=$(lims)
ok "wrong types: those windows from rate_limits" 'echo "$out" | grep -q "Session 44%" && echo "$out" | grep -q "Weekly 55%"'

echo "== null windows, reset times"
reset; cuj "{\"schema\":0,\"fetched_at\":$now,\"error\":null,\"windows\":{\"five_hour\":null,\"seven_day\":{\"pct\":12,\"resets_at\":$W}}}"; IN=$RL; out=$(lims)
ok "null window: rate_limits for it only"  'echo "$out" | grep -qE "Session 44% ↻ (59m|1h0m)" && echo "$out" | grep -q "Weekly 12%"'
IN=$BASE; out=$(lims)
ok "null window, no rate_limits: hidden"   'echo "$out" | grep -q "Weekly 12%" && ! echo "$out" | grep -q Session'
reset; cuj "{\"schema\":0,\"fetched_at\":$now,\"error\":null,\"windows\":{\"seven_day\":{\"pct\":12,\"resets_at\":$W}}}"; out=$(lims)
ok "missing window key: same as null"      'echo "$out" | grep -q "Weekly 12%" && ! echo "$out" | grep -q Session'
reset; cuj "{\"schema\":0,\"fetched_at\":$now,\"error\":null,\"windows\":{\"five_hour\":{\"pct\":30,\"resets_at\":$((now - 60))},\"seven_day\":{\"pct\":12,\"resets_at\":$W}}}"; IN=$RL; out=$(lims)
ok "reset time passed: rate_limits instead" 'echo "$out" | grep -q "Session 44%" && ! echo "$out" | grep -q "Session 30%"'
reset; cuj "{\"schema\":0,\"fetched_at\":$now,\"error\":null,\"windows\":{\"five_hour\":{\"pct\":0,\"resets_at\":null},\"seven_day\":{\"pct\":12,\"resets_at\":$W}}}"; out=$(lims)
ok "resets_at null: pct, no countdown"     'echo "$out" | grep -q "Session 0% ·"'
reset; cuj '{"schema":0,"fetched_at":null,"error":"no_credentials","windows":{"five_hour":null,"seven_day":null}}'; IN=$RL; out=$(lims)
ok "nothing fetched yet: rate_limits"      'echo "$out" | grep -q "Session 44%" && echo "$out" | grep -q "Weekly 55%" && [ "$(n calls)" = 0 ]'
IN=$BASE; out=$(lims)
ok "nothing anywhere: no badge, no curl"   '[ "$out" = none ] && [ "$(n calls)" = 0 ]'

echo "== old numbers, errors"
reset; cuj "{\"schema\":0,\"fetched_at\":$((now - 400)),\"error\":\"rate_limited\",\"windows\":{\"five_hour\":{\"pct\":30,\"resets_at\":$H},\"seven_day\":null}}"; IN=$RL; out=$(lims); r=$(raw)
ok "old numbers kept with an error"        'echo "$out" | grep -q "Session 30%"'
ok "old window faint, tier color kept"     'printf "%s" "$r" | grep -q "Session ${E}\[2;38;5;114m30%"'
ok "rate_limits window not faint"          'printf "%s" "$r" | grep -q "Weekly ${E}\[1;38;5;117m55%"'
reset; cuj "{\"schema\":0,\"fetched_at\":$((now - 200)),\"error\":\"some_new_word\",\"windows\":{\"five_hour\":{\"pct\":30,\"resets_at\":$H},\"seven_day\":null}}"; r=$(raw)
ok "200s old, unknown error: shown, bold"  'printf "%s" "$r" | grep -q "Session ${E}\[1;38;5;114m30%"'

echo "== unusable output: rate_limits only, never our own fetch"
for c in "bad JSON|printf '{\"schema\":0,'" \
         "two objects|printf '%s\n%s' '$GOOD' '$GOOD'" \
         "unknown schema|printf '%s' '{\"schema\":2,\"fetched_at\":$now,\"error\":null,\"windows\":{}}'" \
         "schema as string|printf '%s' '{\"schema\":\"0\",\"fetched_at\":$now,\"error\":null,\"windows\":{}}'" \
         "windows a string|printf '%s' '{\"schema\":0,\"fetched_at\":$now,\"error\":null,\"windows\":\"x\"}'" \
         "an array|printf '[1]'" \
         "empty output|true" \
         "exit 1 and stderr|echo boom >&2; exit 1" \
         "binary junk|head -c 300 /dev/urandom"; do
  reset; cu "${c#*|}"; IN=$RL; out=$(lims)
  ok "${c%%|*}"                             'echo "$out" | grep -q "Session 44%" && echo "$out" | grep -q "Weekly 55%" && [ "$(n calls)" = 0 ] && [ ! -e $S.tried ] && [ ! -s $T/err ]'
done
reset; cu "yes aaaaaaaaaaaaaaa | head -c 2000000"; IN=$RL; s=$(date +%s%N); out=$(lims); e=$(( ($(date +%s%N) - s) / 1000000 ))
ok "2 MB of output: rate_limits, quick ($e ms)" 'echo "$out" | grep -q "Session 44%" && [ $e -lt 3000 ] && [ "$(n calls)" = 0 ]'
reset; cu 'sleep 5'; IN=$RL; s=$(date +%s%N); out=$(lims); e=$(( ($(date +%s%N) - s) / 1000000 ))
ok "hangs: cut at 1s, rate_limits ($e ms)" 'echo "$out" | grep -q "Session 44%" && [ $e -lt 2500 ] && [ "$(n calls)" = 0 ]'
reset; cu "printf '%s' '$GOOD'; sleep 8 & disown"; IN=$RL; s=$(date +%s%N); out=$(lims); e=$(( ($(date +%s%N) - s) / 1000000 ))
ok "child keeps the pipe: no hang ($e ms)" '[ $e -lt 3500 ] && [ "$(n calls)" = 0 ] && echo "$out" | grep -q "Weekly"'
reset; cu "sleep 8 </dev/null >/dev/null 2>&1 & disown; printf '%s' '$GOOD'"; s=$(date +%s%N); out=$(lims); e=$(( ($(date +%s%N) - s) / 1000000 ))
ok "detached child, output closed: numbers, quick ($e ms)" 'echo "$out" | grep -q "Session 30%" && [ $e -lt 1500 ] && [ "$(n calls)" = 0 ]'
mkdir -p $T/notimeout; for f in /usr/bin/* /bin/*; do b=${f##*/}; [ "$b" = timeout ] || [ -e $T/notimeout/$b ] || ln -s "$f" $T/notimeout/$b 2>/dev/null; done
reset; IN=$RL; XPATH=$T/bin:$T/notimeout; out=$(lims)
ok "no timeout command: rate_limits, no own fetch" 'echo "$out" | grep -q "Session 44%" && [ "$(n cu-calls)" = 0 ] && [ "$(n calls)" = 0 ]'

echo "== fallback on macOS/BSD (fake BSD stat)"
mkdir -p $T/bsd; cat > $T/bsd/stat <<'X'
#!/bin/bash
# BSD stat: -f FORMAT, no -c; %m mtime, %i inode, %z size
L=; [ "$1" = -L ] && { L=-L; shift; }
[ "$1" = -f ] || { echo "stat: illegal option -- ${1#-}" >&2; exit 1; }
fmt=$2; f=$3; [ -e "$f" ] || exit 1
o=$fmt; o=${o//%m/$(/usr/bin/stat $L -c %Y "$f")}; o=${o//%i/$(/usr/bin/stat $L -c %i "$f")}; o=${o//%z/$(/usr/bin/stat $L -c %s "$f")}
printf '%s\n' "$o"
X
chmod +x $T/bsd/stat
early() { while [ $(( $(date +%s) % 30 )) -lt 1 ] || [ $(( $(date +%s) % 30 )) -gt 6 ]; do sleep 1; done; }
reset; rm -f $CU; XPATH=$T/bsd:$T/bin:$PATH; early
for i in 1 2 3; do printf '%s' "$IN" | OSTYPE=darwin23 PATH=$XPATH bash "$SL" >/dev/null 2>$T/err; sleep 6; done
ok "darwin: 3 redraws in one window, 1 fetch" '[ "$(n calls)" = 1 ] && [ ! -s $T/err ]'
ok "darwin: store tagged with BSD stamp"   '[ "$(tr "\037" "\n" < $S | tail -1)" = "$(/usr/bin/stat -L -c %i.%s.%Y $C)" ]'
reset; rm -f $CU; XPATH=$T/bsd:$T/bin:$PATH; early
for i in 1 2 3; do printf '%s' "$IN" | OSTYPE=freebsd14.0 PATH=$XPATH bash "$SL" >/dev/null 2>&1; sleep 6; done
ok "freebsd: same"                         '[ "$(n calls)" = 1 ]'

echo "failures: $fail"
[ "$fail" = 0 ]
