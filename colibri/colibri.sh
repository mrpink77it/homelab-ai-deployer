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

REPO_URL="https://github.com/JustVugg/colibri.git"
INSTALL_DIR="${COLIBRI_INSTALL_DIR:-/opt/colibri}"
MODEL_DIR="${COLIBRI_MODEL_DIR:-/var/lib/colibri/models}"
RUN_USER="${COLIBRI_USER:-root}"
SERVER_PORT="${COLIBRI_PORT:-8080}"
SERVER_HOST="${COLIBRI_HOST:-127.0.0.1}"
# 0 = nessuna scadenza temporale (attende finché il download/setup completa ed espone le API)
API_WAIT_TIMEOUT="${COLIBRI_API_TIMEOUT:-0}"

DRY_RUN=0
DEBUG_MODE=0
ACTION=""
ARG_MODEL=""
ARG_MODEL_DIR=""
ARG_PORT=""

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
  printf "%bColibrì Persistent Service Manager (Ubuntu / Debian - Vulkan Multi-GPU en_US.UTF-8)%b\n\n" "$C_BOLD" "$C_RESET"
  cat <<EOF
Uso:
  sudo ./${SCRIPT_NAME} [COMANDO] [OPZIONI]

Comandi:
  install          Installa dipendenze, stack Vulkan, imposta SOLO en_US.UTF-8,
                   clona Colibrì, rileva GPU Vulkan (0,1,...,n), esegue setup/avvio
                   con monitoraggio rete finché le API sono su localhost e crea il servizio.
  --reconfigure    Riconfigura modello, directory modelli, porta e lista GPU Vulkan (0,1,...,n).
  reconfigure      Alias di --reconfigure.
  update           Aggiorna il repository Colibrì, riallinea e riavvia il servizio.
  remove           Rimuove il servizio systemd, la configurazione e opzionalmente dati/repo.
  uninstall        Alias di 'remove'.
  diagnose         Diagnostica completa (en_US.UTF-8, Vulkan, hardware, repo, systemd, log).
  doctor           Alias di 'diagnose'.
  devices          Mostra dispositivi hardware (GPU Vulkan 0..N, CPU, RAM, dischi).
  hw               Alias di 'devices'.
  debug            Abilita modalità debug e mostra diagnostica + log in tempo reale.
  help, -h, --help Mostra questo messaggio.

Opzioni:
  --simulate       Simula le operazioni senza modificare il sistema (alias: --dry-run).
  --dry-run        Simula le operazioni senza modificare il sistema.
  --debug          Attiva output di debug dettagliato.
  --model ID_O_DIR Specifica l'ID modello o il percorso directory del modello.
  --model-dir DIR  Specifica la directory base dei modelli.
  --port PORT      Specifica la porta di ascolto su localhost (default: ${SERVER_PORT}).
EOF
}

