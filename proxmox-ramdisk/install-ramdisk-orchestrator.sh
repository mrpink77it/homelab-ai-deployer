#!/usr/bin/env bash
set -euo pipefail

APP_DIR="/opt/ramdisk-orchestrator"
BACKUP_DIR="/var/backups/unsloth-configs"
CONFIG_FILE="${APP_DIR}/config.json"
ORCH_UNIT="/etc/systemd/system/ramdisk-orchestrator.service"
REST_UNIT="/etc/systemd/system/unsloth-config-restore.service"
DEFAULT_PORT="${ORCHESTRATOR_PORT:-8192}"

step_msg() {
  echo ""
  echo "=================================================================="
  echo "[STEP] $1"
  echo "=================================================================="
  sleep 1
}

restore_orig_from_backup() {
  local orig_file="${BACKUP_DIR}/unsloth_config.orig"
  if [[ ! -f "${orig_file}" ]]; then
    echo "[INFO] Nessuno snapshot originale (${orig_file}) trovato: salto il ripristino del file nel container."
    return 0
  fi

  local transport="pct"
  local ctid="107"
  local cfg_path="/opt/unsloth.env"
  local ssh_user="root"
  local ssh_host=""
  local ssh_port="22"
  local ssh_password=""

  if [[ -f "${CONFIG_FILE}" ]]; then
    eval "$(python3 -c '
import json, shlex
d = json.load(open("'"${CONFIG_FILE}"'"))
u = d.get("unsloth", {})
vals = {
  "transport": str(u.get("transport", "pct")),
  "ctid": str(u.get("ctid", "107")),
  "cfg_path": str(u.get("config_path_in_ct", "/opt/unsloth.env")),
  "ssh_user": str(u.get("ssh_user", "root")),
  "ssh_host": str(u.get("ssh_host", "")),
  "ssh_port": str(u.get("ssh_port", 22)),
  "ssh_password": str(u.get("ssh_password", "")),
}
for k, v in vals.items():
    print(f"{k}={shlex.quote(v)}")
')"
  fi

  echo "[RESTORE] Ripristino configurazione originale (${orig_file}) verso ${cfg_path}..."
  if [[ "${transport}" == "ssh" && -n "${ssh_host}" ]]; then
    if [[ -n "${ssh_password}" ]] && command -v sshpass >/dev/null 2>&1; then
      sshpass -p "${ssh_password}" scp -P "${ssh_port}" -o StrictHostKeyChecking=accept-new "${orig_file}" "${ssh_user}@${ssh_host}:${cfg_path}" || true
    else
      scp -P "${ssh_port}" -o StrictHostKeyChecking=accept-new "${orig_file}" "${ssh_user}@${ssh_host}:${cfg_path}" || true
    fi
  elif command -v pct >/dev/null 2>&1; then
    if pct status "${ctid}" 2>/dev/null | grep -qi "running"; then
      pct push "${ctid}" "${orig_file}" "${cfg_path}" || true
    elif pct mount "${ctid}" >/dev/null 2>&1; then
      local dest="/var/lib/lxc/${ctid}/rootfs/${cfg_path#/}"
      mkdir -p "$(dirname "${dest}")"
      cp -f "${orig_file}" "${dest}" || true
      pct unmount "${ctid}" >/dev/null 2>&1 || true
    fi
  fi
}

run_remove() {
  step_msg "1/4 - Arresto e disabilitazione dei servizi systemd dell'orchestratore"
  systemctl stop ramdisk-orchestrator.service 2>/dev/null || true
  systemctl disable ramdisk-orchestrator.service 2>/dev/null || true
  systemctl stop unsloth-config-restore.service 2>/dev/null || true
  systemctl disable unsloth-config-restore.service 2>/dev/null || true
  echo "[OK] Servizi ramdisk-orchestrator.service e unsloth-config-restore.service fermati e disabilitati."

  step_msg "2/4 - Rimozione delle unit file systemd e ricaricamento del daemon"
  rm -f "${ORCH_UNIT}" "${REST_UNIT}"
  systemctl daemon-reload
  systemctl reset-failed 2>/dev/null || true
  echo "[OK] File di servizio eliminati e daemon systemd ricaricato."

  step_msg "3/4 - Ripristino della configurazione originale e rimozione directory applicativa"
  restore_orig_from_backup
  rm -rf "${APP_DIR}"
  echo "[OK] Directory applicativa ${APP_DIR} rimossa."

  step_msg "4/4 - Rimozione dei backup di configurazione in ${BACKUP_DIR}"
  rm -rf "${BACKUP_DIR}"
  echo "[OK] Directory di backup ${BACKUP_DIR} rimossa. Disinstallazione completata."
}

