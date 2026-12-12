#!/usr/bin/env bash
set -euo pipefail

export LANG="C.UTF-8"
export LC_ALL="C.UTF-8"
export LANGUAGE="C.UTF-8"
export PYTHONIOENCODING="utf-8"

SCRIPT_NAME="$(basename "$0")"
SERVICE_NAME="colibri.service"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}"
ENV_FILE="/etc/default/colibri"
WRAPPER_BIN="/usr/local/bin/colibri-service-runner"

REPO_URL="https://github.com/JustVugg/colibri.git"
INSTALL_DIR="${COLIBRI_INSTALL_DIR:-/opt/colibri}"
MODEL_DIR="${COLIBRI_MODEL_DIR:-/var/lib/colibri/models}"
RUN_USER="${COLIBRI_USER:-root}"
SERVER_PORT="${COLIBRI_PORT:-8080}"
SERVER_HOST="${COLIBRI_HOST:-127.0.0.1}"

DRY_RUN=0
DEBUG_MODE=0
ACTION=""
ARG_MODEL=""
ARG_MODEL_DIR=""
ARG_PORT=""

# Colori leggibili su terminale UTF-8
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
  eval "$@"
}

require_root() {
  if [[ "$EUID" -ne 0 ]]; then
    if [[ "$DRY_RUN" -eq 1 ]]; then
      log_warn "Esecuzione in simulazione senza root: alcuni check di sistema potrebbero essere limitati."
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
  [[ -n "$ARG_MODEL_DIR" ]] && MODEL_DIR="$ARG_MODEL_DIR"
  [[ -n "$ARG_PORT" ]] && SERVER_PORT="$ARG_PORT"
}

show_help() {
  cat <<EOF
${C_BOLD}Colibrì Persistent Service Manager (Ubuntu / Debian - Vulkan UTF-8)${C_RESET}

Uso:
  sudo ./${SCRIPT_NAME} [COMANDO] [OPZIONI]

Comandi:
  install          Installa dipendenze, driver/librerie Vulkan, imposta UTF-8,
                   clona/compila Colibrì, rileva GPU (0,1,...,n) e crea il servizio systemd.
  --reconfigure    Riconfigura modello, directory modelli, porta e lista GPU (0,1,...,n)
  reconfigure      senza reinstallare i pacchetti di sistema; riavvia il servizio.
  update           Aggiorna il repository Colibrì, ricompila e riavvia il servizio.
  remove           Rimuove il servizio systemd, i file di configurazione e opzionalmente dati/repo.
  uninstall        Alias di 'remove'.
  diagnose         Esegue diagnostica completa (UTF-8, Vulkan, hardware, repo, systemd, log).
  doctor           Alias di 'diagnose'.
  devices          Mostra dispositivi hardware (GPU Vulkan 0..N, CPU, RAM, dischi).
  hw               Alias di 'devices'.
  debug            Abilita modalità debug e mostra diagnostica + log in tempo reale del servizio.
  help, -h, --help Mostra questo messaggio.

Opzioni:
  --simulate       Simula le operazioni senza modificare il sistema (alias: --dry-run).
  --dry-run        Simula le operazioni senza modificare il sistema.
  --debug          Attiva output di debug dettagliato durante l'esecuzione.
  --model ID       Specifica l'ID o il percorso del modello per il servizio.
  --model-dir DIR  Specifica la directory dei modelli.
  --port PORT      Specifica la porta di ascolto (default: ${SERVER_PORT}).

Esempi:
  sudo ./${SCRIPT_NAME} install
  sudo ./${SCRIPT_NAME} --reconfigure --model qwen3-coder-30b-a3b
  sudo ./${SCRIPT_NAME} devices
  sudo ./${SCRIPT_NAME} diagnose
  sudo ./${SCRIPT_NAME} update
  sudo ./${SCRIPT_NAME} debug
  ./${SCRIPT_NAME} install --simulate
  sudo ./${SCRIPT_NAME} remove
EOF
}

check_os_distro() {
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    local id_like="${ID_LIKE:-}"
    local id="${ID:-}"
    if [[ "$id" != "ubuntu" && "$id" != "debian" && "$id_like" != *"ubuntu"* && "$id_like" != *"debian"* ]]; then
      log_warn "Distribuzione rilevata: '${PRETTY_NAME:-$id}'. Lo script è ottimizzato per Ubuntu e Debian."
    else
      log_info "Distribuzione compatibile rilevata: ${PRETTY_NAME:-$id}"
    fi
  fi
}

