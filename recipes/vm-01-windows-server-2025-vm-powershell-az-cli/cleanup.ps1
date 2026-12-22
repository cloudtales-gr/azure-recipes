# VM-01: deletes everything the recipe created (one resource group).
$ErrorActionPreference = 'Stop'
Remove-AzResourceGroup -Name 'rg-recipe-vm-01' -Force | Out-Null
Write-Host 'deleted rg-recipe-vm-01'
