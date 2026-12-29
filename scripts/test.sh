#!/usr/bin/env bash
# Real-boundary smoke and regression tests for rex-projects.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

# 1. Shell syntax check
bash -n "$REPO_DIR/bin/rex-project"
bash -n "$REPO_DIR/scripts/install.sh"
bash -n "$REPO_DIR/scripts/uninstall.sh"
bash -n "$REPO_DIR/scripts/test.sh"
pass "shell syntax check"

# 2. Install / idempotency / symlink preservation / --without-gitview / uninstall safety
FAKE_HOME="$TMP_ROOT/home1"
DOTFILES="$TMP_ROOT/dotfiles"
mkdir -p "$FAKE_HOME/.config/rex/gitview" "$FAKE_HOME/.claude" "$DOTFILES"
printf '%s\n' '-- existing user config' > "$DOTFILES/init.lua"
ln -s "$DOTFILES/init.lua" "$FAKE_HOME/.config/rex/init.lua"
printf '%s\n' '-- user custom gitview' > "$FAKE_HOME/.config/rex/gitview/init.lua"

# Installing with --without-gitview must keep user's custom gitview and install all 4 projects Lua modules
HOME="$FAKE_HOME" XDG_CONFIG_HOME="$FAKE_HOME/.config" \
  "$REPO_DIR/scripts/install.sh" --without-gitview --no-reload >/dev/null
[ -L "$FAKE_HOME/.config/rex/init.lua" ] || fail "install broke init.lua symlink"
grep -Fq -- "user custom gitview" "$FAKE_HOME/.config/rex/gitview/init.lua" || fail "install touched user gitview"
for mod in init.lua util.lua registry.lua github.lua; do
  [ -f "$FAKE_HOME/.config/rex/projects/$mod" ] || fail "missing installed projects/$mod"
done
[ -x "$FAKE_HOME/.local/bin/rex-project" ] || fail "rex-project CLI not installed or not executable"
[ -f "$FAKE_HOME/.agents/skills/rex-projects/SKILL.md" ] || fail "agents skill not installed"
[ -f "$FAKE_HOME/.claude/skills/rex-projects/SKILL.md" ] || fail "claude skill not installed"

# Double install must be idempotent (single marker block, no duplicate lines)
HOME="$FAKE_HOME" XDG_CONFIG_HOME="$FAKE_HOME/.config" \
  "$REPO_DIR/scripts/install.sh" --without-gitview --no-reload >/dev/null
[ "$(grep -Fc -- '-- >>> rex-projects >>>' "$FAKE_HOME/.config/rex/init.lua")" -eq 1 ] || fail "duplicate marker block on reinstall"

# Uninstall must keep user's custom gitview, preserve init.lua symlink, and restore original content
HOME="$FAKE_HOME" XDG_CONFIG_HOME="$FAKE_HOME/.config" \
  "$REPO_DIR/scripts/uninstall.sh" >/dev/null
[ -L "$FAKE_HOME/.config/rex/init.lua" ] || fail "uninstall broke init.lua symlink"
grep -Fq -- "user custom gitview" "$FAKE_HOME/.config/rex/gitview/init.lua" || fail "uninstall deleted user custom gitview"
[ "$(cat "$FAKE_HOME/.config/rex/init.lua")" = "-- existing user config" ] || fail "init.lua not cleanly restored after uninstall"
pass "install/uninstall symlink, manifest, and idempotency"

# 3. Uninstall refuses to corrupt init.lua when end marker is missing/edited
FAKE_HOME2="$TMP_ROOT/home2"
mkdir -p "$FAKE_HOME2/.config/rex"
cat > "$FAKE_HOME2/.config/rex/init.lua" <<'EOF'
-- before
-- >>> rex-projects >>>
-- corrupted end marker below (missing)
rex.plugin { name = "keep_me", module = "keep_me" }
EOF
HOME="$FAKE_HOME2" XDG_CONFIG_HOME="$FAKE_HOME2/.config" \
  "$REPO_DIR/scripts/uninstall.sh" 2>/dev/null || true
