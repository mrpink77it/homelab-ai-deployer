#!/bin/bash
set -u

# ==============================================================================
# Proxmox RAMDisk Orchestrator Installer + Unsloth RAMDisk & Boot Restore
# Percorso target: proxmox-ramdisk/install-ramdisk-orchestrator_2.sh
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

DEFAULT_WEB_PORT="${WEB_PORT:-8192}"
DEFAULT_CTID="${TARGET_CTID:-107}"
DEFAULT_ENDPOINT="${ENDPOINT_URL:-http://192.168.1.217:8888/v1}"
DEFAULT_CONFIG_PATH_IN_CT="${CONFIG_PATH_IN_CT:-/opt/unsloth.env}"
DEFAULT_SERVICE_NAME="${SERVICE_NAME:-unsloth}"
DEFAULT_RAMDISK_MAX_GB="${RAMDISK_MAX_GB:-40}"
DEFAULT_GPU_VRAM_MAX_GB="${GPU_VRAM_MAX_GB:-16}"

: "${DEFAULT_WEB_PORT:=8192}"
: "${DEFAULT_CTID:=107}"
: "${DEFAULT_ENDPOINT:=http://192.168.1.217:8888/v1}"
: "${DEFAULT_CONFIG_PATH_IN_CT:=/opt/unsloth.env}"
: "${DEFAULT_SERVICE_NAME:=unsloth}"
: "${DEFAULT_RAMDISK_MAX_GB:=40}"
: "${DEFAULT_GPU_VRAM_MAX_GB:=16}"

C_ABSENT='\033[1;31m'       # Assente -> Rosso
C_RESTART='\033[38;5;208m'   # Riavvio -> Arancione
C_PASSED='\033[1;32m'       # Ciclo passato -> Verde
C_TUI='\033[1;37m'          # TUI -> Bianco
C_DEBUG='\033[0;90m'        # Debug -> Grigio
C_STEP_MAIN='\033[1;37m'    # Step -> Bianco
C_STEP_SUB='\033[0;90m'     # Step -> Grigio
C_REP_MAIN='\033[1;37m'     # Report neutro -> Bianco
C_REP_SUB='\033[0;90m'      # Report neutro -> Grigio
C_REP_HL='\033[1;36m'       # Report -> Evidenziazione SOLO nome CT e IP
C_NC='\033[0m'

tui_banner() {
  echo -e "\n${C_TUI}================================================================================${C_NC}"
  echo -e "${C_TUI}  $1${C_NC}"
  echo -e "${C_TUI}================================================================================${C_NC}"
}

tui_line() {
  echo -e "${C_TUI}[TUI] $1${C_NC}"
}

step_main() {
  echo -e "${C_STEP_MAIN}[STEP] $1${C_NC}"
}

step_sub() {
  echo -e "${C_STEP_SUB}  -> $1${C_NC}"
}

dbg() {
  echo -e "${C_DEBUG}[DEBUG] $1${C_NC}"
}

log_absent() {
  echo -e "${C_ABSENT}[ASSENTE] $1${C_NC}"
}

log_restart() {
  echo -e "${C_RESTART}[RIAVVIO] $1${C_NC}"
}

log_passed() {
  echo -e "${C_PASSED}[CICLO PASSATO] $1${C_NC}"
}

if [[ "$(id -u)" -ne 0 ]]; then
  log_absent "Esegui questo script come root sull'host Proxmox."
  exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
  log_absent "python3 non trovato sull'host Proxmox."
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
  step_main "Configurazione /usr/local/bin/mount-ramdisk.sh e ramdisk-init.service"

  cat > "$MOUNT_SCRIPT" <<'EOF'
#!/bin/bash
mkdir -p /mnt/ramdisk/models /mnt/ramdisk/workspace
chmod 775 /mnt/ramdisk /mnt/ramdisk/models /mnt/ramdisk/workspace
chown -R 100000:100000 /mnt/ramdisk/workspace
chmod -R 775 /mnt/ramdisk/models
EOF
  chmod 755 "$MOUNT_SCRIPT"
  step_sub "Aggiornato $MOUNT_SCRIPT"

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
  step_sub "Aggiornato $INIT_SERVICE"

  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl enable ramdisk-init.service >/dev/null 2>&1 || true
  systemctl start ramdisk-init.service >/dev/null 2>&1 || "$MOUNT_SCRIPT"
  step_sub "Abilitato ed eseguito ramdisk-init.service"
}

ensure_host_ramdisk_mount() {
  local size_gb="${1:-${DEFAULT_RAMDISK_MAX_GB}}"
  local fstab_line="tmpfs /mnt/ramdisk tmpfs defaults,size=${size_gb}G,mode=0775 0 0"

  step_main "Configurazione e verifica montaggio tmpfs su /mnt/ramdisk in /etc/fstab"
  mkdir -p /mnt/ramdisk
  touch /etc/fstab

  if grep -Eq '^[^#]*[[:space:]]/mnt/ramdisk[[:space:]]' /etc/fstab; then
    sed -i -E "s|^[^#]*[[:space:]]/mnt/ramdisk[[:space:]].*|${fstab_line}|" /etc/fstab
    step_sub "Aggiornata voce /mnt/ramdisk in /etc/fstab (size=${size_gb}G)"
  else
    log_absent "Voce /mnt/ramdisk assente in /etc/fstab: aggiungo tmpfs (${size_gb}G)"
    echo "$fstab_line" >> /etc/fstab
    step_sub "Aggiunta voce /mnt/ramdisk in /etc/fstab"
  fi

  systemctl daemon-reload >/dev/null 2>&1 || true

  local cur_fstype
  cur_fstype="$(findmnt -n -o FSTYPE /mnt/ramdisk 2>/dev/null | tail -n1 || true)"
  if [[ "$cur_fstype" != "tmpfs" ]]; then
    log_restart "Montaggio /mnt/ramdisk come tmpfs (${size_gb}G)..."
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
    step_sub "Verificato montaggio /mnt/ramdisk: fstype=${cur_fstype} ($(findmnt -n -o SOURCE,SIZE,AVAIL /mnt/ramdisk 2>/dev/null | tr -s ' ' | head -n1))"
    return 0
  else
    log_absent "Verifica fallita: /mnt/ramdisk non risulta montato come tmpfs (fstype=${cur_fstype:-none})"
    return 1
  fi
}

remove_ramdisk_from_all_lxc() {
  tui_banner "RIMOZIONE MOUNTPOINT /mnt/ramdisk DAI CONTAINER LXC"

  mapfile -t conf_files < <(find "$LXC_CONF_DIR" -maxdepth 1 -type f -name "*.conf" | sort -V)
  dbg "Trovati ${#conf_files[@]} file .conf in ${LXC_CONF_DIR}"

  if [[ "${#conf_files[@]}" -eq 0 ]]; then
    log_absent "Nessun file di configurazione trovato in ${LXC_CONF_DIR}."
    return 0
  fi

  for conf_file in "${conf_files[@]}"; do
    local ctid hostname was_running
    ctid="$(basename "$conf_file" .conf)"
    hostname="$(awk -F': ' '/^hostname:/ {print $2}' "$conf_file" | tr -d '[:space:]')"
    [[ -z "$hostname" ]] && hostname="ct-$ctid"

    step_main "CT $ctid ($hostname) - Verifica $conf_file"
    dbg "Controllo mountpoint /mnt/ramdisk per CT $ctid"

    if grep -Eq '^mp[0-9]+:.*(/mnt/ramdisk)' "$conf_file"; then
      was_running=0
      if [[ "$(pct status "$ctid" 2>/dev/null | awk '{print $2}')" == "running" ]]; then
        was_running=1
        log_restart "Spegnimento container $ctid ($hostname) in corso..."
        pct shutdown "$ctid" --timeout 30 >/dev/null 2>&1 || pct stop "$ctid" >/dev/null 2>&1 || true
        sleep 2
      fi

      step_sub "Rimozione mountpoint /mnt/ramdisk da $conf_file"
      sed -i -E '/^mp[0-9]+:.*(\/mnt\/ramdisk)/d' "$conf_file"

      if [[ "$was_running" -eq 1 ]]; then
        log_restart "Riavvio container $ctid ($hostname) senza mountpoint /mnt/ramdisk..."
        pct start "$ctid" >/dev/null 2>&1 || true
        wait_ct_running "$ctid" 20 || true
        log_passed "CT $ctid ($hostname) riavviato senza /mnt/ramdisk."
      else
        log_passed "Mountpoint /mnt/ramdisk rimosso da CT $ctid ($hostname) (lasciato spento)."
      fi
    else
      step_sub "Nessun mountpoint /mnt/ramdisk presente in $conf_file"
    fi
  done

  tui_line "Rimozione RAMDisk e aggiornamento container LXC completati."
}

