--!nonstrict
-- Worktrunk Flow v0.2 (`wt-flow.flow` + `wt-flow/status` host widget).
-- Craft architecture grounded in Tern Visual DNA (`dark-ember` & Glass):
--   - InlineFoldDock floating glass capsule toolbar (zero header soup / overflow)
--   - Whole Diff across ALL files by default + single-file focus & collapsible cards
--   - BentoCardStack delivery panel (Agent Finalize + fail-closed Worktrunk Gate)
--   - KineticSwipeConfirm GPU ConfirmGate overlay (`perimeter-gradient` + `flux`)
--   - Fixed Tern Surface Protocol event handling (`ev.ev`, `ev.act`, `ev.value`, UTF-16 `edit`)

local ui = tern.ui
local utf16 = require("./utf16")

local OUTBOX_DIR = tern.plugin.data .. "/outbox"
pcall(tern.fs.mkdir, OUTBOX_DIR)

local function cli_bin(): string
	return (tern.getenv("HOME") or "") .. "/.local/bin/tern-wt-flow"
end

local function trim(s: any): string
	return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function truncate(text: any, max_chars: number): string
	local s = tostring(text or "")
	local len = utf8.len(s)
	if not len or len <= max_chars then
		return s
	end
	local stop = utf8.offset(s, max_chars + 1)
	return stop and (s:sub(1, stop - 1) .. "…") or s
end

local function split_path(path: string): (string, string)
	local dir, base = path:match("^(.-)/([^/]+)$")
	if base then
		return dir, base
	end
	return "", path
end

local function run_cli(args: { string }, timeout_ms: number, cb: (any, string?) -> ())
	local argv = { cli_bin() }
	for _, a in args do
		table.insert(argv, a)
	end
	tern.process.run(argv, { timeout_ms = timeout_ms }, function(res)
		if res.timed_out then
			cb(nil, "Таймаут выполнения команды")
			return
		end
		local ok, data = pcall(tern.json.decode, res.stdout or "")
		if ok and type(data) == "table" then
			cb(data, nil)
		else
			local err = trim(res.stderr)
			if err == "" then
				err = trim(res.stdout)
			end
			if err == "" then
				err = "Ошибка запуска tern-wt-flow (exit " .. tostring(res.status) .. ")"
			end
			cb(nil, err)
		end
	end)
end

-- ============================================================================
-- Host Widget (`wt-flow/status`) — Desktop Bar + Android Left Drawer
-- ============================================================================

local widget_cache: any = nil
local widget_loading = false

local function refresh_widget()
	if widget_loading then
		return
	end
	widget_loading = true
	run_cli({ "overview", "--json" }, 12000, function(data, _err)
		widget_loading = false
		if data and data.ok then
			widget_cache = data
			tern.chrome.refresh()
		end
	end)
end

tern.chrome.widget("status", {
	name = "Worktrunk Flow",
	icon = "git-branch",
	render = function()
		if not widget_cache then
			return {
				text = "WT",
				tone = "muted",
				card = {
					{ text = "Worktrunk Flow", heading = true },
					{ text = "Сканирую активные worktrees…", tone = "muted" },
					{
						id = "foot",
						label = "Whole Diff · Finalize · Ship",
						text = "",
						actions = {
							{ id = "open", label = "Открыть" },
							{ id = "refresh", label = "Обновить" },
						},
					},
				},
			}
		end
		local s = widget_cache.summary or {}
		local dirty = tonumber(s.dirty) or 0
		local total = tonumber(s.total) or 0
		local badge_text = dirty > 0 and ("WT · ●" .. tostring(dirty)) or ("WT · " .. tostring(total))
		local badge_tone = dirty > 0 and "warn" or "ok"

		local rows = {
			{
				text = "Активные Worktrees",
				label = tostring(s.work or 0) .. " work · " .. tostring(s.personal or 0) .. " personal",
				heading = true,
			},
		}

		local shown = 0
		local widget_paths: { [string]: string } = {}
		for _, wt in widget_cache.worktrees or {} do
			if shown >= 8 then
				break
			end
			shown += 1
			local row_id = "wt_" .. tostring(shown)
			widget_paths[row_id] = wt.path
			local tag = wt.repoClass == "work" and "WORK" or "MY"
			local flags = {}
			if wt.dirty then
				table.insert(flags, "●" .. tostring((wt.counts and wt.counts.total) or 1))
			end
			if (wt.ahead or 0) > 0 then
				table.insert(flags, "↑" .. tostring(wt.ahead))
			end
			if wt.hasRepoAgent then
				table.insert(flags, "live")
			end
			local meta = #flags > 0 and table.concat(flags, " ") or "clean"
			table.insert(rows, {
				id = row_id,
				label = tag .. " · " .. tostring(wt.repoId) .. " · " .. meta,
				text = truncate(wt.shortName, 34),
				tone = wt.dirty and "warn" or (wt.hasRepoAgent and "accent" or "muted"),
				actions = { { id = "open_wt", label = "Diff" } },
			})
		end
		pcall(tern.kv.set, "widget_paths", widget_paths)

		table.insert(rows, {
			id = "foot",
			label = "Worktrunk · PC & Mobile",
			text = "",
			actions = {
				{ id = "open", label = "Открыть" },
				{ id = "refresh", label = "Обновить" },
			},
		})

		return {
			text = badge_text,
			tone = badge_tone,
			card = rows,
		}
	end,
})

tern.on("widget_action", function(ev, cx)
	if ev.widget ~= "status" then
		return
	end
	if ev.act == "refresh" then
		refresh_widget()
		cx:toast("info", "Worktrunk Flow", "Обновляю список worktrees…")
	end
end)

local function schedule_widget_poll()
	refresh_widget()
	tern.timer(25000, function()
		schedule_widget_poll()
	end)
end

tern.timer(1200, schedule_widget_poll)

-- ============================================================================
-- State Helpers & Async Loaders
-- ============================================================================

local req_seq = 0

local function next_req_id(): string
	req_seq += 1
	return "wtflow-" .. tostring(math.floor(tern.now())) .. "-" .. tostring(req_seq)
end

local function is_narrow(cx): boolean
	return (cx.cols or 100) < 78
end

local function find_file_index(files: { any }, path: string?): number
	if not path or path == "" then
		return 1
	end
	for i, f in files do
		if f.path == path then
			return i
		end
	end
	return 1
end

local function is_test_entry(f: any): boolean
	if type(f) ~= "table" then
		return false
	end
	if f.isTest ~= nil then
		return f.isTest == true
	end
	local p = tostring(f.path or ""):lower()
	return p:find("%.test%.") ~= nil
		or p:find("%.spec%.") ~= nil
		or p:find("%.e2e%.") ~= nil
		or p:find("/__tests__/") ~= nil
		or p:find("^tests?/") ~= nil
		or p:find("/tests?/") ~= nil
		or p:find("%.snap$") ~= nil
end

local function cycle_test_filter_mode(cur: string?): string
	if cur == "no_tests" or cur == nil then
		return "only_tests"
	elseif cur == "only_tests" then
		return "all"
	end
	return "no_tests"
end

-- Returns filtered list of { file = f, idx = original_1_based_idx } plus live counters.
local function filtered_files(state): ({ any }, number, number, number, number)
	local all = state.files or {}
	local mode = state.test_filter or "no_tests"
	local scope_filter = state.impact_scope_filter or ""
	local file_impact = (state.impact and state.impact.fileImpact) or nil
	local scope_set: { [string]: boolean }? = nil
	if scope_filter ~= "" and state.impact and type(state.impact.scopes) == "table" then
		scope_set = {}
		for _, sc in state.impact.scopes do
			if sc.name == scope_filter and type(sc.files) == "table" then
				for _, fp in sc.files do
					scope_set[fp] = true
				end
				break
			end
		end
	end
	local out = {}
	local test_n, prod_n, adds, dels = 0, 0, 0, 0
	for i, f in all do
		local is_t = is_test_entry(f)
		if is_t then
			test_n += 1
		else
			prod_n += 1
		end
		local keep = (mode == "all")
			or (mode == "no_tests" and not is_t)
			or (mode == "only_tests" and is_t)
		if keep and scope_set ~= nil then
			keep = scope_set[f.path] == true
		end
		if keep then
			table.insert(out, { file = f, idx = i })
			adds += tonumber(f.adds) or 0
			dels += tonumber(f.dels) or 0
		end
	end
	if state.sort_by_impact == true and file_impact ~= nil then
		table.sort(out, function(a, b)
			local ia = file_impact[a.file.path]
			local ib = file_impact[b.file.path]
			local ca = (ia and tonumber(ia.callers)) or 0
			local cb = (ib and tonumber(ib.callers)) or 0
			if ca ~= cb then
				return ca > cb
			end
			local sa = (ia and type(ia.scopes) == "table") and #ia.scopes or 0
			local sb = (ib and type(ib.scopes) == "table") and #ib.scopes or 0
			if sa ~= sb then
				return sa > sb
			end
			return a.idx < b.idx
		end)
	end
	return out, prod_n, test_n, adds, dels
end

local function default_finalize_prompt(state): string
	local cls = state.scan and state.scan.classification or {}
	local cur = state.scan and state.scan.current or {}
	local branch = cur.branch or ""
	if cls.hasWorkShip then
		return "Финализируй текущую задачу по контракту Worktrunk: проверь изменения в ветке "
			.. branch
			.. ", сделай чистые атомарные коммиты, прогони проверки / `wt finalize` и выполни `wt ship` (push + MR без мержа), привяжи MR к Linear."
	elseif cls.repoClass == "work" then
		return "Финализируй текущую задачу по контракту Worktrunk в ветке "
			.. branch
			.. ": проверь тесты/typecheck, сделай чистые атомарные коммиты и подготовь push + MR (без автономного мержа), обнови Linear если подключён."
	else
		return "Сделай чистые атомарные коммиты для текущих изменений в ветке "
			.. branch
			.. " и выполни `wt ship` (verify → --ff-only merge → push → deploy → cleanup)."
	end
end

local function default_cleanup_prompt(state): string
	local cur = state.scan and state.scan.current or {}
	local branch = cur.branch or ""
	return "Смержил ветку " .. branch .. ". Выполни безопасный пост-мерж `wt cleanup` и синхронизируй Linear, если нужно."
end