configure_utf8() {
  require_root "configure_utf8"
  log_info "Configurazione locale UTF-8 su Ubuntu/Debian..."

  if ! command -v locale-gen >/dev/null 2>&1; then
    run_cmd "DEBIAN_FRONTEND=noninteractive apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq locales"
  fi

  run_cmd "sed -i -e 's/# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' -e 's/# *it_IT.UTF-8 UTF-8/it_IT.UTF-8 UTF-8/' -e 's/# *C.UTF-8 UTF-8/C.UTF-8 UTF-8/' /etc/locale.gen 2>/dev/null || true"
  run_cmd "locale-gen en_US.UTF-8 it_IT.UTF-8 C.UTF-8 >/dev/null"
  run_cmd "update-locale LANG=C.UTF-8 LC_ALL=C.UTF-8 LANGUAGE=C.UTF-8"

  export LANG="C.UTF-8"
  export LC_ALL="C.UTF-8"
  export LANGUAGE="C.UTF-8"
  export PYTHONIOENCODING="utf-8"

  if [[ "$DRY_RUN" -eq 0 ]]; then
    local current_locale
    current_locale="$(locale 2>/dev/null | head -n 3 || true)"
    log_info "Locale attiva: ${current_locale//$'\n'/ | }"
  fi
  log_ok "UTF-8 configurato."
}

install_dependencies_and_vulkan() {
  require_root "install"
  log_info "Aggiornamento indici APT e installazione dipendenze, librerie, tool e driver Vulkan..."

  local pkgs=(
    build-essential
    cmake
    ninja-build
    pkg-config
    git
    curl
    ca-certificates
    jq
    pciutils
    python3
    python3-pip
    python3-venv
    mesa-vulkan-drivers
    libvulkan1
    libvulkan-dev
    vulkan-tools
    vulkan-validationlayers
  )

  # glslc è disponibile nei repository recenti di Ubuntu/Debian (es. shaderc / glslc)
  if apt-cache show glslc >/dev/null 2>&1; then
    pkgs+=(glslc)
  elif apt-cache show libshaderc-dev >/dev/null 2>&1; then
    pkgs+=(libshaderc-dev)
  fi

  run_cmd "DEBIAN_FRONTEND=noninteractive apt-get update -qq"
  run_cmd "DEBIAN_FRONTEND=noninteractive apt-get install -y -qq ${pkgs[*]}"

  if [[ "$RUN_USER" != "root" ]]; then
    run_cmd "usermod -aG video,render \"${RUN_USER}\" 2>/dev/null || true"
  fi

  log_ok "Dipendenze e stack Vulkan installati."
}

detect_vulkan_gpus() {
  # Restituisce una stringa "0,1,...,n" escludendo dispositivi software (llvmpipe / lavapipe / swiftshader)
  local gpu_names=()
  if command -v vulkaninfo >/dev/null 2>&1; then
    while IFS= read -r line; do
      local name
      name="$(echo "$line" | sed -E 's/.*deviceName[[:space:]]*=[[:space:]]*//')"
      if [[ -n "$name" ]] && ! echo "$name" | grep -Eiq "llvmpipe|lavapipe|swiftshader|software"; then
        gpu_names+=("$name")
      fi
    done < <(vulkaninfo --summary 2>/dev/null | grep -E "deviceName[[:space:]]*=" || true)
  fi

  # Fallback via lspci se vulkaninfo non riporta nomi in ambienti parziali
  if [[ "${#gpu_names[@]}" -eq 0 ]] && command -v lspci >/dev/null 2>&1; then
    while IFS= read -r line; do
      gpu_names+=("$line")
    done < <(lspci 2>/dev/null | grep -E -i "vga compatible controller|3d controller|display controller" | grep -viE "matrox|cirrus|virtualbox|vmware|qxl|virtio" || true)
  fi

  local count="${#gpu_names[@]}"
  if [[ "$count" -le 0 ]]; then
    echo ""
    return 1
  fi

  local indices=()
  for ((i = 0; i < count; i++)); do
    indices+=("$i")
  done
  local IFS=","
  echo "${indices[*]}"
  return 0
}

