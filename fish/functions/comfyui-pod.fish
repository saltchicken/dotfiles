# comfyui-pod — spin up a RunPod pod running ComfyUI and SSH-tunnel directly to it (no UI/API password).
#
# Usage:
#   comfyui-pod -p|--port PORT [-g|--gpu GPU] [-v|--volume ID] [-d|--disk GB]
#               [-m|--model [SUBDIR:]PATH ...] [-i|--input PATH ...]
#               [-w|--workflow PATH ...] [-o|--output DIR] [-t|--template ID]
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
# Optional token files in ~/.runpod/:
#   hf_token          HuggingFace token (sets HF_TOKEN)
#   civitai_token     Civitai API key (sets CIVITAI_API_KEY for Civicomfy)

function comfyui-pod
    set -l TEMPLATE_ID 3m0ebz5ff7
    set -l IMAGE "runpod/comfyui:4.2.1-comfyuiv0.48.0-cuda12.8"
    set -l CONTAINER_DISK_GB 50
    set -l VOLUME_DISK_GB 100
    set -l COMFYUI_DIR /workspace/runpod-slim/ComfyUI
    set -l SSH_KEY "$HOME/.runpod/ssh/runpodctl-ssh-key"
    set -l HF_TOKEN_FILE "$HOME/.runpod/hf_token"
    set -l CIVITAI_TOKEN_FILE "$HOME/.runpod/civitai_token"

    argparse 'p/port=' 'g/gpu=' 'v/volume=' 'd/disk=' 'm/model=' 'i/input=' 'w/workflow=' 'o/output=' 't/template=' 'image=' h/help -- $argv
    or return 1

    if set -q _flag_help
        echo "Usage:"
        echo "  comfyui-pod -p|--port PORT [options]"
        echo "  comfyui-pod create-template [--image TAG]"
        echo "  comfyui-pod update-template [--image TAG] [-t|--template ID]"
        echo ""
        echo "Options:"
        echo "  -p, --port PORT             Local port to forward directly to ComfyUI (no password required)"
        echo "  -g, --gpu GPU               GPU preset or exact RunPod GPU ID (default: 5090)"
        echo "  -v, --volume VOLUME_ID      Attach a persistent RunPod network volume at /workspace"
        echo "  -d, --disk GB               Ephemeral /workspace disk size in GB (default: $VOLUME_DISK_GB; ignored with -v)"
        echo "  -m, --model [SUBDIR:]PATH   Send local model file/dir to $COMFYUI_DIR/models/[SUBDIR] (repeatable)"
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

    # --- subcommands: create-template / update-template ------------------------
    if test (count $argv) -gt 0
        if test "$argv[1]" = create-template
            set -l PUBKEY_FILE "$SSH_KEY.pub"
            if not test -f "$PUBKEY_FILE"
                echo "Public key not found at $PUBKEY_FILE"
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
            return 0
        end

        if test "$argv[1]" = update-template
            if test -z "$TEMPLATE_ID"
                echo "Error: TEMPLATE_ID is not set (or pass -t/--template ID)."
                return 1
            end

            runpodctl template update "$TEMPLATE_ID" --image "$IMAGE"
            if test $status -ne 0
                echo "Failed to update template $TEMPLATE_ID."
                return 1
            end

            echo "Updated template $TEMPLATE_ID to $IMAGE."
            return 0
        end

        echo "Unknown subcommand: $argv[1]"
        echo "Run 'comfyui-pod --help' for usage."
        return 1
    end

    # --- validate template, port, and local paths ------------------------------
    if test -z "$TEMPLATE_ID"
        echo "Error: TEMPLATE_ID is not set."
        echo "Run 'comfyui-pod create-template' once and set TEMPLATE_ID in comfyui-pod.fish (or pass -t/--template ID)."
        return 1
    end

    if not set -q _flag_port
        echo "Error: a local port must be specified (-p/--port)."
        return 1
    end

    if not string match -qr '^[0-9]+$' -- "$_flag_port"; or test "$_flag_port" -lt 1 -o "$_flag_port" -gt 65535
        echo "Invalid port: $_flag_port (must be between 1 and 65535)"
        return 1
    end
    set -l LOCAL_PORT "$_flag_port"

    # Pre-flight validate local paths before spinning up a paid pod
    if set -q _flag_model
        for spec in $_flag_model
            set -l check_path "$spec"
            if string match -qr '^[^/:]+:.+' -- "$spec"; and not test -e "$spec"
                set check_path (string split -m 1 ':' -- "$spec")[2]
            end
            if not test -e "$check_path"
                echo "Error: model path not found: $check_path"
                return 1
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
        echo "Creating ComfyUI Pod ($GPU_ID, {$VOLUME_DISK_GB}GB /workspace) and waiting for SSH..."
    end

    set -l POD_JSON (runpodctl pod create $POD_ARGS | string collect)

    if test $pipestatus[1] -ne 0
        echo "Failed to create Pod."
        echo "If the template is missing or expired, recreate it with: comfyui-pod create-template"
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

    set -g _COMFYUI_POD_ID "$POD_ID"
    set -e _COMFYUI_SEND_PID
    set -e _COMFYUI_SEND_LOG

    function _comfyui_sh_quote
        printf "'%s'" (string replace -a "'" "'\\''" -- "$argv[1]")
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
        functions -e _comfyui_pod_cleanup
        functions -e _comfyui_send_to_pod
        functions -e _comfyui_sh_quote
        functions -e _comfyui_cleanup_helpers
    end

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

    function _comfyui_send_to_pod
        set -l LOCAL_PATH (string trim --right --chars=/ "$argv[1]")
        set -l REMOTE_DIR "$argv[2]"
        set -l TARGET_IP "$argv[3]"
        set -l TARGET_PORT "$argv[4]"
        set -l KEY_PATH "$argv[5]"

        set -l ITEM_NAME (basename "$LOCAL_PATH")
        set -l REMOTE_PATH "$REMOTE_DIR/$ITEM_NAME"
        set -l OPTS -o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30 -i "$KEY_PATH"
        set -l SEND_LOG (mktemp)
        set -g _COMFYUI_SEND_LOG "$SEND_LOG"

        echo "Starting runpodctl send for '$LOCAL_PATH'..."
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

        set -l Q_DIR (_comfyui_sh_quote "$REMOTE_DIR")
        set -l Q_PATH (_comfyui_sh_quote "$REMOTE_PATH")
        set -l Q_CODE (_comfyui_sh_quote "$SEND_CODE")

        echo "Receiving '$ITEM_NAME' on pod ($SEND_CODE) -> $REMOTE_DIR/..."
        ssh -t $OPTS -p "$TARGET_PORT" "root@$TARGET_IP" \
            "mkdir -p $Q_DIR && cd $Q_DIR && for i in \$(seq 1 30); do runpodctl receive $Q_CODE && [ -e $Q_PATH ] && exit 0; echo 'Waiting for sender room to be ready...'; sleep 3; done; exit 1"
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

    set -l SSH_OPTS -o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30 -i "$SSH_KEY"

    echo "Pod $POD_ID is up ($SSH_IP:$SSH_PORT)."
    echo "SSH shell: ssh -i $SSH_KEY -p $SSH_PORT root@$SSH_IP"

    # --- wait for ComfyUI workspace copy only if pushing local assets ----------
    if set -q _flag_model; or set -q _flag_input; or set -q _flag_workflow
        echo "Waiting for $COMFYUI_DIR to initialize before transferring assets..."
        set -l Q_MODELS (_comfyui_sh_quote "$COMFYUI_DIR/models")
        ssh $SSH_OPTS -p "$SSH_PORT" "root@$SSH_IP" \
            "for i in \$(seq 1 60); do [ -d $Q_MODELS ] && exit 0; sleep 3; done; exit 1"
        or begin
            echo "Timed out waiting for $COMFYUI_DIR/models to appear."
            functions -q _comfyui_pod_cleanup; and _comfyui_pod_cleanup
            return 1
        end
    end

    # --- optional: send models via runpodctl -----------------------------------
    if set -q _flag_model
        for spec in $_flag_model
            set -l TARGET_DIR "$COMFYUI_DIR/models"
            set -l LOCAL_PATH "$spec"
            if string match -qr '^[^/:]+:.+' -- "$spec"; and not test -e "$spec"
                set -l SUBDIR (string split -m 1 ':' -- "$spec")[1]
                set LOCAL_PATH (string split -m 1 ':' -- "$spec")[2]
                set TARGET_DIR "$COMFYUI_DIR/models/$SUBDIR"
            end
            _comfyui_send_to_pod "$LOCAL_PATH" "$TARGET_DIR" "$SSH_IP" "$SSH_PORT" "$SSH_KEY"
            or begin
                functions -q _comfyui_pod_cleanup; and _comfyui_pod_cleanup
                return 1
            end
        end
    end

    # --- optional: send inputs via runpodctl -----------------------------------
    if set -q _flag_input
        for path in $_flag_input
            _comfyui_send_to_pod "$path" "$COMFYUI_DIR/input" "$SSH_IP" "$SSH_PORT" "$SSH_KEY"
            or begin
                functions -q _comfyui_pod_cleanup; and _comfyui_pod_cleanup
                return 1
            end
        end
    end

    # --- optional: upload workflows via scp ------------------------------------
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
                functions -q _comfyui_pod_cleanup; and _comfyui_pod_cleanup
                return 1
            end
        end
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