if [[ "${1:-}" == "--remove" ]]; then
  run_remove
  exit 0
fi

step_msg "1/6 - Preparazione directory di lavoro, backup e RAMDisk"
mkdir -p "${APP_DIR}" "${BACKUP_DIR}" /mnt/ramdisk/models
echo "[OK] Verificate directory: ${APP_DIR}, ${BACKUP_DIR}, /mnt/ramdisk/models"

pick_port() {
  local p="$1"
  if ! ss -tln 2>/dev/null | awk '{print $4}' | grep -qE "(:|\b)${p}\$"; then
    echo "$p"
    return
  fi
  for cand in 8192 8193 8194 8200 8899 9090; do
    if ! ss -tln 2>/dev/null | awk '{print $4}' | grep -qE "(:|\b)${cand}\$"; then
      echo "$cand"
      return
    fi
  done
  python3 -c 'import socket; s=socket.socket(); s.bind(("0.0.0.0", 0)); print(s.getsockname()[1]); s.close()'
}

step_msg "2/6 - Inizializzazione o verifica della configurazione in ${CONFIG_FILE}"
if [[ ! -f "${CONFIG_FILE}" ]]; then
  CHOSEN_PORT="$(pick_port "${DEFAULT_PORT}")"
  WEB_TOKEN="$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')"
  cat <<EOF > "${CONFIG_FILE}"
{
  "listen_host": "0.0.0.0",
  "listen_port": ${CHOSEN_PORT},
  "web_token": "${WEB_TOKEN}",
  "ramdisk_models_dir": "/mnt/ramdisk/models",
  "backup_dir": "${BACKUP_DIR}",
  "max_backups": 10,
  "unsloth": {
    "transport": "pct",
    "ctid": "107",
    "endpoint_url": "http://192.168.1.217:8888/v1",
    "api_token": "",
    "config_path_in_ct": "/opt/unsloth.env",
    "service_name": "unsloth-studio",
    "hf_cache_host_path": "/rpool/data/subvol-107-disk-0/opt/unsloth_data/huggingface/hub",
    "ssh_user": "root",
    "ssh_host": "",
    "ssh_port": 22,
    "ssh_password": ""
  }
}
EOF
  chmod 600 "${CONFIG_FILE}"
  echo "[INIT] Creato nuovo file ${CONFIG_FILE} (porta ${CHOSEN_PORT})."
  echo "[INIT] Token Web UI: ${WEB_TOKEN}"
else
  chmod 600 "${CONFIG_FILE}"
  echo "[KEEP] File ${CONFIG_FILE} già presente: mantengo impostazioni e token esistenti."
fi

step_msg "3/6 - Scrittura dello script di ripristino al boot (${APP_DIR}/restore_orig.py)"
cat <<'EOF' > "${APP_DIR}/restore_orig.py"
#!/usr/bin/env python3
import json
import shutil
import subprocess
from pathlib import Path

CONFIG_PATH = Path("/opt/ramdisk-orchestrator/config.json")
ORIG_BACKUP = Path("/var/backups/unsloth-configs/unsloth_config.orig")


def run_cmd(cmd):
    return subprocess.run(cmd, text=True, capture_output=True)


def main():
    if not ORIG_BACKUP.exists():
        print("[RESTORE] Nessuno snapshot unsloth_config.orig presente, nulla da ripristinare.")
        return

    cfg = {}
    if CONFIG_PATH.exists():
        try:
            cfg = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
        except Exception as e:
            print(f"[RESTORE] Errore lettura config.json: {e}")

    u = cfg.get("unsloth", {})
    transport = u.get("transport", "pct")
    ctid = str(u.get("ctid", "107"))
    target_path = u.get("config_path_in_ct", "/opt/unsloth.env")

    if transport == "ssh" and u.get("ssh_host"):
        port = str(u.get("ssh_port", 22))
        user = u.get("ssh_user", "root")
        host = u.get("ssh_host")
        password = u.get("ssh_password", "")
        base_scp = ["scp", "-P", port, "-o", "StrictHostKeyChecking=accept-new"]
        if password:
            base_scp = ["sshpass", "-p", password] + base_scp
        res = run_cmd(base_scp + [str(ORIG_BACKUP), f"{user}@{host}:{target_path}"])
        print(f"[RESTORE] SSH rc={res.returncode} {res.stdout.strip()} {res.stderr.strip()}")
        return

    status = run_cmd(["pct", "status", ctid])
    if "running" in status.stdout.lower():
        res = run_cmd(["pct", "push", ctid, str(ORIG_BACKUP), target_path])
        print(f"[RESTORE] pct push CT {ctid} -> {target_path} rc={res.returncode} {res.stderr.strip()}")
    else:
        mnt = run_cmd(["pct", "mount", ctid])
        if mnt.returncode == 0:
            try:
                rootfs_res = run_cmd(["pct", "config", ctid])
                mp = None
                for line in rootfs_res.stdout.splitlines():
                    if line.startswith("rootfs:"):
                        mp = f"/var/lib/lxc/{ctid}/rootfs"
                        break
                if mp and Path(mp).exists():
                    dest = Path(mp) / target_path.lstrip("/")
                    dest.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(ORIG_BACKUP, dest)
                    print(f"[RESTORE] Copiato su rootfs fermo: {dest}")
            finally:
                run_cmd(["pct", "unmount", ctid])
        else:
            print(f"[RESTORE] Impossibile montare CT {ctid}: {mnt.stderr.strip()}")


