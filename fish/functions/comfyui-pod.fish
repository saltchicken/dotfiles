# comfyui-pod — spin up a RunPod pod running ComfyUI, sync selected models, and SSH-tunnel directly (no password).
#
# Usage:
#   comfyui-pod -p|--port PORT [-g|--gpu GPU] [-v|--volume ID] [-d|--disk GB]
#               [-P|--preset NAME ...] [-m|--model [SUBDIR:]PATH ...]
#               [-i|--input PATH ...] [-w|--workflow PATH ...] [-o|--output DIR] [-t|--template ID]
#   comfyui-pod push POD_ID [-P|--preset NAME ...] [-m|--model [SUBDIR:]PATH ...]
#               [-i|--input PATH ...] [-w|--workflow PATH ...]
#   comfyui-pod presets
#   comfyui-pod create-template [--image TAG]
#   comfyui-pod update-template [--image TAG] [-t|--template ID]
#
# GPU presets for -g/--gpu (or pass any exact RunPod GPU ID string):
#   5090              NVIDIA GeForce RTX 5090 (default)
#   4090              NVIDIA GeForce RTX 4090
#   6000-mig          NVIDIA RTX PRO 6000 Blackwell Server Edition MIG 2g.48gb
#   6000-blackwell    NVIDIA RTX PRO 6000 Blackwell Server Edition
#   6000-workstation  NVIDIA RTX PRO 6000 Blackwell Workstation Edition
#   6000-maxq         NVIDIA RTX PRO 6000 Blackwell Max-Q Workstation Edition
#
# Local paths & optional tokens:
#   ~/.local/share/ComfyUI-Shared/models/   Local mirrored models root
#   ~/.runpod/model-sets/*.txt              Named model presets (files or specific subfolders)
#   ~/.runpod/hf_token                      HuggingFace token (sets HF_TOKEN)
#   ~/.runpod/civitai_token                 Civitai API key (sets CIVITAI_API_KEY)