grep -Fq -- "keep_me" "$FAKE_HOME2/.config/rex/init.lua" || fail "uninstall deleted lines after missing end marker"
pass "uninstall guards incomplete marker block"

# 4. bin/rex-project contract tests with real git + stub rex
FAKE_HOME3="$TMP_ROOT/home3"
STUB_BIN="$TMP_ROOT/stub-bin"
REX_LOG="$TMP_ROOT/rex.log"
mkdir -p "$FAKE_HOME3/.config/rex" "$STUB_BIN"

cat > "$STUB_BIN/rex" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$REX_LOG"
case "\$1 \$2" in
  "block ls")      printf '{"blocks":[{"block_id":"blk-board-1","flavor":"custom.projects.board","label":"agents"},{"block_id":"blk-root-1","flavor":"com.superlogical.terminal.shell","label":"shell"}]}\n' ;;
  "block inspect") printf '{"flavor":"com.superlogical.terminal.shell","session_id":"session:test-1"}\n' ;;
  "block call")    printf '{"ok":true,"block_id":"blk-child-1"}\n' ;;
  "session ls")    printf '{"sessions":[{"session_id":"session:test-1","label":"existing-sess"}]}\n' ;;
  "client ls")     printf '{"clients":[]}\n' ;;
  "whoami --json") printf '{"session_id":"session:test-1"}\n' ;;
  "api call")      printf '{"session_id":"session:test-1","block_ids":["blk-tab-1"]}\n' ;;
  *)               printf '{}\n' ;;
esac
EOF
chmod +x "$STUB_BIN/rex"

# 4a. Project Markdown files live outside repo under XDG_DATA_HOME/rex-projects/<name>/ and do not touch .git/info/exclude until worktree creation
REPO_A="$TMP_ROOT/team-a/app"
REPO_B="$TMP_ROOT/team-b/app"
mkdir -p "$REPO_A" "$REPO_B"
git -C "$REPO_A" init -q
git -C "$REPO_B" init -q
git -C "$REPO_A" config user.email "test@example.com"
git -C "$REPO_A" config user.name "Test User"
printf 'hi\n' > "$REPO_A/README.md"
git -C "$REPO_A" add README.md && git -C "$REPO_A" commit -q -m "init"
printf '*.log' > "$REPO_A/.git/info/exclude"  # intentionally no trailing newline

PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" XDG_DATA_HOME="$FAKE_HOME3/.local/share" \
  "$REPO_DIR/bin/rex-project" add "$REPO_A" --agent codex --worktree >/dev/null
[ ! -d "$REPO_A/.rex-project" ] || fail "add should not create .rex-project inside repo"
[ -f "$FAKE_HOME3/.local/share/rex-projects/app/PROJECT.md" ] || fail "missing external PROJECT.md"
[ -f "$FAKE_HOME3/.local/share/rex-projects/app/MEMORY.md" ] || fail "missing external MEMORY.md"
[ -f "$FAKE_HOME3/.local/share/rex-projects/app/TASKS.md" ] || fail "missing external TASKS.md"
git -C "$REPO_A" check-ignore -q foo.log || fail "broke existing *.log exclude rule"
git -C "$REPO_A" check-ignore -q .rex-worktrees/project-app/README.md || fail ".rex-worktrees/ not excluded"
pass "external XDG data dir and git exclude trailing-newline preservation"

# 4b. Basename collision auto-disambiguates instead of overwriting
PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
  "$REPO_DIR/bin/rex-project" add "$REPO_B" --agent claude >/dev/null
count=$(jq 'length' "$FAKE_HOME3/.config/rex/projects.json")
[ "$count" -eq 2 ] || fail "basename collision overwrote previous project (count=$count)"
pass "projects.json disambiguates colliding basenames"

