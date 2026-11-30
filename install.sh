#!/bin/bash
# Installs the custom Claude Code statusline on this machine:
#   - copies statusline.sh into ~/.claude (or $CLAUDE_CONFIG_DIR)
#   - merges the statusLine setting into settings.json, preserving everything else
#   - removes the caveman stats Stop hook older versions wired (caveman 4
#     dropped its savings estimate, so the badge shows the mode only)
#   - installs claude-usage (Linux x86_64), the one usage fetcher the status
#     line then reads from, unless it is already there or --no-claude-usage
#
# Usage: ./install.sh [--no-claude-usage]
set -euo pipefail

WITH_CU=1
for arg in "$@"; do
  case "$arg" in
    --no-claude-usage) WITH_CU=0 ;;
    *) echo "usage: ./install.sh [--no-claude-usage]"; exit 2 ;;
  esac
done

for dep in jq curl; do
  command -v "$dep" >/dev/null || { echo "error: '$dep' is required (apt install $dep)"; exit 1; }
done

CFG="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SRCDIR="$(cd "$(dirname "$0")" && pwd)"
SRC="$SRCDIR/statusline.sh"
SETTINGS="$CFG/settings.json"

# settings.json may be a symlink (GNU stow, chezmoi, Nix home-manager): edit the
# file it points to, so the link survives. Plain readlink, one hop at a time
# (macOS before 12.3 has no readlink -f).
SETTINGS_W="$SETTINGS"; hops=0
while [ -L "$SETTINGS_W" ] && [ "$hops" -lt 40 ]; do
  t=$(readlink "$SETTINGS_W")
  case "$t" in /*) SETTINGS_W="$t" ;; *) SETTINGS_W="$(dirname "$SETTINGS_W")/$t" ;; esac
  hops=$((hops + 1))
done
if [ -L "$SETTINGS_W" ]; then echo "error: $SETTINGS is a symlink loop"; exit 1; fi
CMD="bash \"$CFG/statusline.sh\""
# A read-only target (the Nix store) can't be edited here. If it already has our
# statusLine (and not the old Stop hook), only the script needs copying;
# otherwise stop before changing anything.
SETTINGS_RO=0
if { [ -e "$SETTINGS_W" ] && [ ! -w "$SETTINGS_W" ]; } || { [ -d "$(dirname "$SETTINGS_W")" ] && [ ! -w "$(dirname "$SETTINGS_W")" ]; }; then
  if [ -f "$SETTINGS_W" ] && jq -e --arg cmd "$CMD" '.statusLine.command == $cmd
       and ([.hooks.Stop[]?.hooks[]?.command // empty] | any(contains("caveman-stats-refresh.sh")) | not)' "$SETTINGS_W" >/dev/null 2>&1; then
    SETTINGS_RO=1
  else
    echo "error: can't edit $SETTINGS_W: read-only (managed by Nix home-manager or"
    echo "  similar?). Set this in the settings source instead, then rerun:"
    jq -nc --arg cmd "$CMD" '{statusLine: {type: "command", command: $cmd, refreshInterval: 5}}' | sed 's/^/  /'
    echo "  (and drop any Stop hook entry that runs caveman-stats-refresh.sh)"
    exit 1
  fi
fi

# claude-usage (https://github.com/AnapatAut/Claude-Usage): one usage fetcher
# for every tool on the machine. With it, the status line reads its numbers
# instead of fetching by itself (two fetchers on one account draw HTTP 429s).
# Pinned to the version this release was tested with; the check is the release
# tarball's sha256 (MAINTAINING.md: bumping the pin). Nothing here can fail the
# status line install: every problem is a message, and without claude-usage the
# status line keeps its own fetch.
# It runs before the script is replaced and the old store deleted: with no
# store, a status line without claude-usage fetches at once, and claude-usage's
# first fetch a second later then draws a 429. Installed first, the new script
# is already a claude-usage client when the store goes. Nothing above this
# changed anything yet; the settings checks that can stop install ran first.
CU_VER=0.1.4
CU_SHA=cfbd6c657478939c8bfc53d12975dd86215fe9cf9e1e40d9025fc5a83cdd4507
CU_NAME="claude-usage-v$CU_VER-x86_64-linux"
CU_URL="https://github.com/AnapatAut/Claude-Usage/releases/download/v$CU_VER/$CU_NAME.tar.gz"
CU_BIN="$HOME/.local/bin/claude-usage"
CU_TMP=""
trap '[ -z "$CU_TMP" ] || rm -rf "$CU_TMP"' EXIT

_cu_older() {  # X.Y.Z $1 older than $2?
  awk -v a="$1" -v b="$2" 'BEGIN { split(a, x, "."); split(b, y, ".")
    for (i = 1; i <= 3; i++) { if (x[i] + 0 < y[i] + 0) exit 0; if (x[i] + 0 > y[i] + 0) exit 1 }
    exit 1 }'
}
_cu_own() { echo "  the status line fetches usage itself, as before"; }

# Called as "_cu_install || true", so set -e is off inside: every step checks
# its own result.
_cu_install() {
  if [ "$WITH_CU" = 0 ]; then
    echo "claude-usage: skipped (--no-claude-usage)"; _cu_own; return 0
  fi
  if [ -e "$CU_BIN" ] || [ -L "$CU_BIN" ]; then
    if [ -L "$CU_BIN" ] || [ ! -f "$CU_BIN" ] || [ ! -x "$CU_BIN" ]; then
      echo "claude-usage: $CU_BIN is not a regular executable file (a symlink?): left alone,"
      echo "  and the status line doesn't use it; it fetches usage itself"
      return 0
    fi
    local v to=""
    command -v timeout >/dev/null 2>&1 && to="timeout 5"
    v=$($to "$CU_BIN" --version </dev/null 2>/dev/null | head -n 1)
    v=${v#claude-usage }
    if ! [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      echo "claude-usage: $CU_BIN gave no version this script can read: left alone"; return 0
    fi
    if _cu_older "$v" "$CU_VER"; then
      echo "claude-usage $v found, left alone; this status line was tested with $CU_VER."
      echo "  To upgrade (keeps your timer choice): download $CU_URL"
      echo "  (sha256 $CU_SHA), unpack it, run its ./install.sh"
    else
      echo "claude-usage $v already installed: left alone"
    fi
    if ! $to "$CU_BIN" install --status </dev/null >/dev/null 2>&1; then
      echo "  it reports a problem: run 'claude-usage install --status'"
    fi
    return 0
  fi
  if [ "$(uname -s)" != Linux ] || [ "$(uname -m)" != x86_64 ]; then
    echo "claude-usage: not installed (it runs on Linux x86_64 only, this is $(uname -s) $(uname -m))"
    _cu_own; return 0
  fi
  if [ "$(id -u)" = 0 ]; then
    echo "claude-usage: not installed (it installs per user, never as root; rerun ./install.sh as yourself)"
    _cu_own; return 0
  fi
  local pw=""
  command -v getent >/dev/null 2>&1 && pw=$(getent passwd "$(id -u)" | cut -d: -f6)
  if [ -n "$pw" ] && [ "$pw" != "$HOME" ]; then
    echo "claude-usage: not installed (HOME is $HOME, not your home $pw; it installs only into your own home)"
    _cu_own; return 0
  fi
  local c
  for c in sha256sum awk tar; do
    if ! command -v "$c" >/dev/null 2>&1; then
      echo "claude-usage: not installed ($c is missing)"; _cu_own; return 0
    fi
  done

  echo "claude-usage $CU_VER: installing (./install.sh --no-claude-usage skips this)"
  echo "  It calls api.anthropic.com/api/oauth/usage with your Claude Code login: an endpoint"
  echo "  Anthropic doesn't document for other programs. Its README explains what that means"
  echo "  (https://github.com/AnapatAut/Claude-Usage#before-you-use-it)."
  echo "  Without a timer: it fetches only while a status line asks, at most once per 30 s."
  CU_TMP=$(mktemp -d) || { echo "claude-usage: not installed (no temp folder)"; _cu_own; return 0; }
  if ! curl -fsSL --proto '=https' --max-time 120 -o "$CU_TMP/cu.tar.gz" "$CU_URL"; then
    echo "claude-usage: not installed (download failed: $CU_URL)"; _cu_own; return 0
  fi
  local got
  got=$(sha256sum < "$CU_TMP/cu.tar.gz") && got=${got%% *}
  if [ "$got" != "$CU_SHA" ]; then
    echo "claude-usage: NOT installed: the download doesn't match the pinned sha256"
    echo "  expected $CU_SHA"
    echo "  got      $got"
    _cu_own; return 0
  fi
  if ! tar xzf "$CU_TMP/cu.tar.gz" -C "$CU_TMP" || [ ! -f "$CU_TMP/$CU_NAME/install.sh" ]; then
    echo "claude-usage: not installed (the download didn't unpack as expected)"; _cu_own; return 0
  fi
  local rc=0
  sh "$CU_TMP/$CU_NAME/install.sh" --no-timer </dev/null || rc=$?
  case "$rc" in
    0)
      if "$CU_BIN" install --status </dev/null >/dev/null 2>&1; then
        echo "claude-usage $CU_VER installed; the status line reads its numbers from now on"
      else
        echo "claude-usage $CU_VER installed, but it reports a problem: run 'claude-usage install --status'"
      fi ;;
    3)
      echo "claude-usage: stopped part-way (its message is above). To finish, run:"
      echo "  sh $CU_TMP/$CU_NAME/install.sh --no-timer"
      CU_TMP="" ;;  # keep the unpacked release for that command
    1)
      echo "claude-usage: not installed (it refused and changed nothing; its message is above)"
      _cu_own ;;
    *)
      echo "claude-usage: install failed (exit $rc; its message is above)"
      _cu_own ;;
  esac
  return 0
}
_cu_install || true
echo

mkdir -p "$CFG"
# never silently clobber a pre-existing, different statusline script
if [ -f "$CFG/statusline.sh" ] && ! cmp -s "$SRC" "$CFG/statusline.sh"; then
  bak="$CFG/statusline.sh.pre-install.$(date +%s)"
  cp "$CFG/statusline.sh" "$bak"
  echo "existing statusline.sh backed up to $bak"
fi
cp "$SRC" "$CFG/statusline.sh"
chmod +x "$CFG/statusline.sh"

# drop any limits store from a prior version: older builds used a tab-separated
# format that the current 0x1f-separated parser would misread once (garbage
# Session%/Weekly% on the first render) before the next 30s fetch overwrites it.
# Removing it forces a clean refetch in the new format.
rm -rf "$CFG/.statusline-limits-fetch" "$CFG/.statusline-limits-fetch.lock" \
  "$CFG/.statusline-limits-fetch.tried" 2>/dev/null || true

if [ "$SETTINGS_RO" = 0 ]; then
  [ -f "$SETTINGS_W" ] || echo '{}' > "$SETTINGS_W"
  tmp=$(mktemp "$SETTINGS_W.XXXXXX")
  jq --arg cmd "$CMD" '.statusLine = {type: "command", command: $cmd, refreshInterval: 5}' \
     "$SETTINGS_W" > "$tmp" && mv "$tmp" "$SETTINGS_W" || { rm -f "$tmp"; exit 1; }
fi

# Older versions wired a Stop hook to refresh caveman's savings estimate for the
# badge. Caveman 4 dropped that estimate, so unwire our entry (only ours: its
# command names caveman-stats-refresh.sh) and delete our bundled script.
# Caveman's own hook files in hooks/ are left alone.
if [ "$SETTINGS_RO" = 0 ] && jq -e '[.hooks.Stop[]?.hooks[]?.command // empty] | any(contains("caveman-stats-refresh.sh"))' "$SETTINGS_W" >/dev/null 2>&1; then
  tmp=$(mktemp "$SETTINGS_W.XXXXXX")
  jq '
    .hooks.Stop = [.hooks.Stop[] | select(([.hooks[]?.command // empty] | any(contains("caveman-stats-refresh.sh"))) | not)]
    | if .hooks.Stop == [] then del(.hooks.Stop) else . end
    | if .hooks == {} then del(.hooks) else . end
  ' "$SETTINGS_W" > "$tmp" && mv "$tmp" "$SETTINGS_W" || { rm -f "$tmp"; exit 1; }
  echo "removed the old caveman stats Stop hook (no longer needed)"
fi
rm -f "$CFG/hooks/caveman-stats-refresh.sh"

echo "Installed. Statusline active in new Claude Code sessions."
echo "  script:   $CFG/statusline.sh"
if [ "$SETTINGS_RO" = 1 ]; then
  echo "  settings: $SETTINGS (read-only, already set up; not changed)"
else
  echo "  settings: $SETTINGS (statusLine key merged; nothing else changed except the old caveman Stop hook, if one was there)"
fi
