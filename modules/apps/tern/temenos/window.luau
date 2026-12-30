--!strict
-- A shell in the sandbox, in the focused pane's project. temenos itself has Tern bring
-- the tab back after a restart (modules/ai/sandbox/lib/resume.mjs).

tern.command({
	id = "new-tab",
	title = "New sandboxed tab",
	icon = "box",
	run = function(cx)
		local focused = cx.session:focused()
		local pane = focused and cx.session:pane(focused)
		local cwd = if pane then pane.cwd else nil
		local folder = cwd and string.match(cwd, "[^/]+$")
		local _, err = cx.layout:tab({
			cwd = cwd,
			name = if folder then `{folder} (sandbox)` else "Sandbox",
			launch = { command = "temenos shell" },
		}, { focus = true })
		if err then
			cx:toast("error", "The sandboxed tab did not open", err)
		end
	end,
})
