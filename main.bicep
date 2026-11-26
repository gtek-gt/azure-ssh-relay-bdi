// Servidor intermediario (relay SSH, Ubuntu) para la replicacion SQL Server -> BDI.
// Crea: una VM Ubuntu Server 22.04 LTS (2 vCPU, 4 GB, 30 GB), IP publica estatica SKU Standard y un NSG con DOS reglas de entrada (TCP 22):
//   - BDI: las 11 IP de BDI;   - Tunel: la IP publica de salida de la red de origen.   Todo lo demas queda denegado.
// El servidor local (pasarela + cliente del tunel) y el resto de la solucion no forman parte de este kit.
// Uso: az deployment group create -g <grupo> -n main -f main.bicep -p main.bicepparam   (ver README.md)
targetScope = 'resourceGroup'

// ---------------------------------------------------------------- Parametros generales
@description('Prefijo corto para nombrar los recursos (3 a 8 caracteres: minusculas y numeros).')
@minLength(3)
@maxLength(8)
param prefijo string = 'rpkit'

param ubicacion string = resourceGroup().location

param etiquetas object = {
  proyecto: 'replicacion-erp'
  componente: 'servidor-intermediario'
}

// ---------------------------------------------------------------- Red
@description('true: crea una red nueva. false: usa una subred existente (indicar su ID).')
param crearRed bool = true

@description('Espacio de direcciones de la red nueva (solo si crearRed = true).')
param redPrefijo string = '10.60.0.0/24'

@description('Prefijo de la subred del relay (solo si crearRed = true).')
param subredRelayPrefijo string = '10.60.0.0/27'

@description('ID de la subred existente del relay (solo si crearRed = false).')
param subredRelayIdExistente string = ''

// ---------------------------------------------------------------- Acceso
@description('IP de BDI: 11 direcciones de la region Ohio (cuenta de BDI con URL console.rivery.io). Boomi las publica y puede cambiarlas. Origen permitido en el NSG y en from= de la llave de BDI. Cambielas solo si su cuenta de BDI es de otra region.')
@minLength(1)
param bdiCidrs array = [
  '52.14.86.20/32'
  '18.189.37.227/32'
  '3.128.140.195/32'
  '3.133.254.78/32'
  '3.140.130.150/32'
  '18.189.71.61/32'
  '3.12.232.75/32'
  '18.220.213.133/32'
  '3.19.88.221/32'
  '52.14.192.86/32'
  '13.58.140.165/32'
]

@description('IP publica de SALIDA de la red de origen (la del firewall desde el que el servidor local abre el tunel), por ejemplo 203.0.113.10/32. Origen permitido en el NSG y en from= de la llave del tunel. OBLIGATORIO.')
@minLength(1)
param tunelCidrs array

@description('Rangos CIDR de administracion con acceso SSH al relay (opcional; hay otras vias: Run Command, consola serie).')
param adminCidrs array = []

@description('Puerto de loopback del relay donde queda expuesta la pasarela (el tunel inverso lo abre; BDI lo consume). Valor por omision: 11433.')
param puertoTunel int = 11433

// ---------------------------------------------------------------- Maquina
param adminUsuario string = 'rpadmin'

@description('Clave PUBLICA SSH del administrador del relay (ssh-ed25519 o ssh-rsa).')
param relayClaveSshAdmin string

@description('Clave publica SSH de BDI (la entrega Guatemaltek). Opcional ahora; puede registrarse despues con herramientas/registrar-clave.sh.')
param claveBdi string = ''

@description('Tamano de la maquina (2 vCPU y 4 GB de memoria por omision).')
param relayTamano string = 'Standard_B2s'

@description('Cifrado de extremo a extremo en el host. Requiere registrar la funcion Microsoft.Compute/EncryptionAtHost en la suscripcion.')
param cifradoEnHost bool = false

@description('Imagen del relay. Ubuntu Server 22.04 LTS por omision. Debe ser Gen2 (Trusted Launch). Para una imagen endurecida CIS indique aqui su publisher/offer/sku y en planRelay su plan.')
param imagenRelay object = {
  publisher: 'Canonical'
  offer: '0001-com-ubuntu-server-jammy'
  sku: '22_04-lts-gen2'
  version: 'latest'
}

@description('Plan de Marketplace del relay ({name, product, publisher}); vacio si la imagen no lo exige. Las imagenes CIS lo exigen.')
param planRelay object = {}

// ---------------------------------------------------------------- Variables
var nombreRelay = '${prefijo}-relay'
var nombreRed = '${prefijo}-vnet'

var cloudInitRelay = replace(replace(replace(replace(replace(loadTextContent('relay/cloud-init.yaml'), '__ADMIN_USER__', adminUsuario), '__TUNNEL_PORT__', string(puertoTunel)), '__BDI_PUBKEY__', trim(replace(replace(claveBdi, '\n', ''), '\r', ''))), '__FROM_BDI__', join(bdiCidrs, ',')), '__FROM_TUNEL__', join(tunelCidrs, ','))

