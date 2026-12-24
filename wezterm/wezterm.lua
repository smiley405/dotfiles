-- https://wezfurlong.org/wezterm/config/files.html

local wezterm = require 'wezterm'
local act = wezterm.action
local config = {}
if wezterm.config_builder then
	config = wezterm.config_builder()
end


-- Chrome from tokyonight_night, the scheme nvim runs, so terminal, editor and
-- bar are one palette. comment (2.91:1) and terminal_black (1.91:1) are
-- lightened: fine as syntax, too dark as UI. AA on every surface, 3:1 non-text.
local ui = {
	bar = '#16161E',       -- bg_dark, one step under the terminal
	tab = '#292E42',       -- bg_highlight, an inactive tab
	tab_fg = '#A9B1D6',    -- fg_dark, 6.36:1 on tab
	active = '#1A1B26',    -- the terminal's own bg: the tab joins its content
	active_fg = '#C0CAF5', -- fg, 10.59:1 on active
	status = '#A9B1D6',    -- 8.52:1 on bar
	dim = '#7982AB',       -- comment, lightened to clear 4.79:1 on bar
	line = '#616A90',      -- terminal_black, lightened to 3.23:1 on the terminal
	blue = '#7AA2F7',      -- transient success (copied)
	amber = '#E0AF68',     -- a mode is armed (leader, zoom)
	ink = '#1A1B26',       -- text on blue/amber, 6.79:1 and 8.55:1
}

-- A "copied" chip on selection. wezterm fires no event when the clipboard is
-- written, so the selection bindings raise it themselves. update-status ticks
-- once a second, so the chip lives one to two.
local COPIED_TOAST_SECONDS = 2
local copied_at = nil

-- wezterm.gui exposes no default *mouse* bindings to read this back from, so it
-- is pinned to what `wezterm show-keys` reports. Recheck after a nightly bump.
local COMPLETE_SELECTION = 'ClipboardAndPrimarySelection'

-- The active pane's branch, read straight from .git/HEAD: a shell hook would go
-- stale while lazygit or nvim holds the pane, and git.exe cannot be run per tick.
local BRANCH_WIDTH = 40
local ON_WINDOWS = wezterm.target_triple:find('windows') ~= nil

-- OSC 7 from WSL reports a linux path, which windows reaches over UNC
local function host_path(path)
	if not ON_WINDOWS then return path end
	local drive = path:match('^/?(%a:.*)$')
	if drive then return drive end
	local letter, rest = path:match('^/mnt/(%a)(/.*)$')
	if letter then return letter .. ':' .. rest end
	return '//wsl.localhost/Ubuntu' .. path
end

local function first_line(path)
	local file = io.open(path, 'r')
	if not file then return nil end
	local line = file:read('*l')
	file:close()
	return line and (line:gsub('%s+$', ''))
end

local function find_head(dir)
	while #dir > 0 do
		local base = host_path(dir)
		if first_line(base .. '/.git/HEAD') then return base .. '/.git/HEAD' end
		-- worktrees and submodules have a .git file pointing at the real one
		local gitdir = (first_line(base .. '/.git') or ''):match('^gitdir: (.+)$')
		if gitdir then
			local absolute = gitdir:find('^/') or gitdir:find('^%a:')
			return (absolute and host_path(gitdir) or base .. '/' .. gitdir) .. '/HEAD'
		end
		dir = dir:match('^(.*)/[^/]*$') or ''
	end
	return nil
end

-- Only the walk up is cached, so a checkout shows on the next tick. A miss is
-- retried every few seconds, for a git init or clone.
local HEAD_RETRY_SECONDS = 5
local heads = {}

local function git_branch(pane)
	local cwd = pane and pane:get_current_working_dir()
	local dir = cwd and cwd.file_path
	if not dir then return nil end
	dir = dir:gsub('\\', '/'):gsub('/+$', '')

	local seen = heads[dir]
	if not seen or (not seen.path and os.time() - seen.at >= HEAD_RETRY_SECONDS) then
		seen = { path = find_head(dir), at = os.time() }
		heads[dir] = seen
	end
	if not seen.path then return nil end

	local head = first_line(seen.path)
	if not head then
		heads[dir] = nil
		return nil
	end
	-- detached: the short hash, as git itself shows
	return head:match('^ref: refs/heads/(.+)$') or head:match('^%x+$') and head:sub(1, 7)
