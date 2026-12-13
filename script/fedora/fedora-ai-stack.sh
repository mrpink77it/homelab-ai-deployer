#!/usr/bin/env bash
# ==============================================================================
# fedora-ai-stack.sh
# Workstation AI Installer, TUI & Service Manager per Fedora 45 + Olo Desktop
# Componenti: Olo Desktop, Dashboard Haiku/Olo, Unsloth Studio, Colibri,
#             Apache Tika, Claude Code, Qdrant, SearXNG, SurrealDB, Dify, Forge
# ==============================================================================
set -euo pipefail

SCRIPT_VERSION="1.2.0"
CONFIG_DIR="/etc/fedora-ai-stack"
STATE_CONF="${CONFIG_DIR}/stack.conf"
COMMON_ENV="/opt/ai-shared/ai-common.env"
LOG_DIR="/var/log/fedora-ai-stack"
mkdir -p "$CONFIG_DIR" "$LOG_DIR"

# --- Configurazione predefinita (modificabile via Customize o stack.conf) ---
AI_USER="${AI_USER:-aiuser}"
AI_GROUP="${AI_GROUP:-aigroup}"
LAN_SUBNET="${LAN_SUBNET:-192.168.1.0/24}"
HOST_IP_BIND="${HOST_IP_BIND:-0.0.0.0}"

OLO_REPO="${OLO_REPO:-https://github.com/olo-desktop/olo-desktop.git}"
OLO_DIR="${OLO_DIR:-/opt/olo-desktop}"
OLO_TARGET_USER="${OLO_TARGET_USER:-${SUDO_USER:-$USER}}"
OLO_USER_SERVICES="${OLO_USER_SERVICES:-olo-session.service olo-armada.service}"
OLO_ENABLE_LINGER="${OLO_ENABLE_LINGER:-1}"

DASHBOARD_DIR="${DASHBOARD_DIR:-/opt/ai-dashboard}"
DASHBOARD_PORT="${DASHBOARD_PORT:-9001}"
DASHBOARD_BIND="${DASHBOARD_BIND:-0.0.0.0}"

UNSLOTH_REPO="${UNSLOTH_REPO:-https://github.com/unslothai/unsloth.git}"
UNSLOTH_DIR="${UNSLOTH_DIR:-/opt/unsloth}"
UNSLOTH_PORT="${UNSLOTH_PORT:-8888}"
UNSLOTH_PASS="${UNSLOTH_PASS:-CambiaQuestaPassword123!}"

COLIBRI_REPO="${COLIBRI_REPO:-https://github.com/JustVugg/colibri.git}"
COLIBRI_DIR="${COLIBRI_DIR:-/opt/colibri}"
COLIBRI_PORT="${COLIBRI_PORT:-8080}"
COLIBRI_MODEL_PATH="${COLIBRI_MODEL_PATH:-/opt/ai-shared/huggingface/hub/default-model}"
VULKAN_GPU_LIST="${VULKAN_GPU_LIST:-}"

TIKA_VERSION="${TIKA_VERSION:-3.3.2}"
TIKA_DIR="${TIKA_DIR:-/opt/tika}"
TIKA_STATE_DIR="${TIKA_STATE_DIR:-/var/lib/tika}"
TIKA_PORT="${TIKA_PORT:-9998}"
TIKA_BIND="${TIKA_BIND:-0.0.0.0}"

CLAUDE_NODE_VER="${CLAUDE_NODE_VER:-v22.24.0}"
CLAUDE_PREFIX="${CLAUDE_PREFIX:-/opt/claude-global}"
CLAUDE_BASE_URL="${CLAUDE_BASE_URL:-http://127.0.0.1:8888}"
CLAUDE_AUTH_TOKEN="${CLAUDE_AUTH_TOKEN:-sk-local-unsloth}"
CLAUDE_MODEL="${CLAUDE_MODEL:-unsloth/Qwen4-35B-A3B-GGUF}"

QDRANT_DIR="${QDRANT_DIR:-/opt/qdrant}"
QDRANT_HTTP_PORT="${QDRANT_HTTP_PORT:-6333}"
QDRANT_GRPC_PORT="${QDRANT_GRPC_PORT:-6334}"

SEARXNG_DIR="${SEARXNG_DIR:-/usr/local/searxng}"
SEARXNG_CONF_DIR="${SEARXNG_CONF_DIR:-/etc/searxng}"
SEARXNG_PORT="${SEARXNG_PORT:-8889}"
SEARXNG_BIND="${SEARXNG_BIND:-127.0.0.1}"

SURREAL_DIR="${SURREAL_DIR:-/opt/surrealdb}"
SURREAL_PORT="${SURREAL_PORT:-8000}"
SURREAL_USER="${SURREAL_USER:-root}"
SURREAL_PASS="${SURREAL_PASS:-root}"

DIFY_DIR="${DIFY_DIR:-/opt/dify}"
DIFY_PORT="${DIFY_PORT:-9111}"
DIFY_LOCAL_LLM_PORT="${DIFY_LOCAL_LLM_PORT:-9000}"

FORGE_DIR="${FORGE_DIR:-/opt/sd-forge}"
FORGE_PORT="${FORGE_PORT:-7860}"

PURGE_DATA=0
TARGET_PROG="all"
ACTION=""

PROGRAMS=(dashboard olo unsloth colibri tika claude qdrant searxng surrealdb dify forge)

# --- Logging ---
log_info()  { echo -e "\033[36m[INFO]\033[0m $*"; }
log_ok()    { echo -e "\033[32m[OK]\033[0m $*"; }
log_warn()  { echo -e "\033[33m[WARN]\033[0m $*" >&2; }
log_err()   { echo -e "\033[31m[ERR]\033[0m $*" >&2; }

require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        log_err "Esegui questo script come root o con sudo."
        exit 1
    fi
}

save_config() {
    cat > "$STATE_CONF" <<EOF
AI_USER="${AI_USER}"
AI_GROUP="${AI_GROUP}"
LAN_SUBNET="${LAN_SUBNET}"
HOST_IP_BIND="${HOST_IP_BIND}"

OLO_REPO="${OLO_REPO}"
OLO_DIR="${OLO_DIR}"
OLO_TARGET_USER="${OLO_TARGET_USER}"
OLO_USER_SERVICES="${OLO_USER_SERVICES}"
OLO_ENABLE_LINGER="${OLO_ENABLE_LINGER}"

DASHBOARD_DIR="${DASHBOARD_DIR}"
DASHBOARD_PORT="${DASHBOARD_PORT}"
DASHBOARD_BIND="${DASHBOARD_BIND}"

UNSLOTH_REPO="${UNSLOTH_REPO}"
UNSLOTH_DIR="${UNSLOTH_DIR}"
UNSLOTH_PORT="${UNSLOTH_PORT}"
UNSLOTH_PASS="${UNSLOTH_PASS}"

COLIBRI_REPO="${COLIBRI_REPO}"
COLIBRI_DIR="${COLIBRI_DIR}"
COLIBRI_PORT="${COLIBRI_PORT}"
COLIBRI_MODEL_PATH="${COLIBRI_MODEL_PATH}"
VULKAN_GPU_LIST="${VULKAN_GPU_LIST}"

TIKA_VERSION="${TIKA_VERSION}"
TIKA_DIR="${TIKA_DIR}"
TIKA_STATE_DIR="${TIKA_STATE_DIR}"
TIKA_PORT="${TIKA_PORT}"
TIKA_BIND="${TIKA_BIND}"

CLAUDE_NODE_VER="${CLAUDE_NODE_VER}"
CLAUDE_PREFIX="${CLAUDE_PREFIX}"
CLAUDE_BASE_URL="${CLAUDE_BASE_URL}"
CLAUDE_AUTH_TOKEN="${CLAUDE_AUTH_TOKEN}"
CLAUDE_MODEL="${CLAUDE_MODEL}"

QDRANT_DIR="${QDRANT_DIR}"
QDRANT_HTTP_PORT="${QDRANT_HTTP_PORT}"
QDRANT_GRPC_PORT="${QDRANT_GRPC_PORT}"

SEARXNG_DIR="${SEARXNG_DIR}"
SEARXNG_CONF_DIR="${SEARXNG_CONF_DIR}"
SEARXNG_PORT="${SEARXNG_PORT}"
SEARXNG_BIND="${SEARXNG_BIND}"

SURREAL_DIR="${SURREAL_DIR}"
SURREAL_PORT="${SURREAL_PORT}"
SURREAL_USER="${SURREAL_USER}"
SURREAL_PASS="${SURREAL_PASS}"

DIFY_DIR="${DIFY_DIR}"
DIFY_PORT="${DIFY_PORT}"
DIFY_LOCAL_LLM_PORT="${DIFY_LOCAL_LLM_PORT}"

FORGE_DIR="${FORGE_DIR}"
FORGE_PORT="${FORGE_PORT}"
EOF
    chmod 644 "$STATE_CONF"
}

load_config() {
    if [[ -f "$STATE_CONF" ]]; then
        # shellcheck disable=SC1090
        source "$STATE_CONF"
    fi
}

# --- Rilevamento Hardware & Software ---
detect_vulkan_gpus() {
    if command -v vulkaninfo >/dev/null 2>&1; then
        local indices=()
        local idx=0
        while IFS= read -r line; do
            local name
            name=$(echo "$line" | sed -E 's/.*deviceName[[:space:]]*=[[:space:]]*//')
            if ! echo "$name" | grep -qiE 'llvmpipe|lavapipe|swiftshader|softpipe'; then
                indices+=("$idx")
            fi
            idx=$((idx + 1))
        done < <(vulkaninfo --summary 2>/dev/null | grep -E 'deviceName[[:space:]]*=' || true)
        if [[ "${#indices[@]}" -gt 0 ]]; then
            local joined
            joined=$(IFS=,; echo "${indices[*]}")
            echo "$joined"
            return 0
        fi
    fi
    local pci_count
    pci_count=$(lspci 2>/dev/null | grep -ciE 'VGA compatible controller|3D controller|Display controller' || true)
    if [[ "$pci_count" -gt 0 ]]; then
        local seq_list=""
        for ((i=0; i<pci_count; i++)); do
            if [[ -z "$seq_list" ]]; then seq_list="$i"; else seq_list="${seq_list},$i"; fi
        done
        echo "$seq_list"
    else
        echo "0"
    fi
}

detect_hw_sw() {
    echo "======================================================================"
    echo " RILEVAMENTO HARDWARE & SOFTWARE (FEDORA 45 + OLO DESKTOP)"
    echo "======================================================================"
    echo "--- Hardware ---"
    local cpu_model cpu_cores ram_total nvme_info
    cpu_model=$(lscpu 2>/dev/null | awk -F: '/Model name/ {gsub(/^[ \t]+/, "", $2); print $2; exit}')
    cpu_cores=$(nproc 2>/dev/null || echo "N/A")
    ram_total=$(free -h 2>/dev/null | awk '/^Mem:/ {print $2 " (disponibile: " $7 ")"}')
    nvme_info=$(lsblk -d -o NAME,SIZE,ROTA,TRAN,MODEL 2>/dev/null | grep -E 'NAME|nvme|sd' || true)

    echo "CPU:        ${cpu_model:-N/A} (${cpu_cores} core/thread)"
    echo "RAM:        ${ram_total:-N/A}"
    echo "GPU PCI:"
    lspci 2>/dev/null | grep -E 'VGA compatible controller|3D controller|Display controller' || echo "  Nessuna GPU PCI rilevata"
    if command -v vulkaninfo >/dev/null 2>&1; then
        echo "Vulkan HW:"
        vulkaninfo --summary 2>/dev/null | grep -E 'deviceName|driverName|driverInfo' | head -n 18 || true
    fi
    local detected_vk
    detected_vk=$(detect_vulkan_gpus)
    echo "Indici GPU Vulkan (0..N): ${detected_vk}"
    echo "Storage:"
    echo "$nvme_info"

    echo ""
    echo "--- Software & Sistema ---"
    cat /etc/fedora-release 2>/dev/null || uname -a
    echo "Kernel:     $(uname -r)"
    echo "Init/Svc:   $(systemctl is-system-running 2>/dev/null || echo 'non-systemd')"
    echo "SELinux:    $(getenforce 2>/dev/null || echo 'N/A')"
    echo "Firewalld:  $(systemctl is-active firewalld 2>/dev/null || echo 'inactive')"
    for tool in dnf git curl java node npm python3 uv docker podman vulkaninfo glslc olo-desktop; do
        if command -v "$tool" >/dev/null 2>&1; then
            printf "Tool %-12s : %s\n" "$tool" "$(command -v "$tool")"
        else
            printf "Tool %-12s : assente\n" "$tool"
        fi
    done
    echo "======================================================================"
}

