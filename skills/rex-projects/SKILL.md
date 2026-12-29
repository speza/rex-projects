---
name: rex-projects
description: Provider-agnostic Rex Projects and root-to-child agent orchestration built natively on Rex. Use when coordinating parallel coding tasks, maintaining plain-Markdown project files (~/.local/share/rex-projects/<name>/PROJECT.md, MEMORY.md, TASKS.md), spawning child agents across Claude, Codex, Pi, OpenCode, Agy, Gemini, Copilot, Crush, or Vibe locally or on remote Rex hosts, waiting on child reports without polling, or acting as a delegated child agent when REX_AGENT_PARENT is set.
---

# Rex Projects

Coordinate parallel child agents across any CLI agent Rex supports using one Rex session per named project, three plain Markdown files under `~/.local/share/rex-projects/<name>/` (`PROJECT.md`, `MEMORY.md`, `TASKS.md`), the unified Projects block (`custom.projects.board`), and the `rex-project` CLI.

Every child runs in its own Rex tab (named after its `--role` by default, or tiled with `--agents-tab`), so both you and the human can inspect, steer, or take over from desktop or mobile at any time.

## Quick check: root or child agent

- If `$REX_AGENT_PARENT` is set, you are a child agent. Follow the Child agent protocol below.
- Otherwise, you are a root coordinator. Follow the Root coordinator protocol below.

## Root coordinator protocol

### 1. Projects and plain Markdown state

Each named Rex Project maps to one Rex session with a `Root` tab containing the root agent on the left and the Projects block (`custom.projects.board`) pinned at Level 2 on the right. Multiple named projects can share the same repository (for example `app-api` and `app-desktop` both pointing at `my-app`):

- The first project on a repo uses the main checkout (or its own worktree if `--worktree` / `--branch` is passed).
- Any additional project added or opened on the same git repo is **automatically isolated in its own git worktree and branch** (`<repo>/.rex-worktrees/project-<name>` on `rex/<name>`, or `--branch <name>`) so concurrent projects never fight over the same working tree or branch. Pass `--no-worktree` only if you intentionally want a shared checkout.

```sh
rex-project open ~/code/my-app --name my-feature --agent claude
rex-project open ~/code/my-app --name second-stream --branch feat/second
rex-project adopt --name my-feature   # convert the current ongoing Rex session without restarting
rex-project ls
rex-project                           # toggles floating Level 1 (All Projects) overlay
rex-project --tab                     # opens a persistent Projects tab
```

Project state lives outside the git repository in one self-contained folder per project under `$REX_PROJECT_DIR` (`~/.local/share/rex-projects/<name>/`, respecting `$XDG_DATA_HOME`). Keeping project state outside the repo keeps git checkouts clean, survives `git clean`, and works identically across git worktrees. Read and edit these files directly with your normal file tools:

- `PROJECT.md` (`$REX_PROJECT_DIR/PROJECT.md`): goals, scope, architecture pointers, and exact build, test, and lint commands. Reference repo `AGENTS.md` / `CLAUDE.md` rather than duplicating them. Update when milestones or architecture decisions change.
- `MEMORY.md` (`$REX_PROJECT_DIR/MEMORY.md`): curated, reusable discoveries for this project (gotchas, flaky tests, required environment variables, invariants). Group bullets by topic, edit entries when facts change, and prune stale items instead of blindly appending.
- `TASKS.md` (`$REX_PROJECT_DIR/TASKS.md`): loosely structured task board (`## Todo`, `## In Progress`, `## Review`, `## Done` with `- [ ]` and `- [x]` checkboxes, plus freeform notes, branches, or PR links).
- During parallel runs, the root coordinator owns edits to `MEMORY.md` and `TASKS.md` so worktree children do not race on the same file. Children include discoveries in `rex-project report --summary`.

### 1b. Bootstrapping and adopting a project

Whenever `$REX_PROJECT_DIR/PROJECT.md` (`~/.local/share/rex-projects/<name>/PROJECT.md`) is missing or still contains template placeholders (`<!-- ... -->`), or when the human asks to adopt the current ongoing Rex session into a Rex Project:

