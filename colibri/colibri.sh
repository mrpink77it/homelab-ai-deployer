#!/usr/bin/env bash
set -euo pipefail

apply_en_us_utf8_env() {
  export LANG="en_US.UTF-8"
  export LC_ALL="en_US.UTF-8"
  export LC_CTYPE="en_US.UTF-8"
  export LC_NUMERIC="en_US.UTF-8"
  export LC_TIME="en_US.UTF-8"
  export LC_COLLATE="en_US.UTF-8"
  export LC_MONETARY="en_US.UTF-8"
  export LC_MESSAGES="en_US.UTF-8"
  export LC_PAPER="en_US.UTF-8"
  export LC_NAME="en_US.UTF-8"
  export LC_ADDRESS="en_US.UTF-8"
  export LC_TELEPHONE="en_US.UTF-8"
  export LC_MEASUREMENT="en_US.UTF-8"
  export LC_IDENTIFICATION="en_US.UTF-8"
  export LANGUAGE="en_US.UTF-8"
  export PYTHONIOENCODING="utf-8"
}

apply_en_us_utf8_env

SCRIPT_NAME="$(basename "$0")"
SERVICE_NAME="colibri.service"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}"
ENV_FILE="/etc/default/colibri"
WRAPPER_BIN="/usr/local/bin/colibri-service-runner"

INSTALL_DIR="${COLIBRI_INSTALL_DIR:-/opt/colibri}"
MODEL_DIR="${COLIBRI_MODEL_DIR:-/root/colibri-models}"
RUN_USER="${COLIBRI_USER:-root}"
SERVER_PORT="${COLIBRI_PORT:-8080}"
SERVER_HOST="${COLIBRI_HOST:-127.0.0.1}"

DRY_RUN=0
DEBUG_MODE=0
ACTION=""
ARG_MODEL=""
ARG_MODEL_DIR=""
ARG_PORT=""
ARG_START_NOW=0

C_RESET="\033[0m"
C_BOLD="\033[1m"
C_INFO="\033[36m"
C_OK="\033[32m"
C_WARN="\033[33m"
C_ERR="\033[31m"

log_info()  { printf "%b[INFO]%b %s\n" "$C_INFO" "$C_RESET" "$*"; }
log_ok()    { printf "%b[OK]%b %s\n" "$C_OK" "$C_RESET" "$*"; }
log_warn()  { printf "%b[WARN]%b %s\n" "$C_WARN" "$C_RESET" "$*"; }
log_err()   { printf "%b[ERRORE]%b %s\n" "$C_ERR" "$C_RESET" "$*" >&2; }

run_cmd() {
  if [[ "$DRY_RUN" -eq 1 ]]; then
    printf "%b[SIMULAZIONE]%b %s\n" "$C_WARN" "$C_RESET" "$*"
    return 0
  fi
  if [[ "$DEBUG_MODE" -eq 1 ]]; then
    printf "%b[DEBUG EXEC]%b %s\n" "$C_INFO" "$C_RESET" "$*"
  fi
  "$@"
}

run_shell() {
  local cmd_str="$1"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    printf "%b[SIMULAZIONE]%b %s\n" "$C_WARN" "$C_RESET" "$cmd_str"
    return 0
  fi
  if [[ "$DEBUG_MODE" -eq 1 ]]; then
    printf "%b[DEBUG SH]%b %s\n" "$C_INFO" "$C_RESET" "$cmd_str"
  fi
  bash -c "$cmd_str"
}

require_root() {
  if [[ "$EUID" -ne 0 ]]; then
    if [[ "$DRY_RUN" -eq 1 ]]; then
      log_warn "Simulazione senza root: alcuni check di sistema potrebbero essere limitati."
      return 0
    fi
    log_err "Questo comando richiede i privilegi di root. Esegui con: sudo ./${SCRIPT_NAME} $*"
    exit 1
  fi
}