end

local function draw_right_status(window, pane)
	local lit = copied_at ~= nil and os.time() - copied_at < COPIED_TOAST_SECONDS
	if not lit then copied_at = nil end
	-- pcall so a reworked status API costs the chip and nothing around it
	pcall(function()
		local cells = {}
		if lit then
			cells[#cells + 1] = { Background = { Color = ui.blue } }
			cells[#cells + 1] = { Foreground = { Color = ui.ink } }
			cells[#cells + 1] = { Text = ' \u{f018f} copied ' }
		end
		-- its own pcall: a failed lookup must not cost the chip
		local ok, branch = pcall(git_branch, pane)
		if ok and branch then
			local short = wezterm.truncate_right(branch, BRANCH_WIDTH - 1)
			if short ~= branch then short = short .. '\u{2026}' end
			cells[#cells + 1] = { Background = { Color = ui.bar } }
			cells[#cells + 1] = { Foreground = { Color = ui.dim } }
			cells[#cells + 1] = { Text = '  \u{e0a0} ' }
			cells[#cells + 1] = { Foreground = { Color = ui.status } }
			cells[#cells + 1] = { Text = short .. '  ' }
		end
		window:set_right_status(#cells > 0 and wezterm.format(cells) or '')
	end)
end

-- Read the selection before the action runs. An empty one earns no chip: a bare
-- click completes a selection too, and that is a click, not a copy.
local function copy_and_say(action)
	return wezterm.action_callback(function(window, pane)
		local ok, selection = pcall(function()
			return window:get_selection_text_for_pane(pane)
		end)
		-- outside the pcall and unconditional: the copy never depends on the chip
		window:perform_action(action, pane)
		if ok and selection and #selection > 0 then
			copied_at = os.time()
			draw_right_status(window, pane)
		end
	end)
end


-- status bar
wezterm.on('update-status', function(window, pane)
	-- "Wed Mar 3 08:14"
	-- ahead of the early returns: the chip must expire even in a tabless pane
	draw_right_status(window, pane)
	if not pane then return end
	local tab = pane:tab()
	-- panes such as the debug overlay aren't attached to a tab
	if not tab then return end
	local cells = {}

	-- a modal keymap with no visible mode is a guessing game
	if window:leader_is_active() then
		cells[#cells + 1] = { Background = { Color = ui.amber } }
		cells[#cells + 1] = { Foreground = { Color = ui.ink } }
		cells[#cells + 1] = { Text = ' LEADER ' }
		cells[#cells + 1] = { Background = { Color = ui.bar } }
	end

	-- Zoom hides every other pane, so the count alone reads as a lie.
	-- panes_with_info has both; there is no is_zoomed() on a pane.
	-- pcall: a tab torn down between pane:tab() and here raises "tab id 0 not
	-- found in mux". Rare, and only ever on the way out, but it is one stray
	-- error per closing window otherwise.
	local ok, infos = pcall(function() return tab:panes_with_info() end)
	if not ok then return end
	local panes, zoomed, active = #infos, false, nil
	for _, info in ipairs(infos) do
		if info.is_zoomed then zoomed = true end
		if info.is_active then active = info.index + 1 end
	end

	if zoomed then
		cells[#cells + 1] = { Foreground = { Color = ui.amber } }
		cells[#cells + 1] = { Text = ' zoom' }
	end

	-- Accent, and never dimmed: it sits left of tab 1 and both show a number,
	-- so without a colour of its own it reads as one more tab.
	-- which of how many: a dark TUI has little background to dim, a number moves
	cells[#cells + 1] = { Foreground = { Color = ui.blue } }
	local count = panes > 1 and (active or '?') .. '/' .. panes or tostring(panes)
	cells[#cells + 1] = { Text = '  \u{eb23} ' .. count .. '  ' }

	window:set_left_status(wezterm.format(cells))
end)


-- An explicitly set title (tab:set_title / `wezterm cli set-tab-title`) wins;
-- otherwise the active pane's.
local function tab_title(tab_info)
	local title = tab_info.tab_title
	if title and #title > 0 then
		return title
	end
	return tab_info.active_pane.title
end

-- An editor tab says what is in it; a terminal tab can too. Glyph names are
-- from `wezterm ls-fonts --text`, so every one of these resolves.
local PROGRAM_ICONS = {
	nvim = '\u{e62b}',
	vim = '\u{e62b}',
	lazygit = '\u{e702}',
	git = '\u{e702}',
	yazi = '\u{f07c}',
	node = '\u{e718}',
	npm = '\u{e718}',
	python = '\u{e73c}',
	python3 = '\u{e73c}',
	docker = '\u{e7b0}',
}
-- No program of note running, so the tab says which shell, and so which side
-- of the WSL line, it is on. The colour goes on the icon and the active edge,
-- and as a tint on an inactive tab; the active one keeps the terminal's bg.
-- Blue and amber already mean something in this bar, so no shell takes them.
-- Hues sit 50+ degrees apart in OKLCH, and every tint is OKLCH ui.tab's own
-- lightness at chroma 0.035, so each reads as strong and text holds 6.2:1.
local CMD = { icon = '\u{ebc4}', color = ui.active_fg, tab = ui.tab } -- neutral
local POWERSHELL = { icon = '\u{ebc7}', color = '#BB9AF7', tab = '#322B3F' } -- magenta
local BASH = { icon = '\u{ebca}', color = '#9ECE6A', tab = '#293320' }       -- green
local WSL = { icon = '\u{ebc9}', color = '#FF9E64', tab = '#3E2A1F' }        -- orange, ubuntu's
local SHELL = { icon = '\u{ebc6}', color = '#73DACA', tab = '#193531' }      -- teal: zsh, fish, the rest
local SHELLS = {
	cmd = CMD,
	powershell = POWERSHELL,
	pwsh = POWERSHELL,
	bash = BASH,
	wslhost = WSL,
	wsl = WSL,
}

local function pane_proc(pane)
	local proc = ((pane.foreground_process_name or ''):lower():match('[^\\/]+$') or '')
		:gsub('%.exe$', '')
	return proc
end

-- The foreground process is the shell only at a prompt; while `bun dev` runs it
-- is bun, so the last shell seen is kept per pane, across config reloads.
-- The domain catches a WSL pane whose process wezterm could not read.
wezterm.GLOBAL.pane_shell = wezterm.GLOBAL.pane_shell or {}
local function tab_shell(pane)
	local id = tostring(pane.pane_id)
	local proc = pane_proc(pane)
	if SHELLS[proc] then
		if wezterm.GLOBAL.pane_shell[id] ~= proc then wezterm.GLOBAL.pane_shell[id] = proc end
		return SHELLS[proc]
	end
	local seen = SHELLS[wezterm.GLOBAL.pane_shell[id] or '']
	if seen then return seen end
	if (pane.domain_name or ''):find('^WSL:') then return WSL end
	return SHELL
end

-- Returns the program and, when the title carried it, the name to show.
local function tab_program(tab)
	local pane = tab.active_pane
	local proc = pane_proc(pane)
	if PROGRAM_ICONS[proc] then return proc, nil end

	-- Every WSL pane reports wslhost.exe, so the process says nothing there and
	-- the program names itself in the title instead -- see nvim's titlestring
	-- in nvim/lua/config/_default.lua.
	local name, rest = (pane.title or ''):match('^(%a+): (.+)$')
	if name and PROGRAM_ICONS[name:lower()] then return name:lower(), rest end
	return nil, nil
end

wezterm.on(
'format-tab-title',
function(tab, tabs, panes, config, hover, max_width)
	local background = ui.tab
	local foreground = ui.tab_fg
	-- The accent bar is a shape, not a shade: the tab surfaces differ by only
	-- 1.27:1, too little to be the only thing telling them apart.
	local edge = ' '

	if tab.is_active then
		background = ui.active
		foreground = ui.active_fg
		edge = '\u{258e}'
	elseif hover then
		foreground = ui.active_fg
	end

	-- a program keeps its own icon but the shell's colour, so nvim in WSL and
	-- nvim on windows still read apart
	local program, named = tab_program(tab)
	local shell = tab_shell(tab.active_pane)
	local icon = program and PROGRAM_ICONS[program] or shell.icon
	if not tab.is_active then background = shell.tab end

	-- numbered because SHIFT+CTRL+<n> jumps to a tab
	local title = wezterm.truncate_right(named or tab_title(tab), max_width - 6)

	return {
		{ Background = { Color = background } },
		{ Foreground = { Color = tab.is_active and shell.color or background } },
		{ Text = edge },
		{ Foreground = { Color = shell.color } },
		{ Text = icon .. ' ' },
		{ Foreground = { Color = foreground } },
		{ Text = (tab.tab_index + 1) .. ' ' .. title .. ' ' },
	}
end
)

config.check_for_updates = false
config.enable_scroll_bar = true

-- Top, because every overlay -- tab navigator, PaneSelect, palette -- opens
-- from the top of the pane, and a bottom bar puts the tab list opposite the tabs.
config.tab_bar_at_bottom = false

-- retro draws in terminal cells and obeys the palette; fancy uses its own font
config.use_fancy_tab_bar = false

-- never hidden: leader, zoom and copied all report in this bar
config.hide_tab_bar_if_only_one_tab = false

-- tabs open and close from the keyboard, and one button is a misclick that
-- closes work
config.show_new_tab_button_in_tab_bar = false
config.show_close_tab_button_in_tabs = false
config.tab_max_width = 28

-- No active-pane border in wezterm, and one split colour for every divider,
-- so dimming is the only thing that says where you are.
config.inactive_pane_hsb = { saturation = 0.7, brightness = 0.45 }

config.window_padding = { left = 10, right = 10, top = 6, bottom = 4 }

-- a little air between rows; long log output is what this is for
config.line_height = 1.1

-- a cursor tint says the same as a beep, without the jolt
config.audible_bell = 'Disabled'
config.visual_bell = {
	fade_in_duration_ms = 60,
	fade_out_duration_ms = 180,
	target = 'CursorColor',
}

-- overlays take the palette too, not wezterm's stock blue
config.command_palette_bg_color = ui.tab
config.command_palette_fg_color = ui.active_fg
config.command_palette_rows = 12
config.char_select_bg_color = ui.tab
config.char_select_fg_color = ui.active_fg
config.pane_select_bg_color = ui.bar
config.pane_select_fg_color = ui.amber

-- On Windows, start straight in WSL Ubuntu instead of cmd.exe. Everywhere else
-- (linux/macos) this is a no-op and the native login shell is used.
if wezterm.target_triple:find('windows') then
	config.wsl_domains = {
		{
			name = 'WSL:Ubuntu',
			distribution = 'Ubuntu',
			-- start in the linux $HOME rather than /mnt/c/Users/...
			default_cwd = '~',
		},
	}
	config.default_domain = 'WSL:Ubuntu'
end




-- Pinky + thumb, and pressed more than anything else here, so it cannot be a
-- two-modifier claw. nvim gives up <C-Space> for it -- see config/cmp.lua.
-- A split or tab inherits the pane's domain, never what is actually running in
-- it: `cmd.exe` typed at a WSL prompt still splits into bash, and `wsl` typed at
-- a cmd prompt still splits into cmd. wezterm cannot see inside the VM -- every
-- WSL pane reports wslhost.exe -- but that is the whole trick, since a windows
-- program running there reports its own name instead.
local function parent_domain(pane)
	local proc = (pane:get_foreground_process_name() or ''):lower()
	local base = proc:match('[^\\/]+$') or ''
	if base == 'wslhost.exe' or base == 'wsl.exe' then
		return { DomainName = 'WSL:Ubuntu' }
	end
	return { DomainName = 'local' }
end

local function split_like_parent(direction)
	return wezterm.action_callback(function(window, pane)
		window:perform_action(act.SplitPane {
			direction = direction,
			command = { domain = parent_domain(pane) },
		}, pane)
	end)
end

local function tab_like_parent()
	return wezterm.action_callback(function(window, pane)
		window:perform_action(act.SpawnTab(parent_domain(pane)), pane)
	end)
end

-- CloseCurrentPane always closes the active pane, whatever perform_action is
-- aimed at, so each one is activated before it is closed.
local function close_other_panes()
	return wezterm.action_callback(function(window, pane)
		local keep = pane:pane_id()
		for _, p in ipairs(window:active_tab():panes()) do
			if p:pane_id() ~= keep then
				p:activate()
				window:perform_action(act.CloseCurrentPane { confirm = false }, p)
			end
		end
		pane:activate()
	end)
end

-- shell titles all repeat the same user@host, and a path's tail is what names it
local PANE_TITLE_WIDTH = 34
local function pane_title(pane)
	local title = (pane:get_title() or ''):gsub('^[^%s@]+@[^%s:]+:%s*', '')
	local short = wezterm.truncate_left(title, PANE_TITLE_WIDTH - 1)
	if short ~= title then short = '\u{2026}' .. short end
	return wezterm.pad_right(short, PANE_TITLE_WIDTH)
end

-- PaneSelect takes no callback, so it cannot zoom what it picked. The list
-- carries where each pane sits, which is what the overlay was for.
local function select_and_zoom()
	return wezterm.action_callback(function(window, pane)
		local tab = pane:tab()
		if not tab then return end
		local infos = tab:panes_with_info()

		local lo_x, hi_x, lo_y, hi_y = math.huge, -math.huge, math.huge, -math.huge
		for _, o in ipairs(infos) do
			lo_x, hi_x = math.min(lo_x, o.left), math.max(hi_x, o.left)
			lo_y, hi_y = math.min(lo_y, o.top), math.max(hi_y, o.top)
		end

		local choices = {}
		for _, o in ipairs(infos) do
			local where = {}
			if hi_y > lo_y then
				where[#where + 1] = o.top == lo_y and 'top' or (o.top == hi_y and 'bottom' or 'middle')
			end
			if hi_x > lo_x then
				where[#where + 1] = o.left == lo_x and 'left' or (o.left == hi_x and 'right' or 'middle')
			end
			-- title, not process: every WSL pane reports wslhost.exe, as tab_program notes
			-- blue marks the pane you are on, as the status bar does the pane count
			choices[#choices + 1] = {
				id = tostring(o.pane:pane_id()),
				label = wezterm.format {
					{ Foreground = { Color = ui.blue } },
					{ Text = o.is_active and '\u{25cf} ' or '  ' },
					{ Foreground = { Color = ui.active_fg } },
					{ Text = pane_title(o.pane) },
					{ Foreground = { Color = ui.dim } },
					{ Text = '  ' .. table.concat(where, ' ') },
				},
			}
		end

		-- digits, so one keypress picks
		window:perform_action(act.InputSelector {
			title = 'select a pane',
			alphabet = '123456789',
			choices = choices,
			action = wezterm.action_callback(function(_, _, id)
				if not id then return end
				for _, o in ipairs(tab:panes_with_info()) do
					if tostring(o.pane:pane_id()) == id then
						o.pane:activate()
						tab:set_zoomed(true)
						return
					end
				end
			end),
		}, pane)
	end)
end

-- The three ways a left button finishes a selection: drag, double click, triple
-- click. Stock bindings with copy_and_say wrapped round them; the rest of the
-- mouse keeps wezterm's defaults, which merge in around these.
--
-- Built behind pcall, not as a literal: naming an action a future wezterm has
-- dropped raises as this file loads, taking the leader table with it. Skipping
-- one restores wezterm's default, so the copy survives and only the chip goes.
local selection_bindings = {}

local function add_selection_binding(streak, build)
	local ok, action = pcall(build)
	if not ok then
		wezterm.log_warn('copied chip: no selection action for streak '
			.. streak .. ', leaving that click on its default')
		return
	end
	table.insert(selection_bindings, {
		event = { Up = { streak = streak, button = 'Left' } },
		mods = 'NONE',
		action = copy_and_say(action),
	})
end

add_selection_binding(1, function()
	return act.CompleteSelectionOrOpenLinkAtMouseCursor(COMPLETE_SELECTION)
end)
add_selection_binding(2, function() return act.CompleteSelection(COMPLETE_SELECTION) end)
add_selection_binding(3, function() return act.CompleteSelection(COMPLETE_SELECTION) end)

config.mouse_bindings = selection_bindings

config.leader = { key = 'Space', mods = 'CTRL', timeout_milliseconds = 1000 }


-- https://wezfurlong.org/wezterm/config/lua/keyassignment/PaneSelect.html


-- The ANSI palette was stock while nvim ran tokyonight, so shell output and the
-- editor disagreed on every colour. This is the same scheme wezterm ships.
config.color_scheme = 'tokyonight_night'

config.colors = {
	compose_cursor = ui.amber,

	-- a seam, not a stripe -- still over the 3:1 WCAG wants for non-text.
	-- Focus is carried by the dimming above, not by this line.
	split = ui.line,

	scrollbar_thumb = ui.tab,
	cursor_bg = ui.active_fg,
	cursor_border = ui.active_fg,
	cursor_fg = ui.active,

	tab_bar = {
		background = ui.bar,
		-- format-tab-title paints the tabs; these are the states it does not
		active_tab = { bg_color = ui.active, fg_color = ui.active_fg },
		inactive_tab = { bg_color = ui.tab, fg_color = ui.tab_fg },
		inactive_tab_hover = { bg_color = ui.tab, fg_color = ui.active_fg },
		new_tab = { bg_color = ui.bar, fg_color = ui.dim },
		new_tab_hover = { bg_color = ui.tab, fg_color = ui.active_fg },
		inactive_tab_edge = ui.bar,
	},
}


-- Leader is CTRL+Space. The pane keys mirror vim's <C-w> window prefix, so
-- LEADER h is what <C-w>h is in vim; the odd ones out are marked.
local keys = {
	-- LEADER h/j/k/l -- move between panes
	{ key = 'h', mods = 'LEADER', action = act.ActivatePaneDirection 'Left' },
	{ key = 'j', mods = 'LEADER', action = act.ActivatePaneDirection 'Down' },
	{ key = 'k', mods = 'LEADER', action = act.ActivatePaneDirection 'Up' },
	{ key = 'l', mods = 'LEADER', action = act.ActivatePaneDirection 'Right' },

	-- LEADER H/J/K/L -- split toward any edge. No vim equivalent; shifted so
	-- the letter still names the direction.
	{ key = 'H', mods = 'LEADER', action = act.SplitPane { direction = 'Left' } },
	{ key = 'J', mods = 'LEADER', action = act.SplitPane { direction = 'Down' } },
	{ key = 'K', mods = 'LEADER', action = act.SplitPane { direction = 'Up' } },
	{ key = 'L', mods = 'LEADER', action = act.SplitPane { direction = 'Right' } },

	-- LEADER o -- zoom. "only" in vim, though <C-w>o is final and this toggles.
	{ key = 'o', mods = 'LEADER', action = act.TogglePaneZoomState },

	-- LEADER s -- pick a pane, zoomed. Not vim's <C-w>w; s is select.
	{ key = 's', mods = 'LEADER', action = select_and_zoom() },

	-- LEADER e -- exchange with the pane picked. Not vim's <C-w>x.
	{
		key = 'e',
		mods = 'LEADER',
		action = act.PaneSelect {
			mode = 'SwapWithActive',
			alphabet = '1234567890',
		},
	},

	-- LEADER p -- command palette, the searchable form of all of these
	{ key = 'p', mods = 'LEADER', action = act.ActivateCommandPalette },

	-- LEADER q -- close this pane
	{ key = 'q', mods = 'LEADER', action = act.CloseCurrentPane { confirm = true } },

	-- LEADER Q -- close every other pane in the tab
	{ key = 'Q', mods = 'LEADER', action = close_other_panes() },

	-- LEADER c -- close this tab
	{ key = 'c', mods = 'LEADER', action = act.CloseCurrentTab { confirm = true } },

	-- LEADER x -- quit wezterm, every window of it
	{
		key = 'x',
		mods = 'LEADER',
		action = act.InputSelector {
			title = 'Quit wezterm?',
			choices = {
				{ label = 'no, stay' },
				{ label = 'yes, quit everything' },
			},
			action = wezterm.action_callback(function(window, pane, _id, label)
				if label == 'yes, quit everything' then
					window:perform_action(act.QuitApplication, pane)
				end
			end),
		},
	},

	-- LEADER t/T/i/r -- tabs. No vim equivalent.
	{ key = 't', mods = 'LEADER', action = act.SpawnTab 'CurrentPaneDomain' },

	-- LEADER T -- a tab in the native domain. CurrentPaneDomain inherits and never
	-- switches, so on windows every tab descends from the WSL default; this is the
	-- keyboard way out, and how a windows nvim's <leader>- reaches yazi-wez.ps1.
	{ key = 'T', mods = 'LEADER', action = act.SpawnTab { DomainName = 'local' } },
	{ key = 'i', mods = 'LEADER', action = act.ShowTabNavigator },
	{
		key = 'r',
		mods = 'LEADER',
		action = act.PromptInputLine {
			description = 'Enter new name for tab',
			action = wezterm.action_callback(function(window, pane, line)
				-- line is nil on escape, '' if they just hit enter
				if line then
					window:active_tab():set_title(line)
				end
			end),
		},
	},
}

-- Splits and tabs follow the program in the pane rather than the pane's domain.
-- Windows only: elsewhere there is just the one domain, so it would be a no-op.
if wezterm.target_triple:find('windows') then
	local dirs = { H = 'Left', J = 'Down', K = 'Up', L = 'Right' }
	for _, k in ipairs(keys) do
		if k.mods == 'LEADER' then
			if dirs[k.key] then
				k.action = split_like_parent(dirs[k.key])
			elseif k.key == 't' then
				k.action = tab_like_parent()
			end
		end
	end
end

-- LEADER Space -- the leader map, as a list. A key entry cannot carry a description
-- of its own, so the text lives here and is matched back up by the letter.
local leader_help = {
	h = 'pane left',
	j = 'pane down',
	k = 'pane up',
	l = 'pane right',
	H = 'split left',
	J = 'split down',
	K = 'split up',
	L = 'split right',
	o = 'zoom this pane',
	s = 'select a pane, zoomed',
	e = 'exchange with a pane',
	p = 'command palette',
	q = 'close this pane',
	Q = 'close the other panes',
	c = 'close this tab',
	x = 'quit wezterm',
	t = 'new tab',
	T = 'new tab, native domain',
	i = 'tab navigator',
	r = 'rename tab',
}

local choices = {}
for i, k in ipairs(keys) do
	if k.mods == 'LEADER' then
		-- id indexes into keys, read at selection time so windows gets its
		-- domain-following split; a key with no help lists as ???, not nothing
		choices[#choices + 1] = {
			id = tostring(i),
			label = string.format('%-2s %s', k.key, leader_help[k.key] or '???'),
		}
	end
end

keys[#keys + 1] = {
	key = 'Space',
	mods = 'LEADER',
	action = act.InputSelector {
		title = 'LEADER',
		-- default mode adds shortcut letters of its own, a second alphabet
		fuzzy = true,
		fuzzy_description = 'leader ',
		choices = choices,
		action = wezterm.action_callback(function(window, pane, id)
			if id then window:perform_action(keys[tonumber(id)].action, pane) end
		end),
	},
}

config.keys = keys

return config

