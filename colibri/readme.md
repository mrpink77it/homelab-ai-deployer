COLIBRÌ: Motore minuscolo, modello immenso

Sito web Ultima pubblicazione

Sito web · Discord · Inglese · 简体中文 · 繁體中文 · Italiano · 日本語 · Bahasa Indonesia · Portoghese (Brasil) · Español · Francese · Deutsch · Русский

Motore minuscolo, modello immenso. Colibri gestisce modelli aperti molto grandi sul Macchina che hai già. Un modello di misto di esperti composto da centinaia di miliardi di parametri usa solo una piccola parte di sé stesso per ogni token, quindi Colibri mantiene quella parte nella RAM e legge il resto, gli esperti, dal disco quando il modello li chiede. Pure C, un file per ogni famiglia di modelli, nessuna GPU richiesta.

Tredici locomotive circolano oggi. Dieci sono per modelli linguistici: GLM-5.2/5.3 (che esegue anche Mistral-Large-4), GLM-5.3-Flash, Inkling, Kimi K3 (e K3.1 Pro), DeepSeek V4 Flash, DeepSeek V4.1 Flash, MiMo-V2.6 Flash (e Pro), Qwen3.8-Flash-Next (che esegue anche Qwen4-35B-A3B), Qwen3.6 (che esegue anche Qwen3-Coder, il modello denso Qwen3.8-27B, Flint, Muse Spark Open e LFM3-VL) e OLMoE. Uno disegna immagini: Qwen-Image-2.1. Due decisioni di risposta: Laya e GLiNER2.5-Decide, con un terzo modello decisionale, Clef, sul Qwen3.6 motore. I modelli linguistici si basano anche sui file GGUF già pubblicati, letti così come sono (GGUF), sulla CPU, su qualsiasi GPU tramite Vulkan e sulle schede NVIDIA tramite CUDA. Quale per la mia macchina



# Colibrì  Service (`colibri.sh`)

