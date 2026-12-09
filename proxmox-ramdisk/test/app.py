#!/usr/bin/env python3
import http.server
import json
import os
import re
import shlex
import shutil
import socketserver
import subprocess
import tempfile
import urllib.error
import urllib.request
from pathlib import Path
from urllib.parse import urlparse

CONFIG_PATH = Path("/opt/ramdisk-orchestrator/config.json")
ORIG_BACKUP_PATH = Path("/var/backups/unsloth-configs/unsloth.env.orig")

ROLE_META = {
    "Coding": {
        "title": "1. Coding",
        "description": "Generazione codice, patch, test e debug sui progetti del CT 106 (Projects).",
        "folder": "/mnt/ramdisk/models",
    },
    "System Architect & Ragionamento": {
        "title": "2. System Architect & Ragionamento",
        "description": "Pianificazione architetturale, analisi multi-step e coordinamento flussi/agenti.",
        "folder": "/mnt/ramdisk/models",
    },
    "Embedding & Fast Triage": {
        "title": "3. Embedding & Fast Triage",
        "description": "Embedding vettoriali (RAG/Qdrant/SurrealDB), classificazione e routing veloce.",
        "folder": "/mnt/ramdisk/models",
    },
}


def load_config():
    cfg = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
    cfg.pop("hermes", None)
    cfg.setdefault("listen_host", "0.0.0.0")
    cfg.setdefault("listen_port", 8192)
    cfg.setdefault("web_token", "")
    cfg.setdefault("ramdisk_models_dir", "/mnt/ramdisk/models")
    cfg.setdefault("ramdisk_workspace_dir", "/mnt/ramdisk/workspace")
    cfg.setdefault("ramdisk_config_dir", "/mnt/ramdisk/config")
    cfg.setdefault("projects_ctid", "106")
    cfg.setdefault("backup_dir", "/var/backups/unsloth-configs")
    cfg.setdefault("max_backups", 10)
    cfg.setdefault("ramdisk_max_gb", 40)
    cfg.setdefault("gpu_vram_max_gb", 16)

    u = cfg.setdefault("unsloth", {})
    u.setdefault("transport", "pct")
    u.setdefault("ctid", "107")
    u.setdefault("endpoint_url", "http://192.168.1.217:8888/v1")
    u.setdefault("api_token", "")
    u.setdefault("config_path_in_ct", "/opt/unsloth.env")
    u.setdefault("service_name", "unsloth")
    u.setdefault(
        "hf_cache_host_path",
        f"/rpool/data/subvol-{u.get('ctid', '107')}-disk-0/opt/unsloth_data/huggingface/hub",
    )
    u.setdefault("ssh_user", "root")
    u.setdefault("ssh_host", "")
    u.setdefault("ssh_port", 22)
    u.setdefault("ssh_password", "")

    return cfg


def save_config(cfg):
    cfg.pop("hermes", None)
    CONFIG_PATH.write_text(json.dumps(cfg, indent=2), encoding="utf-8")
    os.chmod(CONFIG_PATH, 0o600)
    sync_ramdisk_config_files(cfg)


def sync_ramdisk_config_files(cfg):
    cfg_dir = Path(cfg.get("ramdisk_config_dir", "/mnt/ramdisk/config"))
    cfg_dir.mkdir(parents=True, exist_ok=True)
    for stale in ("hermes.json",):
        stale_fp = cfg_dir / stale
        if stale_fp.exists():
            stale_fp.unlink()
    unsloth_export = {
        "transport": cfg["unsloth"].get("transport", "pct"),
        "ctid": cfg["unsloth"].get("ctid", "107"),
        "endpoint_url": cfg["unsloth"].get("endpoint_url", ""),
        "config_path_in_ct": cfg["unsloth"].get("config_path_in_ct", "/opt/unsloth.env"),
        "service_name": cfg["unsloth"].get("service_name", "unsloth"),
        "hf_cache_host_path": cfg["unsloth"].get("hf_cache_host_path", ""),
        "ssh_user": cfg["unsloth"].get("ssh_user", "root"),
        "ssh_host": cfg["unsloth"].get("ssh_host", ""),
        "ssh_port": cfg["unsloth"].get("ssh_port", 22),
    }
    (cfg_dir / "unsloth.json").write_text(json.dumps(unsloth_export, indent=2), encoding="utf-8")


def run_cmd(cmd):
    return subprocess.run(cmd, text=True, capture_output=True)


def _detect_ct_rootfs(path_obj: Path):
    parts = path_obj.parts
    for i, part in enumerate(parts):
        if part.startswith("subvol-") and part.endswith("-disk-0"):
            return Path(*parts[: i + 1])
        if i >= 2 and parts[i - 2] == "lxc" and part == "rootfs":
            return Path(*parts[: i + 1])
    return None


def _get_ct_rootfs_on_host(ctid: str, hint_path: str = ""):
    if hint_path:
        inferred = _detect_ct_rootfs(Path(hint_path))
        if inferred and inferred.exists():
            return inferred
    for candidate in (
        Path(f"/rpool/data/subvol-{ctid}-disk-0"),
        Path(f"/var/lib/lxc/{ctid}/rootfs"),
    ):
        if candidate.exists():
            return candidate
    return None


def _map_ct_path_to_host(ct_path: str, ctid: str, hint_path: str = ""):
    if not ct_path or not ct_path.startswith("/"):
        return None
    rootfs = _get_ct_rootfs_on_host(ctid, hint_path=hint_path)
    if rootfs is None:
        return None
    mapped = rootfs / ct_path.lstrip("/")
    return mapped if mapped.exists() else None


def _resolve_target_path(fp: Path, ct_rootfs=None):
    """Risolve un file o symlink (inclusi link assoluti interni al rootfs del CT) al Path reale sull'host."""
    try:
        resolved = Path(os.path.realpath(fp))
        if resolved.exists():
            return resolved
    except OSError:
        pass

    if os.path.islink(fp):
        try:
            raw_link = os.readlink(fp)
            if raw_link.startswith("/"):
                roots = []
                if ct_rootfs is not None:
                    roots.append(ct_rootfs)
                inferred = _detect_ct_rootfs(fp)
                if inferred is not None and inferred not in roots:
                    roots.append(inferred)
                for root_base in roots:
                    candidate = Path(os.path.realpath(root_base / raw_link.lstrip("/")))
                    if candidate.exists():
                        return candidate
        except OSError:
            pass
    return None


def _resolve_target_stat(fp: Path, ct_rootfs=None):
    target = _resolve_target_path(fp, ct_rootfs=ct_rootfs)
    if target is None:
        return None
    try:
        return os.stat(target, follow_symlinks=True)
    except OSError:
        return None


def get_dir_size_bytes(path_str, ct_rootfs=None):
    p = Path(path_str)
    if not p.exists() and not os.path.islink(p):
        return 0
    if ct_rootfs is None:
        ct_rootfs = _detect_ct_rootfs(p)

    st_root = _resolve_target_stat(p, ct_rootfs=ct_rootfs)
    if st_root is not None and not os.path.isdir(p):
        return st_root.st_size

    seen_inodes = set()
    visited_dirs = set()
    total_bytes = 0

    def _walk(curr_dir: Path):
        nonlocal total_bytes
        try:
            real_dir = os.path.realpath(curr_dir)
            if real_dir in visited_dirs:
                return
            visited_dirs.add(real_dir)
        except OSError:
            return

        try:
            entries = list(os.scandir(curr_dir))
        except OSError:
            return

        for entry in entries:
            ep = Path(entry.path)
            st = _resolve_target_stat(ep, ct_rootfs=ct_rootfs)
            if st is None:
                continue
            import stat as stat_mod
            if stat_mod.S_ISDIR(st.st_mode):
                _walk(ep)
            elif stat_mod.S_ISREG(st.st_mode):
                key = (st.st_dev, st.st_ino)
                if st.st_ino != 0 and key in seen_inodes:
                    continue
                if st.st_ino != 0:
                    seen_inodes.add(key)
                total_bytes += st.st_size

    _walk(p)
    return total_bytes


