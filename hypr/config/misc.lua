hl.config({
	general = {
		layout = "master",
	},
	master = {
		new_status = "slave",
		orientation = "center",
		slave_count_for_center_master = 0,
		mfact = 0.5,
		new_on_active = "after",
		drop_at_cursor = true,
	},
	ecosystem = {
		no_update_news = true,
		no_donation_nag = true,
	},
	misc = {
		col = {
			splash = BRIGHT_GRN,
		},
		middle_click_paste = false,
		enable_swallow = false,
		swallow_regex = "(kitty|ghostty|[Kk]onsole|Alacritty|gnome-terminal|xfce[0-9]?-terminal)",
		vrr = 3,
	},
	render = {
		direct_scanout = 2,
		-- Use the option below if you find games constantly black screening for a couple seconds whenever direct scanout enables/disables
		-- non_shader_cm = 0,
	},
	xwayland = {
		force_zero_scaling = true,
	},
})