# --- Helper Firewalld, SELinux & User Systemd ---
open_firewall_port() {
    local port="$1"
    if systemctl is-active --quiet firewalld 2>/dev/null; then
        firewall-cmd --permanent --add-rich-rule="rule family=\"ipv4\" source address=\"${LAN_SUBNET}\" port protocol=\"tcp\" port=\"${port}\" accept" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi
}

close_firewall_port() {
    local port="$1"
    if systemctl is-active --quiet firewalld 2>/dev/null; then
        firewall-cmd --permanent --remove-rich-rule="rule family=\"ipv4\" source address=\"${LAN_SUBNET}\" port protocol=\"tcp\" port=\"${port}\" accept" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi
}

apply_selinux_bin_context() {
    local path_pattern="$1"
    if command -v getenforce >/dev/null 2>&1 && [[ "$(getenforce)" != "Disabled" ]]; then
        if command -v semanage >/dev/null 2>&1; then
            semanage fcontext -a -t bin_t "$path_pattern" 2>/dev/null || semanage fcontext -m -t bin_t "$path_pattern" 2>/dev/null || true
        fi
        restorecon -Rv "${path_pattern%%(*}" >/dev/null 2>&1 || true
    fi
}

run_user_systemctl() {
    local target_u="$1"
    shift
    if [[ -z "$target_u" ]] || ! id "$target_u" >/dev/null 2>&1; then
        log_warn "Utente target '$target_u' non trovato per systemctl --user."
        return 1
    fi
    local uid runtime_dir bus_addr
    uid=$(id -u "$target_u")
    runtime_dir="/run/user/${uid}"
    bus_addr="unix:path=${runtime_dir}/bus"

    if [[ ! -d "$runtime_dir" ]] && command -v loginctl >/dev/null 2>&1; then
        loginctl enable-linger "$target_u" >/dev/null 2>&1 || true
        systemctl start "user@${uid}.service" >/dev/null 2>&1 || true
    fi

    if [[ -S "${runtime_dir}/bus" ]]; then
        sudo -u "$target_u" env \
            XDG_RUNTIME_DIR="$runtime_dir" \
            DBUS_SESSION_BUS_ADDRESS="$bus_addr" \
            systemctl --user "$@"
    else
        log_warn "Sessione systemd --user non attiva per '${target_u}'."
        return 1
    fi
}

ensure_base_stack() {
    log_info "Preparazione dipendenze base Fedora 45, utente/gruppo e /opt/ai-shared..."
    dnf install -y git curl wget tar unzip gcc gcc-c++ make cmake ninja-build \
        python3 python3-pip python3-devel policycoreutils-python-utils \
        firewalld pciutils vulkan-tools glslc mesa-vulkan-drivers vulkan-loader-devel >/dev/null

    groupadd -f "$AI_GROUP"
    if ! id "$AI_USER" >/dev/null 2>&1; then
        useradd -r -s /sbin/nologin -d /opt/ai-shared -g "$AI_GROUP" "$AI_USER"
    fi
    if [[ -n "${SUDO_USER:-}" ]] && id "$SUDO_USER" >/dev/null 2>&1; then
        usermod -aG "$AI_GROUP" "$SUDO_USER" 2>/dev/null || true
    fi
    usermod -aG video,render "$AI_USER" 2>/dev/null || true

    mkdir -p /opt/ai-shared/huggingface/hub /opt/ai-shared/datasets /opt/ai-shared/telemetry
    chown -R "root:${AI_GROUP}" /opt/ai-shared
    chmod -R 2775 /opt/ai-shared

    if [[ -z "$VULKAN_GPU_LIST" ]]; then
        VULKAN_GPU_LIST=$(detect_vulkan_gpus)
    fi

    cat > "$COMMON_ENV" <<EOF
HF_HOME=/opt/ai-shared/huggingface
HF_HUB_CACHE=/opt/ai-shared/huggingface/hub
HF_DATASETS_CACHE=/opt/ai-shared/datasets
AI_SHARED_DIR=/opt/ai-shared
UNSLOTH_STUDIO_HOME=${UNSLOTH_DIR}/studio-data
UNSLOTH_STUDIO_PASSWORD=${UNSLOTH_PASS}
COLI_MODEL=${COLIBRI_MODEL_PATH}
COLIBRI_BACKEND=vulkan
COLIBRI_GPU_LIST=${VULKAN_GPU_LIST}
DASHBOARD_PORT=${DASHBOARD_PORT}
EOF
    chown "${AI_USER}:${AI_GROUP}" "$COMMON_ENV"
    chmod 644 "$COMMON_ENV"
    systemctl enable --now firewalld >/dev/null 2>&1 || true
    save_config
}

