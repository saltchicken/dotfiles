function mpv-multi
    set -l target_dir "."
    if test (count $argv) -gt 0
        set target_dir $argv[1]
    end

    set target_dir (realpath "$target_dir")

    set -l instances 5
    set -l playlist "/tmp/mpv_video_playlist.m3u"

    find "$target_dir" -type f -regextype posix-extended \
        -iregex '.*\.(mp4|mkv|avi|mov|webm|flv|wmv|m4v|mpg|mpeg|ts|vob)$' >"$playlist"

    if not test -s "$playlist"
        echo "No video files found in: $target_dir"
        return 1
    end

    for i in (seq $instances)
        mpv --shuffle --loop-playlist=inf --no-terminal \
            --start=30 \
            --cache=yes \
            --demuxer-max-bytes=250MiB \
            --demuxer-readahead-secs=60 \
            --playlist="$playlist" &
        disown
        sleep 1.5
    end
end
