#!/usr/bin/env bash
set -u

# ==============================================================================
# Proxmox VE — RAMDisk Orchestrator & Stack Telemetry Installer
# Nodo target: nettuno (CT 100..118)
# ==============================================================================

LXC_CONF_DIR="/etc/pve/lxc/"
EXPECTED_MP="mp0: /mnt/ramdisk,mp=/mnt/ramdisk"
SSHD_CONFIG="/etc/ssh/sshd_config"
SSH_CONNECT_TIMEOUT=5

ORCH_DIR="/opt/ramdisk-orchestrator"
ORCH_CFG="${ORCH_DIR}/config.json"
ORCH_APP="${ORCH_DIR}/app.py"
ORCH_SERVICE="/etc/systemd/system/ramdisk-orchestrator.service"
MOUNT_SCRIPT="/usr/local/bin/mount-ramdisk.sh"
INIT_SERVICE="/etc/systemd/system/ramdisk-init.service"
RESTORE_HOOK="/usr/local/bin/ramdisk-unsloth-restore.sh"
RESTORE_SERVICE="/etc/systemd/system/ramdisk-unsloth-restore.service"
ORIG_ENV_BACKUP="/var/backups/unsloth-configs/unsloth.env.orig"
INSTALL_LOG="/var/log/ramdisk-orchestrator-install.log"

DEFAULT_WEB_PORT="${WEB_PORT:-8192}"
DEFAULT_CTID="${TARGET_CTID:-107}"
DEFAULT_ENDPOINT="${ENDPOINT_URL:-http://192.168.1.217:8888/v1}"
DEFAULT_CONFIG_PATH_IN_CT="${CONFIG_PATH_IN_CT:-/opt/unsloth.env}"
DEFAULT_SERVICE_NAME="${SERVICE_NAME:-unsloth}"
DEFAULT_RAMDISK_MAX_GB="${RAMDISK_MAX_GB:-40}"
DEFAULT_GPU_VRAM_MAX_GB="${GPU_VRAM_MAX_GB:-16}"

DEBUG_MODE=0
ACTION="install"

for arg in "$@"; do
  case "$arg" in
    --debug|-d)
      DEBUG_MODE=1
      ;;
    --remove|-r|remove|uninstall)
      ACTION="remove"
      ;;
    --help|-h)
      ACTION="help"
      ;;
  esac
done

if [[ "$DEBUG_MODE" -eq 1 ]]; then
  mkdir -p "$(dirname "$INSTALL_LOG")"
  : > "$INSTALL_LOG"
  exec > >(tee -a "$INSTALL_LOG") 2>&1
  export PS4='+ [${BASH_SOURCE##*/}:${LINENO}] '
  set -x
fi

C_ABSENT='\033[1;31m'
C_RESTART='\033[38;5;208m'
C_PASSED='\033[1;32m'
C_TUI='\033[1;37m'
C_DEBUG='\033[0;90m'
C_STEP_MAIN='\033[1;37m'
C_STEP_SUB='\033[0;90m'
C_REP_MAIN='\033[1;37m'
C_REP_SUB='\033[0;90m'
C_REP_HL='\033[1;36m'
C_NC='\033[0m'

tui_banner() {
  echo -e "\n${C_TUI}================================================================================${C_NC}"
  echo -e "${C_TUI}  $1${C_NC}"
  echo -e "${C_TUI}================================================================================${C_NC}"
}

tui_line() { echo -e "${C_TUI}[SYS] $1${C_NC}"; }
step_main() { echo -e "${C_STEP_MAIN}[TASK] $1${C_NC}"; }
step_sub() { echo -e "${C_STEP_SUB}  -> $1${C_NC}"; }
dbg() { [[ "$DEBUG_MODE" -eq 1 ]] && echo -e "${C_DEBUG}[DEBUG] $1${C_NC}" || true; }
log_absent() { echo -e "${C_ABSENT}[MISSING] $1${C_NC}"; }
log_restart() { echo -e "${C_RESTART}[RELOAD] $1${C_NC}"; }
log_passed() { echo -e "${C_PASSED}[OK] $1${C_NC}"; }

if [[ "$ACTION" == "help" ]]; then
  tui_line "Uso: $0 [--debug] [--remove]"
  step_main "Parametri CLI"
  step_sub "(default) : Installa/aggiorna RAMDisk Orchestrator, unit systemd e configurazione stack"
  step_sub "--debug   : Abilita trace esteso (set -x) e salvataggio su ${INSTALL_LOG}"
  step_sub "--remove  : Rimuove servizi, hook, mountpoint LXC e tmpfs /mnt/ramdisk"
  exit 0
fi

if [[ "$(id -u)" -ne 0 ]]; then
  log_absent "Privilegi root richiesti sull'host Proxmox VE."
  exit 1
fi

wait_ct_running() {
  local ctid="$1"
  local max_wait="${2:-20}"
  local elapsed=0
  while [[ "$elapsed" -lt "$max_wait" ]]; do
    local st
    st="$(pct status "$ctid" 2>/dev/null | awk '{print $2}' || echo "")"
    if [[ "$st" == "running" ]]; then
      if pct exec "$ctid" -- true >/dev/null 2>&1; then
        return 0
      fi
    fi
    sleep 1
    elapsed=$((elapsed + 1))
  done
  return 1
}

ensure_ramdisk_init_unit() {
  step_main "Configurazione ${MOUNT_SCRIPT} e ${INIT_SERVICE}"

  cat > "$MOUNT_SCRIPT" <<'EOF'
#!/bin/bash
mkdir -p /mnt/ramdisk/models /mnt/ramdisk/workspace
chmod 775 /mnt/ramdisk /mnt/ramdisk/models /mnt/ramdisk/workspace
chown -R 100000:100000 /mnt/ramdisk/workspace
chmod -R 775 /mnt/ramdisk/models
EOF
  chmod 755 "$MOUNT_SCRIPT"
  step_sub "Script ${MOUNT_SCRIPT} allineato"

  cat > "$INIT_SERVICE" <<'EOF'
[Unit]
Description=Inizializza sottodirectory e permessi su /mnt/ramdisk
After=mnt-ramdisk.mount
RequiresMountsFor=/mnt/ramdisk

[Service]
Type=oneshot
ExecStart=/usr/local/bin/mount-ramdisk.sh

[Install]
WantedBy=multi-user.target
EOF
  chmod 644 "$INIT_SERVICE"
  step_sub "Unit ${INIT_SERVICE} allineata"

  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl enable ramdisk-init.service >/dev/null 2>&1 || true
  systemctl start ramdisk-init.service >/dev/null 2>&1 || "$MOUNT_SCRIPT"
  step_sub "Unit ramdisk-init.service abilitata ed eseguita"
}

ensure_host_ramdisk_mount() {
  local size_gb="${1:-${DEFAULT_RAMDISK_MAX_GB}}"
  local fstab_line="tmpfs /mnt/ramdisk tmpfs defaults,size=${size_gb}G,mode=0775 0 0"

  step_main "Configurazione mountpoint tmpfs /mnt/ramdisk in /etc/fstab"
  mkdir -p /mnt/ramdisk
  touch /etc/fstab

  if grep -Eq '^[^#]*[[:space:]]/mnt/ramdisk[[:space:]]' /etc/fstab; then
    sed -i -E "s|^[^#]*[[:space:]]/mnt/ramdisk[[:space:]].*|${fstab_line}|" /etc/fstab
    step_sub "Entry /mnt/ramdisk aggiornata in /etc/fstab (size=${size_gb}G)"
  else
    log_absent "Entry /mnt/ramdisk assente in /etc/fstab: inserimento tmpfs (${size_gb}G)"
    echo "$fstab_line" >> /etc/fstab
    step_sub "Entry /mnt/ramdisk aggiunta in /etc/fstab"
  fi

  systemctl daemon-reload >/dev/null 2>&1 || true

  local cur_fstype
  cur_fstype="$(findmnt -n -o FSTYPE /mnt/ramdisk 2>/dev/null | tail -n1 || true)"
  if [[ "$cur_fstype" != "tmpfs" ]]; then
    log_restart "Mount /mnt/ramdisk (tmpfs ${size_gb}G)..."
    mount -a >/dev/null 2>&1 || true
    cur_fstype="$(findmnt -n -o FSTYPE /mnt/ramdisk 2>/dev/null | tail -n1 || true)"
    if [[ "$cur_fstype" != "tmpfs" ]]; then
      mount -t tmpfs -o "defaults,size=${size_gb}G,mode=0775" tmpfs /mnt/ramdisk
    fi
  else
    mount -o "remount,size=${size_gb}G,mode=0775" /mnt/ramdisk >/dev/null 2>&1 || true
  fi

  cur_fstype="$(findmnt -n -o FSTYPE /mnt/ramdisk 2>/dev/null | tail -n1 || true)"
  if [[ "$cur_fstype" == "tmpfs" ]] && mountpoint -q /mnt/ramdisk; then
    chmod 0775 /mnt/ramdisk
    step_sub "Mountpoint attivo: fstype=${cur_fstype} ($(findmnt -n -o SOURCE,SIZE,AVAIL /mnt/ramdisk 2>/dev/null | tr -s ' ' | head -n1))"
    return 0
  else
    log_absent "Mountpoint /mnt/ramdisk non valido (fstype=${cur_fstype:-none})"
    return 1
  fi
}

remove_ramdisk_from_all_lxc() {
  tui_banner "RIMOZIONE BIND MOUNT /mnt/ramdisk DAI CONTAINER LXC"

  mapfile -t conf_files < <(find "$LXC_CONF_DIR" -maxdepth 1 -type f -name "*.conf" | sort -V)
  if [[ "${#conf_files[@]}" -eq 0 ]]; then
    log_absent "Nessun file .conf trovato in ${LXC_CONF_DIR}."
    return 0
  fi

  for conf_file in "${conf_files[@]}"; do
    local ctid hostname was_running
    ctid="$(basename "$conf_file" .conf)"
    hostname="$(awk -F': ' '/^hostname:/ {print $2}' "$conf_file" | tr -d '[:space:]')"
    [[ -z "$hostname" ]] && hostname="ct-$ctid"

    step_main "CT $ctid ($hostname) - Ispezione $conf_file"
    if grep -Eq '^mp[0-9]+:.*(/mnt/ramdisk)' "$conf_file"; then
      was_running=0
      if [[ "$(pct status "$ctid" 2>/dev/null | awk '{print $2}')" == "running" ]]; then
        was_running=1
        log_restart "Arresto CT $ctid ($hostname)..."
        pct shutdown "$ctid" --timeout 30 >/dev/null 2>&1 || pct stop "$ctid" >/dev/null 2>&1 || true
        sleep 2
      fi

      step_sub "Rimozione entry /mnt/ramdisk da $conf_file"
      sed -i -E '/^mp[0-9]+:.*(\/mnt\/ramdisk)/d' "$conf_file"

      if [[ "$was_running" -eq 1 ]]; then
        log_restart "Avvio CT $ctid ($hostname)..."
        pct start "$ctid" >/dev/null 2>&1 || true
        wait_ct_running "$ctid" 20 || true
        log_passed "CT $ctid ($hostname) riavviato senza /mnt/ramdisk."
      else
        log_passed "Bind mount /mnt/ramdisk rimosso da CT $ctid ($hostname) (stato: stopped)."
      fi
    else
      step_sub "Nessun bind mount /mnt/ramdisk presente"
    fi
  done
}

uninstall_orchestrator_and_ramdisk() {
  tui_banner "DISINSTALLAZIONE RAMDISK ORCHESTRATOR E PULIZIA HOST"

  for unit in ramdisk-orchestrator.service ramdisk-init.service ramdisk-unsloth-restore.service; do
    if systemctl list-unit-files | grep -q "^${unit}"; then
      log_restart "Arresto e disabilitazione ${unit}..."
      systemctl stop "$unit" >/dev/null 2>&1 || true
      systemctl disable "$unit" >/dev/null 2>&1 || true
    fi
  done

  step_main "Rimozione unit systemd, script e directory orchestrator"
  rm -f "$ORCH_SERVICE" "$INIT_SERVICE" "$MOUNT_SCRIPT" "$RESTORE_SERVICE" "$RESTORE_HOOK"
  systemctl daemon-reload >/dev/null 2>&1 || true

  if [[ -d "$ORCH_DIR" ]]; then
    rm -rf "$ORCH_DIR"
    step_sub "Rimossa directory $ORCH_DIR"
  fi

  remove_ramdisk_from_all_lxc

  if mountpoint -q /mnt/ramdisk 2>/dev/null; then
    umount /mnt/ramdisk >/dev/null 2>&1 || umount -l /mnt/ramdisk >/dev/null 2>&1 || true
    step_sub "Smontato /mnt/ramdisk sull'host"
  fi

  if grep -Eq '[[:space:]]/mnt/ramdisk[[:space:]]' /etc/fstab 2>/dev/null; then
    sed -i -E '/[[:space:]]\/mnt\/ramdisk[[:space:]]/d' /etc/fstab
    systemctl daemon-reload >/dev/null 2>&1 || true
    step_sub "Rimossa entry /mnt/ramdisk da /etc/fstab"
  fi

  log_passed "Disinstallazione completata."
  exit 0
}

if [[ "$ACTION" == "remove" ]]; then
  uninstall_orchestrator_and_ramdisk
fi

ensure_boot_restore_hook() {
  step_main "Configurazione hook ripristino Unsloth al boot dell'host"
  mkdir -p "$(dirname "$ORIG_ENV_BACKUP")" "$(dirname "$RESTORE_HOOK")"

  cat > "$RESTORE_HOOK" <<'EOF'
#!/usr/bin/env bash
set -u

CFG_FILE="/opt/ramdisk-orchestrator/config.json"
ORIG_BACKUP="/var/backups/unsloth-configs/unsloth.env.orig"
RD_MODELS="/mnt/ramdisk/models"

[ -f "$CFG_FILE" ] || exit 0

if ! findmnt -n -o FSTYPE /mnt/ramdisk 2>/dev/null | grep -q "^tmpfs$"; then
  mount -a >/dev/null 2>&1 || mount -t tmpfs -o defaults,size=40G,mode=0775 tmpfs /mnt/ramdisk >/dev/null 2>&1 || true
fi
/usr/local/bin/mount-ramdisk.sh >/dev/null 2>&1 || mkdir -p /mnt/ramdisk/models /mnt/ramdisk/workspace /mnt/ramdisk/config

CTID="$(python3 -c "import json; d=json.load(open('${CFG_FILE}')); print(d.get('unsloth',{}).get('ctid','107'))" 2>/dev/null || echo "107")"
ENV_PATH="$(python3 -c "import json; d=json.load(open('${CFG_FILE}')); print(d.get('unsloth',{}).get('config_path_in_ct','/opt/unsloth.env'))" 2>/dev/null || echo "/opt/unsloth.env")"
SVC_NAME="$(python3 -c "import json; d=json.load(open('${CFG_FILE}')); print(d.get('unsloth',{}).get('service_name','unsloth'))" 2>/dev/null || echo "unsloth")"

if [ -d "$RD_MODELS" ]; then
  find "$RD_MODELS" -mindepth 1 -maxdepth 3 \( -name "models--*" -o -iname "*.gguf" -o -iname "*.safetensors" \) -exec rm -rf {} + 2>/dev/null || true
fi

if pct status "$CTID" 2>/dev/null | grep -q "running"; then
  if [ -f "$ORIG_BACKUP" ]; then
    pct push "$CTID" "$ORIG_BACKUP" "$ENV_PATH" >/dev/null 2>&1 || true
  else
    pct exec "$CTID" -- bash -c "
      [ -f '${ENV_PATH}' ] || exit 0
      grep -vE '^(HF_HUB_CACHE|RAMDISK_ACTIVE|RAMDISK_MODELS|RAMDISK_ROLE_FOLDERS)=' '${ENV_PATH}' > '${ENV_PATH}.tmp' || true
      { cat '${ENV_PATH}.tmp'; echo 'HF_HUB_CACHE=/opt/unsloth_data/huggingface/hub'; echo 'RAMDISK_ACTIVE=0'; } > '${ENV_PATH}'
      rm -f '${ENV_PATH}.tmp'
    " >/dev/null 2>&1 || true
  fi
  pct exec "$CTID" -- bash -c "(systemctl restart '${SVC_NAME}' 2>/dev/null || service '${SVC_NAME}' restart 2>/dev/null || true)" >/dev/null 2>&1 || true
fi
EOF
  chmod 755 "$RESTORE_HOOK"

  cat > "$RESTORE_SERVICE" <<EOF
[Unit]
Description=Restore Original Unsloth Config and Clear Volatile RAMDisk on Proxmox Boot
After=local-fs.target mnt-ramdisk.mount ramdisk-init.service
Before=ramdisk-orchestrator.service

[Service]
Type=oneshot
ExecStart=${RESTORE_HOOK}

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl enable ramdisk-unsloth-restore.service >/dev/null 2>&1 || true
  step_sub "Unit ${RESTORE_SERVICE} abilitata"
}

