#!/usr/bin/env bash
set -u

LXC_CONF_DIR="/etc/pve/lxc/"
EXPECTED_MP="mp0: /mnt/ramdisk,mp=/mnt/ramdisk"
SSHD_CONFIG="/etc/ssh/sshd_config"
SSH_CONNECT_TIMEOUT=5

# Colori ANSI
RED='\033[1;31m'
GREEN='\033[1;32m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
CYAN='\033[1;36m'
BOLD='\033[1m'
NC='\033[0m'

# Verifica permessi root
if [[ "$(id -u)" -ne 0 ]]; then
  echo -e "${RED}Errore: esegui questo script come root sull'host Proxmox.${NC}"
  exit 1
fi

# Recupera l'hash della password di root dell'host Proxmox da /etc/shadow
HOST_ROOT_HASH="$(awk -F: '$1 == "root" {print $2}' /etc/shadow)"
if [[ -z "$HOST_ROOT_HASH" || "$HOST_ROOT_HASH" == "!" || "$HOST_ROOT_HASH" == "*" ]]; then
  echo -e "${RED}Errore: impossibile leggere l'hash password di root dall'host Proxmox.${NC}"
  exit 1
fi

# Assicura che l'host abbia una chiave SSH per il test SSH verso i container
SSH_KEY="/root/.ssh/id_ed25519"
SSH_PUB="${SSH_KEY}.pub"
if [[ ! -f "$SSH_KEY" ]]; then
  mkdir -p /root/.ssh
  chmod 700 /root/.ssh
  ssh-keygen -t ed25519 -N "" -f "$SSH_KEY" >/dev/null 2>&1
fi
PUB_KEY_CONTENT="$(cat "$SSH_PUB")"

# Recupera lista VMID LXC dai file .conf
mapfile -t CONF_FILES < <(find "$LXC_CONF_DIR" -maxdepth 1 -type f -name "*.conf" | sort -V)

if [[ "${#CONF_FILES[@]}" -eq 0 ]]; then
  echo -e "${YELLOW}Nessun file di configurazione LXC trovato in $LXC_CONF_DIR.${NC}"
  exit 0
fi

# Array per il report finale: "CTID|HOSTNAME|IP|TOKEN|RAMDISK_STATUS|SSH_STATUS"
REPORT_ROWS=()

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
  local token=""

  token="$(pct exec "$ctid" -- bash -c '
    for f in \
      /etc/ramdisk-orchestrator.env \
      /etc/workbench/config.env \
      /opt/*/config.env \
      /opt/*/.env \
      /etc/default/webui* \
      /etc/default/orchestrator*
    do
      if [ -f "$f" ]; then
        val=$(grep -E "^(WEBUI_TOKEN|AUTH_TOKEN|API_TOKEN|TOKEN)=" "$f" 2>/dev/null | head -n1 | cut -d= -f2- | tr -d "\"'\''")
        if [ -n "$val" ]; then
          echo "$val"
          exit 0
        fi
      fi
    done
  ' 2>/dev/null || true)"

  if [[ -z "$token" ]]; then
    token="CT${ctid}-${hostname//[^a-zA-Z0-9_-]/_}"
  fi
  echo "$token"
}

echo -e "${CYAN}================================================================================${NC}"
echo -e "${CYAN}        PROXMOX LXC RAMDISK + SSH + ROOT SYNC & REPORT ORCHESTRATOR           ${NC}"
echo -e "${CYAN}================================================================================${NC}"

ciclo=0

