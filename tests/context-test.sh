#!/bin/bash
# shellcheck disable=SC2034  # variables set here are read inside the checks ok() evals
# Tests for the context badge's cleared-token rule (rule 5 in MAINTAINING.md):
# a one-line transcript whose assistant line carries context_management, fed
# to statusline.sh with a 1M window, so the threshold is 967k and every 9670
# tokens is 1%. Throwaway CLAUDE_CONFIG_DIR and HOME, fake curl, no token.
# Usage: tests/context-test.sh [statusline.sh]   (default: the repo's)
SL=${1:-$(cd "$(dirname "$0")/.." && pwd)/statusline.sh}
T=$(mktemp -d); fail=0
case "$T" in *[!A-Za-z0-9/._-]*) echo "temp folder $T has unusual characters; set TMPDIR"; rm -rf "$T"; exit 2 ;; esac
trap 'rm -rf "$T"' EXIT
export CLAUDE_CONFIG_DIR=$T/cfg HOME=$T/home; mkdir -p $T/cfg $T/home $T/bin $T/proj
unset CLAUDE_CODE_AUTO_COMPACT_WINDOW CLAUDE_AUTOCOMPACT_PCT_OVERRIDE CLAUDE_CODE_MAX_OUTPUT_TOKENS DISABLE_AUTO_COMPACT DISABLE_COMPACT
printf '#!/bin/sh\necho x >> "%s/calls"; exit 1\n' "$T" > $T/bin/curl; chmod +x $T/bin/curl
TP=$T/t.jsonl
U=9670   # 1% of the 967k threshold
# anchor usage (U tokens) plus this context_management object (JSON) on one line
line() {
  jq -nc --argjson u $U --argjson cm "$1" '{type:"assistant",uuid:"a1",message:{id:"msg_1",model:"claude-opus-5-5",
    role:"assistant",stop_reason:"end_turn",content:[],usage:{input_tokens:0,output_tokens:0,
    cache_creation_input_tokens:0,cache_read_input_tokens:$u}}} | if $cm == null then . else .message.context_management = $cm end' > $TP
}
pct() {
  jq -nc --arg tp "$TP" --arg d "$T/proj" --argjson u $U '{model:{id:"claude-opus-5-5",display_name:"Opus 5.5"},
    context_window:{context_window_size:1000000,current_usage:{input_tokens:0,output_tokens:0,
    cache_creation_input_tokens:0,cache_read_input_tokens:$u}},transcript_path:$tp,cwd:$d,workspace:{project_dir:$d}}' \
  | PATH=$T/bin:$PATH bash "$SL" 2>/dev/null | head -1 | sed 's/\x1b\[[0-9;]*m//g' | grep -o 'Ctx [0-9]*%' | tr -cd '0-9'
}
ok() { if eval "$2"; then echo "ok    $1"; else fail=$((fail+1)); echo "FAIL  $1   [$2]  out=[$out]"; fi; }
E() { printf '{"type":"clear_tool_uses_20250919","cleared_input_tokens":%s,"cleared_tool_uses":1}' "$1"; }
x() { echo $(( $1 * U )); }   # n% in tokens