1. **Adopt the live session without restarting** (if not yet registered): run `rex-project adopt` (add `--name <label>` for a specific initiative name or `--keep-name` to keep the current Rex session's label). Do not restart your own pane or create a duplicate session.
2. **Write a concise, factual `PROJECT.md`** (aim for ~25 to 45 lines). Inspect the repo (`README.md`, `AGENTS.md`/`CLAUDE.md`, build/package files, directory structure, recent `git log -n 10 --oneline`) plus any ongoing conversation context:
   - `## Goal`: the active milestone or objective for this named project.
   - `## Architecture and conventions`: key directories, entry points, and invariants. If `AGENTS.md` or `CLAUDE.md` already documents repo rules, reference them instead of copying them verbatim.
   - `## Verification`: exact build, test, and lint commands confirmed to exist in the repo.
3. **Seed `MEMORY.md` and `TASKS.md` from real context**:
   - Only add concrete discoveries or gotchas already encountered in this session to `MEMORY.md` (leave it clean if none yet).
   - Record active work under `## In Progress` and known follow-ups under `## Todo` in `TASKS.md`.

### 2. When to delegate

- Delegate when work splits into independent streams: parallel features or fixes, separate frontend and backend changes, a second-opinion review from a different CLI or model, or long test and research runs.
- Do tiny 1 or 2 step edits yourself when splitting adds more overhead than value.

### 3. Isolate parallel writers with `--worktree`

Never spawn two child agents that edit files in the same working directory.

- For any child that edits files, pass `--worktree` (or `--branch <name>`). Rex creates an isolated git worktree under `<repo>/.rex-worktrees/<role>-<suffix>` (excluded via `.git/info/exclude`) on its own branch.
- For read-only research or review children, omit `--worktree` and pass `--cwd <repo>`.
- For remote Rex hosts, pass `--host <label>` and `--cwd /remote/path` to run the pane on another connected Rex host while tracking it on the same board.

### 4. Supported agent presets

`rex-project spawn --agent <name>` supports every agent with native Rex Program Resume plus `agy` and `shell`:

| Preset | Notes |
| --- | --- |
| `claude` | Claude Code |
| `codex` | OpenAI Codex CLI |
| `pi` | Pi coding agent |
| `opencode` | OpenCode |
| `agy` | Antigravity CLI (`-i`) |
| `gemini` | Gemini CLI (`-i`) |
| `copilot` | GitHub Copilot CLI (`-i`) |
| `crush` | Crush CLI |
| `vibe` | Mistral Vibe CLI |
| `shell` | Raw command (`--prompt 'npm test'` or `-- <argv...>`) |

Pass extra CLI flags after `--`, for example `-- --model ...`.

### 5. Spawn children with a brief and return contract

Always include the exact scope, verification commands to run, and the `rex-project report` command:

```sh
rex-project spawn \
  --agent codex \
  --role auth-fix \
  --cwd /path/to/repo \
  --worktree \
  --notify \
  --prompt "$(cat <<'EOF'
Fix the token refresh race condition in src/auth/.
Run `npm test` to verify. Do not commit unless tests pass.

When finished, blocked, or failed, report back by running:
  rex-project report --status done --summary "<concise summary, files changed, and any repo learnings>"
Use --status blocked or --status failed if you need input or hit a blocker.
EOF
)"
```

Placement flags:

- Default: own tab named after `--role` (configurable via `default_placement` in `~/.config/rex/rex-projects.json`).
- `--agents-tab`: tiled inside a shared `Agents` tab.
- `--split`: split beside the Projects block.
- `--focus`: focus the child pane on creation.

### 6. Keep typing: stay non-blocking by default

Never poll with `sleep`, and **do not block the Root pane on `rex-project wait` during interactive sessions**.

- **Default non-blocking wakeup (`--notify` is on by default):** `rex-project spawn` automatically notifies your pane when each child becomes `done`, `blocked`, or `failed` as soon as you are idle (queuing messages if you are mid-turn). After spawning children, summarize what you launched and immediately return control to the human so they can keep chatting or start another stream. Pass `--no-notify` only if you want to suppress wakeups.
- **Blocking event-driven wait (for scripted or strictly sequential steps only):**

```sh
rex-project wait --any --timeout 600
rex-project wait auth-fix api-tests --timeout 600
```

  `rex-project wait` subscribes to Rex server events (`custom.projects.agent_updated`, `terminal.program_status_changed`, `terminal.child_exited`, `block_closed`) and returns JSON immediately when the condition is met.

### 7. Review, GitHub PRs, and cleanup

```sh
rex-project agents
rex-project status <id|role>
rex-project capture <id|role> --lines 80
rex-project send <id|role> "Please also..."
rex-project close <id|role> --remove-worktree          # refuses if uncommitted changes exist (pass --force to override)
rex-project prune
```

Use `git push` and `gh pr create` or `gh pr view` directly for GitHub PRs. At Level 2, the Projects block passively runs one batched `gh pr list` every 45 seconds per active repository, matches open PRs to agent branches automatically, and (unless `"pr_followup": false` in `~/.config/rex/rex-projects.json`) wakes the owning child pane up to 5 times if CI fails or merge conflicts appear.

Before accepting a child's work, inspect its diff (`git -C <worktree> diff` or press `v` on the Projects block), merge or open a PR, update `TASKS.md` and `MEMORY.md`, and run `rex-project close <id> --remove-worktree`.

## Child agent protocol

When `$REX_AGENT_PARENT` is set:

- Check `$REX_AGENT_ROLE`, `$REX_AGENT_WORKTREE`, `$REX_AGENT_BRANCH`, and `$REX_PROJECT_ROOT`. Stay within your assigned worktree and scope.
- If `$REX_PROJECT_DIR` is set, read `PROJECT.md`, `MEMORY.md`, and `TASKS.md` before starting. Return reusable repo learnings in your report, or update `MEMORY.md` directly if no sibling agents are running.
- Report milestones, blockers, and completion:

```sh
rex-project report --status working --summary "Implemented fix, running test suite"
rex-project report --status blocked --summary "Should expired tokens return 401 or 403?"
rex-project report --status done --summary "Fixed race in src/auth/refresh.ts; 42/42 tests pass on branch rex/auth-fix-1234" --artifacts "src/auth/refresh.ts"
rex-project report --status failed --summary "Test DB unavailable; cannot verify migration"
```

- Do not close your own pane. Let the root coordinator or human review your diff and close it.

## Human controls (`custom.projects.board`)

One block zooms between Level 1 (`All Projects`) and Level 2 (`One Project: Agents | Tasks | Docs`).

### Level 1: All Projects

- `Enter`: jump to the project's Rex session, or launch it if stopped (auto-closes when floating)
- `l` or `Right`: peek into Level 2 for the selected project
- `T`: pop a floating overlay out into a persistent `Projects` tab
- `q` or `Esc`: dismiss when opened as a floating overlay
- `j` / `k`: move through registered projects
- `Tab`, `1`, `2`, `3`: preview `PROJECT.md`, `MEMORY.md`, and `TASKS.md`
- `d` / `u`: scroll preview, `o`: Rex File Viewer, `e`: `$EDITOR`
- `a`: add project path, `A`: change default root agent, `x`: remove from list, `f`: refresh

### Level 2: One Project (`Agents`, `Tasks`, `Docs`)

- `Backspace`, `Esc`, `h`, or `Left`: zoom out to Level 1 (`All Projects`)
- `Tab`, `1`, `2`, `3`: switch between `1:Agents`, `2:Tasks`, and `3:Docs`
- In `1:Agents`: `j`/`k` select, `Enter` focus pane, `r` reply, `v` Git Status & Diff, `P` create PR, `O` open PR, `n` spawn, `x` Ctrl+C/close, `p` prune, `f` refresh
- In `2:Tasks`: `j`/`k` line cursor, `d` toggle `[x]`, `s` spawn for line, `a` add task, `o` viewer, `e` `$EDITOR`
- In `3:Docs`: `m` toggle `PROJECT.md`/`MEMORY.md`, `d`/`u` scroll, `o` viewer, `e` `$EDITOR`
