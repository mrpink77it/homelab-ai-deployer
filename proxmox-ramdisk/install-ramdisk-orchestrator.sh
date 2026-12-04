#!/usr/bin/env bash
set -euo pipefail

APP_DIR="/opt/ramdisk-orchestrator"
ASSETS_DIR="${APP_DIR}/assets"
BACKUP_DIR="/var/backups/unsloth-configs"
CONFIG_FILE="${APP_DIR}/config.json"
START_PORT=8192

echo "=== Installazione / Aggiornamento Proxmox RAMDisk & Unsloth Orchestrator ==="

mkdir -p "$APP_DIR" "$ASSETS_DIR" "$BACKUP_DIR"

# Installazione automatica dipendenze Vulkan sull'host
if command -v apt-get >/dev/null 2>&1; then
    echo "[OK] Verifica e installazione dipendenze Vulkan (mesa-vulkan-drivers, vulkan-tools, libvulkan1)..."
    DEBIAN_FRONTEND=noninteractive apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq mesa-vulkan-drivers vulkan-tools libvulkan1
fi

# 1. Gestione config.json: crea solo se non esiste, altrimenti preserva le impostazioni esistenti
IS_NEW_INSTALL=false
if [ ! -f "$CONFIG_FILE" ]; then
    IS_NEW_INSTALL=true
    PORT=$START_PORT
    while ss -tuln | grep -q ":${PORT} "; do
        echo "Porta ${PORT} occupata, passo alla successiva..."
        PORT=$((PORT + 1))
    done
    echo "[OK] Prima installazione. Porta selezionata: ${PORT}"

    WEB_TOKEN=$(openssl rand -hex 16)

    cat <<EOF > "$CONFIG_FILE"
{
  "web_port": ${PORT},
  "web_token": "${WEB_TOKEN}",
  "ramdisk_models_dir": "/mnt/ramdisk/models",
  "ramdisk_max_gb": 40,
  "gpu_vram_max_gb": 16,
  "unsloth": {
    "mode": "pct",
    "ctid": "107",
    "endpoint_url": "http://192.168.1.217:8888/v1",
    "vram_endpoint_url": "",
    "api_token": "sk-unsloth-local",
    "hf_cache_host_path": "/rpool/data/subvol-107-disk-0/opt/unsloth_data/huggingface/hub",
    "config_path_in_ct": "/opt/unsloth_data/config.yaml",
    "service_name": "unsloth-studio",
    "ssh_host": "192.168.1.217",
    "ssh_port": 22,
    "ssh_user": "root",
    "ssh_password": ""
  },
  "agent": {
    "name": "Hermes / OpenClaw",
    "endpoint_url": "http://127.0.0.1:8080",
    "api_token": "",
    "ctid": "",
    "ssh_host": "",
    "ssh_port": 22,
    "ssh_user": "root",
    "ssh_password": ""
  }
}
EOF
    chmod 600 "$CONFIG_FILE"
else
    echo "[OK] Configurazione esistente rilevata in ${CONFIG_FILE}: verrà preservata."
    chmod 600 "$CONFIG_FILE"
    PORT=$(python3 -c 'import json; print(json.load(open("'"$CONFIG_FILE"'")).get("web_port", 8192))')
    WEB_TOKEN=$(python3 -c 'import json; print(json.load(open("'"$CONFIG_FILE"'")).get("web_token", ""))')
fi

# 2. Crea SVG in /opt/ramdisk-orchestrator/assets solo se non esistono già (mai sovrascritti)
HOME_SVG_FILE="${ASSETS_DIR}/home-logo.svg"
if [ ! -f "$HOME_SVG_FILE" ]; then
    cat <<'EOF' > "$HOME_SVG_FILE"
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256" width="256" height="256" fill="none" role="img" aria-label="Punto Elettronica Symbol">
  <circle cx="128" cy="128" r="112" stroke="currentColor" stroke-width="14"/>
  <path fill="currentColor" fill-rule="evenodd" d="
    M 128 28
    A 100 100 0 1 0 228 128
    A 100 100 0 0 0 128 28 Z
    M 68 80
    H 118 V 98 H 86 V 114 H 124 V 132 H 68 Z
    M 136 60
    H 190 V 78 H 158 V 96 H 196 V 114 H 136 Z
    M 78 144
    H 110 V 162 H 98 V 184 H 124 V 202 H 78 Z
    M 136 132
    H 188 V 150 H 156 V 166 H 182 V 184 H 136 Z
    M 150 192
    H 184 V 210 H 150 Z
  "/>
</svg>
EOF
    echo "[OK] Creato ${HOME_SVG_FILE}"
else
    echo "[OK] ${HOME_SVG_FILE} esistente: preservato senza sovrascrittura."
fi

LOGIN_SVG_FILE="${ASSETS_DIR}/login-logo.svg"
if [ ! -f "$LOGIN_SVG_FILE" ]; then
    cat <<'EOF' > "$LOGIN_SVG_FILE"
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 420 290" width="420" height="290" fill="none" role="img" aria-label="Punto Elettronica - Experts in Process Control">
  <g transform="translate(124, 10)" color="#60a5fa">
    <circle cx="86" cy="86" r="76" stroke="currentColor" stroke-width="10"/>
    <path fill="currentColor" fill-rule="evenodd" d="
      M 86 19
      A 67 67 0 1 0 153 86
      A 67 67 0 0 0 86 19 Z
      M 46 54
      H 80 V 66 H 58 V 77 H 84 V 89 H 46 Z
      M 92 40
      H 128 V 52 H 107 V 64 H 132 V 76 H 92 Z
      M 53 97
      H 75 V 109 H 66 V 124 H 84 V 136 H 53 Z
      M 92 89
      H 126 V 101 H 105 V 112 H 122 V 124 H 92 Z
      M 102 130
      H 124 V 142 H 102 Z
    "/>
  </g>
  <text x="210" y="212" text-anchor="middle" fill="#f8fafc" font-family="system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif" font-size="28" font-weight="800" letter-spacing="4">PUNTO ELETTRONICA</text>
  <text x="210" y="244" text-anchor="middle" fill="#93c5fd" font-family="system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif" font-size="13" font-weight="700" letter-spacing="3">EXPERTS IN PROCESS CONTROL</text>
</svg>
EOF
    echo "[OK] Creato ${LOGIN_SVG_FILE}"
else
    echo "[OK] ${LOGIN_SVG_FILE} esistente: preservato senza sovrascrittura."
fi

# 3. Aggiorna sempre lo script di ripristino al boot
cat <<'EOF' > "${APP_DIR}/restore_orig.py"
#!/usr/bin/env python3
import json
import os
import subprocess

CONFIG_FILE = "/opt/ramdisk-orchestrator/config.json"
BACKUP_DIR = "/var/backups/unsloth-configs"
ORIG_FILE = os.path.join(BACKUP_DIR, "unsloth_config.orig")

def main():
    if not os.path.exists(ORIG_FILE) or not os.path.exists(CONFIG_FILE):
        print("Nessuna configurazione originale da ripristinare.")
        return

    with open(CONFIG_FILE, "r", encoding="utf-8") as f:
        cfg = json.load(f)

    u = cfg.get("unsloth", {})
    ctid = str(u.get("ctid", "")).strip()
    target_path = u.get("config_path_in_ct", "").strip()

    if u.get("mode") == "pct" and ctid and target_path:
        status = subprocess.run(["pct", "status", ctid], capture_output=True, text=True).stdout
        if "running" in status:
            subprocess.run(["pct", "push", ctid, ORIG_FILE, target_path], check=False)
            svc = u.get("service_name", "").strip()
            if svc:
                subprocess.run(["pct", "exec", ctid, "--", "systemctl", "restart", svc], check=False)
            print(f"Ripristinato {target_path} su LXC {ctid}")
        else:
            subprocess.run(["pct", "mount", ctid], check=False)
            rootfs_target = f"/var/lib/lxc/{ctid}/rootfs{target_path}"
            if os.path.exists(os.path.dirname(rootfs_target)):
                subprocess.run(["cp", "-f", ORIG_FILE, rootfs_target], check=False)
            subprocess.run(["pct", "unmount", ctid], check=False)
            print(f"Ripristinato {target_path} su rootfs spento LXC {ctid}")

if __name__ == "__main__":
    main()
EOF
chmod +x "${APP_DIR}/restore_orig.py"

