#!/bin/bash

for id in $(pct list | awk 'NR>1 {print $1}'); do
  echo -n "CT $id ($(pct config $id | awk -F': ' '/^hostname:/ {print $2}')): "
  pct exec $id -- hostname -I 2>/dev/null || echo "spento o non raggiungibile"
done