local function load_impact(state, cx, mode: string, commit_sha: string?)
	local wt_path = state.active_wt
	if not wt_path or wt_path == "" then
		return
	end
	state.impact_scope_filter = ""
	local args = { "impact", "--cwd", wt_path, "--mode", mode, "--json" }
	if mode == "commits" and commit_sha and commit_sha ~= "" then
		table.insert(args, "--commit")
		table.insert(args, commit_sha)
	end
	local gen = (state.impact_gen or 0) + 1
	state.impact_gen = gen
	run_cli(args, 10000, function(data, _err)
		if state.impact_gen ~= gen then
			return
		end
		if data and data.ok then
			state.impact = data
		else
			state.impact = nil
		end
		cx:render()
	end)
end

local function load_whole_diff(state, cx, mode: string, commit_sha: string?)
	local wt_path = state.active_wt
	if not wt_path or wt_path == "" then
		return
	end
	state.diff_mode = mode
	if commit_sha ~= nil then
		state.selected_commit = commit_sha
	elseif mode == "commits" and (not state.selected_commit or state.selected_commit == "") then
		local commits = (state.scan and state.scan.commits) or {}
		if #commits > 0 then
			state.selected_commit = commits[1].sha
		end
	end

	load_impact(state, cx, mode, state.selected_commit)

	state.diff_loading = true
	state.diff_error = nil
	cx:render()

	local args = { "diff-all", "--cwd", wt_path, "--mode", mode, "--json" }
	if mode == "commits" and state.selected_commit and state.selected_commit ~= "" then
		table.insert(args, "--commit")
		table.insert(args, state.selected_commit)
	end

	local gen = (state.diff_gen or 0) + 1
	state.diff_gen = gen
	run_cli(args, 20000, function(data, err)
		if state.diff_gen ~= gen then
			return
		end
		state.diff_loading = false
		if data and data.ok then
			state.files = data.files or {}
			state.total_adds = data.totalAdds or 0
			state.total_dels = data.totalDels or 0
			state.budget_exhausted = data.budgetExhausted == true
			state.diff_error = nil
			-- Keep focus_file if still present
			if state.focus_file and state.focus_file ~= "" then
				local found = false
				for _, f in state.files do
					if f.path == state.focus_file then
						found = true
						break
					end
				end
				if not found then
					state.focus_file = ""
				end
			end
			-- Keep selected_file valid for single-file mode
			local keep = false
			for _, f in state.files do
				if f.path == state.selected_file then
					keep = true
					break
				end
			end
			if not keep then
				state.selected_file = (state.files[1] and state.files[1].path) or ""
			end
		else
			state.diff_error = err or (data and data.error) or "Не удалось загрузить diff"
		end
		cx:render()
	end)
end

local function load_full_file_patch(state, cx, file_idx: number)
	local wt_path = state.active_wt
	local f = state.files and state.files[file_idx]
	if not wt_path or not f then
		return
	end
	local path = f.path
	local args = {
		"diff",
		"--cwd",
		wt_path,
		"--mode",
		state.diff_mode or "branch",
		"--file",
		path,
		"--full",
		"--json",
	}
	if state.diff_mode == "commits" and state.selected_commit and state.selected_commit ~= "" then
		table.insert(args, "--commit")
		table.insert(args, state.selected_commit)
	end
	state.loading_file_path = path
	cx:render()
	run_cli(args, 15000, function(data, _err)
		state.loading_file_path = nil
		if data and data.ok and data.patch then
			for _, item in state.files or {} do
				if item.path == path then
					item.patch = data.patch.patch or ""
					item.truncated = data.patch.truncated == true
					item.deferred = false
					item.binary = data.patch.binary == true
					break
				end
			end
		end
		cx:render()
	end)
end

local function load_extras(state, cx)
	local wt_path = state.active_wt
	if not wt_path or wt_path == "" then
		return
	end
	local cls = state.scan and state.scan.classification or {}
	if not cls.hasLinear and not cls.isGitlabWork then
		state.extras = nil
		state.extras_loading = false
		return
	end
	state.extras_loading = true
	cx:render()
	local gen = (state.extras_gen or 0) + 1
	state.extras_gen = gen
	run_cli({ "extras", "--cwd", wt_path, "--json" }, 15000, function(data, _err)
		if state.extras_gen ~= gen then
			return
		end
		state.extras_loading = false
		if data and data.ok then
			state.extras = data
		end
		cx:render()
	end)
end

local function load_overview(state, cx)
	state.overview_loading = true
	cx:render()
	run_cli({ "overview", "--json" }, 15000, function(data, err)
		state.overview_loading = false
		if data and data.ok then
			state.overview = data
			state.error = nil
		else
			state.error = err or "Не удалось загрузить список worktrees"
		end
		cx:render()
	end)
end

local function load_worktree(state, cx, cwd: string, exact: boolean?)
	state.loading = true
	state.error = nil
	state.wt_pocket_open = false
	state.collapsed = {}
	state.focus_file = ""
	cx:render()

	local args = { "scan", "--cwd", cwd, "--json" }
	if exact then
		table.insert(args, "--exact")
	end

	local gen = (state.scan_gen or 0) + 1
	state.scan_gen = gen
	run_cli(args, 15000, function(data, err)
		if state.scan_gen ~= gen then
			return
		end
		state.loading = false
		if not data or not data.ok then
			state.scan = nil
			state.active_wt = nil
			state.tab = "overview"
			state.error = err or (data and data.error) or "Папка вне git-репозитория"
			load_overview(state, cx)
			return
		end

		state.scan = data
		state.active_wt = (data.current and data.current.path) or (data.roots and data.roots.worktreePath) or cwd
		state.selected_commit = (data.commits and data.commits[1] and data.commits[1].sha) or ""

		local agents = data.repoAgents or {}
		local chosen = nil
		if state.preferred_pane then
			for _, a in agents do
				if a.pane == state.preferred_pane then
					chosen = a.pane
					break
				end
			end
		end
		if not chosen and #agents > 0 then
			chosen = agents[1].pane
		end
		state.target_pane = chosen

		if state.tab == "overview" then
			state.tab = "branch"
		end

		local diff_mode = (state.tab == "working" or state.tab == "commits") and state.tab or "branch"
		cx:render()
		load_whole_diff(state, cx, diff_mode, nil)
		load_extras(state, cx)
	end)
end

-- ============================================================================
-- Agent Delivery (Outbox -> window.luau -> cx.agents:ask / surface / omp-bridge)
-- ============================================================================

local function send_to_agent(state, cx, message: string, label: string)
	local target = state.target_pane
	if not target then
		cx:toast("warning", "Агент не найден", "Откройте omp/agy в этом репозитории или скопируйте промпт")
		return
	end
	local msg = trim(message)
	if msg == "" then
		cx:toast("warning", "Пустое сообщение")
		return
	end

	local id = next_req_id()
	local json_path = OUTBOX_DIR .. "/" .. id .. ".json"
	local ack_path = OUTBOX_DIR .. "/" .. id .. ".ack"
	local payload = {
		id = id,
		target = target,
		root = state.active_wt or "",
		message = msg,
	}
	local ok_w, err_w = pcall(tern.fs.write, json_path, tern.json.encode(payload))
	if not ok_w then
		state.action_result = { ok = false, title = label, summary = "Ошибка записи outbox: " .. tostring(err_w) }
		cx:render()
		return
	end

	state.action_busy = true
	state.action_result = { ok = true, pending = true, title = label, summary = "Отправляю агенту (pane " .. tostring(target) .. ")…" }
	cx:render()

	local attempts = 0
	local function check_ack()
		attempts += 1
		if tern.fs.exists(ack_path) then
			local ok_r, raw = pcall(tern.fs.read, ack_path, 16384)
			pcall(tern.fs.remove, ack_path)
			state.action_busy = false
			if ok_r then
				local ok_d, ack_data = pcall(tern.json.decode, raw)
				if ok_d and type(ack_data) == "table" then
					if ack_data.state == "sent" then
						state.action_result = {
							ok = true,
							title = label,
							summary = "Доставлено агенту (pane " .. tostring(target) .. ") ✓",
							detail = msg,
						}
						cx:toast("success", label, "Отправлено агенту")
						cx:render()
						return
					elseif ack_data.state == "queued" then
						state.action_result = {
							ok = true,
							title = label,
							summary = "В очереди — агент получит после текущего хода",
						}
						cx:toast("info", label, "В очереди")
						cx:render()
						return
					else
						state.action_result = {
							ok = false,
							title = label,
							summary = ack_data.error or "Не удалось доставить агенту",
						}
						cx:toast("error", label, ack_data.error or "Ошибка доставки")
						cx:render()
						return
					end
				end
			end
		end

		if attempts < 10 then
			tern.timer(300, check_ack)
			return
		end

		pcall(tern.fs.remove, json_path)
		local omp_bridge = (tern.getenv("HOME") or "") .. "/.local/bin/omp-bridge"
		if tern.fs.exists(omp_bridge) then
			tern.process.run(
				{ omp_bridge, "send", "--pane", tostring(target), "--prompt", msg },
				{ timeout_ms = 6000 },
				function(res)
					state.action_busy = false
					if res.status == 0 then
						state.action_result = {
							ok = true,
							title = label,
							summary = "Доставлено через omp-bridge (pane " .. tostring(target) .. ") ✓",
							detail = msg,
						}
						cx:toast("success", label, "Доставлено через omp-bridge")
					else
						state.action_result = {
							ok = false,
							title = label,
							summary = "Нет активного окна Tern на ПК для доставки агенту. Скопируйте промпт ниже.",
							detail = trim(res.stderr ~= "" and res.stderr or res.stdout),
						}
						cx:toast("warning", label, "Нет окна Tern на ПК")
					end
					cx:render()
				end
			)
		else
			state.action_busy = false
			state.action_result = {
				ok = false,
				title = label,
				summary = "Нет активного окна Tern на ПК для доставки агенту.",
				detail = msg,
			}
			cx:render()
		end
	end

	tern.timer(250, check_ack)
end

-- ============================================================================
-- ConfirmGate Execution (KineticSwipeConfirm State Machine)
-- ============================================================================