echo "== cleared tokens"
line null; out=$(pct)
ok "no context_management: anchor only (1%)"           '[ "$out" = 1 ]'
line '{"applied_edits":[]}'; out=$(pct)
ok "no edits: 1%"                                        '[ "$out" = 1 ]'
line "{\"applied_edits\":[$(E "$(x 4)"),$(E "$(x 5)")]}"; out=$(pct)
ok "server sum added back (1+4+5 = 10%)"                 '[ "$out" = 10 ]'
line "{\"applied_edits\":[$(E "$(x 9)")],\"client_estimated_cleared_input_tokens\":$(x 3)}"; out=$(pct)
ok "capped at the client estimate (1+3 = 4%)"            '[ "$out" = 4 ]'
line "{\"applied_edits\":[$(E "$(x 2)")],\"client_estimated_cleared_input_tokens\":$(x 7)}"; out=$(pct)
ok "estimate above the sum: the sum (1+2 = 3%)"          '[ "$out" = 3 ]'
line "{\"applied_edits\":[$(E "$(x 2)")],\"client_estimated_cleared_input_tokens\":$(x 7),\"client_estimate_measured_from_prompts\":true}"; out=$(pct)
ok "measured estimate: uncapped (1+7 = 8%)"              '[ "$out" = 8 ]'
line "{\"applied_edits\":[],\"client_estimated_cleared_input_tokens\":$(x 7),\"client_estimate_measured_from_prompts\":true}"; out=$(pct)
ok "measured estimate, no server edits: 0 (1%)"          '[ "$out" = 1 ]'
line "{\"applied_edits\":[$(E "$(x 2)")],\"client_estimated_cleared_input_tokens\":$(x 7),\"client_estimate_measured_from_prompts\":\"true\"}"; out=$(pct)
ok "measured flag must be boolean true (3%)"             '[ "$out" = 3 ]'
line "{\"applied_edits\":[],\"client_cut_tool_uses\":3,\"client_estimated_cleared_input_tokens\":$(x 6)}"; out=$(pct)
ok "client cut: its estimate, no edits needed (7%)"      '[ "$out" = 7 ]'
line "{\"client_cut_tool_uses\":3,\"client_estimated_cleared_input_tokens\":$(x 6)}"; out=$(pct)
ok "client cut, no applied_edits key (7%)"               '[ "$out" = 7 ]'
line "{\"applied_edits\":[$(E "$(x 9)")],\"client_cut_tool_uses\":2,\"client_estimated_cleared_input_tokens\":$(x 2)}"; out=$(pct)
ok "client cut wins over server edits (3%)"              '[ "$out" = 3 ]'
line "{\"applied_edits\":[$(E "$(x 9)")],\"client_cut_tool_uses\":2}"; out=$(pct)
ok "client cut without an estimate: 0 (1%)"              '[ "$out" = 1 ]'
line "{\"applied_edits\":[$(E "$(x 4)")],\"client_cut_tool_uses\":0,\"client_estimated_cleared_input_tokens\":$(x 2)}"; out=$(pct)
ok "client cut 0: the normal rule (1+2 = 3%)"            '[ "$out" = 3 ]'
line "{\"applied_edits\":[$(E "$(x 4)")],\"client_cut_tool_uses\":-1,\"client_estimated_cleared_input_tokens\":$(x 2)}"; out=$(pct)
ok "client cut negative: the normal rule (3%)"           '[ "$out" = 3 ]'
line "{\"applied_edits\":[$(E "$(x 4)")],\"client_cut_tool_uses\":\"3\",\"client_estimated_cleared_input_tokens\":$(x 2)}"; out=$(pct)
ok "client cut as a string: the normal rule (3%)"        '[ "$out" = 3 ]'
line "{\"client_cut_tool_uses\":3,\"client_estimated_cleared_input_tokens\":-5}"; out=$(pct)
ok "client cut, negative estimate: 0 (1%)"               '[ "$out" = 1 ]'
line "{\"applied_edits\":[$(E -100),$(E '"x"'),{\"type\":\"other\",\"cleared_input_tokens\":$(x 50)},$(E "$(x 2)")]}"; out=$(pct)
ok "bad and foreign edits ignored (1+2 = 3%)"            '[ "$out" = 3 ]'
line "{\"applied_edits\":{\"a\":1},\"client_estimated_cleared_input_tokens\":$(x 2)}"; out=$(pct)
ok "applied_edits not a list: 0 (1%)"                    '[ "$out" = 1 ]'
line "{\"applied_edits\":[$(E "$(x 4)")],\"client_estimated_cleared_input_tokens\":-1}"; out=$(pct)
ok "negative estimate: no cap (1+4 = 5%)"                '[ "$out" = 5 ]'
line "{\"client_cut_tool_uses\":3,\"client_estimated_cleared_input_tokens\":1e300}"; out=$(pct)
ok "absurd estimate: badge stays sane (1%)"              '[ "$out" = 1 ]'
ok "no curl ran"                                         '[ ! -f $T/calls ]'

if [ "$fail" = 0 ]; then echo "passed ($(grep -c '^ok ' "$0") checks)"; else echo "$fail FAILED"; fi
[ "$fail" = 0 ]
