#!/usr/bin/env bash
set -u

# ==============================================================================
# Proxmox Workstation Ram Disk Service
# Percorso target: proxmox-ramdisk/install-ramdisk-orchestrator.sh
# ==============================================================================
#!/usr/bin/env bash
set -u

# ==============================================================================
# Proxmox RAMDisk Orchestrator Installer + LXC RAMDisk/SSH Sync & Remove
# Percorso target: proxmox-ramdisk/install-ramdisk-orchestrator.sh
# ==============================================================================

LXC_CONF_DIR="/etc/pve/lxc/"
EXPECTED_MP="mp0: /mnt/ramdisk,mp=/mnt/ramdisk"
SSHD_CONFIG="/etc/ssh/sshd_config"
SSH_CONNECT_TIMEOUT=5

ORCH_DIR="/opt/ramdisk-orchestrator"
ORCH_CFG="${ORCH_DIR}/config.json"
ORCH_APP="${ORCH_DIR}/app.py"
ORCH_SERVICE="/etc/systemd/system/ramdisk-orchestrator.service"

DEFAULT_WEB_PORT="${WEB_PORT:-8192}"
DEFAULT_CTID="${TARGET_CTID:-107}"
DEFAULT_ENDPOINT="${ENDPOINT_URL:-http://192.168.1.217:8888/v1}"
DEFAULT_CONFIG_PATH_IN_CT="${CONFIG_PATH_IN_CT:-/opt/unsloth.env}"
DEFAULT_SERVICE_NAME="${SERVICE_NAME:-unsloth-studio}"
DEFAULT_RAMDISK_MAX_GB="${RAMDISK_MAX_GB:-40}"
DEFAULT_GPU_VRAM_MAX_GB="${GPU_VRAM_MAX_GB:-16}"

# Colori ANSI
RED='\033[1;31m'
GREEN='\033[1;32m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
CYAN='\033[1;36m'
MAGENTA='\033[1;35m'
BOLD='\033[1m'
NC='\033[0m'

if [[ "$(id -u)" -ne 0 ]]; then
  echo -e "${RED}Errore: esegui questo script come root sull'host Proxmox.${NC}"
  exit 1
fi

remove_ramdisk_from_all_lxc() {
  echo -e "\n${CYAN}================================================================================${NC}"
  echo -e "${CYAN}${BOLD}         RIMOZIONE MOUNTPOINT /mnt/ramdisk DAI CONTAINER LXC                    ${NC}"
  echo -e "${CYAN}================================================================================${NC}"

  mapfile -t conf_files < <(find "$LXC_CONF_DIR" -maxdepth 1 -type f -name "*.conf" | sort -V)

  if [[ "${#conf_files[@]}" -eq 0 ]]; then
    echo -e "${YELLOW}[LXC] Nessun file di configurazione trovato in ${LXC_CONF_DIR}.${NC}"
    return 0
  fi

  for conf_file in "${conf_files[@]}"; do
    local ctid hostname was_running
    ctid="$(basename "$conf_file" .conf)"
    hostname="$(awk -F': ' '/^hostname:/ {print $2}' "$conf_file" | tr -d '[:space:]')"
    [[ -z "$hostname" ]] && hostname="ct-$ctid"

    echo -e "\n${BLUE}--------------------------------------------------------------------------------${NC}"
    echo -e "${BOLD}[CT $ctid ($hostname)] Verifica configurazione: $conf_file${NC}"

    if grep -Eq '^mp[0-9]+:.*(/mnt/ramdisk)' "$conf_file"; then
      was_running=0
      if [[ "$(pct status "$ctid" 2>/dev/null | awk '{print $2}')" == "running" ]]; then
        was_running=1
        echo -e "${YELLOW}  [LXC] Spegnimento container $ctid in corso...${NC}"
        pct shutdown "$ctid" --timeout 30 >/dev/null 2>&1 || pct stop "$ctid" >/dev/null 2>&1 || true
        sleep 2
      fi

      echo -e "${YELLOW}  [CONF] Rimozione mountpoint /mnt/ramdisk da $conf_file...${NC}"
      sed -i -E '/^mp[0-9]+:.*(\/mnt\/ramdisk)/d' "$conf_file"

      if [[ "$was_running" -eq 1 ]]; then
        echo -e "${CYAN}  [LXC] Riavvio container $ctid...${NC}"
        pct start "$ctid" >/dev/null 2>&1 || true
        sleep 2
        echo -e "${GREEN}  [OK] Container $ctid riavviato senza mountpoint /mnt/ramdisk.${NC}"
      else
        echo -e "${GREEN}  [OK] Mountpoint /mnt/ramdisk rimosso (container $ctid era spento, lasciato spento).${NC}"
      fi
    else
      echo -e "${GREEN}  [SKIP] Nessun mountpoint /mnt/ramdisk presente in $conf_file.${NC}"
    fi
  done

  echo -e "\n${CYAN}================================================================================${NC}"
  echo -e "${GREEN}${BOLD}Rimozione RAMDisk e aggiornamento container LXC completati.${NC}"
  echo -e "${CYAN}================================================================================${NC}\n"
}