def get_ramdisk_stats(cfg):
    rd_dir = cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models")
    max_gb = float(cfg.get("ramdisk_max_gb", 40))
    gpu_max_gb = float(cfg.get("gpu_vram_max_gb", 16))
    used_gb = round(get_dir_size_bytes(rd_dir) / (1024 ** 3), 2)
    try:
        st = os.statvfs("/mnt/ramdisk")
        total_fs_gb = round((st.f_blocks * st.f_frsize) / (1024 ** 3), 2)
        free_fs_gb = round((st.f_bavail * st.f_frsize) / (1024 ** 3), 2)
    except OSError:
        total_fs_gb = max_gb
        free_fs_gb = max(0.0, round(max_gb - used_gb, 2))
    return {
        "models_dir": rd_dir,
        "workspace_dir": cfg.get("ramdisk_workspace_dir", "/mnt/ramdisk/workspace"),
        "config_dir": cfg.get("ramdisk_config_dir", "/mnt/ramdisk/config"),
        "projects_ctid": cfg.get("projects_ctid", "106"),
        "used_gb": used_gb,
        "max_gb": max_gb,
        "gpu_vram_max_gb": gpu_max_gb,
        "total_fs_gb": total_fs_gb,
        "free_fs_gb": free_fs_gb,
    }


def classify_model(model_id):
    low = model_id.lower()
    if any(k in low for k in ["embed", "bge", "e5", "nomic", "rerank", "triage", "mini", "0.5b", "0.6b", "1.5b"]):
        return "Embedding & Fast Triage"
    if any(k in low for k in ["coder", "code", "devstral", "qwen2.5-coder", "deepseek-coder", "starcoder"]):
        return "Coding"
    return "System Architect & Ragionamento"


def detect_quant(model_id):
    m = re.search(r"(iq[1-4]_[a-z0-9_]+|q[2-8]_[a-z0-9_]+|ud-[a-z0-9_]+|fp16|fp8|bf16|int8)", model_id.lower())
    return m.group(1).upper() if m else "STD"


def detect_kind(model_id, cache_dir=""):
    low = f"{model_id} {cache_dir}".lower()
    if any(k in low for k in ["embed", "bge", "e5", "nomic", "minilm"]):
        return "embedding"
    if any(k in low for k in ["mmproj", "vision", "ocr", "image", "diffusion", "ti2v", "kokoro", "tts", "audio"]):
        return "multimodal"
    if ".gguf" in low or "gguf" in low:
        return "gguf"
    return "llm"


def role_folder_for(role):
    return "/mnt/ramdisk/models"


def _norm_key(name):
    s = re.sub(r"-000\d+-of-000\d+$", "", name.lower())
    s = re.sub(r"\.(gguf|safetensors)$", "", s)
    return re.sub(r"[^a-z0-9]+", "", s)


def _merge_or_add_model(models_map, candidate):
    mid = candidate["id"]
    nkey = _norm_key(mid)
    source_rank = {"ramdisk": 4, "host_cache": 3, "ct_cache": 2, "api": 1}

    existing_key = None
    for k in list(models_map.keys()):
        if k == mid or _norm_key(k) == nkey:
            existing_key = k
            break

    if existing_key is None:
        candidate["quant"] = detect_quant(mid)
        candidate["kind"] = detect_kind(mid, candidate.get("cache_dir", ""))
        models_map[mid] = candidate
        return

    ex = models_map[existing_key]
    if candidate.get("size_bytes", 0) > ex.get("size_bytes", 0):
        ex["size_bytes"] = candidate["size_bytes"]
        ex["size_gb"] = candidate["size_gb"]
        ex["vram_est_gb"] = max(0.5, round(ex["size_gb"] * 1.15, 2))
    if source_rank.get(candidate.get("source"), 0) > source_rank.get(ex.get("source"), 0):
        ex["source"] = candidate["source"]
        if candidate.get("cache_dir"):
            ex["cache_dir"] = candidate["cache_dir"]
    if len(mid) > len(existing_key) and "/" in mid:
        models_map.pop(existing_key)
        candidate["size_bytes"] = ex.get("size_bytes", 0)
        candidate["size_gb"] = ex.get("size_gb", 0)
        candidate["vram_est_gb"] = ex.get("vram_est_gb", 0)
        candidate["quant"] = detect_quant(mid)
        candidate["kind"] = detect_kind(mid, candidate.get("cache_dir", ""))
        models_map[mid] = candidate


def _scan_cache_dir(cache_path, source_label, ct_rootfs=None):
    found = []
    if not cache_path:
        return found
    p = Path(cache_path)
    if not p.exists():
        return found
    if ct_rootfs is None:
        ct_rootfs = _detect_ct_rootfs(p)
    for root, dirs, _ in os.walk(p, followlinks=True):
        for dname in sorted(dirs):
            if dname.startswith("models--"):
                entry = Path(root) / dname
                mid = dname[len("models--"):].replace("--", "/")
                role = classify_model(mid)
                sz_b = get_dir_size_bytes(str(entry), ct_rootfs=ct_rootfs)
                sz = round(sz_b / (1024 ** 3), 4)
                found.append({
                    "id": mid,
                    "size_bytes": sz_b,
                    "size_gb": sz,
                    "vram_est_gb": max(0.5, round(sz * 1.15, 2)),
                    "role": role,
                    "role_folder": "/mnt/ramdisk/models",
                    "source": source_label,
                    "cache_dir": str(entry),
                })
        dirs[:] = [d for d in dirs if not d.startswith("models--")]
    return found


def _scan_host_loose_models(cache_path, source_label, ct_rootfs=None):
    found = []
    if not cache_path:
        return found
    p = Path(cache_path)
    if not p.exists():
        return found
    if ct_rootfs is None:
        ct_rootfs = _detect_ct_rootfs(p)
    for root, dirs, files in os.walk(p, followlinks=True):
        if Path(root).name.startswith("models--"):
            dirs[:] = []
            continue
        for fname in sorted(files):
            if fname.lower().endswith((".gguf", ".safetensors")):
                fp = Path(root) / fname
                mid = fp.stem
                sz_b = get_dir_size_bytes(str(fp), ct_rootfs=ct_rootfs)
                sz = round(sz_b / (1024 ** 3), 4)
                role = classify_model(mid)
                found.append({
                    "id": mid,
                    "size_bytes": sz_b,
                    "size_gb": sz,
                    "vram_est_gb": max(0.5, round(sz * 1.15, 2)),
                    "role": role,
                    "role_folder": "/mnt/ramdisk/models",
                    "source": source_label,
                    "cache_dir": str(fp),
                })
    return found


def _exec_in_ct(u, command_str):
    transport = u.get("transport", "pct")
    if transport == "ssh" and u.get("ssh_host"):
        ssh_host = u["ssh_host"]
        ssh_user = u.get("ssh_user", "root")
        ssh_port = str(u.get("ssh_port", 22))
        cmd = [
            "ssh",
            "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=no",
            "-o", "ConnectTimeout=5",
            "-p", ssh_port,
            f"{ssh_user}@{ssh_host}",
            command_str,
        ]
        return run_cmd(cmd)
    ctid = str(u.get("ctid", "107"))
    return run_cmd(["pct", "exec", ctid, "--", "bash", "-c", command_str])


