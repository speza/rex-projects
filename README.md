# rex-projects

`rex-projects` adds project sessions, multi-agent delegation, shared Markdown context, and GitHub pull request status to the Rex terminal. It works with any terminal coding agent that Rex supports, including Claude Code, Codex, OpenCode, Pi, Gemini CLI, Copilot CLI, Crush, Vibe, Antigravity CLI, and plain shells.

Everything runs inside Rex server Lua plugins, a Bash script, and plain files on disk. You do not need a background daemon, a database, or extra authentication tokens.

## How it works

Each named project maps to one Rex session, and multiple named projects can share the same repository. When you open a second project on the same git repository, `rex-project` automatically creates an isolated git worktree and branch under `<repo>/.rex-worktrees/project-<name>` so concurrent projects do not conflict on the same checkout. The first tab holds your chosen root coding agent on the left and a live Projects block on the right.

One Rex block (`custom.projects.board`) zooms between two levels. At level 1, the block lists all registered projects with live session counts, agent counts, open task counts, and previews of `PROJECT.md`, `MEMORY.md`, and `TASKS.md`. At level 2, the same block zooms into a single project and shows three tabs for its agents tree, its `TASKS.md` file, and its `PROJECT.md` and `MEMORY.md` files.

Project state lives outside your git repository in one folder per project under `~/.local/share/rex-projects/<name>/` (or `$XDG_DATA_HOME/rex-projects/<name>/`). Keeping project state outside the repository keeps git checkouts clean, survives `git clean`, and works identically across git worktrees.

- `PROJECT.md`: goals, scope, architecture pointers, and test commands for the project.
- `MEMORY.md`: curated notes and discoveries kept up to date by your agents for the project.
- `TASKS.md`: a loose Markdown checklist of open and completed work for the project.

When the CLI or Projects block creates a git worktree, it adds `.rex-worktrees/` to `.git/info/exclude` so your repository stays clean.

Agents read and edit the three Markdown files with their normal file tools, and they run `git` and `gh` directly. The `rex-project` CLI only wraps operations that require Rex itself. It opens project sessions, spawns isolated child panes, emits status events, and waits on child agents without polling.

When the root agent delegates work, each writing child runs in its own git worktree and branch in its own tab (or tiled in a shared `Agents` tab with `--agents-tab`, or on a remote Rex host with `--host`). Children push completion and blocker updates back to the parent pane automatically when the parent is idle, so you can keep typing to the root agent while child panes run. You can also use `rex-project wait` in scripts to block on Rex server events without polling.

Every 45 seconds while zoomed into a project, the Projects block runs one batched `gh pr list` command per active repository and matches open pull requests to agent branches in memory. Each agent row displays its pull request number, continuous integration status, and review state. When checks fail or merge conflicts appear on a live child pane's pull request, the block sends an automatic follow-up prompt to that child up to 5 times (disable with `"pr_followup": false` in `~/.config/rex/rex-projects.json`).

An interactive architecture diagram is included in [docs/architecture.html](docs/architecture.html).

## What is included

- `plugins/projects/`: the unified Projects block (`custom.projects.board`), split into `init.lua`, `util.lua`, `registry.lua`, and `github.lua`. It handles level 1 (all registered projects) and level 2 (agents tree, live terminal previews, pull request badges, `TASKS.md`, and `PROJECT.md` / `MEMORY.md`).
- `plugins/gitview/init.lua`: an optional Git Status and Diff block (`custom.git.status`) that opens when you press `v` on a local child agent.
- `bin/rex-project` and `skills/rex-projects/SKILL.md`: the CLI installed to `~/.local/bin/rex-project` and the skill instructions that teach root and child agents how to coordinate.

## Requirements

- Rex 1.1 or newer with Lua block plugins enabled
- `bash`, `git`, and `jq`
- `gh` (GitHub CLI), optional, used for pull request and continuous integration status
- At least one coding agent CLI installed on your `PATH`, or `shell`

## Install

Clone the repository and run the install script. The script copies the Lua plugins into `~/.config/rex` and installs `rex-project` into `~/.local/bin`. It also installs the `rex-projects` skill into `~/.agents/skills` (and `~/.claude/skills` when `~/.claude` exists), adds a managed loader block to `~/.config/rex/init.lua`, and reloads Rex.

```bash
git clone https://github.com/speza/rex-projects.git
cd rex-projects
./scripts/install.sh
```

The install script accepts the following options:

- `--symlink`: link directly to your clone instead of copying, which is convenient if you edit the plugins locally.
- `--without-gitview`: skip the bundled Git Status and Diff block.
- `--no-init-lua`: install the files without modifying `~/.config/rex/init.lua`.
- `--no-reload`: skip running `rex config check` and `rex config reload`.
- `--force`: overwrite pre-existing files that were not installed by `rex-projects`.

If you use Rex on iPhone, enable Settings, General, Remote Control in the Rex iOS app so jumping to sessions and opening pull request links work on your phone.

## Quick start

First, open the Projects overlay from the Rex Command Palette by choosing Toggle Projects (or Open Projects Tab for a full tab), or run:

```bash
rex-project          # floating overlay right over your current window
rex-project --tab    # persistent Projects tab
```

Second, register and open a repository as a Rex Project session. You can press `a` in the Projects overlay to add a repository path and then press `Enter` to open its session, open it directly from a terminal, or adopt an ongoing Rex session without restarting it:

```bash
rex-project open ~/code/my-app --agent claude
rex-project adopt --keep-name
```