uninstall_orchestrator_and_ramdisk() {
  tui_banner "DISINSTALLAZIONE RAMDISK ORCHESTRATOR E PULIZIA RAMDISK"

  if systemctl list-unit-files | grep -q '^ramdisk-orchestrator.service'; then
    log_restart "Arresto e disabilitazione ramdisk-orchestrator.service..."
    systemctl stop ramdisk-orchestrator.service >/dev/null 2>&1 || true
    systemctl disable ramdisk-orchestrator.service >/dev/null 2>&1 || true
  else
    log_absent "Unit ramdisk-orchestrator.service non presente."
  fi

  if systemctl list-unit-files | grep -q '^ramdisk-init.service'; then
    systemctl disable ramdisk-init.service >/dev/null 2>&1 || true
  fi

  if systemctl list-unit-files | grep -q '^ramdisk-unsloth-restore.service'; then
    systemctl disable ramdisk-unsloth-restore.service >/dev/null 2>&1 || true
  fi

  step_main "Rimozione unit, hook, script init e file orchestratore"
  rm -f "$ORCH_SERVICE" "$INIT_SERVICE" "$MOUNT_SCRIPT" "$RESTORE_SERVICE" "$RESTORE_HOOK"
  systemctl daemon-reload >/dev/null 2>&1 || true
  dbg "Ricaricato daemon systemd"

  if [[ -d "$ORCH_DIR" ]]; then
    rm -rf "$ORCH_DIR"
    step_sub "Rimossa directory $ORCH_DIR"
  else
    log_absent "Directory $ORCH_DIR non trovata"
  fi

  remove_ramdisk_from_all_lxc

  if mountpoint -q /mnt/ramdisk 2>/dev/null; then
    umount /mnt/ramdisk >/dev/null 2>&1 || umount -l /mnt/ramdisk >/dev/null 2>&1 || true
    step_sub "Smontato /mnt/ramdisk sull'host"
  else
    log_absent "/mnt/ramdisk non montato sull'host"
  fi

  if grep -Eq '[[:space:]]/mnt/ramdisk[[:space:]]' /etc/fstab 2>/dev/null; then
    sed -i -E '/[[:space:]]\/mnt\/ramdisk[[:space:]]/d' /etc/fstab
    systemctl daemon-reload >/dev/null 2>&1 || true
    step_sub "Rimossa voce /mnt/ramdisk da /etc/fstab"
  fi

  log_passed "Disinstallazione completata."
  exit 0
}

for arg in "$@"; do
  case "$arg" in
    --remove|-r|remove|uninstall)
      uninstall_orchestrator_and_ramdisk
      ;;
    --help|-h)
      tui_line "Uso: $0 [--remove]"
      step_main "Opzioni disponibili"
      step_sub "(nessun argomento) : Installa/aggiorna RAMDisk Orchestrator per Unsloth"
      step_sub "--remove           : Rimuove servizio, hook, mountpoint LXC e RAMDisk"
      exit 0
      ;;
  esac
done

ensure_boot_restore_hook() {
  step_main "Configurazione ripristino automatico configurazione Unsloth al riavvio host"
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
  step_sub "Abilitato ${RESTORE_SERVICE}"
}

ensure_orchestrator_files() {
  step_main "Preparazione directory e file di RAMDisk Orchestrator (Unsloth)"
  mkdir -p "$ORCH_DIR" /var/backups/unsloth-configs

  if [[ ! -f "$ORCH_CFG" ]]; then
    log_absent "File $ORCH_CFG non trovato: generazione nuova configurazione."
    local gen_token
    if command -v openssl >/dev/null 2>&1; then
      gen_token="$(openssl rand -hex 24)"
    else
      gen_token="RDK-$(date +%s)-$$"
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
  }
}
EOF
    chmod 600 "$ORCH_CFG"
    step_sub "Creato $ORCH_CFG con token generato"
  else
    step_sub "Preservato $ORCH_CFG esistente e rimossa eventuale sezione hermes"
    python3 - <<PYEOF
import json
path = "${ORCH_CFG}"
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)
data.pop("hermes", None)
data.setdefault("listen_host", "0.0.0.0")
data.setdefault("listen_port", ${DEFAULT_WEB_PORT})
data.setdefault("ramdisk_models_dir", "/mnt/ramdisk/models")
data.setdefault("ramdisk_workspace_dir", "/mnt/ramdisk/workspace")
data.setdefault("ramdisk_config_dir", "/mnt/ramdisk/config")
data.setdefault("projects_ctid", "106")
data.setdefault("backup_dir", "/var/backups/unsloth-configs")
data.setdefault("max_backups", 10)
data.setdefault("ramdisk_max_gb", ${DEFAULT_RAMDISK_MAX_GB})
data.setdefault("gpu_vram_max_gb", ${DEFAULT_GPU_VRAM_MAX_GB})

u = data.setdefault("unsloth", {})
u.setdefault("transport", "pct")
u.setdefault("ctid", "${DEFAULT_CTID}")
u.setdefault("endpoint_url", "${DEFAULT_ENDPOINT}")
u.setdefault("api_token", "")
u.setdefault("config_path_in_ct", "${DEFAULT_CONFIG_PATH_IN_CT}")
u.setdefault("service_name", "${DEFAULT_SERVICE_NAME}")
u.setdefault("hf_cache_host_path", f"/rpool/data/subvol-{u.get('ctid', '${DEFAULT_CTID}')}-disk-0/opt/unsloth_data/huggingface/hub")
u.setdefault("ssh_user", "root")
u.setdefault("ssh_host", "")
u.setdefault("ssh_port", 22)
u.setdefault("ssh_password", "")

