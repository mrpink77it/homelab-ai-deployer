#!/usr/bin/env bash
set -euo pipefail

log()  { printf '[INFO] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
err()  { printf '[ERRORE] %s\n' "$*" >&2; exit 1; }

ensure_prereqs() {
    local pkgs=()
    command -v curl >/dev/null 2>&1 || pkgs+=(curl)
    command -v jq >/dev/null 2>&1   || pkgs+=(jq)
    command -v ca-certificates >/dev/null 2>&1 || pkgs+=(ca-certificates)

    if [ "${#pkgs[@]}" -gt 0 ]; then
        log "Installazione prerequisiti: ${pkgs[*]}"
        if [ "$(id -u)" -eq 0 ]; then
            apt-get update -qq && apt-get install -y -qq "${pkgs[@]}"
        elif command -v sudo >/dev/null 2>&1; then
            sudo apt-get update -qq && sudo apt-get install -y -qq "${pkgs[@]}"
        else
            err "Servono i privilegi di root o sudo per installare: ${pkgs[*]}"
        fi
    fi
}

install_claude_code() {
    if command -v claude >/dev/null 2>&1; then
        log "Claude Code già presente: $(claude --version 2>/dev/null || echo 'versione non rilevata')"
        return 0
    fi

    log "Installazione nativa di Claude Code..."
    curl -fsSL https://claude.ai/install.sh | bash

    export PATH="$HOME/.local/bin:$PATH"
    if ! command -v claude >/dev/null 2>&1; then
        err "Binario 'claude' non trovato in PATH dopo l'installazione. Controlla $HOME/.local/bin."
    fi
    log "Installazione completata: $(claude --version 2>/dev/null || true)"
}

prompt_config() {
    BASE_URL="${CLAUDE_BASE_URL:-}"
    API_KEY="${CLAUDE_API_KEY:-}"
    MODEL_NAME="${CLAUDE_MODEL:-}"

    if [ -z "$BASE_URL" ]; then
        printf "Endpoint base (es. https://api.tuo-gateway.tld, invio per default Anthropic): "
        read -r BASE_URL
    fi

    # Rimuove eventuale slash finale e avvisa se termina con /v1
    BASE_URL="${BASE_URL%/}"
    if [[ "$BASE_URL" == */v1 ]]; then
        warn "Hai inserito '/v1' in fondo a BASE_URL: l'SDK Anthropic aggiunge '/v1/messages' automaticamente."
    fi

    if [ -z "$API_KEY" ]; then
        printf "API Key / Token: "
        stty -echo
        read -r API_KEY
        stty echo
        printf "\n"
    fi

    if [ -z "$MODEL_NAME" ]; then
        printf "Modello di default (opzionale, invio per lasciare predefinito): "
        read -r MODEL_NAME
    fi
}

write_settings() {
    local claude_dir="$HOME/.claude"
    local settings_file="$claude_dir/settings.json"
    mkdir -p "$claude_dir"
    chmod 700 "$claude_dir"

    if [ ! -f "$settings_file" ]; then
        printf '{}\n' > "$settings_file"
    fi

    local tmp_file
    tmp_file="$(mktemp)"

    jq --arg base_url "$BASE_URL" \
       --arg api_key "$API_KEY" \
       --arg model "$MODEL_NAME" '
      .env = (.env // {}) |
      if ($base_url | length) > 0 then
        .env.ANTHROPIC_BASE_URL = $base_url
      else
        del(.env.ANTHROPIC_BASE_URL)
      end |
      if ($api_key | length) > 0 then
        .env.ANTHROPIC_API_KEY = $api_key
      else
        .
      end |
      if ($model | length) > 0 then
        .env.ANTHROPIC_MODEL = $model
      else
        .
      end
    ' "$settings_file" > "$tmp_file"

    mv "$tmp_file" "$settings_file"
    chmod 600 "$settings_file"
    log "Configurazione salvata in $settings_file (permessi 600)."
}

ensure_path_in_bashrc() {
    local bashrc="$HOME/.bashrc"
    local line='export PATH="$HOME/.local/bin:$PATH"'
    if [ -f "$bashrc" ] && ! grep -Fq "$line" "$bashrc"; then
        printf '\n# Claude Code CLI\n%s\n' "$line" >> "$bashrc"
        log "Aggiunto ~/.local/bin al PATH in $bashrc."
    fi
}

main() {
    ensure_prereqs
    install_claude_code
    prompt_config
    write_settings
    ensure_path_in_bashrc
    log "Pronto. Avvia una sessione con 'claude' o testa con 'claude -p \"rispondi solo ok\"'."
}

main "$@"
