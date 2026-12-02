#!/bin/bash
# Runs every test suite against the repo's scripts and checks that none of them
# touched the real setup: the status line script and settings in ~/.claude (or
# $CLAUDE_CONFIG_DIR), ~/.local/bin, claude-usage's manifest folder and the
# systemd user units. Linux. Takes
# about 4 minutes (the fallback suite waits for :00/:30 boundaries).
# Usage: tests/run-all.sh [real claude-usage release tarball]
#   (the tarball is passed on to install-test.sh; see there)
set -u
D=$(cd "$(dirname "$0")" && pwd)
CFG="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
# names, sizes and mtimes of what the suites must never change (not
# claude-usage's state folder: a live claude-usage writes it on every fetch)
fingerprint() {
  for f in "$CFG/statusline.sh" "$CFG/settings.json" "$HOME/.local/bin" "$HOME/.config/systemd/user" \
           "$HOME/.local/share/claude-usage"; do
    if [ -e "$f" ]; then find "$f" -maxdepth 2 -printf '%p %s %T@\n' 2>/dev/null | sort; else echo "absent $f"; fi
  done | md5sum
}
before=$(fingerprint)
failed=""
for t in install-test client-test context-test limits-test; do
  echo "=== $t"
  args=(); [ "$t" = install-test ] && [ -n "${1:-}" ] && args=("$D/.." "$1")
  if bash "$D/$t.sh" "${args[@]}" > "${TMPDIR:-/tmp}/statusline-$t.$$.log" 2>&1; then
    echo "passed ($(grep -c '^ok' "${TMPDIR:-/tmp}/statusline-$t.$$.log") checks)"
  else
    failed="$failed $t"; grep -v '^ok' "${TMPDIR:-/tmp}/statusline-$t.$$.log"
  fi
  rm -f "${TMPDIR:-/tmp}/statusline-$t.$$.log"
done
if [ "$(fingerprint)" != "$before" ]; then
  echo "FAIL the real setup changed during the tests"; failed="$failed real-setup"
else
  echo "real setup untouched"
fi
[ -z "$failed" ] && echo "all passed" || { echo "failed:$failed"; exit 1; }