if __name__ == "__main__":
    main()
EOF
chmod +x "${APP_DIR}/restore_orig.py"
echo "[OK] Aggiornato e reso eseguibile ${APP_DIR}/restore_orig.py."

step_msg "4/6 - Scrittura del server web e orchestratore (${APP_DIR}/app.py)"
cat <<'EOF' > "${APP_DIR}/app.py"
#!/usr/bin/env python3
import glob
import http.server
import json
import os
import shutil
import socketserver
import subprocess
import tempfile
import urllib.error
import urllib.request
from datetime import datetime
from pathlib import Path
from urllib.parse import urlparse

CONFIG_PATH = Path("/opt/ramdisk-orchestrator/config.json")


def load_config():
    cfg = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
    cfg.setdefault("listen_host", "0.0.0.0")
    cfg.setdefault("listen_port", 8192)
    cfg.setdefault("web_token", "")
    cfg.setdefault("ramdisk_models_dir", "/mnt/ramdisk/models")
    cfg.setdefault("backup_dir", "/var/backups/unsloth-configs")
    cfg.setdefault("max_backups", 10)
    u = cfg.setdefault("unsloth", {})
    u.setdefault("transport", "pct")
    u.setdefault("ctid", "107")
    u.setdefault("endpoint_url", "http://192.168.1.217:8888/v1")
    u.setdefault("api_token", "")
    u.setdefault("config_path_in_ct", "/opt/unsloth.env")
    u.setdefault("service_name", "unsloth-studio")
    u.setdefault("hf_cache_host_path", "/rpool/data/subvol-107-disk-0/opt/unsloth_data/huggingface/hub")
    u.setdefault("ssh_user", "root")
    u.setdefault("ssh_host", "")
    u.setdefault("ssh_port", 22)
    u.setdefault("ssh_password", "")
    return cfg


def save_config(cfg):
    CONFIG_PATH.write_text(json.dumps(cfg, indent=2), encoding="utf-8")
    os.chmod(CONFIG_PATH, 0o600)


def run_cmd(cmd):
    return subprocess.run(cmd, text=True, capture_output=True)


def get_dir_size_gb(path_str):
    p = Path(path_str)
    if not p.exists():
        return 0.0
    seen_inodes = set()
    total_bytes = 0
    for root, _, files in os.walk(p, followlinks=False):
        for name in files:
            fp = Path(root) / name
            try:
                st = os.stat(fp, follow_symlinks=True)
                key = (st.st_dev, st.st_ino)
                if st.st_ino != 0 and key in seen_inodes:
                    continue
                if st.st_ino != 0:
                    seen_inodes.add(key)
                total_bytes += st.st_size
            except OSError:
                continue
    return round(total_bytes / (1024 ** 3), 2)


def classify_model(model_id):
    low = model_id.lower()
    if any(k in low for k in ["embed", "bge", "e5", "nomic", "rerank", "triage", "mini", "0.5b", "0.6b", "1.5b"]):
        return "Embedding & Fast Triage"
    if any(k in low for k in ["coder", "code", "devstral", "qwen2.5-coder", "deepseek-coder", "starcoder"]):
        return "Coding"
    return "System Architect & Ragionamento"


