# ostris-pod — spin up a RunPod pod running ostris/ai-toolkit for a given model preset.
#
# Usage:
#   ostris-pod <model> -p|--port PORT [-m|--model-dir PATH] [-d|--dataset DIR] [-g|--gpu GPU]
#   ostris-pod <model> -c|--config JOB.yaml [-d|--dataset DIR] [-o|--output DIR] [-m|--model-dir PATH] [-g|--gpu GPU]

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
        echo ""
        echo "Options:"
        echo "  -m, --model-dir PATH   Local model file (.safetensors, skips zipping) or directory to send to $TOOLKIT_DIR/models/"
        echo "  -d, --dataset DIR      Local dataset directory to send to $TOOLKIT_DIR/datasets/"
        echo "  -g, --gpu GPU          Override the default GPU for the model preset"
        echo ""
        echo "Available models:"
        echo "  krea2                  RTX 5090 (requires HF_TOKEN unless -m/--model-dir is provided)"
        return 0
    end

    # --- select model preset -----------------------------------------------------
    if test (count $argv) -lt 1
        echo "Error: specify a model (e.g. 'ostris-pod krea2 -p 11437')."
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
            return 1
    end

    if set -q _flag_gpu
        set GPU_ID "$_flag_gpu"
    end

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