Supported root agent presets are `claude`, `codex`, `opencode`, `pi`, `agy`, `gemini`, `copilot`, `crush`, `vibe`, and `shell`. You can set a global default agent and default CLI flags (such as a preferred model) in `~/.config/rex/rex-projects.json`:

```json
{
  "default_agent": "claude",
  "agent_args": {
    "claude": ["--model", "sonnet"]
  }
}
```

Third, ask your root agent to delegate parallel work, or spawn a child agent directly:

```bash
rex-project spawn \
  --agent codex \
  --role auth-fix \
  --worktree \
  --notify \
  --prompt "Fix the token refresh race condition and run tests. Report back with rex-project report."

rex-project wait --any --timeout 600
```

## Keyboard shortcuts

All shortcuts work inside the single `custom.projects.board` block. Press `Backspace`, `Esc`, `h`, or `Left` to zoom out from a project to all projects, and press `Enter` to jump to a project's session or `l` / `Right` to peek inside it.

### Level 1: all projects

- Navigation and sessions
  - `j` and `k`: move through the project list.
  - `Enter`: switch to the selected project's Rex session, or launch it if stopped.
  - `l` and `Right`: zoom into level 2 for the selected project without switching sessions.
  - `T`, `q`, and `Esc`: when opened as a floating overlay, pop out into a persistent `Projects` tab with `T`, or dismiss the overlay with `q` or `Esc`.
  - `f`: refresh live sessions and agent counts.
- Document previews
  - `Tab`, `1`, `2`, and `3`: switch the preview between `PROJECT.md`, `MEMORY.md`, and `TASKS.md`.
  - `d` and `u`: scroll the document preview down and up.
  - `o` and `e`: open the current Markdown file in the Rex File Viewer or in `$VISUAL` / `$EDITOR`.
- Managing the project list
  - `a`: add a repository path to the projects list.
  - `A`: change the default root agent for the selected project.
  - `x`: remove the selected project from the list without deleting files on disk.

### Level 2: one project

- Switching views
  - `Backspace`, `Esc`, `h`, and `Left`: zoom out to level 1 (all projects).
  - `Tab`, `1`, `2`, and `3`: switch between `1:Agents`, `2:Tasks`, and `3:Docs`.
- Agents tab (`1:Agents`)
  - `j` and `k`: select an agent in the tree.
  - `Enter` and `v`: focus the selected agent pane, or open Git Status and Diff on a local worktree.
  - `r` and `n`: reply directly to the selected agent, or spawn a new agent from the board.
  - `P` and `O`: push the branch and create a pull request with `gh`, or open the pull request with `rex open`.
  - `x` and `p`: send Ctrl-C or close the selected agent pane, or prune finished and closed agents.
  - `f`: refresh panes and pull request status.
- Tasks tab (`2:Tasks`)
  - `j` and `k`: move the line cursor in `TASKS.md`.
  - `d`: toggle a `- [ ]` checkbox in place.
  - `s`: spawn a worktree agent using the selected line as its prompt.
  - `a`, `o`, and `e`: append a new checkbox item, open in the Rex File Viewer, or edit in `$VISUAL` / `$EDITOR`.
- Docs tab (`3:Docs`)
  - `m`: toggle between `PROJECT.md` and `MEMORY.md`.
  - `d` and `u`: scroll down and up.
  - `o` and `e`: open in the Rex File Viewer or edit in `$VISUAL` / `$EDITOR`.

## CLI reference

```bash
rex-project [--float | --tab | --split]
rex-project hub [--float | --tab | --split]
rex-project open [DIR|NAME] [--agent NAME] [--name LABEL] [--worktree | --branch NAME | --no-worktree] [--no-switch] [--json]
rex-project adopt [DIR] [--agent NAME] [--name LABEL] [--keep-name] [--session ID] [--block ID] [--no-board] [--json]
rex-project ls [--json]
rex-project add [DIR] [--agent NAME] [--name LABEL] [--worktree | --branch NAME | --no-worktree]
rex-project remove <NAME|PATH>

rex-project board [--split | --tab]
rex-project agents [--json] [--board ID]
rex-project spawn --agent NAME [--role ROLE] [--cwd DIR] [--prompt TEXT | --prompt-file FILE] \
  [--worktree | --branch NAME] [--host HOST] [--no-notify] [--tab | --agents-tab | --split] [--focus] \
  [--parent ID] [--board ID] [-- EXTRA...]
rex-project status <ID|ROLE> [--lines N] [--board ID]
rex-project capture <ID|ROLE> [--lines N] [--board ID]
rex-project send <ID|ROLE> <MESSAGE...>
rex-project report --status <working|blocked|done|failed> --summary TEXT \
  [--artifacts TEXT] [--block ID] [--notify] [--board ID]
rex-project wait [ID|ROLE...] [--any] [--timeout SECS] [--parent ID] [--board ID]
rex-project close <ID|ROLE> [--remove-worktree] [--force] [--board ID]
rex-project prune [--board ID]
```

## Tests

Run the test suite to check shell syntax, installer and uninstaller behavior, registry locking, and CLI argument handling in an isolated temporary home directory:

```bash
./scripts/test.sh
```

## Uninstall

Run the uninstall script to remove files installed by `rex-projects` and the loader block in `~/.config/rex/init.lua`. Your project list at `~/.config/rex/projects.json`, any custom plugins you installed yourself, and your project data under `~/.local/share/rex-projects/` are left untouched.

```bash
./scripts/uninstall.sh
```

## License

MIT