def _find_model_sources_in_ct(u):
    cmd = r"""
    for base in \
      /root/.cache/huggingface/hub \
      /home/*/.cache/huggingface/hub \
      /opt/unsloth_data/huggingface/hub \
      /opt/unsloth/models \
      /opt/unsloth \
      /var/lib/unsloth \
      /root/models \
      /models
    do
      if [ -d "$base" ]; then
        find -L "$base" -maxdepth 4 \( -type d -name "models--*" -o -type f \( -iname "*.gguf" -o -iname "*.safetensors" \) \) 2>/dev/null | while read -r item; do
          sz=$(du -sbL "$item" 2>/dev/null | awk '{print $1}')
          [ -z "$sz" ] && sz=0
          printf "%s\t%s\n" "$item" "$sz"
        done
      fi
    done
    """
    res = _exec_in_ct(u, cmd)
    if res.returncode != 0:
        return {}
    found = {}
    for line in res.stdout.splitlines():
        line = line.strip()
        if not line or "\t" not in line:
            continue
        full_path, raw_sz = line.split("\t", 1)
        try:
            sz_b = int(raw_sz)
            sz_gb = round(sz_b / (1024 ** 3), 4)
        except ValueError:
            sz_b = 0
            sz_gb = 0.0
        p_obj = Path(full_path)
        dname = p_obj.name
        if dname.startswith("models--"):
            mid = dname[len("models--"):].replace("--", "/")
        else:
            mid = p_obj.stem if p_obj.is_file() else dname
        if mid not in found or sz_b > found[mid]["size_bytes"]:
            found[mid] = {
                "path": full_path,
                "size_bytes": sz_b,
                "size_gb": sz_gb,
            }
    return found


def discover_models(cfg):
    models_map = {}
    u = cfg["unsloth"]
    rd_dir = cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models")
    host_dir = u.get("hf_cache_host_path", "")
    ctid = str(u.get("ctid", "107"))
    ct_rootfs = _get_ct_rootfs_on_host(ctid, hint_path=host_dir)

    for item in _scan_cache_dir(rd_dir, "ramdisk", ct_rootfs=ct_rootfs):
        _merge_or_add_model(models_map, item)
    for item in _scan_host_loose_models(rd_dir, "ramdisk", ct_rootfs=ct_rootfs):
        _merge_or_add_model(models_map, item)

    for item in _scan_cache_dir(host_dir, "host_cache", ct_rootfs=ct_rootfs):
        _merge_or_add_model(models_map, item)
    for item in _scan_host_loose_models(host_dir, "host_cache", ct_rootfs=ct_rootfs):
        _merge_or_add_model(models_map, item)

    for mid, meta in _find_model_sources_in_ct(u).items():
        role = classify_model(mid)
        sz_b = meta.get("size_bytes", 0)
        sz = meta.get("size_gb", 0.0)
        _merge_or_add_model(models_map, {
            "id": mid,
            "size_bytes": sz_b,
            "size_gb": sz,
            "vram_est_gb": max(0.5, round(sz * 1.15, 2)) if sz > 0 else 4.0,
            "role": role,
            "role_folder": "/mnt/ramdisk/models",
            "source": "ct_cache",
            "cache_dir": meta.get("path", ""),
        })

    ep = u.get("endpoint_url", "").rstrip("/")
    if ep:
        req = urllib.request.Request(f"{ep}/models")
        if u.get("api_token"):
            req.add_header("Authorization", f"Bearer {u['api_token']}")
        try:
            with urllib.request.urlopen(req, timeout=2.5) as resp:
                data = json.loads(resp.read().decode("utf-8"))
                for item in data.get("data", []):
                    mid = item.get("id")
                    if mid:
                        role = classify_model(mid)
                        _merge_or_add_model(models_map, {
                            "id": mid,
                            "size_bytes": 0,
                            "size_gb": 0.0,
                            "vram_est_gb": 4.0,
                            "role": role,
                            "role_folder": "/mnt/ramdisk/models",
                            "source": "api",
                            "cache_dir": "",
                        })
        except (urllib.error.URLError, TimeoutError, ValueError, OSError):
            pass

    return sorted(models_map.values(), key=lambda x: x["id"].lower())


def _backup_original_unsloth_env(u, logs):
    env_path = u.get("config_path_in_ct", "/opt/unsloth.env")
    ORIG_BACKUP_PATH.parent.mkdir(parents=True, exist_ok=True)
    if ORIG_BACKUP_PATH.exists():
        return
    ctid = str(u.get("ctid", "107"))
    pull_res = run_cmd(["pct", "pull", ctid, env_path, str(ORIG_BACKUP_PATH)])
    if pull_res.returncode == 0 and ORIG_BACKUP_PATH.exists():
        content = ORIG_BACKUP_PATH.read_text(encoding="utf-8", errors="ignore")
        cleaned = "\n".join(
            ln for ln in content.splitlines()
            if not re.match(r"^(HF_HUB_CACHE|RAMDISK_ACTIVE|RAMDISK_MODELS|RAMDISK_ROLE_FOLDERS)=", ln)
        )
        if "HF_HUB_CACHE=" not in cleaned:
            cleaned = (cleaned + "\n" if cleaned else "") + "HF_HUB_CACHE=/opt/unsloth_data/huggingface/hub"
        cleaned += "\nRAMDISK_ACTIVE=0\n"
        ORIG_BACKUP_PATH.write_text(cleaned, encoding="utf-8")
        logs.append(f"Salvato backup configurazione originale Unsloth in {ORIG_BACKUP_PATH}")


def _restore_original_unsloth_env(u, logs):
    env_path = u.get("config_path_in_ct", "/opt/unsloth.env")
    svc_name = u.get("service_name", "unsloth")
    ctid = str(u.get("ctid", "107"))
    restored = False
    if ORIG_BACKUP_PATH.exists() and u.get("transport", "pct") == "pct":
        push_res = run_cmd(["pct", "push", ctid, str(ORIG_BACKUP_PATH), env_path])
        if push_res.returncode == 0:
            restored = True
            logs.append(f"Ripristinata configurazione originale da {ORIG_BACKUP_PATH} in {env_path}")

    if not restored:
        q_env = shlex.quote(env_path)
        cmd = (
            f"mkdir -p \"$(dirname {q_env})\" && "
            f"touch {q_env} && "
            f"grep -vE '^(HF_HUB_CACHE|RAMDISK_ACTIVE|RAMDISK_MODELS|RAMDISK_ROLE_FOLDERS)=' {q_env} > {q_env}.tmp || true; "
            f"{{ cat {q_env}.tmp; echo 'HF_HUB_CACHE=/opt/unsloth_data/huggingface/hub'; echo 'RAMDISK_ACTIVE=0'; }} > {q_env} && "
            f"rm -f {q_env}.tmp"
        )
        res = _exec_in_ct(u, cmd)
        if res.returncode == 0:
            logs.append(f"Ripristinati parametri locali predefiniti in {env_path} (RAMDISK_ACTIVE=0)")
        else:
            logs.append(f"Avviso ripristino {env_path}: {res.stderr.strip() or res.stdout.strip()}")

    rst_res = _exec_in_ct(
        u,
        f"(systemctl restart {shlex.quote(svc_name)} 2>/dev/null || service {shlex.quote(svc_name)} restart 2>/dev/null || true)",
    )
    if rst_res.returncode == 0:
        logs.append(f"Riavviato servizio {svc_name} con configurazione originale")


