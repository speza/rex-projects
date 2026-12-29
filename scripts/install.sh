#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REX_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/rex"
BIN_DIR="${HOME}/.local/bin"
AGENTS_SKILL_DIR="${HOME}/.agents/skills/rex-projects"
CLAUDE_SKILL_DIR="${HOME}/.claude/skills/rex-projects"
MANIFEST_FILE="${REX_CONFIG_DIR}/.rex-projects-manifest"

MODE="copy"
WITH_GITVIEW="true"
EDIT_INIT="true"
DO_RELOAD="true"
FORCE="false"

usage() {
  cat <<'EOF'
Usage: ./scripts/install.sh [options]

Options:
  --symlink          Symlink files from this repository instead of copying
  --copy             Copy files into ~/.config/rex and ~/.local/bin (default)
  --without-gitview  Skip installing the bundled Git Status & Diff plugin
  --no-init-lua      Do not add the loader block to ~/.config/rex/init.lua
  --no-reload        Do not run `rex config check && rex config reload`
  --force            Overwrite pre-existing files not installed by rex-projects
  -h, --help         Show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --symlink)         MODE="symlink"; shift ;;
    --copy)            MODE="copy"; shift ;;
    --without-gitview) WITH_GITVIEW="false"; shift ;;
    --no-init-lua)     EDIT_INIT="false"; shift ;;
    --no-reload)       DO_RELOAD="false"; shift ;;
    --force)           FORCE="true"; shift ;;
    -h|--help)         usage; exit 0 ;;
    *)                 printf 'install.sh: unknown option: %s\n' "$1" >&2; exit 1 ;;
  esac
done

