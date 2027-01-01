# ostris-pod — spin up a RunPod pod running ostris/ai-toolkit for a given model preset.
#
# Usage:
#   ostris-pod <model> -p|--port PORT [-m|--model-dir PATH] [-d|--dataset DIR] [-g|--gpu GPU]
#   ostris-pod <model> -c|--config JOB.yaml [-d|--dataset DIR] [-o|--output DIR] [-m|--model-dir PATH] [-g|--gpu GPU]
#   ostris-pod gpus [FILTER]
#
# GPU presets for -g/--gpu (or pass any exact RunPod GPU ID string):
#   5090              NVIDIA GeForce RTX 5090
#   4090              NVIDIA GeForce RTX 4090
#   6000-mig          RTX PRO 6000 Blackwell MIG (auto-resolved from RunPod's live catalog; prefers 48GB)
#   6000-mig-48       RTX PRO 6000 Blackwell MIG 48GB slice (auto-resolved)
#   6000-mig-24       RTX PRO 6000 Blackwell MIG 24GB slice (auto-resolved)
#   6000-blackwell    NVIDIA RTX PRO 6000 Blackwell Server Edition
#   6000-workstation  NVIDIA RTX PRO 6000 Blackwell Workstation Edition
#   6000-maxq         NVIDIA RTX PRO 6000 Blackwell Max-Q Workstation Edition

