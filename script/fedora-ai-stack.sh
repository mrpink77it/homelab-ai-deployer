#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# CONFIGURAZIONE PERSONALIZZABILE
# ==============================================================================
AI_USER="aiuser"
AI_GROUP="aigroup"
LAN_SUBNET="192.168.1.0/24"          # Modifica con la tua sottorete locale
UNSLOTH_PORT="8888"
COLIBRI_PORT="8080"
UNSLOTH_PASS="CambiaQuestaPassword123!" # Password iniziale per Unsloth Studio
# Modello di default per Colibri (es. percorso locale dentro /opt/ai-shared/huggingface/...)
COLIBRI_MODEL_PATH="/opt/ai-shared/huggingface/hub/default-model"
# ==============================================================================

if [[ $EUID -ne 0 ]]; then
   echo "Errore: esegui questo script con sudo o come root."
   exit 1
fi

REAL_USER="${SUDO_USER:-$USER}"

echo "==> [1/8] Rimozione eventuali installazioni precedenti di Unsloth..."
if [[ -n "${SUDO_USER:-}" ]]; then
    sudo -u "$SUDO_USER" bash -c '
        systemctl --user stop unsloth-studio.service 2>/dev/null || true
        systemctl --user disable unsloth-studio.service 2>/dev/null || true
        rm -f ~/.config/systemd/user/unsloth-studio.service
        systemctl --user daemon-reload 2>/dev/null || true
        rm -rf ~/.unsloth ~/.local/bin/unsloth ~/.local/share/applications/unsloth-studio.desktop
    ' || true
fi
systemctl stop unsloth-studio.service colibri.service 2>/dev/null || true

echo "==> [2/8] Installazione dipendenze di sistema su Fedora 45..."
dnf install -y git gcc gcc-c++ make python3 python3-pip python3-devel \
               curl policycoreutils-python-utils firewalld

echo "==> [3/8] Creazione gruppo '$AI_GROUP' e utente senza login '$AI_USER'..."
groupadd -f "$AI_GROUP"
if ! id "$AI_USER" &>/dev/null; then
    useradd -r -s /sbin/nologin -d /opt/ai-shared -g "$AI_GROUP" "$AI_USER"
fi
# Aggiunge l'utente reale e i gruppi GPU (video, render) per l'accelerazione hardware
usermod -aG "$AI_GROUP" "$REAL_USER" 2>/dev/null || true
usermod -aG video,render "$AI_USER" 2>/dev/null || true

echo "==> [4/8] Creazione struttura in /opt e permessi condivisi (SGID)..."
mkdir -p /opt/ai-shared/huggingface/hub
mkdir -p /opt/ai-shared/datasets
mkdir -p /opt/unsloth/app /opt/unsloth/studio-data
mkdir -p /opt/colibri/app /opt/colibri/venv

chown -R root:"$AI_GROUP" /opt/ai-shared
chown -R "$AI_USER":"$AI_GROUP" /opt/unsloth /opt/colibri
chmod -R 2775 /opt/ai-shared /opt/unsloth/studio-data

# Crea file ambiente globale condiviso per entrambi i servizi
cat > /opt/ai-shared/ai-common.env <<EOF
HF_HOME=/opt/ai-shared/huggingface
HF_HUB_CACHE=/opt/ai-shared/huggingface/hub
HF_DATASETS_CACHE=/opt/ai-shared/datasets
UNSLOTH_STUDIO_HOME=/opt/unsloth/studio-data
UNSLOTH_STUDIO_PASSWORD=${UNSLOTH_PASS}
COLI_MODEL=${COLIBRI_MODEL_PATH}
EOF
chown "$AI_USER":"$AI_GROUP" /opt/ai-shared/ai-common.env
chmod 640 /opt/ai-shared/ai-common.env

