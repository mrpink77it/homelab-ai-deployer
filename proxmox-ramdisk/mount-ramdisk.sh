# Sull'Host Proxmox
mkdir -p /mnt/ramdisk/models /mnt/ramdisk/workspace
chmod 775 /mnt/ramdisk /mnt/ramdisk/models /mnt/ramdisk/workspace

# Se usi container LXC unprivileged (offset UID 100000), assegna ownership adeguata (es. 100000:100000)
# oppure crea un gruppo condiviso tra host e container
chown -R 100000:100000 /mnt/ramdisk/workspace
chmod -R 775 /mnt/ramdisk/models