#!/usr/bin/env bash
# ==============================================================================
# fedora-ai-stack.sh
# Workstation AI Installer Fedora 45
# Componenti: Unsloth Studio, Colibri, Apache Tika, Claude Code, Qdrant,
#             SearXNG, SurrealDB, Dify, Stable Diffusion WebUI Forge
# ==============================================================================
set -euo pipefail

SCRIPT_VERSION="1.0.0"
CONFIG_DIR="/etc/fedora-ai-stack"
STATE_CONF="${CONFIG_DIR}/stack.conf"
COMMON_ENV="/opt/ai-shared/ai-common.env"
LOG_DIR="/var/log/fedora-ai-stack"
mkdir -p "$CONFIG_DIR" "$LOG_DIR"

# --- Configurazione predefinita (personalizzabile via Customize o stack.conf) ---
AI_USER="${AI_USER:-aiuser}"
AI_GROUP="${AI_GROUP:-aigroup}"
LAN_SUBNET="${LAN_SUBNET:-192.168.1.0/24}"
HOST_IP_BIND="${HOST_IP_BIND:-0.0.0.0}"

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

PROGRAMS=(unsloth colibri tika claude qdrant searxng surrealdb dify forge)

# --- Logging e colori ---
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
    chmod 600 "$STATE_CONF"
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
    echo " RILEVAMENTO HARDWARE & SOFTWARE (FEDORA 45 AI STACK)"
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
    for tool in dnf git curl java node npm python3 uv docker podman vulkaninfo glslc; do
        if command -v "$tool" >/dev/null 2>&1; then
            echo "Tool %-10s : %s\n" "$tool" "$(command -v "$tool")"
        else
            echo "Tool %-10s : assente\n" "$tool"
        fi
    done
    echo "======================================================================"
}

# --- Firewalld & SELinux helpers ---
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

    mkdir -p /opt/ai-shared/huggingface/hub /opt/ai-shared/datasets
    chown -R "root:${AI_GROUP}" /opt/ai-shared
    chmod -R 2775 /opt/ai-shared

    if [[ -z "$VULKAN_GPU_LIST" ]]; then
        VULKAN_GPU_LIST=$(detect_vulkan_gpus)
    fi

    cat > "$COMMON_ENV" <<EOF
HF_HOME=/opt/ai-shared/huggingface
HF_HUB_CACHE=/opt/ai-shared/huggingface/hub
HF_DATASETS_CACHE=/opt/ai-shared/datasets
UNSLOTH_STUDIO_HOME=${UNSLOTH_DIR}/studio-data
UNSLOTH_STUDIO_PASSWORD=${UNSLOTH_PASS}
COLI_MODEL=${COLIBRI_MODEL_PATH}
COLIBRI_BACKEND=vulkan
COLIBRI_GPU_LIST=${VULKAN_GPU_LIST}
EOF
    chown "${AI_USER}:${AI_GROUP}" "$COMMON_ENV"
    chmod 640 "$COMMON_ENV"
    systemctl enable --now firewalld >/dev/null 2>&1 || true
    save_config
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
    if [[ -z "$unsloth_bin" ]]; then
        log_err "Eseguibile unsloth non trovato in ${UNSLOTH_DIR}/studio-data."
        return 1
    fi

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
    if [[ "$PURGE_DATA" -eq 1 ]]; then
        rm -rf "$UNSLOTH_DIR"
    fi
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
    if [[ -f /etc/systemd/system/unsloth-studio.service ]]; then
        install_unsloth
    fi
}

# ==============================================================================
# 2. COLIBRI (Vulkan Multi-GPU)
# ==============================================================================
install_colibri() {
    require_root
    ensure_base_stack
    log_info "Installazione e compilazione Colibri su Vulkan in ${COLIBRI_DIR}..."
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
    if [[ "$PURGE_DATA" -eq 1 ]]; then
        rm -rf "$COLIBRI_DIR"
    fi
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
    if [[ -f /etc/systemd/system/colibri.service ]]; then
        install_colibri
    fi
}

# ==============================================================================
# 3. APACHE TIKA (convertito da setup-tika.sh per Fedora 45)
# ==============================================================================
install_tika() {
    require_root
    log_info "Installazione Apache Tika v${TIKA_VERSION} su Fedora 45..."
    dnf install -y java-21-openjdk-headless curl >/dev/null
    mkdir -p "$TIKA_DIR" "$TIKA_STATE_DIR"

    local jar_path="${TIKA_DIR}/tika-server.jar"
    local tika_url="https://archive.apache.org/dist/tika/${TIKA_VERSION}/tika-server-standard-${TIKA_VERSION}.jar"
    if [[ ! -f "$jar_path" ]]; then
        curl -fSL -o "$jar_path" "$tika_url"
    fi

    if ! id "tika" >/dev/null 2>&1; then
        useradd -r -s /sbin/nologin -d "$TIKA_STATE_DIR" tika
    fi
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
    if [[ "$PURGE_DATA" -eq 1 ]]; then
        rm -rf "$TIKA_DIR" "$TIKA_STATE_DIR"
    fi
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
    if [[ -f /etc/systemd/system/tika-service.service ]]; then
        install_tika
    fi
}

