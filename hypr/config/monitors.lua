-- Monitor wiki https://wiki.hypr.land/Configuring/Basics/Monitors/
-- Layout: HDMI-A-1 (left) → DP-1 (center, ultrawide) → VIRTUAL-1 (right)

hl.monitor({
    output   = MONITOR1,
    mode     = "5120x1440@60",
    position = "0x0",
    scale    = 1,
})

hl.monitor({
    output   = MONITOR2,
    mode     = "1920x1080@60",
    position = "5501x0",
    scale    = 1,
})

hl.monitor({
    output   = MONITOR3,
    mode     = "2560x1600@60",
    position = "-5120x0",
    scale    = 1,
})