# ==============================================================================
# 0A. WEB DASHBOARD (Stile Olo Desktop / Haiku - No Auth - Systemd & HW Live)
# ==============================================================================
install_dashboard() {
    require_root
    ensure_base_stack
    log_info "Installazione Web Dashboard Olo/Haiku in ${DASHBOARD_DIR}..."
    systemctl stop fedora-ai-dashboard.service 2>/dev/null || true
    mkdir -p "$DASHBOARD_DIR"

    cat > "${DASHBOARD_DIR}/server.py" <<'PYEOF'
#!/usr/bin/env python3
import json
import os
import re
import socket
import subprocess
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

STATE_CONF = "/etc/fedora-ai-stack/stack.conf"
AI_SHARED_DIR = "/opt/ai-shared"

def load_stack_conf():
    cfg = {
        "OLO_TARGET_USER": "root",
        "OLO_USER_SERVICES": "olo-session.service olo-armada.service",
        "DASHBOARD_PORT": "9001",
        "UNSLOTH_PORT": "8888",
        "COLIBRI_PORT": "8080",
        "TIKA_PORT": "9998",
        "QDRANT_HTTP_PORT": "6333",
        "QDRANT_GRPC_PORT": "6334",
        "SEARXNG_PORT": "8889",
        "SURREAL_PORT": "8000",
        "DIFY_PORT": "9111",
        "FORGE_PORT": "7860",
    }
    if os.path.exists(STATE_CONF):
        with open(STATE_CONF, "r", encoding="utf-8", errors="ignore") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                cfg[k.strip()] = v.strip().strip('"').strip("'")
    return cfg

def get_host_ips():
    ips = ["127.0.0.1"]
    try:
        out = subprocess.check_output(["hostname", "-I"], text=True, timeout=2).strip()
        for ip in out.split():
            if ":" not in ip and ip not in ips:
                ips.append(ip)
    except Exception:
        pass
    return ips

def get_cpu_metrics():
    def read_stat():
        with open("/proc/stat", "r", encoding="utf-8") as f:
            parts = f.readline().split()[1:]
            vals = [int(x) for x in parts[:8]]
            idle = vals[3] + vals[4]
            total = sum(vals)
            return idle, total
    try:
        i1, t1 = read_stat()
        time.sleep(0.12)
        i2, t2 = read_stat()
        dt = max(1, t2 - t1)
        di = max(0, i2 - i1)
        usage = round(100.0 * (1.0 - (di / dt)), 1)
    except Exception:
        usage = 0.0
    load1, load5, load15 = os.getloadavg()
    return {
        "usage_pct": usage,
        "cores": os.cpu_count() or 1,
        "load": [round(load1, 2), round(load5, 2), round(load15, 2)],
    }

def get_ram_metrics():
    info = {}
    try:
        with open("/proc/meminfo", "r", encoding="utf-8") as f:
            for line in f:
                parts = line.split()
                if len(parts) >= 2:
                    info[parts[0].rstrip(":")] = int(parts[1]) * 1024
    except Exception:
        pass
    total = info.get("MemTotal", 0)
    avail = info.get("MemAvailable", info.get("MemFree", 0))
    used = max(0, total - avail)
    pct = round((used / total) * 100.0, 1) if total > 0 else 0.0
    return {
        "total_gb": round(total / (1024**3), 2),
        "used_gb": round(used / (1024**3), 2),
        "avail_gb": round(avail / (1024**3), 2),
        "usage_pct": pct,
    }

def get_disk_metrics():
    disks = []
    for label, path in [("Root /", "/"), ("AI Shared (/opt/ai-shared)", AI_SHARED_DIR)]:
        target = path if os.path.exists(path) else "/"
        try:
            st = os.statvfs(target)
            total = st.f_blocks * st.f_frsize
            free = st.f_bavail * st.f_frsize
            used = max(0, total - free)
            pct = round((used / total) * 100.0, 1) if total > 0 else 0.0
            disks.append({
                "label": label,
                "path": target,
                "total_gb": round(total / (1024**3), 1),
                "used_gb": round(used / (1024**3), 1),
                "free_gb": round(free / (1024**3), 1),
                "usage_pct": pct,
            })
        except Exception:
            pass
    return disks

def get_gpu_metrics():
    gpus = []
    # 1. Sysfs DRM (esclude connettori con trattino tipo card0-DP-1)
    drm_root = "/sys/class/drm"
    if os.path.isdir(drm_root):
        for entry in sorted(os.listdir(drm_root)):
            if not re.match(r"^card[0-9]+$", entry):
                continue
            dev = os.path.join(drm_root, entry, "device")
            vt_f = os.path.join(dev, "mem_info_vram_total")
            vu_f = os.path.join(dev, "mem_info_vram_used")
            busy_f = os.path.join(dev, "gpu_busy_percent")
            if os.path.exists(vt_f):
                try:
                    vt = int(open(vt_f).read().strip())
                    vu = int(open(vu_f).read().strip()) if os.path.exists(vu_f) else 0
                    busy = int(open(busy_f).read().strip()) if os.path.exists(busy_f) else 0
                    gpus.append({
                        "id": entry,
                        "name": f"DRM GPU ({entry})",
                        "vram_total_mb": round(vt / (1024**2), 1),
                        "vram_used_mb": round(vu / (1024**2), 1),
                        "util_pct": busy,
                        "backend": "sysfs/vulkan",
                    })
                except Exception:
                    pass
    # 2. NVIDIA nvidia-smi
    try:
        out = subprocess.check_output(
            ["nvidia-smi", "--query-gpu=index,name,memory.total,memory.used,utilization.gpu", "--format=csv,noheader,nounits"],
            text=True, timeout=2, stderr=subprocess.DEVNULL
        ).strip()
        for line in out.splitlines():
            parts = [p.strip() for p in line.split(",")]
            if len(parts) >= 5:
                gpus.append({
                    "id": f"nvidia-{parts[0]}",
                    "name": parts[1],
                    "vram_total_mb": float(parts[2]),
                    "vram_used_mb": float(parts[3]),
                    "util_pct": float(parts[4]),
                    "backend": "nvidia/vulkan",
                })
    except Exception:
        pass
    # 3. Fallback vulkaninfo summary se nessuna VRAM sysfs/nvidia trovata
    if not gpus:
        try:
            out = subprocess.check_output(["vulkaninfo", "--summary"], text=True, timeout=3, stderr=subprocess.DEVNULL)
            for idx, m in enumerate(re.finditer(r"deviceName\s*=\s*(.+)", out)):
                dname = m.group(1).strip()
                if re.search(r"llvmpipe|lavapipe|swiftshader|softpipe", dname, re.I):
                    continue
                gpus.append({
                    "id": f"vk-{idx}",
                    "name": dname,
                    "vram_total_mb": 16384.0,
                    "vram_used_mb": 0.0,
                    "util_pct": 0.0,
                    "backend": "vulkan",
                })
        except Exception:
            pass
    return gpus

def get_shared_models():
    hub = os.path.join(AI_SHARED_DIR, "huggingface", "hub")
    models = []
    if not os.path.isdir(hub):
        return models
    for entry in sorted(os.listdir(hub)):
        full = os.path.join(hub, entry)
        if not os.path.isdir(full) or entry in ("blobs", ".locks"):
            continue
        seen_inodes = set()
        total_bytes = 0
        for r, _, files in os.walk(full):
            for fn in files:
                fp = os.path.join(r, fn)
                try:
                    st = os.stat(fp)
                    if st.st_ino not in seen_inodes:
                        seen_inodes.add(st.st_ino)
                        total_bytes += st.st_size
                except Exception:
                    pass
        models.append({
            "name": entry.replace("models--", "").replace("--", "/"),
            "size_gb": round(total_bytes / (1024**3), 2),
        })
    return models

def query_systemd_unit(unit_name, user_mode=None):
    cmd = ["systemctl"]
    env = os.environ.copy()
    if user_mode:
        try:
            uid = subprocess.check_output(["id", "-u", user_mode], text=True, timeout=2).strip()
            env["XDG_RUNTIME_DIR"] = f"/run/user/{uid}"
            env["DBUS_SESSION_BUS_ADDRESS"] = f"unix:path=/run/user/{uid}/bus"
            cmd += ["--user"]
        except Exception:
            return {"alive": False, "active": "no-session", "sub": "n/a", "pid": "0", "mem_mb": 0.0, "since": "-"}
    cmd += ["show", unit_name, "--property=ActiveState,SubState,MainPID,MemoryCurrent,ActiveEnterTimestamp"]
    try:
        out = subprocess.check_output(cmd, text=True, env=env, timeout=2, stderr=subprocess.DEVNULL)
        props = dict(line.split("=", 1) for line in out.strip().splitlines() if "=" in line)
        active = props.get("ActiveState", "inactive")
        sub = props.get("SubState", "dead")
        pid = props.get("MainPID", "0")
        mem_raw = props.get("MemoryCurrent", "0")
        mem_mb = 0.0
        if mem_raw.isdigit() and int(mem_raw) < (1 << 60):
            mem_mb = round(int(mem_raw) / (1024**2), 1)
        since = props.get("ActiveEnterTimestamp", "-") or "-"
        return {
            "alive": active == "active",
            "active": active,
            "sub": sub,
            "pid": pid,
            "mem_mb": mem_mb,
            "since": since,
        }
    except Exception:
        return {"alive": False, "active": "unknown", "sub": "n/a", "pid": "0", "mem_mb": 0.0, "since": "-"}

def check_tcp_port(port):
    try:
        p = int(port)
        with socket.create_connection(("127.0.0.1", p), timeout=0.35):
            return True
    except Exception:
        return False

def get_services_status():
    cfg = load_stack_conf()
    ips = get_host_ips()
    primary_ip = ips[1] if len(ips) > 1 else ips[0]

    catalog = [
        {"id": "dashboard", "name": "Olo/Haiku Web Dashboard", "unit": "fedora-ai-dashboard.service", "port": cfg["DASHBOARD_PORT"], "path": "/", "kind": "system"},
        {"id": "unsloth", "name": "Unsloth Studio", "unit": "unsloth-studio.service", "port": cfg["UNSLOTH_PORT"], "path": "/", "kind": "system"},
        {"id": "colibri", "name": "Colibri Vulkan Inference", "unit": "colibri.service", "port": cfg["COLIBRI_PORT"], "path": "/v1/models", "kind": "system"},
        {"id": "tika", "name": "Apache Tika Parser", "unit": "tika-service.service", "port": cfg["TIKA_PORT"], "path": "/", "kind": "system"},
        {"id": "qdrant", "name": "Qdrant Vector DB", "unit": "qdrant.service", "port": cfg["QDRANT_HTTP_PORT"], "path": "/dashboard", "kind": "system"},
        {"id": "searxng", "name": "SearXNG Metasearch", "unit": "searxng.service", "port": cfg["SEARXNG_PORT"], "path": "/", "kind": "system"},
        {"id": "surrealdb", "name": "SurrealDB Multi-Model", "unit": "surrealdb.service", "port": cfg["SURREAL_PORT"], "path": "/health", "kind": "system"},
        {"id": "forge", "name": "SD WebUI Forge", "unit": "homelab-ai-forge.service", "port": cfg["FORGE_PORT"], "path": "/", "kind": "system"},
        {"id": "dify", "name": "Dify Workflow Platform", "unit": "docker:dify", "port": cfg["DIFY_PORT"], "path": "/", "kind": "docker"},
    ]

    for usvc in cfg.get("OLO_USER_SERVICES", "").split():
        catalog.append({
            "id": f"olo-{usvc}",
            "name": f"Olo User ({usvc})",
            "unit": usvc,
            "port": "-",
            "path": "",
            "kind": "user",
            "user": cfg.get("OLO_TARGET_USER", "root"),
        })

    results = []
    for item in catalog:
        if item["kind"] == "system":
            st = query_systemd_unit(item["unit"])
        elif item["kind"] == "user":
            st = query_systemd_unit(item["unit"], user_mode=item.get("user"))
        else:
            port_up = check_tcp_port(item["port"])
            st = {"alive": port_up, "active": "active" if port_up else "inactive", "sub": "docker", "pid": "-", "mem_mb": 0.0, "since": "-"}
        port_open = check_tcp_port(item["port"]) if str(item["port"]).isdigit() else False
        url = f"http://{primary_ip}:{item['port']}{item['path']}" if str(item["port"]).isdigit() else ""
        local_url = f"http://127.0.0.1:{item['port']}{item['path']}" if str(item["port"]).isdigit() else ""
        results.append({
            **item,
            **st,
            "port_open": port_open,
            "ip": primary_ip,
            "url": url,
            "local_url": local_url,
        })
    return {"ips": ips, "primary_ip": primary_ip, "services": results}

def get_service_logs(unit_name, kind="system", user_name="root", lines=80):
    if kind == "docker":
        try:
            return subprocess.check_output(["docker", "ps", "--filter", "name=dify", "--format", "{{.Names}}\t{{.Status}}\t{{.Ports}}"], text=True, timeout=3)
        except Exception as e:
            return f"Docker info non disponibile: {e}"
    cmd = ["journalctl", "-u", unit_name, "-n", str(lines), "--no-pager"]
    env = os.environ.copy()
    if kind == "user":
        try:
            uid = subprocess.check_output(["id", "-u", user_name], text=True, timeout=2).strip()
            env["XDG_RUNTIME_DIR"] = f"/run/user/{uid}"
            env["DBUS_SESSION_BUS_ADDRESS"] = f"unix:path=/run/user/{uid}/bus"
            cmd = ["journalctl", "--user", "-u", unit_name, "-n", str(lines), "--no-pager"]
        except Exception as e:
            return f"Sessione utente non disponibile: {e}"
    try:
        return subprocess.check_output(cmd, text=True, env=env, timeout=3, stderr=subprocess.STDOUT)
    except Exception as e:
        return f"Nessun log disponibile per {unit_name}: {e}"

HTML_PAGE = """<!DOCTYPE html>
<html lang="it">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Olo Workstation — Fedora 45 AI Monitor</title>
<style>
  :root {
    --bg-desktop: #336699;
    --win-bg: #e8e8e8;
    --win-panel: #f5f5f5;
    --tab-yellow: #ffcb05;
    --tab-yellow-top: #ffe066;
    --tab-border: #6e6e6e;
    --border-dark: #4a4a4a;
    --border-light: #ffffff;
    --text-main: #1a1a1a;
    --text-muted: #555555;
    --ok-green: #2b8a3e;
    --warn-amber: #d97706;
    --err-red: #c92a2a;
    --accent-blue: #1c64a8;
  }
  * { box-sizing: border-box; font-family: "Noto Sans", "DejaVu Sans", system-ui, sans-serif; }
  body {
    margin: 0; padding: 0;
    background: var(--bg-desktop);
    color: var(--text-main);
    min-height: 100vh;
  }
  /* Olo / Haiku Deskbar superiore */
  .deskbar {
    height: 30px;
    background: linear-gradient(180deg, #f4f4f4 0%, #dcdcdc 100%);
    border-bottom: 1px solid var(--border-dark);
    display: flex; align-items: center; justify-content: space-between;
    padding: 0 12px; font-size: 13px;
    box-shadow: 0 1px 3px rgba(0,0,0,0.25);
  }
  .deskbar-left { display: flex; align-items: center; gap: 10px; font-weight: 700; }
  .leaf-badge {
    background: var(--tab-yellow); border: 1px solid var(--tab-border);
    padding: 1px 8px; border-radius: 2px; font-size: 12px;
  }
  .deskbar-right { display: flex; align-items: center; gap: 14px; font-size: 12px; color: var(--text-muted); }

  .workspace {
    max-width: 1440px; margin: 16px auto; padding: 0 16px 24px 16px;
    display: grid; grid-template-columns: 1fr; gap: 18px;
  }
  /* Finestra stile Haiku con linguetta gialla */
  .haiku-win { display: flex; flex-direction: column; }
  .haiku-tab-row { display: flex; align-items: flex-end; }
  .haiku-tab {
    background: linear-gradient(180deg, var(--tab-yellow-top) 0%, var(--tab-yellow) 100%);
    border: 1px solid var(--border-dark);
    border-bottom: none;
    padding: 4px 14px;
    font-weight: 700; font-size: 13px;
    border-radius: 3px 3px 0 0;
    box-shadow: inset 0 1px 0 rgba(255,255,255,0.7);
    display: inline-flex; align-items: center; gap: 8px;
  }
  .haiku-body {
    background: var(--win-bg);
    border: 1px solid var(--border-dark);
    box-shadow: 3px 3px 0 rgba(0,0,0,0.28), inset 1px 1px 0 var(--border-light);
    padding: 14px;
  }

  /* Griglia metriche HW */
  .hw-grid {
    display: grid; grid-template-columns: repeat(auto-fit, minmax(240px, 1fr)); gap: 12px;
  }
  .hw-card {
    background: var(--win-panel);
    border: 1px solid #9a9a9a;
    box-shadow: inset 1px 1px 0 #fff;
    padding: 10px 12px;
  }
  .hw-title { font-size: 12px; font-weight: 700; color: var(--text-muted); text-transform: uppercase; margin-bottom: 6px; }
  .hw-val { font-size: 20px; font-weight: 700; margin-bottom: 6px; }
  .hw-sub { font-size: 12px; color: var(--text-muted); margin-top: 4px; }
  .meter {
    height: 12px; background: #d4d4d4;
    border: 1px solid #7a7a7a; box-shadow: inset 1px 1px 2px rgba(0,0,0,0.2);
    overflow: hidden;
  }
  .meter-fill { height: 100%; background: var(--accent-blue); transition: width 0.3s ease; }

  /* Tabella servizi */
  table { width: 100%; border-collapse: collapse; background: var(--win-panel); font-size: 13px; }
  th {
    background: linear-gradient(180deg, #ededed 0%, #d4d4d4 100%);
    border: 1px solid #9a9a9a; padding: 7px 9px; text-align: left; font-weight: 700;
  }
  td { border: 1px solid #bdbdbd; padding: 7px 9px; vertical-align: middle; }
  tr:hover td { background: #eef5fc; }

  .pill {
    display: inline-block; padding: 2px 8px; font-size: 11px; font-weight: 700;
    border: 1px solid rgba(0,0,0,0.3); border-radius: 2px;
  }
  .pill-alive { background: #d3f9d8; color: var(--ok-green); }
  .pill-dead  { background: #ffe3e3; color: var(--err-red); }

  .btn {
    background: linear-gradient(180deg, #f8f8f8 0%, #dcdcdc 100%);
    border: 1px solid #666; padding: 4px 10px; font-size: 12px; font-weight: 600;
    color: var(--text-main); text-decoration: none; cursor: pointer;
    box-shadow: inset 1px 1px 0 #fff; display: inline-block; margin-right: 4px;
  }
  .btn:hover { background: linear-gradient(180deg, #fff3bf 0%, #ffec99 100%); }
  .btn:active { box-shadow: inset 1px 1px 2px rgba(0,0,0,0.35); }

  .split-bottom {
    display: grid; grid-template-columns: 1.3fr 0.7fr; gap: 18px;
  }
  @media (max-width: 980px) { .split-bottom { grid-template-columns: 1fr; } }

  .console-box {
    background: #14171a; color: #d8dee9;
    font-family: "JetBrains Mono", "DejaVu Sans Mono", monospace;
    font-size: 12px; line-height: 1.45;
    padding: 10px; height: 270px; overflow-y: auto;
    border: 1px solid #333; white-space: pre-wrap;
  }
  .mono { font-family: "JetBrains Mono", "DejaVu Sans Mono", monospace; font-size: 12px; }
</style>
</head>
<body>
  <div class="deskbar">
    <div class="deskbar-left">
      <span class="leaf-badge">OLO // HAIKU</span>
      <span>Fedora 45 AI Workstation Control Center</span>
    </div>
    <div class="deskbar-right">
      <span id="host-ips">IP: rilevo...</span>
      <span id="shared-path">/opt/ai-shared</span>
      <span id="clock">--:--:--</span>
    </div>
  </div>

  <div class="workspace">
    <!-- Finestra 1: Metriche Hardware in Tempo Reale -->
    <div class="haiku-win">
      <div class="haiku-tab-row"><div class="haiku-tab">Risorse Hardware &amp; Vulkan (Tempo Reale)</div></div>
      <div class="haiku-body">
        <div class="hw-grid" id="hw-grid">
          <div class="hw-card"><div class="hw-title">Caricamento telemetria...</div></div>
        </div>
      </div>
    </div>

    <!-- Finestra 2: Servizi Systemd, IP, Web UI e Console Web -->
    <div class="haiku-win">
      <div class="haiku-tab-row"><div class="haiku-tab">Servizi AI Esposti &amp; Stato Systemd Alive</div></div>
      <div class="haiku-body">
        <table>
          <thead>
            <tr>
              <th>Servizio</th>
              <th>Unit Systemd</th>
              <th>Stato Alive</th>
              <th>PID / RSS</th>
              <th>IP &amp; Porta</th>
              <th>Accesso &amp; Console Web</th>
            </tr>
          </thead>
          <tbody id="svc-tbody">
            <tr><td colspan="6">Interrogazione systemd in corso...</td></tr>
          </tbody>
        </table>
      </div>
    </div>

    <!-- Finestra 3: Console Web Live & Modelli in /opt/ai-shared -->
    <div class="split-bottom">
      <div class="haiku-win">
        <div class="haiku-tab-row">
          <div class="haiku-tab">Console Web Servizio: <span id="console-unit-label">fedora-ai-dashboard.service</span></div>
        </div>
        <div class="haiku-body">
          <div style="margin-bottom:8px; display:flex; justify-content:space-between; align-items:center;">
            <span class="mono" style="color:#444;">journalctl live output (aggiornamento 3s)</span>
            <button class="btn" onclick="refreshLogs()">Aggiorna Log</button>
          </div>
          <div class="console-box" id="console-box">Seleziona "Console Web" su un servizio per ispezionarne i log...</div>
        </div>
      </div>

      <div class="haiku-win">
        <div class="haiku-tab-row"><div class="haiku-tab">Modelli Condivisi (/opt/ai-shared)</div></div>
        <div class="haiku-body">
          <table>
            <thead><tr><th>Modello HF</th><th>Dimensione</th></tr></thead>
            <tbody id="models-tbody"><tr><td colspan="2">Scansione /opt/ai-shared...</td></tr></tbody>
          </table>
        </div>
      </div>
    </div>
  </div>

<script>
let selectedLogUnit = "fedora-ai-dashboard.service";
let selectedLogKind = "system";
let selectedLogUser = "root";

function updateClock() {
  document.getElementById("clock").textContent = new Date().toLocaleTimeString("it-IT");
}
setInterval(updateClock, 1000);
updateClock();

function selectConsole(unit, kind, user) {
  selectedLogUnit = unit;
  selectedLogKind = kind || "system";
  selectedLogUser = user || "root";
  document.getElementById("console-unit-label").textContent = unit;
  refreshLogs();
}

async function refreshLogs() {
  try {
    const q = new URLSearchParams({ unit: selectedLogUnit, kind: selectedLogKind, user: selectedLogUser });
    const res = await fetch("/api/logs?" + q.toString());
    const data = await res.json();
    const box = document.getElementById("console-box");
    box.textContent = data.logs || "(nessun output)";
    box.scrollTop = box.scrollHeight;
  } catch (e) {
    document.getElementById("console-box").textContent = "Errore lettura log: " + e;
  }
}

async function refreshMetrics() {
  try {
    const res = await fetch("/api/metrics");
    const m = await res.json();
    const grid = document.getElementById("hw-grid");
    let html = `
      <div class="hw-card">
        <div class="hw-title">CPU (${m.cpu.cores} Thread)</div>
        <div class="hw-val">${m.cpu.usage_pct}%</div>
        <div class="meter"><div class="meter-fill" style="width:${Math.min(100, m.cpu.usage_pct)}%"></div></div>
        <div class="hw-sub">Load avg: ${m.cpu.load.join(" / ")}</div>
      </div>
      <div class="hw-card">
        <div class="hw-title">RAM Sistema</div>
        <div class="hw-val">${m.ram.used_gb} / ${m.ram.total_gb} GB</div>
        <div class="meter"><div class="meter-fill" style="width:${Math.min(100, m.ram.usage_pct)}%"></div></div>
        <div class="hw-sub">Disponibile: ${m.ram.avail_gb} GB (${m.ram.usage_pct}%)</div>
      </div>
    `;
    for (const g of m.gpus) {
      const vpct = g.vram_total_mb > 0 ? Math.round((g.vram_used_mb / g.vram_total_mb) * 100) : 0;
      html += `
        <div class="hw-card">
          <div class="hw-title">${g.name} [${g.backend}]</div>
          <div class="hw-val">Carico ${g.util_pct}% | VRAM ${(g.vram_used_mb/1024).toFixed(1)}/${(g.vram_total_mb/1024).toFixed(1)} GB</div>
          <div class="meter"><div class="meter-fill" style="width:${Math.min(100, Math.max(g.util_pct, vpct))}%"></div></div>
          <div class="hw-sub">Device ID: ${g.id}</div>
        </div>
      `;
    }
    for (const d of m.disks) {
      html += `
        <div class="hw-card">
          <div class="hw-title">${d.label}</div>
          <div class="hw-val">${d.used_gb} / ${d.total_gb} GB</div>
          <div class="meter"><div class="meter-fill" style="width:${Math.min(100, d.usage_pct)}%"></div></div>
          <div class="hw-sub">Liberi: ${d.free_gb} GB (${d.usage_pct}%)</div>
        </div>
      `;
    }
    grid.innerHTML = html;

    const mt = document.getElementById("models-tbody");
    if (m.models && m.models.length > 0) {
      mt.innerHTML = m.models.map(x => `<tr><td class="mono">${x.name}</td><td>${x.size_gb} GB</td></tr>`).join("");
    } else {
      mt.innerHTML = `<tr><td colspan="2">Nessun modello rilevato in /opt/ai-shared/huggingface/hub</td></tr>`;
    }
  } catch (e) {}
}

async function refreshServices() {
  try {
    const res = await fetch("/api/services");
    const data = await res.json();
    document.getElementById("host-ips").textContent = "IP: " + data.ips.join(" | ");
    const tbody = document.getElementById("svc-tbody");
    tbody.innerHTML = data.services.map(s => {
      const badge = s.alive
        ? `<span class="pill pill-alive">ALIVE (${s.active}/${s.sub})</span>`
        : `<span class="pill pill-dead">DOWN (${s.active}/${s.sub})</span>`;
      const endpoint = s.port !== "-" ? `${s.ip}:${s.port}` : "sessione utente";
      const openBtn = s.url
        ? `<a class="btn" href="${s.url}" target="_blank" rel="noopener">Apri Web UI</a>`
        : "";
      return `
        <tr>
          <td><strong>${s.name}</strong></td>
          <td class="mono">${s.unit}</td>
          <td>${badge}</td>
          <td class="mono">PID ${s.pid} / ${s.mem_mb} MB</td>
          <td class="mono">${endpoint}</td>
          <td>
            ${openBtn}
            <button class="btn" onclick="selectConsole('${s.unit}', '${s.kind}', '${s.user || "root"}')">Console Web</button>
          </td>
        </tr>
      `;
    }).join("");
  } catch (e) {}
}

refreshMetrics();
refreshServices();
refreshLogs();
setInterval(refreshMetrics, 3000);
setInterval(refreshServices, 4000);
setInterval(refreshLogs, 4000);
</script>
</body>
</html>
"""

class DashboardHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        return

    def _send_json(self, payload, code=200):
        raw = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        parsed = urlparse(self.path)
        if parsed.path in ("/", "/index.html"):
            raw = HTML_PAGE.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)
        elif parsed.path == "/api/metrics":
            self._send_json({
                "cpu": get_cpu_metrics(),
                "ram": get_ram_metrics(),
                "disks": get_disk_metrics(),
                "gpus": get_gpu_metrics(),
                "models": get_shared_models(),
            })
        elif parsed.path == "/api/services":
            self._send_json(get_services_status())
        elif parsed.path == "/api/logs":
            qs = parse_qs(parsed.query)
            unit = qs.get("unit", ["fedora-ai-dashboard.service"])[0]
            kind = qs.get("kind", ["system"])[0]
            user = qs.get("user", ["root"])[0]
            self._send_json({"unit": unit, "logs": get_service_logs(unit, kind=kind, user_name=user)})
        else:
            self._send_json({"error": "Not found"}, 404)

