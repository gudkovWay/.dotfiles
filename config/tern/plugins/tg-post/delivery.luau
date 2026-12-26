--!nonstrict
-- No authoring or Telegram parsing here. Only the daemon can attest a route.
local M = {}

local function present(value)
	return type(value) == "string" and value:find("%S") ~= nil
end

function M.ready(s)
	local p = s.post
	if not p or not p.ok or not present(p.revision) or s.pending or s.loading or s.media_error then return false end
	for _, d in ipairs(p.diagnostics or {}) do
		if d.severity == "error" then return false end
	end
	return true
end

function M.verified(s)
	local v = s.verified
	if not M.ready(s) or not v or not v.ok or v.status ~= "dry-run" then return false end
	local dest = v.destination
	return v.revision == s.post.revision and present(v.delivery_revision) and present(v.operation_id)
		and type(dest) == "table" and dest.project == s.post.meta.project and present(dest.project)
		and type(dest.chat_id) == "number" and dest.chat_id ~= 0 and type(dest.will_create_topic) == "boolean"
		and (dest.topic_id == nil or type(dest.topic_id) == "number")
		and type(v.silent) == "boolean" and v.silent == s.post.meta.silent
end

function M.invalidate(s)
	s.verified, s.gate, s.ask, s.duplicate = nil, nil, nil, nil
	s.verify_error, s.check_visible = nil, false
end

-- The action value identifies the exact modal the user saw, even across
-- a refresh with events still queued on a replica.
function M.open(s)
	if not M.verified(s) then return end
	local v = s.verified
	s.gate = { stage = "locked", revision = v.revision, delivery_revision = v.delivery_revision,
		operation_id = v.operation_id, destination = v.destination, silent = v.silent,
		force_duplicate = v.already_sent == true }
end

function M.confirm(s, action, id)
	local gate = s.gate
	if not gate or not M.verified(s) or gate.operation_id ~= id or s.verified.operation_id ~= id
		or gate.revision ~= s.post.revision or gate.delivery_revision ~= s.verified.delivery_revision then return nil end
	if action == "arm" and gate.stage == "locked" then
		gate.stage = "armed"
	elseif action == "disarm" then
		gate.stage = "locked"
	elseif action == "publish" and gate.stage == "armed" then
		gate.stage = "sending"
		s.verified = nil
		s.pending = { operation_id = id, revision = gate.revision, delivery_revision = gate.delivery_revision }
		return { expected_revision = gate.revision, expected_delivery_revision = gate.delivery_revision,
			operation_id = id, force_duplicate = gate.force_duplicate }
	end
	return nil
end

function M.matches(pending, receipt)
	return pending and receipt and receipt.operation_id == pending.operation_id
		and receipt.revision == pending.revision and receipt.delivery_revision == pending.delivery_revision
end

function M.settle(s, receipt)
	if not M.matches(s.pending, receipt) or receipt.status ~= "sent" or type(receipt.message_id) ~= "number"
		or type(receipt.chat_id) ~= "number" then return false end
	s.pending, s.duplicate = nil, true
	s.receipt = receipt
	s.notice = nil
	s.gate = { stage = "success" }
	return true
end

function M.result(s, response)
	if response.ok and M.settle(s, response) then return end
	local code = response.code
	local reasons = {
		ALREADY_SENT = "Эта версия уже опубликована",
		ROUTE_STALE = "Адрес изменился. Проверьте получателя заново",
		CLI_UNAVAILABLE = "Не удалось запустить отправку",
		REVISION_MISMATCH = "Пост изменился. Проверьте новую версию",
		VALIDATION_FAILED = "Пост не прошёл проверку",
		TELEGRAM_REJECTED = "Telegram отклонил публикацию",
	}
	if response.status == "rejected" and reasons[code] then
		s.pending = nil
		M.invalidate(s)
		s.notice = reasons[code]
		if code == "ALREADY_SENT" then
			s.duplicate, s.receipt = true, response.existing_receipt
		end
	else
		-- A parallel reservation can own this delivery. Follow that operation,
		-- but still require BOTH original revisions before accepting its receipt.
		local parallel = code == "OPERATION_CONFLICT" and response.status == "sending"
		if (parallel or (code == "DELIVERY_UNKNOWN" and response.status == "unknown"))
			and present(response.operation_id) then
			s.pending.operation_id = response.operation_id
		end
		s.notice = parallel and "Публикация уже идёт" or "Доставка не подтверждена"
	end
	s.gate = { stage = "error" }
end

return M