def discover_models(cfg):
    models_map = {}
    u = cfg["unsloth"]
    ep = u.get("endpoint_url", "").rstrip("/")
    if ep:
        req = urllib.request.Request(f"{ep}/models")
        if u.get("api_token"):
            req.add_header("Authorization", f"Bearer {u['api_token']}")
        try:
            with urllib.request.urlopen(req, timeout=3) as resp:
                data = json.loads(resp.read().decode("utf-8"))
                for item in data.get("data", []):
                    mid = item.get("id")
                    if mid:
                        models_map[mid] = {
                            "id": mid,
                            "size_gb": 0.0,
                            "vram_est_gb": 4.0,
                            "role": classify_model(mid),
                            "source": "api",
                            "cache_dir": "",
                        }
        except (urllib.error.URLError, TimeoutError, ValueError):
            pass

    cache_host = Path(u.get("hf_cache_host_path", ""))
    ramdisk_dir = Path(cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models"))
    if cache_host.exists():
        for entry in sorted(cache_host.iterdir()):
            if entry.is_dir() and entry.name.startswith("models--"):
                parts = entry.name.split("--")
                mid = "/".join(parts[1:]) if len(parts) > 2 else entry.name
                sz = get_dir_size_gb(entry)
                vram_est = round(max(2.0, sz * 1.15), 2) if sz > 0 else 4.0
                in_rd = (ramdisk_dir / entry.name).exists()
                prev = models_map.get(mid, {})
                models_map[mid] = {
                    "id": mid,
                    "size_gb": sz if sz > 0 else prev.get("size_gb", 0.0),
                    "vram_est_gb": vram_est,
                    "role": classify_model(mid),
                    "source": "cache+api" if prev else "cache",
                    "cache_dir": str(entry),
                    "in_ramdisk": in_rd,
                }

    for mid, info in models_map.items():
        info.setdefault("in_ramdisk", False)
    return sorted(models_map.values(), key=lambda x: x["id"].lower())


def ct_pull(cfg, remote_path, local_path):
    u = cfg["unsloth"]
    if u.get("transport") == "ssh" and u.get("ssh_host"):
        cmd = ["scp", "-P", str(u.get("ssh_port", 22)), "-o", "StrictHostKeyChecking=accept-new"]
        if u.get("ssh_password"):
            cmd = ["sshpass", "-p", u["ssh_password"]] + cmd
        cmd += [f"{u.get('ssh_user','root')}@{u['ssh_host']}:{remote_path}", local_path]
        return run_cmd(cmd)
    return run_cmd(["pct", "pull", str(u.get("ctid", "107")), remote_path, local_path])


def ct_push(cfg, local_path, remote_path):
    u = cfg["unsloth"]
    if u.get("transport") == "ssh" and u.get("ssh_host"):
        cmd = ["scp", "-P", str(u.get("ssh_port", 22)), "-o", "StrictHostKeyChecking=accept-new"]
        if u.get("ssh_password"):
            cmd = ["sshpass", "-p", u["ssh_password"]] + cmd
        cmd += [local_path, f"{u.get('ssh_user','root')}@{u['ssh_host']}:{remote_path}"]
        return run_cmd(cmd)
    return run_cmd(["pct", "push", str(u.get("ctid", "107")), local_path, remote_path])


def ct_restart_service(cfg):
    u = cfg["unsloth"]
    svc = u.get("service_name", "unsloth-studio").strip()
    if not svc:
        return True, "Nessun servizio configurato per il riavvio."
    if u.get("transport") == "ssh" and u.get("ssh_host"):
        cmd = ["ssh", "-p", str(u.get("ssh_port", 22)), "-o", "StrictHostKeyChecking=accept-new"]
        if u.get("ssh_password"):
            cmd = ["sshpass", "-p", u["ssh_password"]] + cmd
        cmd += [f"{u.get('ssh_user','root')}@{u['ssh_host']}", f"systemctl restart {svc}"]
        res = run_cmd(cmd)
    else:
        res = run_cmd(["pct", "exec", str(u.get("ctid", "107")), "--", "systemctl", "restart", svc])
    if res.returncode == 0:
        return True, f"Servizio '{svc}' riavviato con successo."
    return False, f"Avviso riavvio '{svc}': {(res.stderr or res.stdout).strip()}"


def update_env_content(content: str, ramdisk_dir: str) -> str:
    lines = content.splitlines()
    new_line = f"HF_HUB_CACHE={ramdisk_dir}"
    replaced = False
    out = []
    for line in lines:
        stripped = line.strip()
        if stripped.startswith("HF_HUB_CACHE=") or stripped.startswith("export HF_HUB_CACHE="):
            out.append(new_line)
            replaced = True
        else:
            out.append(line.replace("/opt/unsloth_data/huggingface/hub", ramdisk_dir))
    if not replaced:
        out.append(new_line)
    return "\n".join(out) + "\n"


def rotate_backups(backup_dir: Path, max_backups: int):
    baks = sorted(glob.glob(str(backup_dir / "unsloth_config_*.bak")))
    while len(baks) > max_backups:
        oldest = baks.pop(0)
        try:
            Path(oldest).unlink(missing_ok=True)
        except OSError:
            pass
    return len(baks)


def get_ramdisk_stats(ramdisk_dir_str):
    p = Path(ramdisk_dir_str)
    p.mkdir(parents=True, exist_ok=True)
    st = os.statvfs(p)
    total_gb = round((st.f_blocks * st.f_frsize) / (1024 ** 3), 2)
    free_gb = round((st.f_bavail * st.f_frsize) / (1024 ** 3), 2)
    used_gb = round(max(0.0, total_gb - free_gb), 2)
    return {"total_gb": total_gb, "used_gb": used_gb, "free_gb": free_gb}


def apply_ramdisk_start(cfg, selected_ids, clean_unselected=True):
    logs = []
    ramdisk_dir = Path(cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models"))
    ramdisk_dir.mkdir(parents=True, exist_ok=True)
    backup_dir = Path(cfg.get("backup_dir", "/var/backups/unsloth-configs"))
    backup_dir.mkdir(parents=True, exist_ok=True)
    max_backups = int(cfg.get("max_backups", 10))

    models = discover_models(cfg)
    by_id = {m["id"]: m for m in models}
    wanted_folders = set()

    for mid in selected_ids:
        m = by_id.get(mid)
        if m and m.get("cache_dir"):
            src = Path(m["cache_dir"])
            wanted_folders.add(src.name)

    if clean_unselected:
        for entry in ramdisk_dir.iterdir():
            if entry.name.startswith("models--") and entry.name not in wanted_folders:
                if entry.is_symlink() or entry.is_file():
                    entry.unlink(missing_ok=True)
                else:
                    shutil.rmtree(entry, ignore_errors=True)
                logs.append(f"Rimosso dal RAMDisk: {entry.name}")

    for mid in selected_ids:
        m = by_id.get(mid)
        if not m or not m.get("cache_dir"):
            logs.append(f"Saltato '{mid}': cache locale non trovata.")
            continue
        src = Path(m["cache_dir"])
        dst = ramdisk_dir / src.name
        if dst.exists():
            logs.append(f"Già presente in RAMDisk: {mid}")
            continue
        tmp_dst = ramdisk_dir / f".tmp_{src.name}"
        if tmp_dst.exists():
            shutil.rmtree(tmp_dst, ignore_errors=True)
        shutil.copytree(src, tmp_dst, symlinks=False)
        tmp_dst.rename(dst)
        logs.append(f"Copiato {mid} in {dst}")

    remote_cfg = cfg["unsloth"].get("config_path_in_ct", "/opt/unsloth.env")
    with tempfile.NamedTemporaryFile("w+", delete=False) as tf:
        local_tmp = tf.name
    try:
        pull_res = ct_pull(cfg, remote_cfg, local_tmp)
        if pull_res.returncode == 0:
            orig_snap = backup_dir / "unsloth_config.orig"
            if not orig_snap.exists():
                shutil.copy2(local_tmp, orig_snap)
                logs.append("Creato snapshot originale immutabile (unsloth_config.orig).")
            stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
            bak_file = backup_dir / f"unsloth_config_{stamp}.bak"
            shutil.copy2(local_tmp, bak_file)
            cnt = rotate_backups(backup_dir, max_backups)
            logs.append(f"Backup creato: {bak_file.name} (totale salvati: {cnt}/{max_backups})")
            original_text = Path(local_tmp).read_text(encoding="utf-8")
        else:
            logs.append(f"Nota: impossibile leggere {remote_cfg} dal CT ({pull_res.stderr.strip()}), genero base .env.")
            original_text = "UNSLOTH_STUDIO_HOME=/opt/unsloth\nHF_HOME=/opt/unsloth_data/huggingface\n"

        updated_text = update_env_content(original_text, str(ramdisk_dir))
        Path(local_tmp).write_text(updated_text, encoding="utf-8")
        push_res = ct_push(cfg, local_tmp, remote_cfg)
        if push_res.returncode == 0:
            logs.append(f"Configurazione aggiornata inviata a {remote_cfg}")
        else:
            logs.append(f"Errore invio {remote_cfg}: {push_res.stderr.strip()}")
    finally:
        Path(local_tmp).unlink(missing_ok=True)

    ok_srv, msg_srv = ct_restart_service(cfg)
    logs.append(msg_srv)
    return {"ok": ok_srv, "logs": logs, "ramdisk": get_ramdisk_stats(ramdisk_dir)}


def clear_ramdisk(cfg):
    ramdisk_dir = Path(cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models"))
    ramdisk_dir.mkdir(parents=True, exist_ok=True)
    removed = 0
    for entry in ramdisk_dir.iterdir():
        if entry.is_symlink() or entry.is_file():
            entry.unlink(missing_ok=True)
        else:
            shutil.rmtree(entry, ignore_errors=True)
        removed += 1
    return {"ok": True, "removed": removed, "ramdisk": get_ramdisk_stats(ramdisk_dir)}


HTML_PAGE = """<!doctype html>
<html lang="it">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <title>Proxmox RAMDisk & Unsloth Orchestrator</title>
  <style>
    body { font-family: system-ui, sans-serif; background: #0f172a; color: #e2e8f0; margin: 0; padding: 20px; }
    .card { background: #1e293b; border: 1px solid #334155; border-radius: 10px; padding: 16px; margin-bottom: 16px; }
    .row { display: flex; flex-wrap: wrap; gap: 12px; align-items: center; justify-content: space-between; }
    .cols { display: grid; grid-template-columns: repeat(auto-fit, minmax(280px, 1fr)); gap: 14px; }
    .model-item { background: #0f172a; border: 1px solid #334155; border-radius: 8px; padding: 10px; margin-bottom: 8px; }
    button { background: #2563eb; color: #fff; border: 0; border-radius: 8px; padding: 8px 14px; cursor: pointer; font-weight: 600; }
    button.warn { background: #b91c1c; }
    button.sec { background: #475569; }
    input, select { background: #0f172a; color: #f8fafc; border: 1px solid #475569; border-radius: 6px; padding: 6px 10px; }
    pre { background: #020617; padding: 12px; border-radius: 8px; overflow: auto; max-height: 260px; white-space: pre-wrap; }
    .muted { color: #94a3b8; font-size: 0.9em; }
  </style>
</head>
<body>
  <div id="loginBox" class="card" style="max-width:420px;margin:60px auto;display:none;">
    <h2>Accesso Orchestratore</h2>
    <p class="muted">Inserisci il token configurato.</p>
    <input id="tokenInput" type="password" placeholder="Web Token" style="width:100%;box-sizing:border-box;margin-bottom:10px;">
    <button id="loginBtn" style="width:100%;">Accedi</button>
  </div>

  <div id="appBox" style="display:none;">
    <div class="card">
      <div class="row">
        <div>
          <h2 style="margin:0;">Proxmox RAMDisk Orchestrator</h2>
          <div id="rdStats" class="muted">Caricamento...</div>
        </div>
        <div class="row">
          <span id="selStats">Selezionati: 0.00 GB | Picco VRAM: 0.00 GB</span>
          <button id="startBtn">Start RAMDisk</button>
          <button id="clearBtn" class="warn">Svuota RAMDisk</button>
          <button id="refreshBtn" class="sec">Aggiorna</button>
        </div>
      </div>
      <label class="muted" style="display:inline-block;margin-top:10px;">
        <input type="checkbox" id="cleanUnselected" checked> Rimuovi automaticamente modelli non selezionati all'avvio
      </label>
    </div>

    <div class="cols">
      <div class="card"><h3>1. Coding</h3><div id="col-coding"></div></div>
      <div class="card"><h3>2. System Architect &amp; Ragionamento</h3><div id="col-arch"></div></div>
      <div class="card"><h3>3. Embedding &amp; Fast Triage</h3><div id="col-embed"></div></div>
    </div>

    <div class="card">
      <h3>Autenticazione &amp; Connessioni</h3>
      <div class="row" style="justify-content:flex-start;gap:16px;">
        <label>Trasporto <select id="cfgTransport"><option value="pct">pct</option><option value="ssh">ssh</option></select></label>
        <label>CTID <input id="cfgCtid" style="width:80px;"></label>
        <label>Endpoint API <input id="cfgEndpoint" style="width:240px;"></label>
        <label>File nel CT <input id="cfgPathInCt" style="width:210px;"></label>
        <label>Servizio <input id="cfgService" style="width:160px;"></label>
        <label>Cache Host <input id="cfgCacheHost" style="width:320px;"></label>
        <button id="saveCfgBtn">Salva Connessione</button>
      </div>
    </div>

    <div class="card">
      <h3>Log Operazioni</h3>
      <pre id="logBox">Pronto.</pre>
    </div>
  </div>

<script>
let TOKEN = localStorage.getItem("ramdisk_token") || "";
let STATE = null;

function appendLog(lines) {
  const box = document.getElementById("logBox");
  const txt = Array.isArray(lines) ? lines.join("\\n") : String(lines);
  box.textContent = (box.textContent === "Pronto." ? "" : box.textContent + "\\n") + txt;
  box.scrollTop = box.scrollHeight;
}

async function api(path, opts = {}) {
  opts.headers = Object.assign({ "X-Auth-Token": TOKEN, "Content-Type": "application/json" }, opts.headers || {});
  const res = await fetch(path, opts);
  if (res.status === 401) {
    document.getElementById("appBox").style.display = "none";
    document.getElementById("loginBox").style.display = "block";
    throw new Error("Non autenticato");
  }
  return res.json();
}

function getSelectedIds() {
  return Array.from(document.querySelectorAll(".model-chk:checked")).map(el => el.value);
}

function updateSelStats() {
  const ids = getSelectedIds();
  const byId = Object.fromEntries((STATE.models || []).map(m => [m.id, m]));
  let sumGb = 0, peakVram = 0;
  for (const id of ids) {
    const m = byId[id];
    if (m) {
      sumGb += Number(m.size_gb || 0);
      peakVram = Math.max(peakVram, Number(m.vram_est_gb || 0));
    }
  }
  document.getElementById("selStats").textContent =
    `Selezionati: ${sumGb.toFixed(2)} GB | Picco VRAM (1 modello): ${peakVram.toFixed(2)} GB`;
}

function renderState(data) {
  STATE = data;
  document.getElementById("loginBox").style.display = "none";
  document.getElementById("appBox").style.display = "block";

  const rd = data.ramdisk;
  document.getElementById("rdStats").textContent =
    `RAMDisk (${data.config.ramdisk_models_dir}): Occupato ${rd.used_gb} / ${rd.total_gb} GB (Liberi ${rd.free_gb} GB)`;

  const cols = {
    "Coding": document.getElementById("col-coding"),
    "System Architect & Ragionamento": document.getElementById("col-arch"),
    "Embedding & Fast Triage": document.getElementById("col-embed")
  };
  Object.values(cols).forEach(el => el.innerHTML = "");

  for (const m of (data.models || [])) {
    const div = document.createElement("div");
    div.className = "model-item";
    div.innerHTML = `
      <label style="display:flex;gap:8px;align-items:flex-start;">
        <input type="checkbox" class="model-chk" value="${m.id}" ${m.in_ramdisk ? "checked" : ""}>
        <div>
          <strong>${m.id}</strong><br>
          <span class="muted">Peso: ${m.size_gb} GB | VRAM stima: ~${m.vram_est_gb} GB ${m.in_ramdisk ? "| [In RAMDisk]" : ""}</span>
        </div>
      </label>
    `;
    div.querySelector(".model-chk").addEventListener("change", updateSelStats);
    (cols[m.role] || cols["System Architect & Ragionamento"]).appendChild(div);
  }

  const u = data.config.unsloth;
  document.getElementById("cfgTransport").value = u.transport || "pct";
  document.getElementById("cfgCtid").value = u.ctid || "107";
  document.getElementById("cfgEndpoint").value = u.endpoint_url || "";
  document.getElementById("cfgPathInCt").value = u.config_path_in_ct || "/opt/unsloth.env";
  document.getElementById("cfgService").value = u.service_name || "unsloth-studio";
  document.getElementById("cfgCacheHost").value = u.hf_cache_host_path || "";
  updateSelStats();
}

async function loadState() {
  try {
    const data = await api("/api/state");
    renderState(data);
  } catch (e) {}
}

document.getElementById("loginBtn").addEventListener("click", async () => {
  TOKEN = document.getElementById("tokenInput").value.trim();
  localStorage.setItem("ramdisk_token", TOKEN);
  await loadState();
});

document.getElementById("refreshBtn").addEventListener("click", loadState);

document.getElementById("startBtn").addEventListener("click", async () => {
  const ids = getSelectedIds();
  const clean = document.getElementById("cleanUnselected").checked;
  appendLog(`Avvio staging per ${ids.length} modelli...`);
  const res = await api("/api/start", { method: "POST", body: JSON.stringify({ models: ids, clean_unselected: clean }) });
  appendLog(res.logs || JSON.stringify(res));
  await loadState();
});

document.getElementById("clearBtn").addEventListener("click", async () => {
  if (!confirm("Eliminare tutti i modelli presenti nel RAMDisk?")) return;
  const res = await api("/api/clear-ramdisk", { method: "POST", body: "{}" });
  appendLog(`RAMDisk svuotato (${res.removed} elementi rimossi). Occupato: ${res.ramdisk.used_gb} GB`);
  await loadState();
});

document.getElementById("saveCfgBtn").addEventListener("click", async () => {
  const payload = {
    unsloth: {
      transport: document.getElementById("cfgTransport").value,
      ctid: document.getElementById("cfgCtid").value.trim(),
      endpoint_url: document.getElementById("cfgEndpoint").value.trim(),
      config_path_in_ct: document.getElementById("cfgPathInCt").value.trim(),
      service_name: document.getElementById("cfgService").value.trim(),
      hf_cache_host_path: document.getElementById("cfgCacheHost").value.trim()
    }
  };
  const res = await api("/api/config", { method: "POST", body: JSON.stringify(payload) });
  appendLog(res.message || "Configurazione salvata.");
  await loadState();
});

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
        expected = cfg.get("web_token", "")
        if not expected:
            return True
        got = self.headers.get("X-Auth-Token", "")
        return got == expected

    def _send_json(self, code, payload):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = urlparse(self.path).path
        if path == "/":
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
            safe_cfg = json.loads(json.dumps(cfg))
            safe_cfg["web_token"] = "***" if safe_cfg.get("web_token") else ""
            self._send_json(200, {
                "config": safe_cfg,
                "ramdisk": get_ramdisk_stats(cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models")),
                "models": discover_models(cfg),
            })
            return
        self._send_json(404, {"error": "Not found"})

    def do_POST(self):
        if not self._check_auth():
            self._send_json(401, {"error": "Unauthorized"})
            return
        path = urlparse(self.path).path
        length = int(self.headers.get("Content-Length", "0"))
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

        if path == "/api/config":
            u_in = data.get("unsloth", {})
            for k in ["transport", "ctid", "endpoint_url", "config_path_in_ct", "service_name", "hf_cache_host_path"]:
                if k in u_in:
                    cfg["unsloth"][k] = u_in[k]
            save_config(cfg)
            self._send_json(200, {"ok": True, "message": "Configurazione connessione aggiornata."})
            return

        self._send_json(404, {"error": "Not found"})


def main():
    cfg = load_config()
    host = cfg.get("listen_host", "0.0.0.0")
    port = int(cfg.get("listen_port", 8192))
    server = ThreadingHTTPServer((host, port), Handler)
    print(f"[ORCHESTRATOR] In ascolto su http://{host}:{port}")
    server.serve_forever()


if __name__ == "__main__":
    main()
EOF
chmod +x "${APP_DIR}/app.py"
echo "[OK] Aggiornato e reso eseguibile ${APP_DIR}/app.py."

step_msg "5/6 - Aggiornamento delle unit systemd (ramdisk-orchestrator e unsloth-config-restore)"
TMP_ORCH_UNIT="$(mktemp)"
TMP_REST_UNIT="$(mktemp)"

cat <<EOF > "${TMP_ORCH_UNIT}"
[Unit]
Description=Proxmox RAMDisk & Unsloth Web Orchestrator
After=network-online.target mnt-ramdisk.mount
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/python3 ${APP_DIR}/app.py
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

cat <<EOF > "${TMP_REST_UNIT}"
[Unit]
Description=Restore Original Unsloth Config Before Proxmox Guests Boot
DefaultDependencies=no
After=local-fs.target
Before=pve-guests.service

[Service]
Type=oneshot
ExecStart=/usr/bin/python3 ${APP_DIR}/restore_orig.py

[Install]
WantedBy=multi-user.target
EOF

UNIT_CHANGED=0
if ! cmp -s "${TMP_ORCH_UNIT}" "${ORCH_UNIT}"; then
  mv "${TMP_ORCH_UNIT}" "${ORCH_UNIT}"
  UNIT_CHANGED=1
  echo "[UPD] Aggiornato ${ORCH_UNIT}."
else
  rm -f "${TMP_ORCH_UNIT}"
  echo "[KEEP] ${ORCH_UNIT} invariato."
fi

if ! cmp -s "${TMP_REST_UNIT}" "${REST_UNIT}"; then
  mv "${TMP_REST_UNIT}" "${REST_UNIT}"
  UNIT_CHANGED=1
  echo "[UPD] Aggiornato ${REST_UNIT}."
else
  rm -f "${TMP_REST_UNIT}"
  echo "[KEEP] ${REST_UNIT} invariato."
fi

step_msg "6/6 - Ricaricamento systemd e avvio del servizio orchestratore"
if [[ "${UNIT_CHANGED}" -eq 1 ]]; then
  systemctl daemon-reload
  systemctl enable ramdisk-orchestrator.service unsloth-config-restore.service
  echo "[OK] Daemon ricaricato e servizi abilitati al boot."
fi
systemctl restart ramdisk-orchestrator.service
echo "[OK] Servizio ramdisk-orchestrator.service attivo e in esecuzione."

echo ""
echo "=================================================================="
echo "INSTALLAZIONE COMPLETATA"
echo "=================================================================="
echo "Opzione di disinstallazione (--remove):"
echo "  Per fermare ed eliminare tutti i servizi installati (ramdisk-orchestrator.service"
echo "  e unsloth-config-restore.service), ripristinare la configurazione originale"
echo "  (se presente lo snapshot unsloth_config.orig) e rimuovere ${APP_DIR}"
echo "  e ${BACKUP_DIR}, esegui:"
echo "    $0 --remove"
echo "=================================================================="