# 4. Aggiorna sempre il Backend + Frontend Web App
cat <<'EOF' > "${APP_DIR}/app.py"
#!/usr/bin/env python3
import http.server
import socketserver
import json
import os
import re
import glob
import time
import shutil
import subprocess
import urllib.request
from datetime import datetime
from urllib.parse import urlparse, parse_qs, urljoin

APP_DIR = "/opt/ramdisk-orchestrator"
ASSETS_DIR = os.path.join(APP_DIR, "assets")
CONFIG_FILE = os.path.join(APP_DIR, "config.json")
BACKUP_DIR = "/var/backups/unsloth-configs"
ORIG_FILE = os.path.join(BACKUP_DIR, "unsloth_config.orig")

ICON_ONLY_SVG = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256" width="256" height="256" fill="none" role="img" aria-label="Punto Elettronica Symbol">
  <circle cx="128" cy="128" r="112" stroke="currentColor" stroke-width="14"/>
  <path fill="currentColor" fill-rule="evenodd" d="
    M 128 28
    A 100 100 0 1 0 228 128
    A 100 100 0 0 0 128 28 Z
    M 68 80
    H 118 V 98 H 86 V 114 H 124 V 132 H 68 Z
    M 136 60
    H 190 V 78 H 158 V 96 H 196 V 114 H 136 Z
    M 78 144
    H 110 V 162 H 98 V 184 H 124 V 202 H 78 Z
    M 136 132
    H 188 V 150 H 156 V 166 H 182 V 184 H 136 Z
    M 150 192
    H 184 V 210 H 150 Z
  "/>
</svg>"""

LOGIN_WITH_TEXT_SVG = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 420 290" width="420" height="290" fill="none" role="img" aria-label="Punto Elettronica - Experts in Process Control">
  <g transform="translate(124, 10)" color="#60a5fa">
    <circle cx="86" cy="86" r="76" stroke="currentColor" stroke-width="10"/>
    <path fill="currentColor" fill-rule="evenodd" d="
      M 86 19
      A 67 67 0 1 0 153 86
      A 67 67 0 0 0 86 19 Z
      M 46 54
      H 80 V 66 H 58 V 77 H 84 V 89 H 46 Z
      M 92 40
      H 128 V 52 H 107 V 64 H 132 V 76 H 92 Z
      M 53 97
      H 75 V 109 H 66 V 124 H 84 V 136 H 53 Z
      M 92 89
      H 126 V 101 H 105 V 112 H 122 V 124 H 92 Z
      M 102 130
      H 124 V 142 H 102 Z
    "/>
  </g>
  <text x="210" y="212" text-anchor="middle" fill="#f8fafc" font-family="system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif" font-size="28" font-weight="800" letter-spacing="4">PUNTO ELETTRONICA</text>
  <text x="210" y="244" text-anchor="middle" fill="#93c5fd" font-family="system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif" font-size="13" font-weight="700" letter-spacing="3">EXPERTS IN PROCESS CONTROL</text>
</svg>"""

def _read_asset_svg(filename, fallback_svg):
    p = os.path.join(ASSETS_DIR, filename)
    if os.path.isfile(p):
        try:
            with open(p, "r", encoding="utf-8") as f:
                txt = f.read().strip()
                if txt:
                    return txt
        except OSError:
            pass
    return fallback_svg

def _build_ico_bytes(svg_text):
    svg_bytes = svg_text.encode("utf-8")
    header = b"\x00\x00\x01\x00\x01\x00"
    w = 32
    h = 32
    planes = 1
    bpp = 32
    size = len(svg_bytes)
    offset = 6 + 16
    entry = bytes([
        w & 0xFF, h & 0xFF, 0, 0,
        planes & 0xFF, (planes >> 8) & 0xFF,
        bpp & 0xFF, (bpp >> 8) & 0xFF,
        size & 0xFF, (size >> 8) & 0xFF, (size >> 16) & 0xFF, (size >> 24) & 0xFF,
        offset & 0xFF, (offset >> 8) & 0xFF, (offset >> 16) & 0xFF, (offset >> 24) & 0xFF
    ])
    return header + entry + svg_bytes

def load_config():
    with open(CONFIG_FILE, "r", encoding="utf-8") as f:
        return json.load(f)

def save_config(cfg):
    with open(CONFIG_FILE, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2)

def get_dir_size_gb(path):
    if not os.path.exists(path):
        return 0.0
    seen_targets = set()
    total = 0
    for dirpath, _, filenames in os.walk(path, followlinks=False):
        for fname in filenames:
            fp = os.path.join(dirpath, fname)
            try:
                real_fp = os.path.realpath(fp)
                if real_fp not in seen_targets and os.path.isfile(real_fp):
                    seen_targets.add(real_fp)
                    total += os.path.getsize(real_fp)
            except OSError:
                pass
    return round(total / (1024**3), 2)

def get_ramdisk_stats(cfg):
    fallback_max = float(cfg.get("ramdisk_max_gb", 40) or 40)
    rd_models_dir = cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models")
    mount_candidate = "/mnt/ramdisk" if os.path.ismount("/mnt/ramdisk") else (
        rd_models_dir if os.path.exists(rd_models_dir) else (
            os.path.dirname(rd_models_dir) if os.path.exists(os.path.dirname(rd_models_dir)) else ""
        )
    )
    used_gb = get_dir_size_gb(rd_models_dir)
    if mount_candidate and os.path.exists(mount_candidate):
        try:
            st = os.statvfs(mount_candidate)
            total_bytes = st.f_blocks * st.f_frsize
            free_bytes = st.f_bfree * st.f_frsize
            if total_bytes > 0:
                total_gb = round(total_bytes / (1024**3), 2)
                fs_used_gb = round((total_bytes - free_bytes) / (1024**3), 2)
                actual_used = max(used_gb, fs_used_gb)
                free_gb = round(max(0.0, total_gb - actual_used), 2)
                return {
                    "max_gb": total_gb,
                    "used_gb": actual_used,
                    "free_gb": free_gb,
                    "source": f"statvfs ({mount_candidate})"
                }
        except OSError:
            pass
    return {
        "max_gb": fallback_max,
        "used_gb": used_gb,
        "free_gb": round(max(0.0, fallback_max - used_gb), 2),
        "source": "config"
    }

def get_cpu_usage_percent():
    def read_cpu():
        try:
            with open("/proc/stat", "r", encoding="utf-8") as f:
                for line in f:
                    if line.startswith("cpu "):
                        parts = [float(x) for x in line.split()[1:]]
                        idle = parts[3] + (parts[4] if len(parts) > 4 else 0.0)
                        total = sum(parts)
                        return total, idle
        except OSError:
            pass
        return None

    s1 = read_cpu()
    if not s1:
        return 0.0
    time.sleep(0.12)
    s2 = read_cpu()
    if not s2:
        return 0.0
    dt = s2[0] - s1[0]
    di = s2[1] - s1[1]
    if dt <= 0:
        return 0.0
    pct = max(0.0, min(100.0, ((dt - di) / dt) * 100.0))
    return round(pct, 1)

def get_system_ram_stats():
    mem_total_kb = 0.0
    mem_avail_kb = 0.0
    try:
        with open("/proc/meminfo", "r", encoding="utf-8") as f:
            for line in f:
                if line.startswith("MemTotal:"):
                    mem_total_kb = float(line.split()[1])
                elif line.startswith("MemAvailable:"):
                    mem_avail_kb = float(line.split()[1])
    except OSError:
        pass
    total_gb = round(mem_total_kb / (1024**2), 2) if mem_total_kb > 0 else 0.0
    avail_gb = round(mem_avail_kb / (1024**2), 2) if mem_avail_kb > 0 else 0.0
    used_gb = round(max(0.0, total_gb - avail_gb), 2) if total_gb > 0 else 0.0
    pct = round((used_gb / total_gb) * 100.0, 1) if total_gb > 0 else 0.0
    return {
        "total_gb": total_gb,
        "used_gb": used_gb,
        "available_gb": avail_gb,
        "used_percent": pct
    }

