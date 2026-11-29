# AI-08: deletes the resource group, then purges the soft-deleted API Management service and Foundry resource.
# Both keep their names for 48 hours after a delete; without the purge, deploying the recipe again fails.
$ErrorActionPreference = 'Stop'
$rg = 'rg-recipe-ai-08'
$out = (Get-AzResourceGroupDeployment -ResourceGroupName $rg -Name 'ai-08' -ErrorAction SilentlyContinue).Outputs
$loc = (Get-AzResourceGroup -Name $rg).Location
$sub = (Get-AzContext).Subscription.Id
Remove-AzResourceGroup -Name $rg -Force | Out-Null
"deleted $rg"
if ($out) {
    Invoke-AzRestMethod -Method DELETE -Path "/subscriptions/$sub/providers/Microsoft.ApiManagement/locations/$loc/deletedservices/$($out.apim.Value)?api-version=2024-05-01" | Out-Null
    "purged API Management $($out.apim.Value)"
    Remove-AzCognitiveServicesAccount -InRemovedState -ResourceGroupName $rg -Name $out.foundry.Value -Location $loc -Force
    "purged Foundry $($out.foundry.Value)"
}
