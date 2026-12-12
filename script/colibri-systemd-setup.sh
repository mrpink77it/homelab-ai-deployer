#!/usr/bin/env bash
set -euo pipefail


SERVICE_NAME="${SERVICE_NAME:-colibri}"
APP_DIR="${APP_DIR:-/opt/colibri}"
RUN_USER="${RUN_USER:-$(whoami)}"          # utente con cui far girare l'app
RUN_GROUP="${RUN_GROUP:-$(id -gn "$RUN_USER")}"
UNIT_DIR="/etc/systemd/system"
UNIT_FILE="${UNIT_DIR}/${SERVICE_NAME}.service"

# Controlli preliminari
if [[ $EUID -ne 0 ]]; then
  echo "Esegui come root:  sudo $0" >&2
  exit 1
fi

if [[ ! -x "${APP_DIR}/start-here.sh" ]]; then
  echo "ERRORE: ${APP_DIR}/start-here.sh non trovato o non eseguibile." >&2
  echo "  fix: sudo chmod +x ${APP_DIR}/start-here.sh" >&2
  exit 1
fi

# ---------------------------------------------------------------
# Scrittura dell'unit file
# ---------------------------------------------------------------
echo "Scrivo ${UNIT_FILE} ..."
cat > "${UNIT_FILE}" <<EOF
[Unit]
Description=Colibri (${APP_DIR})
Documentation=file://${APP_DIR}/README.md
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${RUN_USER}
Group=${RUN_GROUP}

WorkingDirectory=${APP_DIR}

# Variabili d'ambiente (equivalente del tuo 'env ...')
Environment=COLI_VULKAN=1
Environment=COLI_VK_DEV=1
Environment=COLI_VK_DEV2=0
Environment=COLI_ALLOW_INSECURE_BIND=1

# Se ti serve un file .env esterno, decommenta:
# EnvironmentFile=-${APP_DIR}/.env

# Equivalente esatto del comando: (cd ${APP_DIR} && env ... ./start-here.sh --host 0.0.0.0)
ExecStart=${APP_DIR}/start-here.sh --host 0.0.0.0

# --- Restart / affidabilita ---
Restart=always
RestartSec=5
StartLimitIntervalSec=60
StartLimitBurst=5
TimeoutStopSec=30
KillSignal=SIGTERM

# --- Log su journald ---
StandardOutput=journal
StandardError=journal
SyslogIdentifier=${SERVICE_NAME}

# --- Accesso GPU/Vulkan (necessario per device /dev/dri) ---
SupplementaryGroups=render video
DeviceAllow=/dev/dri rw
# Se usi NVIDIA, decommenta:
# DeviceAllow=/dev/nvidia0 rw
# DeviceAllow=/dev/nvidiactl rw
# DeviceAllow=/dev/nvidia-uvm rw

# --- Limiti (opzionali, decommenta se servono) ---
# LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

# ---------------------------------------------------------------
# systemd: validazione, reload, enable, start
# ---------------------------------------------------------------
echo "Valido la sintassi dell'unit..."
systemd-analyze verify "${UNIT_FILE}" || echo "(avvisi non bloccanti da 'verify')"

echo "Ricarico systemd e riavvio il servizio..."
systemctl daemon-reload
systemctl enable "${SERVICE_NAME}.service"
systemctl restart "${SERVICE_NAME}.service"

sleep 2
echo
systemctl --no-pager --full status "${SERVICE_NAME}.service" || true
echo
echo "Log:     journalctl -u ${SERVICE_NAME} -f"
echo "Stop:    systemctl stop ${SERVICE_NAME}"
echo "Rimoz.:  sudo rm ${UNIT_FILE} && systemctl daemon-reload && systemctl disable ${SERVICE_NAME}"
