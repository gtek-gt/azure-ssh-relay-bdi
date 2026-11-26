# Servidor intermediario SSH para BDI en Azure

Plantilla de Azure (Bicep) que crea el servidor intermediario de la replicación de SQL Server hacia BDI: una máquina virtual Ubuntu Server 22.04 LTS con IP pública estática y un grupo de seguridad de red (NSG).

```
 BDI (11 IP) ──SSH :22──►┌──────────────────────────────────┐◄──SSH :22── Servidor local
 usuario bdi             │      SERVIDOR INTERMEDIARIO      │             usuario tunel
                         │  127.0.0.1:11433  (solo loopback)│
                         └──────────────────────────────────┘
```

Este repositorio crea únicamente la máquina virtual de Azure. La pasarela y el túnel del servidor local se configuran en su infraestructura, según el documento técnico.

## Qué crea

| Elemento | Detalle |
|---|---|
| Máquina virtual | Ubuntu Server 22.04 LTS, 2 vCPU, 4 GB, disco de 30 GB, Trusted Launch |
| IP pública | Estática, SKU Standard |
| NSG | Entrada TCP 22 desde las 11 IP de BDI y desde la IP pública de salida de su red; todo lo demás denegado |
| Acceso SSH | Solo con llaves, sin contraseñas ni `root`. Usuarios: el administrador, `bdi` y `tunel` |
| Usuarios `bdi` y `tunel` | Sin shell. `tunel` solo puede escuchar en `127.0.0.1:11433`; `bdi` solo puede llegar a ese puerto. Cada llave queda limitada a su origen con `from=` |
| Sistema | Cortafuegos `ufw`, actualizaciones de seguridad automáticas |

## Requisitos

* Rol **Contributor** sobre el grupo de recursos de destino.
* IP pública de salida **fija** de su red, la que usa el servidor local para abrir el túnel.
* Llave pública SSH del administrador del servidor.
* Azure CLI, o Azure Cloud Shell (Bash).

## Despliegue

### Con Azure CLI o Cloud Shell

```bash
git clone https://github.com/gtek-gt/azure-ssh-relay-bdi.git
cd azure-ssh-relay-bdi
cp main.bicepparam.ejemplo main.bicepparam
```

Edite `main.bicepparam` (en Cloud Shell: `code main.bicepparam`) y complete `tunelCidrs` (su IP pública de salida, por ejemplo `203.0.113.10/32`) y `relayClaveSshAdmin` (el contenido de la llave pública del administrador; si no tiene una, `ssh-keygen -t ed25519` genera el archivo `.pub`). Después:

```bash
az group create -n rg-intermediario -l <región>
az deployment group create -g rg-intermediario -n main -f main.bicep -p main.bicepparam
```

### Desde el portal de Azure

[![Desplegar en Azure](https://aka.ms/deploytoazurebutton)](https://portal.azure.com/#create/Microsoft.Template/uri/https%3A%2F%2Fraw.githubusercontent.com%2Fgtek-gt%2Fazure-ssh-relay-bdi%2Fmain%2Fmain.json)

O bien, en el portal: *Deploy a custom template* → *Build your own template* → *Load file* → `main.json`. En el formulario:

* `Tunel Cidrs` es una lista: escriba `["203.0.113.10/32"]` con su IP de salida.
* En *Origen de clave pública SSH* elija la opción de clave pública existente y pegue la del administrador, no *Generar un par de claves nuevo*.
* Los pasos de *Después del despliegue* se ejecutan desde Cloud Shell (Bash): ábralo, clone el repositorio y siga desde ahí.

## Después del despliegue

**1. Obtener la IP y la huella** del servidor:

```bash
./herramientas/huella-relay.sh --grupo rg-intermediario
```

La IP pública se entrega a Guatemaltek y se autoriza en el firewall de salida de su red (TCP 22). La huella de la clave de host se entrega al administrador del servidor local.

**2. Registrar las llaves públicas:**

```bash
# La que genera el servidor local para su túnel
./herramientas/registrar-clave.sh --grupo rg-intermediario --rol tunel --clave "<llave pública>"

# La que entrega Guatemaltek para BDI
./herramientas/registrar-clave.sh --grupo rg-intermediario --rol bdi --clave-archivo <archivo>
```

**3. Verificar:**

```bash
./verificar.sh --grupo rg-intermediario
```

Mientras el servidor local no abra el túnel, el resultado es `TUNEL CERRADO (normal…)`.

## Parámetros

| Parámetro | Obligatorio | Por omisión | Descripción |
|---|---|---|---|
| `tunelCidrs` | Sí | | IP pública de salida de su red, en formato CIDR |
| `relayClaveSshAdmin` | Sí | | Llave pública SSH del administrador |
| `bdiCidrs` | No | 11 IP de BDI (región Ohio) | Origen permitido para BDI |
| `claveBdi` | No | vacío | Llave pública de BDI; también puede registrarse después |
| `adminCidrs` | No | vacío | Rangos con acceso SSH de administración |
| `adminUsuario` | No | `rpadmin` | Usuario administrador |
| `puertoTunel` | No | `11433` | Puerto de loopback del túnel |
| `ubicacion` | No | región del grupo | Región de Azure |
| `relayTamano` | No | `Standard_B2s` | Tamaño de la máquina (2 vCPU, 4 GB) |
| `cifradoEnHost` | No | `false` | `true` para activar el cifrado en el host |
| `etiquetas` | No | `proyecto`, `componente` | Etiquetas de los recursos |
| `crearRed`, `redPrefijo`, `subredRelayPrefijo`, `subredRelayIdExistente` | No | red nueva `10.60.0.0/24` | Red nueva, o una subred existente |
| `prefijo` | No | `rpkit` | Prefijo de los nombres de recursos |
| `imagenRelay`, `planRelay` | No | Ubuntu 22.04 | Imagen y plan de Marketplace, por ejemplo una imagen endurecida CIS |

## Mantenimiento

* Si cambian las IP de BDI, actualice `bdiCidrs`, repita el despliegue y vuelva a registrar la llave de BDI.
* Para rotar una llave, ejecute de nuevo `registrar-clave.sh`: reemplaza la anterior y conserva una copia.
* Para retirar el servidor: `az group delete -n rg-intermediario`, si el grupo es solo de este servidor.

## Si algo falla

| Síntoma | Qué hacer |
|---|---|
| `SkuNotAvailable` | Cambie `relayTamano` (por ejemplo `Standard_B2als_v2`) o `ubicacion` |
| `QuotaExceeded` | Falta cupo de vCPU o de IP públicas en la región: solicite un aumento o use otra región |
| `RequestDisallowedByPolicy` | Una política de Azure rechaza el recurso; el error indica cuál. Ajuste `etiquetas`, `ubicacion` o `relayTamano` según lo que exija, o `cifradoEnHost = true` si exige cifrado en el host |
| `encryptionAtHost … not enabled` | Use `cifradoEnHost = false`, o registre `Microsoft.Compute/EncryptionAtHost` en la suscripción |
| `huella-relay.sh`: el servidor no terminó de configurarse | Espere unos minutos y repita |
| `verificar.sh`: `SIN LLAVE REGISTRADA` | Registre la llave de ese rol (paso 2) |
