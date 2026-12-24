# krea2-pod — spin up a RunPod pod running ostris/ai-toolkit with Krea2 model access.
#
# Usage:
#   krea2-pod -p|--port PORT                                          Create a pod and tunnel the ai-toolkit UI to localhost:PORT.
#   krea2-pod -c|--config JOB.yaml [-d|--dataset DIR] [-o|--output DIR]  Run a headless training job and tear down when finished.
#
# Requires:
#   - HF_TOKEN stored at ~/.runpod/hf_token (a read-only HuggingFace token with access to krea/Krea-2-Raw)
#   - The RunPod template ID for "AI Toolkit - ostris - ui - official" (set below)

function krea2-pod
    set -l TEMPLATE_ID 0fqzfjy6f3 # ← Get from: runpodctl template list --type community --limit 100 | jq '.[] | select(.name | test("ostris"; "i")) | {id, name, imageName}'
    set -l GPU_ID "NVIDIA GeForce RTX 5090"
    set -l SSH_KEY "$HOME/.runpod/ssh/runpodctl-ssh-key"
    set -l HF_TOKEN_FILE "$HOME/.runpod/hf_token"
    set -l TOOLKIT_DIR /app/ai-toolkit # ← Verify path on your template (often /app/ai-toolkit or /workspace/ai-toolkit)
    set -l POD_PORT 8675

    argparse 'p/port=' 'c/config=' 'd/dataset=' 'o/output=' h/help -- $argv
    or return 1

    if set -q _flag_help
        echo "Usage:"
        echo "  UI mode:       krea2-pod -p|--port PORT"
        echo "  Headless mode: krea2-pod -c|--config JOB.yaml [-d|--dataset DIR] [-o|--output DIR]"
        return 0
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

    # --- validate HF token -------------------------------------------------------
    if not test -f "$HF_TOKEN_FILE"
        echo "Error: HF token not found at $HF_TOKEN_FILE"
        return 1
    end
    set -l HF_TOKEN (string trim (cat "$HF_TOKEN_FILE"))
    if test -z "$HF_TOKEN"
        echo "Error: $HF_TOKEN_FILE is empty."
        return 1
    end

    # --- create pod --------------------------------------------------------------
    echo "Creating Pod and waiting for SSH to come online..."
    set -l POD_JSON (runpodctl pod create \
        --template-id "$TEMPLATE_ID" \
        --gpu-id "$GPU_ID" \
        --env "{\"HF_TOKEN\":\"$HF_TOKEN\",\"HF_HUB_ENABLE_HF_TRANSFER\":\"1\"}" \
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

    set -g _KREA2_POD_ID "$POD_ID"

    function _krea2_pod_cleanup --on-signal SIGINT
        if set -q _KREA2_POD_ID
            set -l id "$_KREA2_POD_ID"
            set -e _KREA2_POD_ID
            functions -e _krea2_pod_cleanup
            echo ""
            echo "Shutting down Pod $id..."
            runpodctl pod delete "$id"
        end
    end

    set -l SSH_OPTS -o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30 -i "$SSH_KEY"

    echo "Pod $POD_ID is up ($SSH_IP:$SSH_PORT)."

    # --- HEADLESS MODE -----------------------------------------------------------
    if set -q _flag_config
        # Wait for sshd to accept connections
        echo "Waiting for SSH..."
        for i in (seq 1 15)
            ssh $SSH_OPTS -o ConnectTimeout=5 -p "$SSH_PORT" "root@$SSH_IP" true 2>/dev/null; and break
            sleep 2
        end

        # Upload dataset if provided
        if set -q _flag_dataset
            set -l DATASET_NAME (basename "$_flag_dataset")
            echo "Uploading dataset '$DATASET_NAME' to $TOOLKIT_DIR/datasets/..."
            ssh $SSH_OPTS -p "$SSH_PORT" "root@$SSH_IP" "mkdir -p $TOOLKIT_DIR/datasets"
            scp $SSH_OPTS -P "$SSH_PORT" -r "$_flag_dataset" "root@$SSH_IP:$TOOLKIT_DIR/datasets/"
        end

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

        _krea2_pod_cleanup
        return 0
    end

    # --- UI MODE -----------------------------------------------------------------
    echo "Tunneling ai-toolkit UI: http://localhost:$_flag_port -> Pod:$POD_PORT"
    echo "Press Ctrl+C to shut down the pod."

    ssh -N $SSH_OPTS -L "$_flag_port:localhost:$POD_PORT" -p "$SSH_PORT" "root@$SSH_IP"
    _krea2_pod_cleanup
end