def main():
    cfg = load_stack_conf()
    bind = os.environ.get("DASHBOARD_BIND", "0.0.0.0")
    port = int(os.environ.get("DASHBOARD_PORT", cfg.get("DASHBOARD_PORT", "9001")))
    srv = ThreadingHTTPServer((bind, port), DashboardHandler)
    print(f"Olo/Haiku AI Dashboard attiva su http://{bind}:{port}")
    srv.serve_forever()

if __name__ == "__main__":
    main()
PYEOF

    chmod +x "${DASHBOARD_DIR}/server.py"
    chown -R "root:${AI_GROUP}" "$DASHBOARD_DIR"

    cat > /etc/systemd/system/fedora-ai-dashboard.service <<EOF
[Unit]
Description=Fedora AI Workstation Web Dashboard (Olo/Haiku Style)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
Group=${AI_GROUP}
WorkingDirectory=${DASHBOARD_DIR}
EnvironmentFile=-${COMMON_ENV}
Environment="DASHBOARD_BIND=${DASHBOARD_BIND}"
Environment="DASHBOARD_PORT=${DASHBOARD_PORT}"
ExecStart=/usr/bin/python3 ${DASHBOARD_DIR}/server.py
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

    apply_selinux_bin_context "${DASHBOARD_DIR}/server.py"
    open_firewall_port "$DASHBOARD_PORT"
    systemctl daemon-reload
    systemctl enable --now fedora-ai-dashboard.service
    local ip_now
    ip_now=$(hostname -I 2>/dev/null | awk '{print $1}')
    log_ok "Dashboard Olo/Haiku attiva (no-auth): http://127.0.0.1:${DASHBOARD_PORT} | http://${ip_now:-127.0.0.1}:${DASHBOARD_PORT}"
}

remove_dashboard() {
    require_root
    systemctl stop fedora-ai-dashboard.service 2>/dev/null || true
    systemctl disable fedora-ai-dashboard.service 2>/dev/null || true
    rm -f /etc/systemd/system/fedora-ai-dashboard.service
    close_firewall_port "$DASHBOARD_PORT"
    if [[ "$PURGE_DATA" -eq 1 ]]; then
        rm -rf "$DASHBOARD_DIR"
    fi
    systemctl daemon-reload
    log_ok "Web Dashboard rimossa."
}

test_dashboard() {
    systemctl is-active --quiet fedora-ai-dashboard.service && echo "[OK] fedora-ai-dashboard.service attivo" || echo "[FAIL] fedora-ai-dashboard.service non attivo"
    if curl -fsS -m 5 "http://127.0.0.1:${DASHBOARD_PORT}/api/services" >/dev/null 2>&1; then
        echo "[OK] Dashboard API & UI raggiungibili su http://127.0.0.1:${DASHBOARD_PORT}"
    else
        echo "[WARN] Dashboard porta ${DASHBOARD_PORT} non risponde"
    fi
}

customize_dashboard() {
    read -r -p "Porta Web Dashboard [${DASHBOARD_PORT}]: " v; DASHBOARD_PORT="${v:-$DASHBOARD_PORT}"
    read -r -p "Bind IP Dashboard [${DASHBOARD_BIND}]: " v; DASHBOARD_BIND="${v:-$DASHBOARD_BIND}"
    save_config
    ensure_base_stack
    if [[ -f /etc/systemd/system/fedora-ai-dashboard.service ]]; then
        install_dashboard
    fi
}

