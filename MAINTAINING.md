# Maintaining

Notes for keeping the statusline accurate as Claude Code and the plugins it
reads change. Last full check: Claude Code 2.1.317, caveman 4.0.1
(2026-11-03). Rules re-read against 2.1.333 (2026-12-02), without a
reference port: rule 5 updated, the rest unchanged; see "Not mirrored".

## After a Claude Code update

The context badge copies Claude Code's own compaction trigger, so an update
can move it. Re-check when any of these happen:

- compaction fires while the badge is clearly below 100%, or the badge sits
  at 100% and nothing compacts;
- `/context` shows a different auto-compact buffer or window than the badge;
- the badge disappears (statusline JSON shape changed).

### Where to look

The CLI is a single binary (`~/.local/share/claude/versions/<version>`).
`strings -n 20` on it gives the bundled JavaScript. Minified function names
change every release, so search for stable strings and read the code around
them:

| What | Search for |
|---|---|
| Statusline JSON (`context_window`) | `context_window_size:` |
| Trigger: count compared to the threshold | `autocompact: tokens=` |
| Cleared tokens, `usage.iterations` | `clear_tool_uses_20250919` |
| Anchor walk, `compact_boundary` stop | the function next to the cleared-tokens code that returns `anchorIndex` |
| Per-block estimate (images 2000, JSON docs 2) | `"jsonl"` near `tool_result` / `redacted_thinking` |
| 4-chars-per-token models | `"claude-sonnet-4-6"` in a `new Set([` |
| Threshold (13000 buffer, 20000 output cap) | `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE` and `-13000` |
| Window resolution order | `CLAUDE_CODE_AUTO_COMPACT_WINDOW` near `source:"settings"` |
| Settings merge (`modelSettings`) | `autoCompactWindow` near `byModel` |

Some names repeat across bundle chunks; use the definition closest to the
code you came from.

### What to compare

Each of these is described in the header comment of the context block in
`statusline.sh`; check that the bundle still does the same:

1. Trigger = anchor tokens + estimate of lines after the anchor + cleared
   tokens.
2. Anchor: last assistant line with real, non-zero usage (skips
   `<synthetic>`, interrupt/rejection stubs, unmetered); a
   `compact_boundary` gives 0; rewinds to the first line of the same
   `message.id`.
3. Anchor tokens: input + cache creation + cache read + output, from the
   last valid `usage.iterations` entry when present.
4. Estimator: chars / 3 (4 for the older-model set), images and documents
   2000, JSON text documents 2, `tool_use` as name + JSON input.
5. Cleared tokens: sum of `clear_tool_uses_20250919` edits, capped at
   `client_estimated_cleared_input_tokens`; that estimate alone, uncapped,
   when `client_cut_tool_uses` > 0 (no edits needed) or when
   `client_estimate_measured_from_prompts` is `true` and the sum is > 0
   (2.1.333).
6. Threshold: `min(window, autoCompactWindow) - min(max output, 20000) -
   13000`; percent override as `min(floor(window * pct / 100), window -
   13000)`.
7. Window: env, then settings (user < project < local < managed; a
   top-level value resets lower per-model entries), then the model default.

### Not mirrored (known gaps, 2.1.333)

- Cleared tokens come from the last assistant line with real usage, walking
  past other `message.id`s; the badge looks only inside the anchor's.
- Estimator extras: images in a message's `taskDelivery` (2000 each), a
  compact summary's `earlierMessages` text, attachments rendered before
  counting, PDF reads (3000 per page). None seen in local transcripts.
- An estimator by character kind behind a feature flag (off by default).
- A resumed session loaded above half its threshold gets a raised window
  (about twice the loaded tokens + 33k, capped at the model window) when the
  window comes from user settings: the badge sits at 100% meanwhile.
- Server, experiment and model-default windows behind `"auto"`, and the rule
  that puts off compaction when no prompt came since the last summary.

### Testing a change

- Write a reference port of the trigger (the version under test, read
  straight from the bundle) and compare its anchor / pending / cleared
  numbers with the statusline's transcript scan on every local transcript.
  A transcript that a live session is writing can differ between the two
  runs; re-check it on a copy.
- Small JSONL fixtures for each rule (cap, negative values, zero-usage
  iterations, boundary, sidechain lines) catch regressions the real
  transcripts never hit. `tests/context-test.sh` holds them for rule 5.
- Feed the statusline crafted stdin JSON with a throwaway
  `CLAUDE_CONFIG_DIR` and `HOME`, so real settings never leak into the
  result.

## Plugin badges

- **caveman** — mode per session in
  `~/.claude/.caveman-sessions/<session_id>.mode`, else
  `~/.claude/.caveman-active`. If the badge disappears after a caveman
  update, compare the mode names with caveman's own statusline script
  (`src/hooks/caveman-statusline.sh` in the plugin) and `VALID_MODES` in
  `src/hooks/caveman-config.js`.
- **ponytail** — mode in `~/.claude/.ponytail-active`.
- Both badges also require the plugin to be enabled in `enabledPlugins`.

## Usage limits