def test_connection_and_paths(u, label="unsloth"):
    logs = []
    ok = True
    transport = u.get("transport", "pct")
    ctid = str(u.get("ctid", "107"))
    svc_name = u.get("service_name", "unsloth")
    env_path = u.get("config_path_in_ct", "/opt/unsloth.env")
    host_cache = u.get("hf_cache_host_path", "")
    ep = u.get("endpoint_url", "").rstrip("/")

    if host_cache:
        if Path(host_cache).exists():
            logs.append(f"[OK] [{label}] Cache Host presente sull'host: {host_cache}")
        else:
            logs.append(f"[WARN] [{label}] Cache Host non trovata sull'host: {host_cache}")

    if transport == "ssh":
        if not u.get("ssh_host"):
            logs.append(f"[ERR] [{label}] Trasporto SSH selezionato ma SSH Host e vuoto.")
            ok = False
        else:
            res = _exec_in_ct(
                u,
                f"echo CONN_OK; ls -la {shlex.quote(env_path)} 2>/dev/null || true; systemctl is-active {shlex.quote(svc_name)} 2>/dev/null || true",
            )
            if res.returncode == 0:
                logs.append(f"[OK] [{label}] Connessione SSH riuscita verso {u.get('ssh_user','root')}@{u.get('ssh_host')}:{u.get('ssh_port',22)}")
            else:
                logs.append(f"[ERR] [{label}] Connessione SSH fallita: {res.stderr.strip() or res.stdout.strip()}")
                ok = False
    else:
        st_res = run_cmd(["pct", "status", ctid])
        if st_res.returncode == 0 and "running" in st_res.stdout:
            logs.append(f"[OK] [{label}] Container LXC {ctid} in esecuzione ({st_res.stdout.strip()})")
            ex_res = _exec_in_ct(
                u,
                f"df -h /mnt/ramdisk 2>/dev/null || true; systemctl is-active {shlex.quote(svc_name)} 2>/dev/null || service {shlex.quote(svc_name)} status 2>/dev/null | head -n1 || true",
            )
            if ex_res.returncode == 0 and ex_res.stdout.strip():
                for ln in ex_res.stdout.strip().splitlines():
                    logs.append(f"[CT {ctid}] {ln}")
        else:
            logs.append(f"[ERR] [{label}] Container LXC {ctid} non attivo o non raggiungibile: {st_res.stderr.strip() or st_res.stdout.strip()}")
            ok = False

    if ep:
        req = urllib.request.Request(f"{ep}/models")
        if u.get("api_token"):
            req.add_header("Authorization", f"Bearer {u['api_token']}")
        try:
            with urllib.request.urlopen(req, timeout=2.5) as resp:
                data = json.loads(resp.read().decode("utf-8"))
                cnt = len(data.get("data", []))
                logs.append(f"[OK] [{label}] Endpoint API raggiungibile ({ep}/models) - {cnt} modelli esposti")
        except Exception as exc:
            logs.append(f"[WARN] [{label}] Endpoint API {ep}/models non raggiungibile ora: {exc}")

    return {"ok": ok, "logs": logs}


def _remove_path(target: Path):
    if target.is_symlink() or target.is_file():
        target.unlink()
    elif target.is_dir():
        shutil.rmtree(target)


def _flatten_role_subdirs(rd_models: Path, logs):
    if not rd_models.exists():
        return
    for child in list(rd_models.iterdir()):
        if not child.is_dir() or child.is_symlink() or child.name.startswith("models--"):
            continue
        for item in list(child.iterdir()):
            dst = rd_models / item.name
            if dst.exists():
                _remove_path(item)
            else:
                shutil.move(str(item), str(dst))
        shutil.rmtree(child, ignore_errors=True)
        logs.append(f"Appiattita sottocartella {child.name} in {rd_models}")


def _has_broken_symlinks(path_obj: Path) -> bool:
    if not path_obj.exists() and not os.path.islink(path_obj):
        return True
    if os.path.islink(path_obj) and not path_obj.exists():
        return True
    if path_obj.is_dir():
        for root, dirs, files in os.walk(path_obj, followlinks=False):
            for name in dirs + files:
                p = Path(root) / name
                if os.path.islink(p) and not p.exists():
                    return True
    return False


def _copy_model_fully_to_ramdisk(src: Path, dst: Path, ct_rootfs=None):
    """
    Copia fisicamente il modello in RAMDisk risolvendo ogni symlink al file reale
    e mantenendo i symlink interni di snapshots/ verso i blobs locali in RAMDisk
    senza duplicare i pesi.
    """
    if ct_rootfs is None:
        ct_rootfs = _detect_ct_rootfs(src)

    real_src = _resolve_target_path(src, ct_rootfs=ct_rootfs)
    if real_src is None or not real_src.exists():
        raise FileNotFoundError(f"Sorgente non trovata o link rotto: {src}")

    if real_src.is_file():
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(real_src, dst)
        shutil.copystat(real_src, dst)
        return

    dst.mkdir(parents=True, exist_ok=True)
    copied_by_real_target = {}

    for root, dirs, files in os.walk(src, followlinks=False):
        rel_root = Path(root).relative_to(src)
        target_dir = dst / rel_root
        target_dir.mkdir(parents=True, exist_ok=True)

        for dname in list(dirs):
            s_dir = Path(root) / dname
            if os.path.islink(s_dir):
                r_dir = _resolve_target_path(s_dir, ct_rootfs=ct_rootfs)
                if r_dir and r_dir.is_dir():
                    _copy_model_fully_to_ramdisk(r_dir, target_dir / dname, ct_rootfs=ct_rootfs)
                dirs.remove(dname)

        for fname in files:
            s_fp = Path(root) / fname
            d_fp = target_dir / fname
            r_fp = _resolve_target_path(s_fp, ct_rootfs=ct_rootfs)
            if r_fp is None or not r_fp.is_file():
                continue

            real_key = str(r_fp)
            if real_key in copied_by_real_target:
                existing_dst = copied_by_real_target[real_key]
                rel_target = os.path.relpath(existing_dst, start=d_fp.parent)
                if d_fp.exists() or os.path.islink(d_fp):
                    _remove_path(d_fp)
                os.symlink(rel_target, d_fp)
            else:
                shutil.copyfile(r_fp, d_fp)
                shutil.copystat(r_fp, d_fp)
                copied_by_real_target[real_key] = d_fp