# ==============================================================================
# 0B. OLO DESKTOP & SERVIZI UTENTE SYSTEMD
# ==============================================================================
install_olo() {
    require_root
    local target_u="${OLO_TARGET_USER:-${SUDO_USER:-root}}"
    local target_home
    target_home=$(getent passwd "$target_u" | cut -d: -f6)
    [[ -z "$target_home" ]] && { log_err "Home non trovata per l'utente '$target_u'."; return 1; }

    log_info "Preparazione Olo Desktop e servizi utente systemd per '${target_u}'..."
    dnf install -y git curl rust cargo wayland-devel libxkbcommon-devel mesa-vulkan-drivers vulkan-tools >/dev/null 2>&1 || true

    mkdir -p "$OLO_DIR" "${target_home}/.config/systemd/user"
    if [[ ! -d "${OLO_DIR}/.git" ]]; then
        git clone "$OLO_REPO" "$OLO_DIR" 2>/dev/null || true
    fi
    if [[ -f "${OLO_DIR}/Cargo.toml" ]] && command -v cargo >/dev/null 2>&1; then
        cargo build --release --manifest-path "${OLO_DIR}/Cargo.toml" 2>/dev/null || true
    fi

    local olo_bin=""
    for cand in "${OLO_DIR}/target/release/olo-desktop" "${OLO_DIR}/target/release/olo" /usr/local/bin/olo-desktop; do
        if [[ -x "$cand" ]]; then olo_bin="$cand"; break; fi
    done
    if [[ -n "$olo_bin" ]]; then
        ln -sf "$olo_bin" /usr/local/bin/olo-desktop
    fi

    for svc in $OLO_USER_SERVICES; do
        local unit_path="${target_home}/.config/systemd/user/${svc}"
        if [[ ! -f "$unit_path" ]]; then
            cat > "$unit_path" <<EOF
[Unit]
Description=Olo Desktop User Service (${svc})
After=graphical-session.target default.target

[Service]
Type=simple
ExecStart=/usr/bin/env bash -lc 'command -v olo-desktop >/dev/null 2>&1 && exec olo-desktop || sleep infinity'
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF
        fi
    done

    chown -R "${target_u}:$(id -gn "$target_u")" "${target_home}/.config/systemd/user" "$OLO_DIR" 2>/dev/null || true

    if [[ "$OLO_ENABLE_LINGER" -eq 1 ]] && command -v loginctl >/dev/null 2>&1; then
        loginctl enable-linger "$target_u" >/dev/null 2>&1 || true
    fi

    run_user_systemctl "$target_u" daemon-reload || true
    for svc in $OLO_USER_SERVICES; do
        run_user_systemctl "$target_u" enable --now "$svc" || log_warn "Impossibile avviare subito '$svc' per '$target_u'."
    done
    save_config
    log_ok "Olo Desktop e servizi utente (${OLO_USER_SERVICES}) configurati per '${target_u}'."
}

remove_olo() {
    require_root
    local target_u="${OLO_TARGET_USER:-${SUDO_USER:-root}}"
    local target_home
    target_home=$(getent passwd "$target_u" | cut -d: -f6)

    for svc in $OLO_USER_SERVICES; do
        run_user_systemctl "$target_u" stop "$svc" 2>/dev/null || true
        run_user_systemctl "$target_u" disable "$svc" 2>/dev/null || true
        if [[ -n "$target_home" ]]; then
            rm -f "${target_home}/.config/systemd/user/${svc}"
        fi
    done
    run_user_systemctl "$target_u" daemon-reload 2>/dev/null || true
    rm -f /usr/local/bin/olo-desktop

    if [[ "$PURGE_DATA" -eq 1 ]]; then
        rm -rf "$OLO_DIR"
        if [[ "$OLO_ENABLE_LINGER" -eq 1 ]] && command -v loginctl >/dev/null 2>&1; then
            loginctl disable-linger "$target_u" >/dev/null 2>&1 || true
        fi
    fi
    log_ok "Olo Desktop e servizi utente rimossi per '${target_u}'."
}

test_olo() {
    local target_u="${OLO_TARGET_USER:-${SUDO_USER:-root}}"
    echo "Utente Olo configurato: ${target_u}"
    if command -v olo-desktop >/dev/null 2>&1; then
        echo "[OK] Binario olo-desktop: $(command -v olo-desktop)"
    else
        echo "[WARN] Binario olo-desktop non trovato nel PATH"
    fi
    for svc in $OLO_USER_SERVICES; do
        if run_user_systemctl "$target_u" is-active --quiet "$svc" 2>/dev/null; then
            echo "[OK] Servizio utente --user '${svc}' attivo per ${target_u}"
        else
            echo "[WARN] Servizio utente --user '${svc}' non attivo o sessione utente assente per ${target_u}"
        fi
    done
}

customize_olo() {
    read -r -p "Utente sessione Olo [${OLO_TARGET_USER}]: " v; OLO_TARGET_USER="${v:-$OLO_TARGET_USER}"
    read -r -p "Repository Olo Desktop [${OLO_REPO}]: " v; OLO_REPO="${v:-$OLO_REPO}"
    read -r -p "Directory Olo Desktop [${OLO_DIR}]: " v; OLO_DIR="${v:-$OLO_DIR}"
    read -r -p "Servizi utente systemd [${OLO_USER_SERVICES}]: " v; OLO_USER_SERVICES="${v:-$OLO_USER_SERVICES}"
    read -r -p "Abilita loginctl linger (1=si, 0=no) [${OLO_ENABLE_LINGER}]: " v; OLO_ENABLE_LINGER="${v:-$OLO_ENABLE_LINGER}"
    save_config
    log_ok "Configurazione Olo Desktop salvata."
}

# ==============================================================================
# 1. UNSLOTH STUDIO
# ==============================================================================
install_unsloth() {
    require_root
    ensure_base_stack
    log_info "Installazione Unsloth Studio in ${UNSLOTH_DIR}..."
    systemctl stop unsloth-studio.service 2>/dev/null || true
    mkdir -p "${UNSLOTH_DIR}/app" "${UNSLOTH_DIR}/studio-data"
    rm -rf "${UNSLOTH_DIR}/app"/*
    git clone "$UNSLOTH_REPO" "${UNSLOTH_DIR}/app"
    chown -R "${AI_USER}:${AI_GROUP}" "$UNSLOTH_DIR"
    chmod -R 2775 "${UNSLOTH_DIR}/studio-data"

    sudo -u "$AI_USER" env \
        UNSLOTH_STUDIO_HOME="${UNSLOTH_DIR}/studio-data" \
        HF_HOME="/opt/ai-shared/huggingface" \
        HF_HUB_CACHE="/opt/ai-shared/huggingface/hub" \
        bash -c "cd '${UNSLOTH_DIR}/app' && ./install.sh --local"

    local unsloth_bin
    unsloth_bin=$(find "${UNSLOTH_DIR}/studio-data" -maxdepth 4 -type f -name "unsloth" -executable | head -n 1 || true)
    [[ -z "$unsloth_bin" ]] && { log_err "Eseguibile unsloth non trovato."; return 1; }

    cat > /etc/systemd/system/unsloth-studio.service <<EOF
[Unit]
Description=Unsloth Studio Web UI
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${AI_USER}
Group=${AI_GROUP}
UMask=0002
WorkingDirectory=${UNSLOTH_DIR}/studio-data
EnvironmentFile=${COMMON_ENV}
ExecStart=${unsloth_bin} studio -H ${HOST_IP_BIND} -p ${UNSLOTH_PORT}
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

    apply_selinux_bin_context "${UNSLOTH_DIR}/studio-data/.*/bin(/.*)?"
    open_firewall_port "$UNSLOTH_PORT"
    systemctl daemon-reload
    systemctl enable --now unsloth-studio.service
    log_ok "Unsloth Studio attivo su porta ${UNSLOTH_PORT}."
}

remove_unsloth() {
    require_root
    systemctl stop unsloth-studio.service 2>/dev/null || true
    systemctl disable unsloth-studio.service 2>/dev/null || true
    rm -f /etc/systemd/system/unsloth-studio.service
    close_firewall_port "$UNSLOTH_PORT"
    [[ "$PURGE_DATA" -eq 1 ]] && rm -rf "$UNSLOTH_DIR"
    systemctl daemon-reload
    log_ok "Unsloth Studio rimosso."
}

test_unsloth() {
    systemctl is-active --quiet unsloth-studio.service && echo "[OK] Servizio unsloth-studio attivo" || echo "[FAIL] unsloth-studio non attivo"
    curl -fsS -m 5 "http://127.0.0.1:${UNSLOTH_PORT}/" >/dev/null && echo "[OK] HTTP porta ${UNSLOTH_PORT} raggiungibile" || echo "[WARN] Porta ${UNSLOTH_PORT} non risponde"
}

customize_unsloth() {
    read -r -p "Porta Unsloth Studio [${UNSLOTH_PORT}]: " v; UNSLOTH_PORT="${v:-$UNSLOTH_PORT}"
    read -r -p "Password Unsloth Studio [${UNSLOTH_PASS}]: " v; UNSLOTH_PASS="${v:-$UNSLOTH_PASS}"
    save_config
    [[ -f /etc/systemd/system/unsloth-studio.service ]] && install_unsloth
}