# 4c. Empty {} registry coercion + invalid agent rejection before mutation
printf '{}\n' > "$FAKE_HOME3/.config/rex/projects.json"
REPO_C="$TMP_ROOT/repo-c"
mkdir -p "$REPO_C"
if PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
  "$REPO_DIR/bin/rex-project" add "$REPO_C" --agent invalid-typo 2>/dev/null; then
  fail "accepted invalid --agent"
fi
[ ! -d "$REPO_C/.rex-project" ] || fail "created .rex-project on invalid --agent"
PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
  "$REPO_DIR/bin/rex-project" add "$REPO_C" --agent pi >/dev/null
[ "$(jq 'length' "$FAKE_HOME3/.config/rex/projects.json")" -eq 1 ] || fail "failed to recover from {} projects.json"
pass "invalid agent rejected cleanly and {} projects.json recovered"

# 4d. Concurrent project adds do not lose updates
for i in $(seq 1 8); do
  mkdir -p "$TMP_ROOT/par-$i"
  PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
    "$REPO_DIR/bin/rex-project" add "$TMP_ROOT/par-$i" --agent shell >/dev/null &
done
wait
[ "$(jq 'length' "$FAKE_HOME3/.config/rex/projects.json")" -eq 9 ] || fail "lost updates under concurrent add"
pass "concurrent registry writes preserve all entries"

# 4e. Option parsing edge cases, bare rex-project hub tab, send with --flags, and single-owner close
if PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
  "$REPO_DIR/bin/rex-project" add --agent 2>/dev/null; then
  fail "missing --agent value did not exit nonzero"
fi

: > "$REX_LOG"
PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
  "$REPO_DIR/bin/rex-project" >/dev/null
grep -Fq -- 'session.new_layer' "$REX_LOG" || fail "bare rex-project did not open floating overlay"
grep -Fq -- '"floating": true' "$REX_LOG" || fail "bare rex-project did not set floating=true"

: > "$REX_LOG"
PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
  "$REPO_DIR/bin/rex-project" --tab >/dev/null
grep -Fq -- 'session.new_window' "$REX_LOG" || fail "rex-project --tab did not open Projects tab"
grep -Fq -- '"view":"all"' "$REX_LOG" || fail "rex-project --tab did not open Level 1 view=all"

: > "$REX_LOG"
PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
  "$REPO_DIR/bin/rex-project" send worker Please run pytest --verbose >/dev/null
grep -Fq -- 'pytest --verbose' "$REX_LOG" || fail "cmd_send rejected flag-like token in message"

: > "$REX_LOG"
PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
  "$REPO_DIR/bin/rex-project" spawn --agent shell --role worker-default --prompt "echo hi" >/dev/null
grep -Fq -- '"notify_parent": true' "$REX_LOG" || fail "spawn should default notify_parent to true"

: > "$REX_LOG"
PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
  "$REPO_DIR/bin/rex-project" spawn --agent shell --role worker-quiet --no-notify --prompt "echo hi" >/dev/null
grep -Fq -- '"notify_parent": false' "$REX_LOG" || fail "spawn --no-notify did not disable notify_parent"

: > "$REX_LOG"
PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
  "$REPO_DIR/bin/rex-project" close worker --remove-worktree --force >/dev/null
if grep -Fq -- 'block close ' "$REX_LOG"; then
  fail "cmd_close still double-closes via rex block close"
fi
grep -Fq -- 'close_agent' "$REX_LOG" || fail "cmd_close did not call close_agent RPC"
grep -Fq -- '"force": true' "$REX_LOG" || fail "cmd_close --force did not pass force=true"
pass "CLI flag handling, bare hub tab, default --notify/--no-notify, send with --flags, and safe close"

