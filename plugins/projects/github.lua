-- rex-projects-managed
-- Passive batched GitHub PR & CI sync (1 gh pr list per active repo every 45s) + safe PR creation.
local M = {}

function M.new(U)
  local S = U.S
  local G = {}

  local function summarize_pr(pr)
    if type(pr) ~= "table" then return nil end
    local ci = ""
    local rollup = pr.statusCheckRollup
    if type(rollup) == "table" and #rollup > 0 then
      local has_fail, has_pending = false, false
      for _, check in ipairs(rollup) do
        if type(check) == "table" then
          local conc = tostring(check.conclusion or ""):upper()
          local state = tostring(check.state or ""):upper()
          local st = tostring(check.status or ""):upper()
          if conc == "FAILURE" or conc == "ERROR" or conc == "TIMED_OUT"
             or conc == "CANCELLED" or conc == "ACTION_REQUIRED"
             or state == "FAILURE" or state == "ERROR" then
            has_fail = true
          elseif state == "PENDING" or state == "EXPECTED"
             or st == "QUEUED" or st == "IN_PROGRESS" or st == "PENDING"
             or (st ~= "" and st ~= "COMPLETED" and conc == "") then
            has_pending = true
          end
        end
      end
      if has_fail then ci = "fail"
      elseif has_pending then ci = "pending"
      else ci = "pass" end
    end

    local rd = tostring(pr.reviewDecision or ""):upper()
    local review = ""
    if rd == "APPROVED" then review = "approved"
    elseif rd == "CHANGES_REQUESTED" then review = "changes"
    elseif rd == "REVIEW_REQUIRED" then review = "review" end

    return {
      number = pr.number,
      title = pr.title or "",
      branch = pr.headRefName or "",
      url = pr.url or "",
      draft = pr.isDraft == true,
      ci = ci,
      review = review,
      mergeable = tostring(pr.mergeable or ""),
    }
  end

  function G.ci_pill(ci)
    if ci == "pass" then return "CI✓", S.greenb end
    if ci == "fail" then return "CI✗", S.redb end
    if ci == "pending" then return "CI…", S.yellowb end
    return "", S.dim
  end

  function G.pr_for_branch(self, repo_root, branch)
    if not branch or branch == "" then return nil end
    local by_repo = self.cache.gh_prs_by_repo or {}
    if repo_root and repo_root ~= "" then
      if by_repo[repo_root] and by_repo[repo_root].by_branch then
        return by_repo[repo_root].by_branch[branch]
      end
      return nil
    end
    for _, entry in pairs(by_repo) do
      if entry.by_branch and entry.by_branch[branch] then
        return entry.by_branch[branch]
      end
    end
    return nil
  end

  function G.sync(self, force, extra_repo)
    local now = os.time()
    if not force and self.cache.gh_last_sync and (now - self.cache.gh_last_sync) < 45 then
      return self.cache.gh_prs_by_repo or {}
    end

    local gh = U.find_gh_bin()
    if not gh then
      self.cache.gh_error = "gh CLI not found"
      return {}
    end

    local repo_set = {}
    local has_branches = false
    if extra_repo and extra_repo ~= "" then
      local r = U.detect_repo_root(self.cache, extra_repo)
      if r then repo_set[r] = true end
    end
    for _, a in pairs(self.state.agents or {}) do
      if (not a.host or a.host == "") and a.branch and a.branch ~= "" then
        has_branches = true
        local r = (a.project_root and a.project_root ~= "" and U.detect_repo_root(self.cache, a.project_root))
          or (a.cwd and U.detect_repo_root(self.cache, a.cwd))
        if r then repo_set[r] = true end
      end
    end
    if force and self.state.project_root and self.state.project_root ~= "" then
      repo_set[self.state.project_root] = true
    end

    local repo_list = {}
    for r, _ in pairs(repo_set) do table.insert(repo_list, r) end
    table.sort(repo_list)

    if not force and not has_branches and #repo_list == 0 then
      return self.cache.gh_prs_by_repo or {}
    end

    self.cache.gh_prs_by_repo = self.cache.gh_prs_by_repo or {}
    self.cache.gh_last_sync = now
    self.cache.gh_error = nil
    self.cache.gh_capped = (#repo_list > U.MAX_GH_REPOS)

    for i = 1, math.min(#repo_list, U.MAX_GH_REPOS) do
      local repo_root = repo_list[i]
      local res = rex.exec({
        gh, "pr", "list",
        "--state", "open",
        "--limit", "50",
        "--json", "number,title,headRefName,url,isDraft,reviewDecision,statusCheckRollup,mergeable",
      }, { cwd = repo_root, timeout = 8 })

      if res and res.ok and res.stdout then
        local ok, list = pcall(rex.json.decode, res.stdout)
        if ok and type(list) == "table" then
          local by_branch = {}
          local summaries = {}
          for _, raw in ipairs(list) do
            local s = summarize_pr(raw)
            if s and s.branch ~= "" then
              by_branch[s.branch] = s
              table.insert(summaries, s)
            end
          end
          self.cache.gh_prs_by_repo[repo_root] = {
            by_branch = by_branch,
            list = summaries,
            updated_at = now,
          }
        end
      elseif res and res.stderr and res.stderr ~= "" then
        self.cache.gh_error = U.trunc((res.stderr:gsub("%s+$", "")), 80)
      end
    end

    return self.cache.gh_prs_by_repo
  end

  function G.create_pr_for_agent(self, a, title_override)
    if not a then return nil, "agent not found" end
    if a.host and a.host ~= "" then
      return nil, "PR creation from board is only supported for local worktrees (remote host: " .. a.host .. ")"
    end
    local target_dir = (a.worktree and a.worktree ~= "" and a.worktree) or a.cwd
    if not target_dir or target_dir == "" then
      return nil, "agent has no working directory"
    end
    local branch = a.branch
    if not branch or branch == "" then
      local br = rex.exec({ "git", "branch", "--show-current" }, { cwd = target_dir, timeout = 3 })
      if br and br.ok and br.stdout then
        branch = br.stdout:gsub("%s+$", "")
      end
    end
    if not branch or branch == "" or branch == "main" or branch == "master" then
      return nil, "refusing to open PR from default/detached branch '" .. tostring(branch or "") .. "'"
    end
    if not U.is_valid_branch(branch, target_dir) then
      return nil, "refusing to push unsafe branch name: " .. tostring(branch)
    end

    local gh = U.find_gh_bin()
    if not gh then return nil, "gh CLI not found" end

    local push = rex.exec({ "git", "push", "-u", "origin", "--", "refs/heads/" .. branch }, { cwd = target_dir, timeout = 25 })
    if not push or not push.ok then
      local err = (push and push.stderr and push.stderr ~= "" and push.stderr) or "git push failed"
      return nil, err:gsub("%s+$", "")
    end

    local existing = rex.exec({ gh, "pr", "view", "--json", "number,url,title", "--", branch }, { cwd = target_dir, timeout = 8 })
    if existing and existing.ok and existing.stdout and existing.stdout ~= "" then
      local ok, parsed = pcall(rex.json.decode, existing.stdout)
      if ok and type(parsed) == "table" and parsed.url then
        G.sync(self, true, a.project_root or target_dir)
        return { url = parsed.url, number = parsed.number, branch = branch, existed = true }, nil
      end
    end

    local cmd = { gh, "pr", "create", "--head", branch }
    if title_override and title_override ~= "" then
      table.insert(cmd, "--title")
      table.insert(cmd, title_override)
      table.insert(cmd, "--body")
      table.insert(cmd, (a.summary and a.summary ~= "" and a.summary) or ("PR from Rex agent " .. (a.role or U.short_id(a.id))))
    else
      table.insert(cmd, "--fill")
    end

    local pr_res = rex.exec(cmd, { cwd = target_dir, timeout = 20 })
    if not pr_res or not pr_res.ok then
      local err = (pr_res and pr_res.stderr and pr_res.stderr ~= "" and pr_res.stderr) or "gh pr create failed"
      return nil, err:gsub("%s+$", "")
    end
    local url = (pr_res.stdout or ""):gsub("^%s+", ""):gsub("%s+$", "")
    G.sync(self, true, a.project_root or target_dir)
    local pr = G.pr_for_branch(self, a.project_root, branch)
    return {
      url = (pr and pr.url) or url,
      number = pr and pr.number or nil,
      branch = branch,
      existed = false,
    }, nil
  end

  local MAX_PR_FOLLOWUPS = 5

  function G.check_followups(self, on_trigger, on_cap_reached)
    if not U.pr_followup_enabled() then return 0 end
    local triggered = 0
    for _, a in pairs(self.state.agents or {}) do
      if not a.virtual and not a.is_root
         and a.status ~= "closed"
         and (not a.host or a.host == "")
         and a.branch and a.branch ~= "" then
        local pr = G.pr_for_branch(self, a.project_root, a.branch)
        if pr and pr.number then
          local pf = a.pr_followup
          if type(pf) ~= "table" or pf.pr_number ~= pr.number then
            pf = { pr_number = pr.number, count = 0, last_ci = "", last_mergeable = "" }
            a.pr_followup = pf
          end
          local ci_now = pr.ci or ""
          local mg_now = pr.mergeable or ""
          local issues = {}
          if ci_now == "fail" and pf.last_ci ~= "fail" then
            table.insert(issues, "failing CI checks")
          end
          if mg_now == "CONFLICTING" and pf.last_mergeable ~= "CONFLICTING" then
            table.insert(issues, "merge conflicts")
          end
          pf.last_ci = ci_now
          pf.last_mergeable = mg_now

          if #issues > 0 then
            local issue_str = table.concat(issues, " and ")
            if pf.count < MAX_PR_FOLLOWUPS then
              pf.count = pf.count + 1
              local msg = string.format(
                "[rex-project] PR #%d on branch %s has %s (auto-followup %d/%d). Inspect with `gh pr checks %d` / `gh pr view %d`, fix, verify, push, and report via `rex-project report`.",
                pr.number, a.branch, issue_str, pf.count, MAX_PR_FOLLOWUPS, pr.number, pr.number
              )
              if on_trigger then on_trigger(self, a, msg) end
              triggered = triggered + 1
            else
              a.status = "blocked"
              a.report_locked = true
              a.unread = true
              a.summary = string.format("PR #%d still has %s after %d auto-followups; needs human review", pr.number, issue_str, MAX_PR_FOLLOWUPS)
              a.msg = a.summary
              if on_cap_reached then on_cap_reached(self, a) end
            end
          end
        end
      end
    end
    return triggered
  end

  return G
end

return M