# ==============================================================================
# 2. COLIBRI (Vulkan Multi-GPU)
# ==============================================================================
install_colibri() {
    require_root
    ensure_base_stack
    log_info "Installazione Colibri su Vulkan in ${COLIBRI_DIR}..."
    systemctl stop colibri.service 2>/dev/null || true
    mkdir -p "${COLIBRI_DIR}/app" "${COLIBRI_DIR}/venv"
    rm -rf "${COLIBRI_DIR}/app"/*
    git clone "$COLIBRI_REPO" "${COLIBRI_DIR}/app"
    chown -R "${AI_USER}:${AI_GROUP}" "$COLIBRI_DIR"

    sudo -u "$AI_USER" bash -c "
        cd '${COLIBRI_DIR}/app/c' && ./setup.sh
        python3 -m venv '${COLIBRI_DIR}/venv'
        '${COLIBRI_DIR}/venv/bin/pip' install --upgrade pip huggingface_hub safetensors numpy >/dev/null
    "
    ln -sf "${COLIBRI_DIR}/app/c/coli" /usr/local/bin/coli

    cat > /usr/local/bin/colibri-service-runner <<EOF
#!/usr/bin/env bash
set -euo pipefail
source "${COMMON_ENV}"
export COLIBRI_VULKAN_GPUS="${VULKAN_GPU_LIST}"
export VK_VISIBLE_DEVICES="${VULKAN_GPU_LIST}"
export GGML_VK_VISIBLE_DEVICES="${VULKAN_GPU_LIST}"
export GGML_VULKAN_DEVICE="${VULKAN_GPU_LIST}"
exec "${COLIBRI_DIR}/app/c/coli" serve --host "${HOST_IP_BIND}" --port "${COLIBRI_PORT}"
EOF
    chmod +x /usr/local/bin/colibri-service-runner

    cat > /etc/systemd/system/colibri.service <<EOF
[Unit]
Description=Colibri Inference Engine Server (Vulkan)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${AI_USER}
Group=${AI_GROUP}
UMask=0002
WorkingDirectory=${COLIBRI_DIR}/app
EnvironmentFile=${COMMON_ENV}
Environment="PATH=${COLIBRI_DIR}/venv/bin:/usr/local/bin:/usr/bin:/bin"
ExecStart=/usr/local/bin/colibri-service-runner
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

    apply_selinux_bin_context "${COLIBRI_DIR}/app/c/coli"
    apply_selinux_bin_context "${COLIBRI_DIR}/venv/bin(/.*)?"
    open_firewall_port "$COLIBRI_PORT"
    systemctl daemon-reload
    systemctl enable colibri.service
    if [[ -d "$COLIBRI_MODEL_PATH" ]]; then
        systemctl restart colibri.service || true
    else
        log_warn "Modello non trovato in ${COLIBRI_MODEL_PATH}: imposta COLIBRI_MODEL_PATH e avvia colibri.service."
    fi
    log_ok "Colibri configurato su porta ${COLIBRI_PORT} (GPU Vulkan: ${VULKAN_GPU_LIST})."
}

remove_colibri() {
    require_root
    systemctl stop colibri.service 2>/dev/null || true
    systemctl disable colibri.service 2>/dev/null || true
    rm -f /etc/systemd/system/colibri.service /usr/local/bin/colibri-service-runner /usr/local/bin/coli
    close_firewall_port "$COLIBRI_PORT"
    [[ "$PURGE_DATA" -eq 1 ]] && rm -rf "$COLIBRI_DIR"
    systemctl daemon-reload
    log_ok "Colibri rimosso."
}

test_colibri() {
    systemctl is-enabled --quiet colibri.service && echo "[OK] Servizio colibri abilitato" || echo "[FAIL] colibri non abilitato"
    systemctl is-active --quiet colibri.service && echo "[OK] Servizio colibri attivo" || echo "[WARN] colibri fermo (verifica modello in ${COLIBRI_MODEL_PATH})"
    command -v coli >/dev/null 2>&1 && echo "[OK] Binario /usr/local/bin/coli presente" || echo "[FAIL] coli mancante"
}

customize_colibri() {
    read -r -p "Porta Colibri [${COLIBRI_PORT}]: " v; COLIBRI_PORT="${v:-$COLIBRI_PORT}"
    read -r -p "Percorso modello [${COLIBRI_MODEL_PATH}]: " v; COLIBRI_MODEL_PATH="${v:-$COLIBRI_MODEL_PATH}"
    read -r -p "Indici GPU Vulkan 0..N [${VULKAN_GPU_LIST}]: " v; VULKAN_GPU_LIST="${v:-$VULKAN_GPU_LIST}"
    save_config
    ensure_base_stack
    [[ -f /etc/systemd/system/colibri.service ]] && install_colibri
}

# ==============================================================================
# 3. APACHE TIKA
# ==============================================================================
install_tika() {
    require_root
    log_info "Installazione Apache Tika v${TIKA_VERSION}..."
    dnf install -y java-21-openjdk-headless curl >/dev/null
    mkdir -p "$TIKA_DIR" "$TIKA_STATE_DIR"
    local jar_path="${TIKA_DIR}/tika-server.jar"
    [[ ! -f "$jar_path" ]] && curl -fSL -o "$jar_path" "https://archive.apache.org/dist/tika/${TIKA_VERSION}/tika-server-standard-${TIKA_VERSION}.jar"
    id "tika" >/dev/null 2>&1 || useradd -r -s /sbin/nologin -d "$TIKA_STATE_DIR" tika
    chown -R tika:tika "$TIKA_DIR" "$TIKA_STATE_DIR"

    cat > /etc/systemd/system/tika-service.service <<EOF
[Unit]
Description=Apache Tika Full-Text Extraction Service
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=tika
Group=tika
ExecStart=/usr/bin/java -jar ${jar_path} -h ${TIKA_BIND} -p ${TIKA_PORT}
ExecStop=/bin/kill -15 \$MAINPID
StandardOutput=append:${TIKA_STATE_DIR}/tika.log
StandardError=append:${TIKA_STATE_DIR}/tika.log
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

    apply_selinux_bin_context "${TIKA_DIR}(/.*)?"
    open_firewall_port "$TIKA_PORT"
    systemctl daemon-reload
    systemctl enable --now tika-service.service
    log_ok "Apache Tika attivo su http://${TIKA_BIND}:${TIKA_PORT}."
}

remove_tika() {
    require_root
    systemctl stop tika-service.service 2>/dev/null || true
    systemctl disable tika-service.service 2>/dev/null || true
    rm -f /etc/systemd/system/tika-service.service
    close_firewall_port "$TIKA_PORT"
    [[ "$PURGE_DATA" -eq 1 ]] && rm -rf "$TIKA_DIR" "$TIKA_STATE_DIR"
    systemctl daemon-reload
    log_ok "Apache Tika rimosso."
}

test_tika() {
    systemctl is-active --quiet tika-service.service && echo "[OK] tika-service attivo" || echo "[FAIL] tika-service non attivo"
    local code
    code=$(curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:${TIKA_PORT}/" || echo "000")
    echo "HTTP status porta ${TIKA_PORT}: ${code}"
}

customize_tika() {
    read -r -p "Porta Tika [${TIKA_PORT}]: " v; TIKA_PORT="${v:-$TIKA_PORT}"
    read -r -p "Bind IP Tika [${TIKA_BIND}]: " v; TIKA_BIND="${v:-$TIKA_BIND}"
    read -r -p "Versione Tika [${TIKA_VERSION}]: " v; TIKA_VERSION="${v:-$TIKA_VERSION}"
    save_config
    [[ -f /etc/systemd/system/tika-service.service ]] && install_tika
}

# ==============================================================================
# 4. CLAUDE CODE CLI
# ==============================================================================
install_claude() {
    require_root
    log_info "Installazione Claude Code CLI..."
    dnf install -y git gh curl wget tar xz mc btop sshpass glibc-langpack-it kbd >/dev/null
    local node_base="/usr/local/node-${CLAUDE_NODE_VER}-linux-x64"
    if [[ ! -d "$node_base" ]]; then
        curl -fsSL "https://nodejs.org/dist/${CLAUDE_NODE_VER}/node-${CLAUDE_NODE_VER}-linux-x64.tar.xz" -o /tmp/node.tar.xz
        tar -xJf /tmp/node.tar.xz -C /usr/local
        rm -f /tmp/node.tar.xz
    fi
    ln -sfn "$node_base" /usr/local/node
    export PATH="/usr/local/node/bin:${CLAUDE_PREFIX}/bin:${PATH}"
    mkdir -p "$CLAUDE_PREFIX"
    npm config set prefix "$CLAUDE_PREFIX" >/dev/null 2>&1 || true
    [[ -x "${CLAUDE_PREFIX}/bin/claude" ]] || npm install -g @anthropic-ai/claude-code --loglevel=error
    ln -sfn "${CLAUDE_PREFIX}/bin/claude" /usr/local/bin/claude

    local u home_dir
    while IFS=: read -r u _ _ _ _ home_dir _; do
        [[ "$u" == "nobody" || -z "$home_dir" || ! -d "$home_dir" ]] && continue
        mkdir -p "${home_dir}/.claude"
        cat > "${home_dir}/.claude/settings.json" <<JSONEOF
{
  "env": {
    "ANTHROPIC_BASE_URL": "${CLAUDE_BASE_URL}",
    "ANTHROPIC_AUTH_TOKEN": "${CLAUDE_AUTH_TOKEN}",
    "ANTHROPIC_API_KEY": "",
    "ANTHROPIC_MODEL": "${CLAUDE_MODEL}",
    "CLAUDE_CODE_ATTRIBUTION_HEADER": "0",
    "CLAUDE_CODE_ENABLE_TELEMETRY": "0"
  },
  "permissions": { "defaultMode": "auto" },
  "autoUpdates": false
}
JSONEOF
        chown -R "${u}:${u}" "${home_dir}/.claude" 2>/dev/null || true
    done < /etc/passwd

    cat > /etc/profile.d/unsloth-llm.sh <<EOF
#!/bin/sh
export ANTHROPIC_BASE_URL="${CLAUDE_BASE_URL}"
export ANTHROPIC_AUTH_TOKEN="${CLAUDE_AUTH_TOKEN}"
export ANTHROPIC_API_KEY=""
export ANTHROPIC_MODEL="${CLAUDE_MODEL}"
export CLAUDE_CODE_ATTRIBUTION_HEADER=0
export CLAUDE_CODE_ENABLE_TELEMETRY=0
export PATH="\${PATH}:/usr/local/node/bin:${CLAUDE_PREFIX}/bin"
EOF
    chmod 644 /etc/profile.d/unsloth-llm.sh

    cat > /usr/local/bin/claude-unsloth <<EOF
#!/usr/bin/env bash
export ANTHROPIC_BASE_URL="${CLAUDE_BASE_URL}"
export ANTHROPIC_AUTH_TOKEN="${CLAUDE_AUTH_TOKEN}"
export ANTHROPIC_API_KEY=""
export ANTHROPIC_MODEL="${CLAUDE_MODEL}"
export CLAUDE_CODE_ATTRIBUTION_HEADER=0
exec claude "\$@"
EOF
    chmod +x /usr/local/bin/claude-unsloth
    log_ok "Claude Code configurato su ${CLAUDE_BASE_URL}."
}

remove_claude() {
    require_root
    rm -f /usr/local/bin/claude /usr/local/bin/claude-unsloth /etc/profile.d/unsloth-llm.sh /usr/local/node
    [[ "$PURGE_DATA" -eq 1 ]] && rm -rf "$CLAUDE_PREFIX" "/usr/local/node-${CLAUDE_NODE_VER}-linux-x64"
    log_ok "Claude Code CLI rimosso."
}

test_claude() {
    command -v claude >/dev/null 2>&1 && echo "[OK] claude -> $(command -v claude)" || echo "[FAIL] claude non trovato"
    command -v claude-unsloth >/dev/null 2>&1 && echo "[OK] wrapper claude-unsloth presente" || echo "[WARN] wrapper mancante"
}

customize_claude() {
    read -r -p "Base URL endpoint [${CLAUDE_BASE_URL}]: " v; CLAUDE_BASE_URL="${v:-$CLAUDE_BASE_URL}"
    read -r -p "Model ID [${CLAUDE_MODEL}]: " v; CLAUDE_MODEL="${v:-$CLAUDE_MODEL}"
    read -r -p "Auth Token [${CLAUDE_AUTH_TOKEN}]: " v; CLAUDE_AUTH_TOKEN="${v:-$CLAUDE_AUTH_TOKEN}"
    save_config
    [[ -x /usr/local/bin/claude ]] && install_claude
}

# ==============================================================================
# 5. QDRANT
# ==============================================================================
install_qdrant() {
    require_root
    log_info "Installazione Qdrant in ${QDRANT_DIR}..."
    mkdir -p "${QDRANT_DIR}/config" "${QDRANT_DIR}/data"
    local url
    url=$(curl -fsSL https://api.github.com/repos/qdrant/qdrant/releases/latest | grep "browser_download_url" | grep "x86_64-unknown-linux-gnu.tar.gz" | cut -d '"' -f 4 | head -n 1 || true)
    [[ -z "$url" ]] && { log_err "Impossibile recuperare URL Qdrant."; return 1; }
    curl -fSL "$url" -o /tmp/qdrant.tar.gz
    tar -xzf /tmp/qdrant.tar.gz -C "$QDRANT_DIR"
    rm -f /tmp/qdrant.tar.gz
    chmod +x "${QDRANT_DIR}/qdrant"

    cat > "${QDRANT_DIR}/config/config.yaml" <<EOF
storage:
  storage_path: ${QDRANT_DIR}/data
service:
  http_port: ${QDRANT_HTTP_PORT}
  grpc_port: ${QDRANT_GRPC_PORT}
EOF

    local run_u="${SUDO_USER:-root}"
    chown -R "${run_u}:${run_u}" "$QDRANT_DIR"

    cat > /etc/systemd/system/qdrant.service <<EOF
[Unit]
Description=Qdrant Vector Database Native Binary
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${run_u}
WorkingDirectory=${QDRANT_DIR}
ExecStart=${QDRANT_DIR}/qdrant --config-path ${QDRANT_DIR}/config/config.yaml
Restart=always
RestartSec=5
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

    apply_selinux_bin_context "${QDRANT_DIR}/qdrant"
    open_firewall_port "$QDRANT_HTTP_PORT"
    open_firewall_port "$QDRANT_GRPC_PORT"
    systemctl daemon-reload
    systemctl enable --now qdrant.service
    log_ok "Qdrant attivo su porta HTTP ${QDRANT_HTTP_PORT}."
}

remove_qdrant() {
    require_root
    systemctl stop qdrant.service 2>/dev/null || true
    systemctl disable qdrant.service 2>/dev/null || true
    rm -f /etc/systemd/system/qdrant.service
    close_firewall_port "$QDRANT_HTTP_PORT"
    close_firewall_port "$QDRANT_GRPC_PORT"
    [[ "$PURGE_DATA" -eq 1 ]] && rm -rf "$QDRANT_DIR"
    systemctl daemon-reload
    log_ok "Qdrant rimosso."
}

test_qdrant() {
    systemctl is-active --quiet qdrant.service && echo "[OK] qdrant.service attivo" || echo "[FAIL] qdrant.service non attivo"
    curl -fsS -m 5 "http://127.0.0.1:${QDRANT_HTTP_PORT}/" >/dev/null && echo "[OK] HTTP ${QDRANT_HTTP_PORT} raggiungibile" || echo "[WARN] Porta ${QDRANT_HTTP_PORT} non risponde"
}

customize_qdrant() {
    read -r -p "Porta HTTP Qdrant [${QDRANT_HTTP_PORT}]: " v; QDRANT_HTTP_PORT="${v:-$QDRANT_HTTP_PORT}"
    read -r -p "Porta gRPC Qdrant [${QDRANT_GRPC_PORT}]: " v; QDRANT_GRPC_PORT="${v:-$QDRANT_GRPC_PORT}"
    save_config
    [[ -f /etc/systemd/system/qdrant.service ]] && install_qdrant
}

# ==============================================================================
# 6. SEARXNG
# ==============================================================================
install_searxng() {
    require_root
    log_info "Installazione SearXNG..."
    dnf install -y python3 python3-devel python3-pip python3-babel git gcc \
        libxslt-devel zlib-ng-compat-devel libffi-devel openssl-devel openssl valkey >/dev/null || \
    dnf install -y python3 python3-devel python3-pip python3-babel git gcc \
        libxslt-devel zlib-devel libffi-devel openssl-devel openssl valkey >/dev/null

    id "searxng" >/dev/null 2>&1 || useradd --shell /sbin/nologin --system --home-dir "$SEARXNG_DIR" searxng
    mkdir -p "$SEARXNG_DIR" "$SEARXNG_CONF_DIR"
    chown -R searxng:searxng "$SEARXNG_DIR" "$SEARXNG_CONF_DIR"

    su -s /bin/bash searxng -c "
        set -e
        SRC_DIR='${SEARXNG_DIR}/searxng-src'
        VENV_DIR='${SEARXNG_DIR}/searx-pyenv'
        if [[ ! -d \"\$SRC_DIR\" ]]; then
            git clone https://github.com/searxng/searxng.git \"\$SRC_DIR\"
        else
            git -C \"\$SRC_DIR\" pull
        fi
        [[ -d \"\$VENV_DIR\" ]] || python3 -m venv \"\$VENV_DIR\"
        source \"\$VENV_DIR/bin/activate\"
        pip install -U --quiet pip setuptools wheel pyyaml msgspec typing-extensions pybind11
        cd \"\$SRC_DIR\"
        pip install --use-pep517 --no-build-isolation -e .
    "

    local secret_key
    secret_key=$(openssl rand -hex 32)
    cat > "${SEARXNG_CONF_DIR}/settings.yml" <<EOF
use_default_settings: true
general:
  debug: false
  instance_name: "SearXNG"
search:
  safe_search: 2
  autocomplete: 'duckduckgo'
  formats:
    - html
server:
  secret_key: "${secret_key}"
  limiter: true
  image_proxy: true
  port: ${SEARXNG_PORT}
  bind_address: "${SEARXNG_BIND}"
valkey:
  url: valkey://localhost:6379/0
EOF
    chown -R searxng:searxng "$SEARXNG_CONF_DIR"

    cat > /etc/systemd/system/searxng.service <<EOF
[Unit]
Description=SearXNG Metasearch Engine
After=network-online.target valkey.service
Wants=network-online.target

[Service]
Type=simple
User=searxng
Group=searxng
WorkingDirectory=${SEARXNG_DIR}/searxng-src
Environment="SEARXNG_SETTINGS_PATH=${SEARXNG_CONF_DIR}/settings.yml"
ExecStart=${SEARXNG_DIR}/searx-pyenv/bin/python searx/webapp.py
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

    apply_selinux_bin_context "${SEARXNG_DIR}/searx-pyenv/bin(/.*)?"
    systemctl enable --now valkey.service 2>/dev/null || true
    systemctl daemon-reload
    systemctl enable --now searxng.service
    log_ok "SearXNG attivo su http://${SEARXNG_BIND}:${SEARXNG_PORT}."
}

remove_searxng() {
    require_root
    systemctl stop searxng.service 2>/dev/null || true
    systemctl disable searxng.service 2>/dev/null || true
    rm -f /etc/systemd/system/searxng.service
    [[ "$PURGE_DATA" -eq 1 ]] && rm -rf "$SEARXNG_DIR" "$SEARXNG_CONF_DIR"
    systemctl daemon-reload
    log_ok "SearXNG rimosso."
}

test_searxng() {
    systemctl is-active --quiet searxng.service && echo "[OK] searxng.service attivo" || echo "[FAIL] searxng.service non attivo"
    curl -fsS -m 5 "http://${SEARXNG_BIND}:${SEARXNG_PORT}/" >/dev/null && echo "[OK] HTTP ${SEARXNG_PORT} raggiungibile" || echo "[WARN] Porta ${SEARXNG_PORT} non risponde"
}

customize_searxng() {
    read -r -p "Porta SearXNG [${SEARXNG_PORT}]: " v; SEARXNG_PORT="${v:-$SEARXNG_PORT}"
    read -r -p "Bind SearXNG [${SEARXNG_BIND}]: " v; SEARXNG_BIND="${v:-$SEARXNG_BIND}"
    save_config
    [[ -f /etc/systemd/system/searxng.service ]] && install_searxng
}

# ==============================================================================
# 7. SURREALDB
# ==============================================================================
install_surrealdb() {
    require_root
    log_info "Installazione SurrealDB in ${SURREAL_DIR}..."
    mkdir -p "${SURREAL_DIR}/data" "${SURREAL_DIR}/bin"
    curl -sSf https://install.surrealdb.com | sh

    local found=""
    for cand in /usr/local/bin/surreal "${HOME}/.surrealdb/surreal" /root/.surrealdb/surreal; do
        [[ -f "$cand" ]] && { found="$cand"; break; }
    done
    [[ -z "$found" ]] && found=$(find / -name "surreal" -type f 2>/dev/null | grep -E '(\.surrealdb|bin/surreal)' | head -n 1 || true)
    [[ -z "$found" ]] && { log_err "Binario surreal non trovato."; return 1; }

    cp "$found" "${SURREAL_DIR}/bin/surreal"
    chmod +x "${SURREAL_DIR}/bin/surreal"

    cat > /etc/systemd/system/surrealdb.service <<EOF
[Unit]
Description=SurrealDB Server (Home in ${SURREAL_DIR})
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=${SURREAL_DIR}
ExecStart=${SURREAL_DIR}/bin/surreal start --log info --user ${SURREAL_USER} --pass ${SURREAL_PASS} --bind 127.0.0.1:${SURREAL_PORT} surrealkv://${SURREAL_DIR}/data/surreal.db
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

    apply_selinux_bin_context "${SURREAL_DIR}/bin(/.*)?"
    systemctl daemon-reload
    systemctl enable --now surrealdb.service
    log_ok "SurrealDB attivo su http://127.0.0.1:${SURREAL_PORT}."
}

remove_surrealdb() {
    require_root
    systemctl stop surrealdb.service 2>/dev/null || true
    systemctl disable surrealdb.service 2>/dev/null || true
    rm -f /etc/systemd/system/surrealdb.service
    [[ "$PURGE_DATA" -eq 1 ]] && rm -rf "$SURREAL_DIR"
    systemctl daemon-reload
    log_ok "SurrealDB rimosso."
}

test_surrealdb() {
    systemctl is-active --quiet surrealdb.service && echo "[OK] surrealdb.service attivo" || echo "[FAIL] surrealdb.service non attivo"
    curl -fsS -m 5 "http://127.0.0.1:${SURREAL_PORT}/health" >/dev/null && echo "[OK] Healthcheck porta ${SURREAL_PORT} OK" || echo "[WARN] Porta ${SURREAL_PORT} non risponde"
}

customize_surrealdb() {
    read -r -p "Porta SurrealDB [${SURREAL_PORT}]: " v; SURREAL_PORT="${v:-$SURREAL_PORT}"
    read -r -p "Utente root SurrealDB [${SURREAL_USER}]: " v; SURREAL_USER="${v:-$SURREAL_USER}"
    read -r -p "Password root SurrealDB [${SURREAL_PASS}]: " v; SURREAL_PASS="${v:-$SURREAL_PASS}"
    save_config
    [[ -f /etc/systemd/system/surrealdb.service ]] && install_surrealdb
}

# ==============================================================================
# 8. DIFY
# ==============================================================================
install_dify() {
    require_root
    log_info "Installazione Dify in ${DIFY_DIR}..."
    if ! command -v docker >/dev/null 2>&1; then
        dnf install -y docker docker-compose-plugin python3-pyyaml >/dev/null || \
        dnf install -y moby-engine docker-compose python3-pyyaml >/dev/null
    fi
    systemctl enable --now docker >/dev/null 2>&1 || true

    if [[ -d "$DIFY_DIR" ]]; then
        (cd "$DIFY_DIR" && docker compose down -v --remove-orphans >/dev/null 2>&1 || true)
        rm -rf "$DIFY_DIR"
    fi
    mkdir -p "$DIFY_DIR"
    curl -fsSL https://raw.githubusercontent.com/langgenius/dify/main/docker/docker-compose.yaml -o "${DIFY_DIR}/docker-compose.yml"
    curl -fsSL https://raw.githubusercontent.com/langgenius/dify/main/docker/.env.example -o "${DIFY_DIR}/.env"

    if grep -q "^EXPOSE_NGINX_PORT=" "${DIFY_DIR}/.env"; then
        sed -i "s/^EXPOSE_NGINX_PORT=.*/EXPOSE_NGINX_PORT=${DIFY_PORT}/" "${DIFY_DIR}/.env"
    else
        echo "EXPOSE_NGINX_PORT=${DIFY_PORT}" >> "${DIFY_DIR}/.env"
    fi

    python3 -c "
import yaml
p = '${DIFY_DIR}/docker-compose.yml'
with open(p, 'r') as f:
    d = yaml.safe_load(f)
for svc in ['api', 'worker']:
    if svc in d.get('services', {}):
        eh = d['services'][svc].setdefault('extra_hosts', [])
        if 'host.docker.internal:host-gateway' not in eh:
            eh.append('host.docker.internal:host-gateway')
with open(p, 'w') as f:
    yaml.safe_dump(d, f, sort_keys=False)
"
    open_firewall_port "$DIFY_PORT"
    (cd "$DIFY_DIR" && docker compose up -d)
    log_ok "Dify avviato su http://127.0.0.1:${DIFY_PORT}."
}