for conf_file in "${CONF_FILES[@]}"; do
  ciclo=$((ciclo + 1))
  ctid="$(basename "$conf_file" .conf)"
  hostname="$(awk -F': ' '/^hostname:/ {print $2}' "$conf_file" | tr -d '[:space:]')"
  [[ -z "$hostname" ]] && hostname="ct-$ctid"

  echo -e "\n${BLUE}--------------------------------------------------------------------------------${NC}"
  echo -e "${BOLD}[Ciclo #$ciclo] Container LXC $ctid ($hostname) — Config: $conf_file${NC}"
  echo -e "${BLUE}--------------------------------------------------------------------------------${NC}"

  # 1. Controllo e allineamento mountpoint mp0: /mnt/ramdisk,mp=/mnt/ramdisk
  mp_changed=0
  current_mp0="$(grep -E '^mp0:' "$conf_file" | head -n1 || true)"

  if [[ -z "$current_mp0" ]]; then
    echo -e "${YELLOW}  [MP0] Assente. Aggiungo: $EXPECTED_MP${NC}"
    echo "$EXPECTED_MP" >> "$conf_file"
    mp_changed=1
  elif [[ "$current_mp0" != "$EXPECTED_MP" ]]; then
    echo -e "${YELLOW}  [MP0] Diverso ('${current_mp0}'). Allineo a: '$EXPECTED_MP'${NC}"
    sed -i "s|^mp0:.*|$EXPECTED_MP|" "$conf_file"
    mp_changed=1
  else
    echo -e "${GREEN}  [MP0] Già allineato: $EXPECTED_MP${NC}"
  fi

  # Controlla stato container e riavvia se modificato il mountpoint
  ct_status="$(pct status "$ctid" 2>/dev/null | awk '{print $2}' || echo "unknown")"

  if [[ "$mp_changed" -eq 1 ]]; then
    if [[ "$ct_status" == "running" ]]; then
      echo -e "${YELLOW}  [LXC] Riavvio container $ctid per applicare il mountpoint...${NC}"
      pct reboot "$ctid" >/dev/null 2>&1 || true
      sleep 3
    else
      echo -e "${CYAN}  [LXC] Avvio container $ctid...${NC}"
      pct start "$ctid" >/dev/null 2>&1 || true
      sleep 2
    fi
    ct_status="$(pct status "$ctid" 2>/dev/null | awk '{print $2}' || echo "unknown")"
  elif [[ "$ct_status" != "running" ]]; then
    echo -e "${CYAN}  [LXC] Container $ctid fermo: avvio temporaneo per configurazione...${NC}"
    pct start "$ctid" >/dev/null 2>&1 || true
    sleep 2
    ct_status="$(pct status "$ctid" 2>/dev/null | awk '{print $2}' || echo "unknown")"
  fi

  if [[ "$ct_status" != "running" ]]; then
    echo -e "${RED}  [ERRORE] Impossibile avviare il container $ctid. Salto comandi interni.${NC}"
    ip_addr="$(get_ct_ip "$ctid")"
    webui_token="$(get_webui_token "$ctid" "$hostname")"
    echo -e "  ${BOLD}Parametri Ciclo #$ciclo:${NC} Pass Root: ${RED}NON APPLICATA${NC} | IP: ${CYAN}${ip_addr}${NC} | Connessione Ramdisk: ${RED}FALLITA (CT down)${NC} | SSH: ${RED}N/A${NC}"
    REPORT_ROWS+=("${ctid}|${hostname}|${ip_addr}|${webui_token}|DOWN|FAIL")
    continue
  fi

  # 2. Allinea password root del container a quella del root Proxmox + configura SSH
  pass_ok=0
  ssh_cfg_ok=0

  if pct exec "$ctid" -- bash -c "printf 'root:%s\n' '$HOST_ROOT_HASH' | chpasswd -e" >/dev/null 2>&1; then
    pass_ok=1
  fi

  pct exec "$ctid" -- bash -c "
    mkdir -p /root/.ssh && chmod 700 /root/.ssh
    touch /root/.ssh/authorized_keys && chmod 600 /root/.ssh/authorized_keys
    grep -qxF '$PUB_KEY_CONTENT' /root/.ssh/authorized_keys || echo '$PUB_KEY_CONTENT' >> /root/.ssh/authorized_keys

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

  # 3. Verifica mount ramdisk dentro il container
  ramdisk_ok=0
  if pct exec "$ctid" -- bash -c "mount | grep -q ' on /mnt/ramdisk type ' || [ -d /mnt/ramdisk ]" >/dev/null 2>&1; then
    if pct exec "$ctid" -- bash -c "grep -qE '[^[:space:]]+[[:space:]]+/mnt/ramdisk[[:space:]]' /proc/mounts" >/dev/null 2>&1; then
      ramdisk_ok=1
    fi
  fi

  ip_addr="$(get_ct_ip "$ctid")"
  webui_token="$(get_webui_token "$ctid" "$hostname")"

  # 4. Test SSH reale verso l'IP del container
  ssh_test_ok=0
  if [[ "$ip_addr" != "N/D" && "$ssh_cfg_ok" -eq 1 ]]; then
    if ssh -i "$SSH_KEY" \
      -o BatchMode=yes \
      -o StrictHostKeyChecking=no \
      -o UserKnownHostsFile=/dev/null \
      -o ConnectTimeout="$SSH_CONNECT_TIMEOUT" \
      "root@${ip_addr}" "echo OK" >/dev/null 2>&1; then
      ssh_test_ok=1
    fi
  fi

  pass_label=$([[ "$pass_ok" -eq 1 ]] && echo -e "${GREEN}SINCRONIZZATA${NC}" || echo -e "${RED}ERRORE${NC}")
  ramdisk_label=$([[ "$ramdisk_ok" -eq 1 ]] && echo -e "${GREEN}ATTIVA (/mnt/ramdisk)${NC}" || echo -e "${RED}NON MONTATA${NC}")
  ssh_label=$([[ "$ssh_test_ok" -eq 1 ]] && echo -e "${GREEN}OK ($ip_addr)${NC}" || echo -e "${YELLOW}FAIL ($ip_addr)${NC}")

  # Stampa a video ad ogni ciclo con test SSH i parametri richiesti
  echo -e "  ${BOLD}Ciclo #${ciclo}${NC} | Pass Root: ${pass_label} | IP Container: ${CYAN}${BOLD}${ip_addr}${NC} | Connessione Ramdisk: ${ramdisk_label} | Test SSH: ${ssh_label}"

  REPORT_ROWS+=("${ctid}|${hostname}|${ip_addr}|${webui_token}|$([[ "$ramdisk_ok" -eq 1 ]] && echo "OK" || echo "NO")|$([[ "$ssh_test_ok" -eq 1 ]] && echo "OK" || echo "FAIL")")