local function execute_gate(state, cx)
	local g = state.gate
	if not g or g.phase == "sending" then
		return
	end
	local wt_path = state.active_wt
	if not wt_path or wt_path == "" then
		return
	end

	g.phase = "sending"
	g.error = nil
	state.action_busy = true
	cx:render()

	local args = { "action", g.action_name, "--cwd", wt_path, "--json" }
	for _, a in g.extra_args or {} do
		table.insert(args, a)
	end

	run_cli(args, 600000, function(data, err)
		state.action_busy = false
		if not state.gate then
			cx:render()
			return
		end
		if data and data.ok then
			local detail = trim(data.stdout or "")
			if type(data.result) == "table" then
				local ok_enc, pretty = pcall(tern.json.encode, data.result, true)
				if ok_enc then
					detail = pretty
				end
			end
			state.gate.phase = "settled_ok"
			state.gate.detail = detail
			state.action_result = {
				ok = true,
				title = state.gate.title,
				summary = "Выполнено успешно ✓",
				detail = detail,
			}
			cx:toast("success", state.gate.title, "Готово")
			refresh_widget()
			local next_cwd = state.active_wt
			if state.gate.action_name == "ship" or state.gate.action_name == "cleanup" then
				next_cwd = (state.scan and state.scan.roots and state.scan.roots.primaryRoot) or wt_path
			end
			load_worktree(state, cx, next_cwd, state.gate.action_name == "cleanup")
		else
			local msg = (data and data.error) or err or "Операция завершилась с ошибкой"
			state.gate.phase = "settled_err"
			state.gate.error = msg
			state.gate.detail = data and trim((data.stderr or "") .. "\n" .. (data.stdout or "")) or ""
			state.action_result = {
				ok = false,
				title = state.gate.title,
				summary = msg,
				detail = state.gate.detail,
			}
			cx:toast("error", state.gate.title, truncate(msg, 90))
			cx:render()
		end
	end)
end

-- ============================================================================
-- UI Builders — InlineFoldDock + Whole Diff Cards + Bento Delivery + ConfirmGate
-- ============================================================================

local function status_class(code: string): string
	if code == "A" or code == "?" then
		return "ok"
	elseif code == "D" then
		return "bad"
	elseif code == "R" then
		return "info"
	end
	return "warn"
end

