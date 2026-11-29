<#
.SYNOPSIS
  AI-08: AI gateway for a multitenant app. Creates rg-recipe-ai-08 and deploys main.bicep into it:
  one Foundry resource and model deployment (no keys), API Management Basic v2 with a naive and a governed API,
  two tenant subscriptions, and Application Insights for per-tenant token metrics.
.PARAMETER Location
  Azure region (default: swedencentral). It must offer API Management Basic v2 and a GlobalStandard model.
.PARAMETER ExpiresInDays
  Written to the resource group's "expires" tag; tools/Remove-ExpiredLabs.ps1 deletes it after that date.
.NOTES
  Cost: API Management Basic v2 is billed by the hour (roughly EUR 0.20). Run cleanup.ps1 the same day.
#>
[CmdletBinding()]
param(
    [string]$Location = 'swedencentral',
    [int]$ExpiresInDays = 1,
    [string[]]$PreferredModels = @('gpt-4.1-mini', 'gpt-4o-mini', 'gpt-5-mini', 'gpt-4.1-nano')
)
$ErrorActionPreference = 'Stop'
$recipe = 'AI-08'
$rg = 'rg-recipe-ai-08'
$tags = @{
    recipe  = $recipe
    expires = (Get-Date).ToUniversalTime().AddDays($ExpiresInDays).ToString('yyyy-MM-dd')
    source  = 'https://github.com/cloudtales-gr/azure-recipes'
}

if (-not (Get-AzContext)) { Connect-AzAccount | Out-Null }
$sub = (Get-AzContext).Subscription
Write-Host "Subscription: $($sub.Name)"

foreach ($ns in 'Microsoft.CognitiveServices', 'Microsoft.ApiManagement', 'Microsoft.Insights', 'Microsoft.OperationalInsights') {
    if ((Get-AzResourceProvider -ProviderNamespace $ns)[0].RegistrationState -ne 'Registered') {
        Write-Host "Registering $ns ..."
        Register-AzResourceProvider -ProviderNamespace $ns | Out-Null
        while ((Get-AzResourceProvider -ProviderNamespace $ns)[0].RegistrationState -ne 'Registered') { Start-Sleep 10 }
    }
}

# Pick the first preferred model that this region sells as GlobalStandard, newest version
$res = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$($sub.Id)/providers/Microsoft.CognitiveServices/locations/$Location/models?api-version=2024-10-01"
$models = ($res.Content | ConvertFrom-Json).value.model | Where-Object { $_.format -eq 'OpenAI' -and $_.skus.name -contains 'GlobalStandard' }
$pick = foreach ($m in $PreferredModels) {
    $models | Where-Object name -eq $m | Sort-Object version -Descending | Select-Object -First 1
}
$pick = $pick | Select-Object -First 1
if (-not $pick) { throw "None of $($PreferredModels -join ', ') is offered as GlobalStandard in $Location." }
Write-Host "Model: $($pick.name) $($pick.version)"

New-AzResourceGroup -Name $rg -Location $Location -Tag $tags -Force | Out-Null
Write-Host 'Deploying (API Management Basic v2 takes 5 to 15 minutes) ...'
$deployment = New-AzResourceGroupDeployment -ResourceGroupName $rg -Name $recipe.ToLower() `
    -TemplateFile (Join-Path $PSScriptRoot 'main.bicep') -location $Location `
    -modelName $pick.name -modelVersion $pick.version
$deployment.Outputs.GetEnumerator() | ForEach-Object { '{0,-12} {1}' -f $_.Key, $_.Value.Value }
Write-Host ''
Write-Host 'Wait two minutes for the role assignment to reach the model, then run ./test.ps1'
