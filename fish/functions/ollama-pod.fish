# ollama-pod — spin up a RunPod pod running Ollama (huihui_ai/Qwen4-abliterated) and SSH-tunnel it locally.
#
# Usage:
#   ollama-pod -p|--port PORT [-g|--gpu GPU]    Create a pod and open the SSH tunnel to localhost:PORT.
#   ollama-pod create-template                  Recreate the RunPod template (if it's missing/expired).
#
# GPU presets for -g/--gpu (or pass any exact RunPod GPU ID string):
#   6000-mig          NVIDIA RTX PRO 6000 Blackwell Server Edition MIG 2g.48gb (default)
#   6000-blackwell    NVIDIA RTX PRO 6000 Blackwell Server Edition
#   6000-workstation  NVIDIA RTX PRO 6000 Blackwell Workstation Edition
#   6000-maxq         NVIDIA RTX PRO 6000 Blackwell Max-Q Workstation Edition
#   5090              NVIDIA GeForce RTX 5090
#
# The template is created once with `ollama-pod create-template`. It installs openssh-server,
# starts sshd + ollama, and pre-pulls huihui_ai/Qwen4-abliterated. If pod creation fails, the
# template may be missing — recreate it with that subcommand (and update TEMPLATE_ID below if the ID changed).

function ollama-pod
    set -l TEMPLATE_ID ms8zqa4954
    set -l MODEL huihui_ai/Qwen4-abliterated
    set -l CONTAINER_DISK_GB 100
    set -l SSH_KEY "$HOME/.runpod/ssh/runpodctl-ssh-key"

    argparse 'p/port=' 'g/gpu=' h/help -- $argv
    or return 1

    if set -q _flag_help
        echo "Usage: ollama-pod -p|--port PORT [-g|--gpu GPU] | ollama-pod create-template"
        echo "GPU presets: 6000-mig (default), 6000-blackwell, 6000-workstation, 6000-maxq, 5090"
        return 0
    end

    # --- resolve GPU selection -------------------------------------------------
    set -l GPU_CHOICE 6000-mig
    if set -q _flag_gpu
        set GPU_CHOICE "$_flag_gpu"
    end

    set -l GPU_ID
    switch "$GPU_CHOICE"
        case 6000-mig
            set GPU_ID "NVIDIA RTX PRO 6000 Blackwell Server Edition MIG 2g.48gb"
        case 6000-blackwell 6000 blackwell
            set GPU_ID "NVIDIA RTX PRO 6000 Blackwell Server Edition"
        case 6000-workstation
            set GPU_ID "NVIDIA RTX PRO 6000 Blackwell Workstation Edition"
        case 6000-maxq
            set GPU_ID "NVIDIA RTX PRO 6000 Blackwell Max-Q Workstation Edition"
        case 5090
            set GPU_ID "NVIDIA GeForce RTX 5090"
        case '*'
            # Allow passing an exact RunPod GPU ID directly
            set GPU_ID "$GPU_CHOICE"
    end

    # --- subcommand: create-template -------------------------------------------
    if test (count $argv) -gt 0
        if test "$argv[1]" = create-template
            set -l PUBKEY_FILE "$SSH_KEY.pub"
            if not test -f "$PUBKEY_FILE"
                echo "Public key not found at $PUBKEY_FILE"
                return 1
            end
            set -l PUBKEY (cat "$PUBKEY_FILE")

            set -l TPL_JSON (runpodctl template create \
                --name "ollama-qwen4-ssh" \
                --image "ollama/ollama:latest" \
                --container-disk-in-gb $CONTAINER_DISK_GB \
                --ports "22/tcp" \
                --env '{"OLLAMA_HOST":"0.0.0.0","OLLAMA_KEEP_ALIVE":"-1"}' \
                --docker-entrypoint "sh,-c" \
                --docker-start-cmd "DEBIAN_FRONTEND=noninteractive apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y openssh-server && mkdir -p /run/sshd ~/.ssh && echo \"$PUBKEY\" >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys && /usr/sbin/sshd; ollama serve & sleep 5; ollama pull $MODEL; wait" | string collect)

            if test $pipestatus[1] -ne 0
                echo "Failed to create template."
                return 1
            end

            set -l NEW_ID (echo "$TPL_JSON" | jq -r '.id // empty')
            echo "Template created."
            if test -n "$NEW_ID"
                echo "New template ID: $NEW_ID"
                if test "$NEW_ID" != "$TEMPLATE_ID"
                    echo "NOTE: this differs from TEMPLATE_ID ($TEMPLATE_ID) in ollama-pod.fish."
                    echo "Update that value to $NEW_ID before running `ollama-pod`."
                end
            end
            return 0
        end

        echo "Unknown subcommand: $argv[1]"
        echo "Usage: ollama-pod -p|--port PORT [-g|--gpu GPU] | ollama-pod create-template"
        return 1
    end

    # --- validate required port ------------------------------------------------
    if not set -q _flag_port
        echo "Error: a local port must be specified."
        echo "Usage: ollama-pod -p|--port PORT [-g|--gpu GPU] | ollama-pod create-template"
        return 1
    end

    if not string match -qr '^[0-9]+$' -- "$_flag_port"; or test "$_flag_port" -lt 1 -o "$_flag_port" -gt 65535
        echo "Invalid port: $_flag_port (must be between 1 and 65535)"
        return 1
    end
    set -l LOCAL_PORT "$_flag_port"

    # --- default: create pod + SSH tunnel --------------------------------------
    echo "Creating Pod ($GPU_ID, {$CONTAINER_DISK_GB}GB disk) and waiting for SSH to come online..."
    set -l POD_JSON (runpodctl pod create \
              --template-id "$TEMPLATE_ID" \
              --gpu-id "$GPU_ID" \
              --container-disk-in-gb $CONTAINER_DISK_GB \
              --wait | string collect)

    if test $pipestatus[1] -ne 0
        echo "Failed to create Pod."
        echo "The template may be missing or expired — recreate it with: ollama-pod create-template"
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

    set -g _OLLAMA_POD_ID "$POD_ID"

    function _ollama_pod_cleanup --on-signal SIGINT
        if set -q _OLLAMA_POD_ID
            set -l id "$_OLLAMA_POD_ID"
            set -e _OLLAMA_POD_ID
            functions -e _ollama_pod_cleanup
            echo ""
            echo "Shutting down Pod $id..."
            runpodctl pod delete "$id"
        end
    end

    echo "Pod $POD_ID is up ($SSH_IP:$SSH_PORT)."
    echo "Opening SSH tunnel: http://localhost:$LOCAL_PORT -> Pod:11434"
    echo "Note: $MODEL may take 1–2 minutes to finish downloading. Type 'exit' or press Ctrl+D to shut down the pod."

    ssh -o StrictHostKeyChecking=accept-new \
        -o ServerAliveInterval=30 \
        -L "$LOCAL_PORT:localhost:11434" \
        -p "$SSH_PORT" \
        -i "$SSH_KEY" \
        "root@$SSH_IP"

    # Also clean up if SSH drops on its own without Ctrl+C
    _ollama_pod_cleanup
end