local function render_toolbar(state, cx)
	local scan = state.scan
	local cls = (scan and scan.classification) or {}
	local cur = (scan and scan.current) or {}
	local is_work = cls.repoClass == "work"
	local narrow = is_narrow(cx)

	local repo_id = cls.repoId or "Worktrunk"
	local branch = cur.shortName or cur.branch or "—"
	local dirty_n = (cur.counts and cur.counts.total) or 0
	local branch_n = (scan and scan.branchSummary and scan.branchSummary.files) or 0
	local commits_n = (scan and scan.commits and #scan.commits) or 0
	local vis_entries, prod_n, test_n, vis_adds, vis_dels = filtered_files(state)
	local adds = vis_adds
	local dels = vis_dels
	local tf_mode = state.test_filter or "no_tests"

	-- Left: Identity & InlineFoldDock Worktree Pocket
	local dot_cls = is_work and "wf-dot work" or "wf-dot personal"
	local branch_label = truncate(branch, narrow and 18 or 28)
	local branch_group_children = {
		ui.el("span", { class = dot_cls }),
		ui.el("span", { class = "wf-cap-repo", text = repo_id }),
		ui.el("span", { class = "wf-cap-slash", text = "/" }),
		ui.el("span", { class = "wf-has-sub" }, {
			ui.button(branch_label, {
				key = "btn_wt_pocket",
				size = "sm",
				variant = "quiet",
				on = state.wt_pocket_open == true,
				title = "Переключить worktree или репозиторий",
				actions = { click = "toggle_wt_pocket" },
			}),
		}),
	}

	-- Concentric inline recessed sub-tray when worktree pocket is open
	if state.wt_pocket_open then
		local tray_items = {}
		if scan and scan.worktrees then
			for idx, wt in scan.worktrees do
				if wt.exists then
					local active = wt.path == state.active_wt
					local tag = ""
					if wt.dirty then
						tag = " ●" .. tostring((wt.counts and wt.counts.total) or 1)
					elseif (wt.ahead or 0) > 0 then
						tag = " ↑" .. tostring(wt.ahead)
					end
					table.insert(
						tray_items,
						ui.button(truncate(wt.shortName, 24) .. tag, {
							key = "wt_pick_" .. tostring(idx),
							size = "sm",
							variant = "quiet",
							on = active,
							actions = { click = "wt=" .. tostring(idx) },
						})
					)
				end
			end
		end
		table.insert(tray_items, ui.el("span", { class = "wf-tray-sep" }))
		table.insert(
			tray_items,
			ui.button("Все репо…", {
				key = "btn_all_wt",
				size = "sm",
				variant = "quiet",
				on = state.tab == "overview",
				actions = { click = "tab=overview" },
			})
		)
		table.insert(
			tray_items,
			ui.button("×", {
				key = "btn_close_wt_pocket",
				size = "sm",
				variant = "quiet",
				actions = { click = "toggle_wt_pocket" },
			})
		)
		table.insert(branch_group_children, ui.el("div", { class = "wf-fold-tray", key = "wt_tray" }, tray_items))
	end

	local cap_children = {
		ui.el("div", { class = "wf-cap-group", key = "cap_id" }, branch_group_children),
	}

	if scan then
		table.insert(cap_children, ui.el("span", { class = "wf-cap-sep" }))

		-- Recessed mode switcher (Branch / Working / Commits)
		local seg_modes = ui.el("div", { class = "wf-seg", key = "seg_modes" }, {
			ui.button(narrow and ("Ветка " .. tostring(branch_n)) or ("Ветка · " .. tostring(branch_n)), {
				key = "m_branch",
				size = "sm",
				variant = "quiet",
				on = state.tab == "branch",
				title = "Весь diff ветки от базы (коммиты + рабочие + untracked)",
				actions = { click = "tab=branch" },
			}),
			ui.button(narrow and ("Раб " .. tostring(dirty_n)) or ("Рабочие · " .. tostring(dirty_n)), {
				key = "m_working",
				size = "sm",
				variant = "quiet",
				on = state.tab == "working",
				title = "Только незакоммиченные изменения поверх HEAD",
				actions = { click = "tab=working" },
			}),
			ui.button(narrow and ("Комм " .. tostring(commits_n)) or ("Коммиты · " .. tostring(commits_n)), {
				key = "m_commits",
				size = "sm",
				variant = "quiet",
				on = state.tab == "commits",
				title = "Diff по отдельным коммитам ветки",
				actions = { click = "tab=commits" },
			}),
		})
		table.insert(cap_children, seg_modes)

		-- Whole Diff vs Single File + 3-mode cyclic test filter (on diff tabs)
		if state.tab == "branch" or state.tab == "working" or state.tab == "commits" then
			table.insert(cap_children, ui.el("span", { class = "wf-cap-sep" }))
			local is_whole = state.view_scope ~= "single"
			table.insert(
				cap_children,
				ui.el("div", { class = "wf-seg", key = "seg_scope" }, {
					ui.button("Все", {
						key = "sc_all",
						size = "sm",
						variant = "quiet",
						on = is_whole,
						title = "Whole diff по всем файлам (a)",
						actions = { click = "scope=all" },
					}),
					ui.button("1 файл", {
						key = "sc_single",
						size = "sm",
						variant = "quiet",
						on = not is_whole,
						title = "По одному файлу (a)",
						actions = { click = "scope=single" },
					}),
				})
			)

			-- 3-mode cyclic test filter: Без тестов -> Только тесты -> Все (hotkey: f)
			local tf_label
			local tf_on = false
			if tf_mode == "no_tests" then
				tf_label = test_n > 0 and ("Без тестов (−" .. tostring(test_n) .. ")") or "Без тестов"
				tf_on = test_n > 0
			elseif tf_mode == "only_tests" then
				tf_label = "Только тесты (" .. tostring(test_n) .. ")"
				tf_on = true
			else
				tf_label = "Все + тесты (" .. tostring(prod_n + test_n) .. ")"
				tf_on = false
			end
			table.insert(
				cap_children,
				ui.el("div", { class = tf_mode == "only_tests" and "wf-seg wf-tf-only" or "wf-seg", key = "seg_tests" }, {
					ui.button(tf_label, {
						key = "btn_test_filter",
						size = "sm",
						variant = "quiet",
						on = tf_on,
						title = "Фильтр тестов (клавиша f): Без тестов → Только тесты → Все",
						actions = { click = "cycle_tests" },
					}),
				})
			)
		end

		table.insert(cap_children, ui.el("span", { class = "wf-cap-sep" }))

		-- Quiet tabular diffstat & repo class indicator
		local stat_children = {}
		if adds > 0 or dels > 0 then
			table.insert(
				stat_children,
				ui.el("span", { class = "wf-diffstat" }, {
					ui.el("span", { class = "a", text = "+" .. tostring(adds) }),
					ui.el("span", { class = "d", text = "−" .. tostring(dels) }),
				})
			)
		end
		if not narrow then
			table.insert(
				stat_children,
				ui.el("span", {
					class = is_work and "wf-class-tag work" or "wf-class-tag personal",
					text = is_work and "WORK" or "MY",
				})
			)
		end

		-- Linear / MR quiet link chip if loaded
		if state.extras then
			local mr = state.extras.gitlab and state.extras.gitlab.mr
			if mr and mr.iid then
				local ci_dot = mr.pipelineStatus == "success" and " ✓" or (mr.pipelineStatus == "failed" and " ✕" or "")
				table.insert(
					stat_children,
					ui.el("span", { class = "wf-meta-wrap" }, {
						ui.button("!" .. tostring(mr.iid) .. ci_dot, {
							key = "btn_mr_chip",
							size = "sm",
							variant = "quiet",
							title = tostring(mr.title or "Открыть MR в браузере"),
							actions = { click = mr.webUrl and ("url=" .. mr.webUrl) or "tab=ship" },
						}),
					})
				)
			end
			local lin = state.extras.linear
			if lin and lin.identifier and not narrow then
				table.insert(
					stat_children,
					ui.el("span", { class = "wf-meta-wrap" }, {
						ui.button(tostring(lin.identifier), {
							key = "btn_lin_chip",
							size = "sm",
							variant = "quiet",
							actions = { click = lin.url and ("url=" .. lin.url) or "tab=ship" },
						}),
					})
				)
			end
		end

		if narrow and (state.tab == "branch" or state.tab == "working" or state.tab == "commits") then
			table.insert(
				stat_children,
				ui.button("Файлы (" .. tostring(#vis_entries) .. ")", {
					key = "btn_mob_files",
					size = "sm",
					variant = "quiet",
					on = state.mobile_files_open == true,
					actions = { click = "toggle_mobile_files" },
				})
			)
		end

		table.insert(
			stat_children,
			ui.button("", {
				key = "btn_refresh",
				size = "sm",
				variant = "quiet",
				icon = "refresh",
				title = "Обновить (r)",
				actions = { click = "refresh" },
			})
		)

		-- Single refined accent CTA pill in the capsule
		local ship_active = state.tab == "ship"
		table.insert(
			stat_children,
			ui.el("span", { class = "wf-cta-wrap" }, {
				ui.button(ship_active and "← К диффу" or (is_work and "Финалайз" or "Ship"), {
					key = "btn_cta_ship",
					size = "sm",
					variant = "quiet",
					on = true,
					icon = ship_active and nil or (is_work and "send" or "git-branch"),
					actions = { click = ship_active and "tab=branch" or "tab=ship" },
				}),
			})
		)

		table.insert(cap_children, ui.el("div", { class = "wf-cap-group", key = "cap_right" }, stat_children))
	else
		table.insert(
			cap_children,
			ui.button("", {
				key = "btn_refresh_ov",
				size = "sm",
				variant = "quiet",
				icon = "refresh",
				actions = { click = "refresh" },
			})
		)
	end

	return ui.el("div", { class = "wf-toolbar", key = "toolbar" }, {
		ui.el("div", {
			class = state.wt_pocket_open and "wf-capsule expanded" or "wf-capsule",
			key = "capsule",
		}, cap_children),
	})
end

local function render_file_rail(state, cx)
	local entries, _prod_n, test_n = filtered_files(state)
	local narrow = is_narrow(cx)
	local is_whole = state.view_scope ~= "single"
	local focused = is_whole and state.focus_file or state.selected_file

	-- Check if any visible card is expanded
	local all_collapsed = #entries > 0
	for _, e in entries do
		if not (state.collapsed and state.collapsed[e.file.path]) then
			all_collapsed = false
			break
		end
	end

	local head_acts = {}
	if is_whole and state.focus_file and state.focus_file ~= "" then
		table.insert(
			head_acts,
			ui.button("Все (" .. tostring(#entries) .. ")", {
				key = "rail_show_all",
				size = "sm",
				variant = "quiet",
				on = true,
				actions = { click = "unfocus_file" },
			})
		)
	elseif is_whole and #entries > 1 then
		table.insert(
			head_acts,
			ui.button(all_collapsed and "Развернуть" or "Свернуть", {
				key = "rail_collapse_all",
				size = "sm",
				variant = "quiet",
				actions = { click = all_collapsed and "expand_all" or "collapse_all" },
			})
		)
	end

	local rows = {
		ui.el("div", { class = "wf-rail-head", key = "rail_head" }, {
			ui.el("span", { class = "wf-rail-title", text = "Файлы · " .. tostring(#entries) }),
			ui.el("div", { class = "wf-rail-acts" }, head_acts),
		}),
	}

	if #entries == 0 then
		local empty_msg = (state.test_filter == "no_tests" and test_n > 0)
			and ("Скрыто тестов: " .. tostring(test_n))
			or (state.test_filter == "only_tests" and "Тест-файлов нет" or "Нет изменений")
		table.insert(rows, ui.el("div", { class = "wf-rail-empty" }, {
			ui.text({ ui.span(empty_msg, "muted") }),
		}))
	else
		for _, e in entries do
			local i, f = e.idx, e.file
			local active = (focused ~= "" and f.path == focused)
			local dir, base = split_path(f.path)
			local sc = status_class(f.status or "M")
			local row_cls = active and "wf-frow active" or "wf-frow"

			local stat_children = {}
			if f.binary then
				table.insert(stat_children, ui.el("span", { class = "w", text = "bin" }))
			else
				if (f.adds or 0) > 0 then
					table.insert(stat_children, ui.el("span", { class = "a", text = "+" .. tostring(f.adds) }))
				end
				if (f.dels or 0) > 0 then
					table.insert(stat_children, ui.el("span", { class = "d", text = "−" .. tostring(f.dels) }))
				end
			end

			table.insert(
				rows,
				ui.el("button", {
					key = "fr_" .. tostring(i),
					class = row_cls,
					title = f.path,
					actions = { click = "file=" .. tostring(i) },
				}, {
					ui.el("span", { class = "wf-fst " .. sc, text = f.status or "M" }),
					ui.el("div", { class = "wf-finfo" }, {
						ui.el("span", { class = "wf-fname", text = base }),
						dir ~= "" and ui.el("span", { class = "wf-fdir", text = dir }) or ui.el("span", { class = "wf-fdir", text = "" }),
					}),
					ui.el("span", { class = "wf-fstat" }, stat_children),
				})
			)
		end
	end

	return ui.el("div", { class = narrow and "wf-rail mobile" or "wf-rail", key = "rail" }, rows)
end

local function render_diff_card(state, f, idx: number, is_whole: boolean)
	local collapsed = is_whole and state.collapsed and state.collapsed[f.path] == true
	local dir, base = split_path(f.path)
	local sc = status_class(f.status or "M")

	local head_right = {}
	local imp_info = state.impact and state.impact.fileImpact and state.impact.fileImpact[f.path] or nil
	local callers_n = imp_info and tonumber(imp_info.callers) or 0
	if callers_n > 0 then
		table.insert(
			head_right,
			ui.el("span", { class = "wf-callers-badge", text = tostring(callers_n) .. " callers" })
		)
	end
	if f.binary then
		table.insert(head_right, ui.el("span", { class = "wf-dstat" }, { ui.el("span", { class = "w", text = "binary" }) }))
	else
		local st = {}
		if (f.adds or 0) > 0 then
			table.insert(st, ui.el("span", { class = "a", text = "+" .. tostring(f.adds) }))
		end
		if (f.dels or 0) > 0 then
			table.insert(st, ui.el("span", { class = "d", text = "−" .. tostring(f.dels) }))
		end
		if #st > 0 then
			table.insert(head_right, ui.el("span", { class = "wf-dstat" }, st))
		end
	end

	if f.truncated or f.deferred then
		local busy = state.loading_file_path == f.path
		table.insert(
			head_right,
			ui.button(busy and "Загружаю…" or (f.deferred and "Загрузить diff" or "Целиком"), {
				key = "full_" .. tostring(idx),
				size = "sm",
				variant = "quiet",
				disabled = busy,
				actions = { click = "full=" .. tostring(idx) },
			})
		)
	end

	if is_whole then
		local is_focused = state.focus_file == f.path
		table.insert(
			head_right,
			ui.button(is_focused and "Все файлы" or "Фокус", {
				key = "foc_" .. tostring(idx),
				size = "sm",
				variant = "quiet",
				actions = { click = is_focused and "unfocus_file" or ("file=" .. tostring(idx)) },
			})
		)
	end

	local head_left = {}
	if is_whole then
		table.insert(
			head_left,
			ui.button(collapsed and "▸" or "▾", {
				key = "col_" .. tostring(idx),
				size = "sm",
				variant = "quiet",
				class = "wf-chev-btn",
				actions = { click = "collapse=" .. tostring(idx) },
			})
		)
	end
	table.insert(head_left, ui.el("span", { class = "wf-fst " .. sc, text = f.status or "M" }))
	table.insert(
		head_left,
		ui.el("div", { class = "wf-dpath" }, {
			dir ~= "" and ui.el("span", { class = "dir", text = dir .. "/" }) or ui.el("span", { class = "dir", text = "" }),
			ui.el("span", { class = "nm", text = base }),
		})
	)

	local card_children = {
		ui.el("div", { class = "wf-dhead", key = "dh_" .. tostring(idx) }, {
			ui.el("div", { class = "wf-dhead-l" }, head_left),
			ui.el("div", { class = "wf-dhead-r" }, head_right),
		}),
	}

	if not collapsed then
		if f.binary then
			table.insert(card_children, ui.el("div", { class = "wf-dnotice" }, {
				ui.text({ ui.span("Бинарный файл — текстовый diff недоступен", "muted") }),
			}))
		elseif f.deferred then
			table.insert(card_children, ui.el("div", { class = "wf-dnotice" }, {
				ui.text({ ui.span("Большой ветка-diff: файл отложен для скорости. Нажмите «Загрузить diff».", "muted") }),
			}))
		elseif f.patch and f.patch ~= "" then
			table.insert(
				card_children,
				ui.el("div", { class = "wf-dbody", key = "db_" .. tostring(idx) }, {
					ui.diff(f.patch, f.path),
				})
			)
			if f.truncated then
				table.insert(card_children, ui.el("div", { class = "wf-dtrunc" }, {
					ui.text({ ui.span("Показана часть файла для плавной прокрутки — нажмите «Целиком» выше.", "muted") }),
				}))
			end
		else
			table.insert(card_children, ui.el("div", { class = "wf-dnotice" }, {
				ui.text({ ui.span("Пустой diff (изменены права доступа или пустой файл)", "muted") }),
			}))
		end
	end

	return ui.el("div", {
		key = "dc_" .. tostring(idx),
		class = collapsed and "wf-dcard collapsed" or "wf-dcard",
	}, card_children)
end

local function render_impact_strip(state, cx)
	local imp = state.impact
	if not imp or imp.available ~= true then
		return nil
	end
	local summary = trim(imp.summary)
	if summary == "" then
		return nil
	end
	local narrow = is_narrow(cx)
	local expanded = state.impact_open == true
	local sort_on = state.sort_by_impact == true
	local active_scope = state.impact_scope_filter or ""

	local bar_right = {}
	if active_scope ~= "" then
		table.insert(
			bar_right,
			ui.button("× " .. truncate(active_scope, 18), {
				key = "btn_imp_clear_scope",
				size = "sm",
				variant = "quiet",
				on = true,
				actions = { click = "clear_impact_scope" },
			})
		)
	end
	if (tonumber(imp.totalCallers) or 0) > 0 then
		table.insert(
			bar_right,
			ui.button(sort_on and "По риску ✓" or "По риску", {
				key = "btn_imp_sort",
				size = "sm",
				variant = "quiet",
				on = sort_on,
				actions = { click = "toggle_impact_sort" },
			})
		)
	end

	local wrap_children = {
		ui.el("div", { class = "wf-impact-bar", key = "impact_bar" }, {
			ui.button((expanded and "▴ " or "▾ ") .. "Impact · " .. truncate(summary, narrow and 34 or 72), {
				key = "btn_imp_toggle",
				size = "sm",
				variant = "quiet",
				class = "wf-impact-toggle",
				actions = { click = "toggle_impact" },
			}),
			ui.el("div", { class = "wf-impact-bar-r" }, bar_right),
		}),
	}

	if expanded then
		local drawer_rows = {}
		local scopes = imp.scopes or {}
		if #scopes > 0 then
			local chips = {}
			for i, sc in scopes do
				if i <= 10 then
					local on = active_scope == sc.name
					table.insert(
						chips,
						ui.button(tostring(sc.name) .. " (" .. tostring(sc.fileCount or 0) .. ")", {
							key = "imp_sc_" .. tostring(i),
							size = "sm",
							variant = "quiet",
							on = on,
							actions = { click = "impact_scope=" .. tostring(sc.name) },
						})
					)
				end
			end
			table.insert(drawer_rows, ui.el("div", { class = "wf-impact-chips", key = "impact_scopes" }, chips))
		end

		local top_files = imp.topFiles or {}
		if #top_files > 0 then
			local fbtns = {}
			for i, tf in top_files do
				if i <= (narrow and 4 or 6) then
					local _, base = split_path(tostring(tf.path or ""))
					local fidx = find_file_index(state.files or {}, tf.path)
					table.insert(
						fbtns,
						ui.button(truncate(base, 24) .. " · " .. tostring(tf.callers or 0), {
							key = "imp_tf_" .. tostring(i),
							size = "sm",
							variant = "quiet",
							actions = { click = "file=" .. tostring(fidx) },
						})
					)
				end
			end
			if #fbtns > 0 then
				table.insert(
					drawer_rows,
					ui.el("div", { class = "wf-impact-top", key = "impact_top" }, {
						ui.el("span", { class = "wf-impact-lbl", text = "Топ по вызовам:" }),
						ui.el("div", { class = "wf-impact-chips" }, fbtns),
					})
				)
			end
		end

		if #drawer_rows > 0 then
			table.insert(
				wrap_children,
				ui.el("div", { class = "wf-impact-drawer", key = "impact_drawer" }, drawer_rows)
			)
		end
	end

	return ui.el("div", { class = "wf-impact-wrap", key = "impact_wrap" }, wrap_children)
end

local function render_diff_feed(state, cx)
	local entries, prod_n, test_n = filtered_files(state)
	local narrow = is_narrow(cx)
	local is_whole = state.view_scope ~= "single"
	local feed_children = {}

	-- Commits picker strip when in commits tab
	if state.tab == "commits" then
		local commits = (state.scan and state.scan.commits) or {}
		if #commits == 0 then
			return ui.el("div", { class = "wf-empty", key = "no_commits" }, {
				ui.text({ ui.span("В этой ветке нет коммитов впереди базовой ветки", "muted") }),
			})
		end
		local c_btns = {}
		for i, c in commits do
			if i <= 15 then
				local sel = c.sha == state.selected_commit
				table.insert(
					c_btns,
					ui.button(c.shortSha .. " · " .. truncate(c.subject, narrow and 26 or 44), {
						key = "cm_" .. tostring(i),
						size = "sm",
						variant = "quiet",
						on = sel,
						actions = { click = "commit=" .. tostring(i) },
					})
				)
			end
		end
		table.insert(feed_children, ui.el("div", { class = "wf-commit-bar", key = "commit_bar" }, c_btns))
	end

	-- Mobile collapsible file drawer
	if narrow and state.mobile_files_open then
		table.insert(feed_children, render_file_rail(state, cx))
	end

	-- Compact 1-line (~28px) collapsible impact strip directly above whole diff
	local impact_strip = render_impact_strip(state, cx)
	if impact_strip then
		table.insert(feed_children, impact_strip)
	end

	-- Helper to locate selected_file inside visible entries
	local vis_idx = 1
	for k, e in entries do
		if e.file.path == state.selected_file then
			vis_idx = k
			break
		end
	end

	-- Single-file stepper bar OR active filter chip
	if not is_whole and #entries > 0 then
		table.insert(
			feed_children,
			ui.el("div", { class = "wf-step-bar", key = "step_bar" }, {
				ui.button("‹ Предыдущий", {
					key = "btn_prev",
					size = "sm",
					variant = "quiet",
					disabled = #entries <= 1,
					actions = { click = "step=-1" },
				}),
				ui.el("span", { class = "wf-step-num", text = tostring(vis_idx) .. " / " .. tostring(#entries) }),
				ui.button("Следующий ›", {
					key = "btn_next",
					size = "sm",
					variant = "quiet",
					disabled = #entries <= 1,
					actions = { click = "step=1" },
				}),
			})
		)
	elseif is_whole and state.focus_file and state.focus_file ~= "" then
		table.insert(
			feed_children,
			ui.el("div", { class = "wf-filter-bar", key = "filter_bar" }, {
				ui.text({ ui.span("Фильтр: ", "muted"), ui.span(state.focus_file, "mono") }),
				ui.button("Показать все " .. tostring(#entries) .. " файлов", {
					key = "btn_unfilter",
					size = "sm",
					variant = "quiet",
					on = true,
					actions = { click = "unfocus_file" },
				}),
			})
		)
	end

	if state.diff_loading then
		table.insert(feed_children, ui.el("div", { class = "wf-empty", key = "diff_loading" }, {
			ui.text({ ui.span("Загружаю diff по всем файлам…", "muted") }),
		}))
	elseif state.diff_error then
		table.insert(feed_children, ui.el("div", { class = "wf-err", key = "diff_err" }, {
			ui.text({ ui.span(state.diff_error, "error") }),
		}))
	elseif #entries == 0 then
		if state.test_filter == "no_tests" and test_n > 0 then
			table.insert(feed_children, ui.el("div", { class = "wf-empty wf-empty-row", key = "diff_only_tests" }, {
				ui.text({
					ui.span("Все изменённые файлы (" .. tostring(test_n) .. ") — тесты (скрыты фильтром «Без тестов»).", "muted"),
				}),
				ui.button("Показать тесты (f)", {
					key = "btn_show_tests_empty",
					size = "sm",
					variant = "quiet",
					on = true,
					actions = { click = "cycle_tests" },
				}),
			}))
		elseif state.test_filter == "only_tests" and prod_n > 0 then
			table.insert(feed_children, ui.el("div", { class = "wf-empty wf-empty-row", key = "diff_no_tests" }, {
				ui.text({
					ui.span("В этом diff нет тест-файлов (есть " .. tostring(prod_n) .. " обычных).", "muted"),
				}),
				ui.button("Показать все (f)", {
					key = "btn_show_all_empty",
					size = "sm",
					variant = "quiet",
					on = true,
					actions = { click = "cycle_tests" },
				}),
			}))
		else
			table.insert(feed_children, ui.el("div", { class = "wf-empty", key = "diff_empty" }, {
				ui.text({ ui.span("Рабочее дерево и ветка чистые — изменений нет.", "muted") }),
			}))
		end
	elseif is_whole then
		for _, e in entries do
			local f, i = e.file, e.idx
			if not state.focus_file or state.focus_file == "" or f.path == state.focus_file then
				table.insert(feed_children, render_diff_card(state, f, i, true))
			end
		end
	else
		local e = entries[vis_idx]
		if e then
			table.insert(feed_children, render_diff_card(state, e.file, e.idx, false))
		end
	end

	return ui.el("div", { class = "wf-feed", key = "feed" }, feed_children)
end

-- ============================================================================
-- Bento Delivery View (`tab == "ship"`)
-- ============================================================================

local function render_ship_view(state, cx)
	local scan = state.scan
	if not scan then
		return ui.el("div", { class = "wf-empty" }, { ui.text({ ui.span("Нет открытого репозитория", "muted") }) })
	end
	local cls = scan.classification or {}
	local cur = scan.current or {}
	local is_work = cls.repoClass == "work"
	local agents = scan.repoAgents or {}
	local mr = state.extras and state.extras.gitlab and state.extras.gitlab.mr or nil
	local lin = state.extras and state.extras.linear or nil

	local out = {}

	if state.action_result then
		local r = state.action_result
		local cls_res = r.pending and "wf-res pending" or (r.ok and "wf-res ok" or "wf-res err")
		local res_children = {
			ui.el("div", { class = "wf-res-head" }, {
				ui.el("span", {
					class = r.pending and "wf-res-tag accent" or (r.ok and "wf-res-tag ok" or "wf-res-tag err"),
					text = r.pending and "Выполняется…" or (r.ok and "Готово" or "Ошибка"),
				}),
				ui.el("span", { class = "wf-res-title", text = tostring(r.title or "") }),
			}),
			ui.text({ ui.span(tostring(r.summary or ""), r.ok and "muted" or "error") }),
		}
		if r.detail and r.detail ~= "" then
			table.insert(res_children, ui.code(r.detail, "text"))
		end
		table.insert(out, ui.el("div", { class = cls_res, key = "action_res" }, res_children))
	end

	-- Bento Tile 1: Agent Handoff (Finalize & Review Note)
	local agent_chips = {}
	for i, a in agents do
		local active = a.pane == state.target_pane
		table.insert(
			agent_chips,
			ui.button(truncate(a.title or ("pane " .. tostring(a.pane)), 30), {
				key = "ag_" .. tostring(i),
				size = "sm",
				variant = "quiet",
				on = active,
				actions = { click = "agent=" .. tostring(a.pane) },
			})
		)
	end

	local tile_agent_children = {
		ui.el("div", { class = "wf-bento-head" }, {
			ui.el("span", { class = "wf-bento-title", text = "Передать агенту" }),
			ui.el("span", {
				class = #agents > 0 and "wf-pill-ok" or "wf-pill-muted",
				text = #agents > 0 and (tostring(#agents) .. " live") or "нет панели",
			}),
		}),
	}
	if #agent_chips > 0 then
		table.insert(tile_agent_children, ui.el("div", { class = "wf-chip-row", key = "ag_row" }, agent_chips))
	else
		table.insert(
			tile_agent_children,
			ui.text({ ui.span("В этом репо не найдено активного omp/agy. Промпт можно скопировать.", "muted") })
		)
	end

	table.insert(
		tile_agent_children,
		ui.el("div", { class = "wf-btn-row", key = "ag_presets" }, {
			ui.button(is_work and "Отправить на финалайз" or "Агенту: коммит + wt ship", {
				key = "btn_send_fin",
				variant = "quiet",
				class = "wf-cta",
				icon = "send",
				disabled = state.action_busy == true or #agents == 0,
				actions = { click = "send_finalize" },
			}),
			ui.button("Смержил → cleanup", {
				key = "btn_send_cln",
				variant = "quiet",
				class = "wf-btn-soft",
				disabled = state.action_busy == true or #agents == 0,
				actions = { click = "send_cleanup" },
			}),
			ui.button("Копировать", {
				key = "btn_copy_fin",
				variant = "quiet",
				class = "wf-btn-ghost",
				actions = { click = "copy_finalize" },
			}),
		})
	)

	table.insert(
		tile_agent_children,
		ui.el("div", { class = "wf-editor-box", key = "note_box" }, {
			ui.node("editor", {
				key = "note_editor",
				text = state.note_draft or "",
				placeholder = "Замечание агенту по диффу (можно надиктовать голосом)…",
				rows = 2,
			}),
			ui.el("div", { class = "wf-btn-row" }, {
				ui.button("Отправить замечание", {
					key = "btn_send_note",
					size = "sm",
					variant = "quiet",
					class = "wf-btn-soft",
					disabled = state.action_busy == true or #agents == 0 or trim(state.note_draft) == "",
					actions = { click = "send_note" },
				}),
			}),
		})
	)

	local tile_agent = ui.el("div", { class = "wf-bento-tile", key = "tile_agent" }, tile_agent_children)

	-- Bento Tile 2: Worktrunk & Forge Gate
	local kv_rows = {
		{ ui.span("Репозиторий", "muted"), ui.span(tostring(cls.repoId or "") .. " (" .. tostring(cls.repoClass or "") .. ")", "mono") },
		{ ui.span("Ветка → база", "muted"), ui.span(tostring(cur.shortName or "—") .. " → " .. tostring(scan.defaultBranch or "main"), "mono") },
		{
			ui.span("Состояние", "muted"),
			ui.span(
				(cur.dirty and ("●" .. tostring((cur.counts and cur.counts.total) or 1) .. " изм.") or "clean")
					.. ((cur.ahead and cur.ahead > 0) and (" · ↑" .. tostring(cur.ahead)) or "")
					.. ((cur.behind and cur.behind > 0) and (" · ↓" .. tostring(cur.behind)) or ""),
				cur.dirty and "warning" or "success"
			),
		},
	}
	if lin and lin.identifier then
		table.insert(kv_rows, { ui.span("Linear", "muted"), ui.span(tostring(lin.identifier), "info") })
	end
	if mr and mr.iid then
		local ci = tostring(mr.pipelineStatus or "none")
		table.insert(kv_rows, {
			ui.span("GitLab MR", "muted"),
			ui.span("!" .. tostring(mr.iid) .. " · " .. tostring(mr.state) .. " · CI: " .. ci, ci == "success" and "success" or "warning"),
		})
	end

	local tile_gate_children = {
		ui.el("div", { class = "wf-bento-head" }, {
			ui.el("span", { class = "wf-bento-title", text = is_work and "Work Repo · MR Gate" or "Personal · wt ship" }),
			ui.el("span", {
				class = is_work and "wf-pill-warn" or "wf-pill-ok",
				text = is_work and "fail-closed" or (cls.deployManifest and "deploy ✓" or "ff-merge"),
			}),
		}),
		ui.kv(kv_rows),
	}

	if is_work then
		local work_btns = {}
		if cls.hasWorkShip then
			table.insert(
				work_btns,
				ui.button("Push & MR (wt ship)", {
					key = "btn_work_ship",
					variant = "quiet",
					class = "wf-cta",
					disabled = state.action_busy == true or cur.dirty == true,
					title = cur.dirty and "Сначала закоммитьте изменения" or "Push + MR без мержа",
					actions = { click = "gate=work_ship" },
				})
			)
		end
		if cls.isGitlabWork then
			table.insert(
				work_btns,
				ui.button("GitLab Gate (биометрия)", {
					key = "btn_gl_gate",
					variant = "quiet",
					class = "wf-btn-soft",
					actions = { click = "open_gitlab_gate" },
				})
			)
		end
		if mr and mr.state == "opened" and not mr.draft then
			local green = mr.pipelineStatus == "success" and mr.headSha ~= nil and mr.headSha ~= ""
			table.insert(
				work_btns,
				ui.button("Merge MR !" .. tostring(mr.iid), {
					key = "btn_gl_merge",
					variant = "quiet",
					class = green and "wf-btn-danger" or "wf-btn-ghost",
					disabled = state.action_busy == true or not green,
					title = green and "Явный мерж по проверенному SHA" or "Требуется зелёный CI",
					actions = { click = "gate=gitlab_merge" },
				})
			)
		end
		table.insert(
			work_btns,
			ui.button("wt cleanup", {
				key = "btn_cln",
				variant = "quiet",
				class = "wf-btn-ghost",
				disabled = state.action_busy == true or cur.isDefaultBranch == true or cur.dirty == true,
				actions = { click = "gate=cleanup" },
			})
		)
		table.insert(tile_gate_children, ui.el("div", { class = "wf-btn-row", key = "work_btns" }, work_btns))
	elseif cls.canPersonalShip then
		if cur.dirty then
			table.insert(
				tile_gate_children,
				ui.el("div", { class = "wf-editor-box", key = "cm_box" }, {
					ui.node("editor", {
						key = "commit_editor",
						text = state.commit_msg or "",
						placeholder = "feat(...): сообщение коммита перед wt ship",
						rows = 1,
					}),
					ui.el("div", { class = "wf-btn-row" }, {
						ui.button("Commit all", {
							key = "btn_p_commit",
							size = "sm",
							variant = "quiet",
							class = "wf-btn-soft",
							disabled = state.action_busy == true or trim(state.commit_msg) == "",
							actions = { click = "gate=commit" },
						}),
					}),
				})
			)
		end
		table.insert(
			tile_gate_children,
			ui.el("div", { class = "wf-btn-row", key = "pers_btns" }, {
				ui.button("Ship & Merge (wt ship)", {
					key = "btn_p_ship",
					variant = "quiet",
					class = "wf-cta",
					disabled = state.action_busy == true or cur.dirty == true or cur.isDefaultBranch == true,
					actions = { click = "gate=ship" },
				}),
				ui.button("Dry-run", {
					key = "btn_dry",
					variant = "quiet",
					class = "wf-btn-soft",
					disabled = state.action_busy == true,
					actions = { click = "dry_run" },
				}),
				ui.button(state.rebase_opt and "Rebase: вкл" or "Rebase: выкл", {
					key = "btn_reb",
					variant = "quiet",
					class = state.rebase_opt and "wf-chip on" or "wf-btn-ghost",
					actions = { click = "toggle_rebase" },
				}),
				ui.button("wt cleanup", {
					key = "btn_p_cln",
					variant = "quiet",
					class = "wf-btn-ghost",
					disabled = state.action_busy == true or cur.isDefaultBranch == true or cur.dirty == true,
					actions = { click = "gate=cleanup" },
				}),
			})
		)
	end

	local tile_gate = ui.el("div", { class = "wf-bento-tile", key = "tile_gate" }, tile_gate_children)

	table.insert(
		out,
		ui.el("div", { class = is_narrow(cx) and "wf-bento-grid narrow" or "wf-bento-grid", key = "bento" }, {
			tile_agent,
			tile_gate,
		})
	)

	return ui.el("div", { class = "wf-ship-wrap", key = "ship_wrap" }, out)
end

-- ============================================================================
-- Overview View (`tab == "overview"`)
-- ============================================================================

local function render_overview(state, cx)
	if state.overview_loading and not state.overview then
		return ui.el("div", { class = "wf-empty" }, { ui.text({ ui.span("Сканирую активные worktrees…", "muted") }) })
	end
	local ov = state.overview
	if not ov or not ov.worktrees or #ov.worktrees == 0 then
		return ui.el("div", { class = "wf-empty" }, { ui.text({ ui.span("Активных worktrees с изменениями не найдено", "muted") }) })
	end
	local narrow = is_narrow(cx)
	local rows = {}
	for i, wt in ov.worktrees do
		local is_work = wt.repoClass == "work"
		local active = wt.path == state.active_wt
		local meta = {}
		table.insert(meta, ui.el("span", { class = is_work and "wf-class-tag work" or "wf-class-tag personal", text = is_work and "WORK" or "MY" }))
		if wt.hasRepoAgent then
			table.insert(meta, ui.el("span", { class = "wf-pill-ok", text = "live" }))
		end
		if wt.dirty then
			table.insert(meta, ui.el("span", { class = "wf-pill-warn", text = "●" .. tostring((wt.counts and wt.counts.total) or 1) }))
		end
		if (wt.ahead or 0) > 0 then
			table.insert(meta, ui.el("span", { class = "wf-pill-muted", text = "↑" .. tostring(wt.ahead) }))
		end

		table.insert(
			rows,
			ui.el("button", {
				key = "ov_" .. tostring(i),
				class = active and "wf-ov-row active" or "wf-ov-row",
				actions = { click = "ov=" .. tostring(i) },
			}, {
				ui.el("div", { class = "wf-ov-info" }, {
					ui.el("span", { class = "wf-ov-repo", text = wt.repoId }),
					ui.el("span", { class = "wf-ov-branch", text = truncate(wt.shortName, narrow and 28 or 54) }),
				}),
				ui.el("div", { class = "wf-ov-meta" }, meta),
			})
		)
	end
	return ui.el("div", { class = "wf-ov-list", key = "ov_list" }, rows)
end

-- ============================================================================
-- GPU ConfirmGate Overlay (`layer` — KineticSwipeConfirm)
-- ============================================================================

local function render_gate_layer(state)
	local g = state.gate
	if not g then
		return nil
	end
	local phase_cls = "wf-gate " .. tostring(g.phase or "armed")
	local body = {
		ui.el("div", { class = "wf-gate-hero" }, {
			ui.el("span", { class = "wf-gate-title", text = g.title }),
			ui.text({ ui.span(g.desc, "muted") }),
		}),
	}

	if g.phase == "sending" then
		table.insert(
			body,
			ui.el("div", { class = "wf-gate-flight" }, {
				ui.el("div", { class = "wf-gate-flux" }),
				ui.text({ ui.span("Выполняю " .. tostring(g.action_name) .. "…", "muted") }),
			})
		)
	elseif g.phase == "settled_ok" then
		table.insert(
			body,
			ui.el("div", { class = "wf-gate-ok" }, {
				ui.el("span", { class = "wf-gate-check", text = "✓" }),
				ui.el("span", { class = "wf-gate-ok-t", text = "Выполнено" }),
			})
		)
		if g.detail and g.detail ~= "" then
			table.insert(body, ui.code(truncate(g.detail, 1200), "text"))
		end
	elseif g.phase == "settled_err" then
		table.insert(
			body,
			ui.el("div", { class = "wf-gate-err" }, {
				ui.text({ ui.span(g.error or "Ошибка", "error") }),
			})
		)
	else
		-- Armed rail
		table.insert(
			body,
			ui.el("div", { class = "wf-gate-rail armed" }, {
				ui.text({ ui.span("Шаг 2 из 2: подтвердите запуск команды", "muted") }),
				ui.button(g.confirm_label or "Подтвердить", {
					key = "gate_go",
					variant = "quiet",
					class = g.danger and "wf-btn-danger" or "wf-cta",
					actions = { click = "gate_confirm" },
				}),
			})
		)
	end

	local footer = {
		ui.button(g.phase == "settled_ok" and "Готово" or "Закрыть", {
			key = "gate_close",
			size = "sm",
			variant = "quiet",
			class = "wf-btn-ghost",
			disabled = g.phase == "sending",
			actions = { click = "gate_close" },
		}),
	}
	if g.phase == "settled_err" then
		table.insert(
			footer,
			ui.button("Повторить", {
				key = "gate_retry",
				size = "sm",
				variant = "quiet",
				class = "wf-cta",
				actions = { click = "gate_confirm" },
			})
		)
	end
	table.insert(body, ui.el("div", { class = "wf-gate-foot" }, footer))

	return ui.node("overlay", {
		key = "confirm_gate",
		head = "Worktrunk ConfirmGate",
		size = "sm",
		modal = true,
	}, {
		ui.el("div", { class = phase_cls, key = "gate_body" }, body),
	})
end

-- ============================================================================
-- Block Definition (`wt-flow.flow`)
-- ============================================================================

tern.block.define("flow", {
	font = "sans",
	features = { "edit" },

	init = function(cx, args, saved)
		local arg_cwd = (type(args) == "table" and type(args[1]) == "string" and args[1] ~= "") and args[1] or nil
		local arg_pane = (type(args) == "table" and tonumber(args[2])) or nil
		local arg_tab = (type(args) == "table" and type(args[3]) == "string" and args[3] ~= "") and args[3] or nil

		local saved_wt = (type(saved) == "table" and type(saved.active_wt) == "string" and saved.active_wt ~= "") and saved.active_wt or nil
		local start_cwd = arg_cwd or cx.cwd or saved_wt or ""

		local state = {
			tab = arg_tab or "branch",
			diff_mode = "branch",
			view_scope = "all", -- Whole Diff across ALL files by default!
			test_filter = "no_tests", -- Default: hide test files; `f` cycles no_tests -> only_tests -> all
			active_wt = start_cwd,
			preferred_pane = arg_pane,
			target_pane = arg_pane,
			focus_file = "",
			selected_file = "",
			selected_commit = "",
			files = {},
			collapsed = {},
			total_adds = 0,
			total_dels = 0,
			budget_exhausted = false,
			diff_loading = false,
			diff_error = nil,
			loading_file_path = nil,
			loading = true,
			scan = nil,
			extras = nil,
			extras_loading = false,
			overview = nil,
			overview_loading = false,
			wt_pocket_open = false,
			mobile_files_open = false,
			note_draft = "",
			commit_msg = "",
			rebase_opt = false,
			gate = nil,
			action_busy = false,
			action_result = nil,
			error = nil,
			scan_gen = 0,
			diff_gen = 0,
			extras_gen = 0,
		}

		if state.tab == "overview" or start_cwd == "" then
			state.tab = "overview"
			state.loading = false
			load_overview(state, cx)
		else
			load_worktree(state, cx, start_cwd, false)
		end

		return state
	end,

	save = function(state)
		return { active_wt = state.active_wt }
	end,

	title = function(state)
		local cls = state.scan and state.scan.classification or {}
		local cur = state.scan and state.scan.current or {}
		if cls.repoId and cur.shortName then
			return "WT · " .. cls.repoId .. " (" .. truncate(cur.shortName, 22) .. ")"
		end
		return "Worktrunk Flow"
	end,

	view = function(state, cx)
		local narrow = is_narrow(cx)
		local main_children = { render_toolbar(state, cx) }

		if state.error and state.tab ~= "overview" then
			table.insert(main_children, ui.el("div", { class = "wf-err", key = "top_err" }, {
				ui.text({ ui.span(state.error, "error") }),
			}))
		end

		if state.loading and not state.scan then
			table.insert(main_children, ui.el("div", { class = "wf-empty", key = "loading_card" }, {
				ui.text({ ui.span("Сканирую worktree и собираю diff…", "muted") }),
			}))
		elseif state.tab == "overview" then
			table.insert(main_children, render_overview(state, cx))
		elseif state.tab == "ship" then
			table.insert(main_children, render_ship_view(state, cx))
		else
			if narrow then
				table.insert(main_children, ui.el("div", { class = "wf-workspace narrow", key = "ws" }, {
					render_diff_feed(state, cx),
				}))
			else
				table.insert(main_children, ui.el("div", { class = "wf-workspace", key = "ws" }, {
					render_file_rail(state, cx),
					render_diff_feed(state, cx),
				}))
			end
		end

		-- Quiet bottom dock (zero stretched buttons!)
		local cur = state.scan and state.scan.current or {}
		local agents = (state.scan and state.scan.repoAgents) or {}
		local vis_entries = filtered_files(state)
		local left_meta = ""
		if cur.shortName then
			left_meta = tostring(cur.shortName) .. " · " .. tostring(#vis_entries) .. "/" .. tostring(#(state.files or {})) .. " файл."
			if #agents > 0 then
				left_meta ..= " · live: " .. truncate(agents[1].title, 26)
			end
		else
			left_meta = "Worktrunk Flow"
		end
		local hints = narrow
			and "Тап по заголовку файла сворачивает diff"
			or "j/k файлы · f тесты · a все/1 · 1-3 режимы · g доставка · r обновить"

		return {
			main = ui.el("div", { class = narrow and "wf-root narrow" or "wf-root", key = "root" }, main_children),
			dock = ui.el("div", { class = "wf-dock", key = "dock" }, {
				ui.el("span", { class = "wf-dock-l", text = left_meta }),
				ui.el("span", { class = "wf-dock-r", text = hints }),
			}),
			layer = render_gate_layer(state),
		}
	end,

	key = function(state, key, cx)
		local k = key.key
		if state.gate then
			if k == "Escape" and state.gate.phase ~= "sending" then
				state.gate = nil
				return true
			end
			return false
		end
		if key.ctrl or key.alt or key.super then
			return false
		end
		if k == "Escape" then
			if state.wt_pocket_open then
				state.wt_pocket_open = false
				return true
			elseif state.focus_file and state.focus_file ~= "" then
				state.focus_file = ""
				return true
			end
			return false
		elseif k == "r" then
			if state.tab == "overview" then
				load_overview(state, cx)
			elseif state.active_wt then
				load_worktree(state, cx, state.active_wt, true)
			end
			return true
		elseif k == "a" then
			state.view_scope = (state.view_scope == "single") and "all" or "single"
			state.focus_file = ""
			return true
		elseif k == "f" then
			state.test_filter = cycle_test_filter_mode(state.test_filter)
			state.focus_file = ""
			local entries = filtered_files(state)
			if #entries > 0 then
				state.selected_file = entries[1].file.path
			end
			return true
		elseif k == "w" then
			state.tab = (state.tab == "overview") and "branch" or "overview"
			if state.tab == "overview" then
				load_overview(state, cx)
			end
			return true
		elseif k == "g" then
			state.tab = (state.tab == "ship") and "branch" or "ship"
			return true
		elseif k == "i" then
			if state.impact and state.impact.available then
				state.impact_open = not (state.impact_open == true)
				return true
			end
			return false
		elseif k == "1" then
			state.tab = "branch"
			load_whole_diff(state, cx, "branch", nil)
			return true
		elseif k == "2" then
			state.tab = "working"
			load_whole_diff(state, cx, "working", nil)
			return true
		elseif k == "3" then
			state.tab = "commits"
			load_whole_diff(state, cx, "commits", nil)
			return true
		elseif k == "j" or k == "]" then
			local entries = filtered_files(state)
			if #entries > 0 then
				local cur_path = state.view_scope == "single" and state.selected_file or state.focus_file
				local idx = 0
				for pos, e in entries do
					if e.file.path == cur_path then
						idx = pos
						break
					end
				end
				local nxt = (idx % #entries) + 1
				local p = entries[nxt].file.path
				if state.view_scope == "single" then
					state.selected_file = p
				else
					state.focus_file = p
					state.collapsed[p] = false
				end
				return true
			end
		elseif k == "k" or k == "[" then
			local entries = filtered_files(state)
			if #entries > 0 then
				local cur_path = state.view_scope == "single" and state.selected_file or state.focus_file
				local idx = 1
				for pos, e in entries do
					if e.file.path == cur_path then
						idx = pos
						break
					end
				end
				local prev = ((idx - 2) % #entries) + 1
				local p = entries[prev].file.path
				if state.view_scope == "single" then
					state.selected_file = p
				else
					state.focus_file = p
					state.collapsed[p] = false
				end
				return true
			end
		end
		return false
	end,

	event = function(state, ev, cx)
		-- Focus native editors on click
		if ev.ev == "focus" then
			cx:frame({ { "focus", ev.id } })
			return
		end

		-- Handle native UTF-16 editor edits cleanly
		if ev.ev == "edit" then
			local id = tostring(ev.id or "")
			if id:find("note_editor", 1, true) then
				local cur = state.note_draft or ""
				if ev.from ~= nil and ev.to ~= nil and ev.len == utf16.len(cur) then
					state.note_draft = utf16.splice(cur, ev.from, ev.to, ev.text or "")
				elseif type(ev.text) == "string" then
					state.note_draft = ev.text
				end
				cx:render()
			elseif id:find("commit_editor", 1, true) then
				local cur = state.commit_msg or ""
				if ev.from ~= nil and ev.to ~= nil and ev.len == utf16.len(cur) then
					state.commit_msg = utf16.splice(cur, ev.from, ev.to, ev.text or "")
				elseif type(ev.text) == "string" then
					state.commit_msg = ev.text
				end
				cx:render()
			end
			return
		end

		if ev.ev ~= "action" then
			return
		end

		local act = tostring(ev.act or "")
		local val = ev.value
		-- Support both Tern's auto-split (`ev.act="file", ev.value="1"`) and raw `"file=1"`
		if val == nil then
			local k, v = act:match("^([^=]+)=(.*)$")
			if k then
				act = k
				val = v
			end
		end

		if act == "refresh" then
			if state.tab == "overview" then
				load_overview(state, cx)
			elseif state.active_wt then
				load_worktree(state, cx, state.active_wt, true)
			end
			refresh_widget()
		elseif act == "toggle_wt_pocket" then
			state.wt_pocket_open = not state.wt_pocket_open
			cx:render()
		elseif act == "tab" and type(val) == "string" then
			state.tab = val
			state.wt_pocket_open = false
			if val == "overview" then
				load_overview(state, cx)
			elseif val == "branch" or val == "working" or val == "commits" then
				load_whole_diff(state, cx, val, nil)
			else
				cx:render()
			end
		elseif act == "scope" and (val == "all" or val == "single") then
			state.view_scope = val
			if val == "all" then
				state.focus_file = ""
			else
				local entries = filtered_files(state)
				if state.selected_file == "" and #entries > 0 then
					state.selected_file = entries[1].file.path
				end
			end
			cx:render()
		elseif act == "cycle_tests" then
			state.test_filter = cycle_test_filter_mode(state.test_filter)
			state.focus_file = ""
			local entries = filtered_files(state)
			if #entries > 0 then
				state.selected_file = entries[1].file.path
			end
			cx:render()
		elseif act == "wt" then
			local idx = tonumber(val)
			local wt = idx and state.scan and state.scan.worktrees and state.scan.worktrees[idx]
			if wt and wt.path then
				state.selected_file = ""
				state.focus_file = ""
				state.mobile_files_open = false
				state.tab = "branch"
				load_worktree(state, cx, wt.path, true)
			end
		elseif act == "ov" then
			local idx = tonumber(val)
			local wt = idx and state.overview and state.overview.worktrees and state.overview.worktrees[idx]
			if wt and wt.path then
				state.selected_file = ""
				state.focus_file = ""
				state.tab = "branch"
				load_worktree(state, cx, wt.path, true)
			end
		elseif act == "file" then
			local idx = tonumber(val)
			local f = idx and state.files and state.files[idx]
			if f then
				state.mobile_files_open = false
				if state.view_scope == "single" then
					state.selected_file = f.path
				else
					-- Toggle focus on the clicked file in Whole Diff mode
					if state.focus_file == f.path then
						state.focus_file = ""
					else
						state.focus_file = f.path
						state.collapsed[f.path] = false
					end
				end
				cx:render()
			end
		elseif act == "unfocus_file" then
			state.focus_file = ""
			cx:render()
		elseif act == "toggle_impact" then
			state.impact_open = not (state.impact_open == true)
			cx:render()
		elseif act == "toggle_impact_sort" then
			state.sort_by_impact = not (state.sort_by_impact == true)
			cx:render()
		elseif act == "impact_scope" and type(val) == "string" then
			if state.impact_scope_filter == val then
				state.impact_scope_filter = ""
			else
				state.impact_scope_filter = val
				state.focus_file = ""
			end
			cx:render()
		elseif act == "clear_impact_scope" then
			state.impact_scope_filter = ""
			cx:render()
		elseif act == "step" then
			local delta = tonumber(val) or 0
			local entries = filtered_files(state)
			if #entries > 0 then
				local cur_pos = 1
				for pos, e in entries do
					if e.file.path == state.selected_file then
						cur_pos = pos
						break
					end
				end
				local nxt = ((cur_pos - 1 + delta) % #entries) + 1
				state.selected_file = entries[nxt].file.path
				cx:render()
			end
		elseif act == "collapse" then
			local idx = tonumber(val)
			local f = idx and state.files and state.files[idx]
			if f then
				state.collapsed[f.path] = not (state.collapsed[f.path] == true)
				cx:render()
			end
		elseif act == "collapse_all" then
			for _, f in state.files or {} do
				state.collapsed[f.path] = true
			end
			cx:render()
		elseif act == "expand_all" then
			state.collapsed = {}
			cx:render()
		elseif act == "full" then
			local idx = tonumber(val)
			if idx then
				load_full_file_patch(state, cx, idx)
			end
		elseif act == "commit" then
			local idx = tonumber(val)
			local c = idx and state.scan and state.scan.commits and state.scan.commits[idx]
			if c and c.sha then
				state.focus_file = ""
				state.selected_file = ""
				load_whole_diff(state, cx, "commits", c.sha)
			end
		elseif act == "toggle_mobile_files" then
			state.mobile_files_open = not state.mobile_files_open
			cx:render()
		elseif act == "url" and type(val) == "string" and val ~= "" then
			cx:open(val)
		elseif act == "agent" then
			state.target_pane = tonumber(val)
			cx:render()
		elseif act == "send_finalize" then
			send_to_agent(state, cx, default_finalize_prompt(state), "Отправить на финалайз")
		elseif act == "send_cleanup" then
			send_to_agent(state, cx, default_cleanup_prompt(state), "Смержил → wt cleanup")
		elseif act == "copy_finalize" then
			cx:copy(default_finalize_prompt(state))
			cx:toast("success", "Скопировано", "Промпт финализации в буфере обмена")
		elseif act == "send_note" then
			local note = trim(state.note_draft)
			if note ~= "" then
				local prefix = ""
				local fp = state.view_scope == "single" and state.selected_file or state.focus_file
				if fp and fp ~= "" then
					prefix = "[По файлу `" .. fp .. "`] "
				end
				send_to_agent(state, cx, prefix .. note, "Замечание агенту")
				state.note_draft = ""
			end
		elseif act == "open_gitlab_gate" then
			local repo_id = (state.scan and state.scan.classification and state.scan.classification.repoId) or ""
			cx:open("tern://gitlab?repo=" .. repo_id)
		elseif act == "toggle_rebase" then
			state.rebase_opt = not state.rebase_opt
			cx:render()
		elseif act == "dry_run" then
			local extra = state.rebase_opt and { "--rebase" } or {}
			state.gate = {
				phase = "armed",
				action_name = "dry-run-ship",
				title = "Dry-run wt ship",
				desc = "Read-only проверка guard/verify/FF/deploy без изменений.",
				confirm_label = "Запустить",
				danger = false,
				extra_args = extra,
			}
			execute_gate(state, cx)
		elseif act == "gate" and type(val) == "string" then
			local cur = state.scan and state.scan.current or {}
			local def = (state.scan and state.scan.defaultBranch) or "main"
			if val == "ship" then
				state.gate = {
					phase = "armed",
					action_name = "ship",
					title = "wt ship · " .. tostring(cur.shortName) .. " → " .. tostring(def),
					desc = "verify → --ff-only merge в " .. tostring(def) .. " → push → live deploy из primary → cleanup.",
					confirm_label = "Подтвердить Ship",
					danger = false,
					extra_args = state.rebase_opt and { "--rebase" } or {},
				}
			elseif val == "commit" then
				local msg = trim(state.commit_msg)
				state.gate = {
					phase = "armed",
					action_name = "commit",
					title = "git commit (personal)",
					desc = "git add -A && git commit -m \"" .. truncate(msg, 64) .. "\"",
					confirm_label = "Закоммитить",
					danger = false,
					extra_args = { "--message", msg },
				}
			elseif val == "work_ship" then
				state.gate = {
					phase = "armed",
					action_name = "work-ship",
					title = "wt ship · " .. tostring(cur.shortName),
					desc = "Выполнит push ветки и откроет/обновит GitLab MR (без мержа).",
					confirm_label = "Push & MR",
					danger = false,
					extra_args = {},
				}
			elseif val == "gitlab_merge" then
				local mr = state.extras and state.extras.gitlab and state.extras.gitlab.mr or nil
				if mr then
					state.gate = {
						phase = "armed",
						action_name = "gitlab-merge",
						title = "Merge MR !" .. tostring(mr.iid) .. " → " .. tostring(mr.targetBranch),
						desc = "Точный SHA: " .. tostring(mr.headSha):sub(1, 10) .. " · CI: " .. tostring(mr.pipelineStatus) .. ".",
						confirm_label = "Подтвердить Merge",
						danger = true,
						extra_args = { "--iid", tostring(mr.iid), "--sha", tostring(mr.headSha) },
					}
				end
			elseif val == "cleanup" then
				state.gate = {
					phase = "armed",
					action_name = "cleanup",
					title = "wt cleanup · " .. tostring(cur.shortName),
					desc = "Проверит факт мержа и чистоту дерева, удалит worktree и запустит linear observe.",
					confirm_label = "Выполнить cleanup",
					danger = true,
					extra_args = { "--branch", tostring(cur.branch or "") },
				}
			end
			cx:render()
		elseif act == "gate_confirm" then
			if state.gate and state.gate.action_name == "commit" then
				state.commit_msg = ""
			end
			execute_gate(state, cx)
		elseif act == "gate_close" then
			if state.gate and state.gate.phase ~= "sending" then
				state.gate = nil
				cx:render()
			end
		end
	end,
})
