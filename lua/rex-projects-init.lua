-- rex-projects-managed
-- Loaded from ~/.config/rex/init.lua by rex-projects scripts/install.sh.
local function rex_config_dir()
  local xdg = os.getenv("XDG_CONFIG_HOME")
  if xdg and xdg ~= "" then return xdg .. "/rex" end
  return (os.getenv("HOME") or "") .. "/.config/rex"
end

local function file_exists(path)
  local f = io.open(path, "r")
  if f then f:close(); return true end
  return false
end

local function file_url_to_path(url)
  if not url or url == "" then return nil end
  local path = url:match("^file://[^/]*(/.*)$")
  if not path then return url end
  return path:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end)
end

local function focused_pwd(ctx)
  local dir = os.getenv("HOME") or "/"
  if ctx and ctx.block_id and ctx.session_id then
    local res = rex.block.call("com.superlogical.terminal", "pwd", {
      session_id = ctx.session_id,
      block_id = ctx.block_id,
    })
    if res and res.pwd then
      dir = file_url_to_path(res.pwd) or dir
    end
  end
  return dir
end

local function find_rex_project_bin()
  local loc = (os.getenv("HOME") or "") .. "/.local/bin/rex-project"
  if file_exists(loc) then return loc end
  local r = rex.exec({ "sh", "-c", "command -v rex-project" }, { timeout = 2 })
  if r and r.ok and r.stdout and r.stdout ~= "" then
    return (r.stdout:gsub("%s+$", ""))
  end
  return "rex-project"
end

local cfg_dir = rex_config_dir()
local has_gitview = file_exists(cfg_dir .. "/gitview/init.lua")

rex.plugin { name = "projects", module = "projects" }
if has_gitview then
  rex.plugin { name = "gitview", module = "gitview" }
end

rex.action({
  name = "toggle_projects",
  title = "Toggle Projects",
  category = "Projects",
  keywords = "projects overlay popup hub agents sessions memory project.md tasks.md rex-project",
  run = function(ctx)
    local sid = ctx and ctx.session_id or nil
    if sid then
      local view = rex.session.view({ session_id = sid })
      if view and view.windows then
        for _, win in ipairs(view.windows) do
          for _, layer in ipairs(win.layers or {}) do
            if layer.kind ~= "tiled" and layer.layer_id then
              for _, blk in ipairs(layer.blocks or {}) do
                if blk.flavor == "custom.projects.board" then
                  rex.session.close_layer({ session_id = sid, layer_id = layer.layer_id })
                  return
                end
              end
            end
          end
        end
      end
    end
    rex.session.new_layer({
      session_id = sid,
      bounds = { 0.06, 0.06, 0.88, 0.88 },
      focus = true,
      layout = rex.layout.block({
        flavor = "custom.projects.board",
        label = "Projects Overlay",
        options = { view = "all", floating = true },
      }),
    })
  end,
})

rex.action({
  name = "open_projects_tab",
  title = "Open Projects Tab",
  category = "Projects",
  keywords = "projects tab home workspace hub agents sessions rex-project",
  run = function(ctx)
    local sid = ctx and ctx.session_id or nil
    if sid then
      local view = rex.session.view({ session_id = sid })
      if view and view.windows then
        for _, win in ipairs(view.windows) do
          for _, layer in ipairs(win.layers or {}) do
            if layer.kind == "tiled" then
              for _, blk in ipairs(layer.blocks or {}) do
                if blk.flavor == "custom.projects.board" and blk.label == "Projects" then
                  rex.block.call("custom.projects", "set_view", {
                    session_id = sid,
                    block_id = blk.block_id,
                    view = "all",
                  })
                  rex.session.focus_block({ session_id = sid, block_id = blk.block_id })
                  return
                end
              end
            end
          end
        end
      end
    end
    rex.session.new_window({
      session_id = sid,
      window_label = "Projects",
      focus = true,
      layout = rex.layout.block({
        flavor = "custom.projects.board",
        label = "Projects",
        options = { view = "all" },
      }),
    })
  end,
})

rex.action({
  name = "open_current_repo_as_project",
  title = "Open Current Repo as Project",
  category = "Projects",
  keywords = "project open session root agent rex-project",
  run = function(ctx)
    local dir = focused_pwd(ctx)
    local r = rex.exec({ find_rex_project_bin(), "open", "--", dir }, { timeout = 12 })
    if not r or not r.ok then
      rex.log.warn("open_current_repo_as_project failed: " .. tostring(r and r.stderr or "unknown error"))
    end
  end,
})

rex.action({
  name = "adopt_current_session_as_project",
  title = "Adopt Current Session as Project",
  category = "Projects",
  keywords = "project adopt convert existing session current rex-project",
  run = function(ctx)
    local dir = focused_pwd(ctx)
    local cmd = { find_rex_project_bin(), "adopt" }
    if ctx and ctx.session_id then
      table.insert(cmd, "--session")
      table.insert(cmd, ctx.session_id)
    end
    if ctx and ctx.block_id then
      table.insert(cmd, "--block")
      table.insert(cmd, ctx.block_id)
    end
    table.insert(cmd, "--")
    table.insert(cmd, dir)
    local r = rex.exec(cmd, { timeout = 12 })
    if not r or not r.ok then
      rex.log.warn("adopt_current_session_as_project failed: " .. tostring(r and r.stderr or "unknown error"))
    end
  end,
})

if has_gitview then
  rex.action({
    name = "open_git_status",
    title = "Open Git Status & Diff",
    category = "Git",
    keywords = "git status diff changes repo gitview",
    run = function(ctx)
      local dir = focused_pwd(ctx)
      rex.session.new_split({
        session_id = ctx and ctx.session_id or nil,
        anchor_id = ctx and ctx.block_id or nil,
        direction = "vertical",
        side = "after",
        ratio = 0.55,
        focus = true,
        layout = rex.layout.block({
          flavor = "custom.git.status",
          label = "git",
          options = { path = dir },
        }),
      })
    end,
  })
end
