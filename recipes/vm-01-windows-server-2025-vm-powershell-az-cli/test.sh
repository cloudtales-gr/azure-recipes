#!/usr/bin/env bash
# VM-01: checks the VM from outside (NSG rule, RDP port) and from inside with Run Command. One line per check: OK or NO.
set -euo pipefail
rg="rg-recipe-vm-01"

check() {  # pass(0/1) name detail
  if [ "$1" -eq 0 ]; then ok=OK; else ok=NO; fi
  printf '%-3s %-22s %s\n' "$ok" "$2" "$3"
}

ip="$(az network public-ip show -g "$rg" -n pip-vm01 --query ipAddress -o tsv)"
source="$(az network nsg show -g "$rg" -n nsg-vm01 \
  --query "securityRules[?direction=='Inbound' && access=='Allow'].sourceAddressPrefix" -o tsv)"
rc=0; [[ "$source" =~ ^[0-9.]+/32$ ]] || rc=1
check $rc "RDP source" "one address (/32)"
nsgs="$(az network nsg list -g "$rg" --query "length(@)" -o tsv)"
rc=0; [ "$nsgs" = 1 ] || rc=1
check $rc "NSGs in the group" "$nsgs"
rc=0; detail="port 3389 answers"
timeout 5 bash -c "</dev/tcp/$ip/3389" 2>/dev/null || { rc=1; detail="no answer (normal from Cloud Shell: it is not your address)"; }
check $rc "RDP from here" "$detail"

# Same script as test.ps1. Run Command goes through the Azure agent, not through the network rules.
# shellcheck disable=SC2016  # PowerShell, expanded on the VM
inside='param($PublicIp)
function Check($pass, $name, $detail) { "{0,-3} {1,-22} {2}" -f $(if ($pass) { "OK" } else { "NO" }), $name, $detail }
$os = Get-CimInstance Win32_OperatingSystem
Check ($os.Caption -match "2025") "Windows" "$($os.Caption) ($($os.BuildNumber))"
Check (Confirm-SecureBootUEFI) "Secure Boot" "on"
Check (Get-Tpm).TpmPresent "vTPM" "present"
try { $out = (Invoke-RestMethod "https://api.ipify.org" -UseBasicParsing -TimeoutSec 15).Trim() } catch { $out = "none" }
Check ($out -eq $PublicIp) "Outbound address" "same as the public IP"'
az vm run-command invoke -g "$rg" -n vm-win01 --command-id RunPowerShellScript \
  --scripts "$inside" --parameters "PublicIp=$ip" --query "value[].message" -o tsv | sed '/^[[:space:]]*$/d'
