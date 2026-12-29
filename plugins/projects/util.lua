-- rex-projects-managed
-- Shared helpers, styles, bounded I/O, editor/viewer launchers, and agent presets.
local M = {}

M.MAX_FILE_BYTES = 262144
M.MAX_GH_REPOS = 5
M.MAX_ACTIVE_QUERIES = 10

M.S = {
  bold    = rex.tui.style{ bold = true },
  dim     = rex.tui.style{ dim = true },
  rev     = rex.tui.style{ reverse = true },
  revbold = rex.tui.style{ reverse = true, bold = true },
  green   = rex.tui.style{ fg = "green" },
  greenb  = rex.tui.style{ fg = "green", bold = true },
  red     = rex.tui.style{ fg = "red" },
  redb    = rex.tui.style{ fg = "red", bold = true },
  yellow  = rex.tui.style{ fg = "yellow" },
  yellowb = rex.tui.style{ fg = "yellow", bold = true },
  cyan    = rex.tui.style{ fg = "cyan" },
  cyanb   = rex.tui.style{ fg = "cyan", bold = true },
  magenta = rex.tui.style{ fg = "magenta" },
  blue    = rex.tui.style{ fg = "blue" },
  blueb   = rex.tui.style{ fg = "blue", bold = true },
}

-- All 8 agents Rex natively supports for Program Resume, plus agy and shell.
M.PRESETS = {
  claude = function(prompt, extra)
    local cmd = { "claude" }
    for _, a in ipairs(extra) do table.insert(cmd, a) end
    if prompt and prompt ~= "" then table.insert(cmd, prompt) end
    return cmd, false
  end,
  codex = function(prompt, extra)
    local cmd = { "codex" }
    for _, a in ipairs(extra) do table.insert(cmd, a) end
    if prompt and prompt ~= "" then table.insert(cmd, prompt) end
    return cmd, false
  end,
  copilot = function(prompt, extra)
    local cmd = { "copilot" }
    for _, a in ipairs(extra) do table.insert(cmd, a) end
    if prompt and prompt ~= "" then
      table.insert(cmd, "-i")
      table.insert(cmd, prompt)
    end
    return cmd, false
  end,
  crush = function(prompt, extra)
    local cmd = { "crush" }
    for _, a in ipairs(extra) do table.insert(cmd, a) end
    return cmd, (prompt and prompt ~= "")
  end,
  gemini = function(prompt, extra)
    local cmd = { "gemini" }
    for _, a in ipairs(extra) do table.insert(cmd, a) end
    if prompt and prompt ~= "" then
      table.insert(cmd, "-i")
      table.insert(cmd, prompt)
    end
    return cmd, false
  end,
  opencode = function(prompt, extra)
    local cmd = { "opencode" }
    for _, a in ipairs(extra) do table.insert(cmd, a) end
    if prompt and prompt ~= "" then
      table.insert(cmd, "--prompt")
      table.insert(cmd, prompt)
    end
    return cmd, false
  end,
  pi = function(prompt, extra)
    local cmd = { "pi" }
    for _, a in ipairs(extra) do table.insert(cmd, a) end
    if prompt and prompt ~= "" then
      table.insert(cmd, "--")
      table.insert(cmd, prompt)
    end
    return cmd, false
  end,
  vibe = function(prompt, extra)
    local cmd = { "vibe" }
    for _, a in ipairs(extra) do table.insert(cmd, a) end
    if prompt and prompt ~= "" then table.insert(cmd, prompt) end
    return cmd, false
  end,
  agy = function(prompt, extra)
    local cmd = { "agy" }
    for _, a in ipairs(extra) do table.insert(cmd, a) end
    if prompt and prompt ~= "" then
      table.insert(cmd, "-i")
      table.insert(cmd, prompt)
    end
    return cmd, false
  end,
  shell = function(prompt, extra)
    local cmd = {}
    for _, a in ipairs(extra) do table.insert(cmd, a) end
    if #cmd == 0 then
      if prompt and prompt ~= "" then
        cmd = { "sh", "-c", prompt }
      else
        return nil, false
      end
    end
    return cmd, false
  end,
}

local CACHED_REX_BIN = nil
local CACHED_CLI_BIN = nil
local CACHED_GH_BIN = nil
local CACHED_GH_CHECKED = false

function M.rex_config_dir()
  local xdg = os.getenv("XDG_CONFIG_HOME")
  if xdg and xdg ~= "" then return xdg .. "/rex" end
  return (os.getenv("HOME") or "") .. "/.config/rex"
end

