local msg = require("mp.msg")

local function copy_song()
    local path = mp.get_property("path")
    if not path then
        mp.osd_message("No file loaded")
        return
    end

    local home = os.getenv("HOME") or ""
    local dest_dir = home .. "/Music/album/"
    local filename = path:match("([^/]+)$")
    if not filename then
        mp.osd_message("Could not determine filename")
        return
    end
    local dest = dest_dir .. filename

    os.execute('mkdir -p "' .. dest_dir .. '"')
    local ok = os.execute(string.format('cp "%s" "%s"', path, dest))

    if ok then
        mp.osd_message("Copied to " .. dest)
    else
        mp.osd_message("Failed to copy file")
        msg.error("cp failed for: " .. path)
    end
end

mp.add_key_binding("Ctrl+Shift+m", "copy_song", copy_song)
