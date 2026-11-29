// AI-08: AI gateway for a multitenant app: per-tenant token limits and isolation tests
// One Foundry resource and one model deployment shared by two tenants, behind API Management.
//   /naive    passes everything through (the leak we want to see)
//   /governed tenant comes from the APIM subscription, per-tenant token limit and metrics,
//             stored responses switched off, and reading a stored response is refused at the gateway
// No keys to the model: Foundry has local auth disabled and APIM calls it with its managed identity.
targetScope = 'resourceGroup'

@description('Region for every resource in the recipe.')
param location string = resourceGroup().location

@description('Short, unique suffix for globally unique names.')
param suffix string = uniqueString(resourceGroup().id)

@description('Model to deploy (deploy.ps1 / deploy.sh pick one that the region offers).')
param modelName string = 'gpt-4.1-mini'

@description('Model version.')
param modelVersion string = '2025-04-14'

@description('Tokens per minute for the shared deployment, in thousands.')
param deploymentCapacity int = 30

@description('Per-tenant limit enforced by the gateway, tokens per minute. Low on purpose, so the test reaches it.')
param tenantTokensPerMinute int = 2000

@description('Publisher email that API Management requires. Not used for anything in the lab.')
param publisherEmail string = 'apim-lab@example.com'

var tenants = ['tenant-a', 'tenant-b']
var cognitiveServicesOpenAIUser = '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd'

// ---------- Monitoring ----------
resource law 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-ai08-${suffix}'
  location: location
  properties: { sku: { name: 'PerGB2018' }, retentionInDays: 30 }
}

resource appi 'Microsoft.Insights/components@2020-02-02' = {
  name: 'appi-ai08-${suffix}'
  location: location
  kind: 'web'
  properties: { Application_Type: 'web', WorkspaceResourceId: law.id }
}

// ---------- Foundry: one resource, one deployment, no keys ----------
resource foundry 'Microsoft.CognitiveServices/accounts@2025-06-01' = {
  name: 'aif-ai08-${suffix}'
  location: location
  kind: 'AIServices'
  sku: { name: 'S0' }
  identity: { type: 'SystemAssigned' }
  properties: {
    customSubDomainName: 'aif-ai08-${suffix}'
    disableLocalAuth: true          // Entra ID only: there is no key to leak
    publicNetworkAccess: 'Enabled'  // lab; production puts this behind a private endpoint (AI-01)
  }
}

resource deployment 'Microsoft.CognitiveServices/accounts/deployments@2025-06-01' = {
  parent: foundry
  name: modelName
  sku: { name: 'GlobalStandard', capacity: deploymentCapacity }
  properties: {
    model: { format: 'OpenAI', name: modelName, version: modelVersion }
  }
}

// ---------- API Management (Basic v2: the LLM policies are not available on Consumption) ----------
resource apim 'Microsoft.ApiManagement/service@2024-05-01' = {
  name: 'apim-ai08-${suffix}'
  location: location
  sku: { name: 'BasicV2', capacity: 1 }
  identity: { type: 'SystemAssigned' }
  properties: { publisherEmail: publisherEmail, publisherName: 'CloudTales lab' }
}

resource apimCanCallModel 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: foundry
  name: guid(foundry.id, apim.id, cognitiveServicesOpenAIUser)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', cognitiveServicesOpenAIUser)
    principalId: apim.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource logger 'Microsoft.ApiManagement/service/loggers@2024-05-01' = {
  parent: apim
  name: 'appinsights'
  properties: {
    loggerType: 'applicationInsights'
    credentials: { connectionString: appi.properties.ConnectionString }
    resourceId: appi.id
  }
}

resource diagnostics 'Microsoft.ApiManagement/service/diagnostics@2024-05-01' = {
  parent: apim
  name: 'applicationinsights'
  properties: {
    loggerId: logger.id
    alwaysLog: 'allErrors'
    metrics: true                   // needed for llm-emit-token-metric
    sampling: { samplingType: 'fixed', percentage: 100 }
    verbosity: 'information'
  }
}

// ---------- Two APIs over the same model: naive and governed ----------
var backend = 'https://${foundry.properties.customSubDomainName}.openai.azure.com/openai/v1'
var operations = [
  { name: 'create-response', method: 'POST', url: '/responses' }
  { name: 'get-response', method: 'GET', url: '/responses/{id}' }
  { name: 'chat-completions', method: 'POST', url: '/chat/completions' }
]

