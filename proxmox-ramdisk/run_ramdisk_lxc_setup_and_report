#!/usr/bin/env bash
set -u

# Percorso configurazione LXC (corretto con slash finale)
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
MAGENTA='\033[1;35m'
BOLD='\033[1m'
NC='\033[0m'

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

open_service_in_firefox() {
  local url="$1"

  if ! command -v firefox >/dev/null 2>&1; then
    echo -e "${YELLOW}[BROWSER] Firefox non trovato sull'host: apri manualmente l'URL sopra.${NC}"
    return 0
  fi

  # Cerca una sessione grafica attiva (X11 o Wayland)
  local target_user=""
  local target_uid=""
  local target_disp="${DISPLAY:-}"
  local target_wayland="${WAYLAND_DISPLAY:-}"

  if [[ -z "$target_disp" && -z "$target_wayland" ]]; then
    while IFS= read -r line; do
      # Cerca display X11 attivi in /tmp/.X11-unix
      local sock_name
      sock_name="$(basename "$line")"
      local disp_num="${sock_name#X}"
      if [[ "$disp_num" =~ ^[0-9]+$ ]]; then
        target_disp=":${disp_num}"
        break
      fi
    done < <(find /tmp/.X11-unix -maxdepth 1 -type s -name "X*" 2>/dev/null | sort)
  fi

  # Individua eventuale utente grafico attivo (es. sessione KDE/X11/Wayland)
  if command -v loginctl >/dev/null 2>&1; then
    while read -r sid uid user seat rest; do
      if [[ -n "$user" && "$user" != "root" ]]; then
        target_user="$user"
        target_uid="$uid"
        break
      fi
    done < <(loginctl list-sessions --no-legend 2>/dev/null || true)
  fi

  # Profilo dedicato leggero per finestra pulita
  local ff_profile="/tmp/ramdisk-manager-ff-profile"
  mkdir -p "$ff_profile/chrome"

  # Nasconde barra segnalibri e barra tab extra via userChrome.css se supportato
  cat > "$ff_profile/chrome/userChrome.css" <<'EOF'
#TabsToolbar { visibility: collapse !important; }
#PersonalToolbar { visibility: collapse !important; }
EOF
  user_pref_file="$ff_profile/user.js"
  cat > "$user_pref_file" <<'EOF'
user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);
user_pref("browser.startup.homepage_override.mstone", "ignore");
user_pref("browser.shell.checkDefaultBrowser", false);
EOF

  if [[ -n "$target_user" && -n "$target_uid" ]]; then
    chown -R "$target_user:$target_user" "$ff_profile" 2>/dev/null || true
    local runtime_dir="/run/user/$target_uid"
    if [[ -n "$target_disp" ]]; then
      su - "$target_user" -c "DISPLAY='$target_disp' XDG_RUNTIME_DIR='$runtime_dir' nohup firefox --profile '$ff_profile' --new-window '$url' >/dev/null 2>&1 &" || true
      echo -e "${GREEN}[BROWSER] Firefox avviato su $target_disp per utente $target_user.${NC}"
      return 0
    elif [[ -n "$target_wayland" ]]; then
      su - "$target_user" -c "WAYLAND_DISPLAY='$target_wayland' XDG_RUNTIME_DIR='$runtime_dir' nohup firefox --profile '$ff_profile' --new-window '$url' >/dev/null 2>&1 &" || true
      echo -e "${GREEN}[BROWSER] Firefox avviato su Wayland ($target_wayland) per utente $target_user.${NC}"
      return 0
    fi
  fi

  if [[ -n "$target_disp" ]]; then
    DISPLAY="$target_disp" nohup firefox --profile "$ff_profile" --new-window "$url" >/dev/null 2>&1 &
    echo -e "${GREEN}[BROWSER] Firefox avviato su DISPLAY=$target_disp.${NC}"
  else
    echo -e "${YELLOW}[BROWSER] Nessun display grafico (X11/Wayland) rilevato: impossibile aprire Firefox automaticamente.${NC}"
  fi
}