def _parse_vram_from_payload(data):
    total_gb = 0.0
    free_gb = None
    found = False

    def walk(obj):
        nonlocal total_gb, free_gb, found
        if isinstance(obj, dict):
            for k, v in obj.items():
                kl = str(k).lower()
                if isinstance(v, (int, float)) and not isinstance(v, bool) and v > 0:
                    if any(x in kl for x in ["vram_total_mb", "total_vram_mb", "gpu_memory_total_mb", "memory_total_mb"]):
                        total_gb = max(total_gb, float(v) / 1024.0)
                        found = True
                    elif any(x in kl for x in ["vram_total_gb", "total_vram_gb", "vram_gb", "gpu_vram_gb"]):
                        total_gb = max(total_gb, float(v))
                        found = True
                    elif any(x in kl for x in ["vram_total_bytes", "total_vram_bytes", "memory_total_bytes"]):
                        total_gb = max(total_gb, float(v) / (1024**3))
                        found = True
                    elif any(x in kl for x in ["vram_free_gb", "free_vram_gb", "available_vram_gb"]):
                        free_gb = float(v)
                    elif any(x in kl for x in ["vram_free_mb", "free_vram_mb", "available_vram_mb"]):
                        free_gb = float(v) / 1024.0
                    elif any(x in kl for x in ["vram_free_bytes", "free_vram_bytes", "available_vram_bytes"]):
                        free_gb = float(v) / (1024**3)
            for v in obj.values():
                walk(v)
        elif isinstance(obj, list):
            gpu_sum_gb = 0.0
            gpu_items = 0
            for item in obj:
                if isinstance(item, dict):
                    val_gb = 0.0
                    for k, v in item.items():
                        kl = str(k).lower()
                        if isinstance(v, (int, float)) and not isinstance(v, bool) and v > 0:
                            if "vram_gb" in kl or "memory_gb" in kl:
                                val_gb = max(val_gb, float(v))
                            elif "vram_mb" in kl or "memory_mb" in kl or "total_mb" in kl:
                                val_gb = max(val_gb, float(v) / 1024.0)
                            elif "vram_bytes" in kl or "memory_bytes" in kl or "total_bytes" in kl:
                                val_gb = max(val_gb, float(v) / (1024**3))
                    if val_gb > 0:
                        gpu_sum_gb += val_gb
                        gpu_items += 1
                walk(item)
            if gpu_items > 0 and gpu_sum_gb > total_gb:
                total_gb = gpu_sum_gb
                found = True

    walk(data)
    return (round(total_gb, 2), round(free_gb, 2) if free_gb is not None else None) if found else None

def _parse_vram_from_prometheus(text):
    totals = []
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        low = line.lower()
        if ("vram" in low or "gpu_mem" in low) and ("total" in low or "bytes" in low or "mb" in low):
            parts = line.split()
            if len(parts) >= 2:
                try:
                    val = float(parts[-1])
                    if val > 0:
                        if "mb" in low:
                            totals.append(val / 1024.0)
                        elif "gb" in low:
                            totals.append(val)
                        else:
                            totals.append(val / (1024**3))
                except ValueError:
                    pass
    if totals:
        return round(sum(totals), 2)
    return None

def query_endpoint_vram(u_cfg):
    endpoint = (u_cfg.get("endpoint_url") or "").strip()
    custom_vram_url = (u_cfg.get("vram_endpoint_url") or "").strip()
    token = (u_cfg.get("api_token") or "").strip()
    headers = {"Accept": "application/json, text/plain;q=0.9, */*;q=0.5"}
    if token:
        headers["Authorization"] = f"Bearer {token}"

    candidates = []
    if custom_vram_url:
        candidates.append(custom_vram_url)
    if endpoint:
        base = endpoint if endpoint.endswith("/") else endpoint + "/"
        root_url = re.sub(r"/v1/?$", "/", base)
        for rel in ["vram", "v1/gpu", "v1/system", "system", "health", "metrics", "v1/metrics", "models", "v1/models"]:
            u_cand = urljoin(base, rel)
            if u_cand not in candidates:
                candidates.append(u_cand)
            u_root = urljoin(root_url, rel)
            if u_root not in candidates:
                candidates.append(u_root)

    for url in candidates:
        try:
            req = urllib.request.Request(url, headers=headers)
            with urllib.request.urlopen(req, timeout=1.5) as resp:
                raw = resp.read().decode("utf-8", errors="ignore").strip()
                if not raw:
                    continue
                if raw.startswith("{") or raw.startswith("["):
                    parsed = json.loads(raw)
                    res = _parse_vram_from_payload(parsed)
                    if res and res[0] > 0:
                        return {
                            "max_gb": res[0],
                            "free_gb": res[1],
                            "source": f"endpoint ({urlparse(url).path or '/'})"
                        }
                else:
                    prom_gb = _parse_vram_from_prometheus(raw)
                    if prom_gb and prom_gb > 0:
                        return {
                            "max_gb": prom_gb,
                            "free_gb": None,
                            "source": f"endpoint ({urlparse(url).path or '/'})"
                        }
        except Exception:
            continue
    return None

def _extract_vulkan_devices():
    devices = []
    try:
        r = subprocess.run(["vulkaninfo"], capture_output=True, text=True, timeout=4)
        if r.returncode != 0 or not r.stdout.strip():
            return devices
        cur_name = ""
        cur_type = ""
        cur_heaps_gb = []
        in_heaps = False

        def flush_dev():
            if cur_name:
                low_n = cur_name.lower()
                is_sw = (
                    "PHYSICAL_DEVICE_TYPE_CPU" in cur_type
                    or "llvmpipe" in low_n
                    or "lavapipe" in low_n
                    or "swiftshader" in low_n
                )
                is_discrete = "PHYSICAL_DEVICE_TYPE_DISCRETE_GPU" in cur_type
                if not is_sw and is_discrete and cur_heaps_gb:
                    heap_gb = round(max(cur_heaps_gb), 2)
                    if "5700" in low_n or "navi10" in low_n:
                        if heap_gb > 16.0 or heap_gb < 1.0:
                            heap_gb = 8.0
                    elif "3060" in low_n and heap_gb > 16.0:
                        heap_gb = 8.0
                    if 1.0 <= heap_gb <= 128.0:
                        devices.append((cur_name, heap_gb))

        for line in r.stdout.splitlines():
            s = line.strip()
            if re.match(r"^GPU\d+:$", s):
                flush_dev()
                cur_name = ""
                cur_type = ""
                cur_heaps_gb = []
                in_heaps = False
                continue
            m_d = re.search(r"deviceName\s*=\s*(.+)", s)
            if m_d:
                cur_name = m_d.group(1).strip()
                continue
            m_t = re.search(r"deviceType\s*=\s*(.+)", s)
            if m_t:
                cur_type = m_t.group(1).strip()
                continue
            if "VkPhysicalDeviceMemoryProperties" in s or "memoryHeaps" in s:
                in_heaps = True
            elif in_heaps and (s.startswith("memoryTypes") or s.startswith("VkPhysicalDevice")):
                in_heaps = False

            if in_heaps:
                m_h = re.search(r"(?:heapSize|size)\s*=\s*(?:0x[0-9a-fA-F]+\s*)?\(([^)]+)\)|size\s*=\s*([0-9]+)", s)
                if m_h:
                    val_str = (m_h.group(1) or "").upper()
                    if val_str:
                        m_num = re.search(r"([0-9.]+)", val_str)
                        if m_num:
                            num_f = float(m_num.group(1))
                            if "GIB" in val_str or "GB" in val_str:
                                cur_heaps_gb.append(num_f)
                            elif "MIB" in val_str or "MB" in val_str:
                                cur_heaps_gb.append(num_f / 1024.0)
                    elif m_h.group(2):
                        cur_heaps_gb.append(float(m_h.group(2)) / (1024**3))
        flush_dev()
    except Exception:
        pass
    return devices

def _normalize_gpu_key(name):
    n = (name or "").lower()
    for token in ["(radv navi10)", "(radv", "nvidia geforce", "amd radeon", "radeon", "geforce", ")"]:
        n = n.replace(token, "")
    return re.sub(r"[^a-z0-9]+", " ", n).strip()

