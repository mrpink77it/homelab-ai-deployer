1. Assetto e settaggi del RAM disk (/mnt/ramdisk)
Il RAM disk (tmpfs) da 32 GB sull'host Proxmox ospita due aree distinte: /mnt/ramdisk/models per il working set di modelli attivi e /mnt/ramdisk/workspace per i file di progetto su cui lavora hermes-agent. Poiché tmpfs alloca memoria fisica in base ai dati effettivamente scritti, conviene mantenere un margine libero di sicurezza sull'host per non saturare la RAM fisica e non attivare l'OOM killer.

Dimensionamento e soglie: Mantieni su /mnt/ramdisk/models solo 2–3 modelli prioritari (es. Qwen2.5-Coder-14B, Devstral-Small-2-24B e bge-m3) e su /mnt/ramdisk/workspace solo i repository o le directory di build attive.

Permessi e mappatura UID/GID (LXC): Se i container unsloth e hermes-agent sono unprivileged, allinea i permessi di /mnt/ramdisk/workspace all'offset UID del container (tipicamente 100000:100000) oppure usa un gruppo condiviso, lasciando in sola lettura (ro=1) /mnt/ramdisk/models sul container dell'agente se non deve modificare i pesi.

Swap e pressione memoria: Imposta swap: 0 nella configurazione dei container LXC per evitare che i buffer finiscano su disco e mantieni sotto controllo vm.swappiness sull'host Proxmox.

Volatilità e rischio perdita dati su /mnt/ramdisk
Tutto ciò che si trova in /mnt/ramdisk risiede esclusivamente in RAM e viene perso al riavvio dell'host o allo smontaggio del tmpfs. Configura sempre una sincronizzazione periodica o su evento (ad esempio tramite systemd timer, cron o hook Git) verso uno storage persistente su Proxmox prima di chiudere o riavviare l'ambiente.

2. Configurazione operativa su Proxmox e container LXC
Per applicare o verificare i settaggi sul nodo Proxmox e sui due container:

Prepara le directory sull'host: Crea /mnt/ramdisk/models e /mnt/ramdisk/workspace e applica i permessi coerenti con i container LXC (100000:100000 per container non privilegiati).

Verifica: Controlla con ls -ld /mnt/ramdisk/models /mnt/ramdisk/workspace che proprietario, gruppo e permessi corrispondano agli UID mappati nel container.

Aggiungi i bind-mount nei file .conf LXC: In /etc/pve/lxc/<CTID_UNSLOTH>.conf monta /mnt/ramdisk/models, e in /etc/pve/lxc/<CTID_HERMES>.conf monta /mnt/ramdisk/workspace in lettura/scrittura e /mnt/ramdisk/models con ro=1.

Verifica: Riavvia o ricarica i container e verifica dall'interno di ciascun LXC con df -h /mnt/ramdisk e mount | grep ramdisk che i punti di mount siano visibili con i flag previsti.

Imposta swap: 0 e verifica la memoria: Nei file di configurazione LXC imposta swap: 0 e controlla la memoria libera sull'host.

Verifica: Esegui free -h sull'host Proxmox per confermare che la somma tra RAM usata dal sistema/LXC e i file presenti su /mnt/ramdisk lasci margine libero sufficiente.

1. Crea l'unità systemd e copia lo scriptMetti lo script in una posizione fissa su disco persistente (ad esempio /usr/local/sbin/mount-ramdisk.sh, non su /mnt/ramdisk perché verrebbe cancellato al riavvio) e crea /etc/systemd/system/ramdisk-init.service:Ini, TOML[Unit]
Description=Inizializza sottodirectory e permessi su /mnt/ramdisk
After=mnt-ramdisk.mount
RequiresMountsFor=/mnt/ramdisk

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/mount-ramdisk.sh

[Install]
WantedBy=multi-user.target
2. Procedura di attivazione e verifica1.Installa lo script su storage persistente:2 min.Copia mount-ramdisk.sh in /usr/local/sbin/mount-ramdisk.sh e rendilo eseguibile.Verification: ls -l /usr/local/sbin/mount-ramdisk.sh mostra il permesso di esecuzione (-rwxr-xr-x).2.Crea e abilita ramdisk-init.service:2 min.Salva la unit in /etc/systemd/system/ramdisk-init.service, ricarica systemd e abilita il servizio.Verification: systemctl is-enabled ramdisk-init.service restituisce enabled.3.Testa l'esecuzione del servizio:2 min.Avvia manualmente il servizio con systemctl start ramdisk-init.service e controlla lo stato e i permessi delle cartelle.Verification: systemctl status ramdisk-init.service riporta active (exited) e ls -ld /mnt/ramdisk/models /mnt/ramdisk/workspace mostra i permessi attesi.4.Verifica l'ordine al riavvio:3 min.Controlla i log di boot con journalctl -u mnt-ramdisk.mount -u ramdisk-init.service -b per confermare che il mount avvenga prima dello script.Verification: Nell'output del log, mnt-ramdisk.mount risulta attivato prima dell'avvio di ramdisk-init.service.
