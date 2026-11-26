#!/usr/bin/env bash
# Verificacion de SOLO LECTURA del servidor intermediario. No modifica nada ni imprime secretos.
# Uso: ./verificar.sh --grupo <rg> [--despliegue main]
set -euo pipefail
AZ=${AZ:-az}; RG=""; DESPLIEGUE=main
while [ $# -gt 0 ]; do case "$1" in --grupo) RG=$2; shift 2 ;; --despliegue) DESPLIEGUE=$2; shift 2 ;; *) echo "Uso: ./verificar.sh --grupo <rg> [--despliegue main]"; exit 2 ;; esac; done
[ -n "$RG" ] || { echo "Uso: ./verificar.sh --grupo <rg> [--despliegue main]"; exit 2; }
salida() { $AZ deployment group show -g "$RG" -n "$DESPLIEGUE" --query "properties.outputs.$1.value" -o tsv; }
RELAY=$(salida nombreRelay); PUERTO=$(salida puertoTunel); IP=$(salida ipPublicaRelay)
T=$(mktemp -d); chmod 700 "$T"; trap 'rm -rf "$T"' EXIT
cat > "$T/relay.sh" <<EOF
PUERTO=$PUERTO
echo "--- sistema"; . /etc/os-release; echo "\$PRETTY_NAME, \$(nproc) vCPU, \$(free -m | awk '/Mem:/{print \$2}') MB, disco \$(df -h / | awk 'NR==2{print \$2}')"
echo "--- sshd efectivo (usuarios de servicio)"
for u in tunel bdi; do echo "[\$u]"; sshd -T -C user=\$u,host=localhost,addr=127.0.0.1 | grep -Ei '^(allowtcpforwarding|permitlisten|permitopen|passwordauthentication|permitrootlogin) '; done
echo "--- cortafuegos del relay"; ufw status | head -4
echo "--- llaves registradas (huella y restriccion from=; no se muestran las llaves)"
for u in tunel bdi; do f=/home/\$u/.ssh/authorized_keys
  if [ -s \$f ]; then echo "\$u: \$(ssh-keygen -lf \$f | awk '{print \$2}' | tr '\n' ' ') \$(grep -o 'from="[^"]*"' \$f | head -1)"; else echo "\$u: SIN LLAVE REGISTRADA"; fi; done
echo "--- tunel inverso (127.0.0.1:\$PUERTO)"; if ss -ltn | grep -q " 127.0.0.1:\$PUERTO "; then echo "TUNEL ABIERTO"; else echo "TUNEL CERRADO (normal hasta que el servidor local lo abra)"; fi
if ss -ltn | grep -q " 127.0.0.1:\$PUERTO "; then
echo "--- PRELOGIN TDS a traves del tunel (llega hasta SQL Server)"
python3 - <<'PY'
import socket
hdr = bytes([0x12, 0x01, 0x00, 26, 0, 0, 1, 0]); pl = bytes([0, 0, 11, 0, 6, 1, 0, 17, 0, 1, 255]) + bytes(6) + bytes([0])
try:
    s = socket.create_connection(("127.0.0.1", $PUERTO), 10); s.settimeout(15); s.sendall(hdr + pl); r = s.recv(4096)
    print("respuesta tipo=%d bytes=%d -> %s" % (r[0], len(r), "OK" if r[0] == 4 else "INESPERADA"))
except Exception as e:
    print("SIN RESPUESTA: %s" % e)
PY
fi
echo "--- intentos de acceso rechazados (ultimos, solo cuenta)"; journalctl -u ssh --since '24 hours ago' --no-pager 2>/dev/null | grep -ciE 'invalid user|Permission denied|Connection closed by authenticating' | sed 's/^/ultimas 24 h: /'
EOF
echo "=================== RELAY ($RELAY, IP publica $IP)"
$AZ vm run-command invoke -g "$RG" -n "$RELAY" --command-id RunShellScript --scripts @"$T/relay.sh" --query 'value[0].message' -o tsv | sed -n '/^\[stdout\]/,/^\[stderr\]/p' | sed '1d;$d'