Script di installazione, configurazione e gestione completa per eseguire **[Colibrì](https://github.com/JustVugg/colibri)** come **servizio persistente `systemd`** su **Ubuntu** e **Debian**, sfruttando **tutte le GPU hardware disponibili (`0,1,...,n`) tramite backend Vulkan**.

---

## Caratteristiche principali

- **Setup completo di driver, librerie e tool:** installa automaticamente compilatori (`build-essential`, `cmake`, `ninja-build`), Python 3, `git`, `pciutils` e lo stack completo Vulkan (`mesa-vulkan-drivers`, `libvulkan1`, `libvulkan-dev`, `vulkan-tools`, `vulkan-validationlayers`, `glslc`/`libshaderc-dev`).
- **Rilevamento dinamico Multi-GPU (`0,1,...,n`):** scansiona i dispositivi Vulkan tramite `vulkaninfo` (con fallback su `lspci`), esclude i renderer software (`llvmpipe`, `lavapipe`, `swiftshader`) e assegna al servizio l'elenco indicizzato `0,1,...,n`.
- **Servizio `systemd` persistente:** crea `/etc/systemd/system/colibri.service`, il file di configurazione `/etc/default/colibri` e il wrapper `/usr/local/bin/colibri-service-runner`, abilitando il riavvio automatico al boot e in caso di crash.
- **Gestione :** supporto per riconfigurazione modello (`--reconfigure`), aggiornamento motore (`update`), diagnostica (`diagnose`), ispezione hardware (`devices`), simulazione (`--simulate`), debug (`debug`) e rimozione pulita (`remove`).

---

## Requisiti di sistema

- **Sistema operativo:** Ubuntu (22.04 / 24.04+) o Debian (12+)
- **Privilegi:** accesso `root` o `sudo` (non richiesto in modalità `--simulate`)
- **Hardware:** una o più GPU compatibili con Vulkan (AMD, NVIDIA, Intel) e connessione Internet per il download dei pacchetti e del repository Colibrì

---

## Installazione rapida

1. Scarica o copia `colibri.sh` sulla macchina Ubuntu/Debian e rendilo eseguibile:

```bash
chmod +x colibri.sh
```

2. Avvia l'installazione completa:

```bash
sudo ./colibri.sh install
```

Durante l'esecuzione lo script:
1. Verifica la distribuzione Ubuntu/Debian.
2. Configura il locale di sistema su **UTF-8**.
3. Installa dipendenze di compilazione, runtime Python e librerie/driver **Vulkan**.
4. Clona il repository `https://github.com/JustVugg/colibri.git` in `/opt/colibri`.
5. Rileva automaticamente tutte le GPU Vulkan disponibili nel formato `0,1,...,n`.
6. Richiede (o accetta via flag) il modello da caricare, la directory dei modelli e la porta di ascolto.
7. Genera e avvia `colibri.service`.

---

## Comandi disponibili

| Comando | Alias | Descrizione |
| :--- | :--- | :--- |
| `install` | *(default)* | Installa dipendenze, stack Vulkan, imposta UTF-8, clona Colibrì, rileva GPU (`0,1,...,n`) e crea/avvia il servizio `systemd`. |
| `--reconfigure` | `reconfigure` | Riconfigura modello, directory modelli, porta e lista GPU (`0,1,...,n`) senza reinstallare i pacchetti APT; riavvia il servizio. |
| `update` | — | Aggiorna il repository Colibrì (`git pull`), verifica la build Vulkan, riallinea le GPU e riavvia il servizio. |
| `devices` | `hw` | Mostra dettagli hardware completi (CPU, RAM, dischi/NVMe, PCI GPU, `vulkaninfo --summary` e lista `0,1,...,n`). |
| `diagnose` | `doctor` | Esegue un check completo di UTF-8, binari installati, GPU Vulkan, file di configurazione, stato `systemd` e ultimi 25 log. |
| `debug` | — | Attiva il tracing verbose (`set -x`), esegue la diagnostica completa e apre lo stream dei log live (`journalctl -f`). |
| `remove` | `uninstall` | Ferma e disabilita `colibri.service`, elimina unit file, wrapper e configurazione (chiede conferma per repo e modelli). |
| `help` | `-h`, `--help` | Mostra la guida ai comandi e alle opzioni disponibili. |

---

## Opzioni aggiuntive

| Opzione | Descrizione |
| :--- | :--- |
| `--simulate` / `--dry-run` | Simula tutti i comandi senza apportare modifiche al sistema. |
| `--debug` | Abilita l'output di debug dettagliato durante qualsiasi comando. |
| `--model <ID_O_PATH>` | Imposta direttamente l'ID o il percorso del modello senza prompt interattivo. |
| `--model-dir <DIR>` | Specifica la directory in cui salvare/leggere i modelli (default: `/var/lib/colibri/models`). |
| `--port <PORTA>` | Specifica la porta HTTP del servizio (default: `8080`). |

---

## Esempi d'uso

### Riconfigurare il modello dopo l'installazione
```bash
sudo ./colibri.sh --reconfigure
```
Oppure in modalità non interattiva passando direttamente il modello e la porta:
```bash
sudo ./colibri.sh --reconfigure --model qwen3-coder-30b-a3b --port 8080
```

### Simulare l'installazione senza modificare il sistema
```bash
./colibri.sh install --simulate
```

### Verificare le GPU Vulkan rilevate (`0,1,...,n`) e l'hardware
```bash
sudo ./colibri.sh devices
```

### Eseguire diagnostica o debug in tempo reale
```bash
sudo ./colibri.sh diagnose
sudo ./colibri.sh debug
```

### Aggiornare il motore Colibrì
```bash
sudo ./colibri.sh update
```

### Rimuovere completamente il servizio
```bash
sudo ./colibri.sh remove
```

---

## File e percorsi generati sul sistema

| Percorso | Ruolo |
| :--- | :--- |
| `/opt/colibri` | Directory di installazione del repository Colibrì (`COLIBRI_INSTALL_DIR`). |
| `/var/lib/colibri/models` | Directory predefinita per i modelli (`COLIBRI_MODEL_DIR`). |
| `/etc/default/colibri` | File delle variabili d'ambiente del servizio (`COLIBRI_GPU_LIST`, `COLIBRI_MODEL`, `COLIBRI_PORT`, `LANG`, ecc.). |
| `/usr/local/bin/colibri-service-runner` | Wrapper di avvio invocato da `systemd` che esporta `COLIBRI_VULKAN_GPUS`, `VK_VISIBLE_DEVICES` e `GGML_VK_VISIBLE_DEVICES`. |
| `/etc/systemd/system/colibri.service` | Unit file `systemd` con `Restart=always` e avvio automatico al boot (`multi-user.target`). |

---

## Variabili d'ambiente personalizzabili

Prima di eseguire `colibri.sh` è possibile sovrascrivere i valori predefiniti tramite variabili d'ambiente:

```bash
export COLIBRI_INSTALL_DIR="/opt/colibri"
export COLIBRI_MODEL_DIR="/var/lib/colibri/models"
export COLIBRI_USER="root"
export COLIBRI_HOST="127.0.0.1"
export COLIBRI_PORT="8080"
```
