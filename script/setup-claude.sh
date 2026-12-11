#!/usr/bin/env bash
# =============================================================================
# Claude Code installer - local llm - Debian > 11 - Ubuntu > 22
# =============================================================================
set -u
UNTHLO_HOST="http://HOST:PORT"
AUTH_TOKEN='YOUR API KEY'
DEFAULT_MODEL='YOUR MODEL' ## ES: 'unsloth/Qwen4-35B-A3B-GGUF'
NODE_VER="v22.24.0"; NODE_BASE="/usr/local/node-${NODE_VER}-linux-x64"
CLAUDE_PREFIX="/opt/claude-global"
LOCALE_IT="it_IT.UTF-8"; TZ_TZDATA="Europe/Rome"; KEYMAP="it" #SET YOUR LOCALES DEFAULT
export DEBIAN_FRONTEND=noninteractive
log(){ echo "[install-claude-unsloth] $*"; }
warn(){ echo "[install-claude-unsloth] WARN: $*" >&2; }
[ "$(id -u)" = "0" ] || { echo "Esegui come root: sudo bash $0" >&2; exit 1; }
APT_PKGS=(git gh curl wget build-essential mc btop sshpass locales ca-certificates)
MODE="all"
while [ $# -gt 0 ]; do case "$1" in --only) MODE="$2"; shift 2 ;; *) warn "opzione ignorata: $1" ;; esac; done

# --- 1) Dipendenze di base ----------------------------------------------------
apt-get update -qq
if [ "$MODE" = all ] || [ "$MODE" = packages ]; then apt-get install -y --no-install-recommends "${APT_PKGS[@]}"; fi

# --- 2) Node.js ufficiale (>=22; tarball, nessuna dipendenza native) -----------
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

# --- 4) Locale it_IT.UTF-8 + tastiera console italiana (LXC: vconsole; host GUI: XKB)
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

# --- 5) Variabili globali per QUALUNQUE utente (login shell, SSH, cron/systemd) --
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
# Env globale Claude Code <-> Unsloth (gestita da install-claude-unsloth.sh)
export ANTHROPIC_BASE_URL="__TOKEN_HOST__"
export ANTHROPIC_AUTH_TOKEN='__TOKEN__'
export ANTHROPIC_API_KEY=''
export ANTHROPIC_MODEL='__MODEL__'
export CLAUDE_CODE_ATTRIBUTION_HEADER=0
export CLAUDE_CODE_ENABLE_TELEMETRY=0
export PATH="$PATH:/usr/local/node/bin:/opt/claude-global/bin"
PROFEOF
chmod 644 /etc/profile.d/unsloth-llm.sh

# --- 6) settings.json di Claude Code per ogni utente reale ---------------------
for U in root $(getent passwd | cut -d: -f1); do
  [ "$U" = "nobody" ] && continue
  H=$(getent home "$U" | cut -d: -f1); [ -z "$H" ] && continue
  D="$H/.claude"; mkdir -p "$D" 2>/dev/null || continue
  if [ ! -s "$D/settings.json" ]; then
    cat > "$D/settings.json" <<JSONEOF
{
  "env": {
    "ANTHROPIC_BASE_URL": "${UNTHLO_HOST}",
    "ANTHROPIC_AUTH_TOKEN": "${AUTH_TOKEN}",
    "ANTHROPIC_API_KEY": "",
    "ANTHROPIC_MODEL": "${DEFAULT_MODEL}",
    "CLAUDE_CODE_ATTRIBUTION_HEADER": "0",
    "CLAUDE_CODE_ENABLE_TELEMETRY": "0"
  }
}
JSONEOF
    chown -R "$U":"$U" "$D" 2>/dev/null || true
  fi
done

# --- 7) Wrapper: claude gia' puntato al modello locale -------------------------
cat > /usr/local/bin/unsloth-claude <<'WEOF'
#!/bin/bash
export ANTHROPIC_BASE_URL="__TOKEN_HOST__"
export ANTHROPIC_AUTH_TOKEN='__TOKEN__'
export ANTHROPIC_MODEL='__MODEL__'
export CLAUDE_CODE_ATTRIBUTION_HEADER=0
exec claude "$@"
WEOF
chmod +x /usr/local/bin/unsloth-claude

log "Installazione/configurazione completata."
claude --version 2>/dev/null || warn "claude non risponde a --version"
node -v; gh --version | head -1
locale 2>/dev/null | grep -E '^LANG' || true