load_existing_env() {
  if [[ -f "$ENV_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$ENV_FILE"
    INSTALL_DIR="${COLIBRI_INSTALL_DIR:-$INSTALL_DIR}"
    MODEL_DIR="${COLIBRI_MODEL_DIR:-$MODEL_DIR}"
    RUN_USER="${COLIBRI_USER:-$RUN_USER}"
    SERVER_PORT="${COLIBRI_PORT:-$SERVER_PORT}"
    SERVER_HOST="${COLIBRI_HOST:-$SERVER_HOST}"
  fi
  if [[ -n "$ARG_MODEL_DIR" ]]; then
    MODEL_DIR="$ARG_MODEL_DIR"
  fi
  if [[ -n "$ARG_PORT" ]]; then
    SERVER_PORT="$ARG_PORT"
  fi
  apply_en_us_utf8_env
  return 0
}

show_help() {
  printf "%bColibrì Service & Env Configurator (Vulkan Multi-GPU en_US.UTF-8)%b\n\n" "$C_BOLD" "$C_RESET"
  cat <<EOF
Uso:
  sudo ./${SCRIPT_NAME} [COMANDO] [OPZIONI]

Comandi:
  install          Imposta SOLO en_US.UTF-8, rileva GPU Vulkan (0,1,...,n), scrive
                   /etc/default/colibri, runner e unità systemd colibri.service.
  --reconfigure    Aggiorna variabili d'ambiente, modello, directory, porta e GPU Vulkan.
  reconfigure      Alias di --reconfigure.
  remove           Rimuove servizio systemd, runner e file di configurazione.
  uninstall        Alias di 'remove'.
  diagnose         Diagnostica locale en_US.UTF-8, GPU Vulkan, file e servizio systemd.
  doctor           Alias di 'diagnose'.
  devices          Mostra dispositivi hardware (GPU Vulkan 0..N, CPU, RAM, dischi).
  hw               Alias di 'devices'.
  help, -h, --help Mostra questo messaggio.

Opzioni:
  --simulate       Simula le operazioni senza modificare il sistema (alias: --dry-run).
  --dry-run        Simula le operazioni senza modificare il sistema.
  --debug          Attiva output di debug dettagliato.
  --model DIR      Percorso directory del modello (es. /root/colibri-models/flint-q3).
  --model-dir DIR  Directory base dei modelli (default: ${MODEL_DIR}).
  --port PORT      Porta server (default: ${SERVER_PORT}).
  --start          Avvia/riavvia colibri.service subito dopo aver scritto la configurazione.
EOF
}

configure_en_us_utf8() {
  require_root "configure_en_us_utf8"
  log_info "Impostazione ESCLUSIVA locale en_US.UTF-8 su sistema e variabili d'ambiente..."

  if ! command -v locale-gen >/dev/null 2>&1; then
    run_shell "DEBIAN_FRONTEND=noninteractive apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq locales"
  fi

  run_shell "sed -i -E 's/^[[:space:]]*([a-zA-Z0-9_@.-]+[[:space:]]+UTF-8)/# \1/' /etc/locale.gen"
  run_shell "if grep -qE '^#?[[:space:]]*en_US\\.UTF-8[[:space:]]+UTF-8' /etc/locale.gen; then sed -i -E 's/^#?[[:space:]]*(en_US\\.UTF-8[[:space:]]+UTF-8)/\1/' /etc/locale.gen; else echo 'en_US.UTF-8 UTF-8' >> /etc/locale.gen; fi"

  run_cmd locale-gen en_US.UTF-8
  run_cmd update-locale \
    LANG=en_US.UTF-8 \
    LC_ALL=en_US.UTF-8 \
    LC_CTYPE=en_US.UTF-8 \
    LC_NUMERIC=en_US.UTF-8 \
    LC_TIME=en_US.UTF-8 \
    LC_COLLATE=en_US.UTF-8 \
    LC_MONETARY=en_US.UTF-8 \
    LC_MESSAGES=en_US.UTF-8 \
    LC_PAPER=en_US.UTF-8 \
    LC_NAME=en_US.UTF-8 \
    LC_ADDRESS=en_US.UTF-8 \
    LC_TELEPHONE=en_US.UTF-8 \
    LC_MEASUREMENT=en_US.UTF-8 \
    LC_IDENTIFICATION=en_US.UTF-8 \
    LANGUAGE=en_US.UTF-8

  apply_en_us_utf8_env
  log_ok "Locale impostata esclusivamente su en_US.UTF-8."
}

detect_vulkan_gpus() {
  local gpu_count=0
  if command -v vulkaninfo >/dev/null 2>&1; then
    local current_name=""
    local current_type=""
    while IFS= read -r line; do
      if [[ "$line" =~ ^[[:space:]]*GPU[0-9]+: ]]; then
        if [[ -n "$current_name" && "$current_type" != *"PHYSICAL_DEVICE_TYPE_CPU"* ]] && \
           ! echo "$current_name" | grep -Eiq "llvmpipe|lavapipe|swiftshader|software"; then
          gpu_count=$((gpu_count + 1))
        fi
        current_name=""
        current_type=""
      elif [[ "$line" == *"deviceName"* ]]; then
        current_name="$(echo "$line" | sed -E 's/.*deviceName[[:space:]]*=[[:space:]]*//')"
      elif [[ "$line" == *"deviceType"* ]]; then
        current_type="$(echo "$line" | sed -E 's/.*deviceType[[:space:]]*=[[:space:]]*//')"
      fi
    done < <(vulkaninfo --summary 2>/dev/null || true)

    if [[ -n "$current_name" && "$current_type" != *"PHYSICAL_DEVICE_TYPE_CPU"* ]] && \
       ! echo "$current_name" | grep -Eiq "llvmpipe|lavapipe|swiftshader|software"; then
      gpu_count=$((gpu_count + 1))
    fi
  fi

  if [[ "$gpu_count" -eq 0 ]] && command -v lspci >/dev/null 2>&1; then
    gpu_count="$(lspci 2>/dev/null | grep -E -i "vga compatible controller|3d controller|display controller" | grep -viE "matrox|cirrus|virtualbox|vmware|qxl|virtio" | wc -l | tr -d ' ')"
  fi

  if [[ "${gpu_count:-0}" -le 0 ]]; then
    echo ""
    return 1
  fi

  local indices=()
  for ((i = 0; i < gpu_count; i++)); do
    indices+=("$i")
  done
  local IFS=","
  echo "${indices[*]}"
  return 0
}

print_devices_hw() {
  printf "%b=== Dispositivi Hardware e GPU Vulkan ===%b\n" "$C_BOLD" "$C_RESET"
  echo "Data: $(date '+%Y-%m-%d %H:%M:%S %Z')"
  echo "Locale: LANG=${LANG:-n/d} | LC_ALL=${LC_ALL:-n/d}"
  echo ""

  printf "%b[CPU & Memoria]%b\n" "$C_BOLD" "$C_RESET"
  lscpu 2>/dev/null | grep -E "Model name|CPU\(s\):|Architecture:" || true
  free -h 2>/dev/null || true
  echo ""

  printf "%b[Dischi & NVMe]%b\n" "$C_BOLD" "$C_RESET"
  lsblk -o NAME,TYPE,SIZE,FSTYPE,MOUNTPOINT,MODEL 2>/dev/null || true
  echo ""

  printf "%b[GPU Rilevate (PCI & Vulkan)]%b\n" "$C_BOLD" "$C_RESET"
  if command -v lspci >/dev/null 2>&1; then
    lspci 2>/dev/null | grep -E -i "vga|3d|display" || true
  fi
  echo ""

  if command -v vulkaninfo >/dev/null 2>&1; then
    vulkaninfo --summary 2>/dev/null | grep -E "GPU[0-9]+:|deviceName|deviceType|driverName|apiVersion" || true
  else
    log_warn "vulkaninfo non installato."
  fi

  local gpu_list=""
  if gpu_list="$(detect_vulkan_gpus)"; then
    log_ok "Lista GPU Vulkan assegnabili (0,1,...,n): ${gpu_list}"
  else
    log_warn "Nessuna GPU hardware Vulkan rilevata automaticamente."
  fi
}

configure_variables_prompt() {
  local current_model="${COLIBRI_MODEL:-${COLI_MODEL:-}}"

  if [[ -n "$ARG_MODEL" ]]; then
    COLIBRI_MODEL="$ARG_MODEL"
  fi

  if [[ -t 0 && "$DRY_RUN" -eq 0 && -z "$ARG_MODEL" ]]; then
    echo ""
    read -r -p "Percorso directory modello [${current_model:-lascia vuoto}]: " input_model
    if [[ -n "$input_model" ]]; then
      COLIBRI_MODEL="$input_model"
    else
      COLIBRI_MODEL="$current_model"
    fi

    read -r -p "Directory base modelli [${MODEL_DIR}]: " input_dir
    if [[ -n "$input_dir" ]]; then
      MODEL_DIR="$input_dir"
    fi

    read -r -p "Porta server [${SERVER_PORT}]: " input_port
    if [[ -n "$input_port" ]]; then
      SERVER_PORT="$input_port"
    fi
  else
    COLIBRI_MODEL="${COLIBRI_MODEL:-$current_model}"
  fi
}

write_service_and_env() {
  require_root "write_service_and_env"

  local gpu_list=""
  local gpu_count=0
  if gpu_list="$(detect_vulkan_gpus)"; then
    IFS=',' read -ra _arr <<< "$gpu_list"
    gpu_count="${#_arr[@]}"
  fi

  local icd_list=""
  icd_list="$(find /usr/share/vulkan/icd.d -name '*.json' 2>/dev/null | tr '\n' ':' | sed 's/:$//')"

  log_info "Scrittura variabili e servizio in ${ENV_FILE} (GPU Vulkan: '${gpu_list:-nessuna}', conteggio: ${gpu_count})..."

  local env_content
  env_content=$(cat <<EOF
LANG=en_US.UTF-8
LC_ALL=en_US.UTF-8
LC_CTYPE=en_US.UTF-8
LC_NUMERIC=en_US.UTF-8
LC_TIME=en_US.UTF-8
LC_COLLATE=en_US.UTF-8
LC_MONETARY=en_US.UTF-8
LC_MESSAGES=en_US.UTF-8
LC_PAPER=en_US.UTF-8
LC_NAME=en_US.UTF-8
LC_ADDRESS=en_US.UTF-8
LC_TELEPHONE=en_US.UTF-8
LC_MEASUREMENT=en_US.UTF-8
LC_IDENTIFICATION=en_US.UTF-8
LANGUAGE=en_US.UTF-8
PYTHONIOENCODING=utf-8

COLIBRI_INSTALL_DIR="${INSTALL_DIR}"
COLIBRI_MODEL_DIR="${MODEL_DIR}"
COLIBRI_MODEL="${COLIBRI_MODEL:-}"
COLI_MODEL="${COLIBRI_MODEL:-}"
COLIBRI_HOST="${SERVER_HOST}"
COLIBRI_PORT="${SERVER_PORT}"
COLIBRI_BACKEND="vulkan"
COLIBRI_GPU_LIST="${gpu_list}"
COLIBRI_GPU_COUNT="${gpu_count}"
VK_ICD_FILENAMES="${icd_list}"
COLIBRI_USER="${RUN_USER}"
EOF
)

  if [[ "$DRY_RUN" -eq 1 ]]; then
    printf "%b[SIMULAZIONE]%b Scrittura %s:\n%s\n" "$C_WARN" "$C_RESET" "$ENV_FILE" "$env_content"
  else
    printf "%s\n" "$env_content" > "$ENV_FILE"
    chmod 644 "$ENV_FILE"
  fi

  local runner_content
  runner_content=$(cat <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

export LANG="en_US.UTF-8"
export LC_ALL="en_US.UTF-8"
export LC_CTYPE="en_US.UTF-8"
export LC_NUMERIC="en_US.UTF-8"
export LC_TIME="en_US.UTF-8"
export LC_COLLATE="en_US.UTF-8"
export LC_MONETARY="en_US.UTF-8"
export LC_MESSAGES="en_US.UTF-8"
export LC_PAPER="en_US.UTF-8"
export LC_NAME="en_US.UTF-8"
export LC_ADDRESS="en_US.UTF-8"
export LC_TELEPHONE="en_US.UTF-8"
export LC_MEASUREMENT="en_US.UTF-8"
export LC_IDENTIFICATION="en_US.UTF-8"
export LANGUAGE="en_US.UTF-8"
export PYTHONIOENCODING="utf-8"

if [[ -f /etc/default/colibri ]]; then
  # shellcheck disable=SC1091
  source /etc/default/colibri
fi

cd "${COLIBRI_INSTALL_DIR:-/opt/colibri}"

if [[ -n "${COLIBRI_GPU_LIST:-}" ]]; then
  export COLIBRI_VULKAN_GPUS="${COLIBRI_GPU_LIST}"
  export VK_VISIBLE_DEVICES="${COLIBRI_GPU_LIST}"
  export GGML_VK_VISIBLE_DEVICES="${COLIBRI_GPU_LIST}"
  export GGML_VULKAN_DEVICE="${COLIBRI_GPU_LIST}"
fi

if [[ -n "${VK_ICD_FILENAMES:-}" ]]; then
  export VK_ICD_FILENAMES
fi

if [[ -n "${COLIBRI_MODEL:-}" ]]; then
  export COLI_MODEL="${COLIBRI_MODEL}"
fi

args=(serve --gpu "${COLIBRI_GPU_LIST:-0}")
if [[ -n "${COLI_MODEL:-}" ]]; then
  args+=(--model "${COLI_MODEL}")
fi

if [[ -f "c/coli" ]]; then
  exec python3 c/coli "${args[@]}"
elif [[ -x "./start-here.sh" ]]; then
  exec ./start-here.sh "${args[@]}"
else
  echo "Errore: entrypoint Colibrì non trovato in ${COLIBRI_INSTALL_DIR}" >&2
  exit 1
fi
EOF
)

  if [[ "$DRY_RUN" -eq 1 ]]; then
    printf "%b[SIMULAZIONE]%b Scrittura %s\n" "$C_WARN" "$C_RESET" "$WRAPPER_BIN"
  else
    printf "%s\n" "$runner_content" > "$WRAPPER_BIN"
    chmod 755 "$WRAPPER_BIN"
  fi

  local unit_content
  unit_content=$(cat <<EOF
[Unit]
Description=Colibri Hierarchical Inference Engine Service (Vulkan Multi-GPU)
After=network-online.target local-fs.target
Wants=network-online.target

[Service]
Type=simple
User=${RUN_USER}
EnvironmentFile=${ENV_FILE}
Environment="LANG=en_US.UTF-8"
Environment="LC_ALL=en_US.UTF-8"
Environment="LC_CTYPE=en_US.UTF-8"
Environment="LC_NUMERIC=en_US.UTF-8"
Environment="LC_TIME=en_US.UTF-8"
Environment="LC_COLLATE=en_US.UTF-8"
Environment="LC_MONETARY=en_US.UTF-8"
Environment="LC_MESSAGES=en_US.UTF-8"
Environment="LC_PAPER=en_US.UTF-8"
Environment="LC_NAME=en_US.UTF-8"
Environment="LC_ADDRESS=en_US.UTF-8"
Environment="LC_TELEPHONE=en_US.UTF-8"
Environment="LC_MEASUREMENT=en_US.UTF-8"
Environment="LC_IDENTIFICATION=en_US.UTF-8"
Environment="LANGUAGE=en_US.UTF-8"
Environment="PYTHONIOENCODING=utf-8"
ExecStart=${WRAPPER_BIN}
Restart=always
RestartSec=5
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
)

  if [[ "$DRY_RUN" -eq 1 ]]; then
    printf "%b[SIMULAZIONE]%b Scrittura %s:\n%s\n" "$C_WARN" "$C_RESET" "$SERVICE_FILE" "$unit_content"
  else
    printf "%s\n" "$unit_content" > "$SERVICE_FILE"
    chmod 644 "$SERVICE_FILE"
  fi

  run_cmd systemctl daemon-reload
  run_cmd systemctl enable "$SERVICE_NAME"
  log_ok "Servizio ${SERVICE_NAME} e variabili configurati."

  if [[ "$ARG_START_NOW" -eq 1 ]]; then
    run_cmd systemctl restart "$SERVICE_NAME"
    log_ok "Servizio ${SERVICE_NAME} riavviato."
  fi
}

do_install() {
  require_root "install"
  load_existing_env
  configure_en_us_utf8
  configure_variables_prompt
  write_service_and_env
  log_ok "Configurazione servizi e variabili completata."
}

do_reconfigure() {
  require_root "--reconfigure"
  load_existing_env
  configure_en_us_utf8
  configure_variables_prompt
  write_service_and_env
  log_ok "Riconfigurazione servizi e variabili completata."
}

do_remove() {
  require_root "remove"
  load_existing_env
  log_warn "Rimozione del servizio ${SERVICE_NAME} e della configurazione..."

  run_cmd systemctl stop "$SERVICE_NAME" || true
  run_cmd systemctl disable "$SERVICE_NAME" || true
  run_cmd rm -f "$SERVICE_FILE" "$ENV_FILE" "$WRAPPER_BIN"
  run_shell "systemctl daemon-reload && systemctl reset-failed 2>/dev/null || true"
  log_ok "Servizio e file di configurazione rimossi."
}

do_diagnose() {
  load_existing_env
  printf "%b=== Diagnostica Colibrì ===%b\n" "$C_BOLD" "$C_RESET"
  echo "1. Locale (solo en_US.UTF-8):"
  echo "   LANG=${LANG:-non impostato} | LC_ALL=${LC_ALL:-non impostato} | LANGUAGE=${LANGUAGE:-non impostato}"
  locale -a 2>/dev/null | grep -i "en_us.utf-8" || true
  echo ""

  echo "2. GPU Vulkan:"
  local gpu_list=""
  if gpu_list="$(detect_vulkan_gpus)"; then
    echo "   [OK] GPU Vulkan rilevate (0,1,...,n): ${gpu_list}"
  else
    echo "   [ATTENZIONE] Nessuna GPU Vulkan hardware rilevata."
  fi
  echo ""

  echo "3. Variabili & File:"
  echo "   INSTALL_DIR=${INSTALL_DIR}"
  echo "   MODEL_DIR=${MODEL_DIR}"
  echo "   COLIBRI_MODEL=${COLIBRI_MODEL:-non impostato}"
  echo "   COLI_MODEL=${COLI_MODEL:-non impostato}"
  echo "   ENV_FILE=${ENV_FILE} (esiste: $([[ -f "$ENV_FILE" ]] && echo sì || echo no))"
  echo "   WRAPPER_BIN=${WRAPPER_BIN} (esiste: $([[ -x "$WRAPPER_BIN" ]] && echo sì || echo no))"
  echo "   SERVICE_FILE=${SERVICE_FILE} (esiste: $([[ -f "$SERVICE_FILE" ]] && echo sì || echo no))"
  echo ""

  echo "4. Stato Servizio Systemd (${SERVICE_NAME}):"
  systemctl is-enabled "$SERVICE_NAME" 2>/dev/null || echo "   enabled: n/d"
  systemctl is-active "$SERVICE_NAME" 2>/dev/null || echo "   active: n/d"
  echo ""

  echo "5. Ultimi log del servizio:"
  journalctl -u "$SERVICE_NAME" -n 20 --no-pager 2>/dev/null || log_warn "Nessun log journalctl disponibile."
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    install|--reconfigure|reconfigure|remove|uninstall|diagnose|doctor|devices|hw)
      if [[ -z "$ACTION" ]]; then
        ACTION="$1"
      else
        log_err "Comando duplicato o in conflitto: '$1'"
        exit 1
      fi
      shift
      ;;
    help|-h|--help)
      show_help
      exit 0
      ;;
    --simulate|--dry-run)
      DRY_RUN=1
      shift
      ;;
    --debug)
      DEBUG_MODE=1
      set -x
      shift
      ;;
    --model)
      ARG_MODEL="${2:-}"
      shift 2
      ;;
    --model-dir)
      ARG_MODEL_DIR="${2:-}"
      shift 2
      ;;
    --port)
      ARG_PORT="${2:-}"
      shift 2
      ;;
    --start)
      ARG_START_NOW=1
      shift
      ;;
    *)
      log_err "Argomento non riconosciuto: '$1'. Usa '${SCRIPT_NAME} help'."
      exit 1
      ;;
  esac
done

ACTION="${ACTION:-install}"

case "$ACTION" in
  install)
    do_install
    ;;
  --reconfigure|reconfigure)
    do_reconfigure
    ;;
  remove|uninstall)
    do_remove
    ;;
  diagnose|doctor)
    do_diagnose
    ;;
  devices|hw)
    load_existing_env
    print_devices_hw
    ;;
esac
