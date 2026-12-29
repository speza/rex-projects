-- rex-projects-managed
-- Unified Rex Projects block (`custom.projects.board`) with two zoom levels:
--   Level 1 ("all"):     All registered Rex Projects (live sessions, doc preview, Enter to jump)
--   Level 2 ("project"): One project's Agents tree, loose TASKS.md, and PROJECT/MEMORY docs
local function rex_config_dir()
  local xdg = os.getenv("XDG_CONFIG_HOME")
  if xdg and xdg ~= "" then return xdg .. "/rex" end
  return (os.getenv("HOME") or "") .. "/.config/rex"
end

local MOD_DIR = rex_config_dir() .. "/projects"
local U = dofile(MOD_DIR .. "/util.lua")
local R = dofile(MOD_DIR .. "/registry.lua").new(U)
local G = dofile(MOD_DIR .. "/github.lua").new(U)
local S = U.S

local Board = rex.block_type{
  name = "custom.projects.board",
  title = "Projects",
  description = "Unified Rex Projects block: zoom between All Projects (Level 1) and one project's Agents, TASKS.md, and Docs (Level 2).",
  options = {
    view = "string?",         -- "all" (Level 1) or "project" (Level 2, default when project_root is set)
    project_root = "string?",
    project_name = "string?",
    floating = "boolean?",    -- true when opened in a floating layer overlay
  },
}

-- Rex prefixes block events with the plugin name: "custom.projects.agent_updated".
Board.events.agent_updated = {
  block_id = "string",
  parent_id = "string?",
  role = "string?",
  agent = "string?",
  status = "string",
  kind = "string?",
  msg = "string?",
  summary = "string?",
  exit_code = "number?",
  reason = "string?",
}

local WORKTREE_SEQ = 0

local function normalize_state(st)
  if st == "error" then return "failed" end
  if st == "working" or st == "blocked" or st == "done" or st == "failed"
     or st == "idle" or st == "closed" or st == "starting" then
    return st
  end
  return "idle"
end

local function status_rank(st)
  if st == "blocked" then return 1 end
  if st == "working" or st == "starting" then return 2 end
  if st == "failed" then return 3 end
  if st == "idle" then return 4 end
  if st == "done" then return 5 end
  return 6
end

local function status_glyph(st)
  if st == "blocked" then return "▲", S.yellowb end
  if st == "working" or st == "starting" then return "●", S.cyanb end
  if st == "done" then return "✓", S.greenb end
  if st == "failed" then return "✗", S.redb end
  if st == "closed" then return "·", S.dim end
  return "○", S.dim
end

local function close_block_cli(block_id)
  return rex.exec({ U.find_rex_bin(), "block", "close", block_id }, { timeout = 5 })
end

local function open_url_cli(url)
  return rex.exec({ U.find_rex_bin(), "open", url }, { timeout = 5 })
end

local function ensure_state(self)
  self.state.level = self.state.level or "project"   -- "all" | "project"
  self.state.tab = self.state.tab or "agents"        -- Level 2: "agents" | "tasks" | "docs"
  self.state.doc_kind = self.state.doc_kind or "project" -- Docs sub-toggle: "project" | "memory"
  self.state.doc_scroll = self.state.doc_scroll or 0
  self.state.agents = self.state.agents or {}
  self.state.selected = self.state.selected or 1
  self.state.list_scroll = self.state.list_scroll or 0
  self.state.task_line = self.state.task_line or 1
  self.state.task_scroll = self.state.task_scroll or 0
  self.state.hub_selected = self.state.hub_selected or 1
  self.state.hub_scroll = self.state.hub_scroll or 0
  self.state.hub_tab = self.state.hub_tab or "project"
  self.state.hub_doc_scroll = self.state.hub_doc_scroll or 0
  self.state.pending_notify = self.state.pending_notify or {}
end

local function board_session_id(self)
  local me = rex.block(self.id)
  if me and me.session_id then return me.session_id end
  return self.state.session_id
end

local function find_my_floating_layer(self)
  local sid = board_session_id(self)
  if not sid then return nil, nil end
  local view = rex.session.view{ session_id = sid }
  if not view or not view.windows then return nil, sid end
  for _, win in ipairs(view.windows) do
    for _, layer in ipairs(win.layers or {}) do
      if layer.kind ~= "tiled" and layer.layer_id then
        for _, blk in ipairs(layer.blocks or {}) do
          if blk.block_id == self.id then
            return layer.layer_id, sid
          end
        end
      end
    end
  end
  return nil, sid
end

local function dismiss_if_floating(self)
  local lid, sid = find_my_floating_layer(self)
  if lid and sid then
    rex.session.close_layer{ session_id = sid, layer_id = lid }
    return true
  end
  return false
end

local function pop_out_to_tab(self)
  local sid = board_session_id(self)
  if not sid then return end
  -- If a tiled Projects tab already exists, focus it and close the floating overlay
  local view = rex.session.view{ session_id = sid }
  if view and view.windows then
    for _, win in ipairs(view.windows) do
      for _, layer in ipairs(win.layers or {}) do
        if layer.kind == "tiled" then
          for _, blk in ipairs(layer.blocks or {}) do
            if blk.flavor == "custom.projects.board" and blk.label == "Projects" and blk.block_id ~= self.id then
              rex.block.call("custom.projects", "set_view", {
                session_id = sid,
                block_id = blk.block_id,
                view = self.state.level or "all",
                project_root = self.state.project_root,
                project_name = self.state.project_name,
                tab = self.state.tab,
              })
              rex.session.focus_block{ session_id = sid, block_id = blk.block_id }
              dismiss_if_floating(self)
              return
            end
          end
        end
      end
    end
  end
  rex.session.new_window{
    session_id = sid,
    window_label = "Projects",
    focus = true,
    layout = rex.layout.block{
      flavor = "custom.projects.board",
      label = "Projects",
      options = {
        view = self.state.level or "all",
        project_root = self.state.project_root,
        project_name = self.state.project_name,
      },
    },
  }
  dismiss_if_floating(self)
end

local function active_project_name(self)
  if self.state.project_name and self.state.project_name ~= "" then
    return self.state.project_name
  end
  if self.state.project_root and self.state.project_root ~= "" then
    return U.basename(self.state.project_root)
  end
  return nil
end

local function update_title(self)
  if self.state.level == "all" then
    self:set_title("Projects")
  else
    local pname = active_project_name(self)
    if pname and pname ~= "" then
      self:set_title("Projects: " .. pname)
    else
      self:set_title("Agents")
    end
  end
end

local function active_project_root(self, cwd_hint)
  if cwd_hint and cwd_hint ~= "" then
    local root = U.detect_repo_root(self.cache, cwd_hint)
    if root then
      self.state.project_root = root
      return root
    end
  end
  if self.state.project_root and self.state.project_root ~= "" then
    return self.state.project_root
  end
  ensure_state(self)
  for _, a in pairs(self.state.agents) do
    if a.project_root and a.project_root ~= "" then
      local root = U.detect_repo_root(self.cache, a.project_root)
      if root then
        self.state.project_root = root
        return root
      end
    end
    if a.cwd and a.cwd ~= "" and (not a.host or a.host == "") then
      local root = U.detect_repo_root(self.cache, a.cwd)
      if root then
        self.state.project_root = root
        return root
      end
    end
  end
  return nil
end

local function tasks_md_path(self)
  local pname = active_project_name(self)
  if pname and pname ~= "" then
    return U.project_doc_path(pname, "tasks"), active_project_root(self)
  end
  return U.projects_data_dir() .. "/_default/TASKS.md", nil
end

local function load_tasks_md(self)
  local path = tasks_md_path(self)
  local raw, truncated = U.read_text(path, U.MAX_FILE_BYTES)
  local lines = U.split_lines(raw or "")
  if truncated then
    table.insert(lines, "... (truncated at 256 KB; press 'e' to edit full file)")
  end
  local open_n = 0
  for _, l in ipairs(lines) do
    if l:match("^%s*%- %[ %]") then open_n = open_n + 1 end
  end
  self.cache.task_lines = lines
  self.cache.task_path = path
  self.cache.task_truncated = truncated
  self.cache.open_tasks = open_n
  return lines, path
end

local function load_project_doc(self)
  local pname = active_project_name(self)
  local kind = (self.state.doc_kind == "memory") and "memory" or "project"
  if not pname or pname == "" then
    self.cache.proj_doc_path = nil
    self.cache.proj_doc_lines = { "(No project active; press Backspace to view All Projects)" }
    return
  end
  local p = U.project_doc_path(pname, kind)
  self.cache.proj_doc_path = p
  local raw, truncated = U.read_text(p, U.MAX_FILE_BYTES)
  if raw and raw ~= "" then
    local lines = U.split_lines(raw)
    if truncated then
      table.insert(lines, "... (truncated at 256 KB; press 'e' to edit full file)")
    end
    self.cache.proj_doc_lines = lines
  else
    self.cache.proj_doc_lines = { "(No " .. tostring(p) .. " yet; press 'e' to create or edit)" }
  end
end

local function project_context_files(proj_name)
  if not proj_name or proj_name == "" then return {} end
  local found = {}
  for _, kind in ipairs({ "project", "memory", "tasks" }) do
    local p = U.project_doc_path(proj_name, kind)
    if p and U.file_exists(p) then
      table.insert(found, p)
    end
  end
  return found
end

