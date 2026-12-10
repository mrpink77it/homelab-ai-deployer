#!/usr/bin/env bash
set -euo pipefail

log()  { printf '[INFO] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
err()  { printf '[ERRORE] %s\n' "$*" >&2; return 1 2>/dev/null || exit 1; }

ensure_prereqs() {
    local pkgs=()
    command -v curl >/dev/null 2>&1 || pkgs+=(curl)
    command -v jq >/dev/null 2>&1   || pkgs+=(jq)
    dpkg -s ca-certificates >/dev/null 2>&1 || pkgs+=(ca-certificates)

    if [ "${#pkgs[@]}" -gt 0 ]; then
        log "Installazione prerequisiti: ${pkgs[*]}"
        if [ "$(id -u)" -eq 0 ]; then
            apt-get update -qq && apt-get install -y -qq "${pkgs[@]}"
        elif command -v sudo >/dev/null 2>&1; then
            sudo apt-get update -qq && sudo apt-get install -y -qq "${pkgs[@]}"
        else
            err "Servono privilegi di root o sudo per installare: ${pkgs[*]}"
        fi
    fi
}

install_claude_code() {
    export PATH="$HOME/.local/bin:$PATH"

    if ! command -v claude >/dev/null 2>&1 && [ ! -x "$HOME/.local/bin/claude" ]; then
        log "Installazione nativa di Claude Code..."
        curl -fsSL https://claude.ai/install.sh | bash
    fi

    if [ ! -x "$HOME/.local/bin/claude" ] && ! command -v claude >/dev/null 2>&1; then
        err "Binario 'claude' non trovato in $HOME/.local/bin dopo l'installazione."
    fi

    # Symlink globale se eseguito come root (utile per container LXC e sessioni non-login)
    if [ "$(id -u)" -eq 0 ] && [ -x "$HOME/.local/bin/claude" ]; then
        ln -sf "$HOME/.local/bin/claude" /usr/local/bin/claude
    fi

    log "Claude Code pronto: $(claude --version 2>/dev/null || echo 'installato')"
}

prompt_config() {
    BASE_URL="${CLAUDE_BASE_URL:-}"
    API_KEY="${CLAUDE_API_KEY:-}"
    MODEL_NAME="${CLAUDE_MODEL:-}"

    if [ -z "$BASE_URL" ]; then
        printf "Endpoint base (es. https://api.tuo-gateway.tld, invio per default Anthropic): "
        read -r BASE_URL
    fi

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

    [ -f "$settings_file" ] || printf '{}\n' > "$settings_file"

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

configure_and_reload_bashrc() {
    local bashrc="$HOME/.bashrc"
    local path_line='export PATH="$HOME/.local/bin:$PATH"'

    touch "$bashrc"
    if ! grep -Fq '.local/bin' "$bashrc"; then
        printf '\n# Claude Code CLI\n%s\n' "$path_line" >> "$bashrc"
        log "Aggiunto ~/.local/bin a $bashrc."
    fi

    export PATH="$HOME/.local/bin:$PATH"
    hash -r 2>/dev/null || true

    # Ricarica .bashrc nella shell corrente se lo script è stato avviato con 'source'
    if [[ "${BASH_SOURCE[0]}" != "${0}" ]]; then
        # shellcheck disable=SC1090
        source "$bashrc"
        log "File $bashrc ricaricato nella sessione corrente."
    else
        warn "Per aggiornare subito la shell corrente senza riaprire il terminale, esegui: source ~/.bashrc"
    fi
}

main() {
    ensure_prereqs
    install_claude_code
    prompt_config
    write_settings
    configure_and_reload_bashrc
    log "Test rapido: $(claude --version)"
}

main "$@"
