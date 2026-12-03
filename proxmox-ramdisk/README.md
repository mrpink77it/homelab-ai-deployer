# Proxmox AI Workstation RAMDisk

Questa configurazione crea e gestisce un **RAM disk (`tmpfs`) su `/mnt/ramdisk`** sull'host Proxmox VE per accelerare il caricamento dei modelli AI e le operazioni di lettura/scrittura sui file di progetto nei container LXC (come **Unsloth Studio** e agenti/workspace dedicati), senza alterare in modo permanente la configurazione standard di Unsloth per altri utenti o sessioni[cite: 4].

---

## A cosa serve questa configurazione

* **Caricamento rapido dei modelli:** Copiando in `/mnt/ramdisk/models` solo il *working set* di modelli attivi (anziché tutti i modelli presenti sullo storage persistente), si riducono i tempi di caricamento dei pesi in memoria/VRAM e si evita di saturare la RAM fisica dell'host[cite: 4].
* **Lavoro a bassa latenza sui progetti:** La directory `/mnt/ramdisk/workspace` offre letture e scritture rapide in memoria per codice, build e file temporanei di lavoro, riducendo l'I/O su disco durante le sessioni attive[cite: 4].
* **Convivenza con Hugging Face e altri utenti:** Unsloth mantiene la propria cache persistente su disco e la configurazione originale non viene sovrascritta in modo definitivo; al riavvio dell'host viene ripristinata la configurazione iniziale[cite: 4].
* **Stima risorse e controllo operativo:** L'orchestratore web permette di raggruppare i modelli per ruolo, stimare l'impatto su `/mnt/ramdisk` e sulla VRAM GPU, creare backup rotativi della configurazione (ultimi 10) e applicare temporaneamente i percorsi su RAM disk.

---

## Contenuto dei file nella cartella

| File | Ruolo |
| :--- | :--- |
| `fstab` | Definisce il mount `tmpfs` per `/mnt/ramdisk` sull'host Proxmox all'avvio. |
| `mount-ramdisk.sh` | Crea le sottodirectory `/mnt/ramdisk/models` e `/mnt/ramdisk/workspace` e imposta permessi/ownership (incluso l'offset UID per container LXC *unprivileged*). |
| `ramdisk-init.service` | Unità `systemd` che esegue `mount-ramdisk.sh` dopo il mount di `/mnt/ramdisk`. |
| `container_bind.txt` | Note/parametri di riferimento per i `bind-mount` (`mp0`/`mp1`) nei file `.conf` dei container LXC. |
| `sync.sh` | Script di sincronizzazione per salvare su storage persistente i dati di lavoro presenti in `/mnt/ramdisk`. |
| `install-ramdisk-orchestrator.sh` | Installer che configura l'interfaccia web su `systemd` (porta `8192` o prima disponibile), l'autenticazione a token, la gestione backup (max 10) e il ripristino della configurazione originale al riavvio. |

---

## Avvertenze importanti

* **Volatilità della RAM:** Tutto ciò che risiede su `/mnt/ramdisk` è in memoria volatile e va perso allo smontaggio o al riavvio del nodo se non sincronizzato su storage persistente[cite: 4].
* **Margine di memoria:** Non saturare tutta la RAM fisica dell'host con il `tmpfs`; lascia sempre margine libero per il sistema operativo Proxmox, i container LXC e l'eventuale offload/cache[cite: 4].
* **Ripristino al riavvio:** Il servizio di ripristino riporta la configurazione di Unsloth allo stato originale al boot, così l'uso su RAM disk resta attivabile su richiesta tramite il pulsante **Start** dell'interfaccia web.

# NON UTILIZZARE MAI QUESTA OPZIONE SE NON HAI UN UPS CHE TI PERMETTA DI SOPRAVVIVERE ALLA MORTE DELLA RETE ELETTRICA IN MODO INDEFINITO O SE NON HAI UNA PROCEDURA CHE INTERVENGA PER FERMARE L'AGENTE, ESEGUIRE IL SYNC DEL LAVORO E SPEGNERE L'HOST PROXMOX! UOMO AVVISATO MEZZO SALVATO :)