# ==============================================================================
# 4. CLAUDE CODE CLI (convertito da setup-claude.sh per Fedora 45)
# ==============================================================================
install_claude() {
    require_root
    log_info "Installazione Claude Code CLI e configurazione ambiente su Fedora 45..."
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
    if [[ ! -x "${CLAUDE_PREFIX}/bin/claude" ]]; then
        npm install -g @anthropic-ai/claude-code --loglevel=error
    fi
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
    log_ok "Claude Code installato e configurato su ${CLAUDE_BASE_URL}."
}

remove_claude() {
    require_root
    rm -f /usr/local/bin/claude /usr/local/bin/claude-unsloth /etc/profile.d/unsloth-llm.sh /usr/local/node
    if [[ "$PURGE_DATA" -eq 1 ]]; then
        rm -rf "$CLAUDE_PREFIX" "/usr/local/node-${CLAUDE_NODE_VER}-linux-x64"
    fi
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
    if [[ -x /usr/local/bin/claude ]]; then
        install_claude
    fi
}

# ==============================================================================
# 5. QDRANT (convertito da setup_qdrant.sh per Fedora 45)
# ==============================================================================
install_qdrant() {
    require_root
    log_info "Installazione Qdrant in ${QDRANT_DIR}..."
    mkdir -p "${QDRANT_DIR}/config" "${QDRANT_DIR}/data"
    local url
    url=$(curl -fsSL https://api.github.com/repos/qdrant/qdrant/releases/latest | grep "browser_download_url" | grep "x86_64-unknown-linux-gnu.tar.gz" | cut -d '"' -f 4 | head -n 1 || true)
    [[ -z "$url" ]] && { log_err "Impossibile recuperare URL release Qdrant."; return 1; }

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
    if [[ "$PURGE_DATA" -eq 1 ]]; then
        rm -rf "$QDRANT_DIR"
    fi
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
    if [[ -f /etc/systemd/system/qdrant.service ]]; then
        install_qdrant
    fi
}

# ==============================================================================
# 6. SEARXNG (convertito da setup_searxng.sh per Fedora 45)
# ==============================================================================
install_searxng() {
    require_root
    log_info "Installazione SearXNG su Fedora 45..."
    dnf install -y python3 python3-devel python3-pip python3-babel git gcc \
        libxslt-devel zlib-ng-compat-devel libffi-devel openssl-devel openssl valkey >/dev/null || \
    dnf install -y python3 python3-devel python3-pip python3-babel git gcc \
        libxslt-devel zlib-devel libffi-devel openssl-devel openssl valkey >/dev/null

    if ! id "searxng" >/dev/null 2>&1; then
        useradd --shell /sbin/nologin --system --home-dir "$SEARXNG_DIR" \
            --comment "Privacy-respecting metasearch engine" searxng
    fi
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
    if [[ "$PURGE_DATA" -eq 1 ]]; then
        rm -rf "$SEARXNG_DIR" "$SEARXNG_CONF_DIR"
    fi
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
    if [[ -f /etc/systemd/system/searxng.service ]]; then
        install_searxng
    fi
}

# ==============================================================================
# 7. SURREALDB (convertito da setup_surrealdb.sh per Fedora 45)
# ==============================================================================
install_surrealdb() {
    require_root
    log_info "Installazione SurrealDB in ${SURREAL_DIR}..."
    mkdir -p "${SURREAL_DIR}/data" "${SURREAL_DIR}/bin"
    curl -sSf https://install.surrealdb.com | sh

    local found=""
    for cand in /usr/local/bin/surreal "${HOME}/.surrealdb/surreal" /root/.surrealdb/surreal; do
        if [[ -f "$cand" ]]; then found="$cand"; break; fi
    done
    if [[ -z "$found" ]]; then
        found=$(find / -name "surreal" -type f 2>/dev/null | grep -E '(\.surrealdb|bin/surreal)' | head -n 1 || true)
    fi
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
    if [[ "$PURGE_DATA" -eq 1 ]]; then
        rm -rf "$SURREAL_DIR"
    fi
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
    if [[ -f /etc/systemd/system/surrealdb.service ]]; then
        install_surrealdb
    fi
}

# ==============================================================================
# 8. DIFY (convertito da setup_dify.sh per Fedora 45)
# ==============================================================================
install_dify() {
    require_root
    log_info "Installazione Dify su Fedora 45 in ${DIFY_DIR}..."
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
    log_ok "Dify avviato su http://127.0.0.1:${DIFY_PORT} (LLM locale: http://host.docker.internal:${DIFY_LOCAL_LLM_PORT}/v1)."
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
    if [[ -d "$DIFY_DIR" ]]; then
        install_dify
    fi
}

# ==============================================================================
# 9. STABLE DIFFUSION WEBUI FORGE (convertito da setup-forge.sh per Fedora 45)
# ==============================================================================
install_forge() {
    require_root
    log_info "Installazione Stable Diffusion WebUI Forge in ${FORGE_DIR}..."
    systemctl stop homelab-ai-forge.service 2>/dev/null || true
    dnf install -y wget git mesa-libGL glib2 bc curl psmisc gperftools-libs python3 >/dev/null
    if ! command -v uv >/dev/null 2>&1; then
        curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="/usr/local/bin" sh >/dev/null
    fi
    if ! id "forge" >/dev/null 2>&1; then
        useradd -r -m -s /sbin/nologin forge
    fi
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
    log_ok "Forge avviato su porta ${FORGE_PORT} (inserisci i checkpoint .safetensors in ${FORGE_DIR}/models/Stable-diffusion)."
}

remove_forge() {
    require_root
    systemctl stop homelab-ai-forge.service 2>/dev/null || true
    systemctl disable homelab-ai-forge.service 2>/dev/null || true
    rm -f /etc/systemd/system/homelab-ai-forge.service
    close_firewall_port "$FORGE_PORT"
    if [[ "$PURGE_DATA" -eq 1 ]]; then
        rm -rf "$FORGE_DIR"
    fi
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
    if [[ -f /etc/systemd/system/homelab-ai-forge.service ]]; then
        install_forge
    fi
}

# --- Dispatch azioni per programma ---
run_program_action() {
    local prog="$1"
    local act="$2"
    case "$prog" in
        unsloth)   "${act}_unsloth" ;;
        colibri)   "${act}_colibri" ;;
        tika)      "${act}_tika" ;;
        claude)    "${act}_claude" ;;
        qdrant)    "${act}_qdrant" ;;
        searxng)   "${act}_searxng" ;;
        surrealdb) "${act}_surrealdb" ;;
        dify)      "${act}_dify" ;;
        forge)     "${act}_forge" ;;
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
}