echo "==> [5/8] Installazione di Unsloth Studio in /opt/unsloth..."
rm -rf /opt/unsloth/app/*
git clone https://github.com /opt/unsloth/app
chown -R "$AI_USER":"$AI_GROUP" /opt/unsloth/app

sudo -u "$AI_USER" env \
    UNSLOTH_STUDIO_HOME="/opt/unsloth/studio-data" \
    HF_HOME="/opt/ai-shared/huggingface" \
    HF_HUB_CACHE="/opt/ai-shared/huggingface/hub" \
    bash -c 'cd /opt/unsloth/app && ./install.sh --local'

# Individua dinamicamente l'eseguibile unsloth creato dall'installer
UNSLOTH_BIN=$(find /opt/unsloth/studio-data -maxdepth 4 -type f -name "unsloth" -executable | head -n 1)
if [[ -z "$UNSLOTH_BIN" ]]; then
    echo "Errore: eseguibile unsloth non trovato dopo l'installazione."
    exit 1
fi

echo "==> [6/8] Compilazione e installazione di Colibrì in /opt/colibri..."
rm -rf /opt/colibri/app/*
git clone https://github.com/JustVugg/colibri.git /opt/colibri/app
chown -R "$AI_USER":"$AI_GROUP" /opt/colibri

# Compila il motore C di Colibrì e prepara il venv per il server API
sudo -u "$AI_USER" bash -c '
    cd /opt/colibri/app/c && ./setup.sh
    python3 -m venv /opt/colibri/venv
    /opt/colibri/venv/bin/pip install --upgrade pip huggingface_hub safetensors numpy
'
# Link simbolico globale per comodità da terminale
ln -sf /opt/colibri/app/c/coli /usr/local/bin/coli

echo "==> [7/8] Creazione dei servizi systemd persistenti..."

# Servizio 1: Unsloth Studio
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
WorkingDirectory=/opt/unsloth/studio-data
EnvironmentFile=/opt/ai-shared/ai-common.env
ExecStart=${UNSLOTH_BIN} studio -H 0.0.0.0 -p ${UNSLOTH_PORT}
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

# Servizio 2: Colibrì Inference Server (API OpenAI-compatibile)
cat > /etc/systemd/system/colibri.service <<EOF
[Unit]
Description=Colibri Inference Engine Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${AI_USER}
Group=${AI_GROUP}
UMask=0002
WorkingDirectory=/opt/colibri/app
EnvironmentFile=/opt/ai-shared/ai-common.env
Environment="PATH=/opt/colibri/venv/bin:/usr/local/bin:/usr/bin:/bin"
ExecStart=/opt/colibri/app/c/coli serve --host 0.0.0.0 --port ${COLIBRI_PORT}
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

echo "==> [8/8] Configurazione SELinux, Firewalld e attivazione servizi..."

# Contesti SELinux per permettere a systemd di eseguire binari in /opt
semanage fcontext -a -t bin_t "/opt/unsloth/studio-data/.*/bin(/.*)?" 2>/dev/null || true
semanage fcontext -a -t bin_t "/opt/colibri/app/c/coli" 2>/dev/null || true
semanage fcontext -a -t bin_t "/opt/colibri/venv/bin(/.*)?" 2>/dev/null || true
restorecon -Rv /opt/unsloth /opt/colibri

# Apertura porte su firewalld limitate alla sottorete locale
systemctl enable --now firewalld
firewall-cmd --permanent --add-rich-rule="rule family=\"ipv4\" source address=\"${LAN_SUBNET}\" port protocol=\"tcp\" port=\"${UNSLOTH_PORT}\" accept"
firewall-cmd --permanent --add-rich-rule="rule family=\"ipv4\" source address=\"${LAN_SUBNET}\" port protocol=\"tcp\" port=\"${COLIBRI_PORT}\" accept"
firewall-cmd --reload

# Avvio Unsloth Studio (Colibri viene abilitato ma avviato solo se esiste un modello)
systemctl daemon-reload
systemctl enable --now unsloth-studio.service
systemctl enable colibri.service

echo ""
echo "=================================================================="
echo " INSTALLAZIONE COMPLETATA SU FEDORA 45"
echo "=================================================================="
echo " - Utente/Gruppo:   ${AI_USER}:${AI_GROUP}"
echo " - Cache Modelli:   /opt/ai-shared/huggingface"
echo " - Unsloth Studio:  http://$(hostname -I | awk '{print $1}'):${UNSLOTH_PORT}"
echo " - Colibrì API:     http://$(hostname -I | awk '{print $1}'):${COLIBRI_PORT} (in attesa di modello)"
echo ""
echo "NOTA PER COLIBRÌ:"
echo "1. Scarica un modello compatibile in /opt/ai-shared/huggingface/"
echo "2. Aggiorna COLI_MODEL in /opt/ai-shared/ai-common.env"
echo "3. Avvia il servizio con: sudo systemctl start colibri.service"
echo "=================================================================="
