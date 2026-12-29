-- rex-projects-managed
local S = {
  bold    = rex.tui.style{ bold = true },
  dim     = rex.tui.style{ dim = true },
  rev     = rex.tui.style{ reverse = true },
  revbold = rex.tui.style{ reverse = true, bold = true },
  green   = rex.tui.style{ fg = "green" },
  red     = rex.tui.style{ fg = "red" },
  yellow  = rex.tui.style{ fg = "yellow" },
  cyan    = rex.tui.style{ fg = "cyan" },
  magenta = rex.tui.style{ fg = "magenta" },
  blue    = rex.tui.style{ fg = "blue" },
  hunk    = rex.tui.style{ fg = "cyan", bold = true },
  header  = rex.tui.style{ fg = "blue", bold = true },
}

local Git = rex.block_type{
  name = "custom.git.status",
  title = "Git Status & Diff",
  description = "Live git status list with j/k navigation, staging, viewer/editor integration, and colorized diff preview.",
  options = {
    path = "string?",
  },
}

local MAX_UNTRACKED_BYTES = 65536
local MAX_DIFF_LINES = 4000

local function expand_home(p)
  if not p or p == "" then return os.getenv("HOME") or "/" end
  if p == "~" then return os.getenv("HOME") or "/" end
  if p:sub(1, 2) == "~/" then
    return (os.getenv("HOME") or "") .. p:sub(2)
  end
  return p
end

local function basename(p)
  return p:match("([^/]+)$") or p
end

local function trunc(s, maxw)
  if maxw <= 0 then return "" end
  if #s <= maxw then return s end
  if maxw <= 1 then return s:sub(1, maxw) end
  return s:sub(1, maxw - 1) .. "~"
end

local function slice_horiz(s, offset, maxw)
  if maxw <= 0 then return "" end
  if offset > 0 then
    if offset >= #s then return "" end
    s = s:sub(offset + 1)
  end
  return trunc(s, maxw)
end

