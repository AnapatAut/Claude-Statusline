#!/bin/bash
# Tests install.sh's claude-usage step (and uninstall.sh's note) with a fake
# download, fake claude-usage, fake curl/uname/id/getent, throwaway HOME and
# CLAUDE_CONFIG_DIR. No network. Linux. Takes about 10 seconds.
# Usage: tests/install-test.sh [repo dir] [real claude-usage release tarball]
#   With the real tarball (the pinned version, downloaded by hand), one more
#   case runs it with the real pin: the real claude-usage must then refuse the
#   throwaway HOME and change nothing.
set -u
REPO=${1:-$(cd "$(dirname "$0")/.." && pwd)} REAL_TGZ=${2:-}
PASS=0 FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/     | /'; }
has() { grep -qF -- "$2" <<< "$OUT" && ok "$1" || bad "$1" "$OUT"; }
hasnt() { grep -qF -- "$2" <<< "$OUT" && bad "$1" "$OUT" || ok "$1"; }

ROOT=$(mktemp -d)
case "$ROOT" in *[!A-Za-z0-9/._-]*) echo "temp folder $ROOT has unusual characters; set TMPDIR"; rm -rf "$ROOT"; exit 2 ;; esac
trap 'rm -rf "$ROOT"' EXIT
PIN=$(sed -n 's/^CU_VER=//p' "$REPO/install.sh")
[[ "$PIN" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || { echo "no CU_VER=X.Y.Z in $REPO/install.sh"; exit 2; }
MAJ=${BASH_REMATCH[1]} MIN=${BASH_REMATCH[2]} PAT=${BASH_REMATCH[3]}
NEWER1="$((MAJ + 1)).0.0" NEWER2="$MAJ.$MIN.$((PAT + 10))" OLDER="0.0.0"
[ "$PIN" != 0.0.0 ] || { echo "pin 0.0.0 has no older version to test"; exit 2; }
REAL_HOME_BIN_BEFORE=$(ls -la "$HOME/.local/bin" 2>/dev/null | md5sum)

# fake release
FR=$ROOT/fakerel/claude-usage-v$PIN-x86_64-linux
mkdir -p "$FR"
cat > "$FR/claude-usage" <<'EOF'
#!/bin/sh
echo "$*" >> "$T/cu-calls.log"
case "$1" in
  --version) echo "claude-usage ${FAKE_CU_VER-$PIN}" ;;
  install) [ "${2:-}" = --status ] && exit "${FAKE_STATUS_RC:-0}" ;;
esac
exit 0
EOF
cat > "$FR/install.sh" <<'EOF'
#!/bin/sh
echo "$*" > "$T/installer-args"
# order: claude-usage goes in before the script is copied and the store deleted
{ [ -e "$CLAUDE_CONFIG_DIR/statusline.sh" ] && echo script-present || echo script-absent
  [ -e "$CLAUDE_CONFIG_DIR/.statusline-limits-fetch" ] && echo store-present || echo store-absent; } > "$T/order"
mkdir -p "$HOME/.local/bin"
cp "$(dirname "$0")/claude-usage" "$HOME/.local/bin/claude-usage"
chmod +x "$HOME/.local/bin/claude-usage"
echo "fake installer ran"
exit "${FAKE_INST_RC:-0}"
EOF
chmod +x "$FR/claude-usage" "$FR/install.sh"
tar czf "$ROOT/fake.tgz" -C "$ROOT/fakerel" claude-usage-v$PIN-x86_64-linux
FAKE_SHA=$(sha256sum < "$ROOT/fake.tgz"); FAKE_SHA=${FAKE_SHA%% *}
head -c 300 /dev/urandom > "$ROOT/garbage.tgz"
GARB_SHA=$(sha256sum < "$ROOT/garbage.tgz"); GARB_SHA=${GARB_SHA%% *}

# sources: real repo files; "fake" copy pins the fake tarball's sha
mkdir -p "$ROOT/src-real" "$ROOT/src-fake" "$ROOT/src-garb"
cp "$REPO"/{install.sh,uninstall.sh,statusline.sh} "$ROOT/src-real/"
cp "$REPO"/{install.sh,uninstall.sh,statusline.sh} "$ROOT/src-fake/"
cp "$REPO"/{install.sh,uninstall.sh,statusline.sh} "$ROOT/src-garb/"
sed -i "s/^CU_SHA=.*/CU_SHA=$FAKE_SHA/" "$ROOT/src-fake/install.sh"
sed -i "s/^CU_SHA=.*/CU_SHA=$GARB_SHA/" "$ROOT/src-garb/install.sh"
grep -q "^CU_SHA=$FAKE_SHA\$" "$ROOT/src-fake/install.sh" || { echo "sed of the pin failed"; exit 1; }

