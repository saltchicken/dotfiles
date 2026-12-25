# ostris-pod — spin up a RunPod pod running ostris/ai-toolkit for a given model preset.
#
# Usage:
#   ostris-pod <model> -p|--port PORT                                          UI mode (tunnel ai-toolkit UI to localhost:PORT)
#   ostris-pod <model> -c|--config JOB.yaml [-d|--dataset DIR] [-o|--output DIR]  Headless training mode
#
# Models:
#   krea2    NVIDIA GeForce RTX 5090, requires HF_TOKEN at ~/.runpod/hf_token

function ostris-pod
    set -l TEMPLATE_ID 0fqzfjy6f3
    set -l GPU_ID "NVIDIA GeForce RTX 5090"
    set -l SSH_KEY "$HOME/.runpod/ssh/runpodctl-ssh-key"
    set -l HF_TOKEN_FILE "$HOME/.runpod/hf_token"
    set -l TOOLKIT_DIR /app/ai-toolkit
    set -l POD_PORT 8675
    set -l REQUIRE_HF_TOKEN 0

    argparse 'p/port=' 'c/config=' 'd/dataset=' 'o/output=' h/help -- $argv
    or return 1

    if set -q _flag_help
        echo "Usage:"
        echo "  UI mode:       ostris-pod <model> -p|--port PORT"
        echo "  Headless mode: ostris-pod <model> -c|--config JOB.yaml [-d|--dataset DIR] [-o|--output DIR]"
        echo ""
        echo "Available models:"
        echo "  krea2          RTX 5090 + HF_TOKEN (krea/Krea-2-Raw)"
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

    # --- build pod env -----------------------------------------------------------
    set -l ENV_JSON '{"HF_HUB_ENABLE_HF_TRANSFER":"1"}'
    if test "$REQUIRE_HF_TOKEN" -eq 1
        if not test -f "$HF_TOKEN_FILE"
            echo "Error: HF token not found at $HF_TOKEN_FILE"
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

        _ostris_pod_cleanup
        return 0
    end

    # --- UI MODE -----------------------------------------------------------------
    echo "Tunneling ai-toolkit UI: http://localhost:$_flag_port -> Pod:$POD_PORT"
    echo "Press Ctrl+C to shut down the pod."

    ssh -N $SSH_OPTS -L "$_flag_port:localhost:$POD_PORT" -p "$SSH_PORT" "root@$SSH_IP"
    _ostris_pod_cleanup
end