def collect_host_gpu_metrics():
    gpus = []
    sources_used = set()

    # 1. CUDA (somma di tutte le GPU NVIDIA via nvidia-smi)
    try:
        r_nv = subprocess.run(
            ["nvidia-smi", "--query-gpu=name,memory.total,memory.used,utilization.gpu", "--format=csv,noheader,nounits"],
            capture_output=True, text=True, timeout=2.5
        )
        if r_nv.returncode == 0 and r_nv.stdout.strip():
            for line in r_nv.stdout.strip().splitlines():
                parts = [p.strip() for p in line.split(",")]
                if len(parts) >= 3:
                    g_name = parts[0]
                    tot_mb = float(parts[1])
                    used_mb = float(parts[2])
                    busy_val = float(parts[3]) if len(parts) > 3 and parts[3].replace(".", "", 1).isdigit() else None
                    if tot_mb > 0:
                        gpus.append({
                            "name": g_name,
                            "backend": "cuda",
                            "total_gb": round(tot_mb / 1024.0, 2),
                            "used_gb": round(used_mb / 1024.0, 2),
                            "busy_percent": busy_val
                        })
                        sources_used.add("cuda")
    except Exception:
        pass

    # 2. Vulkan tramite vulkaninfo (somma schede Vulkan discrete distinte non già rilevate via CUDA)
    vk_list = _extract_vulkan_devices()
    if vk_list:
        vk_devs = {}
        for vk_name, vk_gb in vk_list:
            vk_devs[vk_name] = max(vk_devs.get(vk_name, 0.0), vk_gb)
        for vk_name, vk_gb in vk_devs.items():
            vk_key = _normalize_gpu_key(vk_name)
            already = any(
                _normalize_gpu_key(existing["name"]) == vk_key
                or (vk_key and vk_key in _normalize_gpu_key(existing["name"]))
                or (_normalize_gpu_key(existing["name"]) and _normalize_gpu_key(existing["name"]) in vk_key)
                for existing in gpus
            )
            if not already:
                gpus.append({
                    "name": vk_name,
                    "backend": "vulkan",
                    "total_gb": vk_gb,
                    "used_gb": 0.0,
                    "busy_percent": None
                })
                sources_used.add("vulkan")

    return gpus, sorted(sources_used)

def get_realtime_telemetry(cfg):
    u = cfg.get("unsloth", {})
    fallback_vram_max = float(cfg.get("gpu_vram_max_gb", 16) or 16)

    cpu_pct = get_cpu_usage_percent()
    ram_stats = get_system_ram_stats()
    rd_stats = get_ramdisk_stats(cfg)
    gpus, gpu_backends = collect_host_gpu_metrics()
    ep_vram = query_endpoint_vram(u)

    if gpus:
        vram_total_gb = round(sum(g["total_gb"] for g in gpus), 2)
        vram_used_gb = round(sum(g.get("used_gb", 0.0) for g in gpus), 2)
        vram_free_gb = round(max(0.0, vram_total_gb - vram_used_gb), 2)
        busy_list = [g["busy_percent"] for g in gpus if g.get("busy_percent") is not None]
        gpu_busy_pct = round(sum(busy_list) / len(busy_list), 1) if busy_list else None
        src_label = "+".join(gpu_backends) + (f" + {ep_vram['source']}" if ep_vram else "")
    elif ep_vram:
        vram_total_gb = ep_vram["max_gb"]
        vram_free_gb = ep_vram["free_gb"]
        vram_used_gb = round(max(0.0, vram_total_gb - vram_free_gb), 2) if vram_free_gb is not None else 0.0
        gpu_busy_pct = None
        src_label = ep_vram["source"]
    else:
        vram_total_gb = fallback_vram_max
        vram_used_gb = 0.0
        vram_free_gb = fallback_vram_max
        gpu_busy_pct = None
        src_label = "config"

    vram_info = {
        "max_gb": vram_total_gb,
        "used_gb": vram_used_gb,
        "free_gb": vram_free_gb,
        "busy_percent": gpu_busy_pct,
        "gpus": gpus,
        "source": src_label
    }

    return {
        "cpu_percent": cpu_pct,
        "ram": ram_stats,
        "ramdisk": rd_stats,
        "vram": vram_info
    }

def classify_model(name):
    n = name.lower()
    if any(k in n for k in ["embed", "bge-", "bge_", "nomic", "ocr", "audio", "whisper"]):
        return "embedding_triage"
    elif any(k in n for k in [
        "architect", "reason", "thinking", "qwq", "deepseek-r1", "r1-",
        "35b", "32b", "27b", "24b", "70b"
    ]):
        return "architect"
    elif any(k in n for k in [
        "coder", "code", "devstral", "mellum", "qwen", "gemma", "llama",
        "phi", "mistral", "image", "diffusion", "wan", "ti2v",
        "8b", "7b", "3b", "4b", "2b", "12b", "14b"
    ]):
        return "coding"
    else:
        return "embedding_triage"

def estimate_vram_gb(size_gb, name):
    n = name.lower()
    if "embed" in n or "bge" in n:
        return round(size_gb * 1.1, 2)
    return round(size_gb * 1.18 + 0.8, 2)

def discover_models(cfg):
    models = []
    seen = set()
    u = cfg.get("unsloth", {})
    endpoint = u.get("endpoint_url", "").rstrip("/")
    token = u.get("api_token", "")
    cache_dir = u.get("hf_cache_host_path", "")

    if endpoint:
        try:
            url = endpoint if endpoint.endswith("/models") else f"{endpoint}/models"
            req = urllib.request.Request(url)
            if token:
                req.add_header("Authorization", f"Bearer {token}")
            with urllib.request.urlopen(req, timeout=2.5) as resp:
                data = json.loads(resp.read().decode())
                for item in data.get("data", []):
                    mid = item.get("id", "")
                    if mid and mid not in seen:
                        seen.add(mid)
                        disk_path = ""
                        size_gb = 0.0
                        if cache_dir and os.path.exists(cache_dir):
                            clean = mid.replace("/", "--")
                            for d in os.listdir(cache_dir):
                                if clean.lower() in d.lower():
                                    disk_path = os.path.join(cache_dir, d)
                                    size_gb = get_dir_size_gb(disk_path)
                                    break
                        models.append({
                            "id": mid,
                            "source": "endpoint",
                            "disk_path": disk_path,
                            "size_gb": size_gb,
                            "vram_est_gb": estimate_vram_gb(size_gb, mid),
                            "category": classify_model(mid)
                        })
        except Exception:
            pass

    if cache_dir and os.path.exists(cache_dir):
        for entry in sorted(os.listdir(cache_dir)):
            if entry.startswith("models--"):
                full_path = os.path.join(cache_dir, entry)
                human_name = entry.replace("models--", "").replace("--", "/", 1)
                if human_name not in seen and not any(human_name in s for s in seen):
                    seen.add(human_name)
                    size_gb = get_dir_size_gb(full_path)
                    models.append({
                        "id": human_name,
                        "source": "hf_cache",
                        "disk_path": full_path,
                        "size_gb": size_gb,
                        "vram_est_gb": estimate_vram_gb(size_gb, human_name),
                        "category": classify_model(human_name)
                    })
    return models

def run_remote_cmd(u_cfg, cmd_list):
    mode = u_cfg.get("mode", "pct")
    if mode == "pct":
        ctid = str(u_cfg.get("ctid", "")).strip()
        return subprocess.run(["pct", "exec", ctid, "--"] + cmd_list, capture_output=True, text=True)
    else:
        host = u_cfg.get("ssh_host", "")
        port = str(u_cfg.get("ssh_port", 22))
        user = u_cfg.get("ssh_user", "root")
        pwd = u_cfg.get("ssh_password", "")
        ssh_base = ["ssh", "-o", "StrictHostKeyChecking=no", "-p", port, f"{user}@{host}"]
        if pwd and shutil.which("sshpass"):
            ssh_base = ["sshpass", "-p", pwd] + ssh_base
        return subprocess.run(ssh_base + [" ".join(cmd_list)], capture_output=True, text=True)

def pull_config_from_target(u_cfg, local_dest):
    mode = u_cfg.get("mode", "pct")
    remote_path = u_cfg.get("config_path_in_ct", "")
    if mode == "pct":
        ctid = str(u_cfg.get("ctid", "")).strip()
        res = subprocess.run(["pct", "pull", ctid, remote_path, local_dest], capture_output=True, text=True)
        return res.returncode == 0, res.stderr
    else:
        host = u_cfg.get("ssh_host", "")
        port = str(u_cfg.get("ssh_port", 22))
        user = u_cfg.get("ssh_user", "root")
        pwd = u_cfg.get("ssh_password", "")
        scp_base = ["scp", "-o", "StrictHostKeyChecking=no", "-P", port, f"{user}@{host}:{remote_path}", local_dest]
        if pwd and shutil.which("sshpass"):
            scp_base = ["sshpass", "-p", pwd] + scp_base
        res = subprocess.run(scp_base, capture_output=True, text=True)
        return res.returncode == 0, res.stderr

