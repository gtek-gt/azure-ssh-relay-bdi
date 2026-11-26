#!/usr/bin/env bash
# Registra (o rota) una llave publica SSH en el servidor intermediario, desde un equipo con az.
#   --rol tunel : la llave que genera el servidor local (usuario `tunel`; solo puede abrir el puerto del tunel; solo desde la IP de salida de la red de origen)
#   --rol bdi   : la llave publica de BDI que entrega Guatemaltek (usuario `bdi`; solo puede alcanzar el puerto del tunel; solo desde las IP de BDI)
# Cada rol tiene UNA llave: registrar otra reemplaza la anterior (se guarda copia). Solo llaves PUBLICAS: nada secreto.
# Uso: ./registrar-clave.sh --grupo <rg> --rol tunel|bdi (--clave "<llave publica>" | --clave-archivo <archivo>) [--despliegue main]
set -euo pipefail
AZ=${AZ:-az}; RG=""; ROL=""; CLAVE=""; DESPLIEGUE=main
while [ $# -gt 0 ]; do
  case "$1" in
    --grupo) RG=$2; shift 2 ;; --rol) ROL=$2; shift 2 ;; --clave) CLAVE=$2; shift 2 ;;
    --clave-archivo) CLAVE=$(head -1 "$2"); shift 2 ;; --despliegue) DESPLIEGUE=$2; shift 2 ;;
    *) echo "Uso: ./registrar-clave.sh --grupo <rg> --rol tunel|bdi (--clave '<llave>' | --clave-archivo <f>)"; exit 2 ;;
  esac
done
[ -n "$RG" ] && [ -n "$CLAVE" ] && { [ "$ROL" = tunel ] || [ "$ROL" = bdi ]; } || { echo "Uso: ./registrar-clave.sh --grupo <rg> --rol tunel|bdi (--clave '<llave>' | --clave-archivo <f>)"; exit 2; }
TIPO=$(echo "$CLAVE" | awk '{print $1}'); DATO=$(echo "$CLAVE" | awk '{print $2}')
[[ "$TIPO" =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521))$ ]] && [[ "$DATO" =~ ^[A-Za-z0-9+/=]+$ ]] || { echo "ERROR: no parece una llave publica OpenSSH valida" >&2; exit 1; }
RELAY=$($AZ deployment group show -g "$RG" -n "$DESPLIEGUE" --query "properties.outputs.nombreRelay.value" -o tsv)
$AZ vm run-command invoke -g "$RG" -n "$RELAY" --command-id RunShellScript \
  --scripts "/usr/local/sbin/rp-registrar-clave $ROL '$TIPO $DATO'" --query 'value[0].message' -o tsv | sed -n '/^\[stdout\]/,/^\[stderr\]/p' | sed '1d;$d'
