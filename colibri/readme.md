# Colibrì Service & Environment Manager (`colibri.sh`)

Script di configurazione e gestione del servizio persistente `systemd` (`colibri.service`) e delle variabili d'ambiente per **[Colibrì](https://github.com/JustVugg/colibri)** su **Ubuntu** e **Debian**.


## Requisiti di sistema

- **Sistema operativo:** Ubuntu o Debian (es. Debian 12/13, Ubuntu 22.04/24.04+)
- **Privilegi:** accesso `root` o `sudo` per le operazioni che modificano sistema, locale, file di configurazione o `systemd` (non richiesto in modalità `--simulate`)
- **Hardware e prerequisiti:** GPU compatibili con Vulkan (AMD, NVIDIA, Intel) con stack Vulkan installato, repository Colibrì (es. in `/opt/colibri`) e modelli preparati manualmente

---

## Configurazione rapida

1. Rendi eseguibile `colibri.sh`:

```bash
chmod +x colibri.sh
```

2. Dopo aver preparato repository, modello (es. `/root/colibri-models/flint-q3`) e motore compilato (es. `make -C /opt/colibri/c qwen36`), imposta variabili, locale `en_US.UTF-8`, GPU Vulkan e servizio `systemd`:

```bash
sudo ./colibri.sh install --model /root/colibri-models/flint-q3 --port 8080 --start
```

Durante l'esecuzione lo script richiede (se non passati via flag in sessione interattiva) il percorso del modello, la directory base dei modelli e la porta del server.
Scrive `/etc/default/colibri`, `/usr/local/bin/colibri-service-runner` e `/etc/systemd/system/colibri.service`, abilita l'unità e, se indicato `--start`, avvia/riavvia `colibri.service`.

---

## Comandi disponibili

| Comando | Alias | Descrizione |
| :--- | :--- | :--- |
| `install` | *(default)* | Imposta esclusivamente `en_US.UTF-8`, rileva le GPU Vulkan (`0,1,...,n`) e scrive `/etc/default/colibri`, wrapper e `colibri.service` (lo avvia solo con `--start`). |
| `--reconfigure` | `reconfigure` | Aggiorna variabili d'ambiente, modello, directory modelli, porta e lista GPU Vulkan (`0,1,...,n`). |
| `devices` | `hw` | Mostra dettagli hardware completi (CPU, RAM, dischi/NVMe, PCI GPU, `vulkaninfo --summary` e lista `0,1,...,n`). |
| `diagnose` | `doctor` | Esegue un check di `en_US.UTF-8`, GPU Vulkan, variabili/file di configurazione, stato `systemd` e ultimi 20 log di `journalctl`. |
| `remove` | `uninstall` | Ferma e disabilita `colibri.service`, rimuove unit file, wrapper e `/etc/default/colibri`. |
| `help` | `-h`, `--help` | Mostra la guida ai comandi e alle opzioni disponibili. |

---

## Opzioni aggiuntive

| Opzione | Descrizione |
| :--- | :--- |
| `--simulate` / `--dry-run` | Simula i comandi senza apportare modifiche al sistema. |
| `--debug` | Abilita l'output di debug dettagliato (`set -x` e log di esecuzione) durante qualsiasi comando. |
| `--model <DIR>` | Imposta direttamente il percorso della directory del modello (es. `/root/colibri-models/flint-q3`). |
| `--model-dir <DIR>` | Specifica la directory base dei modelli (default: `/root/colibri-models`). |
| `--port <PORTA>` | Specifica la porta del server (default: `8080`). |
| `--start` | Avvia o riavvia `colibri.service` subito dopo aver scritto la configurazione. |

---

## Esempi d'uso

### Compilare il motore richiesto e configurare/avviare il servizio
```bash
make -C /opt/colibri/c qwen36
sudo ./colibri.sh --reconfigure --model /root/colibri-models/flint-q3 --port 8080 --start
```

### Simulare la configurazione senza modificare il sistema
```bash
./colibri.sh install --simulate
```

### Verificare le GPU Vulkan rilevate (`0,1,...,n`) e l'hardware
```bash
sudo ./colibri.sh devices
```

### Eseguire diagnostica
```bash
sudo ./colibri.sh diagnose
```

### Rimuovere servizio e configurazione
```bash
sudo ./colibri.sh remove
```

---

## File e percorsi generati sul sistema

| Percorso | Ruolo |
| :--- | :--- |
| `/opt/colibri` | Directory del repository Colibrì (`COLIBRI_INSTALL_DIR`). |
| `/root/colibri-models` | Directory base predefinita dei modelli (`COLIBRI_MODEL_DIR`). |
| `/etc/default/colibri` | File delle variabili d'ambiente caricato da `systemd` e dal runner (`COLIBRI_GPU_LIST`, `COLIBRI_MODEL`, `COLI_MODEL`, `COLIBRI_PORT`, `LANG`, `LC_ALL`, ecc.). |
| `/usr/local/bin/colibri-service-runner` | Wrapper eseguito da `ExecStart` che applica `en_US.UTF-8`, esporta le variabili Vulkan (`COLIBRI_VULKAN_GPUS`, `VK_VISIBLE_DEVICES`, `GGML_VK_VISIBLE_DEVICES`, `GGML_VULKAN_DEVICE`) e avvia `python3 c/coli serve` (o `./start-here.sh`). |
| `/etc/systemd/system/colibri.service` | Unit file `systemd` con `Restart=always` e avvio automatico al boot (`multi-user.target`). |

---

## Variabili d'ambiente personalizzabili

Prima di eseguire `colibri.sh` è possibile sovrascrivere i valori predefiniti tramite variabili d'ambiente:

```bash
export COLIBRI_INSTALL_DIR="/opt/colibri"
export COLIBRI_MODEL_DIR="/root/colibri-models"
export COLIBRI_USER="root"
export COLIBRI_HOST="127.0.0.1"
export COLIBRI_PORT="8080"
```