local function find_agent(self, target)
  ensure_state(self)
  if not target or target == "" then return nil end
  if self.state.agents[target] then return self.state.agents[target] end
  local match = nil
  for id, a in pairs(self.state.agents) do
    if id:sub(-#target) == target or a.role == target then
      if match then return nil end
      match = a
    end
  end
  return match
end

local function is_parent_idle(parent_id, session_id)
  if not parent_id or parent_id == "" then return false, "no_parent_id" end
  local res, err = rex.block.call("com.superlogical.terminal", "program_status", {
    session_id = session_id,
    block_id = parent_id,
  })
  if not res then
    -- If program_status is unavailable, do not block delivery forever; treat as idle if block exists
    return true, "program_status_nil:" .. tostring(err)
  end
  local records = res.records or res
  if type(records) ~= "table" then return true, "no_records" end
  for _, rec in pairs(records) do
    if type(rec) == "table" and (rec.state == "working" or rec.state == "blocked") then
      return false, "parent_" .. tostring(rec.state)
    end
  end
  return true, "idle"
end

local function send_terminal_text(sid, block_id, text)
  local res, err = rex.block.call("com.superlogical.terminal", "input", {
    session_id = sid,
    block_id = block_id,
    parts = { { paste = text }, { key = "enter" } },
  })
  if not res then return false, "rpc_err:" .. tostring(err) end
  return true, nil
end

local function deliver_parent_notification(self, agent, force_idle_check)
  if not agent or not agent.parent_id or agent.parent_id == "" then return false, "no_parent" end
  local sid = agent.parent_session_id or agent.session_id or board_session_id(self)
  if force_idle_check then
    local idle, why = is_parent_idle(agent.parent_id, sid)
    if not idle then
      self.state.pending_notify[agent.parent_id] = self.state.pending_notify[agent.parent_id] or {}
      self.state.pending_notify[agent.parent_id][agent.id] = {
        child_id = agent.id,
        role = agent.role,
        agent = agent.agent,
        status = agent.status,
        summary = agent.summary or agent.msg or "",
      }
      return false, "queued:" .. tostring(why)
    end
  end

  local msg = string.format(
    "[rex-project] child %s (%s, %s) is %s: %s (update TASKS.md / MEMORY.md if relevant)",
    agent.role or U.short_id(agent.id),
    agent.agent or "agent",
    U.short_id(agent.id),
    agent.status or "updated",
    (agent.summary and agent.summary ~= "" and agent.summary) or (agent.msg or "")
  )
  local ok, err = send_terminal_text(sid, agent.parent_id, msg)
  if ok then
    if self.state.pending_notify[agent.parent_id] then
      self.state.pending_notify[agent.parent_id][agent.id] = nil
    end
    return true, "delivered"
  end
  return false, tostring(err)
end

local function deliver_text_when_idle(self, target_id, sid, msg, queue_key)
  if not target_id or target_id == "" then return false, "no_target" end
  local idle, why = is_parent_idle(target_id, sid)
  if not idle then
    self.state.pending_notify[target_id] = self.state.pending_notify[target_id] or {}
    self.state.pending_notify[target_id][queue_key or target_id] = { raw_msg = msg }
    return false, "queued:" .. tostring(why)
  end
  local ok, err = send_terminal_text(sid, target_id, msg)
  if ok then
    if self.state.pending_notify[target_id] and queue_key then
      self.state.pending_notify[target_id][queue_key] = nil
    end
    return true, "delivered"
  end
  return false, tostring(err)
end

local function flush_pending_for_parent(self, parent_id, sid)
  ensure_state(self)
  local queue = self.state.pending_notify[parent_id]
  if not queue then return end
  local lines = {}
  local has_child_report = false
  for _, item in pairs(queue) do
    if item.raw_msg and item.raw_msg ~= "" then
      table.insert(lines, item.raw_msg)
    else
      has_child_report = true
      table.insert(lines, string.format(
        "[rex-project] child %s (%s, %s) is %s: %s",
        item.role or U.short_id(item.child_id),
        item.agent or "agent",
        U.short_id(item.child_id),
        item.status or "updated",
        item.summary or ""
      ))
    end
  end
  if #lines == 0 then
    self.state.pending_notify[parent_id] = nil
    return
  end
  if has_child_report then
    table.insert(lines, "(Update TASKS.md / MEMORY.md if relevant.)")
  end
  local ok = send_terminal_text(sid, parent_id, table.concat(lines, "\n"))
  if ok then self.state.pending_notify[parent_id] = nil end
end

local function run_gh_sync_and_followups(self, force, extra_repo)
  G.sync(self, force, extra_repo)
  G.check_followups(self,
    function(b, a, msg)
      local sid = a.session_id or board_session_id(b)
      a.unread = true
      deliver_text_when_idle(b, a.id, sid, msg, "pr-" .. tostring(a.id))
    end,
    function(b, a)
      if a.notify_parent then deliver_parent_notification(b, a, true) end
      emit_update(b, a, "pr_followup_cap")
    end
  )
end

local function emit_update(self, agent, reason)
  self:emit("agent_updated", {
    block_id = agent.id,
    parent_id = agent.parent_id or "",
    role = agent.role or "",
    agent = agent.agent or "",
    status = agent.status or "idle",
    kind = agent.kind or "",
    msg = agent.msg or "",
    summary = agent.summary or "",
    exit_code = agent.exit_code,
    reason = reason or "update",
  })
end

local function build_tree_rows(self)
  ensure_state(self)
  local agents = self.state.agents
  local children_by_parent = {}
  local roots = {}

  for _, a in pairs(agents) do
    local pid = a.parent_id
    if pid and pid ~= "" then
      children_by_parent[pid] = children_by_parent[pid] or {}
      table.insert(children_by_parent[pid], a)
    else
      table.insert(roots, a)
    end
  end

  local seen_virtual = {}
  for pid, _ in pairs(children_by_parent) do
    if not agents[pid] and not seen_virtual[pid] then
      seen_virtual[pid] = true
      table.insert(roots, {
        id = pid,
        role = "root-" .. U.short_id(pid),
        agent = "root",
        status = "idle",
        virtual = true,
        started_at = 0,
      })
    end
  end

  local function sort_list(list)
    table.sort(list, function(a, b)
      local a_root = (a.is_root == true or a.role == "root")
      local b_root = (b.is_root == true or b.role == "root")
      if a_root ~= b_root then return a_root end
      local ra, rb = status_rank(a.status), status_rank(b.status)
      if ra ~= rb then return ra < rb end
      local ta, tb = a.started_at or 0, b.started_at or 0
      if ta ~= tb then return ta > tb end
      return (a.id or "") < (b.id or "")
    end)
  end

  sort_list(roots)
  local rows = {}

  local function walk(node, depth, prefix, is_last)
    table.insert(rows, { agent = node, depth = depth, prefix = prefix, is_last = is_last })
    local kids = children_by_parent[node.id]
    if kids then
      sort_list(kids)
      for i, kid in ipairs(kids) do
        local last = (i == #kids)
        local next_prefix
        if depth == 0 then
          next_prefix = last and "└─ " or "├─ "
        else
          local base = prefix:gsub("├─ $", "│  "):gsub("└─ $", "   ")
          next_prefix = base .. (last and "└─ " or "├─ ")
        end
        walk(kid, depth + 1, next_prefix, last)
      end
    end
  end

  for i, r in ipairs(roots) do walk(r, 0, "", i == #roots) end
  return rows
end

local function build_grouped_rows(rows)
  local function bucket_of(a)
    if a.status == "blocked" or a.status == "failed" then return 1 end
    if a.status == "working" or a.status == "starting" then return 2 end
    return 3
  end
  local bucket_titles = { "WAITING ON YOU", "WORKING", "DONE & IDLE" }
  local bucket_styles = { S.yellowb, S.cyanb, S.dim }
  local grouped = { {}, {}, {} }
  for _, r in ipairs(rows or {}) do
    table.insert(grouped[bucket_of(r.agent)], r)
  end
  local display = {}
  local ordered = {}
  for bi = 1, 3 do
    if #grouped[bi] > 0 then
      table.insert(display, { header = bucket_titles[bi], style = bucket_styles[bi] })
      for _, r in ipairs(grouped[bi]) do
        table.insert(ordered, r)
        table.insert(display, { row = r, row_idx = #ordered })
      end
    end
  end
  return ordered, display
end

local function refresh_preview(self)
  local rows = build_grouped_rows(self.cache.rows or {})
  local row = rows[self.state.selected or 1]
  if not row or not row.agent then
    self.cache.preview_lines = {}
    self.cache.preview_id = nil
    return
  end
  local a = row.agent
  if a.status == "closed" then
    self.cache.preview_lines = { "(pane closed)" }
    self.cache.preview_id = a.id
    return
  end
  local sid = a.session_id or board_session_id(self)
  local res = rex.block.call("com.superlogical.terminal", "format", {
    session_id = sid,
    block_id = a.id,
    format = "text",
    trim = true,
    unwrap = true,
  })
  local body = res and (res.content or res.data)
  if body and body ~= "" then
    local lines = U.split_lines(body)
    local start_idx = math.max(1, #lines - 60)
    local tail = {}
    for i = start_idx, #lines do table.insert(tail, lines[i]) end
    self.cache.preview_lines = tail
    self.cache.preview_id = a.id
  else
    self.cache.preview_lines = { "(no live screen output)" }
    self.cache.preview_id = a.id
  end
end

local function sync_live_blocks(self)
  ensure_state(self)
  local sid = board_session_id(self)
  if not sid then return end
  self.state.session_id = sid
  self.cache.last_sync_at = os.time()

  local view = rex.session.view{ session_id = sid }
  if not view or not view.windows then
    self.cache.rows = build_tree_rows(self)
    load_tasks_md(self)
    if self.state.tab == "docs" then load_project_doc(self) end
    refresh_preview(self)
    return
  end

  local alive = {}
  for _, win in ipairs(view.windows) do
    for _, layer in ipairs(win.layers or {}) do
      for _, blk in ipairs(layer.blocks or {}) do
        if blk.block_id then
          alive[blk.block_id] = {
            block_id = blk.block_id,
            window_id = win.window_id,
            window_label = win.label,
            label = blk.label,
            flavor = blk.flavor,
          }
        end
      end
    end
  end

  for id, a in pairs(self.state.agents) do
    if a.session_id == sid and not alive[id] and a.status ~= "closed" then
      a.status = "closed"
      a.finished_at = a.finished_at or os.time()
    end
  end

  for id, info in pairs(alive) do
    if info.flavor == "com.superlogical.terminal.shell" then
      -- Auto-register the project session's Root Orchestrator immediately even before its first status event
      local root_agent = info.label and info.label:match("^root %((.+)%)$")
      if root_agent and not self.state.agents[id] then
        self.state.agents[id] = {
          id = id,
          session_id = sid,
          role = "root",
          agent = root_agent,
          status = "idle",
          kind = "",
          msg = "orchestrator",
          cwd = self.state.project_root or "",
          project_root = self.state.project_root or "",
          is_root = true,
          started_at = os.time(),
        }
      end

      local ps = rex.block.call("com.superlogical.terminal", "program_status", {
        session_id = sid,
        block_id = id,
      })
      if ps and type(ps.records) == "table" then
        for _, rec in pairs(ps.records) do
          if type(rec) == "table" and rec.state then
            local a = self.state.agents[id]
            if not a and (rec.effective_app or rec.app) then
              local nice_role = info.label
              if not nice_role or nice_role == "" or nice_role == "shell" then
                if info.window_label and info.window_label ~= "" and not info.window_label:match("^Window %x+$") then
                  nice_role = info.window_label
                else
                  local tr = rex.block.call("com.superlogical.terminal", "title", { session_id = sid, block_id = id })
                  local t = (tr and tr.title) or ""
                  t = t:gsub("^Antigravity CLI%s*·%s*", ""):gsub("^%s+", ""):gsub("%s+$", "")
                  if t ~= "" and t ~= "agy" and t ~= "claude" and t ~= "shell" then
                    nice_role = U.trunc(t, 24)
                  else
                    nice_role = rec.effective_app or rec.app or U.short_id(id)
                  end
                end
              end
              a = {
                id = id,
                session_id = sid,
                window_id = info.window_id,
                role = nice_role,
                agent = rec.effective_app or rec.app or "terminal",
                status = normalize_state(rec.state),
                kind = rec.kind or "",
                msg = rec.msg or rec.title or "",
                started_at = os.time(),
              }
              self.state.agents[id] = a
            elseif a then
              a.window_id = info.window_id or a.window_id
              if not a.role or a.role == "" or a.role == "shell" then
                if info.label and info.label ~= "" and info.label ~= "shell" then
                  a.role = info.label
                elseif info.window_label and info.window_label ~= "" and not info.window_label:match("^Window %x+$") then
                  a.role = info.window_label
                else
                  local tr = rex.block.call("com.superlogical.terminal", "title", { session_id = sid, block_id = id })
                  local t = (tr and tr.title) or ""
                  t = t:gsub("^Antigravity CLI%s*·%s*", ""):gsub("^%s+", ""):gsub("%s+$", "")
                  if t ~= "" and t ~= "agy" and t ~= "claude" and t ~= "shell" then
                    a.role = U.trunc(t, 24)
                  end
                end
              end
              local new_st = normalize_state(rec.state)
              if a.status ~= "closed" and not a.report_locked then a.status = new_st end
              a.kind = rec.kind or ""
              if rec.msg and rec.msg ~= "" then a.msg = rec.msg end
              if (rec.effective_app or rec.app) and (not a.agent or a.agent == "root") then
                a.agent = rec.effective_app or rec.app
              end
            end
          end
        end
      end
    end
  end

  -- Flush any queued parent notifications when the parent is now idle/done
  for pid, queue in pairs(self.state.pending_notify) do
    if type(queue) == "table" and next(queue) ~= nil and alive[pid] then
      local idle = is_parent_idle(pid, sid)
      if idle then
        flush_pending_for_parent(self, pid, sid)
      end
    end
  end

  self.cache.rows = build_tree_rows(self)
  if self.state.selected > #self.cache.rows then
    self.state.selected = math.max(1, #self.cache.rows)
  end
  load_tasks_md(self)
  if self.state.tab == "docs" then load_project_doc(self) end
  refresh_preview(self)
end

local function create_worktree(cache, base_cwd, role, branch_override)
  local repo_root = U.detect_repo_root(cache, base_cwd)
  if not repo_root then
    return nil, nil, nil, "worktree requested, but cwd is not a git repo: " .. tostring(base_cwd)
  end
  U.ensure_git_exclude(repo_root, ".rex-worktrees/")

  WORKTREE_SEQ = (WORKTREE_SEQ + 1) % 1000
  local slug = U.slugify(role)
  local suffix = string.format("%04d-%03d", os.time() % 10000, WORKTREE_SEQ)
  local wt_root = repo_root .. "/.rex-worktrees"
  local wt_dir = wt_root .. "/" .. slug .. "-" .. suffix
  local branch = (branch_override and branch_override ~= "" and branch_override) or ("rex/" .. slug .. "-" .. suffix)

  if not U.is_valid_branch(branch, repo_root) then
    return nil, nil, nil, "invalid branch name: " .. tostring(branch)
  end

  -- Branch from base_cwd's HEAD so children spawned inside a project worktree branch off that project's branch
  rex.exec({ "mkdir", "-p", wt_root }, { timeout = 3 })
  local wr = rex.exec({ "git", "worktree", "add", "-b", branch, "--", wt_dir, "HEAD" }, { cwd = base_cwd, timeout = 15 })
  if not wr or not wr.ok then
    local msg = (wr and wr.stderr and wr.stderr ~= "" and wr.stderr) or "git worktree add failed"
    return nil, nil, nil, msg:gsub("%s+$", "")
  end
  return repo_root, wt_dir, branch, nil
end

local function spawn_child_block(self, opts)
  ensure_state(self)
  local agent_name = (opts.agent and opts.agent ~= "" and opts.agent) or U.default_agent()
  local role = (opts.role and opts.role ~= "" and opts.role) or (agent_name .. "-" .. tostring(os.time() % 1000))
  local host = (opts.host and opts.host ~= "" and opts.host) or ""

  local preset = U.PRESETS[agent_name]
  if not preset then
    return nil, "unknown agent preset '" .. tostring(agent_name)
      .. "' (supported: claude, codex, copilot, crush, gemini, opencode, pi, vibe, agy, shell)"
  end

  local base_cwd = (host ~= "") and (opts.cwd or "") or U.expand_home(opts.cwd)
  local cwd = base_cwd
  local project_root = base_cwd
  local worktree_path = ""
  local branch_name = ""

  if host == "" then
    local detected = U.detect_repo_root(self.cache, base_cwd)
    if detected then
      project_root = detected
      self.state.project_root = detected
    end
  end

  if opts.worktree == true or (opts.branch and opts.branch ~= "") then
    if host ~= "" then
      return nil, "--worktree/--branch cannot be created locally when --host '" .. host .. "' is set"
    end
    local root, wt, br, werr = create_worktree(self.cache, base_cwd, role, opts.branch)
    if not wt then return nil, werr end
    project_root = root
    self.state.project_root = root
    cwd = wt
    worktree_path = wt
    branch_name = br
  end

  local prompt = opts.prompt or ""
  local project_name = active_project_name(self) or ""
  local project_dir = ""
  if host == "" and project_name ~= "" then
    local ctx_files = project_context_files(project_name)
    if #ctx_files > 0 then
      project_dir = U.projects_data_dir() .. "/" .. project_name
      if agent_name ~= "shell" and prompt ~= "" then
        prompt = prompt .. "\n\n[Rex Project Context] Read " .. table.concat(ctx_files, ", ")
          .. " before starting. Include reusable learnings in your report or update " .. project_dir .. "/MEMORY.md directly."
      end
    end
  end

  local placement = (opts.placement and opts.placement ~= "" and opts.placement) or U.default_placement()
  local focus = (opts.focus == true)
  local parent_id = opts.parent_id or ""
  local notify_parent = (parent_id ~= "" and opts.notify_parent ~= false) or (opts.notify_parent == true)
  local extra = U.default_agent_args(agent_name)
  for _, v in ipairs(U.parse_json_array(opts.extra_args_json)) do
    table.insert(extra, v)
  end

  local sid = board_session_id(self)
  local parent_sid = sid
  if parent_id ~= "" then
    local pb = rex.block(parent_id)
    if pb and pb.session_id then
      sid = pb.session_id
      parent_sid = pb.session_id
    end
  end
  if not sid then return nil, "could not determine Rex session ID" end

  local cmd, inject_prompt_after = preset(prompt, extra)

  local env = {
    REX_PROJECTS_BOARD = self.id,
    REX_AGENT_ROLE = role,
    REX_AGENT_KIND = agent_name,
    REX_PROJECT_ROOT = project_root,
  }
  if parent_id ~= "" then env.REX_AGENT_PARENT = parent_id end
  if worktree_path ~= "" then
    env.REX_AGENT_WORKTREE = worktree_path
    env.REX_AGENT_BRANCH = branch_name
  end
  if project_name ~= "" then env.REX_PROJECT_NAME = project_name end
  if project_dir ~= "" then env.REX_PROJECT_DIR = project_dir end

  local block_opts = { env = env, exit = { on_completion = false } }
  if cwd ~= "" then block_opts.cwd = cwd end
  if cmd and #cmd > 0 then block_opts.command = cmd end

  local label_str = role .. " (" .. agent_name .. (host ~= "" and ("@" .. host) or "") .. ")"
  local layout_spec = { flavor = "com.superlogical.terminal.shell", label = label_str, options = block_opts }
  if host ~= "" then layout_spec.host = host end
  local layout = rex.layout.block(layout_spec)

  local res, err
  if placement == "tab" then
    res, err = rex.session.new_window{ session_id = sid, window_label = role, focus = focus, layout = layout }
  elseif placement == "split" then
    res, err = rex.session.new_split{
      session_id = sid, anchor_id = self.id, direction = "horizontal",
      side = "after", ratio = 0.45, focus = focus, layout = layout,
    }
  else
    local view = rex.session.view{ session_id = sid }
    local agents_win = nil
    if view and view.windows then
      for _, win in ipairs(view.windows) do
        if win.label == "Agents" then agents_win = win; break end
      end
    end
    if not agents_win then
      res, err = rex.session.new_window{ session_id = sid, window_label = "Agents", focus = focus, layout = layout }
    else
      local tiled = {}
      for _, layer in ipairs(agents_win.layers or {}) do
        if layer.kind == "tiled" then
          for _, blk in ipairs(layer.blocks or {}) do
            if blk.block_id then table.insert(tiled, blk.block_id) end
          end
        end
      end
      if #tiled == 0 then
        res, err = rex.session.new_window{ session_id = sid, window_label = "Agents", focus = focus, layout = layout }
      else
        local dir = (#tiled % 2 == 1) and "horizontal" or "vertical"
        res, err = rex.session.new_split{
          session_id = sid, anchor_id = tiled[#tiled], direction = dir,
          side = "after", ratio = 0.5, focus = focus, layout = layout,
        }
      end
    end
  end

  if not res or not res.block_ids or not res.block_ids[1] then
    return nil, "failed to create child pane: " .. tostring(err)
  end

  local child_id = res.block_ids[1]
  if parent_id ~= "" and not self.state.agents[parent_id] then
    self.state.agents[parent_id] = {
      id = parent_id, session_id = parent_sid, role = "root-" .. U.short_id(parent_id),
      agent = "root", status = "working", started_at = os.time(),
    }
  end

  local record = {
    id = child_id, session_id = sid, parent_id = parent_id, parent_session_id = parent_sid,
    role = role, agent = agent_name, host = host, cwd = cwd, project_root = project_root,
    worktree = worktree_path, branch = branch_name, status = "working", kind = "",
    msg = (opts.prompt and opts.prompt ~= "") and U.trunc(opts.prompt:gsub("\n", " "), 120) or "starting...",
    summary = "", artifacts = "", notify_parent = notify_parent, started_at = os.time(),
  }
  self.state.agents[child_id] = record
  self.cache.rows = build_tree_rows(self)

  if inject_prompt_after and prompt ~= "" then
    self:after(1.5, function()
      rex.block.call("com.superlogical.terminal", "input", {
        session_id = sid, block_id = child_id,
        parts = { { paste = prompt }, { key = "enter" } },
      })
    end)
  end

  emit_update(self, record, "spawned")
  self:redraw()
  return record, nil
end

-- Lifecycle
function Board:create()
  self.cache = self.cache or {}
  local had_level = (self.state.level == "all" or self.state.level == "project")
  ensure_state(self)
  if self.options then
    if self.options.project_root and self.options.project_root ~= "" then
      self.state.project_root = U.detect_repo_root(self.cache, self.options.project_root) or U.expand_home(self.options.project_root)
    end
    if self.options.project_name and self.options.project_name ~= "" then
      self.state.project_name = self.options.project_name
    end
    if self.options.view == "all" or self.options.view == "project" then
      self.state.level = self.options.view
    elseif not had_level then
      if self.state.project_root and self.state.project_root ~= "" then
        self.state.level = "project"
      else
        self.state.level = "all"
      end
    end
  elseif not had_level then
    self.state.level = (self.state.project_root and self.state.project_root ~= "") and "project" or "all"
  end
  update_title(self)

  self.cache.rows = build_tree_rows(self)
  self.cache.preview_lines = {}
  self.cache.gh_prs_by_repo = {}
  self.cache.hub_items = {}
  self.cache.is_floating = (self.options and self.options.floating == true) or false
  self.cache.flash = nil

  self:after(0.15, function()
    local lid = find_my_floating_layer(self)
    self.cache.is_floating = (lid ~= nil) or (self.options and self.options.floating == true) or false
    if self.state.level == "all" then
      R.refresh_projects(self)
    else
      sync_live_blocks(self)
    end
    self:redraw()
  end)

  self:after(1.0, function()
    if self.state.level == "project" then
      run_gh_sync_and_followups(self, false)
      self:redraw()
    end
  end)

  -- Level 2 fast local pane sync (only when zoomed into a project)
  self:every(2, function()
    if self.state.level == "project" then
      sync_live_blocks(self)
      self:redraw()
    end
  end)

  -- Level 1 cross-session sync (only when zoomed out to All Projects)
  self:every(10, function()
    if self.state.level == "all" then
      R.refresh_projects(self)
      self:redraw()
    end
  end)

  -- Passive GitHub PR sync + CI/conflict auto-followup (only when zoomed into a project)
  self:every(45, function()
    if self.state.level == "project" then
      run_gh_sync_and_followups(self, false)
      self:redraw()
    end
  end)
end

Board.on["terminal.program_status_changed"] = function(self, ev)
  ensure_state(self)
  local id, rec = ev.block_id, ev.record
  if not id or type(rec) ~= "table" then return end
  local new_st = normalize_state(rec.state)

  if (new_st == "idle" or new_st == "done") and self.state.pending_notify[id] then
    flush_pending_for_parent(self, id, ev.session_id or board_session_id(self))
  end

  local a = self.state.agents[id]
  if not a then
    if not (rec.effective_app or rec.app) then return end
    a = {
      id = id, session_id = ev.session_id or board_session_id(self),
      role = rec.title or rec.effective_app or rec.app or U.short_id(id),
      agent = rec.effective_app or rec.app or "agent",
      status = new_st, kind = rec.kind or "", msg = rec.msg or rec.title or "", started_at = os.time(),
    }
    self.state.agents[id] = a
  else
    local prev_st = a.status
    if not a.report_locked or new_st == "working" or new_st == "blocked" then
      a.status = new_st
      if new_st == "working" then a.report_locked = false end
    end
    a.kind = rec.kind or ""
    if rec.msg and rec.msg ~= "" then a.msg = rec.msg end
    if (rec.effective_app or rec.app) and (not a.agent or a.agent == "root") then
      a.agent = rec.effective_app or rec.app
    end
    if (new_st == "done" or new_st == "failed") and not a.finished_at then
      a.finished_at = os.time()
    end
    if a.notify_parent and prev_st ~= new_st
       and (new_st == "blocked" or new_st == "done" or new_st == "failed") then
      a.unread = true
      deliver_parent_notification(self, a, true)
    end
  end

  self.cache.rows = build_tree_rows(self)
  emit_update(self, a, "program_status")
  if self.state.level == "project" then self:redraw() end
end

Board.on["terminal.child_exited"] = function(self, ev)
  ensure_state(self)
  local a = self.state.agents[ev.block_id]
  if not a then return end
  a.exit_code = ev.exit_code
  a.finished_at = os.time()
  a.unread = true
  if not a.report_locked then
    if ev.exit_code == 0 then
      a.status = "done"
      if not a.summary or a.summary == "" then a.msg = "exited (0)" end
    else
      a.status = "failed"
      a.msg = ev.error or ("exited (" .. tostring(ev.exit_code) .. ")")
    end
  end
  if a.notify_parent then deliver_parent_notification(self, a, true) end
  self.cache.rows = build_tree_rows(self)
  emit_update(self, a, "child_exited")
  if self.state.level == "project" then self:redraw() end
end

Board.on["block_closed"] = function(self, ev)
  ensure_state(self)
  self.state.pending_notify[ev.block_id] = nil
  local a = self.state.agents[ev.block_id]
  if not a then return end
  a.status = "closed"
  a.finished_at = a.finished_at or os.time()
  self.cache.rows = build_tree_rows(self)
  emit_update(self, a, "block_closed")
  if self.state.level == "project" then self:redraw() end
end

-- Level 2 TUI drawing
local function draw_tasks_view(self, frame, w, body_top, body_bottom)
  local lines = self.cache.task_lines or {}
  local body_h = body_bottom - body_top + 1
  if body_h <= 0 then return end
  if #lines == 0 then
    frame:print(2, body_top + 1, S.dim("No TASKS.md yet for this project."))
    frame:print(2, body_top + 3, S.dim("Press 'a' to add a task, or 'e' to edit TASKS.md directly."))
    return
  end

  local sel = math.max(1, math.min(self.state.task_line or 1, #lines))
  self.state.task_line = sel
  local scroll = self.state.task_scroll or 0
  if sel - 1 < scroll then scroll = sel - 1 end
  if sel > scroll + body_h then scroll = sel - body_h end
  self.state.task_scroll = math.max(0, scroll)

  for row_i = 0, body_h - 1 do
    local y = body_top + row_i
    local idx = scroll + row_i + 1
    local raw = lines[idx]
    if raw then
      local display = raw:gsub("\t", "  ")
      if idx == sel then
        frame:print(1, y, S.revbold(U.pad_right(" " .. display, w)))
      elseif display:sub(1, 2) == "# " then
        frame:print(1, y, " ", S.cyanb(U.trunc(display, w - 2)))
      elseif display:sub(1, 3) == "## " then
        frame:print(1, y, " ", S.bold(U.trunc(display, w - 2)))
      elseif display:match("^%s*%- %[ %]") then
        local pre, rest = display:match("^(%s*%- %[ %])(.*)$")
        frame:print(1, y, " ", S.yellowb(pre), U.trunc(rest, w - #pre - 2))
      elseif display:match("^%s*%- %[[xX]%]") then
        local pre, rest = display:match("^(%s*%- %[[xX]%])(.*)$")
        frame:print(1, y, " ", S.green(pre), S.dim(U.trunc(rest, w - #pre - 2)))
      else
        frame:print(1, y, " ", S.dim(U.trunc(display, w - 2)))
      end
    end
  end
end

local function draw_docs_view(self, frame, w, body_top, body_bottom)
  local body_h = body_bottom - body_top + 1
  if body_h <= 0 then return end
  local is_mem = (self.state.doc_kind == "memory")
  local p_lbl = is_mem and S.dim(" PROJECT.md ") or S.revbold(" PROJECT.md ")
  local m_lbl = is_mem and S.revbold(" MEMORY.md ") or S.dim(" MEMORY.md ")
  frame:print(2, body_top, p_lbl, " ", m_lbl, "  ", S.dim(U.trunc("(m:switch  e:edit  o:viewer)", w - 28)))
  if body_top + 1 <= body_bottom then
    frame:print(1, body_top + 1, S.dim(string.rep("─", w)))
  end
  self.state.doc_scroll = U.draw_markdown_lines(
    frame, 2, body_top + 2, body_bottom, w - 2,
    self.cache.proj_doc_lines or {},
    self.state.doc_scroll
  )
end

local function draw_level_project(self, frame)
  local w, h = frame.width, frame.height
  local rows = self.cache.rows or build_tree_rows(self)
  self.cache.rows = rows

  local counts = { blocked = 0, working = 0, done = 0, failed = 0 }
  for _, a in pairs(self.state.agents) do
    if a.status == "blocked" then counts.blocked = counts.blocked + 1
    elseif a.status == "working" or a.status == "starting" then counts.working = counts.working + 1
    elseif a.status == "done" then counts.done = counts.done + 1
    elseif a.status == "failed" then counts.failed = counts.failed + 1 end
  end

  local pr_count = 0
  for _, entry in pairs(self.cache.gh_prs_by_repo or {}) do
    if entry.list then pr_count = pr_count + #entry.list end
  end

  local proj_name = active_project_name(self) or "session"
  local open_t = self.cache.open_tasks or 0
  local tab = self.state.tab or "agents"
  local t_agents = (tab == "agents") and S.revbold(" 1:Agents ") or S.dim(" 1:Agents ")
  local t_tasks  = (tab == "tasks")  and S.revbold(" 2:Tasks(" .. open_t .. ") ") or S.dim(" 2:Tasks(" .. open_t .. ") ")
  local t_docs   = (tab == "docs")   and S.revbold(" 3:Docs ") or S.dim(" 3:Docs ")
  local gh_badge = pr_count > 0 and S.magenta("  PR:" .. pr_count .. (self.cache.gh_capped and "+" or "")) or S.dim("")

  frame:print(
    1, 1,
    S.dim(" ‹ "), S.bold(U.trunc(proj_name, 18)), "  ",
    t_agents, " ", t_tasks, " ", t_docs, "  ",
    S.yellowb("▲" .. counts.blocked), " ",
    S.cyanb("●" .. counts.working), " ",
    S.green("✓" .. counts.done),
    gh_badge
  )
  frame:print(1, 2, S.dim(string.rep("─", w)))

  local body_top = 3
  local body_bottom = h - 2
  local body_h = body_bottom - body_top + 1

  if tab == "tasks" then
    draw_tasks_view(self, frame, w, body_top, body_bottom)
  elseif tab == "docs" then
    draw_docs_view(self, frame, w, body_top, body_bottom)
  elseif body_h > 0 then
    local sel = math.max(1, math.min(self.state.selected or 1, math.max(1, #rows)))
    self.state.selected = sel
    if #rows == 0 then
      frame:print(2, body_top + 1, S.dim("No active agents in this session yet."))
      frame:print(2, body_top + 3, S.dim("Press 'n' to spawn one, 'Tab' for Tasks/Docs, or Backspace for All Projects."))
      frame:print(2, body_top + 5, S.cyan(U.trunc("rex-project spawn --agent claude --role worker --worktree --prompt \"...\"", w - 3)))
    else
      local wide = (w >= 76)
      local list_w = wide and math.max(30, math.min(48, math.floor(w * 0.45))) or w
      local list_h = wide and body_h or math.max(3, math.min(math.floor(body_h * 0.42), #rows + 3))

      local ordered, display = build_grouped_rows(rows)
      self.cache.ordered_rows = ordered
      sel = math.max(1, math.min(self.state.selected or 1, math.max(1, #ordered)))
      self.state.selected = sel
      local sel_disp = 1
      for di, entry in ipairs(display) do
        if entry.row_idx == sel then sel_disp = di; break end
      end

      local scroll = self.state.list_scroll or 0
      if sel_disp - 1 < scroll then scroll = math.max(0, sel_disp - 2) end
      if sel_disp > scroll + list_h then scroll = sel_disp - list_h end
      self.state.list_scroll = math.max(0, scroll)

      for row_i = 0, list_h - 1 do
        local y = body_top + row_i
        local item = display[scroll + row_i + 1]
        if item then
          if item.header then
            frame:print(1, y, " ", item.style(U.trunc(item.header, list_w - 2)))
          else
            local r = item.row
            local a = r.agent
            local glyph, gstyle = status_glyph(a.status)
            local unread_sym = a.unread and "•" or " "
            local age = U.format_age(a.started_at, a.finished_at)
            local host_tag = (a.host and a.host ~= "") and ("@" .. a.host) or ""
            local tag = "[" .. (a.agent or "?") .. host_tag .. "]"
            local pr = G.pr_for_branch(self, a.project_root, a.branch)
            local pr_badge = ""
            if pr then
              local ci_sym = (pr.ci == "pass" and "✓") or (pr.ci == "fail" and "✗") or (pr.ci == "pending" and "…") or ""
              pr_badge = " #" .. tostring(pr.number) .. ci_sym
            end
            local line_text = unread_sym .. r.prefix .. glyph .. " " .. (a.role or U.short_id(a.id)) .. " " .. tag .. pr_badge
            if age ~= "" then line_text = line_text .. " " .. age end

            if item.row_idx == sel then
              frame:print(1, y, S.revbold(U.pad_right(line_text, list_w)))
            else
              local body_str = U.trunc((a.role or U.short_id(a.id)) .. " " .. tag .. pr_badge .. (age ~= "" and (" " .. age) or ""), list_w - #r.prefix - 4)
              local ustyle = a.unread and S.cyanb or S.dim
              frame:print(1, y, ustyle(unread_sym), S.dim(r.prefix), gstyle(glyph), " ", body_str)
            end
          end
        end
        if wide then frame:print(list_w + 1, y, S.dim("│")) end
      end

      local det_x = wide and (list_w + 3) or 1
      local det_w = wide and (w - det_x + 1) or w
      local det_top = wide and body_top or (body_top + list_h + 1)
      local det_h = body_bottom - det_top + 1

      if not wide and (body_top + list_h) <= body_bottom then
        frame:print(1, body_top + list_h, S.dim(string.rep("─", w)))
      end

      local sel_row = ordered[sel]
      if sel_row and det_h > 0 and det_w > 4 then
        local a = sel_row.agent
        local glyph, gstyle = status_glyph(a.status)
        local y = det_top
        frame:print(det_x, y, gstyle(glyph .. " " .. string.upper(a.status or "idle")), "  ", S.bold(U.trunc(a.role or U.short_id(a.id), det_w - 16)))
        y = y + 1

        if y <= body_bottom then
          local meta = "agent=" .. (a.agent or "?") .. "  id=" .. U.short_id(a.id)
          if a.host and a.host ~= "" then meta = meta .. "  host=" .. a.host end
          if a.parent_id and a.parent_id ~= "" then meta = meta .. "  parent=" .. U.short_id(a.parent_id) end
          if a.notify_parent then meta = meta .. "  [notify]" end
          frame:print(det_x, y, S.dim(U.trunc(meta, det_w)))
          y = y + 1
        end

        if a.cwd and a.cwd ~= "" and y <= body_bottom then
          local loc = (a.branch and a.branch ~= "") and ("branch: " .. a.branch .. "  (" .. a.cwd .. ")") or ("cwd: " .. a.cwd)
          frame:print(det_x, y, S.dim(U.trunc(loc, det_w)))
          y = y + 1
        end

        local pr = G.pr_for_branch(self, a.project_root, a.branch)
        if pr and y <= body_bottom then
          local cp, cs = G.ci_pill(pr.ci)
          local parts = {}
          if pr.draft then table.insert(parts, "draft") end
          if pr.review ~= "" then table.insert(parts, pr.review) end
          if pr.mergeable == "CONFLICTING" then table.insert(parts, "CONFLICT") end
          local extra = (#parts > 0 and (" [" .. table.concat(parts, ", ") .. "]") or "")
          frame:print(det_x, y, S.magenta("PR #" .. tostring(pr.number)), " ", cs(cp), " ", S.dim(U.trunc(extra .. " " .. pr.title, det_w - 18)))
          y = y + 1
        end

        local msg_line = (a.summary and a.summary ~= "" and ("report: " .. a.summary))
          or (a.msg and a.msg ~= "" and ("status: " .. a.msg))
        if msg_line and y <= body_bottom then
          local mstyle = (a.status == "blocked" and S.yellow) or (a.status == "done" and S.green) or (a.status == "failed" and S.red) or S.cyan
          frame:print(det_x, y, mstyle(U.trunc(msg_line:gsub("\n", " "), det_w)))
          y = y + 1
        end

        if y <= body_bottom then
          frame:print(det_x, y, S.dim(string.rep("─", det_w)))
          y = y + 1
        end

        local preview = self.cache.preview_lines or {}
        local avail = body_bottom - y + 1
        if avail > 0 then
          local pstart = math.max(1, #preview - avail + 1)
          for i = pstart, #preview do
            if y > body_bottom then break end
            frame:print(det_x, y, U.trunc(preview[i]:gsub("\t", "    "), det_w))
            y = y + 1
          end
        end
      end
    end
  end

  if self.cache.flash then
    frame:print(1, h - 1, S.yellow(U.trunc(" " .. self.cache.flash, w)))
  else
    frame:print(1, h - 1, S.dim(string.rep("─", w)))
  end

  local hints
  local close_hint = self.cache.is_floating and "  T:tab  q:close" or ""
  if tab == "tasks" then
    hints = " Backspace:projects  Tab/1-3:view  j/k:line  d:toggle [x]  s:spawn  a:add  e:edit" .. close_hint
  elseif tab == "docs" then
    hints = " Backspace:projects  Tab/1-3:view  m:PROJECT/MEMORY  d/u:scroll  o:view  e:edit" .. close_hint
  else
    hints = " Backspace:projects  Tab/1-3:view  Enter:focus  r:reply  v:diff  P:PR  O:open  n:spawn  x:stop" .. close_hint
  end
  frame:print(1, h, S.dim(U.trunc(hints, w)))
end

function Board:draw(frame)
  ensure_state(self)
  if frame.width < 12 or frame.height < 6 then return end
  if self.state.level == "all" then
    R.draw_level_all(self, frame)
  else
    draw_level_project(self, frame)
  end
end

-- Zoom transitions
local function zoom_out_to_all(self)
  self.state.level = "all"
  self.cache.flash = nil
  update_title(self)
  R.refresh_projects(self)
end

local function zoom_in_to_project(self, proj_root, initial_tab, proj_name)
  if proj_root and proj_root ~= "" then
    self.state.project_root = U.detect_repo_root(self.cache, proj_root) or U.expand_home(proj_root)
  end
  if proj_name and proj_name ~= "" then
    self.state.project_name = proj_name
  elseif proj_root and proj_root ~= "" then
    self.state.project_name = U.basename(self.state.project_root)
  end
  self.state.level = "project"
  self.state.tab = initial_tab or "agents"
  self.cache.flash = nil
  update_title(self)
  sync_live_blocks(self)
  if self.state.tab == "docs" then load_project_doc(self) end
  G.sync(self, false)
end

-- Keyboard handlers (routed by level and tab)
local function selected_agent(self)
  local rows = self.cache.ordered_rows or self.cache.rows or {}
  local r = rows[self.state.selected or 1]
  return r and r.agent or nil
end

local function selected_project(self)
  local items = self.cache.hub_items or {}
  return items[self.state.hub_selected or 1]
end

local function move_sel(self, delta)
  if self.state.level == "all" then
    local items = self.cache.hub_items or {}
    if #items == 0 then return end
    local nxt = math.max(1, math.min(#items, (self.state.hub_selected or 1) + delta))
    if nxt ~= self.state.hub_selected then
      self.state.hub_selected = nxt
      self.state.hub_doc_scroll = 0
      self.cache.flash = nil
      R.load_hub_preview(self)
    end
    return
  end
  if self.state.tab == "tasks" then
    local lines = self.cache.task_lines or {}
    if #lines == 0 then return end
    self.state.task_line = math.max(1, math.min(#lines, (self.state.task_line or 1) + delta))
    self.cache.flash = nil
    return
  end
  if self.state.tab == "docs" then
    self.state.doc_scroll = math.max(0, (self.state.doc_scroll or 0) + delta * 3)
    return
  end
  local rows = self.cache.rows or {}
  if #rows == 0 then return end
  local nxt = math.max(1, math.min(#rows, (self.state.selected or 1) + delta))
  if nxt ~= self.state.selected then
    self.state.selected = nxt
    self.cache.flash = nil
    refresh_preview(self)
  end
end

function Board.keys:j() move_sel(self, 1) end
function Board.keys:k() move_sel(self, -1) end
function Board.keys:down() move_sel(self, 1) end
function Board.keys:up() move_sel(self, -1) end

function Board.keys:backspace()
  if self.state.level == "project" then zoom_out_to_all(self) end
end
function Board.keys:escape()
  if self.state.level == "project" then
    zoom_out_to_all(self)
  else
    dismiss_if_floating(self)
  end
end
function Board.keys:q()
  dismiss_if_floating(self)
end
Board.keys["T"] = function(self)
  if self.cache.is_floating or find_my_floating_layer(self) then
    pop_out_to_tab(self)
  end
end
function Board.keys:h()
  if self.state.level == "project" then zoom_out_to_all(self) end
end
function Board.keys:left()
  if self.state.level == "project" then zoom_out_to_all(self) end
end

local function peek_selected_project(self)
  if self.state.level ~= "all" then return end
  local proj = selected_project(self)
  if not proj then return end
  local sid = board_session_id(self)
  local initial_tab = (proj.session_id == sid) and "agents" or "tasks"
  zoom_in_to_project(self, proj.path, initial_tab, proj.name)
end

function Board.keys:l() peek_selected_project(self) end
function Board.keys:right() peek_selected_project(self) end

local function set_sub_tab(self, idx)
  self.cache.flash = nil
  if self.state.level == "all" then
    local map = { "project", "memory", "tasks" }
    self.state.hub_tab = map[idx] or "project"
    self.state.hub_doc_scroll = 0
    R.load_hub_preview(self)
  else
    local map = { "agents", "tasks", "docs" }
    self.state.tab = map[idx] or "agents"
    if self.state.tab == "tasks" then load_tasks_md(self)
    elseif self.state.tab == "docs" then self.state.doc_scroll = 0; load_project_doc(self) end
  end
end

function Board.keys:tab()
  if self.state.level == "all" then
    local cur = self.state.hub_tab or "project"
    set_sub_tab(self, (cur == "project" and 2) or (cur == "memory" and 3) or 1)
  else
    local cur = self.state.tab or "agents"
    set_sub_tab(self, (cur == "agents" and 2) or (cur == "tasks" and 3) or 1)
  end
end

Board.keys["1"] = function(self) set_sub_tab(self, 1) end
Board.keys["2"] = function(self) set_sub_tab(self, 2) end
Board.keys["3"] = function(self) set_sub_tab(self, 3) end

function Board.keys:enter()
  if self.state.level == "all" then
    local proj = selected_project(self)
    if not proj then return end
    self.cache.flash = proj.active and ("Switching to " .. proj.name .. "...") or ("Launching " .. proj.name .. "...")
    self:redraw()
    local ok, err = R.open_or_jump(self, board_session_id(self), proj)
    if ok then
      if not dismiss_if_floating(self) then
        self.cache.flash = "Opened " .. proj.name
      end
    else
      self.cache.flash = "Open failed: " .. tostring(err)
    end
    return
  end
  if self.state.tab ~= "agents" then return end
  local a = selected_agent(self)
  if not a or a.status == "closed" then return end
  local sid = a.session_id or board_session_id(self)
  local target_win = a.window_id
  if not target_win or target_win == "" then
    local view = rex.session.view{ session_id = sid }
    if view and view.windows then
      for _, win in ipairs(view.windows) do
        for _, layer in ipairs(win.layers or {}) do
          for _, blk in ipairs(layer.blocks or {}) do
            if blk.block_id == a.id then
              target_win = win.window_id
              break
            end
          end
        end
        if target_win then break end
      end
    end
  end
  local ok, err = rex.session.focus_block{ session_id = sid, block_id = a.id }
  if ok and target_win and target_win ~= "" then
    R.switch_to_session(self, board_session_id(self), sid, target_win)
  end
  if ok then
    a.unread = false
    if not dismiss_if_floating(self) then
      self.cache.flash = "Focused " .. (a.role or U.short_id(a.id))
    end
  else
    self.cache.flash = "Focus failed: " .. tostring(err)
  end
end

function Board.keys:d()
  if self.state.level == "all" then
    self.state.hub_doc_scroll = (self.state.hub_doc_scroll or 0) + 8
    return
  end
  if self.state.tab == "docs" then
    self.state.doc_scroll = (self.state.doc_scroll or 0) + 8
    return
  end
  if self.state.tab ~= "tasks" then return end
  local lines, path = load_tasks_md(self)
  if self.cache.task_truncated then
    self.cache.flash = "TASKS.md exceeds 256 KB; press 'e' to edit in $EDITOR"
    return
  end
  local idx = self.state.task_line or 1
  local line = lines[idx]
  if not line then return end
  if line:match("^%s*%- %[ %]") then
    lines[idx] = line:gsub("^(%s*%- )%[ %]", "%1[x]", 1)
  elseif line:match("^%s*%- %[[xX]%]") then
    lines[idx] = line:gsub("^(%s*%- )%[[xX]%]", "%1[ ]", 1)
  else
    self.cache.flash = "Select a '- [ ]' checkbox line to toggle"
    return
  end
  U.write_text_atomic(path, table.concat(lines, "\n") .. "\n")
  load_tasks_md(self)
  self.cache.flash = "Updated TASKS.md"
end

function Board.keys:u()
  if self.state.level == "all" then
    self.state.hub_doc_scroll = math.max(0, (self.state.hub_doc_scroll or 0) - 8)
  elseif self.state.tab == "docs" then
    self.state.doc_scroll = math.max(0, (self.state.doc_scroll or 0) - 8)
  end
end

function Board.keys:m()
  if self.state.level == "project" and self.state.tab == "docs" then
    self.state.doc_kind = (self.state.doc_kind == "memory") and "project" or "memory"
    self.state.doc_scroll = 0
    load_project_doc(self)
  end
end

function Board.keys:o()
  local sid = board_session_id(self)
  if self.state.level == "all" then
    local proj = selected_project(self)
    if not proj then return end
    U.open_in_viewer(self, sid, self.cache.hub_doc_path or U.project_doc_path(proj.name, "project"))
  elseif self.state.tab == "docs" then
    U.open_in_viewer(self, sid, self.cache.proj_doc_path)
  elseif self.state.tab == "tasks" then
    U.open_in_viewer(self, sid, self.cache.task_path)
  end
end

function Board.keys:e()
  local sid = board_session_id(self)
  if self.state.level == "all" then
    local proj = selected_project(self)
    if not proj then return end
    U.open_in_editor(self, sid, self.cache.hub_doc_path or U.project_doc_path(proj.name, "project"), proj.path)
  elseif self.state.tab == "tasks" then
    local path, root = tasks_md_path(self)
    local dir = path:match("^(.+)/[^/]+$")
    if dir then rex.exec({ "mkdir", "-p", dir }, { timeout = 2 }) end
    if not U.file_exists(path) then U.write_text_atomic(path, "# Tasks\n\n- [ ] \n") end
    U.open_in_editor(self, sid, path, root or dir)
  elseif self.state.tab == "docs" then
    local pname = active_project_name(self)
    if not pname or pname == "" then return end
    local kind = (self.state.doc_kind == "memory") and "memory" or "project"
    local p = U.project_doc_path(pname, kind)
    local dir = p:match("^(.+)/[^/]+$")
    if dir then rex.exec({ "mkdir", "-p", dir }, { timeout = 2 }) end
    U.open_in_editor(self, sid, p, active_project_root(self) or dir)
  end
end

function Board.keys:a()
  if self.state.level == "all" then
    local spec = self:input{ title = "Add project path (e.g. ~/code/app [agent])" }
    if not spec or spec == "" then return end
    spec = spec:gsub("^%s+", ""):gsub("%s+$", "")
    local path_tok, agent_tok = spec, U.default_agent()
    local maybe_path, maybe_agent = spec:match("^(.-)%s+(%S+)$")
    if maybe_path and maybe_path ~= "" and U.PRESETS[maybe_agent] then
      path_tok, agent_tok = maybe_path, maybe_agent
    end
    local full = U.expand_home(path_tok)
    local r = rex.exec({ U.find_cli_bin(), "add", "--agent", agent_tok, "--", full }, { timeout = 6 })
    if r and r.ok then
      R.refresh_projects(self)
      self.cache.flash = "Added project: " .. full
    else
      self.cache.flash = "Add failed: " .. ((r and r.stderr and r.stderr:gsub("%s+$", "")) or "error")
    end
    return
  end

  if self.state.tab ~= "tasks" then return end
  local text = self:input{ title = "Add task to TASKS.md" }
  if not text or text == "" then return end
  local path = tasks_md_path(self)
  local dir = path:match("^(.+)/[^/]+$")
  if dir then rex.exec({ "mkdir", "-p", dir }, { timeout = 2 }) end
  local content, truncated = U.read_text(path, U.MAX_FILE_BYTES)
  if truncated then
    self.cache.flash = "TASKS.md exceeds 256 KB; press 'e' to edit in $EDITOR"
    return
  end
  if not content or content == "" then
    content = "# Tasks\n\n- [ ] " .. text .. "\n"
  else
    if content:sub(-1) ~= "\n" then content = content .. "\n" end
    content = content .. "- [ ] " .. text .. "\n"
  end
  U.write_text_atomic(path, content)
  load_tasks_md(self)
  self.state.task_line = #(self.cache.task_lines or {})
  self.cache.flash = "Added to TASKS.md"
end

Board.keys["A"] = function(self)
  if self.state.level ~= "all" then return end
  local proj = selected_project(self)
  if not proj then return end
  local next_agent = self:input{ title = "Default root agent for " .. proj.name .. " (claude/codex/agy/pi/opencode/shell)" }
  if not next_agent or next_agent == "" then return end
  if not U.PRESETS[next_agent] then
    self.cache.flash = "Unknown agent preset: " .. next_agent
    return
  end
  local reg, rerr = R.load_registry()
  if not reg then self.cache.flash = tostring(rerr); return end
  for _, e in ipairs(reg) do
    if e.name == proj.name then e.agent = next_agent end
  end
  R.save_registry(reg)
  R.refresh_projects(self)
  self.cache.flash = proj.name .. " default agent -> " .. next_agent
end

function Board.keys:s()
  if self.state.level ~= "project" or self.state.tab ~= "tasks" then return end
  local lines = self.cache.task_lines or {}
  local line = lines[self.state.task_line or 1]
  if not line or line:gsub("%s+", "") == "" then return end
  local task_text = line:gsub("^%s*%- %[.%]%s*", ""):gsub("^%s*%- %s*", "")
  local def_agent = U.default_agent()
  local spec = self:input{ title = "Agent for task (default: " .. def_agent .. ")" }
  if spec == nil then return end
  local agent_name = (spec ~= "" and spec:match("^(%S+)")) or def_agent
  local base_dir = active_project_root(self) or os.getenv("HOME")
  local use_wt = (U.detect_repo_root(self.cache, base_dir) ~= nil)
  local rec, err = spawn_child_block(self, {
    agent = agent_name, role = U.slugify(task_text):sub(1, 20), prompt = task_text,
    cwd = base_dir, worktree = use_wt, placement = U.default_placement(), focus = false,
  })
  self.cache.flash = rec and ("Spawned " .. rec.agent .. " (" .. rec.role .. ")") or ("Spawn failed: " .. tostring(err))
end

function Board.keys:r()
  if self.state.level ~= "project" or self.state.tab ~= "agents" then return end
  local a = selected_agent(self)
  if not a or a.status == "closed" then return end
  local text = self:input{ title = "Reply to " .. (a.role or U.short_id(a.id)) }
  if not text or text == "" then return end
  local sid = a.session_id or board_session_id(self)
  local ok, err = rex.block.call("com.superlogical.terminal", "input", {
    session_id = sid, block_id = a.id, parts = { { paste = text }, { key = "enter" } },
  })
  if ok then
    a.status = "working"; a.report_locked = false; a.unread = false
    self.cache.flash = "Sent reply to " .. (a.role or U.short_id(a.id))
  else
    self.cache.flash = "Send failed: " .. tostring(err)
  end
end

function Board.keys:v()
  if self.state.level ~= "project" or self.state.tab ~= "agents" then return end
  local a = selected_agent(self)
  if not a then return end
  if a.host and a.host ~= "" then
    self.cache.flash = "Local diff cannot inspect remote host @" .. a.host
    return
  end
  local target_dir = (a.worktree and a.worktree ~= "" and a.worktree) or a.cwd
  if not target_dir or target_dir == "" then
    self.cache.flash = "No directory recorded for " .. (a.role or U.short_id(a.id))
    return
  end
  local sid = a.session_id or board_session_id(self)
  local res, err = rex.session.new_split{
    session_id = sid, anchor_id = self.id, direction = "vertical", side = "after", ratio = 0.5, focus = true,
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      label = "diff:" .. (a.role or U.short_id(a.id)),
      options = {
        cwd = target_dir,
        command = U.diff_command(),
        exit = { on_completion = true },
      },
    },
  }
  if res then self.cache.flash = "Opened diff for " .. (a.role or U.short_id(a.id))
  else self.cache.flash = "Diff failed: " .. tostring(err) end
end

Board.keys["O"] = function(self)
  if self.state.level ~= "project" or self.state.tab ~= "agents" then return end
  local a = selected_agent(self)
  local pr = a and G.pr_for_branch(self, a.project_root, a.branch) or nil
  if not pr or not pr.url or pr.url == "" then
    self.cache.flash = "No open PR for selected agent (press 'P' to create one)"
    return
  end
  local r = open_url_cli(pr.url)
  self.cache.flash = (r and r.ok) and ("Opened PR #" .. tostring(pr.number)) or ("PR URL: " .. pr.url)
end

Board.keys["P"] = function(self)
  if self.state.level ~= "project" or self.state.tab ~= "agents" then return end
  local a = selected_agent(self)
  if not a then return end
  local title = self:input{ title = "PR title for " .. (a.role or U.short_id(a.id)) .. " (empty = --fill)" }
  if title == nil then return end
  self.cache.flash = "Pushing & creating PR..."
  self:redraw()
  local res, err = G.create_pr_for_agent(self, a, title)
  self.cache.flash = res and ((res.existed and "Existing PR: " or "Created PR: ") .. (res.url or ("#" .. tostring(res.number or "")))) or ("PR failed: " .. tostring(err))
end

function Board.keys:n()
  if self.state.level ~= "project" or self.state.tab ~= "agents" then return end
  local spec = self:input{ title = "Spawn (e.g. claude reviewer: check auth)" }
  if not spec or spec == "" then return end
  local agent_name, role, prompt = spec:match("^(%S+)%s+([^:]+):%s*(.+)$")
  if not agent_name then agent_name, prompt = spec:match("^(%S+)%s+(.+)$"); role = agent_name end
  if not agent_name then agent_name, role, prompt = spec, spec, "" end
  local base_dir = active_project_root(self) or os.getenv("HOME")
  local use_wt = (U.detect_repo_root(self.cache, base_dir) ~= nil)
  local rec, err = spawn_child_block(self, {
    agent = agent_name, role = role, prompt = prompt, cwd = base_dir,
    worktree = use_wt, placement = U.default_placement(), focus = false,
  })
  self.cache.flash = rec and ("Spawned " .. rec.role .. " (" .. U.short_id(rec.id) .. ")") or ("Spawn failed: " .. tostring(err))
end

function Board.keys:x()
  if self.state.level == "all" then
    local proj = selected_project(self)
    if not proj then return end
    local ans = self:input{ title = "Remove " .. proj.name .. " from Projects list? (y=yes; files untouched)" }
    if ans ~= "y" and ans ~= "yes" then return end
    local reg, rerr = R.load_registry()
    if not reg then self.cache.flash = tostring(rerr); return end
    local kept = {}
    for _, e in ipairs(reg) do
      if e.name ~= proj.name then table.insert(kept, e) end
    end
    R.save_registry(kept)
    R.refresh_projects(self)
    self.cache.flash = "Removed " .. proj.name
    return
  end

  if self.state.tab ~= "agents" then return end
  local a = selected_agent(self)
  if not a or a.virtual then return end
  if a.status == "closed" then
    self.state.agents[a.id] = nil
    self.cache.rows = build_tree_rows(self)
    self.cache.flash = "Removed " .. (a.role or U.short_id(a.id))
    return
  end
  local ans = self:input{ title = "Close " .. (a.role or U.short_id(a.id)) .. "? (c=ctrl+c, y=close)" }
  local sid = a.session_id or board_session_id(self)
  if ans == "c" then
    rex.block.call("com.superlogical.terminal", "input", { session_id = sid, block_id = a.id, parts = { { key = "ctrl+c" } } })
    self.cache.flash = "Sent Ctrl+C to " .. (a.role or U.short_id(a.id))
  elseif ans == "y" or ans == "yes" then
    close_block_cli(a.id)
    a.status = "closed"; a.finished_at = os.time()
    self.cache.rows = build_tree_rows(self)
    emit_update(self, a, "closed")
    self.cache.flash = "Closed " .. (a.role or U.short_id(a.id))
  end
end

function Board.keys:p()
  if self.state.level ~= "project" or self.state.tab ~= "agents" then return end
  ensure_state(self)
  local removed = 0
  for id, a in pairs(self.state.agents) do
    if a.status == "closed" or a.status == "done" or a.status == "failed" then
      self.state.agents[id] = nil
      removed = removed + 1
    end
  end
  self.cache.rows = build_tree_rows(self)
  self.cache.flash = "Pruned " .. tostring(removed) .. " agent(s)"
end

function Board.keys:f()
  if self.state.level == "all" then
    R.refresh_projects(self)
    self.cache.flash = "Refreshed projects"
  else
    sync_live_blocks(self)
    run_gh_sync_and_followups(self, true)
    self.cache.flash = self.cache.gh_error and ("Refreshed (GH: " .. self.cache.gh_error .. ")") or "Refreshed panes + GitHub"
  end
end

-- RPC Methods
Board.methods.spawn = {
  description = "Spawn a child agent in Rex (local, worktree, or remote --host) and register it under parent_id.",
  args = {
    agent = "string", role = "string?", prompt = "string?", cwd = "string?",
    parent_id = "string?", placement = "string?", worktree = "boolean?",
    branch = "string?", host = "string?", notify_parent = "boolean?",
    focus = "boolean?", extra_args_json = "string?",
  },
  run = function(self, args)
    local rec, err = spawn_child_block(self, args)
    if not rec then return { ok = false, error = err } end
    return {
      ok = true, block_id = rec.id, session_id = rec.session_id, parent_id = rec.parent_id,
      role = rec.role, agent = rec.agent, host = rec.host or "", cwd = rec.cwd,
      worktree = rec.worktree or "", branch = rec.branch or "", status = rec.status, board_id = self.id,
    }
  end,
}

Board.methods.report = {
  description = "Report structured status (working, blocked, done, failed) from a child agent and optionally wake parent.",
  args = { block_id = "string", status = "string", summary = "string", artifacts = "string?", notify = "boolean?" },
  run = function(self, args)
    ensure_state(self)
    local a = find_agent(self, args.block_id)
    local st = normalize_state(args.status)
    if not a then
      a = { id = args.block_id, session_id = board_session_id(self), role = U.short_id(args.block_id), agent = "agent", started_at = os.time() }
      self.state.agents[args.block_id] = a
    end
    a.status = st; a.summary = args.summary or ""; a.msg = args.summary or ""
    if args.artifacts and args.artifacts ~= "" then a.artifacts = args.artifacts end
    if st == "done" or st == "failed" then
      a.finished_at = os.time(); a.report_locked = true; a.unread = true
      if st == "done" and a.branch and a.branch ~= "" then
        self:after(0.2, function() run_gh_sync_and_followups(self, true, a.project_root); self:redraw() end)
      end
    elseif st == "blocked" then
      a.report_locked = true; a.unread = true
    else
      a.report_locked = false
    end
    local notified, notify_reason = false, "disabled"
    if args.notify == true or a.notify_parent then
      notified, notify_reason = deliver_parent_notification(self, a, true)
    end
    self.cache.rows = build_tree_rows(self)
    emit_update(self, a, "report")
    self:redraw()
    return {
      ok = true, block_id = a.id, status = a.status, summary = a.summary,
      notified_parent = notified, notify_reason = notify_reason,
    }
  end,
}

Board.methods.send = {
  description = "Send a prompt or reply into an agent's terminal pane.",
  args = { block_id = "string", text = "string", submit = "boolean?" },
  run = function(self, args)
    local a = find_agent(self, args.block_id)
    local target_id = a and a.id or args.block_id
    local sid = (a and a.session_id) or board_session_id(self)
    local parts = { { paste = args.text } }
    if args.submit ~= false then table.insert(parts, { key = "enter" }) end
    local res, err = rex.block.call("com.superlogical.terminal", "input", { session_id = sid, block_id = target_id, parts = parts })
    if not res then return { ok = false, error = tostring(err) } end
    if a then a.status = "working"; a.report_locked = false; self:redraw() end
    return { ok = true, block_id = target_id }
  end,
}

Board.methods.list = {
  description = "Return the session's agent tree and cached GitHub PR/CI status.",
  run = function(self)
    if not self.cache.last_sync_at or (os.time() - self.cache.last_sync_at) >= 2 then
      sync_live_blocks(self)
    end
    local out = {}
    for _, r in ipairs(self.cache.rows or build_tree_rows(self)) do
      local a = r.agent
      table.insert(out, {
        block_id = a.id, parent_id = a.parent_id or "", depth = r.depth,
        role = a.role or "", agent = a.agent or "", host = a.host or "",
        status = a.status or "idle", kind = a.kind or "", cwd = a.cwd or "",
        worktree = a.worktree or "", branch = a.branch or "",
        pr = G.pr_for_branch(self, a.project_root, a.branch),
        msg = a.msg or "", summary = a.summary or "", artifacts = a.artifacts or "",
        exit_code = a.exit_code, notify_parent = a.notify_parent == true,
        started_at = a.started_at, finished_at = a.finished_at, virtual = a.virtual == true,
      })
    end
    return { board_id = self.id, session_id = board_session_id(self), project_root = self.state.project_root or "", agents = out }
  end,
}

Board.methods.get = {
  description = "Return one agent's record, PR status, and recent screen tail.",
  args = { block_id = "string", lines = "number?" },
  run = function(self, args)
    local a = find_agent(self, args.block_id)
    if not a then return { ok = false, error = "agent not found: " .. tostring(args.block_id) } end
    local tail = ""
    local sid = a.session_id or board_session_id(self)
    if a.status ~= "closed" then
      local res = rex.block.call("com.superlogical.terminal", "format", {
        session_id = sid, block_id = a.id, format = "text", trim = true, unwrap = true,
      })
      local body = res and (res.content or res.data)
      if body and body ~= "" then
        local all = U.split_lines(body)
        local n = math.max(1, math.min(1000, math.floor(args.lines or 40)))
        local slice = {}
        for i = math.max(1, #all - n + 1), #all do table.insert(slice, all[i]) end
        tail = table.concat(slice, "\n")
      end
    end
    return {
      ok = true, block_id = a.id, parent_id = a.parent_id or "", role = a.role or "",
      agent = a.agent or "", host = a.host or "", status = a.status or "idle",
      cwd = a.cwd or "", worktree = a.worktree or "", branch = a.branch or "",
      pr = G.pr_for_branch(self, a.project_root, a.branch),
      msg = a.msg or "", summary = a.summary or "", artifacts = a.artifacts or "",
      exit_code = a.exit_code, tail = tail,
    }
  end,
}

Board.methods.close_agent = {
  description = "Close an agent's terminal pane, safely remove its git worktree (refusing if dirty unless force=true), and mark it closed.",
  args = { block_id = "string", remove_worktree = "boolean?", force = "boolean?" },
  run = function(self, args)
    local a = find_agent(self, args.block_id)
    local target_id = a and a.id or args.block_id
    local closed_ok, err = true, nil
    if not a or a.status ~= "closed" then
      local r, exec_err = close_block_cli(target_id)
      if not r or not r.ok then
        local msg = (r and r.stderr and r.stderr ~= "" and r.stderr:gsub("%s+$", "")) or tostring(exec_err or "block close failed")
        if not msg:lower():find("not found", 1, true) then
          closed_ok = false; err = msg
        end
      end
    end
    local wt_removed, dirty = false, false
    if closed_ok and a then
      a.status = "closed"; a.finished_at = a.finished_at or os.time(); a.unread = false
      if args.remove_worktree == true and a.worktree and a.worktree ~= "" and a.project_root and a.project_root ~= "" then
        if args.force ~= true then
          local sr = rex.exec({ "git", "status", "--porcelain" }, { cwd = a.worktree, timeout = 5 })
          if sr and sr.ok and sr.stdout and sr.stdout:gsub("%s+", "") ~= "" then
            dirty = true
            err = "worktree has uncommitted changes; commit, stash, or pass --force"
          end
        end
        if not dirty then
          local cmd = { "git", "worktree", "remove" }
          if args.force == true then table.insert(cmd, "--force") end
          table.insert(cmd, "--")
          table.insert(cmd, a.worktree)
          local wr = rex.exec(cmd, { cwd = a.project_root, timeout = 10 })
          wt_removed = (wr and wr.ok == true)
          if not wt_removed then
            err = (wr and wr.stderr and wr.stderr ~= "" and wr.stderr:gsub("%s+$", "")) or "git worktree remove failed"
          end
        end
      end
      self.cache.rows = build_tree_rows(self)
      emit_update(self, a, "closed")
      self:redraw()
    end
    if not closed_ok or dirty then
      return { ok = false, block_id = target_id, block_closed = closed_ok, worktree_removed = wt_removed, dirty = dirty, error = tostring(err) }
    end
    return { ok = true, block_id = target_id, worktree_removed = wt_removed }
  end,
}

Board.methods.set_view = {
  description = "Switch this block between Level 1 ('all') and Level 2 ('project').",
  args = { view = "string", project_root = "string?", project_name = "string?", tab = "string?" },
  run = function(self, args)
    if args.view == "all" then
      zoom_out_to_all(self)
    else
      zoom_in_to_project(self, args.project_root, args.tab, args.project_name)
    end
    self:redraw()
    return { ok = true, level = self.state.level, tab = self.state.tab }
  end,
}

Board.methods.prune = {
  title = "Prune Finished Agents",
  description = "Remove finished and closed agents from the board.",
  run = function(self)
    ensure_state(self)
    local removed = 0
    for id, a in pairs(self.state.agents) do
      if a.status == "closed" or a.status == "done" or a.status == "failed" then
        self.state.agents[id] = nil
        removed = removed + 1
      end
    end
    self.cache.rows = build_tree_rows(self)
    self:redraw()
    return { pruned = removed }
  end,
}

Board.methods.refresh = {
  title = "Refresh Rex Projects",
  description = "Refresh current view (All Projects or live session panes and GitHub PRs).",
  run = function(self)
    if self.state.level == "all" then
      R.refresh_projects(self)
      self:redraw()
      return { count = #(self.cache.hub_items or {}) }
    else
      sync_live_blocks(self)
      G.sync(self, true)
      self:redraw()
      return { count = #(self.cache.rows or {}) }
    end
  end,
}
