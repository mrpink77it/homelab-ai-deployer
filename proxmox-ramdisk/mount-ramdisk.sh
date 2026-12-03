#!/bin/bash
mkdir -p /mnt/ramdisk/models /mnt/ramdisk/workspace
chmod 775 /mnt/ramdisk /mnt/ramdisk/models /mnt/ramdisk/workspace
chown -R 100000:100000 /mnt/ramdisk/workspace
chmod -R 775 /mnt/ramdisk/models