# 4f. adopt registers repo, creates external per-project files, renames session, labels root pane, and configures board
REPO_ADOPT="$TMP_ROOT/my-adopt-repo"
mkdir -p "$REPO_ADOPT"
git -C "$REPO_ADOPT" init -q
git -C "$REPO_ADOPT" config user.email "test@example.com"
git -C "$REPO_ADOPT" config user.name "Test User"
printf 'hello\n' > "$REPO_ADOPT/README.md"
git -C "$REPO_ADOPT" add README.md && git -C "$REPO_ADOPT" commit -q -m "init"
REPO_ADOPT_REAL=$(cd -- "$REPO_ADOPT" && pwd -P)
: > "$REX_LOG"
ADOPT_OUT=$(PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" XDG_DATA_HOME="$FAKE_HOME3/.local/share" \
  "$REPO_DIR/bin/rex-project" adopt "$REPO_ADOPT" --session session:test-1 --block blk-root-1 --agent codex --json)
printf '%s' "$ADOPT_OUT" | jq -e '.ok == true and .adopted == true and .name == "my-adopt-repo" and .agent == "codex"' >/dev/null || fail "adopt JSON output mismatch"
[ ! -d "$REPO_ADOPT/.rex-project" ] || fail "adopt created .rex-project inside repo"
[ -f "$FAKE_HOME3/.local/share/rex-projects/my-adopt-repo/PROJECT.md" ] || fail "adopt did not create external PROJECT.md"
[ -f "$FAKE_HOME3/.local/share/rex-projects/my-adopt-repo/MEMORY.md" ] || fail "adopt did not create external MEMORY.md"
[ -f "$FAKE_HOME3/.local/share/rex-projects/my-adopt-repo/TASKS.md" ] || fail "adopt did not create external TASKS.md"
grep -Fq -- 'session.set_label' "$REX_LOG" || fail "adopt did not rename session"
grep -Fq -- 'session.set_block_label' "$REX_LOG" || fail "adopt did not label root pane"

# 4g. Second named project on same git repo auto-isolates in its own worktree + branch with its own external data folder
PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" XDG_DATA_HOME="$FAKE_HOME3/.local/share" \
  "$REPO_DIR/bin/rex-project" add "$REPO_ADOPT" --name adopt-second --agent claude >/dev/null
[ -f "$FAKE_HOME3/.local/share/rex-projects/adopt-second/PROJECT.md" ] || fail "second named project did not create external PROJECT.md"
[ -f "$FAKE_HOME3/.local/share/rex-projects/adopt-second/MEMORY.md" ] || fail "second named project did not create external MEMORY.md"
[ -d "$REPO_ADOPT/.rex-worktrees/project-adopt-second" ] || fail "second named project did not auto-create isolated worktree"
[ "$(git -C "$REPO_ADOPT/.rex-worktrees/project-adopt-second" branch --show-current)" = "rex/adopt-second" ] || fail "second named project worktree on wrong branch"
[ "$(jq --arg p "$REPO_ADOPT_REAL" '[.[] | select(.path == $p)] | length' "$FAKE_HOME3/.config/rex/projects.json")" -eq 2 ] || fail "second named project overwrote first on same repo"
PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" XDG_DATA_HOME="$FAKE_HOME3/.local/share" \
  "$REPO_DIR/bin/rex-project" remove adopt-second >/dev/null
[ "$(jq --arg p "$REPO_ADOPT_REAL" '[.[] | select(.path == $p)] | length' "$FAKE_HOME3/.config/rex/projects.json")" -eq 1 ] || fail "removing one named project deleted sibling project on same repo"
if PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" XDG_DATA_HOME="$FAKE_HOME3/.local/share" \
  "$REPO_DIR/bin/rex-project" add "$REPO_ADOPT" --name "../escape" --agent shell 2>/dev/null; then
  fail "accepted path traversal in --name"
fi
pass "adopt, external per-project state, multi-project worktree/branch isolation, scoped remove, and name validation"

# 5. Regression tests for lock cleanup on error, install pre-flight atomicity, fallback symlink safety, upgrade cleanup, and empty send
# 5a. Colliding explicit --name must fail AND release projects.json.lock
REPO_D="$TMP_ROOT/repo-d"
REPO_E="$TMP_ROOT/repo-e"
REPO_F="$TMP_ROOT/repo-f"
mkdir -p "$REPO_D" "$REPO_E" "$REPO_F"
PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
  "$REPO_DIR/bin/rex-project" add "$REPO_D" --name dup-name --agent shell >/dev/null
if PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
  "$REPO_DIR/bin/rex-project" add "$REPO_E" --name dup-name --agent shell 2>/dev/null; then
  fail "duplicate explicit --name should fail"
fi
[ ! -d "$FAKE_HOME3/.config/rex/projects.json.lock" ] || fail "lockdir leaked after explicit --name collision"
PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
  "$REPO_DIR/bin/rex-project" add "$REPO_F" --name after-err --agent shell >/dev/null

# 5b. Empty message to cmd_send fails cleanly (no bash unbound variable)
if PATH="$STUB_BIN:$PATH" HOME="$FAKE_HOME3" XDG_CONFIG_HOME="$FAKE_HOME3/.config" \
  "$REPO_DIR/bin/rex-project" send worker 2>"$TMP_ROOT/send.err"; then
  fail "send with no message should fail"
fi
! grep -Fq -- "unbound variable" "$TMP_ROOT/send.err" || fail "send with no message hit unbound variable"

# 5c. install.sh refuses atomically without half-installing when a foreign plugin exists
FAKE_HOME4="$TMP_ROOT/home4"
mkdir -p "$FAKE_HOME4/.config/rex/gitview"
printf '%s\n' '-- foreign gitview' > "$FAKE_HOME4/.config/rex/gitview/init.lua"
if HOME="$FAKE_HOME4" XDG_CONFIG_HOME="$FAKE_HOME4/.config" \
  "$REPO_DIR/scripts/install.sh" --no-reload 2>/dev/null; then
  fail "install.sh should refuse to overwrite foreign gitview"
fi
[ ! -e "$FAKE_HOME4/.config/rex/projects/init.lua" ] || fail "install.sh left half-installed projects plugin"

# 5d. uninstall.sh fallback without manifest does not delete user's symlinked gitview
FAKE_HOME5="$TMP_ROOT/home5"
mkdir -p "$FAKE_HOME5/.config/rex/gitview" "$TMP_ROOT/user-dots"
printf '%s\n' '-- my custom symlinked gitview' > "$TMP_ROOT/user-dots/gitview.lua"
ln -s "$TMP_ROOT/user-dots/gitview.lua" "$FAKE_HOME5/.config/rex/gitview/init.lua"
HOME="$FAKE_HOME5" XDG_CONFIG_HOME="$FAKE_HOME5/.config" \
  "$REPO_DIR/scripts/uninstall.sh" >/dev/null
[ -L "$FAKE_HOME5/.config/rex/gitview/init.lua" ] || fail "uninstall fallback deleted user symlinked gitview"

# 5e. Upgrading from an older manifest cleans up obsolete managed files
FAKE_HOME6="$TMP_ROOT/home6"
mkdir -p "$FAKE_HOME6/.config/rex/agents" "$FAKE_HOME6/.local/bin"
printf '%s\n' '-- legacy agents' > "$FAKE_HOME6/.config/rex/agents/init.lua"
printf '%s\n' '#!/bin/sh' > "$FAKE_HOME6/.local/bin/rex-agent"
printf '%s\n%s\n' "$FAKE_HOME6/.config/rex/agents/init.lua" "$FAKE_HOME6/.local/bin/rex-agent" > "$FAKE_HOME6/.config/rex/.rex-projects-manifest"
HOME="$FAKE_HOME6" XDG_CONFIG_HOME="$FAKE_HOME6/.config" \
  "$REPO_DIR/scripts/install.sh" --without-gitview --no-reload >/dev/null
[ ! -e "$FAKE_HOME6/.config/rex/agents/init.lua" ] || fail "upgrade did not clean legacy agents/init.lua"
[ ! -e "$FAKE_HOME6/.local/bin/rex-agent" ] || fail "upgrade did not clean legacy rex-agent"
pass "lock cleanup, atomic install pre-flight, fallback symlink safety, upgrade cleanup, and empty send"

printf '\nAll tests passed.\n'