# fake tools
FB=$ROOT/fakebin; mkdir -p "$FB"
cat > "$FB/curl" <<'EOF'
#!/bin/sh
echo "$*" >> "$T/curl.log"
[ "${FAKE_CURL_RC:-0}" = 0 ] || exit "$FAKE_CURL_RC"
out=""; prev=""
for a in "$@"; do [ "$prev" = -o ] && out=$a; prev=$a; done
cp "$FAKE_TGZ" "$out"
EOF
cat > "$FB/uname" <<'EOF'
#!/bin/sh
case "$1" in -s) echo "${FAKE_OS:-Linux}" ;; -m) echo "${FAKE_ARCH:-x86_64}" ;; *) exec /usr/bin/uname "$@" ;; esac
EOF
cat > "$FB/id" <<'EOF'
#!/bin/sh
[ "$1" = -u ] && [ -n "${FAKE_UID:-}" ] && { echo "$FAKE_UID"; exit 0; }
exec /usr/bin/id "$@"
EOF
cat > "$FB/getent" <<'EOF'
#!/bin/sh
echo "u:x:$2:$2::${FAKE_PWHOME:-$HOME}:/bin/bash"
EOF
chmod +x "$FB"/*

N=0
setup() {  # fresh T, HOME, CFG
  N=$((N + 1)); T=$ROOT/t$N; mkdir -p "$T/home" "$T/cfg" "$T/tmp"; export T
  unset FAKE_CU_VER FAKE_STATUS_RC FAKE_INST_RC FAKE_CURL_RC FAKE_OS FAKE_ARCH FAKE_UID FAKE_PWHOME
  export FAKE_TGZ=$ROOT/fake.tgz PIN
  SRC=$ROOT/src-fake
}
run() {  # run install.sh from $SRC with args
  OUT=$(cd "$T" && env HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" TMPDIR="$T/tmp" PATH="$FB:$PATH" \
        bash "$SRC/install.sh" "$@" 2>&1); RC=$?
}
sl_ok() {  # status line itself installed fine
  [ "$RC" = 0 ] && [ -f "$T/cfg/statusline.sh" ] && jq -e '.statusLine.command' "$T/cfg/settings.json" >/dev/null 2>&1 \
    && ok "$1: exit 0, status line installed" || bad "$1: exit 0, status line installed" "rc=$RC
$OUT"
}
nocurl() { [ ! -s "$T/curl.log" ] && ok "$1: no download" || bad "$1: no download" "$(cat "$T/curl.log")"; }
tmpclean() { [ -z "$(ls -A "$T/tmp")" ] && ok "$1: temp cleaned" || bad "$1: temp cleaned" "$(ls -A "$T/tmp")"; }
pre_install() {  # a claude-usage already at ~/.local/bin
  mkdir -p "$T/home/.local/bin"; cp "$FR/claude-usage" "$T/home/.local/bin/"; chmod +x "$T/home/.local/bin/claude-usage"
}

echo "== fresh install, success"
setup; printf 'old' > "$T/cfg/.statusline-limits-fetch"; run
sl_ok fresh
has "fresh: says installed" "claude-usage $PIN installed; the status line reads its numbers"
[ "$(cat "$T/installer-args" 2>/dev/null)" = "--no-timer" ] && ok "fresh: installer got exactly --no-timer" || bad "fresh: installer args" "$(cat "$T/installer-args" 2>&1)"
grep -qx -- "-fsSL --proto =https --max-time 120 -o $T/tmp/tmp.*/cu.tar.gz https://github.com/AnapatAut/Claude-Usage/releases/download/v$PIN/claude-usage-v$PIN-x86_64-linux.tar.gz" "$T/curl.log" \
  && ok "fresh: one https-only download of the pinned URL" || bad "fresh: curl args" "$(cat "$T/curl.log")"
