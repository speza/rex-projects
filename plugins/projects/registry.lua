-- rex-projects-managed
-- Level 1 (All Projects): registry persistence, cross-session status, session jump, and TUI rendering.
local M = {}

function M.new(U)
  local S = U.S
  local REGISTRY_PATH = U.rex_config_dir() .. "/projects.json"
  local R = {}

  R.REGISTRY_PATH = REGISTRY_PATH

  function R.load_registry()
    if not U.file_exists(REGISTRY_PATH) then
      return {}, nil
    end
    local raw = U.read_text(REGISTRY_PATH, U.MAX_FILE_BYTES)
    if not raw or raw:gsub("%s+", "") == "" then
      return {}, nil
    end
    local ok, list = pcall(rex.json.decode, raw)
    if not ok or type(list) ~= "table" then
      return nil, "projects.json is corrupt; fix it before editing"
    end
    return list, nil
  end

  function R.save_registry(list)
    local dir = REGISTRY_PATH:match("^(.+)/[^/]+$")
    if dir then rex.exec({ "mkdir", "-p", dir }, { timeout = 2 }) end
    local encoded = (#list == 0) and "[]" or rex.json.encode(list, { indent = true })
    return U.write_text_atomic(REGISTRY_PATH, encoded .. "\n")
  end

  function R.count_tasks(proj_name)
    local tpath = U.project_doc_path(proj_name, "tasks")
    local raw = tpath and U.read_text(tpath, U.MAX_FILE_BYTES) or nil
    if not raw or raw == "" then return 0, 0 end
    local open_n, done_n = 0, 0
    for _, line in ipairs(U.split_lines(raw)) do
      if line:match("^%s*%- %[ %]") then open_n = open_n + 1
      elseif line:match("^%s*%- %[[xX]%]") then done_n = done_n + 1 end
    end
    return open_n, open_n + done_n
  end

  local function owning_client_id(self, sid)
    if sid then
      local sz = rex.block.call("com.superlogical.terminal", "size", {
        session_id = sid,
        block_id = self.id,
      })
      if sz and sz.owner and sz.owner ~= "" then
        return sz.owner
      end
    end
    local r = rex.exec({ U.find_rex_bin(), "client", "ls", "--json" }, { timeout = 4 })
    if r and r.ok and r.stdout then
      local ok, parsed = pcall(rex.json.decode, r.stdout)
      if ok and parsed and type(parsed.clients) == "table" then
        for _, c in ipairs(parsed.clients) do
          if c.info and c.info.kind == "app" and c.connection_state == "connected" then
            return c.client_id
          end
        end
      end
    end
    return nil
  end

  function R.switch_to_session(self, current_sid, session_id, window_id)
    local cid = owning_client_id(self, current_sid)
    if not cid then return false, "no connected Rex app client found" end
    local args = { session_id = session_id }
    if window_id and window_id ~= "" then
      args.window_id = window_id
    end
    local payload = rex.json.encode({
      client_id = cid,
      action = "session.select",
      args = args,
      origin = "api",
    })
    local r = rex.exec({ U.find_rex_bin(), "api", "call", "client.perform", payload }, { timeout = 6 })
    if r and r.ok then return true, nil end
    local err = (r and r.stderr and r.stderr ~= "" and r.stderr:gsub("%s+$", "")) or "session.select failed"
    return false, err
  end

  local function fetch_sessions_map()
    local r = rex.exec({ U.find_rex_bin(), "session", "ls", "--json" }, { timeout = 4 })
    if not r or not r.ok or not r.stdout then return {} end
    local ok, parsed = pcall(rex.json.decode, r.stdout)
    if not ok or type(parsed) ~= "table" then return {} end
    local list = parsed.sessions or parsed
    local by_label = {}
    for _, s in ipairs(list) do
      if type(s) == "table" and s.session_id and s.label and s.label ~= "" then
        by_label[s.label] = s
      end
    end
    return by_label
  end

  local function query_session_agents(session_id)
    local rex_bin = U.find_rex_bin()
    local r = rex.exec({ rex_bin, "block", "ls", "-s", session_id, "--json" }, { timeout = 3 })
    if not r or not r.ok or not r.stdout then return nil end
    local ok, parsed = pcall(rex.json.decode, r.stdout)
    if not ok or type(parsed) ~= "table" then return nil end
    local board_id = nil
    for _, blk in ipairs(parsed.blocks or {}) do
      if blk.flavor == "custom.projects.board" then
        board_id = blk.block_id
        break
      end
    end
    if not board_id then return nil end

    local lr = rex.exec({ rex_bin, "block", "call", "-s", session_id, "-b", board_id, "list" }, { timeout = 3 })
    if not lr or not lr.ok or not lr.stdout then return nil end
    local lok, res = pcall(rex.json.decode, lr.stdout)
    if not lok or not res or type(res.agents) ~= "table" then return nil end

    local counts = { blocked = 0, working = 0, done = 0, failed = 0, total = 0 }
    for _, a in ipairs(res.agents) do
      if not a.virtual then
        counts.total = counts.total + 1
        if a.status == "blocked" then counts.blocked = counts.blocked + 1
        elseif a.status == "working" or a.status == "starting" then counts.working = counts.working + 1
        elseif a.status == "done" then counts.done = counts.done + 1
        elseif a.status == "failed" then counts.failed = counts.failed + 1 end
      end
    end
    return counts, board_id
  end

  function R.load_hub_preview(self)
    local items = self.cache.hub_items or {}
    local it = items[self.state.hub_selected or 1]
    if not it then
      self.cache.hub_doc_lines = {}
      self.cache.hub_doc_path = nil
      return
    end
    local tab = self.state.hub_tab or "project"
    local p = U.project_doc_path(it.name, tab)
    self.cache.hub_doc_path = p
    local content, truncated = U.read_text(p, U.MAX_FILE_BYTES)
    if content and content ~= "" then
      local lines = U.split_lines(content)
      if truncated then
        table.insert(lines, "... (truncated at 256 KB; press 'e' to edit full file)")
      end
      self.cache.hub_doc_lines = lines
    else
      self.cache.hub_doc_lines = { "(No " .. tostring(p) .. " yet; press 'e' to create or edit)" }
    end
  end

  function R.refresh_projects(self)
    local reg, rerr = R.load_registry()
    if not reg then
      self.cache.registry_error = rerr
      self.cache.hub_items = {}
      self.cache.hub_doc_lines = {}
      return
    end
    self.cache.registry_error = nil

    local sessions = fetch_sessions_map()
    local items = {}
    for _, entry in ipairs(reg) do
      local p = U.expand_home(entry.path)
      local label = entry.session_label or entry.name or U.basename(p)
      local proj_name = entry.name or label
      local sess = sessions[label]
      local open_tasks, total_tasks = R.count_tasks(proj_name)
      table.insert(items, {
        name = proj_name,
        session_label = label,
        path = p,
        worktree = entry.worktree and entry.worktree ~= "" and U.expand_home(entry.worktree) or nil,
        branch = entry.branch and entry.branch ~= "" and entry.branch or nil,
        agent = entry.agent or U.default_agent(),
        last_opened = entry.last_opened or 0,
        active = (sess ~= nil),
        session_id = sess and sess.session_id or nil,
        board_id = nil,
        agents = nil,
        open_tasks = open_tasks,
        total_tasks = total_tasks,
      })
    end

    table.sort(items, function(a, b)
      if a.active ~= b.active then return a.active end
      local ab = (a.agents and a.agents.blocked or 0) > 0
      local bb = (b.agents and b.agents.blocked or 0) > 0
      if ab ~= bb then return ab end
      if (a.last_opened or 0) ~= (b.last_opened or 0) then
        return (a.last_opened or 0) > (b.last_opened or 0)
      end
      return a.name < b.name
    end)

    local queried = 0
    self.cache.hub_agents_capped = false
    for _, it in ipairs(items) do
      if it.active and it.session_id then
        if queried < U.MAX_ACTIVE_QUERIES then
          queried = queried + 1
          it.agents, it.board_id = query_session_agents(it.session_id)
        else
          self.cache.hub_agents_capped = true
        end
      end
    end

    self.cache.hub_items = items
    if (self.state.hub_selected or 1) > #items then
      self.state.hub_selected = math.max(1, #items)
    end
    R.load_hub_preview(self)
  end

  function R.open_or_jump(self, current_sid, proj)
    if not proj then return false, "no project selected" end
    if proj.active and proj.session_id then
      local reg = R.load_registry()
      if reg then
        for _, e in ipairs(reg) do
          if e.name == proj.name then
            e.last_opened = os.time()
          end
        end
        R.save_registry(reg)
      end
      return R.switch_to_session(self, current_sid, proj.session_id)
    end

    local r = rex.exec({
      U.find_cli_bin(), "open",
      "--name", proj.session_label or proj.name,
      "--agent", proj.agent or U.default_agent(),
      "--no-switch",
      "--json",
      "--", proj.path,
    }, { timeout = 12 })
    if not r or not r.ok then
      local err = (r and r.stderr and r.stderr ~= "" and r.stderr:gsub("%s+$", "")) or "failed to open project"
      return false, err
    end
    local ok, parsed = pcall(rex.json.decode, r.stdout or "")
    local target_sid = ok and parsed and parsed.session_id or nil
    R.refresh_projects(self)
    if target_sid then
      return R.switch_to_session(self, current_sid, target_sid)
    end
    return true, nil
  end

  function R.draw_level_all(self, frame)
    local w, h = frame.width, frame.height
    local items = self.cache.hub_items or {}
    local active_n = 0
    for _, it in ipairs(items) do
      if it.active then active_n = active_n + 1 end
    end

    local tab = self.state.hub_tab or "project"
    local t1 = (tab == "project") and S.revbold(" 1:PROJECT ") or S.dim(" 1:PROJECT ")
    local t2 = (tab == "memory") and S.revbold(" 2:MEMORY ") or S.dim(" 2:MEMORY ")
    local t3 = (tab == "tasks") and S.revbold(" 3:TASKS ") or S.dim(" 3:TASKS ")

    frame:print(
      1, 1,
      S.bold(" Projects"), "  ",
      S.greenb("●" .. active_n), " ",
      S.dim("/" .. tostring(#items)), "  ",
      t1, " ", t2, " ", t3
    )
    frame:print(1, 2, S.dim(string.rep("─", w)))

    local body_top = 3
    local body_bottom = h - 2
    local body_h = body_bottom - body_top + 1

    if body_h > 0 then
      if self.cache.registry_error then
        frame:print(2, body_top + 1, S.red(U.trunc(self.cache.registry_error, w - 3)))
        frame:print(2, body_top + 3, S.dim(U.trunc("Path: " .. REGISTRY_PATH, w - 3)))
      elseif #items == 0 then
        frame:print(2, body_top + 1, S.dim("No Rex Projects registered yet."))
        frame:print(2, body_top + 3, S.dim("Press 'a' to add a repo path, or run:"))
        frame:print(2, body_top + 4, S.cyan(U.trunc("rex-project open ~/path/to/repo --agent claude", w - 3)))
      else
        local sel = math.max(1, math.min(self.state.hub_selected or 1, #items))
        self.state.hub_selected = sel

        local wide = (w >= 76)
        local list_w = wide and math.max(30, math.min(46, math.floor(w * 0.42))) or w
        local list_h = wide and body_h or math.max(3, math.min(math.floor(body_h * 0.40), #items + 1))

        local scroll = self.state.hub_scroll or 0
        if sel - 1 < scroll then scroll = sel - 1 end
        if sel > scroll + list_h then scroll = sel - list_h end
        self.state.hub_scroll = math.max(0, scroll)

        for row_i = 0, list_h - 1 do
          local y = body_top + row_i
          local idx = scroll + row_i + 1
          local it = items[idx]
          if it then
            local glyph = it.active and "●" or "○"
            local gstyle = it.active and S.greenb or S.dim
            local badges = ""
            if it.agents then
              if it.agents.blocked > 0 then badges = badges .. " ▲" .. it.agents.blocked end
              if it.agents.working > 0 then badges = badges .. " ●" .. it.agents.working end
            end
            if it.open_tasks > 0 then badges = badges .. " T:" .. it.open_tasks end
            local line = " " .. glyph .. " " .. it.name .. " [" .. (it.agent or "claude") .. "]" .. badges
            if idx == sel then
              frame:print(1, y, S.revbold(U.pad_right(line, list_w)))
            else
              local rest = U.trunc(it.name .. " [" .. (it.agent or "claude") .. "]" .. badges, list_w - 4)
              frame:print(1, y, " ", gstyle(glyph), " ", rest)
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

        local cur = items[sel]
        if cur and det_h > 0 and det_w > 4 then
          local y = det_top
          local st_str = cur.active and "ACTIVE" or "STOPPED"
          local st_style = cur.active and S.greenb or S.dim
          frame:print(det_x, y, S.bold(U.trunc(cur.name, det_w - 14)), "  ", st_style(st_str))
          y = y + 1

          if y <= body_bottom then
            local loc = cur.path .. "  (" .. (cur.agent or "claude") .. (cur.branch and (", " .. cur.branch) or "") .. ")"
            frame:print(det_x, y, S.dim(U.trunc(loc, det_w)))
            y = y + 1
          end

          if cur.agents and y <= body_bottom then
            frame:print(
              det_x, y,
              S.dim("agents: "),
              S.yellowb("▲" .. cur.agents.blocked), " ",
              S.cyanb("●" .. cur.agents.working), " ",
              S.green("✓" .. cur.agents.done), "  ",
              S.dim("tasks: " .. cur.open_tasks .. "/" .. cur.total_tasks)
            )
            y = y + 1
          elseif y <= body_bottom then
            frame:print(det_x, y, S.dim("tasks: " .. cur.open_tasks .. " open / " .. cur.total_tasks .. " total"))
            y = y + 1
          end

          if y <= body_bottom then
            frame:print(det_x, y, S.dim(string.rep("─", det_w)))
            y = y + 1
          end

          self.state.hub_doc_scroll = U.draw_markdown_lines(
            frame, det_x, y, body_bottom, det_w,
            self.cache.hub_doc_lines or {},
            self.state.hub_doc_scroll
          )
        end
      end
    end

    if self.cache.flash then
      frame:print(1, h - 1, S.yellow(U.trunc(" " .. self.cache.flash, w)))
    elseif self.cache.hub_agents_capped then
      frame:print(1, h - 1, S.dim(U.trunc(" Live agent counts capped at top " .. tostring(U.MAX_ACTIVE_QUERIES) .. " active sessions", w)))
    else
      frame:print(1, h - 1, S.dim(string.rep("─", w)))
    end
    local hints
    if self.cache.is_floating then
      hints = " Enter:open  l:peek  T:tab  q/Esc:close  Tab/1-3:doc  o:view  e:edit  a:add  A:agent  x:rm"
    else
      hints = " Enter:jump/open  l:peek  j/k:sel  Tab/1-3:doc  d/u:scroll  o:view  e:edit  a:add  A:agent  x:rm  f:sync"
    end
    frame:print(1, h, S.dim(U.trunc(hints, w)))
  end

  return R
end

return M