function M.projects_data_dir()
  local xdg = os.getenv("XDG_DATA_HOME")
  if xdg and xdg ~= "" then return xdg .. "/rex-projects" end
  return (os.getenv("HOME") or "") .. "/.local/share/rex-projects"
end

function M.load_user_config()
  local p = M.rex_config_dir() .. "/rex-projects.json"
  local raw = M.read_text(p, 65536)
  if not raw or raw:gsub("%s+", "") == "" then return {} end
  local ok, cfg = pcall(rex.json.decode, raw)
  if ok and type(cfg) == "table" then return cfg end
  return {}
end

function M.default_agent()
  local cfg = M.load_user_config()
  if type(cfg.default_agent) == "string" and M.PRESETS[cfg.default_agent] then
    return cfg.default_agent
  end
  return "claude"
end

function M.default_placement()
  local cfg = M.load_user_config()
  if cfg.default_placement == "tab" or cfg.default_placement == "agents_tab" or cfg.default_placement == "split" then
    return cfg.default_placement
  end
  return "tab"
end

function M.pr_followup_enabled()
  local cfg = M.load_user_config()
  if cfg.pr_followup == false then return false end
  return true
end

function M.diff_command()
  local cfg = M.load_user_config()
  if type(cfg.diff_command) == "table" and #cfg.diff_command > 0 then
    local out = {}
    for _, v in ipairs(cfg.diff_command) do
      if type(v) == "string" then table.insert(out, v) end
    end
    if #out > 0 then return out end
  elseif type(cfg.diff_command) == "string" and cfg.diff_command ~= "" then
    return { "sh", "-c", cfg.diff_command }
  end
  return { "sh", "-c", "git status -sb; echo; git diff --color=always | less -RFX" }
end

function M.default_agent_args(agent_name)
  local cfg = M.load_user_config()
  if type(cfg.agent_args) == "table" and type(cfg.agent_args[agent_name]) == "table" then
    local out = {}
    for _, v in ipairs(cfg.agent_args[agent_name]) do
      if type(v) == "string" then table.insert(out, v) end
    end
    return out
  end
  return {}
end

function M.basename(p)
  return tostring(p or ""):match("([^/]+)$") or tostring(p or "")
end

function M.trunc(s, maxw)
  s = tostring(s or "")
  if maxw <= 0 then return "" end
  if #s <= maxw then return s end
  if maxw <= 1 then return s:sub(1, maxw) end
  return s:sub(1, maxw - 1) .. "~"
end