def push_config_to_target(u_cfg, local_src):
    mode = u_cfg.get("mode", "pct")
    remote_path = u_cfg.get("config_path_in_ct", "")
    if mode == "pct":
        ctid = str(u_cfg.get("ctid", "")).strip()
        res = subprocess.run(["pct", "push", ctid, local_src, remote_path], capture_output=True, text=True)
        return res.returncode == 0, res.stderr
    else:
        host = u_cfg.get("ssh_host", "")
        port = str(u_cfg.get("ssh_port", 22))
        user = u_cfg.get("ssh_user", "root")
        pwd = u_cfg.get("ssh_password", "")
        scp_base = ["scp", "-o", "StrictHostKeyChecking=no", "-P", port, local_src, f"{user}@{host}:{remote_path}"]
        if pwd and shutil.which("sshpass"):
            scp_base = ["sshpass", "-p", pwd] + scp_base
        res = subprocess.run(scp_base, capture_output=True, text=True)
        return res.returncode == 0, res.stderr

def clear_ramdisk_models():
    cfg = load_config()
    rd_dir = cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models")
    if not rd_dir or not os.path.exists(rd_dir):
        return True, f"Directory RAMDisk non presente: {rd_dir}"
    removed = 0
    for entry in os.listdir(rd_dir):
        target = os.path.join(rd_dir, entry)
        try:
            if os.path.islink(target) or os.path.isfile(target):
                os.unlink(target)
                removed += 1
            elif os.path.isdir(target):
                shutil.rmtree(target)
                removed += 1
        except Exception as e:
            return False, f"Errore rimozione {target}: {e}"
    return True, f"Rimossi {removed} elementi da {rd_dir}."

def apply_ramdisk_start(selected_models):
    cfg = load_config()
    u = cfg["unsloth"]
    rd_dir = cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models")
    os.makedirs(rd_dir, exist_ok=True)
    logs = []

    for m in selected_models:
        src = m.get("disk_path", "")
        if src and os.path.exists(src):
            folder_name = os.path.basename(src)
            dst = os.path.join(rd_dir, folder_name)
            if not os.path.exists(dst):
                shutil.copytree(src, dst, symlinks=False)
                logs.append(f"Copiato {m['id']} in {dst}")
            else:
                logs.append(f"Già presente in RAMDisk: {m['id']}")
        else:
            logs.append(f"ATTENZIONE: path disco non trovato per {m['id']}, salto copia file.")

    tmp_current = os.path.join(BACKUP_DIR, "current_fetched.conf")
    ok, err = pull_config_from_target(u, tmp_current)
    if not ok:
        return False, f"Impossibile leggere config Unsloth ({u.get('config_path_in_ct')}): {err}\n" + "\n".join(logs)

    if not os.path.exists(ORIG_FILE):
        shutil.copy2(tmp_current, ORIG_FILE)
        logs.append("Creato snapshot originale immutabile (unsloth_config.orig).")

    ts = datetime.now().strftime("%Y%m%d_%H%M%S")
    bkp_file = os.path.join(BACKUP_DIR, f"unsloth_config_{ts}.bak")
    shutil.copy2(tmp_current, bkp_file)
    all_bkps = sorted(glob.glob(os.path.join(BACKUP_DIR, "unsloth_config_*.bak")))
    while len(all_bkps) > 10:
        oldest = all_bkps.pop(0)
        os.remove(oldest)
    logs.append(f"Backup creato: {os.path.basename(bkp_file)} (totale salvati: {len(all_bkps)}/10)")

    with open(tmp_current, "r", encoding="utf-8", errors="ignore") as f:
        content = f.read()

    old_base = os.path.dirname(u.get("hf_cache_host_path", "").rstrip("/"))
    updated_content = content
    for possible_old in ["/opt/unsloth_data/huggingface/hub", "/opt/unsloth_data/models", old_base]:
        if possible_old and possible_old in updated_content:
            updated_content = updated_content.replace(possible_old, rd_dir)

    if updated_content == content:
        if u.get("config_path_in_ct", "").endswith(".json"):
            try:
                jdata = json.loads(content)
                jdata["model_path"] = rd_dir
                jdata["hf_hub_cache"] = rd_dir
                updated_content = json.dumps(jdata, indent=2)
            except Exception:
                pass
        else:
            updated_content += f"\n# Injected by Proxmox RAMDisk Orchestrator\nHF_HUB_CACHE={rd_dir}\n"

    tmp_modified = os.path.join(BACKUP_DIR, "modified_to_push.conf")
    with open(tmp_modified, "w", encoding="utf-8") as f:
        f.write(updated_content)

    ok_push, err_push = push_config_to_target(u, tmp_modified)
    if not ok_push:
        return False, f"Errore invio configurazione modificata: {err_push}"
    logs.append(f"Configurazione aggiornata inviata a {u.get('config_path_in_ct')}")

    svc = u.get("service_name", "").strip()
    if svc:
        res_rst = run_remote_cmd(u, ["systemctl", "restart", svc])
        if res_rst.returncode == 0:
            logs.append(f"Servizio '{svc}' riavviato con successo.")
        else:
            logs.append(f"Avviso riavvio '{svc}': {res_rst.stderr.strip()}")

    return True, "\n".join(logs)