function ostris-pod
    set -l TEMPLATE_ID 0fqzfjy6f3
    set -l GPU_ID "NVIDIA GeForce RTX 5090"
    set -l SSH_KEY "$HOME/.runpod/ssh/runpodctl-ssh-key"
    set -l HF_TOKEN_FILE "$HOME/.runpod/hf_token"
    set -l TOOLKIT_DIR /app/ai-toolkit
    set -l POD_PORT 8675
    set -l REQUIRE_HF_TOKEN 0

    argparse 'p/port=' 'c/config=' 'd/dataset=' 'o/output=' 'g/gpu=' 'm/model-dir=' h/help -- $argv
    or return 1

    if set -q _flag_help
        echo "Usage:"
        echo "  UI mode:       ostris-pod <model> -p|--port PORT [-m|--model-dir PATH] [-d|--dataset DIR] [-g|--gpu GPU]"
        echo "  Headless mode: ostris-pod <model> -c|--config JOB.yaml [-d|--dataset DIR] [-o|--output DIR] [-m|--model-dir PATH] [-g|--gpu GPU]"
        echo "  List GPUs:     ostris-pod gpus [FILTER]"
        echo ""
        echo "Options:"
        echo "  -m, --model-dir PATH   Local model file (.safetensors, skips zipping) or directory to send to $TOOLKIT_DIR/models/"
        echo "  -d, --dataset DIR      Local dataset directory to send to $TOOLKIT_DIR/datasets/"
        echo "  -g, --gpu GPU          GPU preset or exact RunPod GPU ID (overrides the model default)"
        echo ""
        echo "GPU presets: 5090, 4090, 6000-mig, 6000-mig-48, 6000-mig-24, 6000-blackwell, 6000-workstation, 6000-maxq"
        echo ""
        echo "Available models:"
        echo "  krea2                  RTX 5090 (requires HF_TOKEN unless -m/--model-dir is provided)"
        return 0
    end

    # --- GPU catalog & preset resolution helpers ---------------------------------
    set -l GPU_CATALOG_JSON ""

    function _ostris_fetch_gpus --no-scope-shadowing
        set GPU_CATALOG_JSON (curl -sf https://api.runpod.io/graphql \
            -H 'Content-Type: application/json' \
            -d '{"query":"{ gpuTypes { id displayName memoryInGb } }"}' | string collect)
        if test $pipestatus[1] -ne 0; or test -z "$GPU_CATALOG_JSON"
            echo "Error: failed to fetch live GPU catalog from RunPod." >&2
            return 1
        end
        set -l gpu_count (printf '%s' "$GPU_CATALOG_JSON" | jq -r '(.data.gpuTypes // []) | length' 2>/dev/null)
        if test -z "$gpu_count"; or test "$gpu_count" -eq 0
            echo "Error: RunPod returned an empty or invalid GPU catalog." >&2
            return 1
        end
        return 0
    end

    function _ostris_resolve_gpu --no-scope-shadowing
        set -l choice "$argv[1]"
        switch "$choice"
            case 5090
                set GPU_ID "NVIDIA GeForce RTX 5090"
            case 4090
                set GPU_ID "NVIDIA GeForce RTX 4090"
            case 6000-blackwell 6000 blackwell
                set GPU_ID "NVIDIA RTX PRO 6000 Blackwell Server Edition"
            case 6000-workstation
                set GPU_ID "NVIDIA RTX PRO 6000 Blackwell Workstation Edition"
            case 6000-maxq
                set GPU_ID "NVIDIA RTX PRO 6000 Blackwell Max-Q Workstation Edition"
            case 6000-mig 6000-mig-48 6000-mig-24
                _ostris_fetch_gpus
                or return 1

                set -l target_gb 48
                set -l slice_re "48|2g"
                set -l strict 0
                if test "$choice" = 6000-mig-48
                    set strict 1
                else if test "$choice" = 6000-mig-24
                    set target_gb 24
                    set slice_re "24|1g"
                    set strict 1
                end

                set -l matches (printf '%s' "$GPU_CATALOG_JSON" | jq -r \
                    --argjson target_gb $target_gb \
                    --arg slice_re "$slice_re" \
                    --arg strict "$strict" '
                    def lbl: ((.id // "") + " " + (.displayName // ""));
                    [
                        .data.gpuTypes[]?
                        | select(lbl | test("6000"; "i"))
                        | select(
                            (lbl | test("mig"; "i"))
                            or ((lbl | test("pro|blackwell"; "i")) and ((.memoryInGb // 0) > 0) and ((.memoryInGb // 0) < 96))
                        )
                    ] as $all
                    | ($all | map(select((.memoryInGb == $target_gb) or (lbl | test($slice_re; "i"))))) as $pref
                    | (if ($pref | length) > 0 then $pref
                       elif $strict == "0" then $all
                       else []
                       end)[]
                    | .id
                ')

                if test (count $matches) -eq 1
                    set GPU_ID "$matches[1]"
                    echo "Resolved '$choice' -> $GPU_ID"
                else if test (count $matches) -gt 1
                    echo "Error: '$choice' matched multiple RunPod GPU IDs. Pass one explicitly with -g:" >&2
                    for m in $matches
                        echo "  $m" >&2
                    end
                    return 1
                else
                    echo "Error: could not find a '$choice' GPU in RunPod's live catalog." >&2
                    echo "Available 6000 / MIG / Blackwell GPUs on RunPod:" >&2
                    printf '%s' "$GPU_CATALOG_JSON" | jq -r '
                        .data.gpuTypes // []
                        | map(select(((.id // "") + " " + (.displayName // "")) | test("6000|mig|blackwell"; "i")))
                        | sort_by(.memoryInGb, .id)[]
                        | "  \(.memoryInGb)GB\t\(.id)\t(\(.displayName))"
                    ' >&2
                    return 1
                end
            case '*'
                set GPU_ID "$choice"
        end
        return 0
    end

    # --- subcommand: gpus --------------------------------------------------------
    if test (count $argv) -gt 0; and test "$argv[1]" = gpus
        _ostris_fetch_gpus
        or begin
            functions -e _ostris_fetch_gpus _ostris_resolve_gpu
            return 1
        end
        set -l filter ""
        if test (count $argv) -ge 2
            set filter "$argv[2]"
        end
        printf '%s' "$GPU_CATALOG_JSON" | jq -r --arg filter "$filter" '
            .data.gpuTypes // []
            | map(select($filter == "" or (((.id // "") + " " + (.displayName // "")) | test($filter; "i"))))
            | sort_by(.memoryInGb, .id)[]
            | "\(.memoryInGb)GB\t\(.id)\t(\(.displayName))"
        '
        functions -e _ostris_fetch_gpus _ostris_resolve_gpu
        return 0
    end

    # --- select model preset -----------------------------------------------------
    if test (count $argv) -lt 1
        echo "Error: specify a model (e.g. 'ostris-pod krea2 -p 11437')."
        functions -e _ostris_fetch_gpus _ostris_resolve_gpu
        return 1
    end

    set -l MODEL "$argv[1]"
    switch "$MODEL"
        case krea2
            set TEMPLATE_ID 0fqzfjy6f3
            set GPU_ID "NVIDIA GeForce RTX 5090"
            set REQUIRE_HF_TOKEN 1
            # Add more models here:
            # case flux
            #     set GPU_ID "NVIDIA GeForce RTX 4090"
            #     set REQUIRE_HF_TOKEN 1
        case '*'
            echo "Error: unknown model '$MODEL'. Available models: krea2"
            functions -e _ostris_fetch_gpus _ostris_resolve_gpu
            return 1
    end

    if set -q _flag_gpu
        _ostris_resolve_gpu "$_flag_gpu"
        or begin
            functions -e _ostris_fetch_gpus _ostris_resolve_gpu
            return 1
        end
    end
    functions -e _ostris_fetch_gpus _ostris_resolve_gpu

    # --- validate mode & inputs --------------------------------------------------
    if not set -q _flag_port; and not set -q _flag_config
        echo "Error: specify either -p/--port (UI mode) or -c/--config (headless mode)."
        return 1
    end

    if set -q _flag_port
        if not string match -qr '^[0-9]+$' -- "$_flag_port"; or test "$_flag_port" -lt 1 -o "$_flag_port" -gt 65535
            echo "Invalid port: $_flag_port (must be between 1 and 65535)"
            return 1
        end
    end

    if set -q _flag_config; and not test -f "$_flag_config"
        echo "Error: config file not found: $_flag_config"
        return 1
    end

    if set -q _flag_dataset; and not test -d "$_flag_dataset"
        echo "Error: dataset directory not found: $_flag_dataset"
        return 1
    end

    if set -q _flag_model_dir; and not test -e "$_flag_model_dir"
        echo "Error: model path not found: $_flag_model_dir"
        return 1
    end

    # --- build pod env -----------------------------------------------------------
    set -l ENV_JSON '{"HF_HUB_ENABLE_HF_TRANSFER":"1"}'
    if test "$REQUIRE_HF_TOKEN" -eq 1; and not set -q _flag_model_dir
        if not test -f "$HF_TOKEN_FILE"
            echo "Error: HF token not found at $HF_TOKEN_FILE (or pass -m/--model-dir to send a local model)"
            return 1
        end
        set -l HF_TOKEN (string trim (cat "$HF_TOKEN_FILE"))
        if test -z "$HF_TOKEN"
            echo "Error: $HF_TOKEN_FILE is empty."
            return 1
        end
        set ENV_JSON "{\"HF_TOKEN\":\"$HF_TOKEN\",\"HF_HUB_ENABLE_HF_TRANSFER\":\"1\"}"
    end

    # --- create pod --------------------------------------------------------------
    echo "Creating Pod for '$MODEL' ($GPU_ID) and waiting for SSH to come online..."
    set -l POD_JSON (runpodctl pod create \
        --template-id "$TEMPLATE_ID" \
        --gpu-id "$GPU_ID" \
        --container-disk-in-gb 80 \
        --env "$ENV_JSON" \
        --wait | string collect)

    if test $pipestatus[1] -ne 0
        echo "Failed to create Pod."
        if test -n "$POD_JSON"
            echo "$POD_JSON"
        end
        return 1
    end

    set -l POD_ID (echo "$POD_JSON" | jq -r '.id')
    set -l SSH_IP (echo "$POD_JSON" | jq -r '.ssh.direct.ip // .ssh.ip')
    set -l SSH_PORT (echo "$POD_JSON" | jq -r '.ssh.direct.port // .ssh.port')

    if test -z "$SSH_IP" -o "$SSH_IP" = null -o -z "$SSH_PORT" -o "$SSH_PORT" = null
        echo "Failed to read SSH connection info for Pod $POD_ID."
        echo "Delete it with: runpodctl pod delete $POD_ID"
        return 1
    end

    set -g _OSTRIS_POD_ID "$POD_ID"

    function _ostris_pod_cleanup --on-signal SIGINT
        if set -q _OSTRIS_POD_ID
            set -l id "$_OSTRIS_POD_ID"
            set -e _OSTRIS_POD_ID
            functions -e _ostris_pod_cleanup
            functions -e _ostris_send_to_pod
            echo ""
            echo "Shutting down Pod $id..."
            runpodctl pod delete "$id"
        end
    end

    function _ostris_send_to_pod
        set -l LOCAL_PATH (string trim --right --chars=/ "$argv[1]")
        set -l REMOTE_DIR "$argv[2]"
        set -l TARGET_IP "$argv[3]"
        set -l TARGET_PORT "$argv[4]"
        set -l KEY_PATH "$argv[5]"

        set -l ITEM_NAME (basename "$LOCAL_PATH")
        set -l REMOTE_PATH "$REMOTE_DIR/$ITEM_NAME"
        set -l OPTS -o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30 -i "$KEY_PATH"
        set -l SEND_LOG (mktemp)

        echo "Starting runpodctl send for '$LOCAL_PATH'..."
        runpodctl send "$LOCAL_PATH" >"$SEND_LOG" 2>&1 &
        set -l SEND_PID $last_pid

        # Wait up to 5 minutes for runpodctl send to finish zipping (if dir) and print the receive code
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
            return 1
        end

        echo "Receiving '$ITEM_NAME' on pod ($SEND_CODE) -> $REMOTE_DIR/..."
        ssh -t $OPTS -p "$TARGET_PORT" "root@$TARGET_IP" \
            "mkdir -p '$REMOTE_DIR' && cd '$REMOTE_DIR' && for i in \$(seq 1 30); do runpodctl receive '$SEND_CODE' && [ -e '$REMOTE_PATH' ] && exit 0; echo 'Waiting for sender room to be ready...'; sleep 3; done; exit 1"
        set -l RECV_STATUS $status

        if test $RECV_STATUS -ne 0
            kill $SEND_PID 2>/dev/null
            rm -f "$SEND_LOG"
            echo "Transfer failed for '$ITEM_NAME'."
            return 1
        end

        wait $SEND_PID 2>/dev/null
        rm -f "$SEND_LOG"
        echo "Ready on pod at: $REMOTE_PATH"
        return 0
    end

    set -l SSH_OPTS -o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30 -i "$SSH_KEY"

    echo "Pod $POD_ID is up ($SSH_IP:$SSH_PORT)."
    echo "SSH shell: ssh -i $SSH_KEY -p $SSH_PORT root@$SSH_IP"

    # --- OPTIONAL: SEND LOCAL MODEL VIA RUNPODCTL --------------------------------
    if set -q _flag_model_dir
        _ostris_send_to_pod "$_flag_model_dir" "$TOOLKIT_DIR/models" "$SSH_IP" "$SSH_PORT" "$SSH_KEY"
        or begin
            functions -q _ostris_pod_cleanup; and _ostris_pod_cleanup
            return 1
        end
    end

    # --- OPTIONAL: SEND DATASET VIA RUNPODCTL (BOTH UI & HEADLESS MODES) ---------
    if set -q _flag_dataset
        _ostris_send_to_pod "$_flag_dataset" "$TOOLKIT_DIR/datasets" "$SSH_IP" "$SSH_PORT" "$SSH_KEY"
        or begin
            functions -q _ostris_pod_cleanup; and _ostris_pod_cleanup
            return 1
        end
    end

    # --- HEADLESS MODE -----------------------------------------------------------
    if set -q _flag_config
        # Upload job config
        set -l CONFIG_NAME (basename "$_flag_config")
        set -l REMOTE_CONFIG "$TOOLKIT_DIR/config/$CONFIG_NAME"
        echo "Uploading config to $REMOTE_CONFIG..."
        scp $SSH_OPTS -P "$SSH_PORT" "$_flag_config" "root@$SSH_IP:$REMOTE_CONFIG"

        # Run training job and stream logs to your terminal
        echo "Starting training job... (Press Ctrl+C to abort and delete pod)"
        ssh -t $SSH_OPTS -p "$SSH_PORT" "root@$SSH_IP" "cd $TOOLKIT_DIR && python3 run.py '$REMOTE_CONFIG'"

        # Download outputs before tearing down the pod
        if set -q _flag_output
            mkdir -p "$_flag_output"
            echo "Downloading outputs to $_flag_output..."
            scp $SSH_OPTS -P "$SSH_PORT" -r "root@$SSH_IP:$TOOLKIT_DIR/output/." "$_flag_output/"
        end

        functions -q _ostris_pod_cleanup; and _ostris_pod_cleanup
        return 0
    end

    # --- UI MODE -----------------------------------------------------------------
    echo "Tunneling ai-toolkit UI: http://localhost:$_flag_port -> Pod:$POD_PORT"
    echo "Type 'exit' (or press Ctrl+D) to shut down the pod."

    ssh $SSH_OPTS -L "$_flag_port:localhost:$POD_PORT" -p "$SSH_PORT" "root@$SSH_IP"
    functions -q _ostris_pod_cleanup; and _ostris_pod_cleanup
end