local function pad_right(s, w)
  if #s >= w then return trunc(s, w) end
  return s .. string.rep(" ", w - #s)
end

local function split_lines(str)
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

local function split_editor_cmd(editor_str, filepath)
  local cmd = {}
  for tok in tostring(editor_str or "vi"):gmatch("%S+") do
    table.insert(cmd, tok)
  end
  if #cmd == 0 then cmd = { "vi" } end
  table.insert(cmd, filepath)
  return cmd
end

local function run_git(cwd, args)
  local argv = { "git" }
  for _, a in ipairs(args) do
    table.insert(argv, a)
  end
  local r, err = rex.exec(argv, { cwd = cwd, timeout = 5 })
  if not r then
    return nil, err or "failed to run git"
  end
  if not r.ok then
    return nil, (r.stderr and r.stderr ~= "" and r.stderr) or ("git exited " .. tostring(r.code))
  end
  return r.stdout or "", nil
end

-- Parse NUL-delimited `git status --porcelain=v1 -uall -z` so spaces, quotes, non-ASCII, and renames are exact.
local function parse_status_z(raw)
  local entries = {}
  if not raw or raw == "" then return entries end
  local pos = 1
  local len = #raw
  while pos <= len do
    local nul = raw:find("\0", pos, true)
    if not nul then break end
    local rec = raw:sub(pos, nul - 1)
    pos = nul + 1
    if #rec >= 4 then
      local x = rec:sub(1, 1)
      local y = rec:sub(2, 2)
      local path = rec:sub(4)
      local old_path = nil
      local display = path
      if x == "R" or x == "C" or y == "R" or y == "C" then
        local nul2 = raw:find("\0", pos, true)
        if nul2 then
          old_path = raw:sub(pos, nul2 - 1)
          pos = nul2 + 1
          display = old_path .. " -> " .. path
        end
      end
      local untracked = (x == "?" and y == "?")
      local staged = (not untracked) and (x ~= " ")
      local unstaged = (not untracked) and (y ~= " ")
      table.insert(entries, {
        xy = x .. y,
        x = x,
        y = y,
        path = path,
        old_path = old_path,
        display = display,
        staged = staged,
        unstaged = unstaged,
        untracked = untracked,
      })
    end
  end
  return entries
end

local function append_capped(dst, src)
  for _, l in ipairs(src) do
    if #dst >= MAX_DIFF_LINES then
      table.insert(dst, "... (diff truncated at " .. tostring(MAX_DIFF_LINES) .. " lines)")
      return true
    end
    table.insert(dst, l)
  end
  return false
end

local function load_diff(self)
  local items = self.cache.items or {}
  local idx = self.state.selected or 1
  local item = items[idx]
  if not item then
    self.cache.diff_lines = {}
    return
  end

  local cwd = self.cache.root or self.state.repo

  if item.untracked then
    local f = io.open(cwd .. "/" .. item.path, "r")
    if f then
      local content = f:read(MAX_UNTRACKED_BYTES + 1) or ""
      f:close()
      local truncated = (#content > MAX_UNTRACKED_BYTES)
      if truncated then content = content:sub(1, MAX_UNTRACKED_BYTES) end
      local raw = split_lines(content)
      local lines = {
        "--- /dev/null",
        "+++ b/" .. item.path,
        "@@ -0,0 +1," .. #raw .. " @@ (untracked file)",
      }
      for _, l in ipairs(raw) do
        table.insert(lines, "+" .. l)
      end
      if truncated then
        table.insert(lines, "... (truncated at 64 KB; press 'o' to view full file)")
      end
      self.cache.diff_lines = lines
      return
    else
      self.cache.diff_lines = { "(unreadable untracked file: " .. item.path .. ")" }
      return
    end
  end

  local parts = {}
  local cut = false
  if item.staged then
    local args = { "diff", "--cached", "--no-color", "--", item.path }
    if item.old_path then table.insert(args, item.old_path) end
    local staged_out = run_git(cwd, args)
    if staged_out and staged_out ~= "" then
      table.insert(parts, "=== STAGED ===")
      cut = append_capped(parts, split_lines(staged_out))
    end
  end

  if item.unstaged and not cut then
    local unstaged_out = run_git(cwd, { "diff", "--no-color", "--", item.path })
    if unstaged_out and unstaged_out ~= "" then
      if #parts > 0 then table.insert(parts, "") end
      table.insert(parts, "=== UNSTAGED ===")
      append_capped(parts, split_lines(unstaged_out))
    end
  end

  if #parts == 0 then
    local out, err = run_git(cwd, { "diff", "HEAD", "--no-color", "--", item.path })
    if out and out ~= "" then
      append_capped(parts, split_lines(out))
    else
      parts = { err or "(no textual diff)" }
    end
  end

  self.cache.diff_lines = parts
end

local function refresh_repo(self)
  local target = expand_home(self.state.repo)
  local root, _ = run_git(target, { "rev-parse", "--show-toplevel" })
  if not root then
    self.cache.root = nil
    self.cache.branch = nil
    self.cache.items = {}
    self.cache.diff_lines = {}
    self.cache.error = "Not a git repo: " .. target .. " (press 'p' to pick a repo)"
    self:set_title("Git: (no repo)")
    return
  end

  root = root:gsub("%s+$", "")
  self.cache.root = root
  self.cache.error = nil

  local repo_name = basename(root)
  local branch = run_git(root, { "rev-parse", "--abbrev-ref", "HEAD" })
  branch = branch and branch:gsub("%s+$", "") or "HEAD"
  self.cache.branch = branch
  self.cache.repo_name = repo_name
  self:set_title("Git: " .. repo_name .. " (" .. branch .. ")")

  local status_out, serr = run_git(root, { "status", "--porcelain=v1", "-uall", "-z" })
  if not status_out then
    self.cache.error = serr
    self.cache.items = {}
    self.cache.diff_lines = {}
    return
  end

  local prev_path = nil
  if self.cache.items and self.cache.items[self.state.selected or 1] then
    prev_path = self.cache.items[self.state.selected or 1].path
  end

  local items = parse_status_z(status_out)
  local staged_count, unstaged_count, untracked_count = 0, 0, 0
  for _, it in ipairs(items) do
    if it.untracked then untracked_count = untracked_count + 1 end
    if it.staged then staged_count = staged_count + 1 end
    if it.unstaged then unstaged_count = unstaged_count + 1 end
  end

  self.cache.items = items
  self.cache.counts = {
    staged = staged_count,
    unstaged = unstaged_count,
    untracked = untracked_count,
  }

  local new_sel = self.state.selected or 1
  if prev_path then
    for i, it in ipairs(items) do
      if it.path == prev_path then
        new_sel = i
        break
      end
    end
  end
  if #items == 0 then
    new_sel = 1
    self.state.diff_scroll = 0
    self.state.diff_x = 0
  elseif new_sel > #items then
    new_sel = #items
  elseif new_sel < 1 then
    new_sel = 1
  end
  self.state.selected = new_sel

  load_diff(self)
end

function Git:create()
  self.state.repo = self.state.repo or (self.options and self.options.path) or os.getenv("HOME") or "/"
  self.state.selected = self.state.selected or 1
  self.state.diff_scroll = self.state.diff_scroll or 0
  self.state.diff_x = self.state.diff_x or 0
  self.state.list_scroll = self.state.list_scroll or 0
  self.cache.flash = nil

  refresh_repo(self)

  self:every(2, function()
    refresh_repo(self)
    self:redraw()
  end)
end

local function badge_style(item)
  if item.untracked then return S.magenta end
  if item.staged and not item.unstaged then return S.green end
  if item.x == "D" or item.y == "D" then return S.red end
  return S.yellow
end

local function draw_diff_line(frame, x, y, width, xoff, line)
  local expanded = line:gsub("\t", "    ")
  local text = slice_horiz(expanded, xoff, width)
  if expanded:sub(1, 4) == "=== " then
    frame:print(x, y, S.header(text))
  elseif expanded:sub(1, 2) == "@@" then
    frame:print(x, y, S.hunk(text))
  elseif expanded:sub(1, 3) == "+++" or expanded:sub(1, 3) == "---"
      or expanded:sub(1, 5) == "diff " or expanded:sub(1, 6) == "index " then
    frame:print(x, y, S.bold(text))
  elseif expanded:sub(1, 1) == "+" then
    frame:print(x, y, S.green(text))
  elseif expanded:sub(1, 1) == "-" then
    frame:print(x, y, S.red(text))
  else
    frame:print(x, y, text)
  end
end

function Git:draw(frame)
  local w = frame.width
  local h = frame.height
  if w < 10 or h < 5 then return end

  local items = self.cache.items or {}
  local sel = self.state.selected or 1
  local diff_lines = self.cache.diff_lines or {}
  local diff_scroll = self.state.diff_scroll or 0
  local diff_x = self.state.diff_x or 0

  if self.cache.error then
    frame:print(1, 1, S.red(trunc(self.cache.error, w)))
  else
    local c = self.cache.counts or { staged = 0, unstaged = 0, untracked = 0 }
    local name = self.cache.repo_name or "repo"
    local branch = self.cache.branch or "?"
    local pos_info = ""
    if #diff_lines > 0 then
      pos_info = "  L" .. tostring(diff_scroll + 1) .. "/" .. tostring(#diff_lines)
      if diff_x > 0 then
        pos_info = pos_info .. " +" .. tostring(diff_x)
      end
    end

    if #items == 0 then
      frame:print(1, 1, S.bold(" " .. name), " ", S.cyan("[" .. branch .. "]"), "  ", S.green("clean"))
    else
      frame:print(
        1, 1,
        S.bold(" " .. name), " ",
        S.cyan("[" .. branch .. "]"), "  ",
        S.green("+" .. c.staged .. " staged"), " ",
        S.yellow("~" .. c.unstaged .. " modified"), " ",
        S.magenta("?" .. c.untracked .. " new"),
        S.dim(pos_info)
      )
    end
  end

  frame:print(1, 2, S.dim(string.rep("─", w)))

  local body_top = 3
  local body_bottom = h - 2
  local body_h = body_bottom - body_top + 1

  if body_h > 0 then
    if #items == 0 and not self.cache.error then
      frame:print(2, body_top + 1, S.green("Working tree clean."))
      frame:print(2, body_top + 3, S.dim("Press 'p' to switch repos or 'r' to refresh."))
    elseif w >= 70 then
      local left_w = math.max(24, math.min(38, math.floor(w * 0.34)))
      local sep_x = left_w + 1
      local right_x = left_w + 2
      local right_w = w - right_x + 1

      local list_scroll = self.state.list_scroll or 0
      if sel - 1 < list_scroll then list_scroll = sel - 1 end
      if sel > list_scroll + body_h then list_scroll = sel - body_h end
      self.state.list_scroll = math.max(0, list_scroll)

      for row = 0, body_h - 1 do
        local y = body_top + row
        local idx = list_scroll + row + 1
        local item = items[idx]
        if item then
          local label = " " .. item.xy .. " " .. item.display
          if idx == sel then
            frame:print(1, y, S.revbold(pad_right(label, left_w)))
          else
            local badge = badge_style(item)(item.xy)
            frame:print(1, y, " ", badge, " ", trunc(item.display, left_w - 4))
          end
        end

        frame:print(sep_x, y, S.dim("│"))

        local d_idx = diff_scroll + row + 1
        local dline = diff_lines[d_idx]
        if dline then
          draw_diff_line(frame, right_x + 1, y, right_w - 1, diff_x, dline)
        end
      end
    else
      local list_h = math.max(3, math.min(math.floor(body_h * 0.35), #items + 1))
      local sep_y = body_top + list_h
      local diff_top = sep_y + 1
      local diff_h = body_bottom - diff_top + 1

      local list_scroll = self.state.list_scroll or 0
      if sel - 1 < list_scroll then list_scroll = sel - 1 end
      if sel > list_scroll + list_h then list_scroll = sel - list_h end
      self.state.list_scroll = math.max(0, list_scroll)

      for row = 0, list_h - 1 do
        local y = body_top + row
        local idx = list_scroll + row + 1
        local item = items[idx]
        if item then
          local label = " " .. item.xy .. " " .. item.display
          if idx == sel then
            frame:print(1, y, S.revbold(pad_right(label, w)))
          else
            local badge = badge_style(item)(item.xy)
            frame:print(1, y, " ", badge, " ", trunc(item.display, w - 4))
          end
        end
      end

      if sep_y <= body_bottom then
        local title = items[sel] and (" Diff: " .. items[sel].path .. " ") or " Diff "
        local fill_len = math.max(0, w - #title)
        frame:print(1, sep_y, S.dim(trunc(title, w) .. string.rep("─", fill_len)))
      end

      for row = 0, diff_h - 1 do
        local y = diff_top + row
        local d_idx = diff_scroll + row + 1
        local dline = diff_lines[d_idx]
        if dline then
          draw_diff_line(frame, 1, y, w, diff_x, dline)
        end
      end
    end
  end

  if self.cache.flash then
    frame:print(1, h - 1, S.yellow(trunc(" " .. self.cache.flash, w)))
  else
    frame:print(1, h - 1, S.dim(string.rep("─", w)))
  end

  local hints = " j/k:file  d/u/h/l:scroll  s:stage  o:view  e:edit  x:discard  c:commit  p:repo  r:refresh"
  frame:print(1, h, S.dim(trunc(hints, w)))
end

local function move_selection(self, delta)
  local items = self.cache.items or {}
  if #items == 0 then return end
  local next_sel = (self.state.selected or 1) + delta
  if next_sel < 1 then next_sel = 1 end
  if next_sel > #items then next_sel = #items end
  if next_sel ~= self.state.selected then
    self.state.selected = next_sel
    self.state.diff_scroll = 0
    self.state.diff_x = 0
    self.cache.flash = nil
    load_diff(self)
  end
end

local function scroll_diff_y(self, delta)
  local total = #(self.cache.diff_lines or {})
  local cur = (self.state.diff_scroll or 0) + delta
  if cur < 0 then cur = 0 end
  if total > 0 and cur > total - 1 then cur = total - 1 end
  self.state.diff_scroll = cur
end

local function scroll_diff_x(self, delta)
  local cur = (self.state.diff_x or 0) + delta
  if cur < 0 then cur = 0 end
  self.state.diff_x = cur
end

local function selected_item(self)
  local items = self.cache.items or {}
  return items[self.state.selected or 1]
end

local function open_in_viewer(self)
  local item = selected_item(self)
  if not item or not self.cache.root then return end
  local full_path = self.cache.root .. "/" .. item.path
  local name = basename(item.path)

  local me = rex.block(self.id)
  if not me then
    self.cache.flash = "Could not locate block session"
    return
  end

  if self.state.viewer_id then
    local res, _ = rex.block.call("com.superlogical.viewer", "open", {
      session_id = me.session_id,
      block_id = self.state.viewer_id,
      items = { { kind = "file", name = name, path = full_path } },
      index = 0,
    })
    if res and not res.declined then
      self.cache.flash = "Viewer -> " .. item.path
      return
    end
    self.state.viewer_id = nil
  end

  local res, err = rex.session.new_split{
    session_id = me.session_id,
    anchor_id = self.id,
    direction = "horizontal",
    side = "after",
    ratio = 0.55,
    focus = false,
    layout = rex.layout.block{
      flavor = "com.superlogical.viewer.file",
      label = name,
      options = { path = full_path },
    },
  }
  if res and res.block_ids and res.block_ids[1] then
    self.state.viewer_id = res.block_ids[1]
    self.cache.flash = "Opened viewer: " .. item.path
  else
    self.cache.flash = "Viewer failed: " .. tostring(err)
  end
end

local function open_in_editor(self)
  local item = selected_item(self)
  if not item or not self.cache.root then return end
  local full_path = self.cache.root .. "/" .. item.path
  local editor = os.getenv("VISUAL") or os.getenv("EDITOR") or "vi"
  local me = rex.block(self.id)
  if not me then
    self.cache.flash = "Could not locate block session"
    return
  end

  local res, err = rex.session.new_split{
    session_id = me.session_id,
    anchor_id = self.id,
    direction = "horizontal",
    side = "after",
    ratio = 0.5,
    focus = true,
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      label = basename(item.path),
      options = {
        cwd = self.cache.root,
        command = split_editor_cmd(editor, full_path),
        exit = { on_completion = true },
      },
    },
  }
  if res then
    self.cache.flash = "Editing: " .. item.path
  else
    self.cache.flash = "Edit failed: " .. tostring(err)
  end
end

function Git.keys:j() move_selection(self, 1) end
function Git.keys:k() move_selection(self, -1) end
function Git.keys:down() move_selection(self, 1) end
function Git.keys:up() move_selection(self, -1) end
function Git.keys:d() scroll_diff_y(self, 10) end
function Git.keys:u() scroll_diff_y(self, -10) end
function Git.keys:l() scroll_diff_x(self, 8) end
function Git.keys:h() scroll_diff_x(self, -8) end
function Git.keys:right() scroll_diff_x(self, 8) end
function Git.keys:left() scroll_diff_x(self, -8) end
function Git.keys:g()
  self.state.diff_scroll = 0
  self.state.diff_x = 0
end

function Git.keys:o() open_in_viewer(self) end
function Git.keys:enter() open_in_viewer(self) end
function Git.keys:e() open_in_editor(self) end

function Git.keys:r()
  self.cache.flash = "Refreshed"
  refresh_repo(self)
end

function Git.keys:s()
  local item = selected_item(self)
  if not item or not self.cache.root then return end

  local ok, err
  if item.staged and not item.unstaged then
    local args = { "reset", "HEAD", "--", item.path }
    if item.old_path then table.insert(args, item.old_path) end
    ok, err = run_git(self.cache.root, args)
    self.cache.flash = ok and ("Unstaged " .. item.display) or ("Unstage failed: " .. tostring(err))
  else
    ok, err = run_git(self.cache.root, { "add", "--", item.path })
    self.cache.flash = ok and ("Staged " .. item.display) or ("Stage failed: " .. tostring(err))
  end
  refresh_repo(self)
end

function Git.keys:x()
  local item = selected_item(self)
  if not item or not self.cache.root then return end
  if item.staged and not item.unstaged then
    self.cache.flash = "Unstage first ('s') before discarding"
    return
  end

  local prompt = item.untracked
    and ("Delete untracked " .. item.path .. "? Type 'yes'")
    or ("Discard changes to " .. item.path .. "? Type 'yes'")
  local answer = self:input{ title = prompt }
  if answer ~= "yes" then
    self.cache.flash = "Discard cancelled"
    return
  end

  if item.untracked then
    local ok, err = os.remove(self.cache.root .. "/" .. item.path)
    self.cache.flash = ok and ("Deleted " .. item.path) or ("Delete failed: " .. tostring(err))
  else
    local ok, err = run_git(self.cache.root, { "checkout", "--", item.path })
    self.cache.flash = ok and ("Discarded " .. item.path) or ("Discard failed: " .. tostring(err))
  end
  refresh_repo(self)
end

function Git.keys:c()
  if not self.cache.root then return end
  local msg = self:input{ title = "Commit message" }
  if not msg or msg == "" then return end
  local out, err = run_git(self.cache.root, { "commit", "-m", msg })
  if out then
    self.cache.flash = "Committed: " .. msg
  else
    self.cache.flash = "Commit failed: " .. tostring(err):gsub("\n", " ")
  end
  refresh_repo(self)
end

function Git.keys:p()
  local p = self:input{ title = "Repo path" }
  if not p or p == "" then return end
  self.state.repo = p
  self.state.selected = 1
  self.state.diff_scroll = 0
  self.state.diff_x = 0
  self.state.list_scroll = 0
  self.cache.flash = nil
  refresh_repo(self)
end

Git.methods.open_repo = {
  description = "Switch the Git Status & Diff block to another repository path.",
  args = { path = "string" },
  run = function(self, args)
    self.state.repo = args.path
    self.state.selected = 1
    self.state.diff_scroll = 0
    self.state.diff_x = 0
    self.state.list_scroll = 0
    self.cache.flash = nil
    refresh_repo(self)
    self:redraw()
    return {
      root = self.cache.root,
      branch = self.cache.branch,
      files = #(self.cache.items or {}),
    }
  end,
}

Git.methods.refresh = {
  title = "Refresh Git Status",
  description = "Reload git status and diff.",
  run = function(self)
    refresh_repo(self)
    self:redraw()
    return {
      root = self.cache.root,
      branch = self.cache.branch,
      files = #(self.cache.items or {}),
    }
  end,
}

Git.methods.selected = {
  description = "Return the currently selected changed file.",
  run = function(self)
    local item = selected_item(self)
    if not item then return { path = nil } end
    return {
      root = self.cache.root,
      path = item.path,
      status = item.xy,
      staged = item.staged,
      unstaged = item.unstaged,
      untracked = item.untracked,
    }
  end,
}