with open(path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
PYEOF
    chmod 600 "$ORCH_CFG"
  fi

  local cfg_rd_gb
  cfg_rd_gb="$(python3 -c "import json; d=json.load(open('${ORCH_CFG}')); print(d.get('ramdisk_max_gb', ${DEFAULT_RAMDISK_MAX_GB}))" 2>/dev/null || echo "${DEFAULT_RAMDISK_MAX_GB}")"
  ensure_host_ramdisk_mount "$cfg_rd_gb" || exit 1
  ensure_ramdisk_init_unit
  mkdir -p /mnt/ramdisk/config
  dbg "Directory verificate: $ORCH_DIR, /mnt/ramdisk/models, /mnt/ramdisk/workspace, /mnt/ramdisk/config, /var/backups/unsloth-configs"
  sleep 1

  local tmp_app
  tmp_app="$(mktemp)"
  cat > "$tmp_app" <<'PYEOF'
#!/usr/bin/env python3
import http.server
import json
import os
import re
import shlex
import shutil
import socketserver
import subprocess
import tempfile
import urllib.error
import urllib.request
from pathlib import Path
from urllib.parse import urlparse

CONFIG_PATH = Path("/opt/ramdisk-orchestrator/config.json")
ORIG_BACKUP_PATH = Path("/var/backups/unsloth-configs/unsloth.env.orig")

ROLE_META = {
    "Coding": {
        "title": "1. Coding",
        "description": "Generazione codice, patch, test e debug sui progetti del CT 106 (Projects).",
        "folder": "/mnt/ramdisk/models",
    },
    "System Architect & Ragionamento": {
        "title": "2. System Architect & Ragionamento",
        "description": "Pianificazione architetturale, analisi multi-step e coordinamento flussi/agenti.",
        "folder": "/mnt/ramdisk/models",
    },
    "Embedding & Fast Triage": {
        "title": "3. Embedding & Fast Triage",
        "description": "Embedding vettoriali (RAG/Qdrant/SurrealDB), classificazione e routing veloce.",
        "folder": "/mnt/ramdisk/models",
    },
}


def load_config():
    cfg = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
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

    return cfg


def save_config(cfg):
    cfg.pop("hermes", None)
    CONFIG_PATH.write_text(json.dumps(cfg, indent=2), encoding="utf-8")
    os.chmod(CONFIG_PATH, 0o600)
    sync_ramdisk_config_files(cfg)


def sync_ramdisk_config_files(cfg):
    cfg_dir = Path(cfg.get("ramdisk_config_dir", "/mnt/ramdisk/config"))
    cfg_dir.mkdir(parents=True, exist_ok=True)
    for stale in ("hermes.json",):
        stale_fp = cfg_dir / stale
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


def run_cmd(cmd):
    return subprocess.run(cmd, text=True, capture_output=True)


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


def _resolve_target_path(fp: Path, ct_rootfs=None):
    """Risolve un file o symlink (inclusi link assoluti interni al rootfs del CT) al Path reale sull'host."""
    try:
        resolved = Path(os.path.realpath(fp))
        if resolved.exists():
            return resolved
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
                    candidate = Path(os.path.realpath(root_base / raw_link.lstrip("/")))
                    if candidate.exists():
                        return candidate
        except OSError:
            pass
    return None


def _resolve_target_stat(fp: Path, ct_rootfs=None):
    target = _resolve_target_path(fp, ct_rootfs=ct_rootfs)
    if target is None:
        return None
    try:
        return os.stat(target, follow_symlinks=True)
    except OSError:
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
            import stat as stat_mod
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


def role_folder_for(role):
    return "/mnt/ramdisk/models"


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
            found[mid] = {
                "path": full_path,
                "size_bytes": sz_b,
                "size_gb": sz_gb,
            }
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
        logs.append(f"Salvato backup configurazione originale Unsloth in {ORIG_BACKUP_PATH}")


def _restore_original_unsloth_env(u, logs):
    env_path = u.get("config_path_in_ct", "/opt/unsloth.env")
    svc_name = u.get("service_name", "unsloth")
    ctid = str(u.get("ctid", "107"))
    restored = False
    if ORIG_BACKUP_PATH.exists() and u.get("transport", "pct") == "pct":
        push_res = run_cmd(["pct", "push", ctid, str(ORIG_BACKUP_PATH), env_path])
        if push_res.returncode == 0:
            restored = True
            logs.append(f"Ripristinata configurazione originale da {ORIG_BACKUP_PATH} in {env_path}")

    if not restored:
        q_env = shlex.quote(env_path)
        cmd = (
            f"mkdir -p \"$(dirname {q_env})\" && "
            f"touch {q_env} && "
            f"grep -vE '^(HF_HUB_CACHE|RAMDISK_ACTIVE|RAMDISK_MODELS|RAMDISK_ROLE_FOLDERS)=' {q_env} > {q_env}.tmp || true; "
            f"{{ cat {q_env}.tmp; echo 'HF_HUB_CACHE=/opt/unsloth_data/huggingface/hub'; echo 'RAMDISK_ACTIVE=0'; }} > {q_env} && "
            f"rm -f {q_env}.tmp"
        )
        res = _exec_in_ct(u, cmd)
        if res.returncode == 0:
            logs.append(f"Ripristinati parametri locali predefiniti in {env_path} (RAMDISK_ACTIVE=0)")
        else:
            logs.append(f"Avviso ripristino {env_path}: {res.stderr.strip() or res.stdout.strip()}")

    rst_res = _exec_in_ct(
        u,
        f"(systemctl restart {shlex.quote(svc_name)} 2>/dev/null || service {shlex.quote(svc_name)} restart 2>/dev/null || true)",
    )
    if rst_res.returncode == 0:
        logs.append(f"Riavviato servizio {svc_name} con configurazione originale")


def test_connection_and_paths(u, label="unsloth"):
    logs = []
    ok = True
    transport = u.get("transport", "pct")
    ctid = str(u.get("ctid", "107"))
    svc_name = u.get("service_name", "unsloth")
    env_path = u.get("config_path_in_ct", "/opt/unsloth.env")
    host_cache = u.get("hf_cache_host_path", "")
    ep = u.get("endpoint_url", "").rstrip("/")

    if host_cache:
        if Path(host_cache).exists():
            logs.append(f"[OK] [{label}] Cache Host presente sull'host: {host_cache}")
        else:
            logs.append(f"[WARN] [{label}] Cache Host non trovata sull'host: {host_cache}")

    if transport == "ssh":
        if not u.get("ssh_host"):
            logs.append(f"[ERR] [{label}] Trasporto SSH selezionato ma SSH Host e vuoto.")
            ok = False
        else:
            res = _exec_in_ct(
                u,
                f"echo CONN_OK; ls -la {shlex.quote(env_path)} 2>/dev/null || true; systemctl is-active {shlex.quote(svc_name)} 2>/dev/null || true",
            )
            if res.returncode == 0:
                logs.append(f"[OK] [{label}] Connessione SSH riuscita verso {u.get('ssh_user','root')}@{u.get('ssh_host')}:{u.get('ssh_port',22)}")
            else:
                logs.append(f"[ERR] [{label}] Connessione SSH fallita: {res.stderr.strip() or res.stdout.strip()}")
                ok = False
    else:
        st_res = run_cmd(["pct", "status", ctid])
        if st_res.returncode == 0 and "running" in st_res.stdout:
            logs.append(f"[OK] [{label}] Container LXC {ctid} in esecuzione ({st_res.stdout.strip()})")
            ex_res = _exec_in_ct(
                u,
                f"df -h /mnt/ramdisk 2>/dev/null || true; systemctl is-active {shlex.quote(svc_name)} 2>/dev/null || service {shlex.quote(svc_name)} status 2>/dev/null | head -n1 || true",
            )
            if ex_res.returncode == 0 and ex_res.stdout.strip():
                for ln in ex_res.stdout.strip().splitlines():
                    logs.append(f"[CT {ctid}] {ln}")
        else:
            logs.append(f"[ERR] [{label}] Container LXC {ctid} non attivo o non raggiungibile: {st_res.stderr.strip() or st_res.stdout.strip()}")
            ok = False

    if ep:
        req = urllib.request.Request(f"{ep}/models")
        if u.get("api_token"):
            req.add_header("Authorization", f"Bearer {u['api_token']}")
        try:
            with urllib.request.urlopen(req, timeout=2.5) as resp:
                data = json.loads(resp.read().decode("utf-8"))
                cnt = len(data.get("data", []))
                logs.append(f"[OK] [{label}] Endpoint API raggiungibile ({ep}/models) - {cnt} modelli esposti")
        except Exception as exc:
            logs.append(f"[WARN] [{label}] Endpoint API {ep}/models non raggiungibile ora: {exc}")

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
        logs.append(f"Appiattita sottocartella {child.name} in {rd_models}")


def _has_broken_symlinks(path_obj: Path) -> bool:
    if not path_obj.exists() and not os.path.islink(path_obj):
        return True
    if os.path.islink(path_obj) and not path_obj.exists():
        return True
    if path_obj.is_dir():
        for root, dirs, files in os.walk(path_obj, followlinks=False):
            for name in dirs + files:
                p = Path(root) / name
                if os.path.islink(p) and not p.exists():
                    return True
    return False


def _copy_model_fully_to_ramdisk(src: Path, dst: Path, ct_rootfs=None):
    """
    Copia fisicamente il modello in RAMDisk risolvendo ogni symlink al file reale
    e mantenendo i symlink interni di snapshots/ verso i blobs locali in RAMDisk
    senza duplicare i pesi.
    """
    if ct_rootfs is None:
        ct_rootfs = _detect_ct_rootfs(src)

    real_src = _resolve_target_path(src, ct_rootfs=ct_rootfs)
    if real_src is None or not real_src.exists():
        raise FileNotFoundError(f"Sorgente non trovata o link rotto: {src}")

    if real_src.is_file():
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(real_src, dst)
        shutil.copystat(real_src, dst)
        return

    dst.mkdir(parents=True, exist_ok=True)
    copied_by_real_target = {}

    for root, dirs, files in os.walk(src, followlinks=False):
        rel_root = Path(root).relative_to(src)
        target_dir = dst / rel_root
        target_dir.mkdir(parents=True, exist_ok=True)

        for dname in list(dirs):
            s_dir = Path(root) / dname
            if os.path.islink(s_dir):
                r_dir = _resolve_target_path(s_dir, ct_rootfs=ct_rootfs)
                if r_dir and r_dir.is_dir():
                    _copy_model_fully_to_ramdisk(r_dir, target_dir / dname, ct_rootfs=ct_rootfs)
                dirs.remove(dname)

        for fname in files:
            s_fp = Path(root) / fname
            d_fp = target_dir / fname
            r_fp = _resolve_target_path(s_fp, ct_rootfs=ct_rootfs)
            if r_fp is None or not r_fp.is_file():
                continue

            real_key = str(r_fp)
            if real_key in copied_by_real_target:
                existing_dst = copied_by_real_target[real_key]
                rel_target = os.path.relpath(existing_dst, start=d_fp.parent)
                if d_fp.exists() or os.path.islink(d_fp):
                    _remove_path(d_fp)
                os.symlink(rel_target, d_fp)
            else:
                shutil.copyfile(r_fp, d_fp)
                shutil.copystat(r_fp, d_fp)
                copied_by_real_target[real_key] = d_fp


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
    ct_rootfs = _get_ct_rootfs_on_host(ctid, hint_path=host_cache_str)
    copied = []
    removed = []

    _backup_original_unsloth_env(u, logs)

    selected_set = set(selected_models or [])
    if not selected_set:
        logs.append("Attenzione: nessun modello selezionato nella WebUI.")

    if clean_unselected and rd_models.exists():
        for entry in list(rd_models.iterdir()):
            if entry.name.startswith("models--"):
                mid = entry.name[len("models--"):].replace("--", "/")
                if mid not in selected_set:
                    _remove_path(entry)
                    removed.append(mid)
                    logs.append(f"Rimosso da RAMDisk (non selezionato): {mid}")
            elif entry.is_file() and entry.suffix.lower() in (".gguf", ".safetensors"):
                if entry.stem not in selected_set and entry.name not in selected_set:
                    _remove_path(entry)
                    removed.append(entry.stem)
                    logs.append(f"Rimosso file modello da RAMDisk (non selezionato): {entry.name}")

    ct_sources = _find_model_sources_in_ct(u)
    target_destinations = set()

    for mid in selected_set:
        safe_name = "models--" + mid.replace("/", "--")
        dst = rd_models / safe_name

        if dst.exists() or os.path.islink(dst):
            sz_existing = get_dir_size_bytes(str(dst))
            if sz_existing > 0 and not _has_broken_symlinks(dst):
                target_destinations.add(str(dst.resolve()))
                logs.append(f"Gia presente in RAMDisk ({rd_models}): {mid} ({round(sz_existing / (1024**3), 2)} GB)")
                continue
            else:
                _remove_path(dst)
                logs.append(f"Rimossa copia incompleta o con link rotti per {mid}, procedo con copia fisica completa...")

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
            src_bytes = get_dir_size_bytes(str(direct_src), ct_rootfs=ct_rootfs)
            final_dst = (rd_models / direct_src.name) if direct_src.is_file() else dst
            try:
                _copy_model_fully_to_ramdisk(direct_src, final_dst, ct_rootfs=ct_rootfs)
                target_destinations.add(str(final_dst.resolve()))
                copied.append(mid)
                logs.append(
                    f"Copiato fisicamente in RAMDisk da host ZFS ({direct_src}) -> {final_dst}: "
                    f"{mid} ({round(src_bytes / (1024**3), 2)} GB)"
                )
            except Exception as exc:
                _remove_path(final_dst)
                logs.append(f"[ERR] Errore copia fisica in RAMDisk per {mid}: {exc}")
        elif mid in ct_sources:
            ct_meta = ct_sources[mid]
            ct_src = ct_meta["path"] if isinstance(ct_meta, dict) else ct_meta
            tmp_stage = Path(tempfile.mkdtemp(prefix="rd_stage_", dir="/mnt/ramdisk"))
            staged_target = tmp_stage / Path(ct_src).name
            cp_res = run_cmd(["pct", "pull", ctid, ct_src, str(staged_target)])
            if cp_res.returncode == 0 and staged_target.exists():
                try:
                    final_dst = (rd_models / staged_target.name) if staged_target.is_file() else dst
                    _copy_model_fully_to_ramdisk(staged_target, final_dst, ct_rootfs=ct_rootfs)
                    target_destinations.add(str(final_dst.resolve()))
                    copied.append(mid)
                    logs.append(f"Copiato fisicamente dal CT {ctid} ({ct_src}) in {final_dst}: {mid}")
                except Exception as exc:
                    _remove_path(final_dst)
                    logs.append(f"[ERR] Errore spostamento in {rd_models} per {mid}: {exc}")
            else:
                logs.append(f"[ERR] Impossibile prelevare {ct_src} dal CT {ctid}: {cp_res.stderr.strip() or cp_res.stdout.strip()}")
            shutil.rmtree(tmp_stage, ignore_errors=True)
        else:
            logs.append(f"[ERR] Sorgente non trovata su host ne su CT ({ctid}) per: {mid}")

    env_path = u.get("config_path_in_ct", "/opt/unsloth.env")
    svc_name = u.get("service_name", "unsloth")
    active_list = ",".join(sorted(selected_set))
    q_env = shlex.quote(env_path)
    q_svc = shlex.quote(svc_name)
    q_models_dir = shlex.quote(str(rd_models))
    q_active = shlex.quote(active_list)
    remote_cmd = (
        f"mkdir -p \"$(dirname {q_env})\" && "
        f"touch {q_env} && "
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
        logs.append(f"Avviso esecuzione nel CT ({svc_name}): {res.stderr.strip() or res.stdout.strip()}")
    else:
        logs.append(f"Aggiornato {env_path} e riavviato servizio {svc_name}")

    return {
        "ok": True,
        "copied": copied,
        "removed": removed,
        "logs": logs,
    }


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
    logs.append(f"Scaricata RAMDisk ({len(removed)} modelli rimossi)")
    _restore_original_unsloth_env(cfg.get("unsloth", {}), logs)
    return {"ok": True, "removed": removed, "logs": logs}


HTML_PAGE = r"""<!DOCTYPE html>
<html lang="it">
<head>
  <meta charset="utf-8" />
  <title>RAMDisk Orchestrator &amp; Unsloth Manager</title>
  <style>
    * { box-sizing: border-box; }
    body { font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace; background: #0b1120; color: #e2e8f0; margin: 0; padding: 18px; }
    .topbar { display: flex; flex-wrap: wrap; justify-content: space-between; align-items: center; gap: 12px; background: #111827; border: 1px solid #334155; border-radius: 6px; padding: 14px 18px; margin-bottom: 14px; }
    h1 { margin: 0 0 4px 0; font-size: 18px; color: #38bdf8; letter-spacing: 0.5px; }
    .stats { font-size: 12px; color: #94a3b8; }
    .controls { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }
    button { background: #0284c7; color: #ffffff; border: 1px solid #38bdf8; border-radius: 4px; padding: 7px 12px; font-family: inherit; font-size: 12px; font-weight: 700; cursor: pointer; }
    button:hover { background: #0369a1; }
    button.secondary { background: #1e293b; border-color: #475569; color: #e2e8f0; }
    button.secondary:hover { background: #334155; }
    button.danger { background: #991b1b; border-color: #f87171; }
    button.danger:hover { background: #7f1d1d; }
    .toolbar { display: flex; flex-wrap: wrap; gap: 10px; align-items: center; background: #111827; border: 1px solid #334155; border-radius: 6px; padding: 12px 16px; margin-bottom: 16px; }
    .toolbar input, .toolbar select { background: #0f172a; color: #f8fafc; border: 1px solid #475569; border-radius: 4px; padding: 6px 10px; font-family: inherit; font-size: 12px; }
    .cols { display: grid; grid-template-columns: repeat(3, minmax(300px, 1fr)); gap: 14px; margin-bottom: 16px; }
    @media (max-width: 1024px) { .cols { grid-template-columns: 1fr; } }
    .card { background: #111827; border: 1px solid #334155; border-radius: 6px; padding: 14px 16px; margin-bottom: 16px; }
    .card h3 { margin: 0 0 8px 0; font-size: 14px; color: #f8fafc; border-bottom: 1px solid #1e293b; padding-bottom: 8px; }
    .role-desc { font-size: 12px; color: #94a3b8; margin: 0 0 8px 0; line-height: 1.4; }
    .role-folder { font-size: 11px; color: #7dd3fc; background: #0f172a; border: 1px solid #1e293b; border-radius: 4px; padding: 5px 8px; margin-bottom: 10px; word-break: break-all; }
    .model-list { max-height: 360px; overflow-y: auto; padding-right: 4px; }
    .model-item { display: flex; justify-content: space-between; align-items: center; gap: 8px; padding: 7px 4px; border-bottom: 1px solid #1e293b; font-size: 12px; }
    .model-name { word-break: break-word; color: #f1f5f9; }
    .model-meta { display: flex; align-items: center; gap: 6px; white-space: nowrap; }
    .tag { font-size: 10px; padding: 2px 6px; border-radius: 3px; background: #0f172a; border: 1px solid #334155; color: #94a3b8; }
    .tag.rd { border-color: #0284c7; color: #7dd3fc; }
    .size-val { color: #cbd5e1; font-weight: 700; min-width: 68px; text-align: right; }
    .size-val.zero { color: #64748b; }
    .grid-cfg { display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr)); gap: 12px; align-items: end; }
    .sub-title { font-size: 12px; color: #38bdf8; margin: 14px 0 8px 0; font-weight: 700; }
    label { font-size: 11px; color: #cbd5e1; display: flex; flex-direction: column; gap: 4px; }
    input, select { background: #0f172a; color: #f8fafc; border: 1px solid #475569; border-radius: 4px; padding: 6px 8px; font-family: inherit; font-size: 12px; width: 100%; }
    .actions-cfg { display: flex; flex-wrap: wrap; gap: 10px; margin-top: 14px; }
    pre { background: #05080f; color: #4ade80; border: 1px solid #1e293b; border-radius: 4px; padding: 12px; max-height: 240px; overflow-y: auto; font-size: 12px; margin: 0; white-space: pre-wrap; word-break: break-word; }
  </style>
</head>
<body>
  <div class="topbar">
    <div>
      <h1>RAMDISK ORCHESTRATOR</h1>
      <div class="stats" id="ramdiskStats">Caricamento stato RAMDisk...</div>
    </div>
    <div class="controls">
      <label style="flex-direction:row;align-items:center;gap:6px;font-size:12px;">
        <input type="checkbox" id="cleanUnselected" checked style="width:auto;" /> Pulisci non selezionati
      </label>
      <button id="startBtn">Carica RAMDisk</button>
      <button id="clearBtn" class="danger">Scarica RAM</button>
      <button id="refreshBtn" class="secondary">Aggiorna</button>
    </div>
  </div>

  <div class="toolbar">
    <input id="searchInput" type="search" placeholder="Cerca modello (nome, quant, repo)..." style="flex:1;min-width:220px;" />
    <select id="kindFilter" style="width:165px;">
      <option value="all">Tipo: Tutti</option>
      <option value="llm">LLM</option>
      <option value="gguf">GGUF</option>
      <option value="embedding">Embedding</option>
      <option value="multimodal">Multimodale / Audio</option>
    </select>
    <select id="quantFilter" style="width:165px;">
      <option value="all">Quant: Tutte</option>
    </select>
    <select id="sourceFilter" style="width:170px;">
      <option value="all">Origine: Tutte</option>
      <option value="ramdisk">In RAMDisk</option>
      <option value="ct_cache">Nel CT</option>
      <option value="host_cache">Cache Host</option>
      <option value="api">Solo API</option>
    </select>
    <button id="resetFiltersBtn" class="secondary">Reset Filtri</button>
  </div>

  <div class="cols">
    <div class="card">
      <h3>1. Coding</h3>
      <div class="role-desc">Generazione codice, patch, test e debug sui progetti del CT 106 (Projects).</div>
      <div class="role-folder">Folder: <code>/mnt/ramdisk/models</code></div>
      <div id="col-coding" class="model-list"></div>
    </div>
    <div class="card">
      <h3>2. System Architect &amp; Ragionamento</h3>
      <div class="role-desc">Pianificazione architetturale, analisi multi-step e coordinamento flussi/agenti.</div>
      <div class="role-folder">Folder: <code>/mnt/ramdisk/models</code></div>
      <div id="col-arch" class="model-list"></div>
    </div>
    <div class="card">
      <h3>3. Embedding &amp; Fast Triage</h3>
      <div class="role-desc">Embedding vettoriali (RAG/Qdrant/SurrealDB), classificazione e routing veloce.</div>
      <div class="role-folder">Folder: <code>/mnt/ramdisk/models</code></div>
      <div id="col-embed" class="model-list"></div>
    </div>
  </div>

  <div class="card">
    <h3>Autenticazione &amp; Connessione Unsloth</h3>
    <div class="role-folder">Configurazione persistente: <code>/opt/ramdisk-orchestrator/config.json</code> | Export RAMDisk: <code>/mnt/ramdisk/config</code></div>
    <div class="grid-cfg">
      <label>Token WebUI <input id="cfgWebToken" type="text" placeholder="incolla token da config.json" /></label>
      <label>RAMDisk Max GB <input id="cfgRamdiskMaxGb" type="number" step="1" /></label>
      <label>GPU VRAM Max GB <input id="cfgGpuMaxGb" type="number" step="0.5" /></label>
      <label>Progetti CTID <input id="cfgProjectsCtid" /></label>
    </div>

    <div class="sub-title">Unsloth (LLM / Inferenza)</div>
    <div class="grid-cfg">
      <label>Trasporto
        <select id="cfgTransport">
          <option value="pct">pct</option>
          <option value="ssh">ssh</option>
        </select>
      </label>
      <label>CTID <input id="cfgCtid" /></label>
      <label>SSH Host <input id="cfgSshHost" placeholder="opzionale per pct" /></label>
      <label>SSH Port <input id="cfgSshPort" type="number" value="22" /></label>
      <label>Endpoint API <input id="cfgEndpoint" /></label>
      <label>File nel CT <input id="cfgPathInCt" /></label>
      <label>Servizio <input id="cfgService" /></label>
      <label>Cache Host <input id="cfgCacheHost" /></label>
    </div>

    <div class="actions-cfg">
      <button id="saveCfgBtn">Salva Connessione</button>
      <button id="testConnBtn" class="secondary">Testa Connessione e Percorsi</button>
      <button id="applyTokenBtn" class="secondary">Applica Token &amp; Ricarica</button>
    </div>
  </div>

  <div class="card">
    <h3>Log Operazioni</h3>
    <pre id="logBox">Pronto.</pre>
  </div>

  <script>
    let currentModels = [];
    let checkedIds = new Set();

    function getToken() {
      const inp = document.getElementById("cfgWebToken");
      if (inp && inp.value.trim()) {
        const cleanV = inp.value.trim();
        localStorage.setItem("ramdisk_orch_token", cleanV);
        return cleanV;
      }
      const q = new URLSearchParams(window.location.search).get("token");
      if (q && q.trim()) {
        const cleanQ = q.trim();
        localStorage.setItem("ramdisk_orch_token", cleanQ);
        return cleanQ;
      }
      return (localStorage.getItem("ramdisk_orch_token") || "").trim();
    }

    function appendLog(lines) {
      const box = document.getElementById("logBox");
      const arr = Array.isArray(lines) ? lines : [String(lines)];
      box.textContent += "\\n" + arr.join("\\n");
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
          logs: data.logs || ["Errore HTTP " + res.status + ": " + (data.error || "Unauthorized")]
        };
      }
      return Object.assign({ ok: true, status: res.status }, data);
    }

    function populateQuantFilter(models) {
      const sel = document.getElementById("quantFilter");
      const prev = sel.value || "all";
      const quants = Array.from(new Set((models || []).map(m => m.quant).filter(Boolean))).sort();
      sel.innerHTML = `<option value="all">Quant: Tutte</option>` + quants.map(q => `<option value="${q}">${q}</option>`).join("");
      if (quants.includes(prev)) sel.value = prev;
    }

    function passesFilters(m) {
      const qText = (document.getElementById("searchInput").value || "").trim().toLowerCase();
      const kindVal = document.getElementById("kindFilter").value;
      const quantVal = document.getElementById("quantFilter").value;
      const srcVal = document.getElementById("sourceFilter").value;

      if (qText && !m.id.toLowerCase().includes(qText) && !(m.quant || "").toLowerCase().includes(qText)) {
        return false;
      }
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
        const emptyHtml = "<div class='model-item'>Nessun modello corrispondente ai filtri</div>";
        coding.innerHTML = emptyHtml;
        arch.innerHTML = emptyHtml;
        embed.innerHTML = emptyHtml;
        return;
      }

      for (const m of filtered) {
        const isChecked = checkedIds.has(m.id);
        const item = document.createElement("div");
        item.className = "model-item";

        const cb = document.createElement("input");
        cb.type = "checkbox";
        cb.className = "model-cb";
        cb.value = m.id;
        cb.checked = isChecked;
        cb.style.width = "auto";
        cb.addEventListener("change", () => {
          if (cb.checked) checkedIds.add(m.id);
          else checkedIds.delete(m.id);
        });

        const left = document.createElement("label");
        left.style.flexDirection = "row";
        left.style.alignItems = "center";
        left.style.gap = "8px";
        left.style.cursor = "pointer";
        left.appendChild(cb);

        const spanName = document.createElement("span");
        spanName.className = "model-name";
        spanName.textContent = m.id;
        if (m.cache_dir) spanName.title = m.cache_dir;
        left.appendChild(spanName);

        const right = document.createElement("div");
        right.className = "model-meta";

        const srcTag = document.createElement("span");
        srcTag.className = m.source === "ramdisk" ? "tag rd" : "tag";
        srcTag.textContent = m.source === "ramdisk" ? "RAMDISK" : (m.quant || m.source);
        right.appendChild(srcTag);

        const szSpan = document.createElement("span");
        const isZero = Number(m.size_bytes || 0) === 0 && Number(m.size_gb || 0) === 0;
        szSpan.className = isZero ? "size-val zero" : "size-val";
        szSpan.textContent = formatSize(m);
        right.appendChild(szSpan);

        item.appendChild(left);
        item.appendChild(right);

        if (m.role === "Coding") coding.appendChild(item);
        else if (m.role === "Embedding & Fast Triage") embed.appendChild(item);
        else arch.appendChild(item);
      }
    }

    async function loadState() {
      const data = await apiRequest("/api/state");
      if (!data.ok) {
        document.getElementById("ramdiskStats").textContent = "Errore caricamento stato (" + data.error + ") - incolla il Token WebUI in basso e clicca 'Applica Token & Ricarica'";
        appendLog(data.logs || ["Errore /api/state: " + data.error]);
        return;
      }

      const rd = data.ramdisk || {};
      const selModels = (data.models || []).filter(m => checkedIds.has(m.id));
      const peakVram = selModels.length ? Math.max(...selModels.map(m => Number(m.vram_est_gb || 0))) : 0;
      document.getElementById("ramdiskStats").textContent =
        `RAMDisk Cache: ${Number(rd.used_gb || 0).toFixed(2)} GB / ${rd.max_gb || 40} GB (Libero FS: ${Number(rd.free_fs_gb || 0).toFixed(2)} GB) | Picco VRAM: ${peakVram.toFixed(2)} / ${rd.gpu_vram_max_gb || 16} GB | Progetti CT: ${rd.projects_ctid || "106"}`;

      const cfg = data.config || {};
      const u = cfg.unsloth || {};

      if (cfg.web_token) {
        document.getElementById("cfgWebToken").value = cfg.web_token;
        localStorage.setItem("ramdisk_orch_token", cfg.web_token);
      }
      document.getElementById("cfgRamdiskMaxGb").value = cfg.ramdisk_max_gb ?? 40;
      document.getElementById("cfgGpuMaxGb").value = cfg.gpu_vram_max_gb ?? 16;
      document.getElementById("cfgProjectsCtid").value = cfg.projects_ctid || "106";

      document.getElementById("cfgTransport").value = u.transport || "pct";
      document.getElementById("cfgCtid").value = u.ctid || "107";
      document.getElementById("cfgSshHost").value = u.ssh_host || "";
      document.getElementById("cfgSshPort").value = u.ssh_port || 22;
      document.getElementById("cfgEndpoint").value = u.endpoint_url || "";
      document.getElementById("cfgPathInCt").value = u.config_path_in_ct || "/opt/unsloth.env";
      document.getElementById("cfgService").value = u.service_name || "unsloth";
      document.getElementById("cfgCacheHost").value = u.hf_cache_host_path || "";

      currentModels = data.models || [];
      if (checkedIds.size === 0) {
        checkedIds = new Set(currentModels.filter(m => m.source === "ramdisk").map(m => m.id));
      }
      populateQuantFilter(currentModels);
      renderFilteredModels();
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
      appendLog("Avvio caricamento RAMDisk in corso...");
      const data = await apiRequest("/api/start", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ models: selected, clean_unselected: clean })
      });
      appendLog(data.logs || [JSON.stringify(data)]);
      await loadState();
    });

    document.getElementById("clearBtn").addEventListener("click", async () => {
      const data = await apiRequest("/api/clear-ramdisk", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: "{}"
      });
      checkedIds.clear();
      appendLog(data.logs || [JSON.stringify(data)]);
      await loadState();
    });

    function collectConnPayload() {
      const tokVal = document.getElementById("cfgWebToken").value.trim();
      const payload = {
        ramdisk_max_gb: Number(document.getElementById("cfgRamdiskMaxGb").value || 40),
        gpu_vram_max_gb: Number(document.getElementById("cfgGpuMaxGb").value || 16),
        projects_ctid: document.getElementById("cfgProjectsCtid").value.trim() || "106",
        unsloth: {
          transport: document.getElementById("cfgTransport").value,
          ctid: document.getElementById("cfgCtid").value.trim(),
          ssh_host: document.getElementById("cfgSshHost").value.trim(),
          ssh_port: Number(document.getElementById("cfgSshPort").value || 22),
          endpoint_url: document.getElementById("cfgEndpoint").value.trim(),
          config_path_in_ct: document.getElementById("cfgPathInCt").value.trim(),
          service_name: document.getElementById("cfgService").value.trim(),
          hf_cache_host_path: document.getElementById("cfgCacheHost").value.trim()
        }
      };
      if (tokVal) {
        payload.web_token = tokVal;
        localStorage.setItem("ramdisk_orch_token", tokVal);
      }
      return payload;
    }

    document.getElementById("saveCfgBtn").addEventListener("click", async () => {
      const data = await apiRequest("/api/config", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(collectConnPayload())
      });
      appendLog(data.logs || ["Configurazione connessione salvata."]);
      await loadState();
    });

    document.getElementById("testConnBtn").addEventListener("click", async () => {
      const data = await apiRequest("/api/test-connection", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(collectConnPayload())
      });
      appendLog(data.logs || ["Test completato."]);
    });

    document.getElementById("applyTokenBtn").addEventListener("click", async () => {
      const tokVal = document.getElementById("cfgWebToken").value.trim();
      if (tokVal) localStorage.setItem("ramdisk_orch_token", tokVal);
      appendLog("Applicazione token e ricaricamento stato...");
      await loadState();
    });

    document.getElementById("refreshBtn").addEventListener("click", loadState);

    const qTok = (new URLSearchParams(window.location.search).get("token") || "").trim();
    const sTok = (localStorage.getItem("ramdisk_orch_token") || "").trim();
    const initialTok = qTok || sTok;
    if (initialTok) {
      localStorage.setItem("ramdisk_orch_token", initialTok);
      document.getElementById("cfgWebToken").value = initialTok;
    }
    loadState();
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
            })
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

        if path == "/api/test-connection":
            u_in = data.get("unsloth", {})
            u_tmp = dict(cfg.get("unsloth", {}))
            for k in ["transport", "ctid", "endpoint_url", "config_path_in_ct", "service_name", "hf_cache_host_path", "ssh_user", "ssh_host", "ssh_port", "ssh_password"]:
                if k in u_in:
                    u_tmp[k] = u_in[k]
            res_u = test_connection_and_paths(u_tmp, label="unsloth")
            self._send_json(200, {
                "ok": bool(res_u["ok"]),
                "logs": res_u["logs"],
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
            if "ramdisk_workspace_dir" in data:
                cfg["ramdisk_workspace_dir"] = str(data["ramdisk_workspace_dir"])
            if "ramdisk_config_dir" in data:
                cfg["ramdisk_config_dir"] = str(data["ramdisk_config_dir"])

            save_config(cfg)
            self._send_json(200, {
                "ok": True,
                "logs": [
                    f"Configurazione salvata in {CONFIG_PATH}.",
                    f"Esportato unsloth.json in {cfg.get('ramdisk_config_dir', '/mnt/ramdisk/config')}.",
                ],
            })
            return

        self._send_json(404, {"error": "Not found"})


def main():
    cfg = load_config()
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
    step_sub "$ORCH_APP gia aggiornato"
  fi
  sleep 1

  local tmp_svc
  tmp_svc="$(mktemp)"
  cat > "$tmp_svc" <<EOF
[Unit]
Description=Proxmox RAMDisk Orchestrator WebUI & API
After=network.target mnt-ramdisk.mount ramdisk-init.service ramdisk-unsloth-restore.service
Wants=mnt-ramdisk.mount ramdisk-init.service ramdisk-unsloth-restore.service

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
    step_sub "$ORCH_SERVICE gia aggiornato"
  fi

  ensure_boot_restore_hook

  if [[ "$svc_changed" -eq 1 ]]; then
    systemctl daemon-reload
    dbg "systemctl daemon-reload eseguito"
  fi
  log_restart "Avvio/riallineamento servizio ramdisk-orchestrator.service..."
  systemctl enable --now ramdisk-orchestrator.service >/dev/null 2>&1 || true
  if systemctl is-active --quiet ramdisk-orchestrator.service; then
    systemctl restart ramdisk-orchestrator.service >/dev/null 2>&1 || true
  fi
  sleep 1
  log_passed "Servizio ramdisk-orchestrator.service attivo e riallineato."
}

verify_install_ramdisk() {
  step_main "Verifica finale del montaggio RAMDisk su host, init e servizi"
  local fstype
  fstype="$(findmnt -n -o FSTYPE /mnt/ramdisk 2>/dev/null | tail -n1 || true)"
  if [[ "$fstype" == "tmpfs" ]]; then
    step_sub "Host /mnt/ramdisk montato come tmpfs ($(findmnt -n -o SIZE,USED,AVAIL /mnt/ramdisk 2>/dev/null | tr -s ' ' | head -n1))"
  else
    log_absent "Host /mnt/ramdisk non risulta tmpfs (fstype=${fstype:-none})"
    return 1
  fi

  if [[ -x "/usr/local/bin/mount-ramdisk.sh" ]] && systemctl is-enabled --quiet ramdisk-init.service; then
    step_sub "Script /usr/local/bin/mount-ramdisk.sh e servizio ramdisk-init.service attivi/abilitati"
  else
    log_absent "mount-ramdisk.sh o ramdisk-init.service mancanti/non abilitati"
    return 1
  fi

  if grep -Eq '^[^#]*[[:space:]]/mnt/ramdisk[[:space:]]+tmpfs[[:space:]]' /etc/fstab; then
    step_sub "Voce /mnt/ramdisk presente e valida in /etc/fstab"
  else
    log_absent "Voce /mnt/ramdisk mancante in /etc/fstab"
    return 1
  fi

  if systemctl is-active --quiet ramdisk-orchestrator.service; then
    step_sub "Servizio ramdisk-orchestrator.service attivo"
  else
    log_absent "Servizio ramdisk-orchestrator.service non attivo"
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
  local ctid="$1"
  local hostname="$2"
  local orch_tok=""
  if [[ -f "$ORCH_CFG" ]]; then
    orch_tok="$(python3 -c "import json; d=json.load(open('${ORCH_CFG}')); print(d.get('web_token', ''))" 2>/dev/null || true)"
  fi
  if [[ -n "$orch_tok" ]]; then
    echo "$orch_tok"
    return 0
  fi
  echo "CT${ctid}-${hostname//[^a-zA-Z0-9_-]/_}"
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
    log_absent "firefox-esr non trovato in /usr/bin: apri manualmente $url"
    return 0
  fi

  local target_user="alex"
  local target_uid
  target_uid="$(id -u "$target_user" 2>/dev/null || true)"
  if [[ -z "$target_uid" ]]; then
    log_absent "Utente ${target_user} non presente sul sistema"
    return 1
  fi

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
        if [[ -z "$target_disp" && -n "$s_disp" ]]; then
          target_disp="$s_disp"
        fi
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
    if [[ -z "$xauth_file" && -f "/home/${target_user}/.Xauthority" ]]; then
      xauth_file="/home/${target_user}/.Xauthority"
    fi
  fi

  if [[ -z "$dbus_addr" && -S "${runtime_dir}/bus" ]]; then
    dbus_addr="unix:path=${runtime_dir}/bus"
  fi

  dbg "Bin=${ff_bin} user=${target_user}(${target_uid}) DISPLAY=${target_disp:-none} WAYLAND=${target_wayland:-none} XAUTH=${xauth_file:-none} DBUS=${dbus_addr:-none}"

  if [[ ! -d "$runtime_dir" || ( -z "$target_disp" && -z "$target_wayland" ) ]]; then
    log_absent "Sessione KDE per ${target_user} non attiva o priva di DISPLAY/WAYLAND"
    return 1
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
  log_restart "Riavvio/avvio di ${ff_bin} per ${target_user} su KDE Plasma..."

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
    log_passed "Ciclo firefox-esr completato e attivo per ${target_user}"
    return 0
  else
    log_absent "firefox-esr non avviato per ${target_user} (vedi ${ff_log})"
    dbg "Contenuto ${ff_log}: $(cat "$ff_log" 2>/dev/null | tr '\n' ' ')"
    return 1
  fi
}

run_ramdisk_lxc_setup_and_report() {
  ensure_orchestrator_files
  verify_install_ramdisk || return 1

  local web_port="${DEFAULT_WEB_PORT}"
  local web_token=""
  if [[ -f "$ORCH_CFG" ]]; then
    web_port="$(python3 -c "import json; d=json.load(open('${ORCH_CFG}')); print(d.get('listen_port', d.get('web_port', '${web_port}')))" 2>/dev/null || echo "$web_port")"
    web_token="$(python3 -c "import json; d=json.load(open('${ORCH_CFG}')); print(d.get('web_token', ''))" 2>/dev/null || true)"
  fi
  [[ -z "$web_token" ]] && web_token="RAMDISK-LOCAL-TOKEN"

  local host_ip
  host_ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  [[ -z "$host_ip" ]] && host_ip="127.0.0.1"

  local host_root_hash
  host_root_hash="$(awk -F: '$1 == "root" {print $2}' /etc/shadow)"
  if [[ -z "$host_root_hash" || "$host_root_hash" == "!" || "$host_root_hash" == "*" ]]; then
    log_absent "Impossibile leggere l'hash password di root dall'host Proxmox."
    return 1
  fi

  step_main "Verifica chiave SSH ed25519 dell'host"
  local ssh_key="/root/.ssh/id_ed25519"
  local ssh_pub="${ssh_key}.pub"
  if [[ ! -f "$ssh_key" ]]; then
    log_absent "Chiave SSH $ssh_key assente: generazione in corso."
    mkdir -p /root/.ssh && chmod 700 /root/.ssh
    ssh-keygen -t ed25519 -N "" -f "$ssh_key" >/dev/null 2>&1
    step_sub "Generata chiave $ssh_key"
  else
    step_sub "Chiave SSH presente: $ssh_key"
  fi
  local pub_key_content
  pub_key_content="$(cat "$ssh_pub")"
  sleep 1

  mapfile -t conf_files < <(find "$LXC_CONF_DIR" -maxdepth 1 -type f -name "*.conf" | sort -V)
  local report_rows=()
  local ciclo=0

  tui_banner "PROXMOX LXC RAMDISK + SSH + ROOT SYNC & REPORT ORCHESTRATOR"

  for conf_file in "${conf_files[@]}"; do
    ciclo=$((ciclo + 1))
    local ctid hostname
    ctid="$(basename "$conf_file" .conf)"
    hostname="$(awk -F': ' '/^hostname:/ {print $2}' "$conf_file" | tr -d '[:space:]')"
    [[ -z "$hostname" ]] && hostname="ct-$ctid"

    step_main "Ciclo #${ciclo} - Container LXC $ctid ($hostname) [$conf_file]"
    dbg "Elaborazione CTID=${ctid} HOSTNAME=${hostname}"

    local mp_changed=0
    local current_mp0
    current_mp0="$(grep -E '^mp0:' "$conf_file" | head -n1 || true)"

    if [[ -z "$current_mp0" ]]; then
      log_absent "mp0 assente in $conf_file: aggiungo $EXPECTED_MP"
      echo "$EXPECTED_MP" >> "$conf_file"
      mp_changed=1
    elif [[ "$current_mp0" != "$EXPECTED_MP" ]]; then
      step_sub "mp0 diverso ('${current_mp0}'): allineo a '$EXPECTED_MP'"
      sed -i "s|^mp0:.*|$EXPECTED_MP|" "$conf_file"
      mp_changed=1
    else
      step_sub "mp0 gia allineato: $EXPECTED_MP"
    fi

    local ct_status
    ct_status="$(pct status "$ctid" 2>/dev/null | awk '{print $2}' || echo "unknown")"
    dbg "Stato iniziale CT $ctid: $ct_status (mp_changed=$mp_changed)"

    if [[ "$mp_changed" -eq 1 ]]; then
      if [[ "$ct_status" == "running" ]]; then
        log_restart "Riavvio container $ctid ($hostname) per applicare il mountpoint..."
        pct reboot "$ctid" >/dev/null 2>&1 || true
        wait_ct_running "$ctid" 25 || true
      else
        log_restart "Avvio container $ctid ($hostname)..."
        pct start "$ctid" >/dev/null 2>&1 || true
        wait_ct_running "$ctid" 20 || true
      fi
      ct_status="$(pct status "$ctid" 2>/dev/null | awk '{print $2}' || echo "unknown")"
    elif [[ "$ct_status" != "running" ]]; then
      log_restart "Container $ctid ($hostname) fermo: avvio temporaneo per configurazione..."
      pct start "$ctid" >/dev/null 2>&1 || true
      wait_ct_running "$ctid" 20 || true
      ct_status="$(pct status "$ctid" 2>/dev/null | awk '{print $2}' || echo "unknown")"
    fi

    if [[ "$ct_status" != "running" ]]; then
      local ip_addr webui_token
      ip_addr="$(get_ct_ip "$ctid")"
      webui_token="$(get_webui_token "$ctid" "$hostname")"
      log_absent "Ciclo #${ciclo} CT $ctid ($hostname) non in esecuzione (IP: ${ip_addr})"
      report_rows+=("${ctid}|${hostname}|${ip_addr}|${webui_token}|DOWN|FAIL")
      sleep 1
      continue
    fi

    local pass_ok=0 ssh_cfg_ok=0
    if pct exec "$ctid" -- bash -c "printf 'root:%s\n' '$host_root_hash' | chpasswd -e" >/dev/null 2>&1; then
      pass_ok=1
      step_sub "Password root sincronizzata su CT $ctid"
    else
      log_absent "Sincronizzazione password root fallita su CT $ctid"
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

      if command -v systemctl >/dev/null 2>&1 && systemctl list-units --type=service 2>/dev/null | grep -qE 'ssh\.service|sshd\.service'; then
        systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null || service ssh restart 2>/dev/null || true
      else
        service ssh restart 2>/dev/null || service sshd restart 2>/dev/null || /etc/init.d/ssh restart 2>/dev/null || true
      fi
    " >/dev/null 2>&1 && ssh_cfg_ok=1
    step_sub "Configurazione SSH e chiave root applicata su CT $ctid"

    local ramdisk_ok=0
    if pct exec "$ctid" -- bash -c "grep -qE '[^[:space:]]+[[:space:]]+/mnt/ramdisk[[:space:]]' /proc/mounts" >/dev/null 2>&1; then
      ramdisk_ok=1
      step_sub "Mountpoint /mnt/ramdisk attivo dentro CT $ctid"
    else
      log_absent "Mountpoint /mnt/ramdisk non montato dentro CT $ctid"
    fi

    local ip_addr webui_token
    ip_addr="$(get_ct_ip "$ctid")"
    webui_token="$(get_webui_token "$ctid" "$hostname")"
    dbg "CT $ctid IP=${ip_addr} TOKEN=${webui_token}"

    local ssh_test_ok=0
    if [[ "$ip_addr" != "N/D" && "$ssh_cfg_ok" -eq 1 ]]; then
      if ssh -i "$ssh_key" \
        -o BatchMode=yes \
        -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null \
        -o ConnectTimeout="$SSH_CONNECT_TIMEOUT" \
        "root@${ip_addr}" "echo OK" >/dev/null 2>&1; then
        ssh_test_ok=1
        step_sub "Test SSH riuscito verso ${ip_addr}"
      else
        log_absent "Test SSH fallito verso ${ip_addr}"
      fi
    fi

    if [[ "$pass_ok" -eq 1 && "$ramdisk_ok" -eq 1 && "$ssh_test_ok" -eq 1 ]]; then
      log_passed "Ciclo #${ciclo} completato per CT $ctid ($hostname) - IP: ${ip_addr}"
    else
      step_sub "Ciclo #${ciclo} terminato con verifiche parziali (pass=${pass_ok}, ramdisk=${ramdisk_ok}, ssh=${ssh_test_ok})"
    fi

    report_rows+=("${ctid}|${hostname}|${ip_addr}|${webui_token}|$([[ "$ramdisk_ok" -eq 1 ]] && echo "OK" || echo "NO")|$([[ "$ssh_test_ok" -eq 1 ]] && echo "OK" || echo "FAIL")")
    sleep 1
  done

  echo -e "\n${C_REP_MAIN}====================================================================================================${C_NC}"
  echo -e "${C_REP_MAIN}                                REPORT FINALE CONTAINER LXC                                         ${C_NC}"
  echo -e "${C_REP_MAIN}====================================================================================================${C_NC}"
  printf "${C_REP_MAIN}%-6s %-22s %-18s %-34s %-10s %-6s${C_NC}\n" "CTID" "HOSTNAME" "IP CONTAINER" "TOKEN ACCESSO WEBUI" "RAMDISK" "SSH"
  echo -e "${C_REP_SUB}----------------------------------------------------------------------------------------------------${C_NC}"

  for row in "${report_rows[@]}"; do
    IFS='|' read -r r_ctid r_host r_ip r_tok r_rd r_ssh <<< "$row"
    printf "${C_REP_SUB}%-6s${C_NC} ${C_REP_HL}%-22s${C_NC} ${C_REP_HL}%-18s${C_NC} ${C_REP_SUB}%-34s${C_NC} ${C_REP_MAIN}%-10s${C_NC} ${C_REP_MAIN}%-6s${C_NC}\n" \
      "$r_ctid" "$r_host" "$r_ip" "$r_tok" "$r_rd" "$r_ssh"
  done
  echo -e "${C_REP_MAIN}====================================================================================================${C_NC}"

  local manager_base_url="http://${host_ip}:${web_port}"
  local manager_api_url="http://${host_ip}:${web_port}/api/state"
  local manager_auth_url="http://${host_ip}:${web_port}/?token=${web_token}"

  echo -e "\n${C_TUI}====================================================================================================${C_NC}"
  echo -e "${C_TUI}                      RAMDISK MANAGER — INDIRIZZI API / WEBUI E TOKEN                              ${C_NC}"
  echo -e "${C_TUI}====================================================================================================${C_NC}"
  echo -e "${C_TUI}  RAMDisk Manager WebUI : ${manager_base_url}${C_NC}"
  echo -e "${C_TUI}  Endpoint API Stato    : ${manager_api_url}${C_NC}"
  echo -e "${C_TUI}  Token di Accesso      : ${web_token}${C_NC}"
  echo -e "${C_TUI}  URL con Token incluso : ${manager_auth_url}${C_NC}"
  echo -e "${C_TUI}  Rimozione completa    : $0 --remove${C_NC}"
  echo -e "${C_TUI}====================================================================================================${C_NC}\n"

  open_service_in_firefox "$manager_auth_url"
}

run_ramdisk_lxc_setup_and_report
