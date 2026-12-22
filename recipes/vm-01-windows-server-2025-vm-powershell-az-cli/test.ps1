<#
.SYNOPSIS
  VM-01: checks the VM from outside (NSG rule, RDP port) and from inside with Run Command. One line per check: OK or NO.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$rg = 'rg-recipe-vm-01'
if (-not (Get-AzContext)) { Connect-AzAccount | Out-Null }

function Show-Check([bool]$Pass, [string]$Name, [string]$Detail) {
    '{0,-3} {1,-22} {2}' -f $(if ($Pass) { 'OK' } else { 'NO' }), $Name, $Detail
}

$ip = (Get-AzPublicIpAddress -ResourceGroupName $rg -Name 'pip-vm01').IpAddress
$rule = (Get-AzNetworkSecurityGroup -ResourceGroupName $rg -Name 'nsg-vm01').SecurityRules |
    Where-Object { $_.Direction -eq 'Inbound' -and $_.Access -eq 'Allow' }
$source = @($rule.SourceAddressPrefix) -join ','
Show-Check ($source -match '^[\d.]+/32$') 'RDP source' 'one address (/32)'
$nsgCount = @(Get-AzNetworkSecurityGroup -ResourceGroupName $rg).Count
Show-Check ($nsgCount -eq 1) 'NSGs in the group' $nsgCount

$tcp = [Net.Sockets.TcpClient]::new()
try { $open = $tcp.ConnectAsync($ip, 3389).Wait(5000) } catch { $open = $false } finally { $tcp.Dispose() }
Show-Check $open 'RDP from here' $(if ($open) { 'port 3389 answers' } else { 'no answer: did your IP change, or does your network block 3389?' })

# Same script as test.sh. Run Command goes through the Azure agent, not through the network rules.
$inside = @'
param($PublicIp)
function Check($pass, $name, $detail) { '{0,-3} {1,-22} {2}' -f $(if ($pass) { 'OK' } else { 'NO' }), $name, $detail }
$os = Get-CimInstance Win32_OperatingSystem
Check ($os.Caption -match '2025') 'Windows' "$($os.Caption) ($($os.BuildNumber))"
Check (Confirm-SecureBootUEFI) 'Secure Boot' 'on'
Check (Get-Tpm).TpmPresent 'vTPM' 'present'
try { $out = (Invoke-RestMethod 'https://api.ipify.org' -UseBasicParsing -TimeoutSec 15).Trim() } catch { $out = 'none' }
Check ($out -eq $PublicIp) 'Outbound address' 'same as the public IP'
'@
$r = Invoke-AzVMRunCommand -ResourceGroupName $rg -VMName 'vm-win01' -CommandId 'RunPowerShellScript' `
    -ScriptString $inside -Parameter @{ PublicIp = $ip }
($r.Value | Where-Object Code -like '*StdOut*').Message.TrimEnd()
$stderr = ($r.Value | Where-Object Code -like '*StdErr*').Message
if ($stderr) { Write-Warning $stderr }
