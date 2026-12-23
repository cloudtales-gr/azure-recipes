// Lab for "Your Front Door is post-quantum. Is the next hop?"
// A listener that records what each client offers, three .NET 10 clients, a Front Door, and the services an app calls.
targetScope = 'resourceGroup'

param location string = resourceGroup().location
@description('Object ID and name of the signed-in user: the SQL server gets no password, only an Entra admin.')
param adminObjectId string
param adminName string

var suffix = uniqueString(resourceGroup().id)
var listenerImage = 'mcr.microsoft.com/azurelinux/base/python:3.12'
var clients = [
  { name: 'dotnet-10', image: 'mcr.microsoft.com/dotnet/sdk:10.0', port: 8444 }
  { name: 'dotnet-10-resolute', image: 'mcr.microsoft.com/dotnet/sdk:10.0-resolute', port: 8445 }
]

// ---- The listener: 443 for Front Door, one more port for each .NET client
resource listener 'Microsoft.ContainerInstance/containerGroups@2023-05-01' = {
  name: 'ci-listener'
  location: location
  properties: {
    osType: 'Linux'
    restartPolicy: 'Always'
    ipAddress: {
      type: 'Public'
      dnsNameLabel: 'pq-${suffix}'
      ports: [for port in [443, 8443, 8444, 8445]: { port: port, protocol: 'TCP' }]
    }
    volumes: [{ name: 'code', secret: { 'tls_groups.py': base64(loadTextContent('tls_groups.py')) } }]
    containers: [
      {
        name: 'listener'
        properties: {
          image: listenerImage
          command: ['python3', '/code/tls_groups.py', 'listen', '443', '8443', '8444', '8445']
          ports: [for port in [443, 8443, 8444, 8445]: { port: port, protocol: 'TCP' }]
          resources: { requests: { cpu: 1, memoryInGB: 1 } }
          volumeMounts: [{ name: 'code', mountPath: '/code', readOnly: true }]
        }
      }
    ]
  }
}

// ---- The same C# file in two images: .NET 10 as you get it by default, and .NET 10 on Ubuntu 26.04
resource client 'Microsoft.ContainerInstance/containerGroups@2023-05-01' = [for c in clients: {
  name: 'ci-${c.name}'
  location: location
  properties: {
    osType: 'Linux'
    restartPolicy: 'OnFailure'
    volumes: [{ name: 'code', secret: { 'client.cs': base64(loadTextContent('client.cs')) } }]
    containers: [
      {
        name: 'client'
        properties: {
          image: c.image
          command: ['/bin/sh', '-c', 'mkdir -p /work && cp /code/client.cs /work && cd /work && dotnet run client.cs']
          environmentVariables: [{ name: 'TARGET', value: 'https://${listener.properties.ipAddress.fqdn}:${c.port}/' }]
          resources: { requests: { cpu: 1, memoryInGB: 2 } }
          volumeMounts: [{ name: 'code', mountPath: '/code', readOnly: true }]
        }
      }
    ]
  }
}]

// ---- App Service on Linux with the built-in .NET 10 stack
resource plan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: 'asp-pq'
  location: location
  kind: 'linux'
  sku: { name: 'B1' }
  properties: { reserved: true }
}

resource app 'Microsoft.Web/sites@2023-12-01' = {
  name: 'app-pq-${suffix}'
  location: location
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    siteConfig: {
      linuxFxVersion: 'DOTNETCORE|10.0'
      minTlsVersion: '1.2'
      ftpsState: 'Disabled'
      appSettings: [
        { name: 'SCM_DO_BUILD_DURING_DEPLOYMENT', value: 'true' }
        { name: 'TARGET', value: 'https://${listener.properties.ipAddress.fqdn}:8443/' }
      ]
    }
  }
}

// ---- Front Door Standard, with the listener as its origin
resource profile 'Microsoft.Cdn/profiles@2024-02-01' = {
  name: 'afd-pq'
  location: 'global'
  sku: { name: 'Standard_AzureFrontDoor' }
}

resource endpoint 'Microsoft.Cdn/profiles/afdEndpoints@2024-02-01' = {
  parent: profile
  name: 'pq-${suffix}'
  location: 'global'
  properties: { enabledState: 'Enabled' }
}

resource originGroup 'Microsoft.Cdn/profiles/originGroups@2024-02-01' = {
  parent: profile
  name: 'listener'
  properties: {
    loadBalancingSettings: { sampleSize: 4, successfulSamplesRequired: 3, additionalLatencyInMilliseconds: 50 }
  }
}

resource origin 'Microsoft.Cdn/profiles/originGroups/origins@2024-02-01' = {
  parent: originGroup
  name: 'listener'
  properties: {
    hostName: listener.properties.ipAddress.fqdn
    originHostHeader: listener.properties.ipAddress.fqdn
    httpPort: 80
    httpsPort: 443
    enforceCertificateNameCheck: true
    enabledState: 'Enabled'
  }
}

resource route 'Microsoft.Cdn/profiles/afdEndpoints/routes@2024-02-01' = {
  parent: endpoint
  name: 'all'
  dependsOn: [origin]
  properties: {
    originGroup: { id: originGroup.id }
    supportedProtocols: ['Https']
    patternsToMatch: ['/*']
    forwardingProtocol: 'HttpsOnly'
    httpsRedirect: 'Disabled'
    linkToDefaultDomain: 'Enabled'
    enabledState: 'Enabled'
  }
}

// ---- What the app calls. Nothing is stored in any of them; only their front ends are asked.
resource vault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: 'kv-pq-${suffix}'
  location: location
  properties: {
    tenantId: subscription().tenantId
    sku: { family: 'A', name: 'standard' }
    enableRbacAuthorization: true
    softDeleteRetentionInDays: 7
  }
}

resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: 'stpq${suffix}'
  location: location
  kind: 'StorageV2'
  sku: { name: 'Standard_LRS' }
  properties: { allowSharedKeyAccess: false, allowBlobPublicAccess: false, minimumTlsVersion: 'TLS1_2' }
}

resource sql 'Microsoft.Sql/servers@2023-08-01-preview' = {
  name: 'sql-pq-${suffix}'
  location: location
  properties: {
    minimalTlsVersion: '1.2'
    administrators: {
      administratorType: 'ActiveDirectory'
      azureADOnlyAuthentication: true
      login: adminName
      principalType: 'User'
      sid: adminObjectId
      tenantId: subscription().tenantId
    }
  }
}

output listener string = listener.properties.ipAddress.fqdn
output frontDoor string = endpoint.properties.hostName
output app string = app.properties.defaultHostName
output appName string = app.name
output vault string = '${vault.name}${az.environment().suffixes.keyvaultDns}'
output vaultName string = vault.name
output blob string = '${storage.name}.blob.${az.environment().suffixes.storage}'
output sql string = sql.properties.fullyQualifiedDomainName
