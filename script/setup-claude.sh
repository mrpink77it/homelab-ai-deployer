#!/usr/bin/env bash
# =============================================================================
# claude-setup.sh
# Claude Code Debian 13 local llm - IT - all users - default settings
# =============================================================================
set -u

# --- Parametri configurabili (modifica qui se cambi host/key/modello) ---------
UNTHLO_HOST="http://192.168.1.217:8888"
AUTH_TOKEN='sk-unsloth-e4c3cffa8b104890e9633b2831b1542d'   # <-- SOSTITUISCI con la tua chiave sk-unsloth-...
DEFAULT_MODEL='unsloth/Qwen4-35B-A3B-GGUF'

# Node.js ufficiale (>=22 richiesto da @anthropic-ai/claude-code; trixie offre 20)
NODE_VER="v22.24.0"; NODE_BASE="/usr/local/node-${NODE_VER}-linux-x64"
CLAUDE_PREFIX="/opt/claude-global"

# Locale + tastiera (LXC: vconsole serve alla console, XKB solo su host con GUI)
LOCALE_IT="it_IT.UTF-8"; TZ_TZDATA="Europe/Rome"; KEYMAP="it"

export DEBIAN_FRONTEND=noninteractive
log(){ echo "[claude-setup] $*"; }
warn(){ echo "[claude-setup] WARN: $*" >&2; }
[ "$(id -u)" = "0" ] || { echo "Esegui come root: sudo bash claude-setup.sh" >&2; exit 1; }

APT_PKGS=(git gh curl wget build-essential mc btop sshpass locales ca-certificates)
MODE="all"
while [ $# -gt 0 ]; do case "$1" in --only) MODE="$2"; shift 2 ;; *) warn "opzione ignorata: $1" ;; esac; done

# --- 1) Dipendenze di base ----------------------------------------------------
apt-get update -qq
if [ "$MODE" = all ] || [ "$MODE" = packages ]; then apt-get install -y --no-install-recommends "${APT_PKGS[@]}"; fi

# --- 2) Node.js ufficiale (tarball, nessuna dipendenza native) -----------------
if [ ! -d "$NODE_BASE" ]; then
  curl -fsSL "https://nodejs.org/dist/${NODE_VER}/node-${NODE_VER}-linux-x64.tar.xz" -o /tmp/node.tar.xz
  tar xJf /tmp/node.tar.xz -C /usr/local && rm -f /tmp/node.tar.xz
fi
ln -sfn "$NODE_BASE" /usr/local/node
export PATH="/usr/local/node/bin:$CLAUDE_PREFIX/bin:$PATH"

# --- 3) npm globale con prefix dedicato -> claude in /usr/local/bin per tutti --
npm config set prefix "$CLAUDE_PREFIX" >/dev/null 2>&1 || true
[ -x "$CLAUDE_PREFIX/bin/claude" ] || npm install -g @anthropic-ai/claude-code --loglevel=error
ln -sfn "$CLAUDE_PREFIX/bin/claude" /usr/local/bin/claude

# --- 4) Locale it_IT.UTF-8 + tastiera console italiana ------------------------
if ! locale -m "${LOCALE_IT}" >/dev/null 2>&1; then
  sed -i 's/^#\?en_US\.UTF-8\//en_US.UTF-8/' /etc/locale.gen
  sed -i 's/^#\?it_IT\.UTF-8\//it_IT.UTF-8/' /etc/locale.gen || true
  grep -q '^it_IT\.UTF-8/' /etc/locale.gen || echo 'it_IT.UTF-8 UTF-8' >> /etc/locale.gen
  locale-gen --no-purge >/dev/null 2>&1 || warn "locale-gen fallito (in container serve locales-full)"
fi
cat > /etc/default/locale <<EOF
LANG=${LOCALE_IT}
EOF
cat > /etc/vconsole.conf <<EOF
KEYMAP=${KEYMAP}
EOF
command -v setxkbmap >/dev/null 2>&1 && setxkbmap "$KEYMAP" 2>/dev/null || true

# --- 5) settings.json di Claude Code: fonte PRINCIPALE delle env --------------
# PAM in LXC non sempre applica /etc/environment, quindi il file e' la via affidabile.
for U in root $(getent passwd | cut -d: -f1); do
  [ "$U" = "nobody" ] && continue
  H=$(getent home "$U" | cut -d: -f1); [ -z "$H" ] && continue
  D="$H/.claude"; mkdir -p "$D" 2>/dev/null || continue
  cat > "$D/settings.json" <<JSONEOF
{
  "env": {
    "ANTHROPIC_BASE_URL": "${UNTHLO_HOST}",
    "ANTHROPIC_AUTH_TOKEN": "${AUTH_TOKEN}",
    "ANTHROPIC_API_KEY": "",
    "ANTHROPIC_MODEL": "${DEFAULT_MODEL}",
    "CLAUDE_CODE_ATTRIBUTION_HEADER": "0",
    "CLAUDE_CODE_ENABLE_TELEMETRY": "0"
  },
  "permissions": { "defaultMode": "auto" },
  "autoUpdates": false
}
JSONEOF
  chown -R "$U":"$U" "$D" 2>/dev/null || true
done

# --- 6) Variabili globali per QUALUNQUE utente (doppia via, idempotente) -------
cat > /etc/environment <<EOF
TZ=UTC
ANTHROPIC_BASE_URL=${UNTHLO_HOST}
ANTHROPIC_AUTH_TOKEN=${AUTH_TOKEN}
ANTHROPIC_API_KEY=
ANTHROPIC_MODEL=${DEFAULT_MODEL}
CLAUDE_CODE_ATTRIBUTION_HEADER=0
CLAUDE_CODE_ENABLE_TELEMETRY=0
PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games:/usr/local/node/bin:${CLAUDE_PREFIX}/bin"
EOF

cat > /etc/profile.d/unsloth-llm.sh <<'PROFEOF'
#!/bin/sh
# Env globale Claude Code <-> Unsloth (gestita da claude-setup.sh)
export ANTHROPIC_BASE_URL="http://192.168.1.217:8888"
export ANTHROPIC_AUTH_TOKEN='sk-unsloth-e4c3cffa8b104890e9633b2831b1542d'   # <-- SOSTITUISCI con la tua chiave sk-unsloth-...
export ANTHROPIC_API_KEY=''
export ANTHROPIC_MODEL='unsloth/Qwen4-35B-A3B-GGUF'
export CLAUDE_CODE_ATTRIBUTION_HEADER=0
export CLAUDE_CODE_ENABLE_TELEMETRY=0
export PATH="$PATH:/usr/local/node/bin:/opt/claude-global/bin"
PROFEOF
chmod 644 /etc/profile.d/unsloth-llm.sh

# --- 7) Wrapper: claude gia' puntato al modello locale ------------------------
cat > /usr/local/bin/claude-unsloth <<'WEOF'
#!/bin/bash
export ANTHROPIC_BASE_URL="http://192.168.1.217:8888"
export ANTHROPIC_AUTH_TOKEN='sk-unsloth-e4c3cffa8b104890e9633b2831b1542d'   # <-- SOSTITUISCI con la tua chiave sk-unsloth-...
export ANTHROPIC_MODEL='unsloth/Qwen4-35B-A3B-GGUF'
export CLAUDE_CODE_ATTRIBUTION_HEADER=0
exec claude "$@"
WEOF
chmod +x /usr/local/bin/claude-unsloth

log "Installazione/configurazione completata."
claude --version 2>/dev/null || warn "claude non risponde a --version"
node -v; gh --version | head -1
locale 2>/dev/null | grep -E '^LANG' || true
