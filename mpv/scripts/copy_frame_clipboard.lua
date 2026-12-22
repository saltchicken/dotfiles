-- copy_frame_clipboard.lua
-- Press Ctrl+Shift+C to copy the current video frame to the Wayland clipboard as a PNG.
-- Requires: wl-clipboard (wl-copy)

local msg = require("mp.msg")

local seq = 0
local function make_tmp_path()
	seq = seq + 1
	local dir = os.getenv("TMPDIR") or "/tmp"
	return string.format("%s/mpv_clip_%d_%d.png", dir, os.time(), seq)
end

local function file_exists(path)
	local f = io.open(path, "rb")
	if f then
		f:close()
		return true
	end
	return false
end

local function copy_frame()
	local file = make_tmp_path()

	mp.command_native({ "screenshot-to-file", file })
	if not file_exists(file) then
		mp.osd_message("Screenshot failed (is a video playing?)")
		msg.error("screenshot-to-file did not write " .. file)
		return
	end

	local res = mp.command_native({
		name = "subprocess",
		args = { "sh", "-c", 'wl-copy --type image/png < "$1" >/dev/null 2>&1', "_", file },
		playback_only = false,
		capture_stdout = false,
		capture_stderr = false,
	})

	os.remove(file)

	if res and res.status == 0 then
		mp.osd_message("Frame copied to clipboard")
	else
		mp.osd_message("Failed: is wl-clipboard installed?")
		msg.error("wl-copy failed")
	end
end

mp.add_key_binding("Ctrl+Shift+C", "copy_frame_clipboard", copy_frame)
