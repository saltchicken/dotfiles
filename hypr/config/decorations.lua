-- Look and feel configuration

hl.config({
    general = {
        gaps_in = 0,
        gaps_out = 0,
        border_size = 0,
        resize_on_border = false,
        col = {
            active_border = { colors = { "rgba(33ccffee)", "rgba(00ff99ee)" }, angle = 45 },
            inactive_border = "rgba(595959aa)",
        },
    },
    group = {
        col = {
            border_active = CYAN,
            border_inactive = BRIGHT_BLK,
            border_locked_active = BLACK,
            border_locked_inactive = BRIGHT_BLK,
        },
        groupbar = {
            col = {
                active = BRIGHT_GRN,
                inactive = BRIGHT_BLK,
                locked_active = BLACK,
                locked_inactive = BRIGHT_BLK,
            },
        },
    },
    decoration = {
        rounding = 0,
        active_opacity = 1.0,
        inactive_opacity = 1.0,
        shadow = {
            enabled = false,
        },
        blur = {
            enabled = false,
        },
    },
})
