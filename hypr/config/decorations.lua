-- Look and feel configuration

hl.config({
    general = {
        gaps_in = 3,
        gaps_out = 8,
        border_size = 2,
        extend_border_grab_area = 10,
        resize_on_border = true,
        col = {
            active_border = BRIGHT_BLK,
            inactive_border = BRIGHT_BLK,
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
        dim_special = 0.3,
        rounding = 10,
        active_opacity = 0.95,
        inactive_opacity = 0.85,
        fullscreen_opacity = 1,
        blur = {
            size = 5,
            passes = 4,
            special = true,
        },
    },
})