# --- Menu TUI (whiptail/dialog con fallback bash) ---
has_tui_backend() {
    [[ -t 0 && -t 1 ]] && command -v whiptail >/dev/null 2>&1
}

program_menu_tui() {
    local prog="$1"
    if has_tui_backend; then
        while true; do
            local choice
            choice=$(whiptail --title "Fedora AI Stack - ${prog^^}" \
                --menu "Seleziona un'azione per ${prog}:" 15 62 5 \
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
            sel=$(whiptail --title "Fedora AI Stack v${SCRIPT_VERSION}" \
                --menu "Scegli un programma o un'azione globale:" 20 68 12 \
                "hw_verify" "Rileva HW/SW e verifica tutti i servizi" \
                "unsloth"   "Unsloth Studio (fine-tuning / UI - porta ${UNSLOTH_PORT})" \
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
                unsloth|colibri|tika|claude|qdrant|searxng|surrealdb|dify|forge)
                    program_menu_tui "$sel"
                    ;;
                exit) break ;;
            esac
        done
    else
        while true; do
            echo ""
            echo "=== Fedora AI Stack TUI ==="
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
            if [[ "$ans" =~ ^[1-9]$ && "$ans" -le "${#PROGRAMS[@]}" ]]; then
                program_menu_tui "${PROGRAMS[$((ans - 1))]}"
            fi
        done
    fi
}

show_help() {
    cat <<EOF
Fedora AI Stack Manager v${SCRIPT_VERSION} (Fedora 45)

Uso:
  sudo ./fedora-ai-stack.sh [COMANDO] [PROGRAMMA] [OPZIONI]

Comandi:
  tui                     Avvia l'installer TUI interattivo (default se senza argomenti)
  install [PROGRAMMA]     Installa il programma indicato o 'all' (default: all)
  remove  [PROGRAMMA]     Rimuove servizio e unità del programma indicato o 'all'
  verify  [PROGRAMMA]     Rileva HW/SW e verifica stato/porte del programma o 'all'
  help, -h, --help        Mostra questo messaggio di aiuto

Programmi disponibili:
  all, unsloth, colibri, tika, claude, qdrant, searxng, surrealdb, dify, forge

Opzioni:
  --purge                 Con 'remove', elimina anche directory dati/repository/venv
  --subnet CIDR           Sottorete firewalld consentita (default: ${LAN_SUBNET})

Ogni menu TUI di programma espone: Install, Remove, Test, Customize.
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
        fi
        ;;
esac