var subredRelayId = crearRed ? resourceId('Microsoft.Network/virtualNetworks/subnets', nombreRed, 'relay') : subredRelayIdExistente

// Administracion SSH opcional (solo si se indican rangos).
var reglaAdmin = empty(adminCidrs) ? [] : [
  {
    name: 'ssh-de-administracion'
    properties: {
      priority: 120
      direction: 'Inbound'
      access: 'Allow'
      protocol: 'Tcp'
      sourcePortRange: '*'
      sourceAddressPrefixes: adminCidrs
      destinationAddressPrefix: '*'
      destinationPortRange: '22'
    }
  }
]

// ---------------------------------------------------------------- Grupo de seguridad de red (asociado a la NIC: vale tambien con una subred existente)
resource nsgRelay 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: '${prefijo}-nsg-relay'
  location: ubicacion
  tags: etiquetas
  properties: {
    securityRules: concat([
      {
        name: 'ssh-de-bdi'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourcePortRange: '*'
          sourceAddressPrefixes: bdiCidrs
          destinationAddressPrefix: '*'
          destinationPortRange: '22'
        }
      }
      {
        name: 'ssh-del-tunel'
        properties: {
          priority: 110
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourcePortRange: '*'
          sourceAddressPrefixes: tunelCidrs
          destinationAddressPrefix: '*'
          destinationPortRange: '22'
        }
      }
      {
        // Anula la regla por omision que deja pasar todo el trafico interno de la red virtual.
        name: 'denegar-todo-entrada'
        properties: {
          priority: 4000
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourcePortRange: '*'
          sourceAddressPrefix: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
    ], reglaAdmin)
  }
}

// ---------------------------------------------------------------- Red
resource red 'Microsoft.Network/virtualNetworks@2024-05-01' = if (crearRed) {
  name: nombreRed
  location: ubicacion
  tags: etiquetas
  properties: {
    addressSpace: { addressPrefixes: [ redPrefijo ] }
    subnets: [
      {
        name: 'relay'
        properties: { addressPrefix: subredRelayPrefijo }
      }
    ]
  }
}

// IP publica ESTATICA SKU Standard: es la direccion que se entrega a Guatemaltek y se abre en el firewall de salida de la red de origen.
resource ipRelay 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: '${prefijo}-pip-relay'
  location: ubicacion
  tags: etiquetas
  sku: { name: 'Standard' }
  properties: {
    publicIPAllocationMethod: 'Static'
    publicIPAddressVersion: 'IPv4'
  }
}

resource nicRelay 'Microsoft.Network/networkInterfaces@2024-05-01' = {
  name: '${prefijo}-nic-relay'
  location: ubicacion
  tags: etiquetas
  properties: {
    networkSecurityGroup: { id: nsgRelay.id }
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          subnet: { id: subredRelayId }
          privateIPAllocationMethod: 'Dynamic'
          publicIPAddress: { id: ipRelay.id }
        }
      }
    ]
  }
  dependsOn: [ red ]
}

// ---------------------------------------------------------------- Maquina virtual
resource vmRelay 'Microsoft.Compute/virtualMachines@2024-07-01' = {
  name: nombreRelay
  location: ubicacion
  tags: etiquetas
  plan: empty(planRelay) ? null : planRelay
  properties: {
    hardwareProfile: { vmSize: relayTamano }
    storageProfile: {
      imageReference: imagenRelay
      osDisk: {
        createOption: 'FromImage'
        deleteOption: 'Delete'
        diskSizeGB: 30
        managedDisk: { storageAccountType: 'StandardSSD_LRS' }
      }
    }
    osProfile: {
      computerName: nombreRelay
      adminUsername: adminUsuario
      customData: base64(cloudInitRelay)
      linuxConfiguration: {
        disablePasswordAuthentication: true
        provisionVMAgent: true
        ssh: {
          publicKeys: [
            {
              path: '/home/${adminUsuario}/.ssh/authorized_keys'
              keyData: relayClaveSshAdmin
            }
          ]
        }
      }
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: nicRelay.id
          properties: { deleteOption: 'Delete' }
        }
      ]
    }
    securityProfile: {
      securityType: 'TrustedLaunch'
      uefiSettings: {
        secureBootEnabled: true
        vTpmEnabled: true
      }
      // Solo se envia si se activa: Azure rechaza la propiedad (aun en false) cuando la funcion EncryptionAtHost no esta registrada en la suscripcion.
      encryptionAtHost: cifradoEnHost ? true : null
    }
    diagnosticsProfile: { bootDiagnostics: { enabled: true } }
  }
}

// ---------------------------------------------------------------- Salidas (las leen los scripts de herramientas/)
output nombreRelay string = vmRelay.name
output ipPublicaRelay string = ipRelay.properties.ipAddress
output ipPrivadaRelay string = nicRelay.properties.ipConfigurations[0].properties.privateIPAddress
output puertoTunel int = puertoTunel