HTML_PAGE = r"""<!DOCTYPE html>
<html lang="it">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>Proxmox RAMDisk & Unsloth Orchestrator</title>
<link rel="icon" type="image/x-icon" href="/favicon.ico">
<link rel="icon" type="image/svg+xml" href="/assets/home-logo.svg">
<style>
  :root { --bg:#0f172a; --card:#1e293b; --border:#334155; --text:#f8fafc; --muted:#94a3b8; --accent:#3b82f6; --green:#10b981; --warn:#f59e0b; --red:#ef4444; --brand:#60a5fa; }
  body { font-family: system-ui, -apple-system, sans-serif; background: var(--bg); color: var(--text); margin: 0; padding: 20px; }
  .container { max-width: 1200px; margin: 0 auto; }
  header { display: flex; justify-content: space-between; align-items: center; border-bottom: 1px solid var(--border); padding-bottom: 15px; margin-bottom: 20px; gap: 12px; flex-wrap: wrap; }
  .brand-title { display: flex; align-items: center; gap: 12px; }
  .brand-logo { width: 38px; height: 38px; color: var(--brand); flex-shrink: 0; display: flex; align-items: center; justify-content: center; }
  .brand-logo svg { width: 100%; height: 100%; display: block; }
  h1 { font-size: 1.35rem; margin: 0; }
  .tabs button { background: var(--card); color: var(--text); border: 1px solid var(--border); padding: 8px 16px; border-radius: 6px; cursor: pointer; margin-left: 8px; }
  .tabs button.active { background: var(--accent); border-color: var(--accent); font-weight: 600; }
  .grid-3 { display: grid; grid-template-columns: repeat(auto-fit, minmax(340px, 1fr)); gap: 16px; }
  .card { background: var(--card); border: 1px solid var(--border); border-radius: 10px; padding: 16px; }
  .card h2 { font-size: 1.05rem; margin-top: 0; color: #93c5fd; border-bottom: 1px solid var(--border); padding-bottom: 8px; }
  .model-item { display: flex; justify-content: space-between; align-items: center; padding: 8px 0; border-bottom: 1px solid #283548; font-size: 0.9rem; }
  .model-item:last-child { border-bottom: none; }
  .badge { font-size: 0.75rem; padding: 2px 6px; border-radius: 4px; background: #334155; color: #cbd5e1; white-space: nowrap; }
  .meters { display: grid; grid-template-columns: repeat(auto-fit, minmax(260px, 1fr)); gap: 16px; margin-bottom: 20px; }
  .bar-bg { background: #0f172a; height: 14px; border-radius: 7px; overflow: hidden; margin-top: 8px; border: 1px solid var(--border); }
  .bar-fill { height: 100%; background: var(--green); transition: width 0.3s, background 0.3s; width: 0%; }
  .btn-start { background: var(--green); color: #052e16; font-weight: 700; border: none; padding: 12px 24px; font-size: 1rem; border-radius: 8px; cursor: pointer; width: 100%; }
  .btn-start:hover { filter: brightness(1.1); }
  .btn-clear { background: var(--red); color: white; font-weight: 700; border: none; padding: 12px 18px; font-size: 0.95rem; border-radius: 8px; cursor: pointer; }
  .btn-clear:hover { filter: brightness(1.1); }
  .btn-save { background: var(--accent); color: white; border: none; padding: 10px 20px; border-radius: 6px; cursor: pointer; font-weight: 600; }
  .form-grid { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }
  label { display: block; font-size: 0.82rem; color: var(--muted); margin-bottom: 4px; }
  input, select { width: 100%; box-sizing: border-box; background: #0f172a; border: 1px solid var(--border); color: var(--text); padding: 8px; border-radius: 6px; }
  pre { background: #020617; border: 1px solid var(--border); padding: 12px; border-radius: 8px; font-size: 0.85rem; overflow-x: auto; color: #a7f3d0; }
  #loginOverlay { position: fixed; inset: 0; background: rgba(2,6,23,0.96); display: flex; align-items: center; justify-content: center; z-index: 999; }
  .login-box { background: var(--card); padding: 28px; border-radius: 12px; border: 1px solid var(--border); width: 390px; text-align: center; }
  .login-logo { width: 280px; max-width: 100%; height: auto; margin: 0 auto 12px auto; display: flex; align-items: center; justify-content: center; }
  .login-logo svg { width: 100%; height: auto; display: block; }
  .hidden { display: none !important; }
</style>
</head>
<body>
<div id="loginOverlay">
  <div class="login-box">
    <div class="login-logo">__LOGIN_SVG__</div>
    <h2 style="margin-top:0">Autenticazione Richiesta</h2>
    <p style="font-size:0.85rem; color:var(--muted)">Inserisci il Web Token di accesso all'orchestratore Proxmox.</p>
    <input type="password" id="tokenInput" placeholder="Web Token..." style="margin-bottom:12px" onkeydown="if(event.key==='Enter') doLogin()">
    <button class="btn-save" style="width:100%" onclick="doLogin()">Accedi</button>
    <p id="loginErr" style="color:var(--red); font-size:0.82rem; margin-top:8px"></p>
  </div>
</div>

<div class="container">
  <header>
    <div class="brand-title">
      <div class="brand-logo">__HOME_SVG__</div>
      <h1>Proxmox RAMDisk & Unsloth Orchestrator</h1>
    </div>
    <div class="tabs">
      <button id="tabDashBtn" class="active" onclick="showTab('dash')">Modelli & RAMDisk</button>
      <button id="tabCfgBtn" onclick="showTab('cfg')">Autenticazione & Connessioni</button>
    </div>
  </header>

  <div id="dashView">
    <div class="meters">
      <div class="card">
        <div style="display:flex; justify-content:space-between">
          <strong>Impatto RAMDisk (/mnt/ramdisk)</strong>
          <span id="rdText">0.00 / 40.00 GB</span>
        </div>
        <div class="bar-bg"><div id="rdBar" class="bar-fill"></div></div>
        <small id="rdSource" style="color:var(--muted)">Occupato su RAMDisk: 0 GB</small>
      </div>
      <div class="card">
        <div style="display:flex; justify-content:space-between">
          <strong>Stima Occupazione GPU (VRAM)</strong>
          <span id="vramText">0.00 / 16.00 GB</span>
        </div>
        <div class="bar-bg"><div id="vramBar" class="bar-fill"></div></div>
        <small id="vramNote" style="color:var(--muted)">Caricamento a turno: valuta il modello più pesante selezionato.</small>
      </div>
      <div class="card">
        <div style="display:flex; justify-content:space-between">
          <strong>CPU & RAM Sistema (Host)</strong>
          <span id="sysText">CPU 0.0% | RAM 0.0 / 0.0 GB</span>
        </div>
        <div class="bar-bg"><div id="sysBar" class="bar-fill"></div></div>
        <small id="sysNote" style="color:var(--muted)">Telemetria host in tempo reale</small>
      </div>
    </div>

    <div class="grid-3">
      <div class="card">
        <h2>1. Coding & Esecuzione Primaria</h2>
        <div id="cat_coding">Caricamento...</div>
      </div>
      <div class="card">
        <h2>2. System Architect & Ragionamento</h2>
        <div id="cat_architect">Caricamento...</div>
      </div>
      <div class="card">
        <h2>3. Embedding & Fast Triage</h2>
        <div id="cat_embedding_triage">Caricamento...</div>
      </div>
    </div>

    <div class="card" style="margin-top:16px">
      <div style="display:flex; gap:12px; flex-wrap:wrap">
        <button class="btn-start" style="flex:1; min-width:260px" onclick="startOrchestration()">▶ START: Copia su RAMDisk, Backup Config (Max 10) e Riavvia Unsloth</button>
        <button type="button" class="btn-clear" onclick="clearRamdisk()">🗑️ Svuota RAMDisk</button>
      </div>
      <pre id="actionLog" style="margin-top:12px">Pronto. Seleziona i modelli desiderati e premi Start.</pre>
    </div>
  </div>

  <div id="cfgView" class="hidden">
    <div class="grid-3" style="grid-template-columns: 1fr 1fr;">
      <div class="card">
        <h2>Provider LLM (Unsloth Studio)</h2>
        <div class="form-grid">
          <div>
            <label>Modalità Controllo</label>
            <select id="u_mode">
              <option value="pct">LXC Locale (pct exec/push)</option>
              <option value="ssh">Remoto / Container via SSH</option>
            </select>
          </div>
          <div><label>CTID Container LXC</label><input id="u_ctid" placeholder="107"></div>
          <div><label>Endpoint API URL (IP:Porta)</label><input id="u_endpoint" placeholder="http://192.168.1.217:8888/v1"></div>
          <div><label>Endpoint VRAM / Telemetria (opz.)</label><input id="u_vram_endpoint" placeholder="auto"></div>
          <div><label>API Token Unsloth</label><input type="password" id="u_token"></div>
          <div><label>Path Cache HF su Host</label><input id="u_cache"></div>
          <div><label>Path File Config nel Container</label><input id="u_cfgpath"></div>
          <div><label>Nome Servizio Systemd</label><input id="u_svc" placeholder="unsloth-studio"></div>
          <div><label>SSH Host / IP (se SSH)</label><input id="u_ssh_host" placeholder="192.168.1.217"></div>
          <div><label>SSH Porta</label><input id="u_ssh_port" type="number" value="22"></div>
          <div><label>SSH Utente</label><input id="u_ssh_user" value="root"></div>
          <div style="grid-column: span 2"><label>SSH Password (opzionale)</label><input type="password" id="u_ssh_pwd"></div>
        </div>
      </div>

      <div class="card">
        <h2>Agente (Hermes / OpenClaw) & Limiti Hardware</h2>
        <div class="form-grid">
          <div><label>Nome Agente</label><input id="a_name"></div>
          <div><label>CTID Agente (opzionale)</label><input id="a_ctid"></div>
          <div><label>Endpoint URL Agente (IP:Porta)</label><input id="a_endpoint" placeholder="http://127.0.0.1:8080"></div>
          <div><label>Gateway / API Token Agente</label><input type="password" id="a_token"></div>
          <div><label>SSH Host Agente</label><input id="a_ssh_host"></div>
          <div><label>SSH Porta Agente</label><input id="a_ssh_port" type="number" value="22"></div>
          <div><label>SSH Utente Agente</label><input id="a_ssh_user" value="root"></div>
          <div><label>SSH Password Agente</label><input type="password" id="a_ssh_pwd"></div>
          <div><label>Fallback Max RAMDisk (GB)</label><input id="rd_max" type="number" value="40"></div>
          <div><label>Fallback VRAM Scheda Video (GB)</label><input id="vram_max" type="number" value="16"></div>
        </div>
        <button class="btn-save" style="margin-top:16px; width:100%" onclick="saveSettings()">💾 Salva Configurazione</button>
      </div>
    </div>
  </div>
</div>

<script>
let TOKEN = localStorage.getItem("rd_orch_token") || "";
let MODELS = [];
let CFG = {};
let LIVE_RD = { max_gb: 40, used_gb: 0, free_gb: 40, source: "config" };
let LIVE_VRAM = { max_gb: 16, used_gb: 0, free_gb: null, busy_percent: null, gpus: [], source: "config" };
let LIVE_SYS = { cpu_percent: 0, ram: { total_gb: 0, used_gb: 0, available_gb: 0, used_percent: 0 } };

function showTab(t) {
  document.getElementById("dashView").classList.toggle("hidden", t !== "dash");
  document.getElementById("cfgView").classList.toggle("hidden", t !== "cfg");
  document.getElementById("tabDashBtn").classList.toggle("active", t === "dash");
  document.getElementById("tabCfgBtn").classList.toggle("active", t === "cfg");
}

async function api(path, method="GET", body=null) {
  const opts = { method, headers: { "X-Auth-Token": TOKEN, "Content-Type": "application/json" } };
  if (body) opts.body = JSON.stringify(body);
  const r = await fetch(path, opts);
  if (r.status === 401) {
    document.getElementById("loginOverlay").classList.remove("hidden");
    throw new Error("Non autorizzato");
  }
  return r.json();
}

async function doLogin() {
  TOKEN = document.getElementById("tokenInput").value.trim();
  try {
    await initApp();
    localStorage.setItem("rd_orch_token", TOKEN);
    document.getElementById("loginOverlay").classList.add("hidden");
  } catch(e) {
    document.getElementById("loginErr").innerText = "Token non valido.";
  }
}

async function refreshTelemetryOnly() {
  if (!TOKEN) return;
  try {
    const data = await api("/api/state");
    LIVE_RD = data.ramdisk || LIVE_RD;
    LIVE_VRAM = data.vram || LIVE_VRAM;
    LIVE_SYS = data.telemetry || LIVE_SYS;
    recalcMeters();
  } catch (e) {}
}

async function initApp() {
  const data = await api("/api/state");
  CFG = data.config;
  MODELS = data.models;
  LIVE_RD = data.ramdisk || { max_gb: CFG.ramdisk_max_gb || 40, used_gb: data.ramdisk_used_gb || 0, source: "config" };
  LIVE_VRAM = data.vram || { max_gb: CFG.gpu_vram_max_gb || 16, used_gb: 0, free_gb: null, busy_percent: null, gpus: [], source: "config" };
  LIVE_SYS = data.telemetry || LIVE_SYS;
  fillSettingsForm();
  renderModels();
  recalcMeters();
}

function renderModels() {
  const cats = { coding: "", architect: "", embedding_triage: "" };
  MODELS.forEach((m, idx) => {
    const html = `<div class="model-item">
      <label style="color:var(--text); display:flex; align-items:center; gap:8px; cursor:pointer; margin:0">
        <input type="checkbox" style="width:auto" data-idx="${idx}" onchange="recalcMeters()">
        <span>${m.id}</span>
      </label>
      <span class="badge">${m.size_gb} GB | VRAM ~${m.vram_est_gb} GB</span>
    </div>`;
    cats[m.category] += html;
  });
  for (const k in cats) {
    document.getElementById("cat_" + k).innerHTML = cats[k] || "<small style='color:var(--muted)'>Nessun modello rilevato</small>";
  }
}

function recalcMeters() {
  let selRd = 0, selVram = 0, peakVram = 0;
  document.querySelectorAll("input[type=checkbox][data-idx]:checked").forEach(cb => {
    const m = MODELS[cb.dataset.idx];
    selRd += m.size_gb;
    selVram += m.vram_est_gb;
    if (m.vram_est_gb > peakVram) peakVram = m.vram_est_gb;
  });
  const maxRd = LIVE_RD.max_gb || CFG.ramdisk_max_gb || 40;
  const usedRd = LIVE_RD.used_gb || 0;
  const maxVram = LIVE_VRAM.max_gb || CFG.gpu_vram_max_gb || 16;
  const usedVram = LIVE_VRAM.used_gb || 0;

  document.getElementById("rdText").innerText = `${selRd.toFixed(2)} / ${maxRd.toFixed(2)} GB`;
  const rdPct = Math.min(100, ((usedRd + selRd) / maxRd) * 100);
  const rdBar = document.getElementById("rdBar");
  rdBar.style.width = rdPct + "%";
  rdBar.style.background = rdPct > 90 ? "var(--red)" : (rdPct > 75 ? "var(--warn)" : "var(--green)");
  document.getElementById("rdSource").innerText = `Occupato: ${usedRd.toFixed(2)} GB • Fonte: ${LIVE_RD.source}`;

  const effVram = peakVram > 0 ? peakVram : 0;
  document.getElementById("vramText").innerText = `${effVram.toFixed(2)} GB picco (tot ${selVram.toFixed(2)}) / ${maxVram.toFixed(2)} GB`;
  const vPct = Math.min(100, (effVram / maxVram) * 100);
  const vBar = document.getElementById("vramBar");
  vBar.style.width = vPct + "%";
  vBar.style.background = effVram > maxVram ? "var(--red)" : (vPct > 85 ? "var(--warn)" : "var(--green)");
  const busyTxt = (LIVE_VRAM.busy_percent !== null && LIVE_VRAM.busy_percent !== undefined)
    ? ` • Impegno GPU: ${Number(LIVE_VRAM.busy_percent).toFixed(0)}%`
    : "";
  const usedVramTxt = ` • Usata: ${usedVram.toFixed(2)} GB`;
  const offloadTxt = effVram > maxVram
    ? "⚠️ Modello singolo superiore alla VRAM totale: verrà usato offload."
    : "Caricamento a turno: il modello più pesante entra nella VRAM rilevata.";
  document.getElementById("vramNote").innerText = `${offloadTxt} (${LIVE_VRAM.source}${usedVramTxt}${busyTxt})`;

  const cpuP = Number(LIVE_SYS.cpu_percent || 0);
  const ramObj = LIVE_SYS.ram || { total_gb: 0, used_gb: 0, available_gb: 0, used_percent: 0 };
  document.getElementById("sysText").innerText = `CPU ${cpuP.toFixed(1)}% | RAM ${Number(ramObj.used_gb || 0).toFixed(1)}/${Number(ramObj.total_gb || 0).toFixed(1)} GB`;
  const sysBar = document.getElementById("sysBar");
  const maxLoadPct = Math.min(100, Math.max(cpuP, Number(ramObj.used_percent || 0)));
  sysBar.style.width = maxLoadPct + "%";
  sysBar.style.background = maxLoadPct > 90 ? "var(--red)" : (maxLoadPct > 75 ? "var(--warn)" : "var(--green)");
  document.getElementById("sysNote").innerText = `RAM libera: ${Number(ramObj.available_gb || 0).toFixed(1)} GB (${Number(ramObj.used_percent || 0).toFixed(1)}% usata)`;
}

function fillSettingsForm() {
  const u = CFG.unsloth || {}, a = CFG.agent || {};
  document.getElementById("u_mode").value = u.mode || "pct";
  document.getElementById("u_ctid").value = u.ctid || "";
  document.getElementById("u_endpoint").value = u.endpoint_url || "";
  document.getElementById("u_vram_endpoint").value = u.vram_endpoint_url || "";
  document.getElementById("u_token").value = u.api_token || "";
  document.getElementById("u_cache").value = u.hf_cache_host_path || "";
  document.getElementById("u_cfgpath").value = u.config_path_in_ct || "";
  document.getElementById("u_svc").value = u.service_name || "";
  document.getElementById("u_ssh_host").value = u.ssh_host || "";
  document.getElementById("u_ssh_port").value = u.ssh_port || 22;
  document.getElementById("u_ssh_user").value = u.ssh_user || "root";
  document.getElementById("u_ssh_pwd").value = u.ssh_password || "";

  document.getElementById("a_name").value = a.name || "";
  document.getElementById("a_ctid").value = a.ctid || "";
  document.getElementById("a_endpoint").value = a.endpoint_url || "";
  document.getElementById("a_token").value = a.api_token || "";
  document.getElementById("a_ssh_host").value = a.ssh_host || "";
  document.getElementById("a_ssh_port").value = a.ssh_port || 22;
  document.getElementById("a_ssh_user").value = a.ssh_user || "root";
  document.getElementById("a_ssh_pwd").value = a.ssh_password || "";

  document.getElementById("rd_max").value = CFG.ramdisk_max_gb || 40;
  document.getElementById("vram_max").value = CFG.gpu_vram_max_gb || 16;
}

async function saveSettings() {
  CFG.ramdisk_max_gb = parseFloat(document.getElementById("rd_max").value);
  CFG.gpu_vram_max_gb = parseFloat(document.getElementById("vram_max").value);
  CFG.unsloth = {
    mode: document.getElementById("u_mode").value,
    ctid: document.getElementById("u_ctid").value,
    endpoint_url: document.getElementById("u_endpoint").value,
    vram_endpoint_url: document.getElementById("u_vram_endpoint").value,
    api_token: document.getElementById("u_token").value,
    hf_cache_host_path: document.getElementById("u_cache").value,
    config_path_in_ct: document.getElementById("u_cfgpath").value,
    service_name: document.getElementById("u_svc").value,
    ssh_host: document.getElementById("u_ssh_host").value,
    ssh_port: parseInt(document.getElementById("u_ssh_port").value),
    ssh_user: document.getElementById("u_ssh_user").value,
    ssh_password: document.getElementById("u_ssh_pwd").value
  };
  CFG.agent = {
    name: document.getElementById("a_name").value,
    ctid: document.getElementById("a_ctid").value,
    endpoint_url: document.getElementById("a_endpoint").value,
    api_token: document.getElementById("a_token").value,
    ssh_host: document.getElementById("a_ssh_host").value,
    ssh_port: parseInt(document.getElementById("a_ssh_port").value),
    ssh_user: document.getElementById("a_ssh_user").value,
    ssh_password: document.getElementById("a_ssh_pwd").value
  };
  await api("/api/config", "POST", CFG);
  alert("Configurazione salvata!");
  await initApp();
  showTab("dash");
}

async function clearRamdisk() {
  if (!confirm("Vuoi davvero eliminare tutti i modelli attualmente presenti nel RAMDisk?")) return;
  const logBox = document.getElementById("actionLog");
  logBox.innerText = "Pulizia RAMDisk in corso...";
  const res = await api("/api/clear-ramdisk", "POST", {});
  logBox.innerText = (res.ok ? "🗑️ " : "❌ ") + res.log;
  await initApp();
}

async function startOrchestration() {
  const selected = [];
  document.querySelectorAll("input[type=checkbox][data-idx]:checked").forEach(cb => {
    selected.push(MODELS[cb.dataset.idx]);
  });
  if (selected.length === 0) {
    alert("Seleziona almeno un modello prima di premere Start.");
    return;
  }
  const logBox = document.getElementById("actionLog");
  logBox.innerText = "Esecuzione in corso: copia modelli in RAMDisk, backup configurazione e riavvio Unsloth...";
  const res = await api("/api/start", "POST", { models: selected });
  logBox.innerText = (res.ok ? "✅ COMPLETATO:\n" : "❌ ERRORE:\n") + res.log;
  await initApp();
}

if (TOKEN) {
  initApp().then(() => document.getElementById("loginOverlay").classList.add("hidden")).catch(() => {});
}
setInterval(refreshTelemetryOnly, 3000);
</script>
</body>
</html>
"""

