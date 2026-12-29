#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REX_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/rex"
BIN_DIR="${HOME}/.local/bin"
AGENTS_SKILL_DIR="${HOME}/.agents/skills/rex-projects"
CLAUDE_SKILL_DIR="${HOME}/.claude/skills/rex-projects"
MANIFEST_FILE="${REX_CONFIG_DIR}/.rex-projects-manifest"
INIT_LUA="$REX_CONFIG_DIR/init.lua"

remove_if_managed() {
  local p="$1"
  if [ -L "$p" ]; then
    local link_target
    link_target=$(readlink "$p" 2>/dev/null || true)
    case "$link_target" in
      "$REPO_DIR"/*) rm -f "$p"; return 0 ;;
    esac
  fi
  if [ -f "$p" ] && head -n 3 "$p" 2>/dev/null | grep -Fq -- "rex-projects-managed"; then
    rm -f "$p"
  fi
}

if [ -f "$MANIFEST_FILE" ]; then
  while IFS= read -r installed_path; do
    [ -n "$installed_path" ] || continue
    rm -f "$installed_path"
  done < "$MANIFEST_FILE"
  rm -f "$MANIFEST_FILE"
else
  # Fallback if manifest was deleted: only remove files clearly marked as managed
  remove_if_managed "$REX_CONFIG_DIR/projects/init.lua"
  remove_if_managed "$REX_CONFIG_DIR/projects/util.lua"
  remove_if_managed "$REX_CONFIG_DIR/projects/registry.lua"
  remove_if_managed "$REX_CONFIG_DIR/projects/github.lua"
  remove_if_managed "$REX_CONFIG_DIR/gitview/init.lua"
  remove_if_managed "$REX_CONFIG_DIR/rex-projects-init.lua"
  remove_if_managed "$BIN_DIR/rex-project"
  rm -f "$AGENTS_SKILL_DIR/SKILL.md"
  rm -f "$CLAUDE_SKILL_DIR/SKILL.md"
fi

rmdir "$REX_CONFIG_DIR/projects" 2>/dev/null || true
rmdir "$REX_CONFIG_DIR/gitview" 2>/dev/null || true
rmdir "$AGENTS_SKILL_DIR" 2>/dev/null || true
rmdir "$CLAUDE_SKILL_DIR" 2>/dev/null || true

MARKER_START="-- >>> rex-projects >>>"
MARKER_END="-- <<< rex-projects <<<"

if [ -f "$INIT_LUA" ]; then
  start_line=$(grep -Fn -- "$MARKER_START" "$INIT_LUA" | head -n 1 | cut -d: -f1 || true)
  end_line=$(grep -Fn -- "$MARKER_END" "$INIT_LUA" | head -n 1 | cut -d: -f1 || true)

  if [ -n "$start_line" ] && [ -n "$end_line" ] && [ "$end_line" -gt "$start_line" ]; then
    tmp_file="$(mktemp)"
    awk -v s="$start_line" -v e="$end_line" '
      NR == s - 1 && $0 == "" { pending_blank = 1; next }
      NR >= s && NR <= e      { pending_blank = 0; next }
      { if (pending_blank) { print ""; pending_blank = 0 } print }
    ' "$INIT_LUA" > "$tmp_file"
    # Preserve symlinks by writing into the existing file path instead of mv
    cat "$tmp_file" > "$INIT_LUA"
    rm -f "$tmp_file"
    printf 'Removed rex-projects loader block from %s\n' "$INIT_LUA"
  elif [ -n "$start_line" ] || [ -n "$end_line" ]; then
    printf 'Warning: incomplete rex-projects marker block in %s; leaving init.lua untouched.\n' "$INIT_LUA" >&2
  fi
fi

printf 'Uninstalled rex-projects.\n'
printf 'Preserved %s/projects.json and all project data in %s/rex-projects/.\n' "$REX_CONFIG_DIR" "${XDG_DATA_HOME:-$HOME/.local/share}"

if command -v rex >/dev/null 2>&1; then
  rex config reload >/dev/null 2>&1 || true
fi
