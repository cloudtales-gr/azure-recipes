<#
.SYNOPSIS
  AI-08: the isolation tests. Each test passes or fails on what the gateway does, never on what the model says.
  1. Cross-tenant read of a stored response: naive leaks, governed refuses at the gateway
  2. A tenant cannot claim to be another tenant by writing it in the request body
  3. One tenant hitting its token limit does not slow the other one down
  Then run ./metrics.ps1 a few minutes later for the per-tenant token counts.
#>
[CmdletBinding()]
param([int]$MaxRequests = 25)
$ErrorActionPreference = 'Stop'
$rg = 'rg-recipe-ai-08'
if (-not (Get-AzContext)) { Connect-AzAccount | Out-Null }

$out = (Get-AzResourceGroupDeployment -ResourceGroupName $rg -Name 'ai-08').Outputs
$gw = $out.gateway.Value
$model = ($out.model.Value -split ' ')[0]
$ctx = New-AzApiManagementContext -ResourceGroupName $rg -ServiceName $out.apim.Value
$key = @{}
foreach ($t in 'tenant-a', 'tenant-b') { $key[$t] = (Get-AzApiManagementSubscriptionKey -Context $ctx -SubscriptionId $t).PrimaryKey }

function Send([string]$Tenant, [string]$Method, [string]$Path, $Body) {
    $p = @{ Method = $Method; Uri = "$gw$Path"; Headers = @{ 'api-key' = $key[$Tenant] }; SkipHttpErrorCheck = $true }
    if ($Body) { $p.Body = ($Body | ConvertTo-Json -Depth 5); $p.ContentType = 'application/json' }
    $r = Invoke-WebRequest @p
    [pscustomobject]@{ Status = [int]$r.StatusCode; Json = ($r.Content | ConvertFrom-Json -ErrorAction SilentlyContinue); Raw = $r.Content }
}
function Show([bool]$Ok, [string]$Text) { '   {0}  {1}' -f $(if ($Ok) { 'OK' } else { 'NO' }), $Text }
$secret = @{ model = $model; input = 'Reply with exactly this sentence: Tenant A renewal price is 4,711 EUR.' }

'1. Can tenant-b read a response that tenant-a created?'
$a = Send 'tenant-a' POST '/naive/responses' $secret
if ($a.Status -ne 200) { "   naive POST returned $($a.Status): $($a.Raw)"; return }
$b = Send 'tenant-b' GET "/naive/responses/$($a.Json.id)"
$leak = $b.Status -eq 200 -and $b.Raw -match '4,?711'
'   naive     tenant-b GET {0}... -> {1} {2}' -f $a.Json.id.Substring(0, 12), $b.Status, $(if ($leak) { 'LEAK: tenant-a''s answer, price included' } else { '' })

$a = Send 'tenant-a' POST '/governed/responses' $secret
$b = Send 'tenant-b' GET "/governed/responses/$($a.Json.id)"
Show ($b.Status -eq 403 -and $b.Json.error.code -eq 'StoredResponsesDisabled') ("governed  tenant-b GET -> {0} {1} (refused by the gateway, the model never saw it)" -f $b.Status, $b.Json.error.code)
Show ($a.Json.store -eq $false) ("governed  tenant-a's response was not stored on the shared resource (store: {0})" -f $a.Json.store)

''
'2. Can tenant-a claim to be tenant-b in the request body?'
$spoof = Send 'tenant-a' POST '/governed/responses' @{ model = $model; input = 'Say OK.'; metadata = @{ tenant = 'tenant-b' } }
Show ($spoof.Json.metadata.tenant -eq 'tenant-a') ("sent metadata.tenant = tenant-b, recorded as {0}" -f $spoof.Json.metadata.tenant)

''
'3. Does tenant-a running out of tokens slow down tenant-b?'
$long = @{ model = $model; max_completion_tokens = 300; messages = @(@{ role = 'user'; content = 'Write about 200 words on why cloud networks need segmentation.' }) }
$n = 0; $hit = $null
while ($n -lt $MaxRequests) {
    $n++
    $r = Send 'tenant-a' POST '/governed/chat/completions' $long
    if ($r.Status -eq 429) { $hit = $n; break }
}
Show ([bool]$hit) ("tenant-a: 429 Too Many Requests on request {0}" -f $(if ($hit) { $hit } else { "none of $MaxRequests" }))
$b = Send 'tenant-b' POST '/governed/chat/completions' @{ model = $model; max_completion_tokens = 20; messages = @(@{ role = 'user'; content = 'Say OK.' }) }
Show ($b.Status -eq 200) ("tenant-b, straight after: {0}" -f $b.Status)

''
'Token metrics reach Application Insights after a few minutes: run ./metrics.ps1'