remove_dify() {
    require_root
    if [[ -d "$DIFY_DIR" ]]; then
        if [[ "$PURGE_DATA" -eq 1 ]]; then
            (cd "$DIFY_DIR" && docker compose down -v --remove-orphans >/dev/null 2>&1 || true)
            rm -rf "$DIFY_DIR"
        else
            (cd "$DIFY_DIR" && docker compose down --remove-orphans >/dev/null 2>&1 || true)
        fi
    fi
    close_firewall_port "$DIFY_PORT"
    log_ok "Dify rimosso."
}

test_dify() {
    command -v docker >/dev/null 2>&1 && docker ps --filter "name=dify" --format "table {{.Names}}\t{{.Status}}" || echo "[WARN] Docker non disponibile"
    curl -fsS -m 5 "http://127.0.0.1:${DIFY_PORT}/" >/dev/null && echo "[OK] Dify web porta ${DIFY_PORT} raggiungibile" || echo "[WARN] Porta ${DIFY_PORT} non risponde"
}

customize_dify() {
    read -r -p "Porta Web Dify [${DIFY_PORT}]: " v; DIFY_PORT="${v:-$DIFY_PORT}"
    read -r -p "Porta LLM locale per Dify [${DIFY_LOCAL_LLM_PORT}]: " v; DIFY_LOCAL_LLM_PORT="${v:-$DIFY_LOCAL_LLM_PORT}"
    save_config
    [[ -d "$DIFY_DIR" ]] && install_dify
}

# ==============================================================================
# 9. STABLE DIFFUSION WEBUI FORGE
# ==============================================================================
install_forge() {
    require_root
    log_info "Installazione Stable Diffusion WebUI Forge in ${FORGE_DIR}..."
    systemctl stop homelab-ai-forge.service 2>/dev/null || true
    dnf install -y wget git mesa-libGL glib2 bc curl psmisc gperftools-libs python3 >/dev/null
    if ! command -v uv >/dev/null 2>&1; then
        curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="/usr/local/bin" sh >/dev/null
    fi
    id "forge" >/dev/null 2>&1 || useradd -r -m -s /sbin/nologin forge
    mkdir -p "$FORGE_DIR" "${FORGE_DIR}/models/Stable-diffusion"
    chown -R forge:forge "$FORGE_DIR" /home/forge

    if [[ ! -d "${FORGE_DIR}/.git" ]]; then
        su -s /bin/bash forge -c "git clone -q https://github.com/lllyasviel/stable-diffusion-webui-forge.git '${FORGE_DIR}'"
    fi
    su -s /bin/bash forge -c "
        cd '${FORGE_DIR}'
        [[ -d venv ]] || uv venv --python 3.10.14 venv
        venv/bin/python -m ensurepip --upgrade >/dev/null 2>&1 || true
        venv/bin/python -m pip install --disable-pip-version-check -q --upgrade pip 'setuptools<70' wheel
        venv/bin/pip install --disable-pip-version-check -q -r requirements_versions.txt
        venv/bin/pip install --disable-pip-version-check -q 'numpy==1.26.4' triton joblib
    "

    cat > /etc/systemd/system/homelab-ai-forge.service <<EOF
[Unit]
Description=Stable Diffusion WebUI Forge (Fedora AI Stack)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=forge
WorkingDirectory=${FORGE_DIR}
Environment="PYTHON=${FORGE_DIR}/venv/bin/python"
Environment="PIP_NO_BUILD_ISOLATION=1"
ExecStart=/bin/bash ${FORGE_DIR}/webui.sh --api --listen --port ${FORGE_PORT} --skip-install
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

    apply_selinux_bin_context "${FORGE_DIR}/venv/bin(/.*)?"
    open_firewall_port "$FORGE_PORT"
    systemctl daemon-reload
    systemctl enable --now homelab-ai-forge.service
    log_ok "Forge avviato su porta ${FORGE_PORT}."
}