resource apis 'Microsoft.ApiManagement/service/apis@2024-05-01' = [for api in ['naive', 'governed']: {
  parent: apim
  name: api
  properties: {
    displayName: 'Model (${api})'
    path: api
    protocols: ['https']
    serviceUrl: backend
    subscriptionRequired: true
    subscriptionKeyParameterNames: { header: 'api-key', query: 'api-key' }
  }
}]

resource naiveOps 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = [for op in operations: {
  parent: apis[0]
  name: op.name
  properties: {
    displayName: op.name
    method: op.method
    urlTemplate: op.url
    templateParameters: contains(op.url, '{id}') ? [{ name: 'id', type: 'string', required: true }] : []
  }
}]

resource governedOps 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = [for op in operations: {
  parent: apis[1]
  name: op.name
  properties: {
    displayName: op.name
    method: op.method
    urlTemplate: op.url
    templateParameters: contains(op.url, '{id}') ? [{ name: 'id', type: 'string', required: true }] : []
  }
}]

// naive: the gateway only swaps the caller's key for its own identity. Everything else passes through.
resource naivePolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = {
  parent: apis[0]
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: '''<policies>
  <inbound>
    <base />
    <authentication-managed-identity resource="https://cognitiveservices.azure.com" />
  </inbound>
  <backend><base /></backend>
  <outbound><base /></outbound>
  <on-error><base /></on-error>
</policies>'''
  }
}

// governed: the tenant is the APIM subscription, never something the caller writes in the body.
resource governedPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = {
  parent: apis[1]
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: replace('''<policies>
  <inbound>
    <base />
    <authentication-managed-identity resource="https://cognitiveservices.azure.com" />
    <llm-token-limit counter-key="@(context.Subscription.Id)" tokens-per-minute="TPM"
                     estimate-prompt-tokens="false" remaining-tokens-header-name="x-tenant-tokens-remaining" />
    <llm-emit-token-metric namespace="cloudtales-ai08">
      <dimension name="Tenant" value="@(context.Subscription.Id)" />
    </llm-emit-token-metric>
  </inbound>
  <backend><base /></backend>
  <outbound>
    <base />
    <set-header name="x-tenant" exists-action="override"><value>@(context.Subscription.Id)</value></set-header>
  </outbound>
  <on-error><base /></on-error>
</policies>''', 'TPM', string(tenantTokensPerMinute))
  }
}

// governed POST /responses: nothing is stored on the shared resource, and the tenant tag is set by the gateway
resource governedCreatePolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2024-05-01' = {
  parent: governedOps[0]
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: '''<policies>
  <inbound>
    <base />
    <set-body>@{
      var body = context.Request.Body.As<JObject>(preserveContent: true);
      body["store"] = false;
      var meta = body["metadata"] as JObject ?? new JObject();
      meta["tenant"] = context.Subscription.Id;
      body["metadata"] = meta;
      return body.ToString();
    }</set-body>
  </inbound>
  <backend><base /></backend>
  <outbound><base /></outbound>
  <on-error><base /></on-error>
</policies>'''
  }
}

// governed GET /responses/{id}: refused at the gateway. The request never reaches the model.
resource governedGetPolicy 'Microsoft.ApiManagement/service/apis/operations/policies@2024-05-01' = {
  parent: governedOps[1]
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: '''<policies>
  <inbound>
    <return-response>
      <set-status code="403" reason="Forbidden" />
      <set-header name="Content-Type" exists-action="override"><value>application/json</value></set-header>
      <set-body>{"error":{"code":"StoredResponsesDisabled","message":"Stored responses are not available to tenants. Keep conversation history in your own tenant-scoped store."}}</set-body>
    </return-response>
  </inbound>
  <backend><base /></backend>
  <outbound><base /></outbound>
  <on-error><base /></on-error>
</policies>'''
  }
}

resource subscriptions 'Microsoft.ApiManagement/service/subscriptions@2024-05-01' = [for t in tenants: {
  parent: apim
  name: t
  properties: { displayName: t, scope: '/apis', state: 'active' }
}]

output gateway string = apim.properties.gatewayUrl
output apim string = apim.name
output foundry string = foundry.name
output model string = '${modelName} ${modelVersion}'
output workspaceId string = law.properties.customerId