check_os_distro() {
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    local id_like="${ID_LIKE:-}"
    local id="${ID:-}"
    if [[ "$id" != "ubuntu" && "$id" != "debian" && "$id_like" != *"ubuntu"* && "$id_like" != *"debian"* ]]; then
      log_warn "Distribuzione rilevata: '${PRETTY_NAME:-$id}'. Ottimizzato per Ubuntu e Debian."
    else
      log_info "Distribuzione compatibile rilevata: ${PRETTY_NAME:-$id}"
    fi
  fi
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

install_dependencies_and_vulkan() {
  require_root "install"
  log_info "Installazione dipendenze, librerie, tool e driver Vulkan..."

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

  if apt-cache show glslc >/dev/null 2>&1; then
    pkgs+=(glslc)
  elif apt-cache show libshaderc-dev >/dev/null 2>&1; then
    pkgs+=(libshaderc-dev)
  fi

  run_shell "DEBIAN_FRONTEND=noninteractive apt-get update -qq"
  run_shell "DEBIAN_FRONTEND=noninteractive apt-get install -y -qq ${pkgs[*]}"

  if [[ "$RUN_USER" != "root" ]]; then
    run_cmd usermod -aG video,render "$RUN_USER" || true
  fi

  log_ok "Dipendenze e stack Vulkan installati."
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

sync_colibri_repo() {
  require_root "sync_colibri_repo"
  log_info "Sincronizzazione repository Colibrì in ${INSTALL_DIR}..."
  run_cmd mkdir -p "$(dirname "$INSTALL_DIR")" "$MODEL_DIR"

  if [[ -d "${INSTALL_DIR}/.git" ]]; then
    run_cmd git -C "$INSTALL_DIR" fetch --all --prune
    run_cmd git -C "$INSTALL_DIR" pull --ff-only
  else
    run_cmd rm -rf "$INSTALL_DIR"
    run_cmd git clone --depth 1 "$REPO_URL" "$INSTALL_DIR"
  fi

  if [[ -x "${INSTALL_DIR}/start-here.sh" ]]; then
    run_cmd chmod +x "${INSTALL_DIR}/start-here.sh"
  fi
  if [[ -f "${INSTALL_DIR}/c/coli" ]]; then
    run_cmd chmod +x "${INSTALL_DIR}/c/coli"
  fi
  log_ok "Repository Colibrì pronto in ${INSTALL_DIR}."
}

read_net_totals() {
  # Somma byte RX e TX di tutte le interfacce non loopback da /proc/net/dev
  awk -F'[: ]+' '
    NR > 2 && $2 != "" && $2 != "lo" {
      rx += $3
      tx += $11
    }
    END { printf "%d %d\n", rx + 0, tx + 0 }
  ' /proc/net/dev 2>/dev/null || echo "0 0"
}

format_bytes_rate() {
  local bytes="$1"
  awk -v b="$bytes" '
    BEGIN {
      if (b < 1024) printf "%.0f B/s", b
      else if (b < 1048576) printf "%.1f KB/s", b / 1024
      else if (b < 1073741824) printf "%.2f MB/s", b / 1048576
      else printf "%.2f GB/s", b / 1073741824
    }
  '
}

format_bytes_total() {
  local bytes="$1"
  awk -v b="$bytes" '
    BEGIN {
      if (b < 1024) printf "%.0f B", b
      else if (b < 1048576) printf "%.1f KB", b / 1024
      else if (b < 1073741824) printf "%.2f MB", b / 1048576
      else printf "%.2f GB", b / 1073741824
    }
  '
}

is_localhost_api_ready() {
  local host="$1"
  local port="$2"

  if curl -fsS --max-time 2 "http://${host}:${port}/v1/models" >/dev/null 2>&1 || \
     curl -fsS --max-time 2 "http://${host}:${port}/health" >/dev/null 2>&1 || \
     curl -fsS --max-time 2 "http://${host}:${port}/" >/dev/null 2>&1; then
    return 0
  fi

  if python3 - "$host" "$port" <<'PY' >/dev/null 2>&1
import socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.settimeout(1.5)
try:
    s.connect((sys.argv[1], int(sys.argv[2])))
    sys.exit(0)
except Exception:
    sys.exit(1)
finally:
    s.close()
PY
  then
    return 0
  fi

  return 1
}

run_setup_and_wait_localhost_api() {
  local gpu_list="$1"
  local icd_list="$2"

  if [[ "$DRY_RUN" -eq 1 ]]; then
    log_warn "[SIMULAZIONE] Eseguirebbe setup/avvio di Colibrì e monitorerebbe il traffico di rete finché le API rispondono su http://${SERVER_HOST}:${SERVER_PORT}."
    return 0
  fi

  log_info "Avvio setup/download modello e attesa API su http://${SERVER_HOST}:${SERVER_PORT} (attesa illimitata in base alla banda; CTRL+C per interrompere)..."

  local bg_log="/tmp/colibri-setup-bootstrap.log"
  : > "$bg_log"

  (
    cd "$INSTALL_DIR"
    export COLIBRI_BACKEND="vulkan"
    export COLIBRI_VULKAN_GPUS="${gpu_list:-0}"
    export VK_VISIBLE_DEVICES="${gpu_list:-0}"
    export GGML_VK_VISIBLE_DEVICES="${gpu_list:-0}"
    export GGML_VULKAN_DEVICE="${gpu_list:-0}"
    [[ -n "$icd_list" ]] && export VK_ICD_FILENAMES="$icd_list"
    [[ -n "${COLIBRI_MODEL:-}" ]] && export COLI_MODEL="${COLIBRI_MODEL}"

    if [[ -n "${COLIBRI_MODEL:-}" ]]; then
      exec python3 c/coli serve --gpu "${gpu_list:-0}" --model "${COLIBRI_MODEL}" >>"$bg_log" 2>&1
    else
      exec python3 c/coli setup >>"$bg_log" 2>&1
    fi
  ) &
  local bg_pid=$!

  local interval=3
  local elapsed=0
  local ready=0
  local prev_rx=0 prev_tx=0
  read -r prev_rx prev_tx < <(read_net_totals)
  local start_rx="$prev_rx" start_tx="$prev_tx"

  while true; do
    if is_localhost_api_ready "$SERVER_HOST" "$SERVER_PORT"; then
      ready=1
      break
    fi

    if ! kill -0 "$bg_pid" 2>/dev/null; then
      wait "$bg_pid" 2>/dev/null || true
      break
    fi

    sleep "$interval"
    elapsed=$((elapsed + interval))

    local curr_rx=0 curr_tx=0
    read -r curr_rx curr_tx < <(read_net_totals)
    local delta_rx=$((curr_rx - prev_rx))
    local delta_tx=$((curr_tx - prev_tx))
    (( delta_rx < 0 )) && delta_rx=0
    (( delta_tx < 0 )) && delta_tx=0
    local rate_rx=$((delta_rx / interval))
    local rate_tx=$((delta_tx / interval))
    local session_rx=$((curr_rx - start_rx))
    local session_tx=$((curr_tx - start_tx))
    (( session_rx < 0 )) && session_rx=0
    (( session_tx < 0 )) && session_tx=0

    printf "%b[RETE / ATTESA]%b %ds | RX: %s (tot sessione: %s) | TX: %s (tot sessione: %s) -> in attesa di %s:%s\n" \
      "$C_INFO" "$C_RESET" \
      "$elapsed" \
      "$(format_bytes_rate "$rate_rx")" "$(format_bytes_total "$session_rx")" \
      "$(format_bytes_rate "$rate_tx")" "$(format_bytes_total "$session_tx")" \
      "$SERVER_HOST" "$SERVER_PORT"

    prev_rx="$curr_rx"
    prev_tx="$curr_tx"

    if [[ "$API_WAIT_TIMEOUT" -gt 0 && "$elapsed" -ge "$API_WAIT_TIMEOUT" ]]; then
      break
    fi
  done

  if [[ "$ready" -eq 1 ]]; then
    log_ok "API attive su http://${SERVER_HOST}:${SERVER_PORT}! Chiusura processo di bootstrap per avviare il servizio systemd..."
    kill "$bg_pid" 2>/dev/null || true
    wait "$bg_pid" 2>/dev/null || true
    return 0
  fi

  log_warn "Processo di setup/avvio terminato prima dell'esposizione API su http://${SERVER_HOST}:${SERVER_PORT}. Ultimi log:"
  tail -n 25 "$bg_log" 2>/dev/null || true
  kill "$bg_pid" 2>/dev/null || true
  wait "$bg_pid" 2>/dev/null || true
  return 0
}

select_or_configure_model() {
  local current_model="${COLIBRI_MODEL:-}"
  local gpu_list=""
  gpu_list="$(detect_vulkan_gpus || true)"

  log_info "Backend target: Vulkan | GPU rilevate (0,1,...,n): ${gpu_list:-nessuna}"
  if command -v vulkaninfo >/dev/null 2>&1; then
    vulkaninfo --summary 2>/dev/null | grep -E "GPU[0-9]+:|deviceName|driverName" | head -n 12 || true
  fi

  if [[ -n "$ARG_MODEL" ]]; then
    COLIBRI_MODEL="$ARG_MODEL"
    log_info "Modello impostato da riga di comando: ${COLIBRI_MODEL}"
    return 0
  fi

  if [[ -d "$INSTALL_DIR" ]]; then
    log_info "Catalogo modelli Colibrì (stima tabellare di riferimento; il servizio userà Vulkan sulle GPU ${gpu_list:-0}):"
    (
      cd "$INSTALL_DIR"
      export COLIBRI_BACKEND="vulkan"
      export COLIBRI_VULKAN_GPUS="${gpu_list:-0}"
      export VK_VISIBLE_DEVICES="${gpu_list:-0}"
      export GGML_VK_VISIBLE_DEVICES="${gpu_list:-0}"
      export GGML_VULKAN_DEVICE="${gpu_list:-0}"
      python3 c/coli setup --list 2>/dev/null | head -n 35
    ) || true
  fi

  if [[ -t 0 && "$DRY_RUN" -eq 0 ]]; then
    echo ""
    read -r -p "Inserisci l'ID o il percorso directory del modello da usare [${current_model:-lascia vuoto per setup automatico}]: " input_model
    if [[ -n "$input_model" ]]; then
      COLIBRI_MODEL="$input_model"
    else
      COLIBRI_MODEL="$current_model"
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
    COLIBRI_MODEL="$current_model"
  fi
  return 0
}

write_env_and_service() {
  require_root "write_env_and_service"

  local gpu_list=""
  local gpu_count=0
  if gpu_list="$(detect_vulkan_gpus)"; then
    IFS=',' read -ra _arr <<< "$gpu_list"
    gpu_count="${#_arr[@]}"
  fi

  local icd_list=""
  icd_list="$(find /usr/share/vulkan/icd.d -name '*.json' 2>/dev/null | tr '\n' ':' | sed 's/:$//')"

  run_setup_and_wait_localhost_api "$gpu_list" "$icd_list"

  log_info "Scrittura configurazione in ${ENV_FILE} (Backend: vulkan | GPU Vulkan: '${gpu_list:-nessuna}', conteggio: ${gpu_count})..."
  run_cmd mkdir -p "$MODEL_DIR"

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
mkdir -p "${COLIBRI_MODEL_DIR:-/var/lib/colibri/models}"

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
  run_cmd systemctl restart "$SERVICE_NAME"
  log_ok "Servizio ${SERVICE_NAME} configurato e avviato su Vulkan."
}

do_install() {
  require_root "install"
  load_existing_env
  check_os_distro
  configure_en_us_utf8
  install_dependencies_and_vulkan
  sync_colibri_repo
  select_or_configure_model
  write_env_and_service
  log_ok "Installazione completata."
  run_cmd systemctl status "$SERVICE_NAME" --no-pager || true
}

do_reconfigure() {
  require_root "--reconfigure"
  load_existing_env
  configure_en_us_utf8
  select_or_configure_model
  write_env_and_service
  log_ok "Riconfigurazione completata (--reconfigure)."
}

do_update() {
  require_root "update"
  load_existing_env
  configure_en_us_utf8
  sync_colibri_repo
  write_env_and_service
  log_ok "Motore Colibrì aggiornato e riavviato."
}

do_remove() {
  require_root "remove"
  load_existing_env
  log_warn "Rimozione del servizio ${SERVICE_NAME} e della configurazione..."

  run_cmd systemctl stop "$SERVICE_NAME" || true
  run_cmd systemctl disable "$SERVICE_NAME" || true
  run_cmd rm -f "$SERVICE_FILE" "$ENV_FILE" "$WRAPPER_BIN"
  run_shell "systemctl daemon-reload && systemctl reset-failed 2>/dev/null || true"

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
  printf "%b=== Diagnostica Colibrì ===%b\n" "$C_BOLD" "$C_RESET"
  echo "1. Locale (solo en_US.UTF-8):"
  echo "   LANG=${LANG:-non impostato} | LC_ALL=${LC_ALL:-non impostato} | LANGUAGE=${LANGUAGE:-non impostato}"
  locale -a 2>/dev/null | grep -i "en_us.utf-8" || true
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
  local gpu_list=""
  if gpu_list="$(detect_vulkan_gpus)"; then
    echo "   [OK] GPU Vulkan rilevate (0,1,...,n): ${gpu_list}"
  else
    echo "   [ATTENZIONE] Nessuna GPU Vulkan hardware rilevata."
  fi
  echo ""

  echo "4. Repository & Configurazione:"
  echo "   INSTALL_DIR=${INSTALL_DIR} (esiste: $([[ -d "$INSTALL_DIR" ]] && echo sì || echo no))"
  echo "   MODEL_DIR=${MODEL_DIR} (esiste: $([[ -d "$MODEL_DIR" ]] && echo sì || echo no))"
  echo "   COLIBRI_MODEL=${COLIBRI_MODEL:-non impostato}"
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