print_devices_hw() {
  echo "${C_BOLD}=== Dispositivi Hardware e GPU Vulkan ===${C_RESET}"
  echo "Data: $(date '+%Y-%m-%d %H:%M:%S %Z')"
  echo "Locale: LANG=${LANG:-n/d} | LC_ALL=${LC_ALL:-n/d}"
  echo ""

  echo "${C_BOLD}[CPU & Memoria]${C_RESET}"
  lscpu 2>/dev/null | grep -E "Model name|CPU\(s\):|Architecture:" || true
  free -h 2>/dev/null || true
  echo ""

  echo "${C_BOLD}[Dischi & NVMe]${C_RESET}"
  lsblk -o NAME,TYPE,SIZE,FSTYPE,MOUNTPOINT,MODEL 2>/dev/null || true
  echo ""

  echo "${C_BOLD}[GPU Rilevate (PCI & Vulkan)]${C_RESET}"
  if command -v lspci >/dev/null 2>&1; then
    lspci 2>/dev/null | grep -E -i "vga|3d|display" || true
  fi
  echo ""

  if command -v vulkaninfo >/dev/null 2>&1; then
    vulkaninfo --summary 2>/dev/null || log_warn "vulkaninfo --summary non ha restituito dettagli completi."
  else
    log_warn "vulkaninfo non installato. Esegui '${SCRIPT_NAME} install' per installare vulkan-tools."
  fi

  local gpu_list
  if gpu_list="$(detect_vulkan_gpus)"; then
    log_ok "Lista GPU assegnabili al servizio (0,1,...,n): ${gpu_list}"
  else
    log_warn "Nessuna GPU hardware Vulkan rilevata automaticamente; verificare driver/ICD o pass-through GPU."
  fi
}

sync_colibri_repo() {
  require_root "sync_colibri_repo"
  log_info "Sincronizzazione repository Colibrì in ${INSTALL_DIR}..."
  run_cmd "mkdir -p \"$(dirname \"${INSTALL_DIR}\")\" \"${MODEL_DIR}\""

  if [[ -d "${INSTALL_DIR}/.git" ]]; then
    run_cmd "git -C \"${INSTALL_DIR}\" fetch --all --prune && git -C \"${INSTALL_DIR}\" pull --ff-only"
  else
    run_cmd "rm -rf \"${INSTALL_DIR}\" && git clone --depth 1 \"${REPO_URL}\" \"${INSTALL_DIR}\""
  fi

  if [[ -x "${INSTALL_DIR}/start-here.sh" ]]; then
    run_cmd "chmod +x \"${INSTALL_DIR}/start-here.sh\""
  fi
  if [[ -f "${INSTALL_DIR}/c/coli" ]]; then
    run_cmd "chmod +x \"${INSTALL_DIR}/c/coli\""
  fi
  log_ok "Repository Colibrì pronto in ${INSTALL_DIR}."
}

select_or_configure_model() {
  local current_model="${COLIBRI_MODEL:-}"

  if [[ -n "$ARG_MODEL" ]]; then
    COLIBRI_MODEL="$ARG_MODEL"
    log_info "Modello impostato da riga di comando: ${COLIBRI_MODEL}"
    return 0
  fi

  if [[ -d "$INSTALL_DIR" ]]; then
    log_info "Catalogo/stato modelli disponibile tramite Colibrì:"
    (cd "$INSTALL_DIR" && python3 c/coli setup --list 2>/dev/null | head -n 30) || true
  fi

  if [[ -t 0 && "$DRY_RUN" -eq 0 ]]; then
    echo ""
    read -r -p "Inserisci l'ID o il percorso del modello da usare [${current_model:-consigliato automatico}]: " input_model
    if [[ -n "$input_model" ]]; then
      COLIBRI_MODEL="$input_model"
    elif [[ -n "$current_model" ]]; then
      COLIBRI_MODEL="$current_model"
    else
      COLIBRI_MODEL=""
    fi

    read -r -p "Directory modelli [${MODEL_DIR}]: " input_dir
    if [[ -n "$input_dir" ]]; then
      MODEL_DIR="$input_dir"
    fi

    read -r -p "Porta server [${SERVER_PORT}]: " input_port
    if [[ -n "$input_port" ]]; then
      SERVER_PORT="$input_port"
    fi
  else
    COLIBRI_MODEL="${current_model:-}"
  fi
}

