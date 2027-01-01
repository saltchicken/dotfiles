function mpv-alpha --wraps='mpv --background=none --background-color=0/0/0/0 --loop-file=inf --wayland-app-id=mpv-alpha /path/to/video.mkv' --wraps='mpv --background=none --background-color=0/0/0/0 --loop-file=inf --wayland-app-id=mpv-alpha' --description 'alias mpv-alpha mpv --background=none --background-color=0/0/0/0 --loop-file=inf --wayland-app-id=mpv-alpha'
    mpv --background=none --background-color=0/0/0/0 --loop-file=inf --wayland-app-id=mpv-alpha $argv
end