def render_html_page():
    home_svg = _read_asset_svg("home-logo.svg", ICON_ONLY_SVG)
    login_svg = _read_asset_svg("login-logo.svg", LOGIN_WITH_TEXT_SVG)
    return HTML_PAGE.replace("__HOME_SVG__", home_svg).replace("__LOGIN_SVG__", login_svg)

class OrchestratorHandler(http.server.BaseHTTPRequestHandler):
    def _check_auth(self):
        cfg = load_config()
        token = self.headers.get("X-Auth-Token", "")
        if not token:
            qs = parse_qs(urlparse(self.path).query)
            token = qs.get("token", [""])[0]
        return token == cfg.get("web_token")

    def _send_json(self, code, payload):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        parsed = urlparse(self.path)
        if parsed.path == "/favicon.ico":
            icon_svg = _read_asset_svg("home-logo.svg", ICON_ONLY_SVG)
            body = _build_ico_bytes(icon_svg)
            self.send_response(200)
            self.send_header("Content-Type", "image/x-icon")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if parsed.path in ("/assets/home-logo.svg", "/logo.svg"):
            body = _read_asset_svg("home-logo.svg", ICON_ONLY_SVG).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "image/svg+xml; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if parsed.path == "/assets/login-logo.svg":
            body = _read_asset_svg("login-logo.svg", LOGIN_WITH_TEXT_SVG).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "image/svg+xml; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if parsed.path == "/":
            body = render_html_page().encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if not self._check_auth():
            self._send_json(401, {"error": "Unauthorized"})
            return

        if parsed.path == "/api/state":
            cfg = load_config()
            models = discover_models(cfg)
            telemetry = get_realtime_telemetry(cfg)
            self._send_json(200, {
                "config": cfg,
                "models": models,
                "ramdisk_used_gb": telemetry["ramdisk"]["used_gb"],
                "ramdisk": telemetry["ramdisk"],
                "vram": telemetry["vram"],
                "telemetry": telemetry
            })
        else:
            self._send_json(404, {"error": "Not found"})

    def do_POST(self):
        if not self._check_auth():
            self._send_json(401, {"error": "Unauthorized"})
            return

        length = int(self.headers.get("Content-Length", 0))
        raw = self.rfile.read(length).decode("utf-8") if length else "{}"
        data = json.loads(raw)

        if self.path == "/api/config":
            save_config(data)
            self._send_json(200, {"ok": True})
        elif self.path == "/api/clear-ramdisk":
            ok, log = clear_ramdisk_models()
            self._send_json(200, {"ok": ok, "log": log})
        elif self.path == "/api/start":
            ok, log = apply_ramdisk_start(data.get("models", []))
            self._send_json(200, {"ok": ok, "log": log})
        else:
            self._send_json(404, {"error": "Not found"})