is_owned_by_us() {
  local dst="$1"
  [ ! -e "$dst" ] && [ ! -L "$dst" ] && return 0
  if [ -f "$MANIFEST_FILE" ] && grep -Fxq -- "$dst" "$MANIFEST_FILE" 2>/dev/null; then
    return 0
  fi
  if [ -L "$dst" ]; then
    local link_target
    link_target=$(readlink "$dst" 2>/dev/null || true)
    case "$link_target" in
      "$REPO_DIR"/*) return 0 ;;
    esac
  fi
  if [ -f "$dst" ] && head -n 3 "$dst" 2>/dev/null | grep -Fq -- "rex-projects-managed"; then
    return 0
  fi
  return 1
}

OLD_MANIFEST_FILES=()
if [ -f "$MANIFEST_FILE" ]; then
  while IFS= read -r line; do
    [ -n "$line" ] && OLD_MANIFEST_FILES+=("$line")
  done < "$MANIFEST_FILE"
fi

INSTALLED_FILES=()
PLANNED_SRCS=()
PLANNED_DSTS=()

plan_file() {
  PLANNED_SRCS+=("$1")
  PLANNED_DSTS+=("$2")
}

install_file() {
  local src="$1" dst="$2"
  mkdir -p "$(dirname "$dst")"
  rm -f "$dst"
  if [ "$MODE" = "symlink" ]; then
    ln -s "$src" "$dst"
  else
    cp "$src" "$dst"
  fi
  INSTALLED_FILES+=("$dst")
}

# Build full install plan and pre-flight ownership checks before mutating any file
plan_file "$REPO_DIR/plugins/projects/init.lua"     "$REX_CONFIG_DIR/projects/init.lua"
plan_file "$REPO_DIR/plugins/projects/util.lua"     "$REX_CONFIG_DIR/projects/util.lua"
plan_file "$REPO_DIR/plugins/projects/registry.lua" "$REX_CONFIG_DIR/projects/registry.lua"
plan_file "$REPO_DIR/plugins/projects/github.lua"   "$REX_CONFIG_DIR/projects/github.lua"
if [ "$WITH_GITVIEW" = "true" ]; then
  plan_file "$REPO_DIR/plugins/gitview/init.lua" "$REX_CONFIG_DIR/gitview/init.lua"
fi
plan_file "$REPO_DIR/lua/rex-projects-init.lua"   "$REX_CONFIG_DIR/rex-projects-init.lua"
plan_file "$REPO_DIR/bin/rex-project"             "$BIN_DIR/rex-project"
plan_file "$REPO_DIR/skills/rex-projects/SKILL.md" "$AGENTS_SKILL_DIR/SKILL.md"
if [ -d "${HOME}/.claude" ]; then
  plan_file "$REPO_DIR/skills/rex-projects/SKILL.md" "$CLAUDE_SKILL_DIR/SKILL.md"
fi

if [ "$FORCE" != "true" ]; then
  for dst in "${PLANNED_DSTS[@]}"; do
    if ! is_owned_by_us "$dst"; then
      printf 'install.sh: refusing to overwrite existing non-managed file: %s (re-run with --force)\n' "$dst" >&2
      exit 1
    fi
  done
fi

for i in "${!PLANNED_SRCS[@]}"; do
  install_file "${PLANNED_SRCS[$i]}" "${PLANNED_DSTS[$i]}"
done
chmod +x "$BIN_DIR/rex-project"

# Remove any previously managed files no longer in the install plan (e.g. upgraded/removed files)
if [ "${#OLD_MANIFEST_FILES[@]}" -gt 0 ]; then
  for old_path in "${OLD_MANIFEST_FILES[@]}"; do
    still_present="false"
    for cur_path in "${INSTALLED_FILES[@]}"; do
      if [ "$old_path" = "$cur_path" ]; then
        still_present="true"
        break
      fi
    done
    if [ "$still_present" = "false" ]; then
      rm -f "$old_path"
      rmdir "$(dirname "$old_path")" 2>/dev/null || true
    fi
  done
fi

if [ "$WITH_GITVIEW" != "true" ]; then
  if [ -e "$REX_CONFIG_DIR/gitview/init.lua" ] || [ -L "$REX_CONFIG_DIR/gitview/init.lua" ]; then
    if is_owned_by_us "$REX_CONFIG_DIR/gitview/init.lua"; then
      rm -f "$REX_CONFIG_DIR/gitview/init.lua"
      rmdir "$REX_CONFIG_DIR/gitview" 2>/dev/null || true
    fi
  fi
fi

# Record manifest of files we own so uninstall.sh never deletes user-owned plugins
mkdir -p "$REX_CONFIG_DIR"
printf '%s\n' "${INSTALLED_FILES[@]}" > "$MANIFEST_FILE"

# Managed loader block in init.lua (preserves symlinks and updates cleanly on re-install)
INIT_LUA="$REX_CONFIG_DIR/init.lua"
MARKER_START="-- >>> rex-projects >>>"
MARKER_END="-- <<< rex-projects <<<"

LOADER_BLOCK=$(cat <<'EOF'
-- >>> rex-projects >>>
-- Managed by rex-projects scripts/install.sh; run scripts/uninstall.sh to remove.
local _rex_proj_xdg = os.getenv("XDG_CONFIG_HOME")
local _rex_proj_cfg = (_rex_proj_xdg and _rex_proj_xdg ~= "") and (_rex_proj_xdg .. "/rex") or ((os.getenv("HOME") or "") .. "/.config/rex")
local _rex_proj_init = _rex_proj_cfg .. "/rex-projects-init.lua"
local _rex_proj_f = io.open(_rex_proj_init, "r")
if _rex_proj_f then
  _rex_proj_f:close()
  dofile(_rex_proj_init)
end
-- <<< rex-projects <<<
EOF
)

if [ "$EDIT_INIT" = "true" ]; then
  mkdir -p "$REX_CONFIG_DIR"
  [ -e "$INIT_LUA" ] || : > "$INIT_LUA"
  start_line=$(grep -Fn -- "$MARKER_START" "$INIT_LUA" | head -n 1 | cut -d: -f1 || true)
  end_line=$(grep -Fn -- "$MARKER_END" "$INIT_LUA" | head -n 1 | cut -d: -f1 || true)

  if [ -n "$start_line" ] && [ -n "$end_line" ] && [ "$end_line" -gt "$start_line" ]; then
    tmp_file="$(mktemp)"
    if [ "$start_line" -gt 1 ]; then
      sed -n "1,$((start_line - 1))p" "$INIT_LUA" > "$tmp_file"
    else
      : > "$tmp_file"
    fi
    printf '%s\n' "$LOADER_BLOCK" >> "$tmp_file"
    sed -n "$((end_line + 1)),\$p" "$INIT_LUA" >> "$tmp_file"
    # Write through symlink instead of replacing it with mv
    cat "$tmp_file" > "$INIT_LUA"
    rm -f "$tmp_file"
    printf 'Updated rex-projects loader block in %s\n' "$INIT_LUA"
  elif [ -n "$start_line" ] || [ -n "$end_line" ]; then
    printf 'Warning: incomplete rex-projects marker block in %s; leaving init.lua untouched.\n' "$INIT_LUA" >&2
  else
    if [ -s "$INIT_LUA" ] && [ "$(tail -c 1 "$INIT_LUA" | wc -l | tr -d ' ')" -eq 0 ]; then
      printf '\n' >> "$INIT_LUA"
    fi
    if [ -s "$INIT_LUA" ]; then
      printf '\n' >> "$INIT_LUA"
    fi
    printf '%s\n' "$LOADER_BLOCK" >> "$INIT_LUA"
    printf 'Added rex-projects loader block to %s\n' "$INIT_LUA"
  fi
fi

printf 'Installed rex-projects (%s mode, gitview=%s)\n' "$MODE" "$WITH_GITVIEW"
printf '  Plugins: %s/{projects%s}\n' "$REX_CONFIG_DIR" "$([ "$WITH_GITVIEW" = "true" ] && printf ',gitview')"
printf '  CLI:     %s/rex-project\n' "$BIN_DIR"
printf '  Skill:   %s/SKILL.md\n' "$AGENTS_SKILL_DIR"

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *)
    printf '\nNote: %s is not on your PATH. Add it to your shell profile so agents can run rex-project.\n' "$BIN_DIR"
    ;;
esac

if ! command -v jq >/dev/null 2>&1; then
  printf '\nWarning: jq is not installed. rex-project requires jq.\n'
fi

if [ "$DO_RELOAD" = "true" ] && command -v rex >/dev/null 2>&1; then
  printf '\nChecking and reloading Rex config...\n'
  rex config check >/dev/null
  rex config reload
else
  printf '\nRun `rex config check && rex config reload` to activate the plugins.\n'
fi
