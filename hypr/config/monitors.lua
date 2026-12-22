-- Monitor wiki https://wiki.hypr.land/Configuring/Basics/Monitors/

hl.monitor({
	output = MONITOR1,
	mode = "5120x1440@120",
	position = "0x0",
	scale = 1,
})

hl.monitor({
	output = "VIRTUAL-1",
	mode = "1920x1080@60",
	position = "5501x0",
	scale = 1,
})
