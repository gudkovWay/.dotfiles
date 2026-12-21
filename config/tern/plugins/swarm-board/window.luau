-- Window-half commands & Alt+S toggle binding for the Antigravity Swarm Board.
-- Mirrors AGY TUI's Alt+S overlay: opens over the focused pane (parking it
-- until closed with Alt+S, Esc, or q), or focuses/toggles an existing board.

local BLOCK_KIND = "swarm-board.board"

local function toggle_board(cx)
	local ok, panes = pcall(function() return cx.session:panes() end)
	if ok and type(panes) == "table" then
		for _, p in ipairs(panes) do
			if p.block == BLOCK_KIND then
				if p.focused then
					cx.layout:close(p.pane)
				else
					cx.layout:focus(p.pane)
				end
				return
			end
		end
	end
	cx:new_block(BLOCK_KIND, {}, "over")
end

tern.command({
	id = "open",
	title = "Swarm Board: toggle live AGY /swarm board",
	icon = "layers",
	keys = { "alt+s" },
	run = toggle_board,
})

tern.command({
	id = "open-split",
	title = "Swarm Board: open beside active pane",
	icon = "layers",
	run = function(cx)
		cx:new_block(BLOCK_KIND, {})
	end,
})