if __name__ == "__main__":
    cfg = load_config()
    port = int(cfg.get("web_port", 8192))
    socketserver.TCPServer.allow_reuse_address = True
    with socketserver.TCPServer(("0.0.0.0", port), OrchestratorHandler) as httpd:
        print(f"RAMDisk Orchestrator in ascolto su porta {port}")
        httpd.serve_forever()
EOF
chmod +x "${APP_DIR}/app.py"

# 5. Gestione unità systemd: aggiorna e ricarica daemon solo se nuove o modificate
UNIT_CHANGED=false

TMP_ORCH_UNIT=$(mktemp)
cat <<EOF > "$TMP_ORCH_UNIT"
[Unit]
Description=Proxmox RAMDisk & Unsloth Web Orchestrator
After=network.target mnt-ramdisk.mount ramdisk-init.service

[Service]
Type=simple
ExecStart=/usr/bin/python3 ${APP_DIR}/app.py
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

ORCH_UNIT_PATH="/etc/systemd/system/ramdisk-orchestrator.service"
if [ ! -f "$ORCH_UNIT_PATH" ] || ! cmp -s "$TMP_ORCH_UNIT" "$ORCH_UNIT_PATH"; then
    mv "$TMP_ORCH_UNIT" "$ORCH_UNIT_PATH"
    chmod 644 "$ORCH_UNIT_PATH"
    UNIT_CHANGED=true
    echo "[OK] Unità systemd ramdisk-orchestrator.service creata/aggiornata."
else
    rm -f "$TMP_ORCH_UNIT"
    echo "[OK] Unità systemd ramdisk-orchestrator.service invariata."
fi

TMP_RESTORE_UNIT=$(mktemp)
cat <<EOF > "$TMP_RESTORE_UNIT"
[Unit]
Description=Ripristina configurazione originale Unsloth al riavvio
Before=pve-guests.service
After=local-fs.target

[Service]
Type=oneshot
ExecStart=/usr/bin/python3 ${APP_DIR}/restore_orig.py

[Install]
WantedBy=multi-user.target
EOF

RESTORE_UNIT_PATH="/etc/systemd/system/unsloth-config-restore.service"
if [ ! -f "$RESTORE_UNIT_PATH" ] || ! cmp -s "$TMP_RESTORE_UNIT" "$RESTORE_UNIT_PATH"; then
    mv "$TMP_RESTORE_UNIT" "$RESTORE_UNIT_PATH"
    chmod 644 "$RESTORE_UNIT_PATH"
    UNIT_CHANGED=true
    echo "[OK] Unità systemd unsloth-config-restore.service creata/aggiornata."
else
    rm -f "$TMP_RESTORE_UNIT"
    echo "[OK] Unità systemd unsloth-config-restore.service invariata."
fi

# 6. Applica modifiche systemd e riavvia l'applicativo
if [ "$UNIT_CHANGED" = true ]; then
    systemctl daemon-reload
    systemctl enable ramdisk-orchestrator.service
    systemctl enable unsloth-config-restore.service
fi

if systemctl is-active --quiet ramdisk-orchestrator.service; then
    systemctl restart ramdisk-orchestrator.service
    echo "[OK] Servizio ramdisk-orchestrator.service riavviato con il nuovo codice."
else
    systemctl start ramdisk-orchestrator.service
    echo "[OK] Servizio ramdisk-orchestrator.service avviato."
fi

HOST_IP=$(hostname -I | awk '{print $1}')
echo ""
echo "=================================================================="
if [ "$IS_NEW_INSTALL" = true ]; then
    echo " INSTALLAZIONE COMPLETATA CON SUCCESSO"
else
    echo " AGGIORNAMENTO APPLICATIVO COMPLETATO (CONFIG PRESERVATA)"
fi
echo "=================================================================="
echo " URL Web UI : http://${HOST_IP}:${PORT}"
echo " Web Token  : ${WEB_TOKEN}"
echo " Config file: ${CONFIG_FILE}"
echo " Backup dir : ${BACKUP_DIR}"
echo " Assets dir : ${ASSETS_DIR}"
echo "=================================================================="