uninstall_orchestrator_and_ramdisk() {
  echo -e "\n${YELLOW}${BOLD}[REMOVE] Disinstallazione RAMDisk Orchestrator e pulizia RAMDisk...${NC}"

  if systemctl list-unit-files | grep -q '^ramdisk-orchestrator.service'; then
    systemctl stop ramdisk-orchestrator.service >/dev/null 2>&1 || true
    systemctl disable ramdisk-orchestrator.service >/dev/null 2>&1 || true
  fi
  rm -f "$ORCH_SERVICE"
  systemctl daemon-reload >/dev/null 2>&1 || true

  if [[ -d "$ORCH_DIR" ]]; then
    rm -rf "$ORCH_DIR"
    echo -e "${GREEN}[REMOVE] Rimossa directory $ORCH_DIR.${NC}"
  fi

  # Routine dedicata ai container: spegne, rimuove mountpoint da /etc/pve/lxc/ e riavvia
  remove_ramdisk_from_all_lxc

  if mountpoint -q /mnt/ramdisk 2>/dev/null; then
    umount /mnt/ramdisk >/dev/null 2>&1 || umount -l /mnt/ramdisk >/dev/null 2>&1 || true
    echo -e "${GREEN}[REMOVE] Smontato /mnt/ramdisk sull'host.${NC}"
  fi

  if grep -Eq '[[:space:]]/mnt/ramdisk[[:space:]]' /etc/fstab 2>/dev/null; then
    sed -i -E '/[[:space:]]\/mnt\/ramdisk[[:space:]]/d' /etc/fstab
    echo -e "${GREEN}[REMOVE] Rimossa voce /mnt/ramdisk da /etc/fstab.${NC}"
  fi

  exit 0
}

# Gestione argomenti CLI
for arg in "$@"; do
  case "$arg" in
    --remove|-r|remove|uninstall)
      uninstall_orchestrator_and_ramdisk
      ;;
    --help|-h)
      echo "Uso: $0 [--remove]"
      echo "  (nessun argomento) : Installa/aggiorna RAMDisk Orchestrator e configura i container LXC"
      echo "  --remove           : Rimuove il servizio, spegne i CT, rimuove il mountpoint da /etc/pve/lxc/ e li riavvia"
      exit 0
      ;;
  esac
done