remove_forge() {
    require_root
    systemctl stop homelab-ai-forge.service 2>/dev/null || true
    systemctl disable homelab-ai-forge.service 2>/dev/null || true
    rm -f /etc/systemd/system/homelab-ai-forge.service
    close_firewall_port "$FORGE_PORT"
    [[ "$PURGE_DATA" -eq 1 ]] && rm -rf "$FORGE_DIR"
    systemctl daemon-reload
    log_ok "Forge rimosso."
}

test_forge() {
    systemctl is-active --quiet homelab-ai-forge.service && echo "[OK] homelab-ai-forge attivo" || echo "[FAIL] homelab-ai-forge non attivo"
    curl -fsS -m 5 "http://127.0.0.1:${FORGE_PORT}/sdapi/v1/sd-models" >/dev/null && echo "[OK] API Forge porta ${FORGE_PORT} attiva" || echo "[WARN] API Forge non ancora pronta"
}

customize_forge() {
    read -r -p "Porta WebUI Forge [${FORGE_PORT}]: " v; FORGE_PORT="${v:-$FORGE_PORT}"
    save_config
    [[ -f /etc/systemd/system/homelab-ai-forge.service ]] && install_forge
}

# --- Verifica servizi utente systemd ---
verify_user_systemd_services() {
    echo ""
    echo "======================================================================"
    echo " VERIFICA SERVIZI UTENTE SYSTEMD (systemctl --user)"
    echo "======================================================================"
    local checked_users=()
    for u in "${OLO_TARGET_USER:-}" "${SUDO_USER:-}" "$AI_USER"; do
        [[ -z "$u" ]] && continue
        id "$u" >/dev/null 2>&1 || continue
        if [[ ! " ${checked_users[*]:-} " =~ " ${u} " ]]; then
            checked_users+=("$u")
        fi
    done

    for u in "${checked_users[@]}"; do
        local u_home linger_val uid
        u_home=$(getent passwd "$u" | cut -d: -f6)
        uid=$(id -u "$u")
        linger_val=$(loginctl show-user "$u" -p Linger --value 2>/dev/null || echo "N/A")
        echo ">>> Utente: ${u} (UID=${uid}, Linger=${linger_val})"

        local found_units=()
        if [[ -d "${u_home}/.config/systemd/user" ]]; then
            while IFS= read -r -d '' f; do
                found_units+=("$(basename "$f")")
            done < <(find "${u_home}/.config/systemd/user" -maxdepth 1 -type f -name "*.service" -print0 2>/dev/null || true)
        fi
        for extra_svc in $OLO_USER_SERVICES; do
            [[ -z "$extra_svc" ]] && continue
            if [[ ! " ${found_units[*]:-} " =~ " ${extra_svc} " ]]; then
                found_units+=("$extra_svc")
            fi
        done

        if [[ "${#found_units[@]}" -eq 0 ]]; then
            echo "  [INFO] Nessuna unit utente trovata in ${u_home}/.config/systemd/user"
            continue
        fi

        for unit in "${found_units[@]}"; do
            if [[ -S "/run/user/${uid}/bus" ]]; then
                local st en
                st=$(sudo -u "$u" env XDG_RUNTIME_DIR="/run/user/${uid}" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${uid}/bus" systemctl --user is-active "$unit" 2>/dev/null || echo "inactive")
                en=$(sudo -u "$u" env XDG_RUNTIME_DIR="/run/user/${uid}" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${uid}/bus" systemctl --user is-enabled "$unit" 2>/dev/null || echo "unknown")
                echo "  - ${unit}: active=${st}, enabled=${en}"
            else
                echo "  - ${unit}: [WARN] sessione utente /run/user/${uid}/bus non attiva"
            fi
        done
    done
}

# --- Dispatch azioni ---
run_program_action() {
    local prog="$1"
    local act="$2"
    case "$prog" in
        dashboard|olo|unsloth|colibri|tika|claude|qdrant|searxng|surrealdb|dify|forge)
            "${act}_${prog}"
            ;;
        all)
            for p in "${PROGRAMS[@]}"; do
                echo "--- [$act] $p ---"
                "${act}_${p}"
            done
            ;;
        *) log_err "Programma sconosciuto: $prog"; exit 1 ;;
    esac
}

verify_stack() {
    detect_hw_sw
    echo ""
    echo "======================================================================"
    echo " VERIFICA SERVIZI & COMPONENTI"
    echo "======================================================================"
    for p in "${PROGRAMS[@]}"; do
        echo ">>> $p"
        "test_${p}" || true
    done
    verify_user_systemd_services
}

# --- Menu TUI ---
has_tui_backend() {
    [[ -t 0 && -t 1 ]] && command -v whiptail >/dev/null 2>&1
}

program_menu_tui() {
    local prog="$1"
    if has_tui_backend; then
        while true; do
            local choice
            choice=$(whiptail --title "Fedora AI Stack - ${prog^^}" \
                --menu "Seleziona un'azione per ${prog}:" 15 64 5 \
                "install"   "Installa ${prog} e configura il servizio" \
                "remove"    "Rimuove ${prog} e il servizio associato" \
                "test"      "Esegue il test di funzionamento di ${prog}" \
                "customize" "Personalizza porte, percorsi e parametri di ${prog}" \
                "back"      "Torna al menu principale" 3>&1 1>&2 2>&3) || break
            case "$choice" in
                install|remove|test|customize)
                    clear
                    run_program_action "$prog" "$choice"
                    echo ""
                    read -r -p "Premi Invio per continuare..." _
                    ;;
                back) break ;;
            esac
        done
    else
        while true; do
            echo ""
            echo "=== Menu ${prog^^} ==="
            echo "1) Install"
            echo "2) Remove"
            echo "3) Test"
            echo "4) Customize"
            echo "5) Indietro"
            read -r -p "Scelta [1-5]: " c
            case "$c" in
                1) run_program_action "$prog" "install" ;;
                2) run_program_action "$prog" "remove" ;;
                3) run_program_action "$prog" "test" ;;
                4) run_program_action "$prog" "customize" ;;
                5) break ;;
                *) log_warn "Scelta non valida." ;;
            esac
        done
    fi
}

main_tui() {
    require_root
    load_config
    if has_tui_backend; then
        while true; do
            local sel
            sel=$(whiptail --title "Fedora 45 AI Stack + Olo Desktop v${SCRIPT_VERSION}" \
                --menu "Scegli un programma o un'azione globale:" 22 72 14 \
                "hw_verify" "Rileva HW/SW, servizi systemd e user units" \
                "dashboard" "Web Dashboard Olo/Haiku (no-auth - porta ${DASHBOARD_PORT})" \
                "olo"       "Olo Desktop & Servizi Utente systemd (--user)" \
                "unsloth"   "Unsloth Studio (porta ${UNSLOTH_PORT})" \
                "colibri"   "Colibri Inference Engine Vulkan (porta ${COLIBRI_PORT})" \
                "tika"      "Apache Tika Document Parser (porta ${TIKA_PORT})" \
                "claude"    "Claude Code CLI + endpoint locale" \
                "qdrant"    "Qdrant Vector DB (porte ${QDRANT_HTTP_PORT}/${QDRANT_GRPC_PORT})" \
                "searxng"   "SearXNG Metasearch Engine (porta ${SEARXNG_PORT})" \
                "surrealdb" "SurrealDB Multi-Model DB (porta ${SURREAL_PORT})" \
                "dify"      "Dify AI Workflow Platform (porta ${DIFY_PORT})" \
                "forge"     "Stable Diffusion WebUI Forge (porta ${FORGE_PORT})" \
                "exit"      "Esci" 3>&1 1>&2 2>&3) || break
            case "$sel" in
                hw_verify)
                    clear
                    verify_stack
                    echo ""
                    read -r -p "Premi Invio per continuare..." _
                    ;;
                dashboard|olo|unsloth|colibri|tika|claude|qdrant|searxng|surrealdb|dify|forge)
                    program_menu_tui "$sel"
                    ;;
                exit) break ;;
            esac
        done
    else
        while true; do
            echo ""
            echo "=== Fedora 45 AI Stack TUI ==="
            echo "0) Rileva HW/SW e Verifica Tutto"
            local idx=1
            for p in "${PROGRAMS[@]}"; do
                echo "${idx}) ${p}"
                idx=$((idx + 1))
            done
            echo "q) Esci"
            read -r -p "Selezione: " ans
            if [[ "$ans" == "q" ]]; then break; fi
            if [[ "$ans" == "0" ]]; then verify_stack; continue; fi
            if [[ "$ans" =~ ^[0-9]+$ && "$ans" -ge 1 && "$ans" -le "${#PROGRAMS[@]}" ]]; then
                program_menu_tui "${PROGRAMS[$((ans - 1))]}"
            fi
        done
    fi
}

show_help() {
    cat <<EOF
Fedora 45 AI Stack & Olo Desktop Manager v${SCRIPT_VERSION}

Uso:
  sudo ./fedora-ai-stack.sh [COMANDO] [PROGRAMMA] [OPZIONI]

Comandi:
  tui                     Avvia l'installer TUI interattivo (default senza argomenti)
  install [PROGRAMMA]     Installa il programma indicato o 'all' (default: all)
  remove  [PROGRAMMA]     Rimuove servizio e unità del programma indicato o 'all'
  verify  [PROGRAMMA]     Rileva HW/SW, verifica stato/porte e servizi utente systemd
  help, -h, --help        Mostra questo messaggio di aiuto

Programmi disponibili:
  all, dashboard, olo, unsloth, colibri, tika, claude, qdrant, searxng, surrealdb, dify, forge

Opzioni:
  --purge                 Con 'remove', elimina anche directory dati/repository/venv
  --subnet CIDR           Sottorete firewalld consentita (default: ${LAN_SUBNET})

Ogni menu TUI di programma espone: Install, Remove, Test, Customize.
Dashboard Web Olo/Haiku (senza autenticazione): http://<IP>:${DASHBOARD_PORT}
EOF
}

# --- Parsing argomenti CLI ---
if [[ "$#" -eq 0 ]]; then
    main_tui
    exit 0
fi

case "$1" in
    help|-h|--help)
        show_help
        exit 0
        ;;
    tui|install|remove|verify|check|doctor)
        ACTION="$1"
        [[ "$ACTION" == "check" || "$ACTION" == "doctor" ]] && ACTION="verify"
        shift
        ;;
    *)
        log_err "Comando non riconosciuto: $1"
        show_help
        exit 1
        ;;
esac

if [[ "$#" -gt 0 && ! "$1" =~ ^-- ]]; then
    TARGET_PROG="$1"
    shift
fi

while [[ "$#" -gt 0 ]]; do
    case "$1" in
        --purge)
            PURGE_DATA=1
            shift
            ;;
        --subnet)
            LAN_SUBNET="${2:-$LAN_SUBNET}"
            shift 2
            ;;
        *)
            log_warn "Opzione ignorata: $1"
            shift
            ;;
    esac
done

load_config

case "$ACTION" in
    tui)
        main_tui
        ;;
    install)
        require_root
        run_program_action "$TARGET_PROG" "install"
        ;;
    remove)
        require_root
        run_program_action "$TARGET_PROG" "remove"
        ;;
    verify)
        if [[ "$TARGET_PROG" == "all" ]]; then
            verify_stack
        else
            detect_hw_sw
            echo ""
            "test_${TARGET_PROG}"
            [[ "$TARGET_PROG" == "olo" ]] && verify_user_systemd_services
        fi
        ;;
esac
