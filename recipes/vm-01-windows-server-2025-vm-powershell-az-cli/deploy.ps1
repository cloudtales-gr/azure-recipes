<#
.SYNOPSIS
  VM-01: Windows Server 2025 VM with PowerShell. Creates rg-recipe-vm-01 with a private subnet, an NSG that allows
  RDP from one address (yours), a public IP and one Windows Server 2025 Azure Edition VM with Trusted Launch.
.PARAMETER MyIp
  The only public IPv4 address allowed to reach RDP. Default: the address this computer uses right now.
.PARAMETER VmSize
  Default: Standard_D2als_v6 (2 vCPU, 4 GiB). Needs 2 vCPUs of quota in that family.
.PARAMETER ExpiresInDays
  Written to the resource group's "expires" tag; tools/Remove-ExpiredLabs.ps1 deletes it after that date.
#>
[CmdletBinding()]
param(
    [string]$Location = 'swedencentral',
    [int]$ExpiresInDays = 1,
    [string]$VmSize = 'Standard_D2als_v6',
    [string]$AdminUsername = 'azureuser',
    [string]$MyIp
)
$ErrorActionPreference = 'Stop'
$recipe = 'VM-01'
$rg = 'rg-recipe-vm-01'
$vmName = 'vm-win01'    # Windows computer names stop at 15 characters
$tags = @{
    recipe  = $recipe
    expires = (Get-Date).ToUniversalTime().AddDays($ExpiresInDays).ToString('yyyy-MM-dd')
    source  = 'https://github.com/cloudtales-gr/azure-recipes'
}

if (-not (Get-AzContext)) { Connect-AzAccount | Out-Null }
Write-Host "Subscription: $((Get-AzContext).Subscription.Name)"

if (-not $MyIp) { $MyIp = (Invoke-RestMethod -Uri 'https://api.ipify.org').Trim() }
if ($MyIp -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { throw "Not an IPv4 address: $MyIp" }

# Asked, never written in the script or in your shell history
$password = Read-Host "Password for $AdminUsername (12+ characters)" -AsSecureString
if ($password.Length -lt 12) { throw 'Azure wants at least 12 characters.' }
$credential = [pscredential]::new($AdminUsername, $password)

foreach ($ns in 'Microsoft.Network', 'Microsoft.Compute') {
    if ((Get-AzResourceProvider -ProviderNamespace $ns)[0].RegistrationState -ne 'Registered') {
        Write-Host "Registering $ns ..."
        Register-AzResourceProvider -ProviderNamespace $ns | Out-Null
        while ((Get-AzResourceProvider -ProviderNamespace $ns)[0].RegistrationState -ne 'Registered') { Start-Sleep 10 }
    }
}

New-AzResourceGroup -Name $rg -Location $Location -Tag $tags -Force | Out-Null

# 1. Network: RDP from one address, and a subnet with no implicit internet access
Write-Host 'Creating the network (RDP allowed from your address only) ...'
$rule = New-AzNetworkSecurityRuleConfig -Name 'AllowRdpFromMyIp' -Priority 100 -Direction Inbound -Access Allow `
    -Protocol Tcp -SourceAddressPrefix "$MyIp/32" -SourcePortRange '*' -DestinationAddressPrefix '*' -DestinationPortRange 3389
$nsg = New-AzNetworkSecurityGroup -ResourceGroupName $rg -Location $Location -Name 'nsg-vm01' -SecurityRules $rule -Force
$subnet = New-AzVirtualNetworkSubnetConfig -Name 'snet-vm' -AddressPrefix '10.20.1.0/24' `
    -NetworkSecurityGroup $nsg -DefaultOutboundAccess $false
$vnet = New-AzVirtualNetwork -ResourceGroupName $rg -Location $Location -Name 'vnet-vm01' `
    -AddressPrefix '10.20.0.0/16' -Subnet $subnet -Force
$pip = New-AzPublicIpAddress -ResourceGroupName $rg -Location $Location -Name 'pip-vm01' `
    -Sku Standard -AllocationMethod Static -Force
$nic = New-AzNetworkInterface -ResourceGroupName $rg -Location $Location -Name 'nic-vm01' `
    -SubnetId $vnet.Subnets[0].Id -PublicIpAddressId $pip.Id -Force

# 2. The VM: describe it in memory, then create it with one call
$vm = New-AzVMConfig -VMName $vmName -VMSize $VmSize -SecurityType 'TrustedLaunch'
$vm = Set-AzVMUefi -VM $vm -EnableSecureBoot $true -EnableVtpm $true
$vm = Set-AzVMOperatingSystem -VM $vm -Windows -ComputerName $vmName -Credential $credential -ProvisionVMAgent -EnableAutoUpdate
$vm = Set-AzVMSourceImage -VM $vm -PublisherName 'MicrosoftWindowsServer' -Offer 'WindowsServer' `
    -Skus '2025-datacenter-azure-edition' -Version 'latest'
$vm = Set-AzVMOSDisk -VM $vm -CreateOption FromImage -StorageAccountType 'StandardSSD_LRS' -DeleteOption Delete
$vm = Add-AzVMNetworkInterface -VM $vm -Id $nic.Id -DeleteOption Delete
$vm = Set-AzVMBootDiagnostic -VM $vm -Enable    # managed storage: nothing extra to create

Write-Host "Creating $vmName ($VmSize) ..."
$timer = [Diagnostics.Stopwatch]::StartNew()
New-AzVM -ResourceGroupName $rg -Location $Location -VM $vm | Out-Null
Write-Host ('Created in {0:mm\:ss}' -f $timer.Elapsed)

$ip = (Get-AzPublicIpAddress -ResourceGroupName $rg -Name 'pip-vm01').IpAddress
Write-Host "Connect:  mstsc /v:$ip   (user: $AdminUsername)"