def apply_ramdisk_start(cfg, selected_models, clean_unselected=True):
    sync_ramdisk_config_files(cfg)
    u = cfg["unsloth"]
    ctid = str(u.get("ctid", "107"))
    rd_models = Path(cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models"))
    rd_models.mkdir(parents=True, exist_ok=True)
    logs = []
    _flatten_role_subdirs(rd_models, logs)

    host_cache_str = (u.get("hf_cache_host_path") or "").strip()
    host_cache = Path(host_cache_str) if host_cache_str else None
    ct_rootfs = _get_ct_rootfs_on_host(ctid, hint_path=host_cache_str)
    copied = []
    removed = []

    _backup_original_unsloth_env(u, logs)

    selected_set = set(selected_models or [])
    if not selected_set:
        logs.append("Attenzione: nessun modello selezionato nella WebUI.")

    if clean_unselected and rd_models.exists():
        for entry in list(rd_models.iterdir()):
            if entry.name.startswith("models--"):
                mid = entry.name[len("models--"):].replace("--", "/")
                if mid not in selected_set:
                    _remove_path(entry)
                    removed.append(mid)
                    logs.append(f"Rimosso da RAMDisk (non selezionato): {mid}")
            elif entry.is_file() and entry.suffix.lower() in (".gguf", ".safetensors"):
                if entry.stem not in selected_set and entry.name not in selected_set:
                    _remove_path(entry)
                    removed.append(entry.stem)
                    logs.append(f"Rimosso file modello da RAMDisk (non selezionato): {entry.name}")

    ct_sources = _find_model_sources_in_ct(u)
    target_destinations = set()

    for mid in selected_set:
        safe_name = "models--" + mid.replace("/", "--")
        dst = rd_models / safe_name

        if dst.exists() or os.path.islink(dst):
            sz_existing = get_dir_size_bytes(str(dst))
            if sz_existing > 0 and not _has_broken_symlinks(dst):
                target_destinations.add(str(dst.resolve()))
                logs.append(f"Gia presente in RAMDisk ({rd_models}): {mid} ({round(sz_existing / (1024**3), 2)} GB)")
                continue
            else:
                _remove_path(dst)
                logs.append(f"Rimossa copia incompleta o con link rotti per {mid}, procedo con copia fisica completa...")

        direct_src = None
        if host_cache and (host_cache / safe_name).exists():
            direct_src = host_cache / safe_name
        elif mid in ct_sources:
            ct_meta = ct_sources[mid]
            ct_src = ct_meta["path"] if isinstance(ct_meta, dict) else ct_meta
            mapped_host = _map_ct_path_to_host(ct_src, ctid, hint_path=host_cache_str)
            if mapped_host and mapped_host.exists():
                direct_src = mapped_host

        if direct_src is not None:
            src_bytes = get_dir_size_bytes(str(direct_src), ct_rootfs=ct_rootfs)
            final_dst = (rd_models / direct_src.name) if direct_src.is_file() else dst
            try:
                _copy_model_fully_to_ramdisk(direct_src, final_dst, ct_rootfs=ct_rootfs)
                target_destinations.add(str(final_dst.resolve()))
                copied.append(mid)
                logs.append(
                    f"Copiato fisicamente in RAMDisk da host ZFS ({direct_src}) -> {final_dst}: "
                    f"{mid} ({round(src_bytes / (1024**3), 2)} GB)"
                )
            except Exception as exc:
                _remove_path(final_dst)
                logs.append(f"[ERR] Errore copia fisica in RAMDisk per {mid}: {exc}")
        elif mid in ct_sources:
            ct_meta = ct_sources[mid]
            ct_src = ct_meta["path"] if isinstance(ct_meta, dict) else ct_meta
            tmp_stage = Path(tempfile.mkdtemp(prefix="rd_stage_", dir="/mnt/ramdisk"))
            staged_target = tmp_stage / Path(ct_src).name
            cp_res = run_cmd(["pct", "pull", ctid, ct_src, str(staged_target)])
            if cp_res.returncode == 0 and staged_target.exists():
                try:
                    final_dst = (rd_models / staged_target.name) if staged_target.is_file() else dst
                    _copy_model_fully_to_ramdisk(staged_target, final_dst, ct_rootfs=ct_rootfs)
                    target_destinations.add(str(final_dst.resolve()))
                    copied.append(mid)
                    logs.append(f"Copiato fisicamente dal CT {ctid} ({ct_src}) in {final_dst}: {mid}")
                except Exception as exc:
                    _remove_path(final_dst)
                    logs.append(f"[ERR] Errore spostamento in {rd_models} per {mid}: {exc}")
            else:
                logs.append(f"[ERR] Impossibile prelevare {ct_src} dal CT {ctid}: {cp_res.stderr.strip() or cp_res.stdout.strip()}")
            shutil.rmtree(tmp_stage, ignore_errors=True)
        else:
            logs.append(f"[ERR] Sorgente non trovata su host ne su CT ({ctid}) per: {mid}")

    env_path = u.get("config_path_in_ct", "/opt/unsloth.env")
    svc_name = u.get("service_name", "unsloth")
    active_list = ",".join(sorted(selected_set))
    q_env = shlex.quote(env_path)
    q_svc = shlex.quote(svc_name)
    q_models_dir = shlex.quote(str(rd_models))
    q_active = shlex.quote(active_list)
    remote_cmd = (
        f"mkdir -p \"$(dirname {q_env})\" && "
        f"touch {q_env} && "
        f"grep -vE '^(HF_HUB_CACHE|RAMDISK_ACTIVE|RAMDISK_MODELS|RAMDISK_ROLE_FOLDERS)=' {q_env} > {q_env}.tmp || true; "
        f"{{ cat {q_env}.tmp; "
        f"printf 'HF_HUB_CACHE=%s\\n' {q_models_dir}; "
        f"printf 'RAMDISK_ACTIVE=1\\n'; "
        f"printf 'RAMDISK_MODELS=%s\\n' {q_active}; "
        f"printf 'RAMDISK_ROLE_FOLDERS=%s\\n' {q_models_dir}; }} > {q_env} && "
        f"rm -f {q_env}.tmp && "
        f"(systemctl restart {q_svc} 2>/dev/null || service {q_svc} restart 2>/dev/null || true)"
    )
    res = _exec_in_ct(u, remote_cmd)
    if res.returncode != 0:
        logs.append(f"Avviso esecuzione nel CT ({svc_name}): {res.stderr.strip() or res.stdout.strip()}")
    else:
        logs.append(f"Aggiornato {env_path} e riavviato servizio {svc_name}")

    return {
        "ok": True,
        "copied": copied,
        "removed": removed,
        "logs": logs,
    }


def clear_ramdisk(cfg):
    rd_models = Path(cfg.get("ramdisk_models_dir", "/mnt/ramdisk/models"))
    removed = []
    logs = []
    if rd_models.exists():
        for root, dirs, files in os.walk(rd_models, followlinks=False):
            for dname in list(dirs):
                if dname.startswith("models--"):
                    entry = Path(root) / dname
                    mid = dname[len("models--"):].replace("--", "/")
                    _remove_path(entry)
                    removed.append(mid)
            for fname in list(files):
                if fname.lower().endswith((".gguf", ".safetensors")):
                    fp = Path(root) / fname
                    _remove_path(fp)
                    removed.append(fp.stem)
        _flatten_role_subdirs(rd_models, logs)
    logs.append(f"Scaricata RAMDisk ({len(removed)} modelli rimossi)")
    _restore_original_unsloth_env(cfg.get("unsloth", {}), logs)
    return {"ok": True, "removed": removed, "logs": logs}


HTML_PAGE = r"""<!DOCTYPE html>
<html lang="it">
<head>
  <meta charset="utf-8" />
  <title>RAMDisk Orchestrator &amp; Unsloth Manager</title>
  <style>
    * { box-sizing: border-box; }
    body { font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace; background: #0b1120; color: #e2e8f0; margin: 0; padding: 18px; }
    .topbar { display: flex; flex-wrap: wrap; justify-content: space-between; align-items: center; gap: 12px; background: #111827; border: 1px solid #334155; border-radius: 6px; padding: 14px 18px; margin-bottom: 14px; }
    h1 { margin: 0 0 4px 0; font-size: 18px; color: #38bdf8; letter-spacing: 0.5px; }
    .stats { font-size: 12px; color: #94a3b8; }
    .controls { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }
    button { background: #0284c7; color: #ffffff; border: 1px solid #38bdf8; border-radius: 4px; padding: 7px 12px; font-family: inherit; font-size: 12px; font-weight: 700; cursor: pointer; }
    button:hover { background: #0369a1; }
    button.secondary { background: #1e293b; border-color: #475569; color: #e2e8f0; }
    button.secondary:hover { background: #334155; }
    button.danger { background: #991b1b; border-color: #f87171; }
    button.danger:hover { background: #7f1d1d; }
    .toolbar { display: flex; flex-wrap: wrap; gap: 10px; align-items: center; background: #111827; border: 1px solid #334155; border-radius: 6px; padding: 12px 16px; margin-bottom: 16px; }
    .toolbar input, .toolbar select { background: #0f172a; color: #f8fafc; border: 1px solid #475569; border-radius: 4px; padding: 6px 10px; font-family: inherit; font-size: 12px; }
    .cols { display: grid; grid-template-columns: repeat(3, minmax(300px, 1fr)); gap: 14px; margin-bottom: 16px; }
    @media (max-width: 1024px) { .cols { grid-template-columns: 1fr; } }
    .card { background: #111827; border: 1px solid #334155; border-radius: 6px; padding: 14px 16px; margin-bottom: 16px; }
    .card h3 { margin: 0 0 8px 0; font-size: 14px; color: #f8fafc; border-bottom: 1px solid #1e293b; padding-bottom: 8px; }
    .role-desc { font-size: 12px; color: #94a3b8; margin: 0 0 8px 0; line-height: 1.4; }
    .role-folder { font-size: 11px; color: #7dd3fc; background: #0f172a; border: 1px solid #1e293b; border-radius: 4px; padding: 5px 8px; margin-bottom: 10px; word-break: break-all; }
    .model-list { max-height: 360px; overflow-y: auto; padding-right: 4px; }
    .model-item { display: flex; justify-content: space-between; align-items: center; gap: 8px; padding: 7px 4px; border-bottom: 1px solid #1e293b; font-size: 12px; }
    .model-name { word-break: break-word; color: #f1f5f9; }
    .model-meta { display: flex; align-items: center; gap: 6px; white-space: nowrap; }
    .tag { font-size: 10px; padding: 2px 6px; border-radius: 3px; background: #0f172a; border: 1px solid #334155; color: #94a3b8; }
    .tag.rd { border-color: #0284c7; color: #7dd3fc; }
    .size-val { color: #cbd5e1; font-weight: 700; min-width: 68px; text-align: right; }
    .size-val.zero { color: #64748b; }
    .grid-cfg { display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr)); gap: 12px; align-items: end; }
    .sub-title { font-size: 12px; color: #38bdf8; margin: 14px 0 8px 0; font-weight: 700; }
    label { font-size: 11px; color: #cbd5e1; display: flex; flex-direction: column; gap: 4px; }
    input, select { background: #0f172a; color: #f8fafc; border: 1px solid #475569; border-radius: 4px; padding: 6px 8px; font-family: inherit; font-size: 12px; width: 100%; }
    .actions-cfg { display: flex; flex-wrap: wrap; gap: 10px; margin-top: 14px; }
    pre { background: #05080f; color: #4ade80; border: 1px solid #1e293b; border-radius: 4px; padding: 12px; max-height: 240px; overflow-y: auto; font-size: 12px; margin: 0; white-space: pre-wrap; word-break: break-word; }
  </style>
</head>
<body>
  <div class="topbar">
    <div>
      <h1>RAMDISK ORCHESTRATOR</h1>
      <div class="stats" id="ramdiskStats">Caricamento stato RAMDisk...</div>
    </div>
    <div class="controls">
      <label style="flex-direction:row;align-items:center;gap:6px;font-size:12px;">
        <input type="checkbox" id="cleanUnselected" checked style="width:auto;" /> Pulisci non selezionati
      </label>
      <button id="startBtn">Carica RAMDisk</button>
      <button id="clearBtn" class="danger">Scarica RAM</button>
      <button id="refreshBtn" class="secondary">Aggiorna</button>
    </div>
  </div>

  <div class="toolbar">
    <input id="searchInput" type="search" placeholder="Cerca modello (nome, quant, repo)..." style="flex:1;min-width:220px;" />
    <select id="kindFilter" style="width:165px;">
      <option value="all">Tipo: Tutti</option>
      <option value="llm">LLM</option>
      <option value="gguf">GGUF</option>
      <option value="embedding">Embedding</option>
      <option value="multimodal">Multimodale / Audio</option>
    </select>
    <select id="quantFilter" style="width:165px;">
      <option value="all">Quant: Tutte</option>
    </select>
    <select id="sourceFilter" style="width:170px;">
      <option value="all">Origine: Tutte</option>
      <option value="ramdisk">In RAMDisk</option>
      <option value="ct_cache">Nel CT</option>
      <option value="host_cache">Cache Host</option>
      <option value="api">Solo API</option>
    </select>
    <button id="resetFiltersBtn" class="secondary">Reset Filtri</button>
  </div>

  <div class="cols">
    <div class="card">
      <h3>1. Coding</h3>
      <div class="role-desc">Generazione codice, patch, test e debug sui progetti del CT 106 (Projects).</div>
      <div class="role-folder">Folder: <code>/mnt/ramdisk/models</code></div>
      <div id="col-coding" class="model-list"></div>
    </div>
    <div class="card">
      <h3>2. System Architect &amp; Ragionamento</h3>
      <div class="role-desc">Pianificazione architetturale, analisi multi-step e coordinamento flussi/agenti.</div>
      <div class="role-folder">Folder: <code>/mnt/ramdisk/models</code></div>
      <div id="col-arch" class="model-list"></div>
    </div>
    <div class="card">
      <h3>3. Embedding &amp; Fast Triage</h3>
      <div class="role-desc">Embedding vettoriali (RAG/Qdrant/SurrealDB), classificazione e routing veloce.</div>
      <div class="role-folder">Folder: <code>/mnt/ramdisk/models</code></div>
      <div id="col-embed" class="model-list"></div>
    </div>
  </div>

  <div class="card">
    <h3>Autenticazione &amp; Connessione Unsloth</h3>
    <div class="role-folder">Configurazione persistente: <code>/opt/ramdisk-orchestrator/config.json</code> | Export RAMDisk: <code>/mnt/ramdisk/config</code></div>
    <div class="grid-cfg">
      <label>Token WebUI <input id="cfgWebToken" type="text" placeholder="incolla token da config.json" /></label>
      <label>RAMDisk Max GB <input id="cfgRamdiskMaxGb" type="number" step="1" /></label>
      <label>GPU VRAM Max GB <input id="cfgGpuMaxGb" type="number" step="0.5" /></label>
      <label>Progetti CTID <input id="cfgProjectsCtid" /></label>
    </div>

    <div class="sub-title">Unsloth (LLM / Inferenza)</div>
    <div class="grid-cfg">
      <label>Trasporto
        <select id="cfgTransport">
          <option value="pct">pct</option>
          <option value="ssh">ssh</option>
        </select>
      </label>
      <label>CTID <input id="cfgCtid" /></label>
      <label>SSH Host <input id="cfgSshHost" placeholder="opzionale per pct" /></label>
      <label>SSH Port <input id="cfgSshPort" type="number" value="22" /></label>
      <label>Endpoint API <input id="cfgEndpoint" /></label>
      <label>File nel CT <input id="cfgPathInCt" /></label>
      <label>Servizio <input id="cfgService" /></label>
      <label>Cache Host <input id="cfgCacheHost" /></label>
    </div>

    <div class="actions-cfg">
      <button id="saveCfgBtn">Salva Connessione</button>
      <button id="testConnBtn" class="secondary">Testa Connessione e Percorsi</button>
      <button id="applyTokenBtn" class="secondary">Applica Token &amp; Ricarica</button>
    </div>
  </div>

  <div class="card">
    <h3>Log Operazioni</h3>
    <pre id="logBox">Pronto.</pre>
  </div>

  <script>
    let currentModels = [];
    let checkedIds = new Set();

    function getToken() {
      const inp = document.getElementById("cfgWebToken");
      if (inp && inp.value.trim()) {
        const cleanV = inp.value.trim();
        localStorage.setItem("ramdisk_orch_token", cleanV);
        return cleanV;
      }
      const q = new URLSearchParams(window.location.search).get("token");
      if (q && q.trim()) {
        const cleanQ = q.trim();
        localStorage.setItem("ramdisk_orch_token", cleanQ);
        return cleanQ;
      }
      return (localStorage.getItem("ramdisk_orch_token") || "").trim();
    }

    function appendLog(lines) {
      const box = document.getElementById("logBox");
      const arr = Array.isArray(lines) ? lines : [String(lines)];
      box.textContent += "\\n" + arr.join("\\n");
      box.scrollTop = box.scrollHeight;
    }

    function formatSize(m) {
      const bytes = Number(m.size_bytes || 0);
      const gb = Number(m.size_gb || 0);
      if (bytes > 0 && bytes < 1024 ** 3) {
        const mb = bytes / (1024 ** 2);
        return (mb >= 10 ? mb.toFixed(1) : mb.toFixed(2)) + " MB";
      }
      if (gb > 0 && gb < 1) {
        const mb = gb * 1024;
        return (mb >= 10 ? mb.toFixed(1) : mb.toFixed(2)) + " MB";
      }
      return gb.toFixed(2) + " GB";
    }

    async function apiRequest(url, options = {}) {
      const tok = getToken();
      const headers = Object.assign({}, options.headers || {});
      if (tok) headers["X-Auth-Token"] = tok;
      const res = await fetch(url, Object.assign({}, options, { headers }));
      const txt = await res.text();
      let data = {};
      try {
        data = txt ? JSON.parse(txt) : {};
      } catch (e) {
        data = { error: txt || ("HTTP " + res.status) };
      }
      if (!res.ok) {
        return {
          ok: false,
          status: res.status,
          error: data.error || ("HTTP " + res.status),
          logs: data.logs || ["Errore HTTP " + res.status + ": " + (data.error || "Unauthorized")]
        };
      }
      return Object.assign({ ok: true, status: res.status }, data);
    }

    function populateQuantFilter(models) {
      const sel = document.getElementById("quantFilter");
      const prev = sel.value || "all";
      const quants = Array.from(new Set((models || []).map(m => m.quant).filter(Boolean))).sort();
      sel.innerHTML = `<option value="all">Quant: Tutte</option>` + quants.map(q => `<option value="${q}">${q}</option>`).join("");
      if (quants.includes(prev)) sel.value = prev;
    }

    function passesFilters(m) {
      const qText = (document.getElementById("searchInput").value || "").trim().toLowerCase();
      const kindVal = document.getElementById("kindFilter").value;
      const quantVal = document.getElementById("quantFilter").value;
      const srcVal = document.getElementById("sourceFilter").value;

      if (qText && !m.id.toLowerCase().includes(qText) && !(m.quant || "").toLowerCase().includes(qText)) {
        return false;
      }
      if (kindVal !== "all" && m.kind !== kindVal) return false;
      if (quantVal !== "all" && m.quant !== quantVal) return false;
      if (srcVal !== "all" && m.source !== srcVal) return false;
      return true;
    }

    function renderFilteredModels() {
      const coding = document.getElementById("col-coding");
      const arch = document.getElementById("col-arch");
      const embed = document.getElementById("col-embed");
      coding.innerHTML = "";
      arch.innerHTML = "";
      embed.innerHTML = "";

      const filtered = (currentModels || []).filter(passesFilters);
      if (!filtered.length) {
        const emptyHtml = "<div class='model-item'>Nessun modello corrispondente ai filtri</div>";
        coding.innerHTML = emptyHtml;
        arch.innerHTML = emptyHtml;
        embed.innerHTML = emptyHtml;
        return;
      }

      for (const m of filtered) {
        const isChecked = checkedIds.has(m.id);
        const item = document.createElement("div");
        item.className = "model-item";

        const cb = document.createElement("input");
        cb.type = "checkbox";
        cb.className = "model-cb";
        cb.value = m.id;
        cb.checked = isChecked;
        cb.style.width = "auto";
        cb.addEventListener("change", () => {
          if (cb.checked) checkedIds.add(m.id);
          else checkedIds.delete(m.id);
        });

        const left = document.createElement("label");
        left.style.flexDirection = "row";
        left.style.alignItems = "center";
        left.style.gap = "8px";
        left.style.cursor = "pointer";
        left.appendChild(cb);

        const spanName = document.createElement("span");
        spanName.className = "model-name";
        spanName.textContent = m.id;
        if (m.cache_dir) spanName.title = m.cache_dir;
        left.appendChild(spanName);

        const right = document.createElement("div");
        right.className = "model-meta";

        const srcTag = document.createElement("span");
        srcTag.className = m.source === "ramdisk" ? "tag rd" : "tag";
        srcTag.textContent = m.source === "ramdisk" ? "RAMDISK" : (m.quant || m.source);
        right.appendChild(srcTag);

        const szSpan = document.createElement("span");
        const isZero = Number(m.size_bytes || 0) === 0 && Number(m.size_gb || 0) === 0;
        szSpan.className = isZero ? "size-val zero" : "size-val";
        szSpan.textContent = formatSize(m);
        right.appendChild(szSpan);

        item.appendChild(left);
        item.appendChild(right);

        if (m.role === "Coding") coding.appendChild(item);
        else if (m.role === "Embedding & Fast Triage") embed.appendChild(item);
        else arch.appendChild(item);
      }
    }

    async function loadState() {
      const data = await apiRequest("/api/state");
      if (!data.ok) {
        document.getElementById("ramdiskStats").textContent = "Errore caricamento stato (" + data.error + ") - incolla il Token WebUI in basso e clicca 'Applica Token & Ricarica'";
        appendLog(data.logs || ["Errore /api/state: " + data.error]);
        return;
      }

      const rd = data.ramdisk || {};
      const selModels = (data.models || []).filter(m => checkedIds.has(m.id));
      const peakVram = selModels.length ? Math.max(...selModels.map(m => Number(m.vram_est_gb || 0))) : 0;
      document.getElementById("ramdiskStats").textContent =
        `RAMDisk Cache: ${Number(rd.used_gb || 0).toFixed(2)} GB / ${rd.max_gb || 40} GB (Libero FS: ${Number(rd.free_fs_gb || 0).toFixed(2)} GB) | Picco VRAM: ${peakVram.toFixed(2)} / ${rd.gpu_vram_max_gb || 16} GB | Progetti CT: ${rd.projects_ctid || "106"}`;

      const cfg = data.config || {};
      const u = cfg.unsloth || {};

      if (cfg.web_token) {
        document.getElementById("cfgWebToken").value = cfg.web_token;
        localStorage.setItem("ramdisk_orch_token", cfg.web_token);
      }
      document.getElementById("cfgRamdiskMaxGb").value = cfg.ramdisk_max_gb ?? 40;
      document.getElementById("cfgGpuMaxGb").value = cfg.gpu_vram_max_gb ?? 16;
      document.getElementById("cfgProjectsCtid").value = cfg.projects_ctid || "106";

      document.getElementById("cfgTransport").value = u.transport || "pct";
      document.getElementById("cfgCtid").value = u.ctid || "107";
      document.getElementById("cfgSshHost").value = u.ssh_host || "";
      document.getElementById("cfgSshPort").value = u.ssh_port || 22;
      document.getElementById("cfgEndpoint").value = u.endpoint_url || "";
      document.getElementById("cfgPathInCt").value = u.config_path_in_ct || "/opt/unsloth.env";
      document.getElementById("cfgService").value = u.service_name || "unsloth";
      document.getElementById("cfgCacheHost").value = u.hf_cache_host_path || "";

      currentModels = data.models || [];
      if (checkedIds.size === 0) {
        checkedIds = new Set(currentModels.filter(m => m.source === "ramdisk").map(m => m.id));
      }
      populateQuantFilter(currentModels);
      renderFilteredModels();
    }

    for (const id of ["searchInput", "kindFilter", "quantFilter", "sourceFilter"]) {
      document.getElementById(id).addEventListener("input", renderFilteredModels);
      document.getElementById(id).addEventListener("change", renderFilteredModels);
    }

    document.getElementById("resetFiltersBtn").addEventListener("click", () => {
      document.getElementById("searchInput").value = "";
      document.getElementById("kindFilter").value = "all";
      document.getElementById("quantFilter").value = "all";
      document.getElementById("sourceFilter").value = "all";
      renderFilteredModels();
    });

    document.getElementById("startBtn").addEventListener("click", async () => {
      const selected = Array.from(checkedIds);
      const clean = document.getElementById("cleanUnselected").checked;
      appendLog("Avvio caricamento RAMDisk in corso...");
      const data = await apiRequest("/api/start", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ models: selected, clean_unselected: clean })
      });
      appendLog(data.logs || [JSON.stringify(data)]);
      await loadState();
    });

    document.getElementById("clearBtn").addEventListener("click", async () => {
      const data = await apiRequest("/api/clear-ramdisk", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: "{}"
      });
      checkedIds.clear();
      appendLog(data.logs || [JSON.stringify(data)]);
      await loadState();
    });

    function collectConnPayload() {
      const tokVal = document.getElementById("cfgWebToken").value.trim();
      const payload = {
        ramdisk_max_gb: Number(document.getElementById("cfgRamdiskMaxGb").value || 40),
        gpu_vram_max_gb: Number(document.getElementById("cfgGpuMaxGb").value || 16),
        projects_ctid: document.getElementById("cfgProjectsCtid").value.trim() || "106",
        unsloth: {
          transport: document.getElementById("cfgTransport").value,
          ctid: document.getElementById("cfgCtid").value.trim(),
          ssh_host: document.getElementById("cfgSshHost").value.trim(),
          ssh_port: Number(document.getElementById("cfgSshPort").value || 22),
          endpoint_url: document.getElementById("cfgEndpoint").value.trim(),
          config_path_in_ct: document.getElementById("cfgPathInCt").value.trim(),
          service_name: document.getElementById("cfgService").value.trim(),
          hf_cache_host_path: document.getElementById("cfgCacheHost").value.trim()
        }
      };
      if (tokVal) {
        payload.web_token = tokVal;
        localStorage.setItem("ramdisk_orch_token", tokVal);
      }
      return payload;
    }

    document.getElementById("saveCfgBtn").addEventListener("click", async () => {
      const data = await apiRequest("/api/config", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(collectConnPayload())
      });
      appendLog(data.logs || ["Configurazione connessione salvata."]);
      await loadState();
    });

    document.getElementById("testConnBtn").addEventListener("click", async () => {
      const data = await apiRequest("/api/test-connection", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(collectConnPayload())
      });
      appendLog(data.logs || ["Test completato."]);
    });

    document.getElementById("applyTokenBtn").addEventListener("click", async () => {
      const tokVal = document.getElementById("cfgWebToken").value.trim();
      if (tokVal) localStorage.setItem("ramdisk_orch_token", tokVal);
      appendLog("Applicazione token e ricaricamento stato...");
      await loadState();
    });

    document.getElementById("refreshBtn").addEventListener("click", loadState);

    const qTok = (new URLSearchParams(window.location.search).get("token") || "").trim();
    const sTok = (localStorage.getItem("ramdisk_orch_token") || "").trim();
    const initialTok = qTok || sTok;
    if (initialTok) {
      localStorage.setItem("ramdisk_orch_token", initialTok);
      document.getElementById("cfgWebToken").value = initialTok;
    }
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
        expected = str(cfg.get("web_token", "") or "").strip()
        if not expected:
            return True
        got = str(self.headers.get("X-Auth-Token", "") or "").strip()
        q = urlparse(self.path).query
        q_tok = ""
        for part in q.split("&"):
            if part.startswith("token="):
                q_tok = part.split("=", 1)[1].strip()
                break
        return got == expected or q_tok == expected

    def _send_json(self, code, payload):
        body = json.dumps(payload, indent=2).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = urlparse(self.path).path
        if path in ("/", "/index.html"):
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
            sync_ramdisk_config_files(cfg)
            self._send_json(200, {
                "config": cfg,
                "ramdisk": get_ramdisk_stats(cfg),
                "models": discover_models(cfg),
                "role_meta": ROLE_META,
            })
            return
        self._send_json(404, {"error": "Not found"})

    def do_POST(self):
        if not self._check_auth():
            self._send_json(401, {"error": "Unauthorized"})
            return
        path = urlparse(self.path).path
        length = int(self.headers.get("Content-Length", "0") or "0")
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

        if path == "/api/test-connection":
            u_in = data.get("unsloth", {})
            u_tmp = dict(cfg.get("unsloth", {}))
            for k in ["transport", "ctid", "endpoint_url", "config_path_in_ct", "service_name", "hf_cache_host_path", "ssh_user", "ssh_host", "ssh_port", "ssh_password"]:
                if k in u_in:
                    u_tmp[k] = u_in[k]
            res_u = test_connection_and_paths(u_tmp, label="unsloth")
            self._send_json(200, {
                "ok": bool(res_u["ok"]),
                "logs": res_u["logs"],
            })
            return

        if path == "/api/config":
            u_in = data.get("unsloth", {})
            u_cfg = cfg.setdefault("unsloth", {})
            for k in ["transport", "ctid", "endpoint_url", "api_token", "config_path_in_ct", "service_name", "hf_cache_host_path", "ssh_user", "ssh_host", "ssh_port", "ssh_password"]:
                if k in u_in:
                    u_cfg[k] = u_in[k]

            if "web_token" in data and str(data["web_token"]).strip():
                cfg["web_token"] = str(data["web_token"]).strip()
            if "ramdisk_max_gb" in data:
                cfg["ramdisk_max_gb"] = float(data["ramdisk_max_gb"])
            if "gpu_vram_max_gb" in data:
                cfg["gpu_vram_max_gb"] = float(data["gpu_vram_max_gb"])
            if "projects_ctid" in data:
                cfg["projects_ctid"] = str(data["projects_ctid"])
            if "ramdisk_workspace_dir" in data:
                cfg["ramdisk_workspace_dir"] = str(data["ramdisk_workspace_dir"])
            if "ramdisk_config_dir" in data:
                cfg["ramdisk_config_dir"] = str(data["ramdisk_config_dir"])

            save_config(cfg)
            self._send_json(200, {
                "ok": True,
                "logs": [
                    f"Configurazione salvata in {CONFIG_PATH}.",
                    f"Esportato unsloth.json in {cfg.get('ramdisk_config_dir', '/mnt/ramdisk/config')}.",
                ],
            })
            return

        self._send_json(404, {"error": "Not found"})


def main():
    cfg = load_config()
    sync_ramdisk_config_files(cfg)
    host = cfg.get("listen_host", "0.0.0.0")
    port = int(cfg.get("listen_port", 8192))
    server = ThreadingHTTPServer((host, port), Handler)
    print(f"RAMDisk Orchestrator listening on {host}:{port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