- Two sources, never both fetching (the endpoint answers a second caller with
  HTTP 429):
  - **claude-usage installed** (`~/.local/bin/claude-usage`, regular file, not
    a symlink, executable; never from `PATH`): the status line is its client.
    Contract (`claude-usage get`, schema 0 = draft, 1 = frozen): one JSON
    object `{schema, fetched_at, error, windows: {five_hour, seven_day}}`,
    each window `{pct, resets_at}` or `null`, times in Unix seconds, `pct` as
    the endpoint sent it (can exceed 100). Rules kept in `statusline.sh`:
    unknown schema or unusable output shows `rate_limits` only, never a fetch
    of our own; a `null` window or one whose `resets_at` has come takes the
    `rate_limits` window; `fetched_at` older than 300 s dims the percentage;
    the call is bounded twice (`timeout 1`, and `read -t 2` in case a child of
    claude-usage keeps the pipe open). When claude-usage changes its schema,
    re-read its README before accepting the new number.
  - **claude-usage missing** (always on macOS): our own fetch, below.
  - `install.sh` installs claude-usage (Linux x86_64, not as root, `HOME` =
    the passwd home), pinned: `CU_VER` and `CU_SHA`, the sha256 of the release
    tarball (the release's only asset; its `SHA256SUMS` sits inside and only
    shows the files arrived whole). A fresh install gets `--no-timer`; an
    existing one is left alone, so its owner's timer choice stays. Exit codes
    of claude-usage's `install.sh`: 1 refused or its own check failed, nothing
    changed; 2 usage; 3 stopped part-way (rerun the same command). After it,
    `claude-usage install --status`: 0 healthy, 1 not installed, 4 problems.
    Nothing in that step may fail the status line install. It runs before the
    script is copied and the old store deleted: with no store, a status line
    without claude-usage fetches at once, and claude-usage's first fetch a
    second later draws a 429 (seen on the first live install).
- Source of our own fetch: `GET https://api.anthropic.com/api/oauth/usage`
  with the OAuth token, at most once per 30 s across all sessions. If it can't
  be reached, the badge uses the `rate_limits` Claude Code sends to the
  statusline.
- A window the account doesn't report (`null`) is hidden: some accounts
  have only a weekly limit, some both, API-key setups none.
- Polling the endpoint by hand while sessions are open quickly returns
  HTTP 429; the badge then keeps its last stored numbers.
- Every attempt, failed or not, stamps `.statusline-limits-fetch.tried`, and the
  next fetch waits for the next :00/:30 boundary after the newer of that and the
  store. Never let a failure leave the timing unchanged: every redraw of every
  session would retry.
- The token must never appear on a command line (`ps` shows it to every local
  user): pass it to `curl` on stdin with `-H @-`.
- Account switches: the store's 5th field and the `.tried` marker hold a stamp
  of `.credentials.json` (inode, size, mtime: in ns on Linux, in seconds on
  macOS/BSD; digits and dots only, taken before the token is read). Show
  stored numbers only when their stamp matches the file now; fetch once at
  once when the stamp differs from the last attempt's. Compare for "different", not "newer": a swap tool using `cp -p`
  restores an older mtime.
- File times in the fallback come from `stat -c` (GNU) or `stat -f` (macOS,
  BSD), picked from `$OSTYPE`. A stat that fails reads as "never fetched" and
  makes every redraw fetch, so test both forms after touching that code.
- Tests in `tests/` (Linux; not in the release tarball): `limits-test.sh`, the
  fallback suite (fake `curl`, throwaway `CLAUDE_CONFIG_DIR` and `HOME`), and
  `client-test.sh`, the client suite (fake `claude-usage` for every answer
  shape, plus a fake BSD `stat` for the macOS path). A client test must also
  show that no `curl` runs and no store is written.
- `tests/install-test.sh`: a fake release tarball with the
  pin swapped for its sha256, fake `curl`, `uname`, `id` and `getent`, and a
  throwaway `HOME`. Every case must end with exit 0 and the status line
  installed. One case uses the real pinned tarball with the real pin: the real
  claude-usage then refuses the throwaway `HOME`, changing nothing.
- `tests/run-all.sh [real claude-usage tarball]` runs all four (about 4
  minutes) and fails if the real status line, settings, `~/.local/bin`,
  claude-usage's manifest folder or the systemd user units changed meanwhile
  (not its state folder, which a live claude-usage writes on every fetch). Fake tokens only;
  no network.

## Releasing

1. claude-usage pin: if a newer claude-usage release should ship, test the
   client against it, then set `CU_VER` and `CU_SHA` in `install.sh`. Take the
   sha256 from a fresh download, and check its attestation with
   `gh attestation verify <tarball> --repo AnapatAut/Claude-Usage` (needs a
   `gh` newer than Ubuntu's 2.45; an API lookup that an attestation exists is
   not a verification). Run `tests/run-all.sh <that tarball>`.
2. `tests/run-all.sh` passes.
3. Rename the CHANGELOG `Unreleased` heading to `vX.Y.Z — YYYY-MM-DD — <title>`.
4. Commit, then `git tag -a vX.Y.Z -m "..."` and push `main` and the tag.
5. `./make-tarball.sh`, then check it:
   - `tar tvzf claude-statusline.tar.gz` shows owner `0/0`, and the scripts
     have the execute bit;
   - no local user, host or path in the files or the archive.
6. `gh release create vX.Y.Z claude-statusline.tar.gz --title "..." --notes-file <that CHANGELOG section>`.
7. Download the asset again, extract it, and run
   `./install.sh --no-claude-usage` against a throwaway `CLAUDE_CONFIG_DIR`
   (without the flag it installs claude-usage into the real home).
8. Delete the local tarball (it is gitignored, not committed).