ensure_orchestrator_files() {
  mkdir -p "$ORCH_DIR" /mnt/ramdisk/models /mnt/ramdisk/workspace

  if [[ ! -f "$ORCH_CFG" ]]; then
    local gen_token
    if command -v openssl >/dev/null 2>&1; then
      gen_token="$(openssl rand -hex 24)"
    else
      gen_token="RDK-$(date +%s)-$$"
    fi
    [[ -n "${WEB_TOKEN:-}" ]] && gen_token="$WEB_TOKEN"

    cat > "$ORCH_CFG" <<EOF
{
  "web_port": ${DEFAULT_WEB_PORT},
  "web_token": "${gen_token}",
  "target_ctid": ${DEFAULT_CTID},
  "endpoint_url": "${DEFAULT_ENDPOINT}",
  "vram_endpoint_url": "",
  "config_path_in_ct": "${DEFAULT_CONFIG_PATH_IN_CT}",
  "service_name": "${DEFAULT_SERVICE_NAME}",
  "ramdisk_dir": "/mnt/ramdisk",
  "ramdisk_models_dir": "/mnt/ramdisk/models",
  "ramdisk_max_gb": ${DEFAULT_RAMDISK_MAX_GB},
  "gpu_vram_max_gb": ${DEFAULT_GPU_VRAM_MAX_GB}
}
EOF
    echo -e "${GREEN}[ORCH] Creato nuovo $ORCH_CFG con token generato.${NC}"
  else
    echo -e "${CYAN}[ORCH] Preservato $ORCH_CFG esistente (token, porta ed endpoint mantenuti).${NC}"
    python3 - <<PYEOF
import json
path = "${ORCH_CFG}"
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)
data.setdefault("web_port", ${DEFAULT_WEB_PORT})
data.setdefault("target_ctid", ${DEFAULT_CTID})
data.setdefault("endpoint_url", "${DEFAULT_ENDPOINT}")
data.setdefault("vram_endpoint_url", "")
data.setdefault("config_path_in_ct", "${DEFAULT_CONFIG_PATH_IN_CT}")
data.setdefault("service_name", "${DEFAULT_SERVICE_NAME}")
data.setdefault("ramdisk_dir", "/mnt/ramdisk")
data.setdefault("ramdisk_models_dir", "/mnt/ramdisk/models")
data.setdefault("ramdisk_max_gb", ${DEFAULT_RAMDISK_MAX_GB})
data.setdefault("gpu_vram_max_gb", ${DEFAULT_GPU_VRAM_MAX_GB})
with open(path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
PYEOF
  fi

  local tmp_app
  tmp_app="$(mktemp)"
  cat > "$tmp_app" <<'PYEOF'
import json
import os
import subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

CFG_PATH = "/opt/ramdisk-orchestrator/config.json"


def load_cfg():
    with open(CFG_PATH, "r", encoding="utf-8") as f:
        return json.load(f)


def get_ramdisk_stats(cfg):
    rd_dir = cfg.get("ramdisk_dir", "/mnt/ramdisk")
    fallback_max = float(cfg.get("ramdisk_max_gb", 40))
    try:
        st = os.statvfs(rd_dir)
        total_gb = round((st.f_blocks * st.f_frsize) / (1024 ** 3), 2)
        free_gb = round((st.f_bavail * st.f_frsize) / (1024 ** 3), 2)
        used_gb = round(max(0.0, total_gb - free_gb), 2)
        return {"total_gb": total_gb, "used_gb": used_gb, "free_gb": free_gb, "source": "statvfs"}
    except Exception:
        return {"total_gb": fallback_max, "used_gb": 0.0, "free_gb": fallback_max, "source": "config"}


def update_env_file_in_ct(ctid, env_path, updates):
    py_script = f"""
import os
path = {env_path!r}
updates = {updates!r}
os.makedirs(os.path.dirname(path) or "/", exist_ok=True)
lines = []
if os.path.exists(path):
    with open(path, "r", encoding="utf-8") as f:
        lines = f.read().splitlines()
seen = set()
out = []
for line in lines:
    stripped = line.strip()
    if "=" in stripped and not stripped.startswith("#"):
        key = stripped.split("=", 1)[0].strip()
        if key in updates:
            out.append(f"{{key}}={{updates[key]}}")
            seen.add(key)
            continue
    out.append(line)
for k, v in updates.items():
    if k not in seen:
        out.append(f"{{k}}={{v}}")
with open(path, "w", encoding="utf-8") as f:
    f.write("\\n".join(out) + "\\n")
print("UPDATED", path)
"""
    cmd = ["pct", "exec", str(ctid), "--", "python3", "-c", py_script]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
    if res.returncode != 0:
        raise RuntimeError(res.stderr.strip() or res.stdout.strip() or "pct exec error")
    return res.stdout.strip()


def restart_service_in_ct(ctid, service_name):
    cmd = [
        "pct",
        "exec",
        str(ctid),
        "--",
        "bash",
        "-c",
        f"systemctl restart {service_name} 2>/dev/null || service {service_name} restart",
    ]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
    if res.returncode != 0:
        raise RuntimeError(res.stderr.strip() or res.stdout.strip() or "service restart error")
    return f"Service {service_name} restarted on CT {ctid}"


HTML_PAGE = """<!DOCTYPE html>
<html lang="it">
<head>
  <meta charset="utf-8" />
  <title>RAMDisk Manager & Orchestrator</title>
  <style>
    body { font-family: monospace; background: #0055aa; color: #ffffff; margin: 0; padding: 20px; }
    .box { background: #003a75; border: 2px solid #ffffff; padding: 16px; max-width: 900px; margin: 0 auto; }
    h1 { margin-top: 0; color: #ffaa00; font-size: 20px; }
    button { background: #ff8800; color: #000000; border: 2px solid #ffffff; padding: 8px 14px; font-weight: bold; cursor: pointer; margin-right: 8px; }
    pre { background: #000000; color: #00ff88; padding: 12px; border: 1px solid #ffffff; overflow-x: auto; white-space: pre-wrap; }
    .row { margin: 10px 0; }
    input { padding: 6px; width: 320px; font-family: monospace; }
  </style>
</head>
<body>
  <div class="box">
    <h1>RAMDISK MANAGER & UNSLOTH ORCHESTRATOR</h1>
    <div class="row">
      <label>Token: <input id="tokenInput" type="password" placeholder="Inserisci token" /></label>
      <button onclick="saveTokenAndRefresh()">Salva & Aggiorna</button>
    </div>
    <div class="row">
      <button onclick="callAction('status')">Stato RAMDisk</button>
      <button onclick="callAction('enable_ramdisk')">Attiva RAMDisk su /opt/unsloth.env & Riavvia</button>
    </div>
    <pre id="output">In attesa di comando...</pre>
  </div>
  <script>
    function extractToken() {
      const q = new URLSearchParams(window.location.search).get("token");
      if (q) return q;
      const h = new URLSearchParams(window.location.hash.replace(/^#/, "")).get("token");
      if (h) return h;
      return localStorage.getItem("ramdisk_webui_token") || "";
    }
    const tokenInput = document.getElementById("tokenInput");
    const initialToken = extractToken();
    if (initialToken) {
      localStorage.setItem("ramdisk_webui_token", initialToken);
      tokenInput.value = initialToken;
    }
    function saveTokenAndRefresh() {
      localStorage.setItem("ramdisk_webui_token", tokenInput.value.trim());
      callAction("status");
    }
    async function callAction(action) {
      const tok = tokenInput.value.trim() || localStorage.getItem("ramdisk_webui_token") || "";
      const out = document.getElementById("output");
      try {
        const res = await fetch("/api/" + action, {
          method: action === "status" ? "GET" : "POST",
          headers: { "X-Auth-Token": tok, "Content-Type": "application/json" },
          body: action === "status" ? undefined : JSON.stringify({ hf_hub_cache: "/mnt/ramdisk/models" })
        });
        const data = await res.json();
        out.textContent = JSON.stringify(data, null, 2) + "\\n";
      } catch (err) {
        out.textContent = "Errore: " + err.message + "\\n";
      }
    }
    if (initialToken) { callAction("status"); }
  </script>
</body>
</html>
"""


class Handler(BaseHTTPRequestHandler):
    def _authorized(self):
        cfg = load_cfg()
        expected = str(cfg.get("web_token", ""))
        hdr = self.headers.get("X-Auth-Token", "")
        q = parse_qs(urlparse(self.path).query).get("token", [""])[0]
        return bool(expected) and (hdr == expected or q == expected)

    def _json_resp(self, code, payload):
        body = json.dumps(payload, indent=2).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        parsed = urlparse(self.path)
        if parsed.path in ("/", "/index.html"):
            body = HTML_PAGE.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if parsed.path == "/api/status":
            if not self._authorized():
                self._json_resp(401, {"error": "Unauthorized"})
                return
            cfg = load_cfg()
            self._json_resp(200, {
                "ramdisk": get_ramdisk_stats(cfg),
                "target_ctid": cfg.get("target_ctid"),
                "endpoint_url": cfg.get("endpoint_url"),
                "config_path_in_ct": cfg.get("config_path_in_ct"),
                "service_name": cfg.get("service_name"),
            })
            return

        self._json_resp(404, {"error": "Not found"})

    def do_POST(self):
        parsed = urlparse(self.path)
        if not self._authorized():
            self._json_resp(401, {"error": "Unauthorized"})
            return

        length = int(self.headers.get("Content-Length", "0") or "0")
        raw = self.rfile.read(length) if length > 0 else b"{}"
        try:
            payload = json.loads(raw.decode("utf-8") or "{}")
        except Exception:
            payload = {}

        if parsed.path == "/api/enable_ramdisk":
            cfg = load_cfg()
            ctid = cfg.get("target_ctid", 107)
            env_path = cfg.get("config_path_in_ct", "/opt/unsloth.env")
            svc_name = cfg.get("service_name", "unsloth-studio")
            cache_dir = payload.get("hf_hub_cache", cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models"))
            try:
                upd = update_env_file_in_ct(ctid, env_path, {"HF_HUB_CACHE": cache_dir, "RAMDISK_ACTIVE": "1"})
                rst = restart_service_in_ct(ctid, svc_name)
                self._json_resp(200, {"ok": True, "env_update": upd, "service_restart": rst})
            except Exception as exc:
                self._json_resp(500, {"ok": False, "error": str(exc)})
            return

        self._json_resp(404, {"error": "Not found"})

    def log_message(self, fmt, *args):
        return


def main():
    cfg = load_cfg()
    port = int(cfg.get("web_port", 8192))
    server = ThreadingHTTPServer(("0.0.0.0", port), Handler)
    print(f"RAMDisk Orchestrator listening on 0.0.0.0:{port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
PYEOF

  if [[ ! -f "$ORCH_APP" ]] || ! cmp -s "$tmp_app" "$ORCH_APP"; then
    mv "$tmp_app" "$ORCH_APP"
    chmod 755 "$ORCH_APP"
  else
    rm -f "$tmp_app"
  fi

  local tmp_svc
  tmp_svc="$(mktemp)"
  cat > "$tmp_svc" <<EOF
[Unit]
Description=Proxmox RAMDisk Orchestrator WebUI & API
After=network.target mnt-ramdisk.mount
Wants=mnt-ramdisk.mount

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
  else
    rm -f "$tmp_svc"
  fi

  if [[ "$svc_changed" -eq 1 ]]; then
    systemctl daemon-reload
  fi
  systemctl enable --now ramdisk-orchestrator.service >/dev/null 2>&1 || true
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
  local token=""

  token="$(pct exec "$ctid" -- bash -c '
    for f in \
      /etc/ramdisk-orchestrator.env \
      /etc/workbench/config.env \
      /opt/unsloth.env \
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

  local target_user=""
  local target_uid=""
  local target_disp="${DISPLAY:-}"
  local target_wayland="${WAYLAND_DISPLAY:-}"

  if [[ -z "$target_disp" && -z "$target_wayland" ]]; then
    while IFS= read -r line; do
      local sock_name disp_num
      sock_name="$(basename "$line")"
      disp_num="${sock_name#X}"
      if [[ "$disp_num" =~ ^[0-9]+$ ]]; then
        target_disp=":${disp_num}"
        break
      fi
    done < <(find /tmp/.X11-unix -maxdepth 1 -type s -name "X*" 2>/dev/null | sort)
  fi

  if command -v loginctl >/dev/null 2>&1; then
    while read -r _sid uid user _rest; do
      if [[ -n "$user" && "$user" != "root" ]]; then
        target_user="$user"
        target_uid="$uid"
        break
      fi
    done < <(loginctl list-sessions --no-legend 2>/dev/null || true)
  fi

  local ff_profile="/tmp/ramdisk-manager-ff-profile"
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
  ensure_orchestrator_files

  local web_port="${DEFAULT_WEB_PORT}"
  local web_token=""
  if [[ -f "$ORCH_CFG" ]] && command -v python3 >/dev/null 2>&1; then
    web_port="$(python3 -c "import json; d=json.load(open('${ORCH_CFG}')); print(d.get('web_port', '${web_port}'))" 2>/dev/null || echo "$web_port")"
    web_token="$(python3 -c "import json; d=json.load(open('${ORCH_CFG}')); print(d.get('web_token', ''))" 2>/dev/null || true)"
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
  local manager_api_url="http://${host_ip}:${web_port}/api/status"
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

run_ramdisk_lxc_setup_and_report
LXC_CONF_DIR="/etc/pve/lxc/"
EXPECTED_MP="mp0: /mnt/ramdisk,mp=/mnt/ramdisk"
SSHD_CONFIG="/etc/ssh/sshd_config"
SSH_CONNECT_TIMEOUT=5

ORCH_DIR="/opt/ramdisk-orchestrator"
ORCH_CFG="${ORCH_DIR}/config.json"
ORCH_APP="${ORCH_DIR}/app.py"
ORCH_SERVICE="/etc/systemd/system/ramdisk-orchestrator.service"

DEFAULT_WEB_PORT="${WEB_PORT:-8192}"
DEFAULT_CTID="${TARGET_CTID:-107}"
DEFAULT_ENDPOINT="${ENDPOINT_URL:-http://192.168.1.217:8888/v1}"
DEFAULT_CONFIG_PATH_IN_CT="${CONFIG_PATH_IN_CT:-/opt/unsloth.env}"
DEFAULT_SERVICE_NAME="${SERVICE_NAME:-unsloth-studio}"
DEFAULT_RAMDISK_MAX_GB="${RAMDISK_MAX_GB:-40}"
DEFAULT_GPU_VRAM_MAX_GB="${GPU_VRAM_MAX_GB:-16}"

# Colori ANSI
RED='\033[1;31m'
GREEN='\033[1;32m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
CYAN='\033[1;36m'
MAGENTA='\033[1;35m'
BOLD='\033[1m'
NC='\033[0m'

if [[ "$(id -u)" -ne 0 ]]; then
  echo -e "${RED}Errore: esegui questo script come root sull'host Proxmox.${NC}"
  exit 1
fi

ensure_orchestrator_files() {
  mkdir -p "$ORCH_DIR" /mnt/ramdisk/models /mnt/ramdisk/workspace

  if [[ ! -f "$ORCH_CFG" ]]; then
    local gen_token
    if command -v openssl >/dev/null 2>&1; then
      gen_token="$(openssl rand -hex 24)"
    else
      gen_token="RDK-$(date +%s)-$$"
    fi
    [[ -n "${WEB_TOKEN:-}" ]] && gen_token="$WEB_TOKEN"

    cat > "$ORCH_CFG" <<EOF
{
  "web_port": ${DEFAULT_WEB_PORT},
  "web_token": "${gen_token}",
  "target_ctid": ${DEFAULT_CTID},
  "endpoint_url": "${DEFAULT_ENDPOINT}",
  "vram_endpoint_url": "",
  "config_path_in_ct": "${DEFAULT_CONFIG_PATH_IN_CT}",
  "service_name": "${DEFAULT_SERVICE_NAME}",
  "ramdisk_dir": "/mnt/ramdisk",
  "ramdisk_models_dir": "/mnt/ramdisk/models",
  "ramdisk_max_gb": ${DEFAULT_RAMDISK_MAX_GB},
  "gpu_vram_max_gb": ${DEFAULT_GPU_VRAM_MAX_GB}
}
EOF
    echo -e "${GREEN}[ORCH] Creato nuovo $ORCH_CFG con token generato.${NC}"
  else
    echo -e "${CYAN}[ORCH] Preservato $ORCH_CFG esistente (token, porta ed endpoint mantenuti).${NC}"
    python3 - <<PYEOF
import json
path = "${ORCH_CFG}"
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)
data.setdefault("web_port", ${DEFAULT_WEB_PORT})
data.setdefault("target_ctid", ${DEFAULT_CTID})
data.setdefault("endpoint_url", "${DEFAULT_ENDPOINT}")
data.setdefault("vram_endpoint_url", "")
data.setdefault("config_path_in_ct", "${DEFAULT_CONFIG_PATH_IN_CT}")
data.setdefault("service_name", "${DEFAULT_SERVICE_NAME}")
data.setdefault("ramdisk_dir", "/mnt/ramdisk")
data.setdefault("ramdisk_models_dir", "/mnt/ramdisk/models")
data.setdefault("ramdisk_max_gb", ${DEFAULT_RAMDISK_MAX_GB})
data.setdefault("gpu_vram_max_gb", ${DEFAULT_GPU_VRAM_MAX_GB})
with open(path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
PYEOF
  fi

  local tmp_app
  tmp_app="$(mktemp)"
  cat > "$tmp_app" <<'PYEOF'
import json
import os
import subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

CFG_PATH = "/opt/ramdisk-orchestrator/config.json"


def load_cfg():
    with open(CFG_PATH, "r", encoding="utf-8") as f:
        return json.load(f)


def get_ramdisk_stats(cfg):
    rd_dir = cfg.get("ramdisk_dir", "/mnt/ramdisk")
    fallback_max = float(cfg.get("ramdisk_max_gb", 40))
    try:
        st = os.statvfs(rd_dir)
        total_gb = round((st.f_blocks * st.f_frsize) / (1024 ** 3), 2)
        free_gb = round((st.f_bavail * st.f_frsize) / (1024 ** 3), 2)
        used_gb = round(max(0.0, total_gb - free_gb), 2)
        return {"total_gb": total_gb, "used_gb": used_gb, "free_gb": free_gb, "source": "statvfs"}
    except Exception:
        return {"total_gb": fallback_max, "used_gb": 0.0, "free_gb": fallback_max, "source": "config"}


def update_env_file_in_ct(ctid, env_path, updates):
    py_script = f"""
import os
path = {env_path!r}
updates = {updates!r}
os.makedirs(os.path.dirname(path) or "/", exist_ok=True)
lines = []
if os.path.exists(path):
    with open(path, "r", encoding="utf-8") as f:
        lines = f.read().splitlines()
seen = set()
out = []
for line in lines:
    stripped = line.strip()
    if "=" in stripped and not stripped.startswith("#"):
        key = stripped.split("=", 1)[0].strip()
        if key in updates:
            out.append(f"{{key}}={{updates[key]}}")
            seen.add(key)
            continue
    out.append(line)
for k, v in updates.items():
    if k not in seen:
        out.append(f"{{k}}={{v}}")
with open(path, "w", encoding="utf-8") as f:
    f.write("\\n".join(out) + "\\n")
print("UPDATED", path)
"""
    cmd = ["pct", "exec", str(ctid), "--", "python3", "-c", py_script]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
    if res.returncode != 0:
        raise RuntimeError(res.stderr.strip() or res.stdout.strip() or "pct exec error")
    return res.stdout.strip()


def restart_service_in_ct(ctid, service_name):
    cmd = [
        "pct",
        "exec",
        str(ctid),
        "--",
        "bash",
        "-c",
        f"systemctl restart {service_name} 2>/dev/null || service {service_name} restart",
    ]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
    if res.returncode != 0:
        raise RuntimeError(res.stderr.strip() or res.stdout.strip() or "service restart error")
    return f"Service {service_name} restarted on CT {ctid}"


HTML_PAGE = """<!DOCTYPE html>
<html lang="it">
<head>
  <meta charset="utf-8" />
  <title>RAMDisk Manager & Orchestrator</title>
  <style>
    body { font-family: monospace; background: #0055aa; color: #ffffff; margin: 0; padding: 20px; }
    .box { background: #003a75; border: 2px solid #ffffff; padding: 16px; max-width: 900px; margin: 0 auto; }
    h1 { margin-top: 0; color: #ffaa00; font-size: 20px; }
    button { background: #ff8800; color: #000000; border: 2px solid #ffffff; padding: 8px 14px; font-weight: bold; cursor: pointer; margin-right: 8px; }
    pre { background: #000000; color: #00ff88; padding: 12px; border: 1px solid #ffffff; overflow-x: auto; white-space: pre-wrap; }
    .row { margin: 10px 0; }
    input { padding: 6px; width: 320px; font-family: monospace; }
  </style>
</head>
<body>
  <div class="box">
    <h1>RAMDISK MANAGER & UNSLOTH ORCHESTRATOR</h1>
    <div class="row">
      <label>Token: <input id="tokenInput" type="password" placeholder="Inserisci token" /></label>
      <button onclick="saveTokenAndRefresh()">Salva & Aggiorna</button>
    </div>
    <div class="row">
      <button onclick="callAction('status')">Stato RAMDisk</button>
      <button onclick="callAction('enable_ramdisk')">Attiva RAMDisk su /opt/unsloth.env & Riavvia</button>
    </div>
    <pre id="output">In attesa di comando...</pre>
  </div>
  <script>
    function extractToken() {
      const q = new URLSearchParams(window.location.search).get("token");
      if (q) return q;
      const h = new URLSearchParams(window.location.hash.replace(/^#/, "")).get("token");
      if (h) return h;
      return localStorage.getItem("ramdisk_webui_token") || "";
    }
    const tokenInput = document.getElementById("tokenInput");
    const initialToken = extractToken();
    if (initialToken) {
      localStorage.setItem("ramdisk_webui_token", initialToken);
      tokenInput.value = initialToken;
    }
    function saveTokenAndRefresh() {
      localStorage.setItem("ramdisk_webui_token", tokenInput.value.trim());
      callAction("status");
    }
    async function callAction(action) {
      const tok = tokenInput.value.trim() || localStorage.getItem("ramdisk_webui_token") || "";
      const out = document.getElementById("output");
      try {
        const res = await fetch("/api/" + action, {
          method: action === "status" ? "GET" : "POST",
          headers: { "X-Auth-Token": tok, "Content-Type": "application/json" },
          body: action === "status" ? undefined : JSON.stringify({ hf_hub_cache: "/mnt/ramdisk/models" })
        });
        const data = await res.json();
        out.textContent = JSON.stringify(data, null, 2) + "\\n";
      } catch (err) {
        out.textContent = "Errore: " + err.message + "\\n";
      }
    }
    if (initialToken) { callAction("status"); }
  </script>
</body>
</html>
"""


class Handler(BaseHTTPRequestHandler):
    def _authorized(self):
        cfg = load_cfg()
        expected = str(cfg.get("web_token", ""))
        hdr = self.headers.get("X-Auth-Token", "")
        q = parse_qs(urlparse(self.path).query).get("token", [""])[0]
        return bool(expected) and (hdr == expected or q == expected)

    def _json_resp(self, code, payload):
        body = json.dumps(payload, indent=2).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        parsed = urlparse(self.path)
        if parsed.path in ("/", "/index.html"):
            body = HTML_PAGE.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if parsed.path == "/api/status":
            if not self._authorized():
                self._json_resp(401, {"error": "Unauthorized"})
                return
            cfg = load_cfg()
            self._json_resp(200, {
                "ramdisk": get_ramdisk_stats(cfg),
                "target_ctid": cfg.get("target_ctid"),
                "endpoint_url": cfg.get("endpoint_url"),
                "config_path_in_ct": cfg.get("config_path_in_ct"),
                "service_name": cfg.get("service_name"),
            })
            return

        self._json_resp(404, {"error": "Not found"})

    def do_POST(self):
        parsed = urlparse(self.path)
        if not self._authorized():
            self._json_resp(401, {"error": "Unauthorized"})
            return

        length = int(self.headers.get("Content-Length", "0") or "0")
        raw = self.rfile.read(length) if length > 0 else b"{}"
        try:
            payload = json.loads(raw.decode("utf-8") or "{}")
        except Exception:
            payload = {}

        if parsed.path == "/api/enable_ramdisk":
            cfg = load_cfg()
            ctid = cfg.get("target_ctid", 107)
            env_path = cfg.get("config_path_in_ct", "/opt/unsloth.env")
            svc_name = cfg.get("service_name", "unsloth-studio")
            cache_dir = payload.get("hf_hub_cache", cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models"))
            try:
                upd = update_env_file_in_ct(ctid, env_path, {"HF_HUB_CACHE": cache_dir, "RAMDISK_ACTIVE": "1"})
                rst = restart_service_in_ct(ctid, svc_name)
                self._json_resp(200, {"ok": True, "env_update": upd, "service_restart": rst})
            except Exception as exc:
                self._json_resp(500, {"ok": False, "error": str(exc)})
            return

        self._json_resp(404, {"error": "Not found"})

    def log_message(self, fmt, *args):
        return


def main():
    cfg = load_cfg()
    port = int(cfg.get("web_port", 8192))
    server = ThreadingHTTPServer(("0.0.0.0", port), Handler)
    print(f"RAMDisk Orchestrator listening on 0.0.0.0:{port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
PYEOF

  if [[ ! -f "$ORCH_APP" ]] || ! cmp -s "$tmp_app" "$ORCH_APP"; then
    mv "$tmp_app" "$ORCH_APP"
    chmod 755 "$ORCH_APP"
  else
    rm -f "$tmp_app"
  fi

  local tmp_svc
  tmp_svc="$(mktemp)"
  cat > "$tmp_svc" <<EOF
[Unit]
Description=Proxmox RAMDisk Orchestrator WebUI & API
After=network.target mnt-ramdisk.mount
Wants=mnt-ramdisk.mount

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
  else
    rm -f "$tmp_svc"
  fi

  if [[ "$svc_changed" -eq 1 ]]; then
    systemctl daemon-reload
  fi
  systemctl enable --now ramdisk-orchestrator.service >/dev/null 2>&1 || true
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
  local token=""

  token="$(pct exec "$ctid" -- bash -c '
    for f in \
      /etc/ramdisk-orchestrator.env \
      /etc/workbench/config.env \
      /opt/unsloth.env \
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

  local target_user=""
  local target_uid=""
  local target_disp="${DISPLAY:-}"
  local target_wayland="${WAYLAND_DISPLAY:-}"

  if [[ -z "$target_disp" && -z "$target_wayland" ]]; then
    while IFS= read -r line; do
      local sock_name disp_num
      sock_name="$(basename "$line")"
      disp_num="${sock_name#X}"
      if [[ "$disp_num" =~ ^[0-9]+$ ]]; then
        target_disp=":${disp_num}"
        break
      fi
    done < <(find /tmp/.X11-unix -maxdepth 1 -type s -name "X*" 2>/dev/null | sort)
  fi

  if command -v loginctl >/dev/null 2>&1; then
    while read -r _sid uid user _rest; do
      if [[ -n "$user" && "$user" != "root" ]]; then
        target_user="$user"
        target_uid="$uid"
        break
      fi
    done < <(loginctl list-sessions --no-legend 2>/dev/null || true)
  fi

  local ff_profile="/tmp/ramdisk-manager-ff-profile"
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
  ensure_orchestrator_files

  local web_port="${DEFAULT_WEB_PORT}"
  local web_token=""
  if [[ -f "$ORCH_CFG" ]] && command -v python3 >/dev/null 2>&1; then
    web_port="$(python3 -c "import json; d=json.load(open('${ORCH_CFG}')); print(d.get('web_port', '${web_port}'))" 2>/dev/null || echo "$web_port")"
    web_token="$(python3 -c "import json; d=json.load(open('${ORCH_CFG}')); print(d.get('web_token', ''))" 2>/dev/null || true)"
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
  local manager_api_url="http://${host_ip}:${web_port}/api/status"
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

run_ramdisk_lxc_setup_and_report
