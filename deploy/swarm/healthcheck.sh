#!/bin/bash
set -eu
# Same check as Todolino (plain bash, no curl needed). Abweichung: lab-hub serves /health and /ready.
for path in health ready; do
  exec 3<>/dev/tcp/127.0.0.1/8080
  printf 'GET /%s HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' "$path" >&3
  IFS= read -r status <&3
  exec 3>&-
  [[ "$status" == *' 200 '* ]]
done
