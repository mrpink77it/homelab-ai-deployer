#!/usr/bin/env bash
set -euo pipefail

ARCHIVE_DIR="/opt/unsloth_models"   # percorso modelli GGUF
RAM_MODELS="/mnt/ramdisk/models"
RAM_WORK="/mnt/ramdisk/workspace"
PERSIST_WORK="/opt/projects_backup"

mkdir -p "$RAM_MODELS" "$RAM_WORK" "$PERSIST_WORK"

# 23-24 GB max su 32 GB di ramdisk circa - rimangono 8GB per il progetto
ACTIVE_MODELS=(
  "Qwen2.5-Coder-14B-Instruct-Q4_K_M.gguf"
  "Devstral-Small-2-24B-Instruct-2512-Q4_K_M.gguf"
  "bge-m3-FP16.gguf"
)

for m in "${ACTIVE_MODELS[@]}"; do
  src=$(find "$ARCHIVE_DIR" -maxdepth 3 -name "$m" -print -quit || true)
  if [[ -n "$src" && -f "$src" ]]; then
    if [[ ! -f "$RAM_MODELS/$m" ]] || [[ $(stat -c%s "$src") -ne $(stat -c%s "$RAM_MODELS/$m") ]]; then
      echo "[STAGE] Copio $m in RAM disk..."
      cp -f "$src" "$RAM_MODELS/$m.tmp" && mv -f "$RAM_MODELS/$m.tmp" "$RAM_MODELS/$m"
    fi
  else
    echo "[WARN] Modello non trovato in archivio: $m"
  fi
done

chmod -R 755 "$RAM_MODELS"
df -h /mnt/ramdisk
