#!/usr/bin/env bash
# Muestra la IP publica del servidor intermediario y la huella de su clave de host (ed25519), leida desde el plano de control de Azure.
# Se la entrega al administrador del servidor local para que verifique que el SSH al intermediario es el correcto (no se acepta a ciegas).
# Uso: ./huella-relay.sh --grupo <rg> [--despliegue main]
set -euo pipefail
AZ=${AZ:-az}; RG=""; DESPLIEGUE=main
while [ $# -gt 0 ]; do case "$1" in --grupo) RG=$2; shift 2 ;; --despliegue) DESPLIEGUE=$2; shift 2 ;; *) echo "Uso: ./huella-relay.sh --grupo <rg> [--despliegue main]"; exit 2 ;; esac; done
[ -n "$RG" ] || { echo "Uso: ./huella-relay.sh --grupo <rg> [--despliegue main]"; exit 2; }
salida() { $AZ deployment group show -g "$RG" -n "$DESPLIEGUE" --query "properties.outputs.$1.value" -o tsv; }
RELAY=$(salida nombreRelay); IP=$(salida ipPublicaRelay)
MSG=$($AZ vm run-command invoke -g "$RG" -n "$RELAY" --command-id RunShellScript \
  --scripts 'cloud-init status --wait >/dev/null 2>&1; test -x /usr/local/sbin/rp-registrar-clave && echo RELAY_LISTO; ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub' \
  --query 'value[0].message' -o tsv)
echo "$MSG" | grep -q RELAY_LISTO || { echo "ERROR: el relay aun no termino de configurarse (cloud-init). Espere unos minutos y repita." >&2; exit 1; }
HUELLA=$(echo "$MSG" | grep -m1 -o 'SHA256:[A-Za-z0-9+/]*')
cat <<EOF
IP publica del servidor intermediario: $IP      (se entrega a Guatemaltek y se abre en el firewall de salida, TCP 22)
Huella de su clave de host ed25519:    $HUELLA
Puerto del tunel en el intermediario:  127.0.0.1:$(salida puertoTunel)
EOF