function comfyui-pod
    set -l TEMPLATE_ID 3m0ebz5ff7
    set -l IMAGE "runpod/comfyui:4.2.1-comfyuiv0.48.0-cuda12.8"
    set -l CONTAINER_DISK_GB 50
    set -l VOLUME_DISK_GB 100
    set -l COMFYUI_DIR /workspace/runpod-slim/ComfyUI
    set -l LOCAL_MODELS_DIR (path normalize "$HOME/.local/share/ComfyUI-Shared/models")
    set -l MODEL_SETS_DIR "$HOME/.runpod/model-sets"
    set -l SSH_KEY "$HOME/.runpod/ssh/runpodctl-ssh-key"
    set -l HF_TOKEN_FILE "$HOME/.runpod/hf_token"
    set -l CIVITAI_TOKEN_FILE "$HOME/.runpod/civitai_token"

    argparse 'p/port=' 'g/gpu=' 'v/volume=' 'd/disk=' 'P/preset=+' 'm/model=+' 'i/input=+' 'w/workflow=+' 'o/output=' 't/template=' 'image=' h/help -- $argv
    or return 1

    if set -q _flag_help
        echo "Usage:"
        echo "  comfyui-pod -p|--port PORT [options]"
        echo "  comfyui-pod push POD_ID [-P|--preset NAME ...] [-m|--model PATH ...] [-i PATH ...] [-w PATH ...]"
        echo "  comfyui-pod presets"
        echo "  comfyui-pod create-template [--image TAG]"
        echo "  comfyui-pod update-template [--image TAG] [-t|--template ID]"
        echo ""
        echo "Options:"
        echo "  -p, --port PORT             Local port to forward directly to ComfyUI (no password required)"
        echo "  -g, --gpu GPU               GPU preset or exact RunPod GPU ID (default: 5090)"
        echo "  -v, --volume VOLUME_ID      Attach a persistent RunPod network volume at /workspace"
        echo "  -d, --disk GB               Ephemeral /workspace disk size in GB (default: $VOLUME_DISK_GB; ignored with -v)"
        echo "  -P, --preset NAME|FILE      Queue files/folders listed in $MODEL_SETS_DIR/NAME.txt (repeatable)"
        echo "  -m, --model [SUBDIR:]PATH   Queue a model file or subfolder; auto-mirrors under $LOCAL_MODELS_DIR (repeatable)"
        echo "  -i, --input PATH            Send local input file/dir to $COMFYUI_DIR/input/ (repeatable)"
        echo "  -w, --workflow PATH         Upload local workflow .json file/dir via scp (repeatable)"
        echo "  -o, --output DIR            Download $COMFYUI_DIR/output/ to DIR before shutting down"
        echo "  -t, --template ID           Override TEMPLATE_ID"
        echo "      --image TAG             Override Docker image for create-template / update-template"
        echo ""
        echo "GPU presets: 5090 (default), 4090, 6000-mig, 6000-blackwell, 6000-workstation, 6000-maxq"
        return 0
    end

    if set -q _flag_template
        set TEMPLATE_ID "$_flag_template"
    end

    if set -q _flag_image
        set IMAGE "$_flag_image"
    end

    if set -q _flag_disk
        if not string match -qr '^[0-9]+$' -- "$_flag_disk"; or test "$_flag_disk" -lt 20
            echo "Error: invalid disk size '$_flag_disk' (must be an integer >= 20 GB)."
            return 1
        end
        set VOLUME_DISK_GB "$_flag_disk"
    end

    # --- shared helpers (cleaned up before exit) -------------------------------
    set -e _COMFYUI_SEND_PID
    set -e _COMFYUI_SEND_LOG

    function _comfyui_sh_quote
        printf "'%s'" (string replace -a "'" "'\\''" -- "$argv[1]")
    end

    function _comfyui_file_bytes
        stat -L -c%s "$argv[1]" 2>/dev/null; or stat -L -f%z "$argv[1]" 2>/dev/null
    end

    function _comfyui_fmt_gb
        math --scale=2 "$argv[1] / 1073741824"
    end

    function _comfyui_cleanup_helpers
        if set -q _COMFYUI_SEND_PID
            kill $_COMFYUI_SEND_PID 2>/dev/null
            set -e _COMFYUI_SEND_PID
        end
        if set -q _COMFYUI_SEND_LOG
            rm -f "$_COMFYUI_SEND_LOG"
            set -e _COMFYUI_SEND_LOG
        end
        functions -e _comfyui_sh_quote
        functions -e _comfyui_file_bytes
        functions -e _comfyui_fmt_gb
        functions -e _comfyui_queue_file
        functions -e _comfyui_queue_dir
        functions -e _comfyui_collect_assets
        functions -e _comfyui_send_to_pod
        functions -e _comfyui_push_assets
        functions -e _comfyui_pod_cleanup
        functions -e _comfyui_transfer_abort
        functions -e _comfyui_cleanup_helpers
    end

    # --- subcommand: presets ---------------------------------------------------
    if test (count $argv) -gt 0; and test "$argv[1]" = presets
        if not test -d "$MODEL_SETS_DIR"
            echo "No presets directory found at $MODEL_SETS_DIR."
            echo "Create one with: mkdir -p $MODEL_SETS_DIR"
            _comfyui_cleanup_helpers
            return 0
        end

        set -l files $MODEL_SETS_DIR/*.txt
        if test (count $files) -eq 0
            echo "No preset files found in $MODEL_SETS_DIR/."
            _comfyui_cleanup_helpers
            return 0
        end

        echo "Model presets in $MODEL_SETS_DIR/ (root: $LOCAL_MODELS_DIR):"
        for f in $files
            set -l name (string replace -r '\.txt$' '' -- (basename "$f"))
            set -l n_files 0
            set -l n_missing 0
            set -l bytes 0
            set -l seen
            for raw_line in (cat "$f")
                set -l line (string replace -r '#.*$' '' -- "$raw_line" | string trim)
                test -z "$line"; and continue
                set -l rel (string trim --chars=/ -- "$line")
                set -l full (path normalize "$LOCAL_MODELS_DIR/$rel")
                if test -f "$full"
                    if not contains -- "$full" $seen
                        set -a seen "$full"
                        set n_files (math "$n_files + 1")
                        set -l sz (_comfyui_file_bytes "$full")
                        set bytes (math "$bytes + $sz")
                    end
                else if test -d "$full"
                    set -l dir_prefix "$full/"
                    set -l dir_prefix_next (math (string length -- "$dir_prefix") + 1)
                    for df in (find -L "$full" -type f | sort)
                        set -l rel_in_dir (string sub -s $dir_prefix_next -- "$df")
                        if string match -qr '(^|/)\.' -- "$rel_in_dir"
                            continue
                        end
                        if not contains -- "$df" $seen
                            set -a seen "$df"
                            set n_files (math "$n_files + 1")
                            set -l sz (_comfyui_file_bytes "$df")
                            set bytes (math "$bytes + $sz")
                        end
                    end
                else
                    set n_missing (math "$n_missing + 1")
                end
            end
            set -l gb (_comfyui_fmt_gb $bytes)
            if test $n_missing -gt 0
                printf "  %-20s %d files, %s GB (%d MISSING)\n" "$name" $n_files "$gb" $n_missing
            else
                printf "  %-20s %d files, %s GB\n" "$name" $n_files "$gb"
            end
        end

        _comfyui_cleanup_helpers
        return 0
    end

    # --- subcommands: create-template / update-template ------------------------
    if test (count $argv) -gt 0; and test "$argv[1]" = create-template
        set -l PUBKEY_FILE "$SSH_KEY.pub"
        if not test -f "$PUBKEY_FILE"
            echo "Public key not found at $PUBKEY_FILE"
            _comfyui_cleanup_helpers
            return 1
        end
        set -l PUBKEY (string trim (cat "$PUBKEY_FILE"))
        set -l TPL_ENV (jq -cn --arg pubkey "$PUBKEY" '{PUBLIC_KEY: $pubkey}')

        set -l TPL_JSON (runpodctl template create \
            --name "comfyui-ssh" \
            --image "$IMAGE" \
            --container-disk-in-gb $CONTAINER_DISK_GB \
            --volume-in-gb $VOLUME_DISK_GB \
            --volume-mount-path "/workspace" \
            --ports "22/tcp" \
            --env "$TPL_ENV" | string collect)

        if test $pipestatus[1] -ne 0
            echo "Failed to create template."
            _comfyui_cleanup_helpers
            return 1
        end

        set -l NEW_ID (echo "$TPL_JSON" | jq -r '.id // empty')
        echo "Template created ($IMAGE)."
        if test -n "$NEW_ID"
            echo "New template ID: $NEW_ID"
            if test "$NEW_ID" != "$TEMPLATE_ID"
                echo "Update TEMPLATE_ID in comfyui-pod.fish to: $NEW_ID"
            end
        end
        _comfyui_cleanup_helpers
        return 0
    end

    if test (count $argv) -gt 0; and test "$argv[1]" = update-template
        if test -z "$TEMPLATE_ID"
            echo "Error: TEMPLATE_ID is not set (or pass -t/--template ID)."
            _comfyui_cleanup_helpers
            return 1
        end

        runpodctl template update "$TEMPLATE_ID" --image "$IMAGE"
        if test $status -ne 0
            echo "Failed to update template $TEMPLATE_ID."
            _comfyui_cleanup_helpers
            return 1
        end

        echo "Updated template $TEMPLATE_ID to $IMAGE."
        _comfyui_cleanup_helpers
        return 0
    end

    # --- determine mode: normal pod launch vs. push to running pod -------------
    set -l PUSH_MODE 0
    set -l PUSH_POD_ID ""
    if test (count $argv) -gt 0
        if test "$argv[1]" = push
            if test (count $argv) -lt 2
                echo "Error: specify a running POD_ID (e.g. 'comfyui-pod push <POD_ID> -P minimax_h3')."
                _comfyui_cleanup_helpers
                return 1
            end
            set PUSH_MODE 1
            set PUSH_POD_ID "$argv[2]"
        else
            echo "Unknown subcommand: $argv[1]"
            echo "Run 'comfyui-pod --help' for usage."
            _comfyui_cleanup_helpers
            return 1
        end
    end

    # --- build & validate file-level transfer queue ----------------------------
    set -l QUEUE_LOCAL
    set -l QUEUE_REMOTE_DIR
    set -l SEEN_DESTS
    set -l TOTAL_BYTES 0

    function _comfyui_queue_file --no-scope-shadowing
        set -l raw_src "$argv[1]"
        if string match -q '~/*' -- "$raw_src"
            set raw_src "$HOME/"(string sub -s 3 -- "$raw_src")
        end
        set -l src_path (path normalize "$raw_src")
        set -l subdir (string trim --chars=/ -- "$argv[2]")

        if not test -f "$src_path"
            echo "Error: model file not found: $src_path"
            return 1
        end
        if string match -qr '(^|/)\.\.(/|$)' -- "$subdir"
            echo "Error: invalid model subdirectory '$subdir'"
            return 1
        end

        set -l remote_dir "$COMFYUI_DIR/models"
        if test -n "$subdir"
            set remote_dir "$COMFYUI_DIR/models/$subdir"
        end

        set -l dest_key "$remote_dir/"(basename "$src_path")
        if contains -- "$dest_key" $SEEN_DESTS
            return 0
        end

        set -l bytes (_comfyui_file_bytes "$src_path")
        set -a SEEN_DESTS "$dest_key"
        set -a QUEUE_LOCAL "$src_path"
        set -a QUEUE_REMOTE_DIR "$remote_dir"
        set TOTAL_BYTES (math "$TOTAL_BYTES + $bytes")
        return 0
    end

    function _comfyui_queue_dir --no-scope-shadowing
        set -l raw_src "$argv[1]"
        if string match -q '~/*' -- "$raw_src"
            set raw_src "$HOME/"(string sub -s 3 -- "$raw_src")
        end
        set -l dir_path (path normalize "$raw_src")
        set -l base_subdir (string trim --chars=/ -- "$argv[2]")

        if not test -d "$dir_path"
            echo "Error: model directory not found: $dir_path"
            return 1
        end
        if test "$dir_path" = "$LOCAL_MODELS_DIR"
            echo "Error: refusing to queue the entire models root ($LOCAL_MODELS_DIR). List specific files or subfolders."
            return 1
        end
        if test -z "$base_subdir"
            echo "Error: directory '$dir_path' has no target subdir. Pass 'SUBDIR:$dir_path' (e.g. 'loras/my_set:$dir_path')."
            return 1
        end
        if string match -qr '(^|/)\.\.(/|$)' -- "$base_subdir"
            echo "Error: invalid model subdirectory '$base_subdir'"
            return 1
        end

        set -l dir_prefix "$dir_path/"
        set -l dir_prefix_next (math (string length -- "$dir_prefix") + 1)
        set -l matched 0

        for f in (find -L "$dir_path" -type f | sort)
            set -l rel_in_dir (string sub -s $dir_prefix_next -- "$f")
            # Skip hidden files or files inside hidden subfolders (without tripping on ~/.local)
            if string match -qr '(^|/)\.' -- "$rel_in_dir"
                continue
            end

            set matched (math "$matched + 1")
            set -l rel_sub (path dirname -- "$rel_in_dir")
            set -l target_sub "$base_subdir"
            if test "$rel_sub" != "."
                set target_sub "$base_subdir/$rel_sub"
            end

            _comfyui_queue_file "$f" "$target_sub"
            or return 1
        end

        if test $matched -eq 0
            echo "Warning: directory '$dir_path' contains no files to sync."
        end
        return 0
    end

    function _comfyui_collect_assets --no-scope-shadowing
        if set -q _flag_preset
            for preset in $_flag_preset
                set -l preset_file "$preset"
                if not test -f "$preset_file"
                    set preset_file "$MODEL_SETS_DIR/$preset.txt"
                end
                if not test -f "$preset_file"
                    echo "Error: preset not found: '$preset' (checked $MODEL_SETS_DIR/$preset.txt)"
                    return 1
                end

                set -l count_in_preset 0
                for raw_line in (cat "$preset_file")
                    set -l line (string replace -r '#.*$' '' -- "$raw_line" | string trim)
                    test -z "$line"; and continue
                    set count_in_preset (math "$count_in_preset + 1")

                    set -l rel_path (string trim --chars=/ -- "$line")
                    set -l full_path "$LOCAL_MODELS_DIR/$rel_path"
                    if test -d "$full_path"
                        _comfyui_queue_dir "$full_path" "$rel_path"
                        or return 1
                    else
                        set -l subdir (path dirname -- "$rel_path")
                        test "$subdir" = "."; and set subdir ""
                        _comfyui_queue_file "$full_path" "$subdir"
                        or return 1
                    end
                end

                if test $count_in_preset -eq 0
                    echo "Error: preset '$preset_file' contains no model paths."
                    return 1
                end
            end
        end

        if set -q _flag_model
            set -l prefix "$LOCAL_MODELS_DIR/"
            set -l prefix_next (math (string length -- "$prefix") + 1)

            for spec in $_flag_model
                if string match -qr '^[^:]+:.+' -- "$spec"; and not test -e "$spec"
                    set -l parts (string split -m 1 ':' -- "$spec")
                    set -l raw_target "$parts[2]"
                    if string match -q '~/*' -- "$raw_target"
                        set raw_target "$HOME/"(string sub -s 3 -- "$raw_target")
                    end
                    if test -d "$raw_target"
                        _comfyui_queue_dir "$raw_target" "$parts[1]"
                        or return 1
                    else
                        _comfyui_queue_file "$raw_target" "$parts[1]"
                        or return 1
                    end
                else if test -e "$LOCAL_MODELS_DIR/$spec"
                    set -l rel_path (string trim --chars=/ -- "$spec")
                    set -l full_path "$LOCAL_MODELS_DIR/$rel_path"
                    if test -d "$full_path"
                        _comfyui_queue_dir "$full_path" "$rel_path"
                        or return 1
                    else
                        set -l subdir (path dirname -- "$rel_path")
                        test "$subdir" = "."; and set subdir ""
                        _comfyui_queue_file "$full_path" "$subdir"
                        or return 1
                    end
                else
                    set -l raw_spec "$spec"
                    if string match -q '~/*' -- "$raw_spec"
                        set raw_spec "$HOME/"(string sub -s 3 -- "$raw_spec")
                    end
                    set -l norm (path normalize "$raw_spec")
                    if string match -q "$prefix*" -- "$norm"
                        set -l rel (string sub -s $prefix_next -- "$norm")
                        if test -d "$norm"
                            _comfyui_queue_dir "$norm" "$rel"
                            or return 1
                        else
                            set -l subdir (path dirname -- "$rel")
                            test "$subdir" = "."; and set subdir ""
                            _comfyui_queue_file "$norm" "$subdir"
                            or return 1
                        end
                    else if test -d "$norm"
                        _comfyui_queue_dir "$norm" ""
                        or return 1
                    else
                        _comfyui_queue_file "$norm" ""
                        or return 1
                    end
                end
            end
        end

        if set -q _flag_input
            for path in $_flag_input
                if not test -e "$path"
                    echo "Error: input path not found: $path"
                    return 1
                end
            end
        end

        if set -q _flag_workflow
            for path in $_flag_workflow
                if not test -e "$path"
                    echo "Error: workflow path not found: $path"
                    return 1
                end
            end
        end

        return 0
    end

    function _comfyui_send_to_pod
        set -l LOCAL_PATH (string trim --right --chars=/ "$argv[1]")
        set -l REMOTE_DIR "$argv[2]"
        set -l TARGET_IP "$argv[3]"
        set -l TARGET_PORT "$argv[4]"
        set -l KEY_PATH "$argv[5]"

        set -l ITEM_NAME (basename "$LOCAL_PATH")
        set -l REMOTE_PATH "$REMOTE_DIR/$ITEM_NAME"
        set -l OPTS -o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30 -i "$KEY_PATH"
        set -l Q_DIR (_comfyui_sh_quote "$REMOTE_DIR")
        set -l Q_PATH (_comfyui_sh_quote "$REMOTE_PATH")

        # Skip if an identical-size file already exists on the pod
        set -l REMOVE_STALE ""
        if test -f "$LOCAL_PATH"
            set -l LOCAL_SIZE (_comfyui_file_bytes "$LOCAL_PATH")
            set -l REMOTE_SIZE (ssh $OPTS -p "$TARGET_PORT" "root@$TARGET_IP" \
                "stat -L -c%s $Q_PATH 2>/dev/null || echo -1" | string trim)
            if test "$REMOTE_SIZE" = "$LOCAL_SIZE"
                echo "Skipping '$ITEM_NAME' (already on pod, matching size)."
                return 0
            end
            if test -n "$REMOTE_SIZE"; and test "$REMOTE_SIZE" != -1
                set REMOVE_STALE "rm -f $Q_PATH &&"
            end
        end

        set -l SEND_LOG (mktemp)
        set -g _COMFYUI_SEND_LOG "$SEND_LOG"

        echo "Starting runpodctl send for '$ITEM_NAME'..."
        runpodctl send "$LOCAL_PATH" >"$SEND_LOG" 2>&1 &
        set -l SEND_PID $last_pid
        set -g _COMFYUI_SEND_PID $SEND_PID

        set -l SEND_CODE ""
        for i in (seq 1 600)
            set -l LOG_LINES (cat "$SEND_LOG")
            set -l MATCH (string match -r 'runpodctl receive (\S+)' -- $LOG_LINES)
            if test (count $MATCH) -ge 2
                set SEND_CODE "$MATCH[2]"
                break
            end
            if not kill -0 $SEND_PID 2>/dev/null
                break
            end
            sleep 0.5
        end

        if test -z "$SEND_CODE"
            echo "Failed to get runpodctl send code:"
            cat "$SEND_LOG"
            kill $SEND_PID 2>/dev/null
            rm -f "$SEND_LOG"
            set -e _COMFYUI_SEND_PID
            set -e _COMFYUI_SEND_LOG
            return 1
        end

        set -l Q_CODE (_comfyui_sh_quote "$SEND_CODE")

        echo "Receiving '$ITEM_NAME' on pod ($SEND_CODE) -> $REMOTE_DIR/..."
        ssh -t $OPTS -p "$TARGET_PORT" "root@$TARGET_IP" \
            "mkdir -p $Q_DIR && cd $Q_DIR && $REMOVE_STALE for i in \$(seq 1 30); do runpodctl receive $Q_CODE && [ -e $Q_PATH ] && exit 0; echo 'Waiting for sender room to be ready...'; sleep 3; done; exit 1"
        set -l RECV_STATUS $status

        if test $RECV_STATUS -ne 0
            kill $SEND_PID 2>/dev/null
            rm -f "$SEND_LOG"
            set -e _COMFYUI_SEND_PID
            set -e _COMFYUI_SEND_LOG
            echo "Transfer failed for '$ITEM_NAME'."
            return 1
        end

        wait $SEND_PID 2>/dev/null
        rm -f "$SEND_LOG"
        set -e _COMFYUI_SEND_PID
        set -e _COMFYUI_SEND_LOG
        echo "Ready on pod at: $REMOTE_PATH"
        return 0
    end

    function _comfyui_push_assets --no-scope-shadowing
        set -l n_models (count $QUEUE_LOCAL)
        if test $n_models -eq 0; and not set -q _flag_input; and not set -q _flag_workflow
            return 0
        end

        echo "Waiting for $COMFYUI_DIR to initialize before transferring assets..."
        set -l Q_MODELS (_comfyui_sh_quote "$COMFYUI_DIR/models")
        ssh $SSH_OPTS -p "$SSH_PORT" "root@$SSH_IP" \
            "for i in \$(seq 1 60); do [ -d $Q_MODELS ] && exit 0; sleep 3; done; exit 1"
        or begin
            echo "Timed out waiting for $COMFYUI_DIR/models to appear."
            return 1
        end

        if test $n_models -gt 0
            set -l total_gb (_comfyui_fmt_gb $TOTAL_BYTES)
            echo "Syncing $n_models model file(s) ($total_gb GB total)..."
            for idx in (seq 1 $n_models)
                set -l src "$QUEUE_LOCAL[$idx]"
                set -l dst "$QUEUE_REMOTE_DIR[$idx]"
                set -l rel_dst (string replace -- "$COMFYUI_DIR/models" "" "$dst" | string trim --chars=/)
                if test -n "$rel_dst"
                    echo "[$idx/$n_models] "(basename "$src")" -> models/$rel_dst/"
                else
                    echo "[$idx/$n_models] "(basename "$src")" -> models/"
                end
                _comfyui_send_to_pod "$src" "$dst" "$SSH_IP" "$SSH_PORT" "$SSH_KEY"
                or return 1
            end
        end

        if set -q _flag_input
            for path in $_flag_input
                _comfyui_send_to_pod "$path" "$COMFYUI_DIR/input" "$SSH_IP" "$SSH_PORT" "$SSH_KEY"
                or return 1
            end
        end

        if set -q _flag_workflow
            set -l REMOTE_WF_DIR "$COMFYUI_DIR/user/default/workflows"
            set -l Q_WF_DIR (_comfyui_sh_quote "$REMOTE_WF_DIR")
            ssh $SSH_OPTS -p "$SSH_PORT" "root@$SSH_IP" "mkdir -p $Q_WF_DIR"
            for wf in $_flag_workflow
                set -l CLEAN_WF (string trim --right --chars=/ "$wf")
                echo "Uploading workflow '$CLEAN_WF' -> $REMOTE_WF_DIR/..."
                if test -d "$CLEAN_WF"
                    scp $SSH_OPTS -P "$SSH_PORT" -r "$CLEAN_WF/." "root@$SSH_IP:$REMOTE_WF_DIR/"
                else
                    scp $SSH_OPTS -P "$SSH_PORT" "$CLEAN_WF" "root@$SSH_IP:$REMOTE_WF_DIR/"
                end
                or begin
                    echo "Failed to upload workflow: $CLEAN_WF"
                    return 1
                end
            end
        end

        return 0
    end

    _comfyui_collect_assets
    or begin
        _comfyui_cleanup_helpers
        return 1
    end

    set -l SSH_OPTS -o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30 -i "$SSH_KEY"

    # --- push mode: transfer assets to an already-running pod ------------------
    if test $PUSH_MODE -eq 1
        if test (count $QUEUE_LOCAL) -eq 0; and not set -q _flag_input; and not set -q _flag_workflow
            echo "Error: nothing to push. Pass -P/--preset, -m/--model, -i/--input, or -w/--workflow."
            _comfyui_cleanup_helpers
            return 1
        end

        set -l POD_JSON (runpodctl pod get "$PUSH_POD_ID" | string collect)
        if test $pipestatus[1] -ne 0
            echo "Failed to look up Pod $PUSH_POD_ID."
            _comfyui_cleanup_helpers
            return 1
        end

        set -l SSH_IP (echo "$POD_JSON" | jq -r '.ssh.direct.ip // .ssh.ip')
        set -l SSH_PORT (echo "$POD_JSON" | jq -r '.ssh.direct.port // .ssh.port')
        if test -z "$SSH_IP" -o "$SSH_IP" = null -o -z "$SSH_PORT" -o "$SSH_PORT" = null
            echo "Failed to read SSH connection info for Pod $PUSH_POD_ID (is it running with 22/tcp?)."
            _comfyui_cleanup_helpers
            return 1
        end

        # Ctrl+C aborts transfer only — never deletes the running pod
        function _comfyui_transfer_abort --on-signal SIGINT --on-signal SIGHUP --on-signal SIGTERM
            echo ""
            echo "Transfer aborted (Pod left running)."
            _comfyui_cleanup_helpers
        end

        echo "Pushing to Pod $PUSH_POD_ID ($SSH_IP:$SSH_PORT)..."
        _comfyui_push_assets
        set -l push_status $status
        functions -q _comfyui_cleanup_helpers; and _comfyui_cleanup_helpers

        if test $push_status -eq 0
            echo "Done. Press 'R' in ComfyUI to refresh model lists."
        end
        return $push_status
    end

    # --- normal launch: validate template & port -------------------------------
    if test -z "$TEMPLATE_ID"
        echo "Error: TEMPLATE_ID is not set."
        echo "Run 'comfyui-pod create-template' once and set TEMPLATE_ID in comfyui-pod.fish (or pass -t/--template ID)."
        _comfyui_cleanup_helpers
        return 1
    end

    if not set -q _flag_port
        echo "Error: a local port must be specified (-p/--port)."
        _comfyui_cleanup_helpers
        return 1
    end

    if not string match -qr '^[0-9]+$' -- "$_flag_port"; or test "$_flag_port" -lt 1 -o "$_flag_port" -gt 65535
        echo "Invalid port: $_flag_port (must be between 1 and 65535)"
        _comfyui_cleanup_helpers
        return 1
    end
    set -l LOCAL_PORT "$_flag_port"

    # Auto-size ephemeral /workspace disk if queued models need more room
    if test (count $QUEUE_LOCAL) -gt 0
        set -l total_gb (_comfyui_fmt_gb $TOTAL_BYTES)
        echo "Queued "(count $QUEUE_LOCAL)" model file(s) ($total_gb GB total)."
        if not set -q _flag_volume
            set -l need_gb (math "ceil($TOTAL_BYTES / 1073741824) + 25")
            if test $need_gb -gt $VOLUME_DISK_GB
                if set -q _flag_disk
                    echo "Warning: queued models + headroom need ~$need_gb GB, which exceeds -d $VOLUME_DISK_GB GB."
                else
                    echo "Auto-expanding /workspace disk from $VOLUME_DISK_GB GB to $need_gb GB."
                    set VOLUME_DISK_GB $need_gb
                end
            end
        end
    end

    # --- resolve GPU selection -------------------------------------------------
    set -l GPU_CHOICE 5090
    if set -q _flag_gpu
        set GPU_CHOICE "$_flag_gpu"
    end

    set -l GPU_ID
    switch "$GPU_CHOICE"
        case 5090
            set GPU_ID "NVIDIA GeForce RTX 5090"
        case 4090
            set GPU_ID "NVIDIA GeForce RTX 4090"
        case 6000-mig
            set GPU_ID "NVIDIA RTX PRO 6000 Blackwell Server Edition MIG 2g.48gb"
        case 6000-blackwell 6000 blackwell
            set GPU_ID "NVIDIA RTX PRO 6000 Blackwell Server Edition"
        case 6000-workstation
            set GPU_ID "NVIDIA RTX PRO 6000 Blackwell Workstation Edition"
        case 6000-maxq
            set GPU_ID "NVIDIA RTX PRO 6000 Blackwell Max-Q Workstation Edition"
        case '*'
            set GPU_ID "$GPU_CHOICE"
    end

    # --- build pod env (throwaway COMFYUI_PASSWORD so runpod/comfyui starts) ---
    set -l COMFYUI_PASSWORD (openssl rand -base64 24 | string replace -ra '[^A-Za-z0-9]' '' | string sub -l 16)

    set -l HF_TOKEN ""
    if test -f "$HF_TOKEN_FILE"
        set HF_TOKEN (string trim (cat "$HF_TOKEN_FILE"))
    end

    set -l CIVITAI_KEY ""
    if test -f "$CIVITAI_TOKEN_FILE"
        set CIVITAI_KEY (string trim (cat "$CIVITAI_TOKEN_FILE"))
    end

    set -l ENV_JSON (jq -cn \
        --arg pw "$COMFYUI_PASSWORD" \
        --arg hf "$HF_TOKEN" \
        --arg civ "$CIVITAI_KEY" \
        '{COMFYUI_PASSWORD: $pw, HF_HUB_ENABLE_HF_TRANSFER: "1"}
         + (if $hf != "" then {HF_TOKEN: $hf} else {} end)
         + (if $civ != "" then {CIVITAI_API_KEY: $civ} else {} end)')

    # --- create pod ------------------------------------------------------------
    set -l POD_ARGS \
        --template-id "$TEMPLATE_ID" \
        --gpu-id "$GPU_ID" \
        --container-disk-in-gb $CONTAINER_DISK_GB \
        --env "$ENV_JSON" \
        --wait

    if set -q _flag_volume
        set -a POD_ARGS --network-volume-id "$_flag_volume"
        echo "Creating ComfyUI Pod ($GPU_ID, network volume $_flag_volume) and waiting for SSH..."
    else
        set -a POD_ARGS --volume-in-gb $VOLUME_DISK_GB
        echo "Creating ComfyUI Pod ($GPU_ID, $VOLUME_DISK_GB GB /workspace) and waiting for SSH..."
    end

    set -l POD_JSON (runpodctl pod create $POD_ARGS | string collect)

    if test $pipestatus[1] -ne 0
        echo "Failed to create Pod."
        echo "If the template is missing or expired, recreate it with: comfyui-pod create-template"
        _comfyui_cleanup_helpers
        return 1
    end

    set -l POD_ID (echo "$POD_JSON" | jq -r '.id')
    set -l SSH_IP (echo "$POD_JSON" | jq -r '.ssh.direct.ip // .ssh.ip')
    set -l SSH_PORT (echo "$POD_JSON" | jq -r '.ssh.direct.port // .ssh.port')

    if test -z "$SSH_IP" -o "$SSH_IP" = null -o -z "$SSH_PORT" -o "$SSH_PORT" = null
        echo "Failed to read SSH connection info for Pod $POD_ID."
        echo "Delete it with: runpodctl pod delete $POD_ID"
        _comfyui_cleanup_helpers
        return 1
    end

    set -g _COMFYUI_POD_ID "$POD_ID"

    function _comfyui_pod_cleanup --on-signal SIGINT --on-signal SIGHUP --on-signal SIGTERM
        if set -q _COMFYUI_POD_ID
            set -l id "$_COMFYUI_POD_ID"
            set -e _COMFYUI_POD_ID
            _comfyui_cleanup_helpers
            echo ""
            echo "Shutting down Pod $id..."
            runpodctl pod delete "$id"
        end
    end

    echo "Pod $POD_ID is up ($SSH_IP:$SSH_PORT)."
    echo "SSH shell: ssh -i $SSH_KEY -p $SSH_PORT root@$SSH_IP"

    # --- push queued models, inputs, and workflows -----------------------------
    _comfyui_push_assets
    or begin
        functions -q _comfyui_pod_cleanup; and _comfyui_pod_cleanup
        return 1
    end

    # --- wait for ComfyUI and detect its internal loopback port ----------------
    echo "Waiting for ComfyUI to start and detecting its internal port (first boot takes ~1–3 min)..."
    echo "Check boot progress in another terminal with: runpodctl pod logs $POD_ID --follow"

    set -l DETECT_PY '
import glob, os, sys, time

def find_comfy_addr():
    candidates = []
    for p in glob.glob("/proc/[0-9]*"):
        try:
            raw = open(p + "/cmdline", "rb").read()
        except OSError:
            continue
        args = [a.decode("utf-8", "ignore") for a in raw.split(bytes([0])) if a]
        if not args:
            continue
        if not any("python" in os.path.basename(a).lower() for a in args[:2]):
            continue
        cwd = ""
        try:
            cwd = os.readlink(p + "/cwd")
        except OSError:
            pass
        joined = " ".join(args).lower()
        if not any(a.endswith("main.py") or "comfyui" in os.path.basename(a).lower() for a in args):
            continue
        if "comfy" not in joined and "comfy" not in cwd.lower():
            continue
        cmd_port = None
        for i, a in enumerate(args):
            if a == "--port" and i + 1 < len(args) and args[i + 1].isdigit():
                cmd_port = int(args[i + 1])
            elif a.startswith("--port=") and a[7:].isdigit():
                cmd_port = int(a[7:])
        inodes = set()
        for fd in glob.glob(p + "/fd/*"):
            try:
                t = os.readlink(fd)
                if t.startswith("socket:[") and t.endswith("]"):
                    inodes.add(t[8:-1])
            except OSError:
                pass
        if inodes:
            candidates.append((cmd_port, inodes))
    if not candidates:
        return None
    all_inodes = set().union(*(c[1] for c in candidates))
    cmd_ports = {c[0] for c in candidates if c[0] is not None}
    found = []
    for host, path in (("127.0.0.1", "/proc/net/tcp"), ("[::1]", "/proc/net/tcp6")):
        try:
            lines = open(path).readlines()[1:]
        except OSError:
            continue
        for line in lines:
            parts = line.split()
            if len(parts) < 10 or parts[3] != "0A":
                continue
            if parts[9] in all_inodes:
                port = int(parts[1].split(":")[1], 16)
                found.append((host, port))
    if not found:
        return None
    for host, port in found:
        if port in cmd_ports:
            return host + ":" + str(port)
    for host, port in found:
        if port != 8188:
            return host + ":" + str(port)
    host, port = found[0]
    return host + ":" + str(port)

deadline = time.time() + 600
while time.time() < deadline:
    addr = find_comfy_addr()
    if addr:
        print(addr)
        sys.exit(0)
    time.sleep(3)
sys.exit(1)
'

    set -l COMFY_ADDR (printf '%s\n' "$DETECT_PY" | ssh -T $SSH_OPTS -p "$SSH_PORT" "root@$SSH_IP" python3 - | tail -n 1 | string trim)
    if test $pipestatus[2] -ne 0; or not string match -qr '^(127\.0\.0\.1|\[::1\]):[0-9]+$' -- "$COMFY_ADDR"
        echo "Timed out waiting for ComfyUI to start on Pod $POD_ID."
        functions -q _comfyui_pod_cleanup; and _comfyui_pod_cleanup
        return 1
    end

    # --- open direct SSH tunnel to ComfyUI (bypassing :8188 auth proxy) --------
    echo ""
    echo "ComfyUI is ready (no password required for UI or API)."
    echo "Tunneling: http://localhost:$LOCAL_PORT -> Pod $COMFY_ADDR"
    echo "Type 'exit' or press Ctrl+D to shut down the pod."

    ssh $SSH_OPTS -L "$LOCAL_PORT:$COMFY_ADDR" -p "$SSH_PORT" "root@$SSH_IP"

    # --- optional: download outputs before tearing down the pod ----------------
    if set -q _flag_output; and set -q _COMFYUI_POD_ID
        mkdir -p "$_flag_output"
        echo "Downloading outputs to $_flag_output..."
        scp $SSH_OPTS -P "$SSH_PORT" -r "root@$SSH_IP:$COMFYUI_DIR/output/." "$_flag_output/"
        if test $status -ne 0
            echo "Error: output download failed — leaving Pod $POD_ID running so outputs aren't lost."
            echo "Retry manually: scp -i $SSH_KEY -P $SSH_PORT -r root@$SSH_IP:$COMFYUI_DIR/output/. $_flag_output/"
            echo "Then delete:    runpodctl pod delete $POD_ID"
            set -e _COMFYUI_POD_ID
            functions -q _comfyui_cleanup_helpers; and _comfyui_cleanup_helpers
            return 1
        end
    end

    functions -q _comfyui_pod_cleanup; and _comfyui_pod_cleanup
end