function M.pad_right(s, w)
  s = tostring(s or "")
  if #s >= w then return M.trunc(s, w) end
  return s .. string.rep(" ", w - #s)
end

function M.split_lines(str)
  local lines = {}
  if not str or str == "" then return lines end
  for line in (str .. "\n"):gmatch("([^\n]*)\n") do
    table.insert(lines, line)
  end
  if #lines > 0 and lines[#lines] == "" then
    table.remove(lines)
  end
  return lines
end

function M.split_editor_cmd(editor_str, filepath)
  local cmd = {}
  for tok in tostring(editor_str or "vi"):gmatch("%S+") do
    table.insert(cmd, tok)
  end
  if #cmd == 0 then cmd = { "vi" } end
  table.insert(cmd, filepath)
  return cmd
end

function M.expand_home(p)
  if not p or p == "" then return os.getenv("HOME") or "/" end
  if p == "~" then return os.getenv("HOME") or "/" end
  if p:sub(1, 2) == "~/" then
    return (os.getenv("HOME") or "") .. p:sub(2)
  end
  return p
end

function M.file_exists(path)
  if not path or path == "" then return false end
  local f = io.open(path, "r")
  if f then f:close(); return true end
  return false
end

function M.project_doc_path(proj_name, kind)
  if not proj_name or proj_name == "" then return nil end
  local fname = (kind == "memory" and "MEMORY.md") or (kind == "tasks" and "TASKS.md") or "PROJECT.md"
  return M.projects_data_dir() .. "/" .. proj_name .. "/" .. fname
end

function M.read_text(path, max_bytes)
  local limit = max_bytes or M.MAX_FILE_BYTES
  local f = io.open(path, "r")
  if not f then return nil, false end
  local data = f:read(limit + 1) or ""
  f:close()
  if #data > limit then
    return data:sub(1, limit), true
  end
  return data, false
end

function M.write_text_atomic(path, content)
  local tmp = path .. ".tmp." .. tostring(os.time()) .. "." .. tostring(math.random(1000, 9999))
  local f = io.open(tmp, "w")
  if not f then return false end
  f:write(content)
  f:close()
  local ok = os.rename(tmp, path)
  if not ok then
    os.remove(tmp)
    return false
  end
  return true
end

function M.short_id(id)
  if not id then return "?" end
  return id:sub(-6)
end

function M.slugify(s)
  local out = tostring(s or "task"):lower():gsub("[^a-z0-9]+", "-"):gsub("^-+", ""):gsub("-+$", "")
  if out == "" then out = "task" end
  return out:sub(1, 32)
end

function M.format_age(started_at, finished_at)
  if not started_at or started_at == 0 then return "" end
  local now = finished_at or os.time()
  local dt = math.max(0, math.floor(now - started_at))
  if dt < 60 then return tostring(dt) .. "s" end
  local m = math.floor(dt / 60)
  local s = dt % 60
  if m < 60 then return string.format("%dm%02ds", m, s) end
  local h = math.floor(m / 60)
  return string.format("%dh%02dm", h, m % 60)
end

function M.parse_json_array(str)
  if not str or str == "" then return {} end
  local ok, val = pcall(rex.json.decode, str)
  if ok and type(val) == "table" then return val end
  return {}
end

function M.find_rex_bin()
  if CACHED_REX_BIN then return CACHED_REX_BIN end
  local r = rex.exec({ "sh", "-c", "command -v rex" }, { timeout = 2 })
  if r and r.ok and r.stdout and r.stdout ~= "" then
    CACHED_REX_BIN = r.stdout:gsub("%s+$", "")
    return CACHED_REX_BIN
  end
  local mac = (os.getenv("HOME") or "") .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
  if M.file_exists(mac) then
    CACHED_REX_BIN = mac
    return CACHED_REX_BIN
  end
  return "rex"
end

function M.find_cli_bin()
  if CACHED_CLI_BIN then return CACHED_CLI_BIN end
  local loc = (os.getenv("HOME") or "") .. "/.local/bin/rex-project"
  if M.file_exists(loc) then
    CACHED_CLI_BIN = loc
    return CACHED_CLI_BIN
  end
  local r = rex.exec({ "sh", "-c", "command -v rex-project" }, { timeout = 2 })
  if r and r.ok and r.stdout and r.stdout ~= "" then
    CACHED_CLI_BIN = r.stdout:gsub("%s+$", "")
    return CACHED_CLI_BIN
  end
  return "rex-project"
end

function M.find_gh_bin()
  if CACHED_GH_CHECKED then return CACHED_GH_BIN end
  CACHED_GH_CHECKED = true
  local r = rex.exec({ "sh", "-c", "command -v gh" }, { timeout = 2 })
  if r and r.ok and r.stdout and r.stdout ~= "" then
    CACHED_GH_BIN = r.stdout:gsub("%s+$", "")
    return CACHED_GH_BIN
  end
  for _, c in ipairs({ "/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh" }) do
    if M.file_exists(c) then
      CACHED_GH_BIN = c
      return CACHED_GH_BIN
    end
  end
  return nil
end

function M.is_valid_branch(branch, cwd)
  if type(branch) ~= "string" or branch == "" then return false end
  if branch:sub(1, 1) == "-" then return false end
  if branch:find("[%c%s]") then return false end
  local r = rex.exec({ "git", "check-ref-format", "--branch", branch }, { cwd = cwd, timeout = 2 })
  return (r and r.ok == true)
end

function M.detect_repo_root(cache, dir)
  if not dir or dir == "" then return nil end
  dir = M.expand_home(dir)
  cache.repo_roots = cache.repo_roots or {}
  if cache.repo_roots[dir] ~= nil then
    local cached = cache.repo_roots[dir]
    return cached ~= false and cached or nil
  end
  -- Resolve canonical main repository root even when called inside a git worktree
  local gr = rex.exec({ "git", "rev-parse", "--path-format=absolute", "--git-common-dir" }, { cwd = dir, timeout = 3 })
  if gr and gr.ok and gr.stdout and gr.stdout ~= "" then
    local gdir = gr.stdout:gsub("%s+$", "")
    local parent = gdir:match("^(.+)/%.git$")
    if parent and parent ~= "" then
      cache.repo_roots[dir] = parent
      return parent
    end
  end
  local r = rex.exec({ "git", "rev-parse", "--show-toplevel" }, { cwd = dir, timeout = 3 })
  if r and r.ok and r.stdout and r.stdout ~= "" then
    local root = r.stdout:gsub("%s+$", "")
    cache.repo_roots[dir] = root
    return root
  end
  cache.repo_roots[dir] = false
  return nil
end

function M.ensure_git_exclude(repo_root, pattern)
  local r = rex.exec({ "git", "rev-parse", "--git-common-dir" }, { cwd = repo_root, timeout = 3 })
  if not r or not r.ok then return end
  local gdir = (r.stdout or ""):gsub("%s+$", "")
  if gdir == "" then return end
  if gdir:sub(1, 1) ~= "/" then gdir = repo_root .. "/" .. gdir end
  local exclude_path = gdir .. "/info/exclude"
  local existing = M.read_text(exclude_path) or ""
  for line in (existing .. "\n"):gmatch("([^\n]*)\n") do
    if line == pattern then return end
  end
  local wf = io.open(exclude_path, "a")
  if wf then
    if existing ~= "" and existing:sub(-1) ~= "\n" then wf:write("\n") end
    wf:write(pattern .. "\n")
    wf:close()
  end
end

function M.open_in_viewer(self, sid, filepath)
  if not filepath or not M.file_exists(filepath) then
    self.cache.flash = "File does not exist yet: " .. tostring(filepath)
    return
  end
  local name = M.basename(filepath)
  if self.state.viewer_id then
    local res = rex.block.call("com.superlogical.viewer", "open", {
      session_id = sid,
      block_id = self.state.viewer_id,
      items = { { kind = "file", name = name, path = filepath } },
      index = 0,
    })
    if res and not res.declined then
      self.cache.flash = "Opened in viewer: " .. name
      return
    end
    self.state.viewer_id = nil
  end

  local res, err = rex.session.new_split{
    session_id = sid,
    anchor_id = self.id,
    direction = "horizontal",
    side = "after",
    ratio = 0.52,
    focus = false,
    layout = rex.layout.block{
      flavor = "com.superlogical.viewer.file",
      label = name,
      options = { path = filepath },
    },
  }
  if res and res.block_ids and res.block_ids[1] then
    self.state.viewer_id = res.block_ids[1]
    self.cache.flash = "Opened in viewer: " .. name
  else
    self.cache.flash = "Viewer error: " .. tostring(err)
  end
end

function M.open_in_editor(self, sid, filepath, cwd)
  if not filepath then return end
  local dir = filepath:match("^(.+)/[^/]+$")
  if dir then rex.exec({ "mkdir", "-p", dir }, { timeout = 2 }) end
  local editor = os.getenv("VISUAL") or os.getenv("EDITOR") or "vi"
  local res, err = rex.session.new_split{
    session_id = sid,
    anchor_id = self.id,
    direction = "vertical",
    side = "after",
    ratio = 0.5,
    focus = true,
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      label = "edit:" .. M.basename(filepath),
      options = {
        cwd = cwd or dir,
        command = M.split_editor_cmd(editor, filepath),
        exit = { on_completion = true },
      },
    },
  }
  if res then
    self.cache.flash = "Editing " .. M.basename(filepath)
  else
    self.cache.flash = "Editor error: " .. tostring(err)
  end