ensure_orchestrator_files() {
  step_main "Deployment RAMDisk Orchestrator & Stack Telemetry (${ORCH_DIR})"
  mkdir -p "$ORCH_DIR" /var/backups/unsloth-configs

  if [[ ! -f "$ORCH_CFG" ]]; then
    log_absent "Configurazione $ORCH_CFG non trovata: inizializzazione default."
    local gen_token
    if command -v openssl >/dev/null 2>&1; then
      gen_token="$(openssl rand -hex 24)"
    else
      gen_token="PVE-RDK-$(date +%s)-$$"
    fi
    [[ -n "${WEB_TOKEN:-}" ]] && gen_token="$WEB_TOKEN"

    cat > "$ORCH_CFG" <<EOF
{
  "listen_host": "0.0.0.0",
  "listen_port": ${DEFAULT_WEB_PORT},
  "web_token": "${gen_token}",
  "ramdisk_models_dir": "/mnt/ramdisk/models",
  "ramdisk_workspace_dir": "/mnt/ramdisk/workspace",
  "ramdisk_config_dir": "/mnt/ramdisk/config",
  "projects_ctid": "106",
  "backup_dir": "/var/backups/unsloth-configs",
  "max_backups": 10,
  "ramdisk_max_gb": ${DEFAULT_RAMDISK_MAX_GB},
  "gpu_vram_max_gb": ${DEFAULT_GPU_VRAM_MAX_GB},
  "unsloth": {
    "transport": "pct",
    "ctid": "${DEFAULT_CTID}",
    "endpoint_url": "${DEFAULT_ENDPOINT}",
    "api_token": "",
    "config_path_in_ct": "${DEFAULT_CONFIG_PATH_IN_CT}",
    "service_name": "${DEFAULT_SERVICE_NAME}",
    "hf_cache_host_path": "/rpool/data/subvol-${DEFAULT_CTID}-disk-0/opt/unsloth_data/huggingface/hub",
    "ssh_user": "root",
    "ssh_host": "",
    "ssh_port": 22,
    "ssh_password": ""
  },
  "stack_containers": {}
}
EOF
    chmod 600 "$ORCH_CFG"
    step_sub "Creato $ORCH_CFG"
  fi

  local cfg_rd_gb
  cfg_rd_gb="$(python3 -c "import json; d=json.load(open('${ORCH_CFG}')); print(d.get('ramdisk_max_gb', ${DEFAULT_RAMDISK_MAX_GB}))" 2>/dev/null || echo "${DEFAULT_RAMDISK_MAX_GB}")"
  ensure_host_ramdisk_mount "$cfg_rd_gb" || exit 1
  ensure_ramdisk_init_unit
  mkdir -p /mnt/ramdisk/config

  local tmp_app
  tmp_app="$(mktemp)"
  cat > "$tmp_app" <<'PYEOF'
#!/usr/bin/env python3
import glob
import http.server
import json
import os
import re
import shlex
import shutil
import socketserver
import stat as stat_mod
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path
from urllib.parse import urlparse

CONFIG_PATH = Path("/opt/ramdisk-orchestrator/config.json")
ORIG_BACKUP_PATH = Path("/var/backups/unsloth-configs/unsloth.env.orig")

ROLE_META = {
    "Coding": {
        "title": "1. Code Generation & Refactoring",
        "description": "Modelli dedicati a sintesi codice, patch diff, test unitari e analisi statica repository (CT 106).",
        "folder": "/mnt/ramdisk/models",
    },
    "System Architect & Ragionamento": {
        "title": "2. Reasoning & System Architecture",
        "description": "Modelli ad alta capacità di pianificazione multi-step, orchestrazione agenti e sintesi architetturale.",
        "folder": "/mnt/ramdisk/models",
    },
    "Embedding & Fast Triage": {
        "title": "3. Dense Embedding & Fast Routing",
        "description": "Modelli vettoriali per indicizzazione RAG (Qdrant/SurrealDB), reranking e classificazione a bassa latenza.",
        "folder": "/mnt/ramdisk/models",
    },
}

STACK_CATALOG = [
    {
        "ctid": "100",
        "name": "Workbench",
        "category": "Orchestration & DevOps",
        "role": "Control Plane, CLI Workstation & Automation Runner",
        "default_port": 8080,
        "default_service": "workbench",
        "default_env_path": "/etc/environment",
        "default_data_dir": "/opt/workbench",
        "extra_fields": [
            {"key": "workspace_mount", "label": "Mount Workspace RAMDisk", "placeholder": "/mnt/ramdisk/workspace"},
            {"key": "ssh_key_path", "label": "Chiave Privata SSH", "placeholder": "/root/.ssh/id_ed25519"},
            {"key": "automation_webhook", "label": "Webhook URL", "placeholder": "http://192.168.1.x:8080/webhook"},
        ],
    },
    {
        "ctid": "101",
        "name": "Library",
        "category": "Knowledge & Storage",
        "role": "Document Corpus Repository & Artifact Archive",
        "default_port": 8090,
        "default_service": "library",
        "default_env_path": "/opt/library/.env",
        "default_data_dir": "/opt/library/data",
        "extra_fields": [
            {"key": "storage_root", "label": "Directory Storage Documenti", "placeholder": "/opt/library/data"},
            {"key": "index_format", "label": "Formato Metadati", "placeholder": "parquet / jsonl"},
            {"key": "api_key", "label": "API Token Lettura", "placeholder": "lib_tok_xxxxxxxxxxxx"},
        ],
    },
    {
        "ctid": "102",
        "name": "Hermes",
        "category": "Agent Runtime",
        "role": "Autonomous Agent Runtime & Tool Execution Engine",
        "default_port": 8642,
        "default_service": "hermes-agent",
        "default_env_path": "/root/.hermes/.env",
        "default_data_dir": "/root/.hermes",
        "extra_fields": [
            {"key": "llm_provider_url", "label": "Endpoint LLM Upstream", "placeholder": "http://192.168.1.217:8888/v1"},
            {"key": "gateway_url", "label": "AgentGateway URL", "placeholder": "http://192.168.1.x:3000"},
            {"key": "api_key", "label": "API Key / Bearer Token", "placeholder": "sk-hermes-xxxxxxxxxxxx"},
            {"key": "session_db_url", "label": "Session Store URI", "placeholder": "sqlite:///root/.hermes/state.db"},
        ],
    },
    {
        "ctid": "103",
        "name": "Surrealdb",
        "category": "Database & Graph",
        "role": "Multi-Model Graph, Document & Relational State Store",
        "default_port": 8000,
        "default_service": "surrealdb",
        "default_env_path": "/etc/surrealdb/surrealdb.env",
        "default_data_dir": "/var/lib/surrealdb",
        "extra_fields": [
            {"key": "namespace", "label": "SurrealDB Namespace", "placeholder": "production"},
            {"key": "database", "label": "Database Name", "placeholder": "knowledge_graph"},
            {"key": "db_user", "label": "Root / Service User", "placeholder": "root"},
            {"key": "db_password", "label": "Database Secret", "placeholder": "••••••••••••"},
        ],
    },
    {
        "ctid": "104",
        "name": "Qdrant",
        "category": "Vector Database",
        "role": "High-Throughput Vector Search & Semantic Retrieval Engine",
        "default_port": 6333,
        "default_service": "qdrant",
        "default_env_path": "/etc/qdrant/config.yaml",
        "default_data_dir": "/var/lib/qdrant/storage",
        "extra_fields": [
            {"key": "grpc_port", "label": "Porta gRPC", "placeholder": "6334"},
            {"key": "collection_name", "label": "Collezione Principale", "placeholder": "homelab_embeddings"},
            {"key": "vector_dim", "label": "Dimensione Vettori", "placeholder": "1024 / 1536 / 3072"},
            {"key": "api_key", "label": "Qdrant API Key", "placeholder": "qd_key_xxxxxxxxxxxx"},
        ],
    },
    {
        "ctid": "105",
        "name": "Postgresql",
        "category": "Relational Database",
        "role": "Primary Relational Persistence & pgvector Backend",
        "default_port": 5432,
        "default_service": "postgresql",
        "default_env_path": "/etc/postgresql",
        "default_data_dir": "/var/lib/postgresql",
        "extra_fields": [
            {"key": "db_name", "label": "Database Target", "placeholder": "app_prod"},
            {"key": "db_user", "label": "Utente Applicativo", "placeholder": "postgres"},
            {"key": "db_password", "label": "Password DB", "placeholder": "••••••••••••"},
            {"key": "pool_mode", "label": "Max Connections / Pool", "placeholder": "200"},
        ],
    },
    {
        "ctid": "106",
        "name": "Projects",
        "category": "Source Workspace",
        "role": "Active Codebases, Build Tree & Shared RAMDisk Sandbox",
        "default_port": 22,
        "default_service": "ssh",
        "default_env_path": "/opt/projects/.env",
        "default_data_dir": "/opt/projects",
        "extra_fields": [
            {"key": "repos_root", "label": "Root Repository Locali", "placeholder": "/opt/projects"},
            {"key": "ramdisk_sandbox", "label": "Sandbox RAMDisk", "placeholder": "/mnt/ramdisk/workspace"},
            {"key": "git_remote_base", "label": "Gitea Base URL", "placeholder": "http://192.168.1.x:3000"},
        ],
    },
    {
        "ctid": "107",
        "name": "Unsloth",
        "category": "LLM Inference & Fine-Tuning",
        "role": "OpenAI-Compatible Inference Server & LoRA Fine-Tuning Engine",
        "default_port": 8888,
        "default_service": "unsloth",
        "default_env_path": "/opt/unsloth.env",
        "default_data_dir": "/opt/unsloth_data/huggingface/hub",
        "extra_fields": [
            {"key": "hf_hub_cache", "label": "HF_HUB_CACHE Attivo", "placeholder": "/mnt/ramdisk/models"},
            {"key": "max_seq_len", "label": "Max Sequence Length", "placeholder": "32768"},
            {"key": "gpu_devices", "label": "CUDA_VISIBLE_DEVICES", "placeholder": "0,1"},
            {"key": "api_key", "label": "Inference Bearer Token", "placeholder": "sk-unsloth-local"},
        ],
    },
    {
        "ctid": "108",
        "name": "gitea",
        "category": "Git Forge",
        "role": "Self-Hosted Git Repositories, Pull Requests & Webhook Broker",
        "default_port": 3000,
        "default_service": "gitea",
        "default_env_path": "/etc/gitea/app.ini",
        "default_data_dir": "/var/lib/gitea",
        "extra_fields": [
            {"key": "ssh_git_port", "label": "Porta SSH Git", "placeholder": "2222"},
            {"key": "admin_user", "label": "Utente Organizzazione", "placeholder": "alex"},
            {"key": "api_token", "label": "Personal Access Token", "placeholder": "gt_pat_xxxxxxxxxxxx"},
        ],
    },
    {
        "ctid": "109",
        "name": "gitea-runner",
        "category": "CI/CD Execution",
        "role": "Gitea Actions Ephemeral Build & Test Runner",
        "default_port": 0,
        "default_service": "act_runner",
        "default_env_path": "/etc/act_runner/config.yaml",
        "default_data_dir": "/var/lib/act_runner",
        "extra_fields": [
            {"key": "gitea_instance_url", "label": "URL Istanza Gitea", "placeholder": "http://192.168.1.x:3000"},
            {"key": "runner_labels", "label": "Label Runner", "placeholder": "ubuntu-latest,linux-amd64,gpu"},
            {"key": "registration_token", "label": "Runner Registration Token", "placeholder": "rt_xxxxxxxxxxxx"},
        ],
    },
    {
        "ctid": "110",
        "name": "browserless",
        "category": "Headless Browser",
        "role": "Headless Chromium/Playwright Scraping & DOM Rendering Pool",
        "default_port": 3000,
        "default_service": "browserless",
        "default_env_path": "/opt/browserless/.env",
        "default_data_dir": "/opt/browserless",
        "extra_fields": [
            {"key": "max_concurrent", "label": "Sessioni Concorrenti Max", "placeholder": "10"},
            {"key": "ws_endpoint", "label": "WebSocket CDP Endpoint", "placeholder": "ws://192.168.1.x:3000"},
            {"key": "api_token", "label": "Browserless Token", "placeholder": "bl_tok_xxxxxxxxxxxx"},
        ],
    },
    {
        "ctid": "111",
        "name": "Docling-Serve",
        "category": "Document Parsing",
        "role": "PDF/OCR Layout Extraction & Structured Markdown Pipeline",
        "default_port": 5001,
        "default_service": "docling-serve",
        "default_env_path": "/opt/docling/.env",
        "default_data_dir": "/opt/docling/cache",
        "extra_fields": [
            {"key": "ocr_engine", "label": "Motore OCR", "placeholder": "easyocr / tesseract / rapidocr"},
            {"key": "device", "label": "Accelerazione Hardware", "placeholder": "cuda / cpu"},
            {"key": "api_key", "label": "API Key Docling", "placeholder": "doc_key_xxxxxxxxxxxx"},
        ],
    },
    {
        "ctid": "112",
        "name": "surfsense",
        "category": "AI Research & RAG",
        "role": "Deep Research Aggregator & Multi-Source Knowledge Indexer",
        "default_port": 8000,
        "default_service": "surfsense",
        "default_env_path": "/opt/surfsense/.env",
        "default_data_dir": "/opt/surfsense/data",
        "extra_fields": [
            {"key": "llm_endpoint", "label": "Endpoint LLM", "placeholder": "http://192.168.1.217:8888/v1"},
            {"key": "vector_store_url", "label": "Qdrant / PGVector URL", "placeholder": "http://192.168.1.x:6333"},
            {"key": "api_token", "label": "JWT / Secret Key", "placeholder": "ss_secret_xxxxxxxxxxxx"},
        ],
    },
    {
        "ctid": "113",
        "name": "temporal",
        "category": "Workflow Engine",
        "role": "Durable Execution, State Machine & Distributed Task Queue",
        "default_port": 7233,
        "default_service": "temporal",
        "default_env_path": "/etc/temporal/config.yaml",
        "default_data_dir": "/var/lib/temporal",
        "extra_fields": [
            {"key": "ui_port", "label": "Porta Temporal WebUI", "placeholder": "8233"},
            {"key": "namespace", "label": "Default Namespace", "placeholder": "default"},
            {"key": "persistence_dsn", "label": "Postgres Persistence DSN", "placeholder": "postgres://temporal@192.168.1.x:5432/temporal"},
        ],
    },
    {
        "ctid": "114",
        "name": "hindsight",
        "category": "Episodic Memory",
        "role": "Long-Term Agent Memory, Recall & Context Consolidation",
        "default_port": 8880,
        "default_service": "hindsight",
        "default_env_path": "/opt/hindsight/.env",
        "default_data_dir": "/opt/hindsight/data",
        "extra_fields": [
            {"key": "embedding_endpoint", "label": "Endpoint Embedding", "placeholder": "http://192.168.1.217:8888/v1"},
            {"key": "storage_backend", "label": "Backend Persistenza", "placeholder": "postgresql / qdrant"},
            {"key": "api_key", "label": "Hindsight API Key", "placeholder": "hs_key_xxxxxxxxxxxx"},
        ],
    },
    {
        "ctid": "115",
        "name": "comfyui",
        "category": "Generative Media",
        "role": "Node-Based Diffusion, Image & Video Generation Pipeline",
        "default_port": 8188,
        "default_service": "comfyui",
        "default_env_path": "/opt/comfyui/.env",
        "default_data_dir": "/opt/comfyui/models",
        "extra_fields": [
            {"key": "models_dir", "label": "Directory Checkpoints/LoRA", "placeholder": "/opt/comfyui/models"},
            {"key": "cuda_device", "label": "GPU Assegnata", "placeholder": "0 / 1"},
            {"key": "vram_mode", "label": "Gestione VRAM", "placeholder": "--normalvram / --lowvram"},
        ],
    },
    {
        "ctid": "116",
        "name": "agentgateway",
        "category": "API & MCP Gateway",
        "role": "Unified AI Router, MCP Proxy, Rate-Limiting & Auth Broker",
        "default_port": 3000,
        "default_service": "agentgateway",
        "default_env_path": "/etc/agentgateway/config.yaml",
        "default_data_dir": "/var/lib/agentgateway",
        "extra_fields": [
            {"key": "admin_port", "label": "Porta Admin / Metrics", "placeholder": "15000"},
            {"key": "upstream_unsloth", "label": "Upstream Unsloth", "placeholder": "http://192.168.1.217:8888/v1"},
            {"key": "gateway_token", "label": "Master Gateway Token", "placeholder": "agw_tok_xxxxxxxxxxxx"},
        ],
    },
    {
        "ctid": "117",
        "name": "langfuse",
        "category": "LLMOps & Observability",
        "role": "Trace Telemetry, Prompt Versioning & Token Cost Analytics",
        "default_port": 3000,
        "default_service": "langfuse",
        "default_env_path": "/opt/langfuse/.env",
        "default_data_dir": "/opt/langfuse/data",
        "extra_fields": [
            {"key": "public_key", "label": "LANGFUSE_PUBLIC_KEY", "placeholder": "pk-lf-xxxxxxxxxxxx"},
            {"key": "secret_key", "label": "LANGFUSE_SECRET_KEY", "placeholder": "sk-lf-xxxxxxxxxxxx"},
            {"key": "database_url", "label": "Postgres DSN", "placeholder": "postgresql://langfuse@192.168.1.x:5432/langfuse"},
        ],
    },
    {
        "ctid": "118",
        "name": "claude",
        "category": "Agent CLI & Coding",
        "role": "Claude Code / Anthropic SDK Bridge & Autonomous Workspace",
        "default_port": 8080,
        "default_service": "claude-code",
        "default_env_path": "/root/.claude/.env",
        "default_data_dir": "/root/.claude",
        "extra_fields": [
            {"key": "anthropic_base_url", "label": "ANTHROPIC_BASE_URL (Proxy)", "placeholder": "http://192.168.1.x:3000"},
            {"key": "anthropic_api_key", "label": "ANTHROPIC_API_KEY", "placeholder": "sk-ant-xxxxxxxxxxxx"},
            {"key": "default_model", "label": "Modello Primario", "placeholder": "claude-sonnet / local-coder"},
        ],
    },
]

_CPU_PREV = {}
_NET_PREV = {}


def run_cmd(cmd, timeout=10):
    try:
        return subprocess.run(cmd, text=True, capture_output=True, timeout=timeout)
    except Exception as exc:
        return subprocess.CompletedProcess(cmd, 1, "", str(exc))


def _default_stack_entry(meta):
    ctid = meta["ctid"]
    port = meta.get("default_port", 0)
    extra = {}
    for f in meta.get("extra_fields", []):
        extra[f["key"]] = ""
    return {
        "ctid": ctid,
        "name": meta["name"],
        "category": meta["category"],
        "role": meta["role"],
        "enabled": True,
        "status": "unknown",
        "ip": "",
        "port": port,
        "endpoint_url": f"http://127.0.0.1:{port}" if port else "",
        "service_name": meta.get("default_service", ""),
        "service_active": "unknown",
        "config_path": meta.get("default_env_path", ""),
        "data_dir": meta.get("default_data_dir", ""),
        "api_token": "",
        "ssh_user": "root",
        "ssh_port": 22,
        "ramdisk_mounted": False,
        "detected_ports": [],
        "detected_services": [],
        "extra": extra,
    }


def load_config():
    if CONFIG_PATH.exists():
        cfg = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
    else:
        cfg = {}
    cfg.pop("hermes", None)
    cfg.setdefault("listen_host", "0.0.0.0")
    cfg.setdefault("listen_port", 8192)
    cfg.setdefault("web_token", "")
    cfg.setdefault("ramdisk_models_dir", "/mnt/ramdisk/models")
    cfg.setdefault("ramdisk_workspace_dir", "/mnt/ramdisk/workspace")
    cfg.setdefault("ramdisk_config_dir", "/mnt/ramdisk/config")
    cfg.setdefault("projects_ctid", "106")
    cfg.setdefault("backup_dir", "/var/backups/unsloth-configs")
    cfg.setdefault("max_backups", 10)
    cfg.setdefault("ramdisk_max_gb", 40)
    cfg.setdefault("gpu_vram_max_gb", 16)

    u = cfg.setdefault("unsloth", {})
    u.setdefault("transport", "pct")
    u.setdefault("ctid", "107")
    u.setdefault("endpoint_url", "http://192.168.1.217:8888/v1")
    u.setdefault("api_token", "")
    u.setdefault("config_path_in_ct", "/opt/unsloth.env")
    u.setdefault("service_name", "unsloth")
    u.setdefault(
        "hf_cache_host_path",
        f"/rpool/data/subvol-{u.get('ctid', '107')}-disk-0/opt/unsloth_data/huggingface/hub",
    )
    u.setdefault("ssh_user", "root")
    u.setdefault("ssh_host", "")
    u.setdefault("ssh_port", 22)
    u.setdefault("ssh_password", "")

    sc = cfg.setdefault("stack_containers", {})
    for meta in STACK_CATALOG:
        cid = meta["ctid"]
        if cid not in sc or not isinstance(sc[cid], dict):
            sc[cid] = _default_stack_entry(meta)
        else:
            base = _default_stack_entry(meta)
            for k, v in base.items():
                if k == "extra":
                    ex = sc[cid].setdefault("extra", {})
                    for ek, ev in v.items():
                        ex.setdefault(ek, ev)
                else:
                    sc[cid].setdefault(k, v)
    return cfg


def save_config(cfg):
    cfg.pop("hermes", None)
    CONFIG_PATH.write_text(json.dumps(cfg, indent=2), encoding="utf-8")
    os.chmod(CONFIG_PATH, 0o600)
    sync_ramdisk_config_files(cfg)


def sync_ramdisk_config_files(cfg):
    cfg_dir = Path(cfg.get("ramdisk_config_dir", "/mnt/ramdisk/config"))
    cfg_dir.mkdir(parents=True, exist_ok=True)
    stale_fp = cfg_dir / "hermes.json"
    if stale_fp.exists():
        stale_fp.unlink()
    unsloth_export = {
        "transport": cfg["unsloth"].get("transport", "pct"),
        "ctid": cfg["unsloth"].get("ctid", "107"),
        "endpoint_url": cfg["unsloth"].get("endpoint_url", ""),
        "config_path_in_ct": cfg["unsloth"].get("config_path_in_ct", "/opt/unsloth.env"),
        "service_name": cfg["unsloth"].get("service_name", "unsloth"),
        "hf_cache_host_path": cfg["unsloth"].get("hf_cache_host_path", ""),
        "ssh_user": cfg["unsloth"].get("ssh_user", "root"),
        "ssh_host": cfg["unsloth"].get("ssh_host", ""),
        "ssh_port": cfg["unsloth"].get("ssh_port", 22),
    }
    (cfg_dir / "unsloth.json").write_text(json.dumps(unsloth_export, indent=2), encoding="utf-8")
    (cfg_dir / "stack.json").write_text(json.dumps(cfg.get("stack_containers", {}), indent=2), encoding="utf-8")


def _parse_lxc_conf(ctid):
    conf_file = Path(f"/etc/pve/lxc/{ctid}.conf")
    info = {"hostname": "", "ip": "", "cores": 0, "memory_mb": 0, "swap_mb": 0, "mp0": ""}
    if not conf_file.exists():
        return info
    for raw in conf_file.read_text(encoding="utf-8", errors="ignore").splitlines():
        line = raw.strip()
        if line.startswith("hostname:"):
            info["hostname"] = line.split(":", 1)[1].strip()
        elif line.startswith("cores:"):
            try:
                info["cores"] = int(line.split(":", 1)[1].strip())
            except ValueError:
                pass
        elif line.startswith("memory:"):
            try:
                info["memory_mb"] = int(line.split(":", 1)[1].strip())
            except ValueError:
                pass
        elif line.startswith("swap:"):
            try:
                info["swap_mb"] = int(line.split(":", 1)[1].strip())
            except ValueError:
                pass
        elif line.startswith("mp0:"):
            info["mp0"] = line.split(":", 1)[1].strip()
        elif line.startswith("net") and "ip=" in line and not info["ip"]:
            m = re.search(r"ip=([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)", line)
            if m:
                info["ip"] = m.group(1)
    return info


def autoscan_stack_containers(cfg):
    logs = []
    sc = cfg.setdefault("stack_containers", {})
    pct_list = run_cmd(["pct", "list"])
    running_map = {}
    if pct_list.returncode == 0:
        for ln in pct_list.stdout.splitlines()[1:]:
            parts = ln.split()
            if len(parts) >= 2:
                running_map[parts[0]] = parts[1].lower()

    for meta in STACK_CATALOG:
        cid = meta["ctid"]
        entry = sc.setdefault(cid, _default_stack_entry(meta))
        conf_info = _parse_lxc_conf(cid)
        if conf_info["hostname"]:
            entry["name"] = conf_info["hostname"]
        st = running_map.get(cid, "stopped")
        entry["status"] = st
        entry["ramdisk_mounted"] = "/mnt/ramdisk" in conf_info.get("mp0", "")

        if st != "running":
            entry["service_active"] = "stopped"
            if conf_info["ip"] and not entry.get("ip"):
                entry["ip"] = conf_info["ip"]
            logs.append(f"[CT {cid} - {entry['name']}] Stato: {st} (IP config: {entry.get('ip') or 'N/D'})")
            continue

        probe_cmd = (
            "IP=$(ip -4 -o addr show scope global | awk '{print $4}' | cut -d/ -f1 | head -n1); "
            "PORTS=$(ss -tlnp 2>/dev/null | awk 'NR>1 {print $4}' | sed -E 's/.*:([0-9]+)$/\\1/' | sort -nu | paste -sd, -); "
            "SVCS=$(systemctl list-units --type=service --state=running --no-legend 2>/dev/null | awk '{print $1}' | "
            "grep -Ev '^(systemd|dbus|ssh|sshd|cron|rsyslog|getty|console-getty|networking|ifup|postfix|unattended-upgrades)' | "
            "sed 's/\\.service$//' | paste -sd, -); "
            "RD=$(grep -q '/mnt/ramdisk' /proc/mounts && echo 1 || echo 0); "
            "printf 'IP=%s\\nPORTS=%s\\nSVCS=%s\\nRD=%s\\n' \"$IP\" \"$PORTS\" \"$SVCS\" \"$RD\""
        )
        res = run_cmd(["pct", "exec", cid, "--", "bash", "-c", probe_cmd], timeout=6)
        parsed = {}
        if res.returncode == 0:
            for ln in res.stdout.splitlines():
                if "=" in ln:
                    k, v = ln.split("=", 1)
                    parsed[k.strip()] = v.strip()

        ip_val = parsed.get("IP") or conf_info.get("ip") or entry.get("ip") or ""
        if ip_val:
            entry["ip"] = ip_val
        entry["ramdisk_mounted"] = parsed.get("RD") == "1"

        ports_list = [int(p) for p in parsed.get("PORTS", "").split(",") if p.isdigit()]
        svcs_list = [s for s in parsed.get("SVCS", "").split(",") if s]
        entry["detected_ports"] = ports_list
        entry["detected_services"] = svcs_list

        target_svc = entry.get("service_name") or meta.get("default_service", "")
        if target_svc in svcs_list:
            entry["service_active"] = "active"
        elif svcs_list:
            entry["service_name"] = svcs_list[0]
            entry["service_active"] = "active"
        else:
            entry["service_active"] = "inactive"

        def_port = meta.get("default_port", 0)
        chosen_port = entry.get("port") or def_port
        if def_port and def_port in ports_list:
            chosen_port = def_port
        elif ports_list:
            non_ssh = [p for p in ports_list if p != 22]
            if non_ssh and (not chosen_port or chosen_port not in ports_list):
                chosen_port = non_ssh[0]
        entry["port"] = chosen_port

        if ip_val and chosen_port:
            suffix = "/v1" if cid in ("107", "116") else ""
            current_ep = entry.get("endpoint_url", "")
            if not current_ep or "127.0.0.1" in current_ep or ip_val not in current_ep:
                entry["endpoint_url"] = f"http://{ip_val}:{chosen_port}{suffix}"

        if cid == str(cfg.get("unsloth", {}).get("ctid", "107")) and ip_val:
            cfg["unsloth"]["ssh_host"] = ip_val
            if chosen_port:
                cfg["unsloth"]["endpoint_url"] = f"http://{ip_val}:{chosen_port}/v1"
                entry["endpoint_url"] = cfg["unsloth"]["endpoint_url"]

        logs.append(
            f"[CT {cid} - {entry['name']}] IP={ip_val or 'N/D'} | Port={chosen_port} | "
            f"Service={entry['service_name']} ({entry['service_active']}) | Ports={ports_list}"
        )

    save_config(cfg)
    return {"ok": True, "logs": logs, "stack_containers": sc}


# ==============================================================================
# TELEMETRIA REAL-TIME HOST (CPU, RAM, DISCHI/ZFS, GPU MULTI-VENDOR) & LXC
# ==============================================================================

def _read_host_cpu():
    global _CPU_PREV
    cpu_pct = 0.0
    try:
        with open("/proc/stat", "r", encoding="utf-8") as f:
            parts = f.readline().split()[1:9]
        vals = [int(x) for x in parts]
        idle = vals[3] + vals[4]
        total = sum(vals)
        prev = _CPU_PREV.get("host")
        if prev:
            dt = total - prev[0]
            di = idle - prev[1]
            if dt > 0:
                cpu_pct = round(max(0.0, min(100.0, (1.0 - (di / dt)) * 100.0)), 1)
        _CPU_PREV["host"] = (total, idle)
    except Exception:
        pass

    freqs = []
    model_name = "CPU"
    cores = os.cpu_count() or 1
    try:
        with open("/proc/cpuinfo", "r", encoding="utf-8", errors="ignore") as f:
            for ln in f:
                if ln.startswith("model name") and model_name == "CPU":
                    model_name = ln.split(":", 1)[1].strip()
                elif ln.startswith("cpu MHz"):
                    try:
                        freqs.append(float(ln.split(":", 1)[1].strip()))
                    except ValueError:
                        pass
    except Exception:
        pass
    avg_mhz = round(sum(freqs) / len(freqs), 0) if freqs else 0

    temp_c = None
    for hw in sorted(glob.glob("/sys/class/hwmon/hwmon*")):
        try:
            name = Path(hw, "name").read_text(encoding="utf-8").strip().lower()
            if any(k in name for k in ("coretemp", "k10temp", "zenpower", "acpitz", "cpu")):
                for tin in sorted(glob.glob(f"{hw}/temp*_input")):
                    val = int(Path(tin).read_text(encoding="utf-8").strip()) / 1000.0
                    if 5.0 < val < 125.0:
                        temp_c = round(max(temp_c or 0.0, val), 1)
        except Exception:
            continue
    if temp_c is None:
        for tz in sorted(glob.glob("/sys/class/thermal/thermal_zone*/temp")):
            try:
                val = int(Path(tz).read_text(encoding="utf-8").strip()) / 1000.0
                if 5.0 < val < 125.0:
                    temp_c = round(max(temp_c or 0.0, val), 1)
            except Exception:
                continue

    load1, load5, load15 = os.getloadavg()
    return {
        "model": model_name,
        "cores": cores,
        "usage_pct": cpu_pct,
        "freq_mhz": int(avg_mhz),
        "temp_c": temp_c,
        "load": [round(load1, 2), round(load5, 2), round(load15, 2)],
    }


def _read_host_memory():
    mem = {}
    try:
        with open("/proc/meminfo", "r", encoding="utf-8") as f:
            for ln in f:
                if ":" in ln:
                    k, v = ln.split(":", 1)
                    mem[k.strip()] = int(v.strip().split()[0]) * 1024
    except Exception:
        pass
    total = mem.get("MemTotal", 0)
    avail = mem.get("MemAvailable", 0)
    used = max(0, total - avail)
    swap_total = mem.get("SwapTotal", 0)
    swap_free = mem.get("SwapFree", 0)
    swap_used = max(0, swap_total - swap_free)
    arc_bytes = 0
    arc_file = Path("/proc/spl/kstat/zfs/arcstats")
    if arc_file.exists():
        try:
            for ln in arc_file.read_text(encoding="utf-8", errors="ignore").splitlines():
                if ln.startswith("size "):
                    arc_bytes = int(ln.split()[2])
                    break
        except Exception:
            pass
    return {
        "total_gb": round(total / (1024 ** 3), 2),
        "used_gb": round(used / (1024 ** 3), 2),
        "avail_gb": round(avail / (1024 ** 3), 2),
        "usage_pct": round((used / total) * 100.0, 1) if total > 0 else 0.0,
        "zfs_arc_gb": round(arc_bytes / (1024 ** 3), 2),
        "swap_used_gb": round(swap_used / (1024 ** 3), 2),
        "swap_total_gb": round(swap_total / (1024 ** 3), 2),
    }


def _read_host_disks():
    disks = []
    for target, label in [("/", "Root / Sistema"), ("/rpool", "ZFS rpool"), ("/mnt/ramdisk", "RAMDisk tmpfs")]:
        if not os.path.exists(target):
            continue
        try:
            st = os.statvfs(target)
            tot = st.f_blocks * st.f_frsize
            free = st.f_bavail * st.f_frsize
            used = max(0, tot - free)
            disks.append({
                "mount": target,
                "label": label,
                "total_gb": round(tot / (1024 ** 3), 2),
                "used_gb": round(used / (1024 ** 3), 2),
                "free_gb": round(free / (1024 ** 3), 2),
                "usage_pct": round((used / tot) * 100.0, 1) if tot > 0 else 0.0,
            })
        except Exception:
            pass

    r_bytes = 0
    w_bytes = 0
    try:
        with open("/proc/diskstats", "r", encoding="utf-8") as f:
            for ln in f:
                p = ln.split()
                if len(p) >= 14:
                    dev = p[2]
                    if re.match(r"^(nvme\d+n\d+|sd[a-z]+|vd[a-z]+)$", dev):
                        r_bytes += int(p[5]) * 512
                        w_bytes += int(p[9]) * 512
    except Exception:
        pass
    now = time.time()
    prev = _NET_PREV.get("host_disk")
    r_mb_s = 0.0
    w_mb_s = 0.0
    if prev and now > prev[0]:
        dt = now - prev[0]
        r_mb_s = round(max(0.0, (r_bytes - prev[1]) / dt / (1024 ** 2)), 2)
        w_mb_s = round(max(0.0, (w_bytes - prev[2]) / dt / (1024 ** 2)), 2)
    _NET_PREV["host_disk"] = (now, r_bytes, w_bytes)

    return {"mounts": disks, "read_mb_s": r_mb_s, "write_mb_s": w_mb_s}


def _detect_gpus_telemetry():
    gpus = []

    # 1. NVIDIA (nvidia-smi)
    if shutil.which("nvidia-smi"):
        res = run_cmd([
            "nvidia-smi",
            "--query-gpu=index,name,utilization.gpu,memory.used,memory.total,temperature.gpu,clocks.current.graphics,clocks.current.memory,power.draw",
            "--format=csv,noheader,nounits",
        ], timeout=3)
        if res.returncode == 0 and res.stdout.strip():
            for ln in res.stdout.strip().splitlines():
                parts = [x.strip() for x in ln.split(",")]
                if len(parts) >= 8:
                    def _f(val):
                        try:
                            return float(val)
                        except ValueError:
                            return None
                    mem_u = _f(parts[3]) or 0.0
                    mem_t = _f(parts[4]) or 0.0
                    gpus.append({
                        "id": f"nvidia-{parts[0]}",
                        "vendor": "NVIDIA",
                        "name": parts[1],
                        "util_pct": _f(parts[2]) or 0.0,
                        "vram_used_gb": round(mem_u / 1024.0, 2),
                        "vram_total_gb": round(mem_t / 1024.0, 2),
                        "vram_pct": round((mem_u / mem_t) * 100.0, 1) if mem_t > 0 else 0.0,
                        "temp_c": _f(parts[5]),
                        "clock_gfx_mhz": int(_f(parts[6]) or 0),
                        "clock_mem_mhz": int(_f(parts[7]) or 0),
                        "power_w": _f(parts[8]) if len(parts) > 8 else None,
                    })

    # 2. AMD (rocm-smi / amd-smi / sysfs)
    if shutil.which("rocm-smi"):
        res = run_cmd(["rocm-smi", "--showuse", "--showmeminfo", "vram", "--showtemp", "--showclocks", "--json"], timeout=3)
        if res.returncode == 0 and res.stdout.strip():
            try:
                jdata = json.loads(res.stdout)
                for idx, (card_k, cdata) in enumerate(sorted(jdata.items())):
                    if not isinstance(cdata, dict):
                        continue
                    util = float(cdata.get("GPU use (%)", 0) or 0)
                    v_tot = float(cdata.get("VRAM Total Memory (B)", 0) or 0)
                    v_use = float(cdata.get("VRAM Total Used Memory (B)", 0) or 0)
                    temp = None
                    for tk in ("Temperature (Sensor edge) (C)", "Temperature (Sensor junction) (C)"):
                        if tk in cdata:
                            temp = float(cdata[tk])
                            break
                    gpus.append({
                        "id": f"amd-{idx}",
                        "vendor": "AMD",
                        "name": cdata.get("Card series", card_k),
                        "util_pct": util,
                        "vram_used_gb": round(v_use / (1024 ** 3), 2),
                        "vram_total_gb": round(v_tot / (1024 ** 3), 2),
                        "vram_pct": round((v_use / v_tot) * 100.0, 1) if v_tot > 0 else 0.0,
                        "temp_c": temp,
                        "clock_gfx_mhz": 0,
                        "clock_mem_mhz": 0,
                        "power_w": None,
                    })
            except Exception:
                pass

    # 3. Fallback / Intel / AMD via DRM sysfs (/sys/class/drm/card*)
    known_vendors = {g["vendor"] for g in gpus}
    for card_dir in sorted(glob.glob("/sys/class/drm/card[0-9]*")):
        dev_dir = Path(card_dir, "device")
        vendor_file = dev_dir / "vendor"
        if not vendor_file.exists():
            continue
        v_hex = vendor_file.read_text(encoding="utf-8").strip().lower()
        vendor_name = {"0x10de": "NVIDIA", "0x1002": "AMD", "0x8086": "Intel"}.get(v_hex, "")
        if not vendor_name or (vendor_name in known_vendors and vendor_name in ("NVIDIA", "AMD")):
            continue

        util_pct = 0.0
        busy_fp = dev_dir / "gpu_busy_percent"
        if busy_fp.exists():
            try:
                util_pct = float(busy_fp.read_text(encoding="utf-8").strip())
            except Exception:
                pass

        vram_u = 0
        vram_t = 0
        if (dev_dir / "mem_info_vram_total").exists():
            try:
                vram_t = int((dev_dir / "mem_info_vram_total").read_text().strip())
                vram_u = int((dev_dir / "mem_info_vram_used").read_text().strip())
            except Exception:
                pass

        clk_mhz = 0
        for c_cand in (
            Path(card_dir, "gt_cur_freq_mhz"),
            Path(card_dir, "gt/gt0/rps_cur_freq_mhz"),
        ):
            if c_cand.exists():
                try:
                    clk_mhz = int(c_cand.read_text().strip())
                    break
                except Exception:
                    pass

        temp_c = None
        for tin in sorted(glob.glob(f"{dev_dir}/hwmon/hwmon*/temp*_input")):
            try:
                val = int(Path(tin).read_text().strip()) / 1000.0
                if 5.0 < val < 125.0:
                    temp_c = round(val, 1)
                    break
            except Exception:
                pass

        gpus.append({
            "id": Path(card_dir).name,
            "vendor": vendor_name,
            "name": f"{vendor_name} GPU ({Path(card_dir).name})",
            "util_pct": util_pct,
            "vram_used_gb": round(vram_u / (1024 ** 3), 2),
            "vram_total_gb": round(vram_t / (1024 ** 3), 2),
            "vram_pct": round((vram_u / vram_t) * 100.0, 1) if vram_t > 0 else 0.0,
            "temp_c": temp_c,
            "clock_gfx_mhz": clk_mhz,
            "clock_mem_mhz": 0,
            "power_w": None,
        })

    return gpus


def _read_lxc_cgroup_metrics(ctid, cores_assigned, mem_assigned_mb):
    """
    Rileva i parametri di carico LXC con la stessa logica cgroup v2/v1 + /proc utilizzata da Proxmox VE (pvestatd).
    """
    now = time.time()
    cpu_pct = 0.0
    mem_used_bytes = 0
    mem_limit_bytes = mem_assigned_mb * 1024 * 1024
    io_read_bytes = 0
    io_write_bytes = 0

    # cgroup v2 path su Proxmox VE 8/9: /sys/fs/cgroup/lxc/<ctid>
    cg2 = Path(f"/sys/fs/cgroup/lxc/{ctid}")
    cg1_cpu = Path(f"/sys/fs/cgroup/cpuacct/lxc/{ctid}")
    cg1_mem = Path(f"/sys/fs/cgroup/memory/lxc/{ctid}")
    cg1_blk = Path(f"/sys/fs/cgroup/blkio/lxc/{ctid}")

    if cg2.exists():
        cpu_stat = cg2 / "cpu.stat"
        if cpu_stat.exists():
            try:
                usage_usec = 0
                for ln in cpu_stat.read_text(encoding="utf-8").splitlines():
                    if ln.startswith("usage_usec "):
                        usage_usec = int(ln.split()[1])
                        break
                prev = _CPU_PREV.get(f"ct_{ctid}")
                if prev and now > prev[0]:
                    dt_usec = (now - prev[0]) * 1_000_000.0
                    du = max(0, usage_usec - prev[1])
                    denom = dt_usec * max(1, cores_assigned)
                    cpu_pct = round(min(100.0, (du / denom) * 100.0), 1)
                _CPU_PREV[f"ct_{ctid}"] = (now, usage_usec)
            except Exception:
                pass

        mem_cur = cg2 / "memory.current"
        mem_max = cg2 / "memory.max"
        if mem_cur.exists():
            try:
                mem_used_bytes = int(mem_cur.read_text().strip())
            except Exception:
                pass
        if mem_max.exists():
            try:
                raw_m = mem_max.read_text().strip()
                if raw_m.isdigit():
                    mem_limit_bytes = int(raw_m)
            except Exception:
                pass

        io_stat = cg2 / "io.stat"
        if io_stat.exists():
            try:
                for ln in io_stat.read_text(encoding="utf-8").splitlines():
                    m_r = re.search(r"rbytes=(\d+)", ln)
                    m_w = re.search(r"wbytes=(\d+)", ln)
                    if m_r:
                        io_read_bytes += int(m_r.group(1))
                    if m_w:
                        io_write_bytes += int(m_w.group(1))
            except Exception:
                pass
    elif cg1_cpu.exists():
        try:
            usage_ns = int((cg1_cpu / "cpuacct.usage").read_text().strip())
            prev = _CPU_PREV.get(f"ct_{ctid}")
            if prev and now > prev[0]:
                dt_ns = (now - prev[0]) * 1_000_000_000.0
                du = max(0, usage_ns - prev[1])
                cpu_pct = round(min(100.0, (du / (dt_ns * max(1, cores_assigned))) * 100.0), 1)
            _CPU_PREV[f"ct_{ctid}"] = (now, usage_ns)
        except Exception:
            pass
        if (cg1_mem / "memory.usage_in_bytes").exists():
            try:
                mem_used_bytes = int((cg1_mem / "memory.usage_in_bytes").read_text().strip())
            except Exception:
                pass
        if (cg1_blk / "blkio.throttle.io_service_bytes").exists():
            try:
                for ln in (cg1_blk / "blkio.throttle.io_service_bytes").read_text().splitlines():
                    p = ln.split()
                    if len(p) == 3 and p[1] == "Read":
                        io_read_bytes += int(p[2])
                    elif len(p) == 3 and p[1] == "Write":
                        io_write_bytes += int(p[2])
            except Exception:
                pass

    # Rete LXC tramite interfaccia veth<ctid>i0 sull'host Proxmox (logica pvestatd)
    rx_bytes = 0
    tx_bytes = 0
    for net_dir in glob.glob(f"/sys/class/net/veth{ctid}i*"):
        try:
            tx_host = int(Path(net_dir, "statistics/tx_bytes").read_text().strip())
            rx_host = int(Path(net_dir, "statistics/rx_bytes").read_text().strip())
            rx_bytes += tx_host
            tx_bytes += rx_host
        except Exception:
            pass

    prev_io = _NET_PREV.get(f"ct_io_{ctid}")
    r_rate_kbs = 0.0
    w_rate_kbs = 0.0
    rx_rate_kbs = 0.0
    tx_rate_kbs = 0.0
    if prev_io and now > prev_io[0]:
        dt = now - prev_io[0]
        r_rate_kbs = round(max(0.0, (io_read_bytes - prev_io[1]) / dt / 1024.0), 1)
        w_rate_kbs = round(max(0.0, (io_write_bytes - prev_io[2]) / dt / 1024.0), 1)
        rx_rate_kbs = round(max(0.0, (rx_bytes - prev_io[3]) / dt / 1024.0), 1)
        tx_rate_kbs = round(max(0.0, (tx_bytes - prev_io[4]) / dt / 1024.0), 1)
    _NET_PREV[f"ct_io_{ctid}"] = (now, io_read_bytes, io_write_bytes, rx_bytes, tx_bytes)

    mem_used_mb = round(mem_used_bytes / (1024 ** 2), 1)
    mem_lim_mb = round(mem_limit_bytes / (1024 ** 2), 1) if mem_limit_bytes > 0 else float(mem_assigned_mb)
    mem_pct = round((mem_used_mb / mem_lim_mb) * 100.0, 1) if mem_lim_mb > 0 else 0.0

    return {
        "cpu_pct": cpu_pct,
        "cores": cores_assigned,
        "mem_used_mb": mem_used_mb,
        "mem_assigned_mb": mem_lim_mb,
        "mem_pct": mem_pct,
        "disk_read_kbs": r_rate_kbs,
        "disk_write_kbs": w_rate_kbs,
        "disk_read_total_mb": round(io_read_bytes / (1024 ** 2), 1),
        "disk_write_total_mb": round(io_write_bytes / (1024 ** 2), 1),
        "net_rx_kbs": rx_rate_kbs,
        "net_tx_kbs": tx_rate_kbs,
        "net_rx_total_mb": round(rx_bytes / (1024 ** 2), 1),
        "net_tx_total_mb": round(tx_bytes / (1024 ** 2), 1),
    }


def collect_telemetry(cfg):
    sc = cfg.get("stack_containers", {})
    pct_res = run_cmd(["pct", "list"], timeout=4)
    status_map = {}
    if pct_res.returncode == 0:
        for ln in pct_res.stdout.splitlines()[1:]:
            parts = ln.split()
            if len(parts) >= 2:
                status_map[parts[0]] = parts[1].lower()

    ct_rows = []
    for meta in STACK_CATALOG:
        cid = meta["ctid"]
        entry = sc.get(cid, _default_stack_entry(meta))
        conf = _parse_lxc_conf(cid)
        st = status_map.get(cid, entry.get("status", "stopped"))
        cores = conf.get("cores") or 1
        mem_mb = conf.get("memory_mb") or 512

        if st == "running":
            metrics = _read_lxc_cgroup_metrics(cid, cores, mem_mb)
        else:
            metrics = {
                "cpu_pct": 0.0,
                "cores": cores,
                "mem_used_mb": 0.0,
                "mem_assigned_mb": float(mem_mb),
                "mem_pct": 0.0,
                "disk_read_kbs": 0.0,
                "disk_write_kbs": 0.0,
                "disk_read_total_mb": 0.0,
                "disk_write_total_mb": 0.0,
                "net_rx_kbs": 0.0,
                "net_tx_kbs": 0.0,
                "net_rx_total_mb": 0.0,
                "net_tx_total_mb": 0.0,
            }

        ct_rows.append({
            "ctid": cid,
            "name": conf.get("hostname") or entry.get("name") or meta["name"],
            "category": entry.get("category", meta["category"]),
            "status": st,
            "ip": entry.get("ip") or conf.get("ip") or "—",
            "port": entry.get("port") or meta.get("default_port") or 0,
            "service_name": entry.get("service_name") or meta.get("default_service", ""),
            "ramdisk_mounted": bool(entry.get("ramdisk_mounted") or ("/mnt/ramdisk" in conf.get("mp0", ""))),
            **metrics,
        })

    return {
        "timestamp": time.strftime("%H:%M:%S"),
        "host": {
            "hostname": os.uname().nodename,
            "cpu": _read_host_cpu(),
            "memory": _read_host_memory(),
            "disks": _read_host_disks(),
            "gpus": _detect_gpus_telemetry(),
        },
        "containers": ct_rows,
    }


# ==============================================================================
# GESTIONE MODELLI & RAMDISK
# ==============================================================================

def _detect_ct_rootfs(path_obj: Path):
    parts = path_obj.parts
    for i, part in enumerate(parts):
        if part.startswith("subvol-") and part.endswith("-disk-0"):
            return Path(*parts[: i + 1])
        if i >= 2 and parts[i - 2] == "lxc" and part == "rootfs":
            return Path(*parts[: i + 1])
    return None


def _get_ct_rootfs_on_host(ctid: str, hint_path: str = ""):
    if hint_path:
        inferred = _detect_ct_rootfs(Path(hint_path))
        if inferred and inferred.exists():
            return inferred
    for candidate in (
        Path(f"/rpool/data/subvol-{ctid}-disk-0"),
        Path(f"/var/lib/lxc/{ctid}/rootfs"),
    ):
        if candidate.exists():
            return candidate
    return None


def _map_ct_path_to_host(ct_path: str, ctid: str, hint_path: str = ""):
    if not ct_path or not ct_path.startswith("/"):
        return None
    rootfs = _get_ct_rootfs_on_host(ctid, hint_path=hint_path)
    if rootfs is None:
        return None
    mapped = rootfs / ct_path.lstrip("/")
    return mapped if mapped.exists() else None


def _resolve_target_stat(fp: Path, ct_rootfs=None):
    try:
        return os.stat(fp, follow_symlinks=True)
    except OSError:
        pass
    if os.path.islink(fp):
        try:
            raw_link = os.readlink(fp)
            if raw_link.startswith("/"):
                roots = []
                if ct_rootfs is not None:
                    roots.append(ct_rootfs)
                inferred = _detect_ct_rootfs(fp)
                if inferred is not None and inferred not in roots:
                    roots.append(inferred)
                for root_base in roots:
                    candidate = root_base / raw_link.lstrip("/")
                    if candidate.exists():
                        return os.stat(candidate, follow_symlinks=True)
        except OSError:
            pass
    return None


def get_dir_size_bytes(path_str, ct_rootfs=None):
    p = Path(path_str)
    if not p.exists() and not os.path.islink(p):
        return 0
    if ct_rootfs is None:
        ct_rootfs = _detect_ct_rootfs(p)

    st_root = _resolve_target_stat(p, ct_rootfs=ct_rootfs)
    if st_root is not None and not os.path.isdir(p):
        return st_root.st_size

    seen_inodes = set()
    visited_dirs = set()
    total_bytes = 0

    def _walk(curr_dir: Path):
        nonlocal total_bytes
        try:
            real_dir = os.path.realpath(curr_dir)
            if real_dir in visited_dirs:
                return
            visited_dirs.add(real_dir)
        except OSError:
            return
        try:
            entries = list(os.scandir(curr_dir))
        except OSError:
            return
        for entry in entries:
            ep = Path(entry.path)
            st = _resolve_target_stat(ep, ct_rootfs=ct_rootfs)
            if st is None:
                continue
            if stat_mod.S_ISDIR(st.st_mode):
                _walk(ep)
            elif stat_mod.S_ISREG(st.st_mode):
                key = (st.st_dev, st.st_ino)
                if st.st_ino != 0 and key in seen_inodes:
                    continue
                if st.st_ino != 0:
                    seen_inodes.add(key)
                total_bytes += st.st_size

    _walk(p)
    return total_bytes


def get_ramdisk_stats(cfg):
    rd_dir = cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models")
    max_gb = float(cfg.get("ramdisk_max_gb", 40))
    gpu_max_gb = float(cfg.get("gpu_vram_max_gb", 16))
    used_gb = round(get_dir_size_bytes(rd_dir) / (1024 ** 3), 2)
    try:
        st = os.statvfs("/mnt/ramdisk")
        total_fs_gb = round((st.f_blocks * st.f_frsize) / (1024 ** 3), 2)
        free_fs_gb = round((st.f_bavail * st.f_frsize) / (1024 ** 3), 2)
    except OSError:
        total_fs_gb = max_gb
        free_fs_gb = max(0.0, round(max_gb - used_gb, 2))
    return {
        "models_dir": rd_dir,
        "workspace_dir": cfg.get("ramdisk_workspace_dir", "/mnt/ramdisk/workspace"),
        "config_dir": cfg.get("ramdisk_config_dir", "/mnt/ramdisk/config"),
        "projects_ctid": cfg.get("projects_ctid", "106"),
        "used_gb": used_gb,
        "max_gb": max_gb,
        "gpu_vram_max_gb": gpu_max_gb,
        "total_fs_gb": total_fs_gb,
        "free_fs_gb": free_fs_gb,
    }


def classify_model(model_id):
    low = model_id.lower()
    if any(k in low for k in ["embed", "bge", "e5", "nomic", "rerank", "triage", "mini", "0.5b", "0.6b", "1.5b"]):
        return "Embedding & Fast Triage"
    if any(k in low for k in ["coder", "code", "devstral", "qwen2.5-coder", "deepseek-coder", "starcoder"]):
        return "Coding"
    return "System Architect & Ragionamento"


def detect_quant(model_id):
    m = re.search(r"(iq[1-4]_[a-z0-9_]+|q[2-8]_[a-z0-9_]+|ud-[a-z0-9_]+|fp16|fp8|bf16|int8)", model_id.lower())
    return m.group(1).upper() if m else "STD"


def detect_kind(model_id, cache_dir=""):
    low = f"{model_id} {cache_dir}".lower()
    if any(k in low for k in ["embed", "bge", "e5", "nomic", "minilm"]):
        return "embedding"
    if any(k in low for k in ["mmproj", "vision", "ocr", "image", "diffusion", "ti2v", "kokoro", "tts", "audio"]):
        return "multimodal"
    if ".gguf" in low or "gguf" in low:
        return "gguf"
    return "llm"


def _norm_key(name):
    s = re.sub(r"-000\d+-of-000\d+$", "", name.lower())
    s = re.sub(r"\.(gguf|safetensors)$", "", s)
    return re.sub(r"[^a-z0-9]+", "", s)


def _merge_or_add_model(models_map, candidate):
    mid = candidate["id"]
    nkey = _norm_key(mid)
    source_rank = {"ramdisk": 4, "host_cache": 3, "ct_cache": 2, "api": 1}

    existing_key = None
    for k in list(models_map.keys()):
        if k == mid or _norm_key(k) == nkey:
            existing_key = k
            break

    if existing_key is None:
        candidate["quant"] = detect_quant(mid)
        candidate["kind"] = detect_kind(mid, candidate.get("cache_dir", ""))
        models_map[mid] = candidate
        return

    ex = models_map[existing_key]
    if candidate.get("size_bytes", 0) > ex.get("size_bytes", 0):
        ex["size_bytes"] = candidate["size_bytes"]
        ex["size_gb"] = candidate["size_gb"]
        ex["vram_est_gb"] = max(0.5, round(ex["size_gb"] * 1.15, 2))
    if source_rank.get(candidate.get("source"), 0) > source_rank.get(ex.get("source"), 0):
        ex["source"] = candidate["source"]
        if candidate.get("cache_dir"):
            ex["cache_dir"] = candidate["cache_dir"]
    if len(mid) > len(existing_key) and "/" in mid:
        models_map.pop(existing_key)
        candidate["size_bytes"] = ex.get("size_bytes", 0)
        candidate["size_gb"] = ex.get("size_gb", 0)
        candidate["vram_est_gb"] = ex.get("vram_est_gb", 0)
        candidate["quant"] = detect_quant(mid)
        candidate["kind"] = detect_kind(mid, candidate.get("cache_dir", ""))
        models_map[mid] = candidate


def _scan_cache_dir(cache_path, source_label, ct_rootfs=None):
    found = []
    if not cache_path:
        return found
    p = Path(cache_path)
    if not p.exists():
        return found
    if ct_rootfs is None:
        ct_rootfs = _detect_ct_rootfs(p)
    for root, dirs, _ in os.walk(p, followlinks=True):
        for dname in sorted(dirs):
            if dname.startswith("models--"):
                entry = Path(root) / dname
                mid = dname[len("models--"):].replace("--", "/")
                role = classify_model(mid)
                sz_b = get_dir_size_bytes(str(entry), ct_rootfs=ct_rootfs)
                sz = round(sz_b / (1024 ** 3), 4)
                found.append({
                    "id": mid,
                    "size_bytes": sz_b,
                    "size_gb": sz,
                    "vram_est_gb": max(0.5, round(sz * 1.15, 2)),
                    "role": role,
                    "role_folder": "/mnt/ramdisk/models",
                    "source": source_label,
                    "cache_dir": str(entry),
                })
        dirs[:] = [d for d in dirs if not d.startswith("models--")]
    return found


def _scan_host_loose_models(cache_path, source_label, ct_rootfs=None):
    found = []
    if not cache_path:
        return found
    p = Path(cache_path)
    if not p.exists():
        return found
    if ct_rootfs is None:
        ct_rootfs = _detect_ct_rootfs(p)
    for root, dirs, files in os.walk(p, followlinks=True):
        if Path(root).name.startswith("models--"):
            dirs[:] = []
            continue
        for fname in sorted(files):
            if fname.lower().endswith((".gguf", ".safetensors")):
                fp = Path(root) / fname
                mid = fp.stem
                sz_b = get_dir_size_bytes(str(fp), ct_rootfs=ct_rootfs)
                sz = round(sz_b / (1024 ** 3), 4)
                role = classify_model(mid)
                found.append({
                    "id": mid,
                    "size_bytes": sz_b,
                    "size_gb": sz,
                    "vram_est_gb": max(0.5, round(sz * 1.15, 2)),
                    "role": role,
                    "role_folder": "/mnt/ramdisk/models",
                    "source": source_label,
                    "cache_dir": str(fp),
                })
    return found


def _exec_in_ct(u, command_str):
    transport = u.get("transport", "pct")
    if transport == "ssh" and u.get("ssh_host"):
        ssh_host = u["ssh_host"]
        ssh_user = u.get("ssh_user", "root")
        ssh_port = str(u.get("ssh_port", 22))
        cmd = [
            "ssh",
            "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=no",
            "-o", "ConnectTimeout=5",
            "-p", ssh_port,
            f"{ssh_user}@{ssh_host}",
            command_str,
        ]
        return run_cmd(cmd)
    ctid = str(u.get("ctid", "107"))
    return run_cmd(["pct", "exec", ctid, "--", "bash", "-c", command_str])


def _find_model_sources_in_ct(u):
    cmd = r"""
    for base in \
      /root/.cache/huggingface/hub \
      /home/*/.cache/huggingface/hub \
      /opt/unsloth_data/huggingface/hub \
      /opt/unsloth/models \
      /opt/unsloth \
      /var/lib/unsloth \
      /root/models \
      /models
    do
      if [ -d "$base" ]; then
        find -L "$base" -maxdepth 4 \( -type d -name "models--*" -o -type f \( -iname "*.gguf" -o -iname "*.safetensors" \) \) 2>/dev/null | while read -r item; do
          sz=$(du -sbL "$item" 2>/dev/null | awk '{print $1}')
          [ -z "$sz" ] && sz=0
          printf "%s\t%s\n" "$item" "$sz"
        done
      fi
    done
    """
    res = _exec_in_ct(u, cmd)
    if res.returncode != 0:
        return {}
    found = {}
    for line in res.stdout.splitlines():
        line = line.strip()
        if not line or "\t" not in line:
            continue
        full_path, raw_sz = line.split("\t", 1)
        try:
            sz_b = int(raw_sz)
            sz_gb = round(sz_b / (1024 ** 3), 4)
        except ValueError:
            sz_b = 0
            sz_gb = 0.0
        p_obj = Path(full_path)
        dname = p_obj.name
        if dname.startswith("models--"):
            mid = dname[len("models--"):].replace("--", "/")
        else:
            mid = p_obj.stem if p_obj.is_file() else dname
        if mid not in found or sz_b > found[mid]["size_bytes"]:
            found[mid] = {"path": full_path, "size_bytes": sz_b, "size_gb": sz_gb}
    return found


def discover_models(cfg):
    models_map = {}
    u = cfg["unsloth"]
    rd_dir = cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models")
    host_dir = u.get("hf_cache_host_path", "")
    ctid = str(u.get("ctid", "107"))
    ct_rootfs = _get_ct_rootfs_on_host(ctid, hint_path=host_dir)

    for item in _scan_cache_dir(rd_dir, "ramdisk", ct_rootfs=ct_rootfs):
        _merge_or_add_model(models_map, item)
    for item in _scan_host_loose_models(rd_dir, "ramdisk", ct_rootfs=ct_rootfs):
        _merge_or_add_model(models_map, item)

    for item in _scan_cache_dir(host_dir, "host_cache", ct_rootfs=ct_rootfs):
        _merge_or_add_model(models_map, item)
    for item in _scan_host_loose_models(host_dir, "host_cache", ct_rootfs=ct_rootfs):
        _merge_or_add_model(models_map, item)

    for mid, meta in _find_model_sources_in_ct(u).items():
        role = classify_model(mid)
        sz_b = meta.get("size_bytes", 0)
        sz = meta.get("size_gb", 0.0)
        _merge_or_add_model(models_map, {
            "id": mid,
            "size_bytes": sz_b,
            "size_gb": sz,
            "vram_est_gb": max(0.5, round(sz * 1.15, 2)) if sz > 0 else 4.0,
            "role": role,
            "role_folder": "/mnt/ramdisk/models",
            "source": "ct_cache",
            "cache_dir": meta.get("path", ""),
        })

    ep = u.get("endpoint_url", "").rstrip("/")
    if ep:
        req = urllib.request.Request(f"{ep}/models")
        if u.get("api_token"):
            req.add_header("Authorization", f"Bearer {u['api_token']}")
        try:
            with urllib.request.urlopen(req, timeout=2.5) as resp:
                data = json.loads(resp.read().decode("utf-8"))
                for item in data.get("data", []):
                    mid = item.get("id")
                    if mid:
                        role = classify_model(mid)
                        _merge_or_add_model(models_map, {
                            "id": mid,
                            "size_bytes": 0,
                            "size_gb": 0.0,
                            "vram_est_gb": 4.0,
                            "role": role,
                            "role_folder": "/mnt/ramdisk/models",
                            "source": "api",
                            "cache_dir": "",
                        })
        except (urllib.error.URLError, TimeoutError, ValueError, OSError):
            pass

    return sorted(models_map.values(), key=lambda x: x["id"].lower())


def _backup_original_unsloth_env(u, logs):
    env_path = u.get("config_path_in_ct", "/opt/unsloth.env")
    ORIG_BACKUP_PATH.parent.mkdir(parents=True, exist_ok=True)
    if ORIG_BACKUP_PATH.exists():
        return
    ctid = str(u.get("ctid", "107"))
    pull_res = run_cmd(["pct", "pull", ctid, env_path, str(ORIG_BACKUP_PATH)])
    if pull_res.returncode == 0 and ORIG_BACKUP_PATH.exists():
        content = ORIG_BACKUP_PATH.read_text(encoding="utf-8", errors="ignore")
        cleaned = "\n".join(
            ln for ln in content.splitlines()
            if not re.match(r"^(HF_HUB_CACHE|RAMDISK_ACTIVE|RAMDISK_MODELS|RAMDISK_ROLE_FOLDERS)=", ln)
        )
        if "HF_HUB_CACHE=" not in cleaned:
            cleaned = (cleaned + "\n" if cleaned else "") + "HF_HUB_CACHE=/opt/unsloth_data/huggingface/hub"
        cleaned += "\nRAMDISK_ACTIVE=0\n"
        ORIG_BACKUP_PATH.write_text(cleaned, encoding="utf-8")
        logs.append(f"[BACKUP] Configurazione baseline Unsloth salvata in {ORIG_BACKUP_PATH}")


def _restore_original_unsloth_env(u, logs):
    env_path = u.get("config_path_in_ct", "/opt/unsloth.env")
    svc_name = u.get("service_name", "unsloth")
    ctid = str(u.get("ctid", "107"))
    restored = False
    if ORIG_BACKUP_PATH.exists() and u.get("transport", "pct") == "pct":
        push_res = run_cmd(["pct", "push", ctid, str(ORIG_BACKUP_PATH), env_path])
        if push_res.returncode == 0:
            restored = True
            logs.append(f"[RESTORE] Ripristinata configurazione baseline in CT {ctid}:{env_path}")

    if not restored:
        q_env = shlex.quote(env_path)
        cmd = (
            f"mkdir -p \"$(dirname {q_env})\" && touch {q_env} && "
            f"grep -vE '^(HF_HUB_CACHE|RAMDISK_ACTIVE|RAMDISK_MODELS|RAMDISK_ROLE_FOLDERS)=' {q_env} > {q_env}.tmp || true; "
            f"{{ cat {q_env}.tmp; echo 'HF_HUB_CACHE=/opt/unsloth_data/huggingface/hub'; echo 'RAMDISK_ACTIVE=0'; }} > {q_env} && "
            f"rm -f {q_env}.tmp"
        )
        res = _exec_in_ct(u, cmd)
        if res.returncode == 0:
            logs.append(f"[RESTORE] Parametri storage locale ripristinati in {env_path} (RAMDISK_ACTIVE=0)")
        else:
            logs.append(f"[WARN] Ripristino {env_path}: {res.stderr.strip() or res.stdout.strip()}")

    rst_res = _exec_in_ct(
        u,
        f"(systemctl restart {shlex.quote(svc_name)} 2>/dev/null || service {shlex.quote(svc_name)} restart 2>/dev/null || true)",
    )
    if rst_res.returncode == 0:
        logs.append(f"[SYSTEMD] Unità {svc_name} riavviata su storage ZFS locale")


def test_ct_entry(entry):
    logs = []
    ok = True
    cid = str(entry.get("ctid", ""))
    name = entry.get("name", f"CT-{cid}")
    ip = entry.get("ip", "")
    port = int(entry.get("port") or 0)
    svc = entry.get("service_name", "")
    cfg_path = entry.get("config_path", "")

    st_res = run_cmd(["pct", "status", cid])
    if st_res.returncode == 0 and "running" in st_res.stdout:
        logs.append(f"[OK] [CT {cid} - {name}] Container attivo ({st_res.stdout.strip()})")
        cmd = (
            f"echo 'IP='$(ip -4 -o addr show scope global | awk '{{print $4}}' | cut -d/ -f1 | head -n1); "
            f"systemctl is-active {shlex.quote(svc)} 2>/dev/null && echo 'SVC=active' || echo 'SVC=inactive'; "
            f"[ -e {shlex.quote(cfg_path)} ] && echo 'CFG=present' || echo 'CFG=missing'"
        )
        ex = run_cmd(["pct", "exec", cid, "--", "bash", "-c", cmd], timeout=5)
        if ex.returncode == 0:
            for ln in ex.stdout.strip().splitlines():
                logs.append(f"[CT {cid}] {ln}")
    else:
        logs.append(f"[ERR] [CT {cid} - {name}] Container non avviato o non raggiungibile")
        ok = False

    if ip and port and port != 22:
        chk = run_cmd(["bash", "-c", f"timeout 2 bash -c '</dev/tcp/{ip}/{port}'"], timeout=4)
        if chk.returncode == 0:
            logs.append(f"[OK] [CT {cid}] Socket TCP {ip}:{port} in ascolto")
        else:
            logs.append(f"[WARN] [CT {cid}] Socket TCP {ip}:{port} non raggiungibile")

    return {"ok": ok, "logs": logs}


def _remove_path(target: Path):
    if target.is_symlink() or target.is_file():
        target.unlink()
    elif target.is_dir():
        shutil.rmtree(target)


def _flatten_role_subdirs(rd_models: Path, logs):
    if not rd_models.exists():
        return
    for child in list(rd_models.iterdir()):
        if not child.is_dir() or child.is_symlink() or child.name.startswith("models--"):
            continue
        for item in list(child.iterdir()):
            dst = rd_models / item.name
            if dst.exists():
                _remove_path(item)
            else:
                shutil.move(str(item), str(dst))
        shutil.rmtree(child, ignore_errors=True)
        logs.append(f"[FS] Normalizzata sottodirectory {child.name} in {rd_models}")


def _fast_copy_tree_preserve_links(src: Path, dst: Path):
    if src.is_file():
        shutil.copyfile(src, dst)
        shutil.copystat(src, dst)
        return
    shutil.copytree(src, dst, symlinks=True, copy_function=shutil.copyfile)


def apply_ramdisk_start(cfg, selected_models, clean_unselected=True):
    sync_ramdisk_config_files(cfg)
    u = cfg["unsloth"]
    ctid = str(u.get("ctid", "107"))
    rd_models = Path(cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models"))
    rd_models.mkdir(parents=True, exist_ok=True)
    logs = []
    _flatten_role_subdirs(rd_models, logs)

    host_cache_str = (u.get("hf_cache_host_path") or "").strip()
    host_cache = Path(host_cache_str) if host_cache_str else None
    copied = []
    removed = []

    _backup_original_unsloth_env(u, logs)

    selected_set = set(selected_models or [])
    if not selected_set:
        logs.append("[WARN] Nessun artefatto modello selezionato per il caricamento in tmpfs.")

    if clean_unselected and rd_models.exists():
        for entry in list(rd_models.iterdir()):
            if entry.name.startswith("models--"):
                mid = entry.name[len("models--"):].replace("--", "/")
                if mid not in selected_set:
                    _remove_path(entry)
                    removed.append(mid)
                    logs.append(f"[EVICT] Rimosso da tmpfs: {mid}")
            elif entry.is_file() and entry.suffix.lower() in (".gguf", ".safetensors"):
                if entry.stem not in selected_set and entry.name not in selected_set:
                    _remove_path(entry)
                    removed.append(entry.stem)
                    logs.append(f"[EVICT] Rimosso file da tmpfs: {entry.name}")

    ct_sources = _find_model_sources_in_ct(u)

    for mid in selected_set:
        safe_name = "models--" + mid.replace("/", "--")
        dst = rd_models / safe_name

        if dst.exists():
            sz_existing = get_dir_size_bytes(str(dst))
            if sz_existing > 0:
                logs.append(f"[HIT] Già residente in tmpfs ({rd_models}): {mid} ({round(sz_existing / (1024**3), 2)} GB)")
                continue
            else:
                _remove_path(dst)
                logs.append(f"[CLEAN] Rimossa directory incompleta per {mid}")

        direct_src = None
        if host_cache and (host_cache / safe_name).exists():
            direct_src = host_cache / safe_name
        elif mid in ct_sources:
            ct_meta = ct_sources[mid]
            ct_src = ct_meta["path"] if isinstance(ct_meta, dict) else ct_meta
            mapped_host = _map_ct_path_to_host(ct_src, ctid, hint_path=host_cache_str)
            if mapped_host and mapped_host.exists():
                direct_src = mapped_host

        if direct_src is not None:
            src_bytes = get_dir_size_bytes(str(direct_src))
            st_vfs = os.statvfs("/mnt/ramdisk")
            avail_bytes = st_vfs.f_bavail * st_vfs.f_frsize
            if src_bytes > avail_bytes:
                logs.append(
                    f"[ERR] Capacità tmpfs insufficiente per {mid}: richiesti {round(src_bytes / (1024**3), 2)} GB, "
                    f"disponibili {round(avail_bytes / (1024**3), 2)} GB."
                )
                continue

            final_dst = (rd_models / direct_src.name) if direct_src.is_file() else dst
            try:
                _fast_copy_tree_preserve_links(direct_src, final_dst)
                copied.append(mid)
                logs.append(
                    f"[LOAD] Copia ZFS -> tmpfs completata: {mid} ({round(src_bytes / (1024**3), 2)} GB)"
                )
            except Exception as exc:
                _remove_path(final_dst)
                logs.append(f"[ERR] Errore copia {mid}: {exc}")
        elif mid in ct_sources:
            ct_meta = ct_sources[mid]
            ct_src = ct_meta["path"] if isinstance(ct_meta, dict) else ct_meta
            tmp_stage = Path(tempfile.mkdtemp(prefix="rd_stage_", dir="/mnt/ramdisk"))
            staged_target = tmp_stage / Path(ct_src).name
            cp_res = run_cmd(["pct", "pull", ctid, ct_src, str(staged_target)])
            if cp_res.returncode == 0 and staged_target.exists():
                try:
                    final_dst = (rd_models / staged_target.name) if staged_target.is_file() else dst
                    shutil.move(str(staged_target), str(final_dst))
                    copied.append(mid)
                    logs.append(f"[LOAD] Trasferito da CT {ctid} in {final_dst}: {mid}")
                except Exception as exc:
                    logs.append(f"[ERR] Errore move in {rd_models} per {mid}: {exc}")
            else:
                logs.append(f"[ERR] Fallito pct pull {ct_src} da CT {ctid}: {cp_res.stderr.strip()}")
            shutil.rmtree(tmp_stage, ignore_errors=True)
        else:
            logs.append(f"[MISS] Sorgente non individuata per: {mid}")

    env_path = u.get("config_path_in_ct", "/opt/unsloth.env")
    svc_name = u.get("service_name", "unsloth")
    active_list = ",".join(sorted(selected_set))
    q_env = shlex.quote(env_path)
    q_svc = shlex.quote(svc_name)
    q_models_dir = shlex.quote(str(rd_models))
    q_active = shlex.quote(active_list)
    remote_cmd = (
        f"mkdir -p \"$(dirname {q_env})\" && touch {q_env} && "
        f"grep -vE '^(HF_HUB_CACHE|RAMDISK_ACTIVE|RAMDISK_MODELS|RAMDISK_ROLE_FOLDERS)=' {q_env} > {q_env}.tmp || true; "
        f"{{ cat {q_env}.tmp; "
        f"printf 'HF_HUB_CACHE=%s\\n' {q_models_dir}; "
        f"printf 'RAMDISK_ACTIVE=1\\n'; "
        f"printf 'RAMDISK_MODELS=%s\\n' {q_active}; "
        f"printf 'RAMDISK_ROLE_FOLDERS=%s\\n' {q_models_dir}; }} > {q_env} && "
        f"rm -f {q_env}.tmp && "
        f"(systemctl restart {q_svc} 2>/dev/null || service {q_svc} restart 2>/dev/null || true)"
    )
    res = _exec_in_ct(u, remote_cmd)
    if res.returncode != 0:
        logs.append(f"[WARN] Restart unit {svc_name} su CT {ctid}: {res.stderr.strip() or res.stdout.strip()}")
    else:
        logs.append(f"[SYSTEMD] Aggiornato {env_path} e riavviato {svc_name} su CT {ctid}")

    return {"ok": True, "copied": copied, "removed": removed, "logs": logs}


def clear_ramdisk(cfg):
    rd_models = Path(cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models"))
    removed = []
    logs = []
    if rd_models.exists():
        for root, dirs, files in os.walk(rd_models, followlinks=False):
            for dname in list(dirs):
                if dname.startswith("models--"):
                    entry = Path(root) / dname
                    mid = dname[len("models--"):].replace("--", "/")
                    _remove_path(entry)
                    removed.append(mid)
            for fname in list(files):
                if fname.lower().endswith((".gguf", ".safetensors")):
                    fp = Path(root) / fname
                    _remove_path(fp)
                    removed.append(fp.stem)
        _flatten_role_subdirs(rd_models, logs)
    logs.append(f"[PURGE] Svuotato tmpfs /mnt/ramdisk/models ({len(removed)} artefatti rimossi)")
    _restore_original_unsloth_env(cfg.get("unsloth", {}), logs)
    return {"ok": True, "removed": removed, "logs": logs}


HTML_PAGE = r"""<!DOCTYPE html>
<html lang="it">
<head>
  <meta charset="utf-8" />
  <title>Proxmox VE — RAMDisk Orchestrator &amp; Stack Telemetry</title>
  <style>
    :root {
      --pve-bg: #1a1d20;
      --pve-panel: #22262a;
      --pve-header: #2b3035;
      --pve-border: #3a4046;
      --pve-accent: #e57000;
      --pve-accent-hover: #ff820a;
      --pve-blue: #2b7bb9;
      --pve-text: #e6e9ec;
      --pve-muted: #9aa3ab;
      --pve-green: #2ea043;
      --pve-red: #da3633;
      --pve-amber: #d29922;
      --pve-font: "Open Sans", -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
      --pve-mono: "JetBrains Mono", "Fira Code", Consolas, monospace;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      padding: 0;
      background: var(--pve-bg);
      color: var(--pve-text);
      font-family: var(--pve-font);
      font-size: 13px;
      line-height: 1.4;
    }

    /* Proxmox Top Navigation Bar */
    .pve-navbar {
      display: flex;
      justify-content: space-between;
      align-items: center;
      background: #14171a;
      border-bottom: 2px solid var(--pve-accent);
      padding: 0 16px;
      height: 44px;
    }
    .pve-brand {
      display: flex;
      align-items: center;
      gap: 10px;
      font-weight: 700;
      font-size: 14px;
      letter-spacing: 0.3px;
    }
    .pve-badge {
      background: var(--pve-accent);
      color: #fff;
      font-size: 11px;
      font-weight: 700;
      padding: 2px 7px;
      border-radius: 2px;
    }
    .pve-tabs {
      display: flex;
      gap: 2px;
      height: 100%;
      align-items: flex-end;
    }
    .pve-tab {
      background: transparent;
      border: 1px solid transparent;
      border-bottom: none;
      color: var(--pve-muted);
      padding: 9px 16px;
      font-family: var(--pve-font);
      font-size: 13px;
      font-weight: 600;
      cursor: pointer;
      border-radius: 3px 3px 0 0;
    }
    .pve-tab:hover {
      color: var(--pve-text);
      background: #1e2226;
    }
    .pve-tab.active {
      background: var(--pve-bg);
      color: #ffffff;
      border-color: var(--pve-border);
      border-top: 2px solid var(--pve-accent);
    }
    .pve-status-right {
      display: flex;
      align-items: center;
      gap: 10px;
      font-size: 12px;
      color: var(--pve-muted);
    }

    .view-container {
      padding: 14px 16px;
      max-width: 1920px;
      margin: 0 auto;
    }
    .view-pane { display: none; }
    .view-pane.active { display: block; }

    /* Proxmox Panel Component */
    .pve-panel {
      background: var(--pve-panel);
      border: 1px solid var(--pve-border);
      border-radius: 3px;
      margin-bottom: 14px;
    }
    .pve-panel-header {
      background: var(--pve-header);
      border-bottom: 1px solid var(--pve-border);
      padding: 7px 12px;
      display: flex;
      flex-wrap: wrap;
      justify-content: space-between;
      align-items: center;
      gap: 8px;
      font-weight: 600;
      font-size: 12.5px;
      color: #f0f3f6;
    }
    .pve-panel-body {
      padding: 12px;
    }

    /* Buttons */
    .btn {
      background: #2f353b;
      color: var(--pve-text);
      border: 1px solid #495159;
      border-radius: 2px;
      padding: 5px 11px;
      font-family: var(--pve-font);
      font-size: 12px;
      font-weight: 600;
      cursor: pointer;
      display: inline-flex;
      align-items: center;
      gap: 5px;
    }
    .btn:hover { background: #3b4249; }
    .btn-primary {
      background: var(--pve-accent);
      border-color: #ff8514;
      color: #ffffff;
    }
    .btn-primary:hover { background: var(--pve-accent-hover); }
    .btn-blue {
      background: var(--pve-blue);
      border-color: #3a92d6;
      color: #ffffff;
    }
    .btn-blue:hover { background: #3388c9; }
    .btn-danger {
      background: #8c2321;
      border-color: #b8322f;
      color: #ffffff;
    }
    .btn-danger:hover { background: #a32927; }

    /* Task Manager Synoptics Grid */
    .synoptics-grid {
      display: grid;
      grid-template-columns: repeat(auto-fit, minmax(260px, 1fr));
      gap: 10px;
    }
    .syn-card {
      background: #191c1f;
      border: 1px solid var(--pve-border);
      border-radius: 2px;
      padding: 9px 11px;
    }
    .syn-top {
      display: flex;
      justify-content: space-between;
      align-items: baseline;
      margin-bottom: 4px;
    }
    .syn-title {
      font-weight: 700;
      font-size: 12px;
      color: #ffffff;
      text-transform: uppercase;
      letter-spacing: 0.4px;
    }
    .syn-val {
      font-family: var(--pve-mono);
      font-weight: 700;
      font-size: 14px;
      color: var(--pve-accent);
    }
    .syn-sub {
      font-size: 11px;
      color: var(--pve-muted);
      margin-bottom: 6px;
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }
    canvas.sparkline {
      width: 100%;
      height: 54px;
      display: block;
      background: #121417;
      border: 1px solid #2b3036;
    }
    .syn-foot {
      display: flex;
      justify-content: space-between;
      font-family: var(--pve-mono);
      font-size: 10.5px;
      color: var(--pve-muted);
      margin-top: 5px;
    }

    /* Telemetry Table */
    .pve-table-wrap {
      overflow-x: auto;
      max-height: 360px;
      overflow-y: auto;
    }
    table.pve-table {
      width: 100%;
      border-collapse: collapse;
      font-size: 12px;
    }
    table.pve-table th {
      position: sticky;
      top: 0;
      background: #282d32;
      color: #d0d7de;
      text-align: left;
      padding: 6px 9px;
      border-bottom: 1px solid var(--pve-border);
      font-weight: 600;
      white-space: nowrap;
      z-index: 1;
    }
    table.pve-table td {
      padding: 5px 9px;
      border-bottom: 1px solid #2c3136;
      white-space: nowrap;
      font-family: var(--pve-mono);
      font-size: 11.5px;
    }
    table.pve-table tr:hover td { background: #292e33; }
    .pill {
      display: inline-block;
      padding: 1px 6px;
      border-radius: 2px;
      font-size: 10.5px;
      font-weight: 700;
      text-transform: uppercase;
    }
    .pill-run { background: rgba(46,160,67,0.2); color: #56d364; border: 1px solid #2ea043; }
    .pill-stop { background: rgba(218,54,51,0.2); color: #f85149; border: 1px solid #da3633; }
    .pill-rd { background: rgba(43,123,185,0.22); color: #58a6ff; border: 1px solid #2b7bb9; }

    .mini-bar {
      width: 64px;
      height: 6px;
      background: #121417;
      border: 1px solid #383e45;
      display: inline-block;
      vertical-align: middle;
      margin-right: 6px;
    }
    .mini-bar-fill {
      height: 100%;
      background: var(--pve-accent);
    }

    /* RAMDisk Model Columns */
    .toolbar {
      display: flex;
      flex-wrap: wrap;
      gap: 8px;
      align-items: center;
      margin-bottom: 10px;
    }
    input[type="text"], input[type="search"], input[type="number"], select {
      background: #15181b;
      color: var(--pve-text);
      border: 1px solid #424950;
      border-radius: 2px;
      padding: 5px 8px;
      font-family: var(--pve-font);
      font-size: 12px;
    }
    input:focus, select:focus {
      outline: none;
      border-color: var(--pve-accent);
    }
    .cols-3 {
      display: grid;
      grid-template-columns: repeat(3, minmax(300px, 1fr));
      gap: 10px;
    }
    @media (max-width: 1100px) { .cols-3 { grid-template-columns: 1fr; } }
    .role-box {
      background: #191c1f;
      border: 1px solid var(--pve-border);
      border-radius: 2px;
      padding: 10px;
    }
    .role-box h4 {
      margin: 0 0 4px 0;
      font-size: 12.5px;
      color: #ffffff;
    }
    .role-desc {
      font-size: 11px;
      color: var(--pve-muted);
      margin-bottom: 8px;
    }
    .model-list {
      max-height: 310px;
      overflow-y: auto;
      border-top: 1px solid #2b3035;
    }
    .model-item {
      display: flex;
      justify-content: space-between;
      align-items: center;
      gap: 8px;
      padding: 6px 4px;
      border-bottom: 1px solid #262b30;
      font-size: 12px;
    }
    .model-item:hover { background: #212529; }
    .model-name {
      font-family: var(--pve-mono);
      font-size: 11.5px;
      word-break: break-word;
    }
    .size-val {
      font-family: var(--pve-mono);
      font-size: 11px;
      color: #cbd5e1;
      font-weight: 700;
      min-width: 64px;
      text-align: right;
    }

    /* Real-time Log Console (Fixed newline wrapping) */
    pre.log-console {
      background: #101214;
      color: #7ee787;
      border: 1px solid #2e343a;
      border-radius: 2px;
      padding: 10px 12px;
      margin: 0;
      height: 190px;
      overflow-y: auto;
      font-family: var(--pve-mono);
      font-size: 11.5px;
      line-height: 1.45;
      white-space: pre-wrap;
      word-break: break-word;
    }

    /* Stack Folder Layout (Tab 2) */
    .stack-layout {
      display: grid;
      grid-template-columns: 270px 1fr;
      gap: 12px;
      align-items: start;
    }
    @media (max-width: 900px) { .stack-layout { grid-template-columns: 1fr; } }
    .ct-tree {
      background: #191c1f;
      border: 1px solid var(--pve-border);
      border-radius: 2px;
      max-height: 760px;
      overflow-y: auto;
    }
    .ct-tree-item {
      display: flex;
      justify-content: space-between;
      align-items: center;
      padding: 7px 10px;
      border-bottom: 1px solid #262b30;
      cursor: pointer;
      font-size: 12px;
    }
    .ct-tree-item:hover { background: #252a2f; }
    .ct-tree-item.active {
      background: #2d3339;
      border-left: 3px solid var(--pve-accent);
      font-weight: 700;
    }
    .ct-dot {
      width: 8px;
      height: 8px;
      border-radius: 50%;
      display: inline-block;
      margin-right: 7px;
    }
    .ct-dot.run { background: var(--pve-green); }
    .ct-dot.stop { background: #6e7681; }

    .form-grid {
      display: grid;
      grid-template-columns: repeat(auto-fit, minmax(220px, 1fr));
      gap: 10px;
    }
    .field-grp {
      display: flex;
      flex-direction: column;
      gap: 4px;
    }
    .field-grp label {
      font-size: 11px;
      font-weight: 600;
      color: var(--pve-muted);
    }
    .field-grp input, .field-grp select { width: 100%; }
    .section-sep {
      font-size: 11.5px;
      font-weight: 700;
      color: var(--pve-accent);
      text-transform: uppercase;
      letter-spacing: 0.4px;
      border-bottom: 1px solid var(--pve-border);
      padding-bottom: 4px;
      margin: 14px 0 10px 0;
    }
  </style>
</head>
<body>
  <div class="pve-navbar">
    <div class="pve-brand">
      <span class="pve-badge">PVE</span>
      <span>RAMDisk Orchestrator &amp; Stack Control</span>
    </div>
    <div class="pve-tabs">
      <button class="pve-tab active" data-tab="tab-dashboard">Dashboard &amp; Telemetria</button>
      <button class="pve-tab" data-tab="tab-config">Configurazione Stack LXC (CT 100–118)</button>
    </div>
    <div class="pve-status-right">
      <span id="navNodeName">Node: nettuno</span>
      <span>|</span>
      <span id="navClock">--:--:--</span>
      <select id="telemetryInterval" title="Frequenza campionamento telemetria">
        <option value="2000" selected>Refresh: 2s</option>
        <option value="5000">Refresh: 5s</option>
        <option value="0">Pausa</option>
      </select>
    </div>
  </div>

  <div class="view-container">
    <!-- =================================================================== -->
    <!-- VISTA 1: DASHBOARD PRINCIPALE                                       -->
    <!-- =================================================================== -->
    <div id="tab-dashboard" class="view-pane active">
      <!-- Sinottici Real-Time Host (stile Windows Task Manager / Proxmox) -->
      <div class="pve-panel">
        <div class="pve-panel-header">
          <span>Telemetria Real-Time Host &amp; Acceleratori GPU</span>
          <span id="hostSummaryBadge" style="font-family:var(--pve-mono);font-size:11.5px;color:var(--pve-muted);">Campionamento in corso...</span>
        </div>
        <div class="pve-panel-body">
          <div class="synoptics-grid" id="synopticsGrid"></div>
        </div>
      </div>

      <!-- Gestione RAMDisk & Selezione Modelli -->
      <div class="pve-panel">
        <div class="pve-panel-header">
          <span>Allocazione Modelli in RAMDisk (/mnt/ramdisk/models)</span>
          <div style="display:flex;flex-wrap:wrap;align-items:center;gap:8px;">
            <span id="ramdiskStats" style="font-family:var(--pve-mono);font-size:11.5px;color:#7dd3fc;">Caricamento stato tmpfs...</span>
            <label style="display:inline-flex;align-items:center;gap:5px;font-size:11.5px;cursor:pointer;">
              <input type="checkbox" id="cleanUnselected" checked /> Evict non selezionati
            </label>
            <button id="startBtn" class="btn btn-primary">Applica su RAMDisk</button>
            <button id="clearBtn" class="btn btn-danger">Svuota RAMDisk</button>
            <button id="refreshBtn" class="btn">Aggiorna</button>
          </div>
        </div>
        <div class="pve-panel-body">
          <div class="toolbar">
            <input id="searchInput" type="search" placeholder="Filtra repository, quantizzazione o file GGUF/Safetensors..." style="flex:1;min-width:240px;" />
            <select id="kindFilter" style="width:165px;">
              <option value="all">Architettura: Tutte</option>
              <option value="llm">LLM</option>
              <option value="gguf">GGUF</option>
              <option value="embedding">Embedding</option>
              <option value="multimodal">Multimodal / Audio</option>
            </select>
            <select id="quantFilter" style="width:160px;">
              <option value="all">Quantizzazione: Tutte</option>
            </select>
            <select id="sourceFilter" style="width:170px;">
              <option value="all">Storage: Tutti</option>
              <option value="ramdisk">Residente in RAMDisk</option>
              <option value="ct_cache">Cache Container CT</option>
              <option value="host_cache">Storage Host ZFS</option>
              <option value="api">Endpoint API</option>
            </select>
            <button id="resetFiltersBtn" class="btn">Reset Filtri</button>
          </div>

          <div class="cols-3">
            <div class="role-box">
              <h4>1. Code Generation &amp; Refactoring</h4>
              <div class="role-desc">Sintesi codice, patch diff, test unitari e analisi repository (CT 106).</div>
              <div id="col-coding" class="model-list"></div>
            </div>
            <div class="role-box">
              <h4>2. Reasoning &amp; System Architecture</h4>
              <div class="role-desc">Pianificazione multi-step, orchestrazione agenti e sintesi architetturale.</div>
              <div id="col-arch" class="model-list"></div>
            </div>
            <div class="role-box">
              <h4>3. Dense Embedding &amp; Fast Routing</h4>
              <div class="role-desc">Indicizzazione vettoriale RAG (Qdrant/SurrealDB), reranking e classificazione.</div>
              <div id="col-embed" class="model-list"></div>
            </div>
          </div>
        </div>
      </div>

      <!-- Tabella Telemetria Container LXC (CT 100 - 118) -->
      <div class="pve-panel">
        <div class="pve-panel-header">
          <span>Monitoraggio Risorse Container LXC (Logica Proxmox cgroup / veth)</span>
          <span style="font-size:11px;color:var(--pve-muted);">CT 100 (Workbench) — CT 118 (claude)</span>
        </div>
        <div class="pve-panel-body" style="padding:0;">
          <div class="pve-table-wrap">
            <table class="pve-table">
              <thead>
                <tr>
                  <th>CTID</th>
                  <th>Hostname</th>
                  <th>Stato</th>
                  <th>Indirizzo IP</th>
                  <th>Porta / Servizio</th>
                  <th>RAMDisk</th>
                  <th>CPU % (vCPU)</th>
                  <th>RAM Occupata / Assegnata</th>
                  <th>Disk I/O (R / W)</th>
                  <th>Rete LXC (RX / TX)</th>
                </tr>
              </thead>
              <tbody id="lxcTelemetryBody">
                <tr><td colspan="10" style="text-align:center;color:var(--pve-muted);">Acquisizione metriche cgroup...</td></tr>
              </tbody>
            </table>
          </div>
        </div>
      </div>

      <!-- Log Operazioni Real-Time -->
      <div class="pve-panel">
        <div class="pve-panel-header">
          <span>Console Eventi &amp; Log Operazioni</span>
          <button id="clearLogBtn" class="btn">Pulisci Console</button>
        </div>
        <div class="pve-panel-body">
          <pre id="logBox" class="log-console">[SYS] Orchestrator inizializzato. In attesa di telemetria...</pre>
        </div>
      </div>
    </div>

    <!-- =================================================================== -->
    <!-- VISTA 2: CONFIGURAZIONE SEPARATA A FOLDER PER STACK LXC             -->
    <!-- =================================================================== -->
    <div id="tab-config" class="view-pane">
      <!-- Parametri Globali Host & Autenticazione -->
      <div class="pve-panel">
        <div class="pve-panel-header">
          <span>Parametri Globali Orchestrator &amp; Autoscan Stack</span>
          <div style="display:flex;gap:8px;">
            <button id="autoscanBtn" class="btn btn-blue">Autoscan Container Avviati (pct)</button>
            <button id="saveGlobalCfgBtn" class="btn btn-primary">Salva Configurazione Globale</button>
          </div>
        </div>
        <div class="pve-panel-body">
          <div class="form-grid">
            <div class="field-grp">
              <label>Token Autenticazione WebUI / API</label>
              <input id="cfgWebToken" type="text" placeholder="Token da config.json" />
            </div>
            <div class="field-grp">
              <label>Capacità Massima RAMDisk (GB)</label>
              <input id="cfgRamdiskMaxGb" type="number" step="1" />
            </div>
            <div class="field-grp">
              <label>Soglia VRAM GPU Target (GB)</label>
              <input id="cfgGpuMaxGb" type="number" step="0.5" />
            </div>
            <div class="field-grp">
              <label>CTID Workspace Progetti</label>
              <input id="cfgProjectsCtid" type="text" />
            </div>
            <div class="field-grp">
              <label>Cache Modelli Host ZFS (Unsloth)</label>
              <input id="cfgCacheHost" type="text" />
            </div>
            <div class="field-grp" style="justify-content:flex-end;">
              <button id="applyTokenBtn" class="btn">Applica Token &amp; Ricarica Stato</button>
            </div>
          </div>
        </div>
      </div>

      <!-- Folder per Container CT 100..118 -->
      <div class="stack-layout">
        <div class="ct-tree" id="ctFolderTree"></div>

        <div class="pve-panel" style="margin-bottom:0;">
          <div class="pve-panel-header">
            <span id="ctFormTitle">Folder Container: Seleziona un CT</span>
            <div style="display:flex;gap:8px;">
              <button id="testSingleCtBtn" class="btn">Verifica Connettività &amp; Servizio CT</button>
              <button id="saveSingleCtBtn" class="btn btn-primary">Salva Parametri Container</button>
            </div>
          </div>
          <div class="pve-panel-body" id="ctFormBody"></div>
        </div>
      </div>
    </div>
  </div>

  <script>
    let appState = null;
    let currentModels = [];
    let checkedIds = new Set();
    let selectedCtId = "107";
    let telemetryTimer = null;

    const MAX_SAMPLES = 40;
    const historySeries = {
      cpu: [],
      ram: [],
      disk: []
    };

    function pushSeries(key, val) {
      if (!historySeries[key]) historySeries[key] = [];
      historySeries[key].push(Number(val) || 0);
      if (historySeries[key].length > MAX_SAMPLES) historySeries[key].shift();
    }

    function drawSparkline(canvas, data, colorHex, maxVal = 100) {
      if (!canvas) return;
      const dpr = window.devicePixelRatio || 1;
      const rect = canvas.getBoundingClientRect();
      const w = Math.max(180, Math.floor(rect.width || 240));
      const h = 54;
      canvas.width = w * dpr;
      canvas.height = h * dpr;
      const ctx = canvas.getContext("2d");
      ctx.scale(dpr, dpr);

      ctx.fillStyle = "#121417";
      ctx.fillRect(0, 0, w, h);

      ctx.strokeStyle = "#22272e";
      ctx.lineWidth = 1;
      for (let gx = 0; gx < w; gx += 30) {
        ctx.beginPath(); ctx.moveTo(gx, 0); ctx.lineTo(gx, h); ctx.stroke();
      }
      for (let gy = 13; gy < h; gy += 14) {
        ctx.beginPath(); ctx.moveTo(0, gy); ctx.lineTo(w, gy); ctx.stroke();
      }

      if (!data || data.length < 2) return;
      const stepX = w / (MAX_SAMPLES - 1);
      const startIdx = MAX_SAMPLES - data.length;

      ctx.beginPath();
      data.forEach((v, idx) => {
        const x = (startIdx + idx) * stepX;
        const clamped = Math.max(0, Math.min(maxVal, v));
        const y = h - 2 - ((clamped / maxVal) * (h - 6));
        if (idx === 0) ctx.moveTo(x, y);
        else ctx.lineTo(x, y);
      });
      ctx.strokeStyle = colorHex;
      ctx.lineWidth = 1.6;
      ctx.stroke();

      ctx.lineTo((startIdx + data.length - 1) * stepX, h);
      ctx.lineTo(startIdx * stepX, h);
      ctx.closePath();
      ctx.fillStyle = colorHex + "29";
      ctx.fill();
    }

    function getToken() {
      const inp = document.getElementById("cfgWebToken");
      if (inp && inp.value.trim()) {
        const v = inp.value.trim();
        localStorage.setItem("ramdisk_orch_token", v);
        return v;
      }
      const q = new URLSearchParams(window.location.search).get("token");
      if (q && q.trim()) {
        localStorage.setItem("ramdisk_orch_token", q.trim());
        return q.trim();
      }
      return (localStorage.getItem("ramdisk_orch_token") || "").trim();
    }

    function appendLog(lines) {
      const box = document.getElementById("logBox");
      const arr = Array.isArray(lines) ? lines : String(lines).split(/\r?\n/);
      const ts = new Date().toLocaleTimeString("it-IT", { hour12: false });
      const formatted = arr
        .filter(l => l !== undefined && l !== null && String(l).trim() !== "")
        .map(l => `[${ts}] ${l}`)
        .join("\n");
      if (!formatted) return;
      box.textContent += (box.textContent ? "\n" : "") + formatted;
      box.scrollTop = box.scrollHeight;
    }

    function formatSize(m) {
      const bytes = Number(m.size_bytes || 0);
      const gb = Number(m.size_gb || 0);
      if (bytes > 0 && bytes < 1024 ** 3) {
        const mb = bytes / (1024 ** 2);
        return (mb >= 10 ? mb.toFixed(1) : mb.toFixed(2)) + " MB";
      }
      if (gb > 0 && gb < 1) {
        const mb = gb * 1024;
        return (mb >= 10 ? mb.toFixed(1) : mb.toFixed(2)) + " MB";
      }
      return gb.toFixed(2) + " GB";
    }

    async function apiRequest(url, options = {}) {
      const tok = getToken();
      const headers = Object.assign({}, options.headers || {});
      if (tok) headers["X-Auth-Token"] = tok;
      const res = await fetch(url, Object.assign({}, options, { headers }));
      const txt = await res.text();
      let data = {};
      try {
        data = txt ? JSON.parse(txt) : {};
      } catch (e) {
        data = { error: txt || ("HTTP " + res.status) };
      }
      if (!res.ok) {
        return {
          ok: false,
          status: res.status,
          error: data.error || ("HTTP " + res.status),
          logs: data.logs || [`[ERR] HTTP ${res.status}: ${data.error || "Unauthorized"}`]
        };
      }
      return Object.assign({ ok: true, status: res.status }, data);
    }

    document.querySelectorAll(".pve-tab").forEach(btn => {
      btn.addEventListener("click", () => {
        document.querySelectorAll(".pve-tab").forEach(b => b.classList.remove("active"));
        document.querySelectorAll(".view-pane").forEach(p => p.classList.remove("active"));
        btn.classList.add("active");
        document.getElementById(btn.dataset.tab).classList.add("active");
      });
    });

    function renderHostSynoptics(host) {
      if (!host) return;
      document.getElementById("navNodeName").textContent = `Node: ${host.hostname || "nettuno"}`;

      const cpu = host.cpu || {};
      const mem = host.memory || {};
      const disks = host.disks || {};
      const gpus = host.gpus || [];

      pushSeries("cpu", cpu.usage_pct || 0);
      pushSeries("ram", mem.usage_pct || 0);
      const rootMount = (disks.mounts || []).find(m => m.mount === "/rpool") || (disks.mounts || [])[0] || {};
      pushSeries("disk", rootMount.usage_pct || 0);

      gpus.forEach((g, idx) => {
        pushSeries(`gpu_${idx}`, g.util_pct || 0);
      });

      const grid = document.getElementById("synopticsGrid");
      const cards = [];

      cards.push({
        id: "cpu",
        title: `CPU (${cpu.cores || 0} vCPU)`,
        val: `${Number(cpu.usage_pct || 0).toFixed(1)}%`,
        sub: cpu.model || "Host CPU",
        footL: `Clock: ${cpu.freq_mhz || 0} MHz | Load: ${(cpu.load || [0,0,0]).join(" ")}`,
        footR: cpu.temp_c != null ? `${cpu.temp_c}°C` : "Temp: N/D",
        color: "#e57000",
        series: historySeries.cpu
      });

      cards.push({
        id: "ram",
        title: "Memoria Sistema & ZFS ARC",
        val: `${Number(mem.usage_pct || 0).toFixed(1)}%`,
        sub: `${mem.used_gb || 0} / ${mem.total_gb || 0} GB (ZFS ARC: ${mem.zfs_arc_gb || 0} GB)`,
        footL: `Disponibile: ${mem.avail_gb || 0} GB`,
        footR: `Swap: ${mem.swap_used_gb || 0}/${mem.swap_total_gb || 0} GB`,
        color: "#2b7bb9",
        series: historySeries.ram
      });

      const rdMount = (disks.mounts || []).find(m => m.mount === "/mnt/ramdisk");
      cards.push({
        id: "disk",
        title: "Storage Pool & Block I/O",
        val: `${Number(rootMount.usage_pct || 0).toFixed(1)}%`,
        sub: `${rootMount.mount || "/"}: ${rootMount.used_gb || 0}/${rootMount.total_gb || 0} GB` + (rdMount ? ` | tmpfs: ${rdMount.used_gb}/${rdMount.total_gb} GB` : ""),
        footL: `Read: ${disks.read_mb_s || 0} MB/s`,
        footR: `Write: ${disks.write_mb_s || 0} MB/s`,
        color: "#2ea043",
        series: historySeries.disk
      });

      if (gpus.length === 0) {
        cards.push({
          id: "gpu_none",
          title: "GPU Accelerators",
          val: "N/D",
          sub: "Nessuna GPU NVIDIA/AMD/Intel rilevata sull'host",
          footL: "Driver/CLI non attivo",
          footR: "",
          color: "#8b949e",
          series: [0, 0]
        });
      } else {
        gpus.forEach((g, idx) => {
          cards.push({
            id: `gpu_${idx}`,
            title: `GPU ${idx + 1} [${g.vendor}]`,
            val: `${Number(g.util_pct || 0).toFixed(0)}%`,
            sub: `${g.name} — VRAM ${g.vram_used_gb}/${g.vram_total_gb} GB (${g.vram_pct}%)`,
            footL: `GFX: ${g.clock_gfx_mhz || 0} MHz` + (g.clock_mem_mhz ? ` | MEM: ${g.clock_mem_mhz} MHz` : ""),
            footR: (g.temp_c != null ? `${g.temp_c}°C` : "Temp N/D") + (g.power_w != null ? ` | ${g.power_w}W` : ""),
            color: g.vendor === "NVIDIA" ? "#76b900" : (g.vendor === "AMD" ? "#ed1c24" : "#0071c5"),
            series: historySeries[`gpu_${idx}`]
          });
        });
      }

      grid.innerHTML = cards.map(c => `
        <div class="syn-card">
          <div class="syn-top">
            <span class="syn-title">${c.title}</span>
            <span class="syn-val">${c.val}</span>
          </div>
          <div class="syn-sub" title="${c.sub}">${c.sub}</div>
          <canvas id="canvas-${c.id}" class="sparkline"></canvas>
          <div class="syn-foot">
            <span>${c.footL}</span>
            <span>${c.footR}</span>
          </div>
        </div>
      `).join("");

      cards.forEach(c => {
        drawSparkline(document.getElementById(`canvas-${c.id}`), c.series, c.color, 100);
      });

      document.getElementById("hostSummaryBadge").textContent =
        `CPU ${cpu.usage_pct || 0}% | RAM ${mem.used_gb || 0}/${mem.total_gb || 0} GB | GPU rilevate: ${gpus.length}`;
    }

    function renderLxcTable(containers) {
      const tbody = document.getElementById("lxcTelemetryBody");
      if (!containers || !containers.length) {
        tbody.innerHTML = `<tr><td colspan="10" style="text-align:center;color:var(--pve-muted);">Nessun container rilevato</td></tr>`;
        return;
      }

      tbody.innerHTML = containers.map(c => {
        const isRun = c.status === "running";
        const pillCls = isRun ? "pill pill-run" : "pill pill-stop";
        const cpuW = Math.min(100, Number(c.cpu_pct || 0));
        const memW = Math.min(100, Number(c.mem_pct || 0));
        const svcTxt = c.port ? `${c.service_name || "svc"} :${c.port}` : (c.service_name || "—");

        return `
          <tr>
            <td><strong>${c.ctid}</strong></td>
            <td style="font-family:var(--pve-font);font-weight:600;">${c.name}</td>
            <td><span class="${pillCls}">${c.status}</span></td>
            <td>${c.ip || "—"}</td>
            <td>${svcTxt}</td>
            <td>${c.ramdisk_mounted ? '<span class="pill pill-rd">MOUNTED</span>' : '<span style="color:var(--pve-muted);">—</span>'}</td>
            <td>
              <span class="mini-bar"><span class="mini-bar-fill" style="width:${cpuW}%;"></span></span>
              ${Number(c.cpu_pct || 0).toFixed(1)}% (${c.cores} vCPU)
            </td>
            <td>
              <span class="mini-bar"><span class="mini-bar-fill" style="width:${memW}%;background:#2b7bb9;"></span></span>
              ${Number(c.mem_used_mb || 0).toFixed(0)} / ${Number(c.mem_assigned_mb || 0).toFixed(0)} MB (${memW.toFixed(0)}%)
            </td>
            <td>R: ${c.disk_read_kbs} KB/s | W: ${c.disk_write_kbs} KB/s</td>
            <td>RX: ${c.net_rx_kbs} KB/s | TX: ${c.net_tx_kbs} KB/s</td>
          </tr>
        `;
      }).join("");
    }

    async function pollTelemetry() {
      const data = await apiRequest("/api/telemetry");
      if (!data.ok) return;
      document.getElementById("navClock").textContent = data.timestamp || new Date().toLocaleTimeString("it-IT");
      renderHostSynoptics(data.host);
      renderLxcTable(data.containers);
    }

    function resetTelemetryTimer() {
      if (telemetryTimer) clearInterval(telemetryTimer);
      const ms = Number(document.getElementById("telemetryInterval").value || 2000);
      if (ms > 0) {
        telemetryTimer = setInterval(pollTelemetry, ms);
      }
    }

    document.getElementById("telemetryInterval").addEventListener("change", resetTelemetryTimer);

    function populateQuantFilter(models) {
      const sel = document.getElementById("quantFilter");
      const prev = sel.value || "all";
      const quants = Array.from(new Set((models || []).map(m => m.quant).filter(Boolean))).sort();
      sel.innerHTML = `<option value="all">Quantizzazione: Tutte</option>` + quants.map(q => `<option value="${q}">${q}</option>`).join("");
      if (quants.includes(prev)) sel.value = prev;
    }

    function passesFilters(m) {
      const qText = (document.getElementById("searchInput").value || "").trim().toLowerCase();
      const kindVal = document.getElementById("kindFilter").value;
      const quantVal = document.getElementById("quantFilter").value;
      const srcVal = document.getElementById("sourceFilter").value;
      if (qText && !m.id.toLowerCase().includes(qText) && !(m.quant || "").toLowerCase().includes(qText)) return false;
      if (kindVal !== "all" && m.kind !== kindVal) return false;
      if (quantVal !== "all" && m.quant !== quantVal) return false;
      if (srcVal !== "all" && m.source !== srcVal) return false;
      return true;
    }

    function renderFilteredModels() {
      const coding = document.getElementById("col-coding");
      const arch = document.getElementById("col-arch");
      const embed = document.getElementById("col-embed");
      coding.innerHTML = "";
      arch.innerHTML = "";
      embed.innerHTML = "";

      const filtered = (currentModels || []).filter(passesFilters);
      if (!filtered.length) {
        const empty = "<div class='model-item' style='color:var(--pve-muted);'>Nessun artefatto corrispondente</div>";
        coding.innerHTML = empty;
        arch.innerHTML = empty;
        embed.innerHTML = empty;
        return;
      }

      for (const m of filtered) {
        const item = document.createElement("div");
        item.className = "model-item";

        const cb = document.createElement("input");
        cb.type = "checkbox";
        cb.checked = checkedIds.has(m.id);
        cb.addEventListener("change", () => {
          if (cb.checked) checkedIds.add(m.id);
          else checkedIds.delete(m.id);
        });

        const left = document.createElement("label");
        left.style.cssText = "display:flex;align-items:center;gap:8px;cursor:pointer;flex:1;";
        left.appendChild(cb);

        const spanName = document.createElement("span");
        spanName.className = "model-name";
        spanName.textContent = m.id;
        if (m.cache_dir) spanName.title = m.cache_dir;
        left.appendChild(spanName);

        const right = document.createElement("div");
        right.style.cssText = "display:flex;align-items:center;gap:6px;";

        const tag = document.createElement("span");
        tag.className = m.source === "ramdisk" ? "pill pill-rd" : "pill";
        tag.style.border = "1px solid #3a4046";
        tag.textContent = m.source === "ramdisk" ? "RAMDISK" : (m.quant || m.source);
        right.appendChild(tag);

        const sz = document.createElement("span");
        sz.className = "size-val";
        sz.textContent = formatSize(m);
        right.appendChild(sz);

        item.appendChild(left);
        item.appendChild(right);

        if (m.role === "Coding") coding.appendChild(item);
        else if (m.role === "Embedding & Fast Triage") embed.appendChild(item);
        else arch.appendChild(item);
      }
    }

    function renderStackFolderTree() {
      const tree = document.getElementById("ctFolderTree");
      const catalog = (appState && appState.stack_catalog) || [];
      const sc = (appState && appState.config && appState.config.stack_containers) || {};

      tree.innerHTML = catalog.map(meta => {
        const cid = meta.ctid;
        const entry = sc[cid] || {};
        const isRun = entry.status === "running";
        const activeCls = cid === selectedCtId ? "ct-tree-item active" : "ct-tree-item";
        return `
          <div class="${activeCls}" data-ctid="${cid}">
            <div>
              <span class="ct-dot ${isRun ? "run" : "stop"}"></span>
              <span><strong>${cid}</strong> (${entry.name || meta.name})</span>
            </div>
            <span style="font-family:var(--pve-mono);font-size:11px;color:var(--pve-muted);">${entry.ip || "—"}</span>
          </div>
        `;
      }).join("");

      tree.querySelectorAll(".ct-tree-item").forEach(el => {
        el.addEventListener("click", () => {
          selectedCtId = el.dataset.ctid;
          renderStackFolderTree();
          renderSelectedCtFolder();
        });
      });
    }

    function renderSelectedCtFolder() {
      const catalog = (appState && appState.stack_catalog) || [];
      const sc = (appState && appState.config && appState.config.stack_containers) || {};
      const meta = catalog.find(x => x.ctid === selectedCtId) || catalog[0];
      if (!meta) return;
      selectedCtId = meta.ctid;
      const entry = sc[selectedCtId] || {};
      const extra = entry.extra || {};

      document.getElementById("ctFormTitle").textContent =
        `Folder CT ${meta.ctid} — ${entry.name || meta.name} [${meta.category}]`;

      const extraHtml = (meta.extra_fields || []).map(f => `
        <div class="field-grp">
          <label>${f.label}</label>
          <input type="text" class="ct-extra-input" data-key="${f.key}" value="${(extra[f.key] || "").replace(/"/g, "&quot;")}" placeholder="${f.placeholder || ""}" />
        </div>
      `).join("");

      document.getElementById("ctFormBody").innerHTML = `
        <div style="font-size:12px;color:var(--pve-muted);margin-bottom:10px;">
          <strong>Ruolo Architetturale:</strong> ${meta.role} |
          <strong>Porte Rilevate:</strong> ${(entry.detected_ports || []).join(", ") || "Nessuna"} |
          <strong>Servizi Attivi:</strong> ${(entry.detected_services || []).join(", ") || "Nessuno"}
        </div>

        <div class="section-sep">Connettività di Rete &amp; Endpoint Servizio</div>
        <div class="form-grid">
          <div class="field-grp">
            <label>Hostname Container</label>
            <input id="fCtName" type="text" value="${entry.name || meta.name}" />
          </div>
          <div class="field-grp">
            <label>Indirizzo IPv4 Rilevato / Statico</label>
            <input id="fCtIp" type="text" value="${entry.ip || ""}" placeholder="192.168.1.x" />
          </div>
          <div class="field-grp">
            <label>Porta Servizio Primaria</label>
            <input id="fCtPort" type="number" value="${entry.port || meta.default_port || 0}" />
          </div>
          <div class="field-grp">
            <label>Endpoint Base URL</label>
            <input id="fCtEndpoint" type="text" value="${entry.endpoint_url || ""}" placeholder="http://192.168.1.x:${meta.default_port || 8080}" />
          </div>
          <div class="field-grp">
            <label>Unità Systemd / Processo</label>
            <input id="fCtService" type="text" value="${entry.service_name || meta.default_service || ""}" />
          </div>
          <div class="field-grp">
            <label>API Key / Token Servizio</label>
            <input id="fCtToken" type="text" value="${entry.api_token || ""}" placeholder="Token opzionale" />
          </div>
        </div>

        <div class="section-sep">Filesystem, Configurazione &amp; Accesso Host</div>
        <div class="form-grid">
          <div class="field-grp">
            <label>Percorso File Configurazione nel CT</label>
            <input id="fCtConfigPath" type="text" value="${entry.config_path || meta.default_env_path || ""}" />
          </div>
          <div class="field-grp">
            <label>Directory Dati / Cache nel CT</label>
            <input id="fCtDataDir" type="text" value="${entry.data_dir || meta.default_data_dir || ""}" />
          </div>
          <div class="field-grp">
            <label>Utente SSH (Allineato a Host Root)</label>
            <input id="fCtSshUser" type="text" value="${entry.ssh_user || "root"}" />
          </div>
          <div class="field-grp">
            <label>Porta SSH</label>
            <input id="fCtSshPort" type="number" value="${entry.ssh_port || 22}" />
          </div>
        </div>

        <div class="section-sep">Parametri Specifici Applicazione (${meta.name})</div>
        <div class="form-grid">
          ${extraHtml}
        </div>
      `;
    }

    async function loadState() {
      const data = await apiRequest("/api/state");
      if (!data.ok) {
        document.getElementById("ramdiskStats").textContent =
          `Autenticazione richiesta (${data.error}) — Inserisci Token nella scheda Configurazione`;
        appendLog(data.logs || `[ERR] /api/state: ${data.error}`);
        return;
      }

      appState = data;
      const rd = data.ramdisk || {};
      const selModels = (data.models || []).filter(m => checkedIds.has(m.id));
      const peakVram = selModels.length ? Math.max(...selModels.map(m => Number(m.vram_est_gb || 0))) : 0;

      document.getElementById("ramdiskStats").textContent =
        `tmpfs: ${Number(rd.used_gb || 0).toFixed(2)} / ${rd.max_gb || 40} GB (Free: ${Number(rd.free_fs_gb || 0).toFixed(2)} GB) | Picco VRAM stimato: ${peakVram.toFixed(2)} / ${rd.gpu_vram_max_gb || 16} GB`;

      const cfg = data.config || {};
      const u = cfg.unsloth || {};
      if (cfg.web_token) {
        document.getElementById("cfgWebToken").value = cfg.web_token;
        localStorage.setItem("ramdisk_orch_token", cfg.web_token);
      }
      document.getElementById("cfgRamdiskMaxGb").value = cfg.ramdisk_max_gb ?? 40;
      document.getElementById("cfgGpuMaxGb").value = cfg.gpu_vram_max_gb ?? 16;
      document.getElementById("cfgProjectsCtid").value = cfg.projects_ctid || "106";
      document.getElementById("cfgCacheHost").value = u.hf_cache_host_path || "";

      currentModels = data.models || [];
      if (checkedIds.size === 0) {
        checkedIds = new Set(currentModels.filter(m => m.source === "ramdisk").map(m => m.id));
      }
      populateQuantFilter(currentModels);
      renderFilteredModels();
      renderStackFolderTree();
      renderSelectedCtFolder();
    }

    for (const id of ["searchInput", "kindFilter", "quantFilter", "sourceFilter"]) {
      document.getElementById(id).addEventListener("input", renderFilteredModels);
      document.getElementById(id).addEventListener("change", renderFilteredModels);
    }

    document.getElementById("resetFiltersBtn").addEventListener("click", () => {
      document.getElementById("searchInput").value = "";
      document.getElementById("kindFilter").value = "all";
      document.getElementById("quantFilter").value = "all";
      document.getElementById("sourceFilter").value = "all";
      renderFilteredModels();
    });

    document.getElementById("startBtn").addEventListener("click", async () => {
      const selected = Array.from(checkedIds);
      const clean = document.getElementById("cleanUnselected").checked;
      appendLog("[EXEC] Avvio sincronizzazione modelli su /mnt/ramdisk/models...");
      const data = await apiRequest("/api/start", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ models: selected, clean_unselected: clean })
      });
      appendLog(data.logs || JSON.stringify(data));
      await loadState();
    });

    document.getElementById("clearBtn").addEventListener("click", async () => {
      appendLog("[EXEC] Rimozione modelli da tmpfs e ripristino Unsloth su ZFS...");
      const data = await apiRequest("/api/clear-ramdisk", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: "{}"
      });
      checkedIds.clear();
      appendLog(data.logs || JSON.stringify(data));
      await loadState();
    });

    document.getElementById("saveGlobalCfgBtn").addEventListener("click", async () => {
      const payload = {
        web_token: document.getElementById("cfgWebToken").value.trim(),
        ramdisk_max_gb: Number(document.getElementById("cfgRamdiskMaxGb").value || 40),
        gpu_vram_max_gb: Number(document.getElementById("cfgGpuMaxGb").value || 16),
        projects_ctid: document.getElementById("cfgProjectsCtid").value.trim() || "106",
        unsloth: {
          hf_cache_host_path: document.getElementById("cfgCacheHost").value.trim()
        }
      };
      const data = await apiRequest("/api/config", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload)
      });
      appendLog(data.logs || "[OK] Parametri globali salvati.");
      await loadState();
    });

    document.getElementById("autoscanBtn").addEventListener("click", async () => {
      appendLog("[SCAN] Avvio ispezione container LXC avviati (IP, porte TCP, unit systemd)...");
      const data = await apiRequest("/api/autoscan", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: "{}"
      });
      appendLog(data.logs || "[OK] Autoscan completato.");
      await loadState();
    });

    document.getElementById("saveSingleCtBtn").addEventListener("click", async () => {
      const extra = {};
      document.querySelectorAll(".ct-extra-input").forEach(inp => {
        extra[inp.dataset.key] = inp.value.trim();
      });
      const ctPayload = {
        ctid: selectedCtId,
        name: document.getElementById("fCtName").value.trim(),
        ip: document.getElementById("fCtIp").value.trim(),
        port: Number(document.getElementById("fCtPort").value || 0),
        endpoint_url: document.getElementById("fCtEndpoint").value.trim(),
        service_name: document.getElementById("fCtService").value.trim(),
        api_token: document.getElementById("fCtToken").value.trim(),
        config_path: document.getElementById("fCtConfigPath").value.trim(),
        data_dir: document.getElementById("fCtDataDir").value.trim(),
        ssh_user: document.getElementById("fCtSshUser").value.trim() || "root",
        ssh_port: Number(document.getElementById("fCtSshPort").value || 22),
        extra: extra
      };
      const data = await apiRequest("/api/config/container", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(ctPayload)
      });
      appendLog(data.logs || `[OK] Configurazione CT ${selectedCtId} salvata.`);
      await loadState();
    });

    document.getElementById("testSingleCtBtn").addEventListener("click", async () => {
      const ctPayload = {
        ctid: selectedCtId,
        name: document.getElementById("fCtName").value.trim(),
        ip: document.getElementById("fCtIp").value.trim(),
        port: Number(document.getElementById("fCtPort").value || 0),
        service_name: document.getElementById("fCtService").value.trim(),
        config_path: document.getElementById("fCtConfigPath").value.trim()
      };
      const data = await apiRequest("/api/test-connection", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(ctPayload)
      });
      appendLog(data.logs || "[OK] Verifica completata.");
    });

    document.getElementById("applyTokenBtn").addEventListener("click", async () => {
      const tok = document.getElementById("cfgWebToken").value.trim();
      if (tok) localStorage.setItem("ramdisk_orch_token", tok);
      await loadState();
      await pollTelemetry();
    });

    document.getElementById("refreshBtn").addEventListener("click", async () => {
      await loadState();
      await pollTelemetry();
    });

    document.getElementById("clearLogBtn").addEventListener("click", () => {
      document.getElementById("logBox").textContent = "";
    });

    const qTok = (new URLSearchParams(window.location.search).get("token") || "").trim();
    const sTok = (localStorage.getItem("ramdisk_orch_token") || "").trim();
    if (qTok || sTok) {
      const t = qTok || sTok;
      localStorage.setItem("ramdisk_orch_token", t);
      document.getElementById("cfgWebToken").value = t;
    }

    loadState().then(() => {
      pollTelemetry();
      resetTelemetryTimer();
    });
  </script>
</body>
</html>
"""


class ThreadingHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        return

    def _check_auth(self):
        cfg = load_config()
        expected = str(cfg.get("web_token", "") or "").strip()
        if not expected:
            return True
        got = str(self.headers.get("X-Auth-Token", "") or "").strip()
        q = urlparse(self.path).query
        q_tok = ""
        for part in q.split("&"):
            if part.startswith("token="):
                q_tok = part.split("=", 1)[1].strip()
                break
        return got == expected or q_tok == expected

    def _send_json(self, code, payload):
        body = json.dumps(payload, indent=2).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = urlparse(self.path).path
        if path in ("/", "/index.html"):
            body = HTML_PAGE.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if not self._check_auth():
            self._send_json(401, {"error": "Unauthorized"})
            return
        if path == "/api/state":
            cfg = load_config()
            sync_ramdisk_config_files(cfg)
            self._send_json(200, {
                "config": cfg,
                "ramdisk": get_ramdisk_stats(cfg),
                "models": discover_models(cfg),
                "role_meta": ROLE_META,
                "stack_catalog": STACK_CATALOG,
            })
            return
        if path == "/api/telemetry":
            cfg = load_config()
            self._send_json(200, collect_telemetry(cfg))
            return
        self._send_json(404, {"error": "Not found"})

    def do_POST(self):
        if not self._check_auth():
            self._send_json(401, {"error": "Unauthorized"})
            return
        path = urlparse(self.path).path
        length = int(self.headers.get("Content-Length", "0") or "0")
        raw = self.rfile.read(length).decode("utf-8") if length > 0 else "{}"
        data = json.loads(raw or "{}")
        cfg = load_config()

        if path == "/api/start":
            res = apply_ramdisk_start(
                cfg,
                data.get("models", []),
                clean_unselected=bool(data.get("clean_unselected", True)),
            )
            self._send_json(200, res)
            return

        if path == "/api/clear-ramdisk":
            self._send_json(200, clear_ramdisk(cfg))
            return

        if path == "/api/autoscan":
            self._send_json(200, autoscan_stack_containers(cfg))
            return

        if path == "/api/test-connection":
            self._send_json(200, test_ct_entry(data))
            return

        if path == "/api/config/container":
            cid = str(data.get("ctid", "")).strip()
            if not cid:
                self._send_json(400, {"error": "CTID mancante"})
                return
            sc = cfg.setdefault("stack_containers", {})
            entry = sc.setdefault(cid, {})
            for k in ["name", "ip", "port", "endpoint_url", "service_name", "api_token", "config_path", "data_dir", "ssh_user", "ssh_port"]:
                if k in data:
                    entry[k] = data[k]
            if isinstance(data.get("extra"), dict):
                entry.setdefault("extra", {}).update(data["extra"])

            if cid == str(cfg.get("unsloth", {}).get("ctid", "107")):
                u = cfg.setdefault("unsloth", {})
                if entry.get("ip"):
                    u["ssh_host"] = entry["ip"]
                if entry.get("endpoint_url"):
                    u["endpoint_url"] = entry["endpoint_url"]
                if entry.get("config_path"):
                    u["config_path_in_ct"] = entry["config_path"]
                if entry.get("service_name"):
                    u["service_name"] = entry["service_name"]
                if entry.get("api_token") is not None:
                    u["api_token"] = entry["api_token"]

            save_config(cfg)
            self._send_json(200, {
                "ok": True,
                "logs": [f"[CFG] Parametri CT {cid} ({entry.get('name', cid)}) salvati in {CONFIG_PATH} ed esportati in /mnt/ramdisk/config/stack.json"],
            })
            return

        if path == "/api/config":
            u_in = data.get("unsloth", {})
            u_cfg = cfg.setdefault("unsloth", {})
            for k in ["transport", "ctid", "endpoint_url", "api_token", "config_path_in_ct", "service_name", "hf_cache_host_path", "ssh_user", "ssh_host", "ssh_port", "ssh_password"]:
                if k in u_in:
                    u_cfg[k] = u_in[k]

            if "web_token" in data and str(data["web_token"]).strip():
                cfg["web_token"] = str(data["web_token"]).strip()
            if "ramdisk_max_gb" in data:
                cfg["ramdisk_max_gb"] = float(data["ramdisk_max_gb"])
            if "gpu_vram_max_gb" in data:
                cfg["gpu_vram_max_gb"] = float(data["gpu_vram_max_gb"])
            if "projects_ctid" in data:
                cfg["projects_ctid"] = str(data["projects_ctid"])

            save_config(cfg)
            self._send_json(200, {
                "ok": True,
                "logs": [f"[CFG] Configurazione globale salvata in {CONFIG_PATH}"],
            })
            return

        self._send_json(404, {"error": "Not found"})


def main():
    cfg = load_config()
    if "--autoscan-only" in os.sys.argv:
        res = autoscan_stack_containers(cfg)
        for ln in res.get("logs", []):
            print(ln, flush=True)
        return
    sync_ramdisk_config_files(cfg)
    host = cfg.get("listen_host", "0.0.0.0")
    port = int(cfg.get("listen_port", 8192))
    server = ThreadingHTTPServer((host, port), Handler)
    print(f"RAMDisk Orchestrator listening on {host}:{port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
PYEOF
  if [[ ! -f "$ORCH_APP" ]] || ! cmp -s "$tmp_app" "$ORCH_APP"; then
    mv "$tmp_app" "$ORCH_APP"
    chmod 755 "$ORCH_APP"
    step_sub "Aggiornato $ORCH_APP"
  else
    rm -f "$tmp_app"
    step_sub "$ORCH_APP già allineato"
  fi

  local tmp_svc
  tmp_svc="$(mktemp)"
  cat > "$tmp_svc" <<EOF
[Unit]
Description=Proxmox RAMDisk Orchestrator & Stack Telemetry WebUI
After=network.target mnt-ramdisk.mount ramdisk-init.service ramdisk-unsloth-restore.service
Wants=mnt-ramdisk.mount ramdisk-init.service

[Service]
Type=simple
ExecStart=/usr/bin/python3 ${ORCH_APP}
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

  local svc_changed=0
  if [[ ! -f "$ORCH_SERVICE" ]] || ! cmp -s "$tmp_svc" "$ORCH_SERVICE"; then
    mv "$tmp_svc" "$ORCH_SERVICE"
    svc_changed=1
    step_sub "Aggiornato $ORCH_SERVICE"
  else
    rm -f "$tmp_svc"
  fi

  ensure_boot_restore_hook

  if [[ "$svc_changed" -eq 1 ]]; then
    systemctl daemon-reload
  fi
  log_restart "Avvio servizio ramdisk-orchestrator.service..."
  systemctl enable --now ramdisk-orchestrator.service >/dev/null 2>&1 || true
  systemctl restart ramdisk-orchestrator.service >/dev/null 2>&1 || true
  sleep 1
  log_passed "Servizio ramdisk-orchestrator.service operativo."
}

verify_install_ramdisk() {
  step_main "Verifica integrità mountpoint tmpfs e servizi systemd"
  local fstype
  fstype="$(findmnt -n -o FSTYPE /mnt/ramdisk 2>/dev/null | tail -n1 || true)"
  if [[ "$fstype" == "tmpfs" ]]; then
    step_sub "Host /mnt/ramdisk attivo come tmpfs ($(findmnt -n -o SIZE,USED,AVAIL /mnt/ramdisk 2>/dev/null | tr -s ' ' | head -n1))"
  else
    log_absent "Host /mnt/ramdisk non risulta tmpfs (fstype=${fstype:-none})"
    return 1
  fi

  if [[ -x "$MOUNT_SCRIPT" ]] && systemctl is-enabled --quiet ramdisk-init.service; then
    step_sub "Unit ramdisk-init.service e ${MOUNT_SCRIPT} verificati"
  else
    log_absent "mount-ramdisk.sh o ramdisk-init.service non configurati"
    return 1
  fi

  if grep -Eq '^[^#]*[[:space:]]/mnt/ramdisk[[:space:]]+tmpfs[[:space:]]' /etc/fstab; then
    step_sub "Entry /mnt/ramdisk verificata in /etc/fstab"
  else
    log_absent "Entry /mnt/ramdisk assente in /etc/fstab"
    return 1
  fi

  if systemctl is-active --quiet ramdisk-orchestrator.service; then
    step_sub "Unit ramdisk-orchestrator.service attiva"
  else
    log_absent "Unit ramdisk-orchestrator.service non attiva"
    return 1
  fi
  return 0
}

get_ct_ip() {
  local ctid="$1"
  local ip=""
  ip="$(pct exec "$ctid" -- ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)"
  if [[ -z "$ip" ]]; then
    ip="$(pct config "$ctid" 2>/dev/null | awk -F'[,=]' '/^net[0-9]+:/ {
      for (i=1; i<=NF; i++) {
        if ($i == "ip") {
          split($(i+1), a, "/");
          if (a[1] != "" && a[1] != "dhcp") { print a[1]; exit }
        }
      }
    }')"
  fi
  echo "${ip:-N/D}"
}

get_webui_token() {
  local orch_tok=""
  if [[ -f "$ORCH_CFG" ]] && command -v python3 >/dev/null 2>&1; then
    orch_tok="$(python3 -c "import json; d=json.load(open('${ORCH_CFG}')); print(d.get('web_token', ''))" 2>/dev/null || true)"
  fi
  [[ -n "$orch_tok" ]] && echo "$orch_tok" || echo "PVE-RAMDISK-TOKEN"
}

open_service_in_firefox() {
  local url="$1"
  local ff_bin=""
  if [[ -x "/usr/bin/firefox-esr" ]]; then
    ff_bin="/usr/bin/firefox-esr"
  elif command -v firefox-esr >/dev/null 2>&1; then
    ff_bin="$(command -v firefox-esr)"
  elif [[ -x "/usr/bin/firefox" ]]; then
    ff_bin="/usr/bin/firefox"
  else
    log_absent "firefox-esr non rilevato: accedi manualmente a $url"
    return 0
  fi

  local target_user="alex"
  local target_uid
  target_uid="$(id -u "$target_user" 2>/dev/null || true)"
  [[ -z "$target_uid" ]] && return 0

  local runtime_dir="/run/user/${target_uid}"
  local target_disp="${DISPLAY:-}"
  local target_wayland="${WAYLAND_DISPLAY:-}"
  local dbus_addr="${DBUS_SESSION_BUS_ADDRESS:-}"
  local xauth_file="${XAUTHORITY:-}"

  if command -v loginctl >/dev/null 2>&1; then
    while read -r sid uid user seat _rest; do
      if [[ "$user" == "$target_user" || "$uid" == "$target_uid" ]]; then
        local s_type s_disp
        s_type="$(loginctl show-session "$sid" -p Type --value 2>/dev/null || true)"
        s_disp="$(loginctl show-session "$sid" -p Display --value 2>/dev/null || true)"
        [[ -z "$target_disp" && -n "$s_disp" ]] && target_disp="$s_disp"
        if [[ -z "$target_wayland" && "$s_type" == "wayland" ]]; then
          local wl_sock
          wl_sock="$(find "$runtime_dir" -maxdepth 1 -name "wayland-*" 2>/dev/null | head -n1 || true)"
          [[ -n "$wl_sock" ]] && target_wayland="$(basename "$wl_sock")"
        fi
      fi
    done < <(loginctl list-sessions --no-legend 2>/dev/null || true)
  fi

  if [[ -z "$target_disp" ]]; then
    while IFS= read -r sock; do
      local disp_num="${sock##*/X}"
      if [[ "$disp_num" =~ ^[0-9]+$ ]]; then
        target_disp=":${disp_num}"
        break
      fi
    done < <(find /tmp/.X11-unix -maxdepth 1 -type s -name "X*" 2>/dev/null | sort)
  fi

  if [[ -z "$xauth_file" ]]; then
    xauth_file="$(find "$runtime_dir" -maxdepth 1 -name "xauth_*" -type f 2>/dev/null | head -n1 || true)"
    [[ -z "$xauth_file" && -f "/home/${target_user}/.Xauthority" ]] && xauth_file="/home/${target_user}/.Xauthority"
  fi
  [[ -z "$dbus_addr" && -S "${runtime_dir}/bus" ]] && dbus_addr="unix:path=${runtime_dir}/bus"

  if [[ ! -d "$runtime_dir" || ( -z "$target_disp" && -z "$target_wayland" ) ]]; then
    log_absent "Sessione grafica KDE per ${target_user} non attiva"
    return 0
  fi

  local ff_profile="/tmp/ramdisk-manager-ffesr-profile-${target_user}"
  mkdir -p "$ff_profile/chrome"
  cat > "$ff_profile/chrome/userChrome.css" <<'EOF'
#TabsToolbar { visibility: collapse !important; }
#PersonalToolbar { visibility: collapse !important; }
EOF
  cat > "$ff_profile/user.js" <<'EOF'
user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);
user_pref("browser.startup.homepage_override.mstone", "ignore");
user_pref("browser.shell.checkDefaultBrowser", false);
EOF
  chown -R "${target_user}:${target_user}" "$ff_profile" 2>/dev/null || true

  local ff_log="/tmp/firefox-esr-${target_user}.log"
  pkill -u "$target_user" -f "${ff_bin} --profile ${ff_profile}" >/dev/null 2>&1 || true
  sleep 1

  su - "$target_user" -c "
    export XDG_RUNTIME_DIR='${runtime_dir}'
    [ -n '${target_disp}' ] && export DISPLAY='${target_disp}'
    [ -n '${target_wayland}' ] && export WAYLAND_DISPLAY='${target_wayland}'
    [ -n '${xauth_file}' ] && export XAUTHORITY='${xauth_file}'
    [ -n '${dbus_addr}' ] && export DBUS_SESSION_BUS_ADDRESS='${dbus_addr}'
    nohup '${ff_bin}' --profile '${ff_profile}' --new-window '${url}' >'${ff_log}' 2>&1 &
  "
  sleep 2
  if pgrep -u "$target_user" -f "firefox-esr" >/dev/null 2>&1; then
    log_passed "Interfaccia WebUI aperta su firefox-esr per ${target_user}"
  fi
}

run_ramdisk_lxc_setup_and_report() {
  ensure_orchestrator_files
  verify_install_ramdisk || return 1

  local web_port="${DEFAULT_WEB_PORT}"
  local web_token=""
  if [[ -f "$ORCH_CFG" ]] && command -v python3 >/dev/null 2>&1; then
    web_port="$(python3 -c "import json; d=json.load(open('${ORCH_CFG}')); print(d.get('listen_port', '${web_port}'))" 2>/dev/null || echo "$web_port")"
    web_token="$(get_webui_token)"
  fi

  local host_ip
  host_ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  [[ -z "$host_ip" ]] && host_ip="127.0.0.1"

  local host_root_hash
  host_root_hash="$(awk -F: '$1 == "root" {print $2}' /etc/shadow)"
  if [[ -z "$host_root_hash" || "$host_root_hash" == "!" || "$host_root_hash" == "*" ]]; then
    log_absent "Hash password root non leggibile da /etc/shadow."
    return 1
  fi

  step_main "Verifica chiave SSH ed25519 host Proxmox"
  local ssh_key="/root/.ssh/id_ed25519"
  local ssh_pub="${ssh_key}.pub"
  if [[ ! -f "$ssh_key" ]]; then
    mkdir -p /root/.ssh && chmod 700 /root/.ssh
    ssh-keygen -t ed25519 -N "" -f "$ssh_key" >/dev/null 2>&1
    step_sub "Generata chiave $ssh_key"
  fi
  local pub_key_content
  pub_key_content="$(cat "$ssh_pub")"

  mapfile -t conf_files < <(find "$LXC_CONF_DIR" -maxdepth 1 -type f -name "*.conf" | sort -V)
  local report_rows=()
  local ciclo=0

  tui_banner "PROXMOX LXC RAMDISK + SSH + ROOT SYNC & AUTOSCAN STACK"

  for conf_file in "${conf_files[@]}"; do
    ciclo=$((ciclo + 1))
    local ctid hostname
    ctid="$(basename "$conf_file" .conf)"
    hostname="$(awk -F': ' '/^hostname:/ {print $2}' "$conf_file" | tr -d '[:space:]')"
    [[ -z "$hostname" ]] && hostname="ct-$ctid"

    step_main "CT $ctid ($hostname) - Allineamento mountpoint, SSH e root password"

    local mp_changed=0
    local current_mp0
    current_mp0="$(grep -E '^mp0:' "$conf_file" | head -n1 || true)"

    if [[ -z "$current_mp0" ]]; then
      echo "$EXPECTED_MP" >> "$conf_file"
      mp_changed=1
      step_sub "Aggiunto $EXPECTED_MP"
    elif [[ "$current_mp0" != "$EXPECTED_MP" ]]; then
      sed -i "s|^mp0:.*|$EXPECTED_MP|" "$conf_file"
      mp_changed=1
      step_sub "Aggiornato $EXPECTED_MP"
    fi

    local ct_status
    ct_status="$(pct status "$ctid" 2>/dev/null | awk '{print $2}' || echo "unknown")"

    if [[ "$mp_changed" -eq 1 ]]; then
      if [[ "$ct_status" == "running" ]]; then
        log_restart "Riavvio CT $ctid ($hostname) per attivare mp0..."
        pct reboot "$ctid" >/dev/null 2>&1 || true
        wait_ct_running "$ctid" 25 || true
      else
        log_restart "Avvio CT $ctid ($hostname)..."
        pct start "$ctid" >/dev/null 2>&1 || true
        wait_ct_running "$ctid" 20 || true
      fi
      ct_status="$(pct status "$ctid" 2>/dev/null | awk '{print $2}' || echo "unknown")"
    fi

    if [[ "$ct_status" != "running" ]]; then
      local ip_addr
      ip_addr="$(get_ct_ip "$ctid")"
      log_absent "CT $ctid ($hostname) fermo (IP config: ${ip_addr})"
      report_rows+=("${ctid}|${hostname}|${ip_addr}|STOPPED|NO|N/A")
      continue
    fi

    local pass_ok=0 ssh_cfg_ok=0
    if pct exec "$ctid" -- bash -c "printf 'root:%s\n' '$host_root_hash' | chpasswd -e" >/dev/null 2>&1; then
      pass_ok=1
    fi

    pct exec "$ctid" -- bash -c "
      mkdir -p /root/.ssh && chmod 700 /root/.ssh
      touch /root/.ssh/authorized_keys && chmod 600 /root/.ssh/authorized_keys
      grep -qxF '$pub_key_content' /root/.ssh/authorized_keys || echo '$pub_key_content' >> /root/.ssh/authorized_keys
      if [ -f '$SSHD_CONFIG' ]; then
        if grep -Eq '^[#[:space:]]*PermitRootLogin\b' '$SSHD_CONFIG'; then
          sed -i -E 's/^[#[:space:]]*PermitRootLogin\b.*/PermitRootLogin yes/' '$SSHD_CONFIG'
        else
          echo 'PermitRootLogin yes' >> '$SSHD_CONFIG'
        fi
      fi
      systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null || service ssh restart 2>/dev/null || true
    " >/dev/null 2>&1 && ssh_cfg_ok=1

    local ramdisk_ok=0
    if pct exec "$ctid" -- bash -c "grep -qE '[^[:space:]]+[[:space:]]+/mnt/ramdisk[[:space:]]' /proc/mounts" >/dev/null 2>&1; then
      ramdisk_ok=1
    fi

    local ip_addr
    ip_addr="$(get_ct_ip "$ctid")"

    local ssh_test_ok=0
    if [[ "$ip_addr" != "N/D" && "$ssh_cfg_ok" -eq 1 ]]; then
      if ssh -i "$ssh_key" -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout="$SSH_CONNECT_TIMEOUT" "root@${ip_addr}" "echo OK" >/dev/null 2>&1; then
        ssh_test_ok=1
      fi
    fi

    log_passed "CT $ctid ($hostname) — IP: ${ip_addr} | tmpfs: $([[ "$ramdisk_ok" -eq 1 ]] && echo "OK" || echo "NO") | SSH: $([[ "$ssh_test_ok" -eq 1 ]] && echo "OK" || echo "FAIL")"
    report_rows+=("${ctid}|${hostname}|${ip_addr}|RUNNING|$([[ "$ramdisk_ok" -eq 1 ]] && echo "OK" || echo "NO")|$([[ "$ssh_test_ok" -eq 1 ]] && echo "OK" || echo "FAIL")")
  done

  step_main "Autoscan automatico servizi e popolamento config.json per CT 100..118"
  python3 "$ORCH_APP" --autoscan-only | while IFS= read -r line; do
    step_sub "$line"
  done

  echo -e "\n${C_REP_MAIN}====================================================================================================${C_NC}"
  echo -e "${C_REP_MAIN}                                REPORT STATO STACK CONTAINER LXC                                    ${C_NC}"
  echo -e "${C_REP_MAIN}====================================================================================================${C_NC}"
  printf "${C_REP_MAIN}%-6s %-22s %-18s %-12s %-10s %-8s${C_NC}\n" "CTID" "HOSTNAME" "IP CONTAINER" "STATO" "RAMDISK" "SSH"
  echo -e "${C_REP_SUB}----------------------------------------------------------------------------------------------------${C_NC}"
  for row in "${report_rows[@]}"; do
    IFS='|' read -r r_ctid r_host r_ip r_st r_rd r_ssh <<< "$row"
    printf "${C_REP_SUB}%-6s${C_NC} ${C_REP_HL}%-22s${C_NC} ${C_REP_HL}%-18s${C_NC} ${C_REP_MAIN}%-12s %-10s %-8s${C_NC}\n" \
      "$r_ctid" "$r_host" "$r_ip" "$r_st" "$r_rd" "$r_ssh"
  done
  echo -e "${C_REP_MAIN}====================================================================================================${C_NC}"

  local manager_base_url="http://${host_ip}:${web_port}"
  local manager_auth_url="http://${host_ip}:${web_port}/?token=${web_token}"

  echo -e "\n${C_TUI}====================================================================================================${C_NC}"
  echo -e "${C_TUI}                      PROXMOX RAMDISK ORCHESTRATOR — ENDPOINT WEBUI & CLI                           ${C_NC}"
  echo -e "${C_TUI}====================================================================================================${C_NC}"
  echo -e "${C_TUI}  WebUI Dashboard       : ${manager_base_url}${C_NC}"
  echo -e "${C_TUI}  WebUI Auth URL        : ${manager_auth_url}${C_NC}"
  echo -e "${C_TUI}  API Access Token      : ${web_token}${C_NC}"
  echo -e "${C_TUI}  Debug Install Log     : $0 --debug${C_NC}"
  echo -e "${C_TUI}  Rimozione Completa    : $0 --remove${C_NC}"
  echo -e "${C_TUI}====================================================================================================${C_NC}\n"

  open_service_in_firefox "$manager_auth_url"
}

run_ramdisk_lxc_setup_and_report