done

# Report finale a tabella con colori per i dati essenziali
echo -e "\n${CYAN}====================================================================================================${NC}"
echo -e "${CYAN}${BOLD}                                REPORT FINALE CONTAINER LXC                                         ${NC}"
echo -e "${CYAN}====================================================================================================${NC}"
printf "${BOLD}%-6s %-22s %-18s %-34s %-10s %-6s${NC}\n" "CTID" "HOSTNAME" "IP CONTAINER" "TOKEN ACCESSO WEBUI" "RAMDISK" "SSH"
echo -e "${BLUE}----------------------------------------------------------------------------------------------------${NC}"

for row in "${REPORT_ROWS[@]}"; do
  IFS='|' read -r r_ctid r_host r_ip r_tok r_rd r_ssh <<< "$row"

  ip_col="${CYAN}${BOLD}"
  [[ "$r_ip" == "N/D" ]] && ip_col="${RED}${BOLD}"

  tok_col="${YELLOW}${BOLD}"
  rd_col=$([[ "$r_rd" == "OK" ]] && echo -e "${GREEN}${BOLD}" || echo -e "${RED}${BOLD}")
  ssh_col=$([[ "$r_ssh" == "OK" ]] && echo -e "${GREEN}${BOLD}" || echo -e "${RED}${BOLD}")

  printf "%-6s %-22s ${ip_col}%-18s${NC} ${tok_col}%-34s${NC} ${rd_col}%-10s${NC} ${ssh_col}%-6s${NC}\n" \
    "$r_ctid" "$r_host" "$r_ip" "$r_tok" "$r_rd" "$r_ssh"
done

echo -e "${CYAN}====================================================================================================${NC}\n"