end

function M.draw_markdown_lines(frame, x, y_start, y_end, width, lines, scroll)
  local S = M.S
  local avail = y_end - y_start + 1
  if avail <= 0 then return 0 end
  local max_scroll = math.max(0, #lines - avail)
  local ds = math.max(0, math.min(scroll or 0, max_scroll))
  local y = y_start
  for i = ds + 1, #lines do
    if y > y_end then break end
    local raw = lines[i]:gsub("\t", "  ")
    local trimmed = M.trunc(raw, width)
    if raw:sub(1, 2) == "# " then
      frame:print(x, y, S.cyanb(trimmed))
    elseif raw:sub(1, 3) == "## " then
      frame:print(x, y, S.bold(trimmed))
    elseif raw:match("^%s*%- %[ %]") then
      local pre, rest = trimmed:match("^(%s*%- %[ %])(.*)$")
      if pre then frame:print(x, y, S.yellowb(pre), rest)
      else frame:print(x, y, trimmed) end
    elseif raw:match("^%s*%- %[[xX]%]") then
      local pre, rest = trimmed:match("^(%s*%- %[[xX]%])(.*)$")
      if pre then frame:print(x, y, S.green(pre), S.dim(rest))
      else frame:print(x, y, S.dim(trimmed)) end
    elseif raw:sub(1, 2) == "- " then
      frame:print(x, y, S.green(trimmed:sub(1, 2)), trimmed:sub(3))
    else
      frame:print(x, y, trimmed)
    end
    y = y + 1
  end
  return ds
end

return M