[ "$(wc -l < "$T/curl.log")" = 1 ] && ok "fresh: exactly one curl call" || bad "fresh: curl calls" "$(cat "$T/curl.log")"
grep -qx "install --status" "$T/cu-calls.log" && ok "fresh: checked install --status" || bad "fresh: --status" "$(cat "$T/cu-calls.log")"
has "fresh: terms note shown" "an endpoint"
tmpclean fresh
[ "$(tr '\n' ' ' < "$T/order" 2>/dev/null)" = "script-absent store-present " ] \
  && ok "fresh: claude-usage installed before the script copy and the store deletion" || bad "fresh: order" "$(cat "$T/order" 2>&1)"
[ ! -e "$T/cfg/.statusline-limits-fetch" ] && ok "fresh: old store deleted afterwards" || bad "fresh: old store still there"

echo "== rerun after install: left alone"
OUT=$(cd "$T" && env HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" TMPDIR="$T/tmp" PATH="$FB:$PATH" bash "$SRC/install.sh" 2>&1); RC=$?
: > "$T/curl.log.2"
sl_ok rerun
has "rerun: already installed" "claude-usage $PIN already installed: left alone"
[ "$(wc -l < "$T/curl.log")" = 1 ] && ok "rerun: no second download" || bad "rerun: downloads" "$(cat "$T/curl.log")"

echo "== --no-claude-usage"
setup; run --no-claude-usage
sl_ok noflag; nocurl noflag
has "noflag: says skipped" "claude-usage: skipped (--no-claude-usage)"
[ ! -e "$T/home/.local/bin/claude-usage" ] && ok "noflag: nothing installed" || bad "noflag: nothing installed"

echo "== unknown argument"
setup; run --bogus
[ "$RC" = 2 ] && [ ! -e "$T/cfg/statusline.sh" ] && ok "badarg: exit 2, nothing installed" || bad "badarg" "rc=$RC $OUT"
nocurl badarg

for vv in "$PIN:already installed: left alone" "$NEWER1:claude-usage $NEWER1 already installed" "$NEWER2:claude-usage $NEWER2 already installed" "$OLDER:tested with $PIN" "$OLDER:To upgrade"; do
  ver=${vv%%:*} msg=${vv#*:}
  echo "== already installed $ver"
  setup; pre_install; export FAKE_CU_VER=$ver; run
  sl_ok "have-$ver"; nocurl "have-$ver"; has "have-$ver: message" "$msg"
  grep -q '^install --no-timer\|^install$' "$T/cu-calls.log" && bad "have-$ver: install ran" || ok "have-$ver: no install run"
done
grep -qF "sha256 $(grep '^CU_SHA=' "$SRC/install.sh" | cut -d= -f2)" <<< "$OUT" && ok "older: hint names the pinned sha" || bad "older: hint sha" "$OUT"

echo "== already installed, --status reports a problem"
setup; pre_install; export FAKE_STATUS_RC=4; run
sl_ok status4; nocurl status4; has "status4: problem named" "it reports a problem"

echo "== installed but a symlink / not executable / a folder / no version"
setup; mkdir -p "$T/home/.local/bin" "$T/x"; cp "$FR/claude-usage" "$T/x/cu"; ln -s "$T/x/cu" "$T/home/.local/bin/claude-usage"; run
sl_ok symlink; nocurl symlink; has "symlink: message" "not a regular executable file"
[ ! -s "$T/cu-calls.log" ] && ok "symlink: never ran it" || bad "symlink: ran it"
setup; pre_install; chmod -x "$T/home/.local/bin/claude-usage"; run
sl_ok noexec; nocurl noexec; has "noexec: message" "not a regular executable file"
setup; mkdir -p "$T/home/.local/bin/claude-usage"; run
sl_ok folder; nocurl folder; has "folder: message" "not a regular executable file"
for gv in "" "1.2" "$PIN-rc1" "x.y.z" ".1.4" "1.2.3.4" "$PIN extra"; do
  setup; pre_install; export FAKE_CU_VER="$gv"; run
  sl_ok "ver '$gv'"; nocurl "ver '$gv'"; has "ver '$gv': message" "gave no version this script can read"
done

echo "== platform, root, HOME"
setup; export FAKE_OS=Darwin; run
sl_ok darwin; nocurl darwin; has "darwin: message" "Linux x86_64 only, this is Darwin"
setup; export FAKE_ARCH=aarch64; run
sl_ok arm; nocurl arm; has "arm: message" "this is Linux aarch64"
setup; export FAKE_UID=0; run
sl_ok root; nocurl root; has "root: message" "never as root"
setup; export FAKE_PWHOME=/home/someoneelse; run
sl_ok home; nocurl home; has "home: message" "not your home /home/someoneelse"

echo "== missing tools"
for miss in sha256sum tar awk; do
  setup
  RB=$T/rbin; mkdir -p "$RB"
  for c in bash sh jq cmp cp mkdir chmod rm mktemp mv date dirname readlink cut head awk sha256sum tar gzip grep sed env cat timeout ls; do
    [ "$c" = "$miss" ] && continue
    p=$(command -v "$c") && ln -s "$p" "$RB/$c"
  done
  for c in curl uname id getent; do ln -s "$FB/$c" "$RB/$c"; done
  OUT=$(cd "$T" && env HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" TMPDIR="$T/tmp" PATH="$RB" "$RB/bash" "$SRC/install.sh" 2>&1); RC=$?
  sl_ok "no-$miss"; nocurl "no-$miss"; has "no-$miss: message" "($miss is missing)"
done

echo "== download fails, sha mismatch, bad archive"
setup; export FAKE_CURL_RC=22; run
sl_ok dlfail; has "dlfail: message" "download failed"; tmpclean dlfail
[ ! -e "$T/home/.local/bin/claude-usage" ] && ok "dlfail: nothing installed" || bad "dlfail: nothing installed"
setup; export FAKE_TGZ=$ROOT/garbage.tgz; run
sl_ok shamis; has "shamis: message" "NOT installed: the download doesn't match the pinned sha256"; tmpclean shamis
[ ! -e "$T/installer-args" ] && ok "shamis: installer never ran" || bad "shamis: installer ran"
setup; SRC=$ROOT/src-garb; export FAKE_TGZ=$ROOT/garbage.tgz; run
sl_ok badtar; has "badtar: message" "didn't unpack as expected"; tmpclean badtar

echo "== installer exit codes"
setup; export FAKE_INST_RC=1; run
sl_ok inst1; has "inst1: refused" "it refused and changed nothing"; tmpclean inst1
setup; export FAKE_INST_RC=3; run
sl_ok inst3; has "inst3: part-way" "stopped part-way"
kept=$(grep -o "sh $T/tmp/[^ ]*/install.sh --no-timer" <<< "$OUT" | awk '{print $2}')
[ -n "$kept" ] && [ -f "$kept" ] && ok "inst3: printed command's folder kept" || bad "inst3: folder kept" "$OUT"
setup; export FAKE_INST_RC=7; run
sl_ok inst7; has "inst7: failed" "install failed (exit 7"; tmpclean inst7
setup; export FAKE_STATUS_RC=4; run
sl_ok inst0s4; has "inst0s4: problem" "installed, but it reports a problem"

echo "== real release tarball, real pin (throwaway HOME: real claude-usage must refuse)"
if [ -z "$REAL_TGZ" ]; then echo "skip (no real tarball given)"; else
setup; SRC=$ROOT/src-real; export FAKE_TGZ=$REAL_TGZ; run
sl_ok real
hasnt "real: sha matched the real pin" "doesn't match the pinned sha256"
has "real: refused, changed nothing" "it refused and changed nothing"
[ ! -e "$T/home/.local/bin/claude-usage" ] && ok "real: nothing in the throwaway home" || bad "real: throwaway home" "$(ls -la "$T/home/.local/bin")"
tmpclean real
[ "$(ls -la "$HOME/.local/bin" 2>/dev/null | md5sum)" = "$REAL_HOME_BIN_BEFORE" ] && ok "real: real ~/.local/bin unchanged" || bad "real: real ~/.local/bin changed"
fi

echo "== uninstall"
setup; run
OUT=$(cd "$T" && env HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" PATH="$FB:$PATH" bash "$SRC/uninstall.sh" 2>&1); RC=$?
[ "$RC" = 0 ] && [ ! -e "$T/cfg/statusline.sh" ] && ok "uninstall: status line removed" || bad "uninstall" "$OUT"
[ -x "$T/home/.local/bin/claude-usage" ] && ok "uninstall: claude-usage kept" || bad "uninstall: claude-usage kept"
has "uninstall: says how to remove" "claude-usage uninstall"
setup; run --no-claude-usage
OUT=$(cd "$T" && env HOME="$T/home" CLAUDE_CONFIG_DIR="$T/cfg" PATH="$FB:$PATH" bash "$SRC/uninstall.sh" 2>&1)
hasnt "uninstall without it: no note" "claude-usage"

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