run_ramdisk_lxc_setup_and_report() {
  # Assicurati che WEB_PORT e WEB_TOKEN siano valorizzati dal config dell'orchestratore se già presente
  local orch_cfg="/opt/ramdisk-orchestrator/config.json"
  local web_port="${WEB_PORT:-8192}"
  local web_token="${WEB_TOKEN:-}"

  if [[ -f "$orch_cfg" ]] && command -v python3 >/dev/null 2>&1; then
    web_port="$(python3 -c "import json; d=json.load(open('$orch_cfg')); print(d.get('web_port', '$web_port'))" 2>/dev/null || echo "$web_port")"
    if [[ -z "$web_token" ]]; then
      web_token="$(python3 -c "import json; d=json.load(open('$orch_cfg')); print(d.get('web_token', ''))" 2>/dev/null || true)"
    fi
  fi
  [[ -z "$web_token" ]] && web_token="RAMDISK-LOCAL-TOKEN"

  local host_ip
  host_ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  [[ -z "$host_ip" ]] && host_ip="127.0.0.1"

  local host_root_hash
  host_root_hash="$(awk -F: '$1 == "root" {print $2}' /etc/shadow)"
  if [[ -z "$host_root_hash" || "$host_root_hash" == "!" || "$host_root_hash" == "*" ]]; then
    echo -e "${RED}Errore: impossibile leggere l'hash password di root dall'host Proxmox.${NC}"
    return 1
  fi

  local ssh_key="/root/.ssh/id_ed25519"
  local ssh_pub="${ssh_key}.pub"
  if [[ ! -f "$ssh_key" ]]; then
    mkdir -p /root/.ssh && chmod 700 /root/.ssh
    ssh-keygen -t ed25519 -N "" -f "$ssh_key" >/dev/null 2>&1
  fi
  local pub_key_content
  pub_key_content="$(cat "$ssh_pub")"

  mapfile -t conf_files < <(find "$LXC_CONF_DIR" -maxdepth 1 -type f -name "*.conf" | sort -V)
  local report_rows=()
  local ciclo=0

  echo -e "\n${CYAN}================================================================================${NC}"
  echo -e "${CYAN}${BOLD}        PROXMOX LXC RAMDISK + SSH + ROOT SYNC & REPORT ORCHESTRATOR           ${NC}"
  echo -e "${CYAN}================================================================================${NC}"

  for conf_file in "${conf_files[@]}"; do
    ciclo=$((ciclo + 1))
    local ctid hostname
    ctid="$(basename "$conf_file" .conf)"
    hostname="$(awk -F': ' '/^hostname:/ {print $2}' "$conf_file" | tr -d '[:space:]')"
    [[ -z "$hostname" ]] && hostname="ct-$ctid"

    echo -e "\n${BLUE}--------------------------------------------------------------------------------${NC}"
    echo -e "${BOLD}[Ciclo #$ciclo] Container LXC $ctid ($hostname) — Config: $conf_file${NC}"
    echo -e "${BLUE}--------------------------------------------------------------------------------${NC}"

    # 1. Controllo e allineamento mountpoint mp0: /mnt/ramdisk,mp=/mnt/ramdisk
    local mp_changed=0
    local current_mp0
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

    local ct_status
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
      local ip_addr webui_token
      ip_addr="$(get_ct_ip "$ctid")"
      webui_token="$(get_webui_token "$ctid" "$hostname")"
      echo -e "  ${BOLD}Ciclo #${ciclo}${NC} | Pass Root: ${RED}NON APPLICATA${NC} | IP Container: ${RED}${ip_addr}${NC} | Connessione Ramdisk: ${RED}FALLITA (CT down)${NC} | Test SSH: ${RED}N/A${NC}"
      report_rows+=("${ctid}|${hostname}|${ip_addr}|${webui_token}|DOWN|FAIL")
      continue
    fi

    # 2. Password root uguale a quella del root Proxmox + PermitRootLogin yes + restart ssh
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

      if command -v systemctl >/dev/null 2>&1 && systemctl list-units --type=service 2>/dev/null | grep -qE 'ssh\.service|sshd\.service'; then
        systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null || service ssh restart 2>/dev/null || true
      else
        service ssh restart 2>/dev/null || service sshd restart 2>/dev/null || /etc/init.d/ssh restart 2>/dev/null || true
      fi
    " >/dev/null 2>&1 && ssh_cfg_ok=1

    # 3. Verifica mountpoint /mnt/ramdisk dentro il container
    local ramdisk_ok=0
    if pct exec "$ctid" -- bash -c "grep -qE '[^[:space:]]+[[:space:]]+/mnt/ramdisk[[:space:]]' /proc/mounts" >/dev/null 2>&1; then
      ramdisk_ok=1
    fi

    local ip_addr webui_token
    ip_addr="$(get_ct_ip "$ctid")"
    webui_token="$(get_webui_token "$ctid" "$hostname")"

    # 4. Test SSH reale verso l'IP del container
    local ssh_test_ok=0
    if [[ "$ip_addr" != "N/D" && "$ssh_cfg_ok" -eq 1 ]]; then
      if ssh -i "$ssh_key" \
        -o BatchMode=yes \
        -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null \
        -o ConnectTimeout="$SSH_CONNECT_TIMEOUT" \
        "root@${ip_addr}" "echo OK" >/dev/null 2>&1; then
        ssh_test_ok=1
      fi
    fi

    local pass_label ramdisk_label ssh_label
    pass_label=$([[ "$pass_ok" -eq 1 ]] && echo -e "${GREEN}SINCRONIZZATA${NC}" || echo -e "${RED}ERRORE${NC}")
    ramdisk_label=$([[ "$ramdisk_ok" -eq 1 ]] && echo -e "${GREEN}ATTIVA (/mnt/ramdisk)${NC}" || echo -e "${RED}NON MONTATA${NC}")
    ssh_label=$([[ "$ssh_test_ok" -eq 1 ]] && echo -e "${GREEN}OK ($ip_addr)${NC}" || echo -e "${YELLOW}FAIL ($ip_addr)${NC}")

    echo -e "  ${BOLD}Ciclo #${ciclo}${NC} | Pass Root: ${pass_label} | IP Container: ${CYAN}${BOLD}${ip_addr}${NC} | Connessione Ramdisk: ${ramdisk_label} | Test SSH: ${ssh_label}"

    report_rows+=("${ctid}|${hostname}|${ip_addr}|${webui_token}|$([[ "$ramdisk_ok" -eq 1 ]] && echo "OK" || echo "NO")|$([[ "$ssh_test_ok" -eq 1 ]] && echo "OK" || echo "FAIL")")
  done

  # Report finale tabellare a colori
  echo -e "\n${CYAN}====================================================================================================${NC}"
  echo -e "${CYAN}${BOLD}                                REPORT FINALE CONTAINER LXC                                         ${NC}"
  echo -e "${CYAN}====================================================================================================${NC}"
  printf "${BOLD}%-6s %-22s %-18s %-34s %-10s %-6s${NC}\n" "CTID" "HOSTNAME" "IP CONTAINER" "TOKEN ACCESSO WEBUI" "RAMDISK" "SSH"
  echo -e "${BLUE}----------------------------------------------------------------------------------------------------${NC}"

  for row in "${report_rows[@]}"; do
    IFS='|' read -r r_ctid r_host r_ip r_tok r_rd r_ssh <<< "$row"
    local ip_col tok_col rd_col ssh_col
    ip_col=$([[ "$r_ip" == "N/D" ]] && echo -e "${RED}${BOLD}" || echo -e "${CYAN}${BOLD}")
    tok_col="${YELLOW}${BOLD}"
    rd_col=$([[ "$r_rd" == "OK" ]] && echo -e "${GREEN}${BOLD}" || echo -e "${RED}${BOLD}")
    ssh_col=$([[ "$r_ssh" == "OK" ]] && echo -e "${GREEN}${BOLD}" || echo -e "${RED}${BOLD}")

    printf "%-6s %-22s ${ip_col}%-18s${NC} ${tok_col}%-34s${NC} ${rd_col}%-10s${NC} ${ssh_col}%-6s${NC}\n" \
      "$r_ctid" "$r_host" "$r_ip" "$r_tok" "$r_rd" "$r_ssh"
  done
  echo -e "${CYAN}====================================================================================================${NC}"

  # Ristampa finale indirizzo API / WebUI / RAMDisk Manager e token
  local manager_base_url="http://${host_ip}:${web_port}"
  local manager_api_url="http://${host_ip}:${web_port}/api/state"
  local manager_auth_url="http://${host_ip}:${web_port}/?token=${web_token}#token=${web_token}"

  echo -e "\n${MAGENTA}====================================================================================================${NC}"
  echo -e "${MAGENTA}${BOLD}                      RAMDISK MANAGER — INDIRIZZI API / WEBUI E TOKEN                              ${NC}"
  echo -e "${MAGENTA}====================================================================================================${NC}"
  echo -e "  ${BOLD}RAMDisk Manager WebUI :${NC} ${GREEN}${BOLD}${manager_base_url}${NC}"
  echo -e "  ${BOLD}Endpoint API Stato    :${NC} ${CYAN}${BOLD}${manager_api_url}${NC}"
  echo -e "  ${BOLD}Token di Accesso      :${NC} ${YELLOW}${BOLD}${web_token}${NC}"
  echo -e "  ${BOLD}URL con Token incluso :${NC} ${CYAN}${manager_auth_url}${NC}"
  echo -e "${MAGENTA}====================================================================================================${NC}\n"

  # Apertura automatica in Firefox
  open_service_in_firefox "$manager_auth_url"
}