write_env_and_service() {
  require_root "write_env_and_service"

  local gpu_list=""
  local gpu_count=0
  if gpu_list="$(detect_vulkan_gpus)"; then
    IFS=',' read -ra _arr <<< "$gpu_list"
    gpu_count="${#_arr[@]}"
  fi

  log_info "Scrittura configurazione in ${ENV_FILE} (GPU Vulkan: '${gpu_list:-nessuna}', conteggio: ${gpu_count})..."

  run_cmd "mkdir -p \"${MODEL_DIR}\""

  local env_content
  env_content=$(cat <<EOF
LANG=C.UTF-8
LC_ALL=C.UTF-8
LANGUAGE=C.UTF-8
PYTHONIOENCODING=utf-8

COLIBRI_INSTALL_DIR="${INSTALL_DIR}"
COLIBRI_MODEL_DIR="${MODEL_DIR}"
COLIBRI_MODEL="${COLIBRI_MODEL:-}"
COLIBRI_HOST="${SERVER_HOST}"
COLIBRI_PORT="${SERVER_PORT}"
COLIBRI_BACKEND="vulkan"
COLIBRI_GPU_LIST="${gpu_list}"
COLIBRI_GPU_COUNT="${gpu_count}"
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

export LANG="C.UTF-8"
export LC_ALL="C.UTF-8"
export LANGUAGE="C.UTF-8"
export PYTHONIOENCODING="utf-8"

if [[ -f /etc/default/colibri ]]; then
  # shellcheck disable=SC1091
  source /etc/default/colibri
fi

cd "${COLIBRI_INSTALL_DIR:-/opt/colibri}"
mkdir -p "${COLIBRI_MODEL_DIR:-/var/lib/colibri/models}"

# Esporta la lista GPU 0,1,...,n per eventuali variabili d'ambiente compatibili
if [[ -n "${COLIBRI_GPU_LIST:-}" ]]; then
  export COLIBRI_VULKAN_GPUS="${COLIBRI_GPU_LIST}"
  export VK_VISIBLE_DEVICES="${COLIBRI_GPU_LIST}"
  export GGML_VK_VISIBLE_DEVICES="${COLIBRI_GPU_LIST}"
fi

# Avvia o serve tramite Colibrì CLI / start-here
if [[ -f "c/coli" ]]; then
  if [[ -n "${COLIBRI_MODEL:-}" ]]; then
    exec python3 c/coli serve --backend vulkan --model "${COLIBRI_MODEL}" --model-dir "${COLIBRI_MODEL_DIR}" --host "${COLIBRI_HOST:-127.0.0.1}" --port "${COLIBRI_PORT:-8080}"
  else
    exec python3 c/coli serve --backend vulkan --model-dir "${COLIBRI_MODEL_DIR}" --host "${COLIBRI_HOST:-127.0.0.1}" --port "${COLIBRI_PORT:-8080}"
  fi
elif [[ -x "./start-here.sh" ]]; then
  if [[ -n "${COLIBRI_MODEL:-}" ]]; then
    exec ./start-here.sh --backend vulkan --model "${COLIBRI_MODEL}" --dir "${COLIBRI_MODEL_DIR}"
  else
    exec ./start-here.sh --backend vulkan --dir "${COLIBRI_MODEL_DIR}"
  fi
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
Environment="LANG=C.UTF-8"
Environment="LC_ALL=C.UTF-8"
Environment="LANGUAGE=C.UTF-8"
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

  run_cmd "systemctl daemon-reload"
  run_cmd "systemctl enable ${SERVICE_NAME}"
  run_cmd "systemctl restart ${SERVICE_NAME}"
  log_ok "Servizio ${SERVICE_NAME} configurato e avviato."
}

do_install() {
  require_root "install"
  load_existing_env
  check_os_distro
  configure_utf8
  install_dependencies_and_vulkan
  sync_colibri_repo
  select_or_configure_model
  write_env_and_service
  log_ok "Installazione completata. Stato servizio:"
  run_cmd "systemctl status ${SERVICE_NAME} --no-pager || true"
}

do_reconfigure() {
  require_root "--reconfigure"
  load_existing_env
  configure_utf8
  select_or_configure_model
  write_env_and_service
  log_ok "Riconfigurazione completata (--reconfigure) con GPU aggiornate."
}

do_update() {
  require_root "update"
  load_existing_env
  configure_utf8
  sync_colibri_repo

  if [[ -x "${INSTALL_DIR}/start-here.sh" && "$DRY_RUN" -eq 0 ]]; then
    log_info "Verifica/build motore Colibrì tramite ./start-here.sh --backend vulkan..."
    (cd "$INSTALL_DIR" && ./start-here.sh --backend vulkan --help >/dev/null 2>&1 || true)
  fi

  write_env_and_service
  log_ok "Motore Colibrì aggiornato e servizio riavviato."
}

do_remove() {
  require_root "remove"
  load_existing_env
  log_warn "Rimozione del servizio ${SERVICE_NAME} e della configurazione..."

  run_cmd "systemctl stop ${SERVICE_NAME} 2>/dev/null || true"
  run_cmd "systemctl disable ${SERVICE_NAME} 2>/dev/null || true"
  run_cmd "rm -f \"${SERVICE_FILE}\" \"${ENV_FILE}\" \"${WRAPPER_BIN}\""
  run_cmd "systemctl daemon-reload && systemctl reset-failed 2>/dev/null || true"

  if [[ -t 0 && "$DRY_RUN" -eq 0 ]]; then
    read -r -p "Vuoi eliminare anche la directory del repository (${INSTALL_DIR})? [s/N]: " del_repo
    if [[ "${del_repo,,}" == "s" || "${del_repo,,}" == "y" ]]; then
      rm -rf "$INSTALL_DIR"
      log_info "Repository rimosso: ${INSTALL_DIR}"
    fi

    read -r -p "Vuoi eliminare anche i modelli scaricati in (${MODEL_DIR})? [s/N]: " del_models
    if [[ "${del_models,,}" == "s" || "${del_models,,}" == "y" ]]; then
      rm -rf "$MODEL_DIR"
      log_info "Directory modelli rimossa: ${MODEL_DIR}"
    fi
  fi

  log_ok "Rimozione completata."
}

do_diagnose() {
  load_existing_env
  echo "${C_BOLD}=== Diagnostica Colibrì ===${C_RESET}"
  echo "1. Locale / UTF-8:"
  echo "   LANG=${LANG:-non impostato} | LC_ALL=${LC_ALL:-non impostato} | PYTHONIOENCODING=${PYTHONIOENCODING:-non impostato}"
  locale -a 2>/dev/null | grep -E -i "utf-8|utf8" | head -n 10 || true
  echo ""

  echo "2. Pacchetti & Tool chiave:"
  for bin in git python3 gcc make cmake vulkaninfo glslc; do
    if command -v "$bin" >/dev/null 2>&1; then
      echo "   [OK] $bin -> $(command -v "$bin")"
    else
      echo "   [MANCANTE] $bin"
    fi
  done
  echo ""

  echo "3. GPU & Vulkan:"
  local gpu_list
  if gpu_list="$(detect_vulkan_gpus)"; then
    echo "   [OK] GPU Vulkan rilevate (0,1,...,n): ${gpu_list}"
  else
    echo "   [ATTENZIONE] Nessuna GPU Vulkan hardware rilevata."
  fi
  echo ""

  echo "4. Repository & Configurazione:"
  echo "   INSTALL_DIR=${INSTALL_DIR} (esiste: $([[ -d "$INSTALL_DIR" ]] && echo sì || echo no))"
  echo "   MODEL_DIR=${MODEL_DIR} (esiste: $([[ -d "$MODEL_DIR" ]] && echo sì || echo no))"
  echo "   ENV_FILE=${ENV_FILE} (esiste: $([[ -f "$ENV_FILE" ]] && echo sì || echo no))"
  echo "   SERVICE_FILE=${SERVICE_FILE} (esiste: $([[ -f "$SERVICE_FILE" ]] && echo sì || echo no))"
  echo ""

  echo "5. Stato Servizio Systemd (${SERVICE_NAME}):"
  systemctl is-enabled "$SERVICE_NAME" 2>/dev/null || echo "   enabled: n/d"
  systemctl is-active "$SERVICE_NAME" 2>/dev/null || echo "   active: n/d"
  echo ""

  echo "6. Ultimi log del servizio:"
  journalctl -u "$SERVICE_NAME" -n 25 --no-pager 2>/dev/null || log_warn "Nessun log journalctl disponibile per ${SERVICE_NAME}."
}

do_debug() {
  DEBUG_MODE=1
  set -x
  load_existing_env
  log_info "Avvio modalità DEBUG per ${SERVICE_NAME}..."
  do_diagnose
  set +x
  if systemctl is-active "$SERVICE_NAME" >/dev/null 2>&1; then
    log_info "Streaming log in tempo reale (CTRL+C per uscire):"
    journalctl -u "$SERVICE_NAME" -f
  fi
}

# ==============================================================================
# Parsing argomenti
# ==============================================================================
while [[ $# -gt 0 ]]; do
  case "$1" in
    install|--reconfigure|reconfigure|update|remove|uninstall|diagnose|doctor|devices|hw|debug)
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
  update)
    do_update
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
  debug)
    do_debug
    ;;
esac
