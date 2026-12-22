# VM-01: Windows Server 2025 VM with PowerShell and az CLI

Article: <https://cloudtales.gr/recipes/virtual-machines/vm-01-windows-server-2025-vm-powershell-az-cli/>

What this deploys: one Windows Server 2025 Datacenter Azure Edition VM with Trusted Launch, in a private subnet, with
a public IP and an NSG that lets only your address reach RDP. The PowerShell and az CLI scripts build the same thing.

## Run it

```powershell
# PowerShell 7 + Az module (recipe GOV-02 installs both)
./deploy.ps1                      # asks for the admin password; allows RDP from your current address
./test.ps1                        # seven checks, OK / NO per line
./cleanup.ps1                     # deletes the resource group
```

```bash
# Bash + Azure CLI. In Cloud Shell pass your own address: ./deploy.sh 203.0.113.10
./deploy.sh
./test.sh
./cleanup.sh
```

| | |
| --- | --- |
| Time | ~20 min |
| Lab cost | about USD 0.18 an hour for the D2als_v6 VM, plus a little for the disk and public IP; clean up the same day |
| Tested | Dec 2026 |

Every resource sits in one resource group tagged `recipe=VM-01` and `expires=<date>`; `tools/Remove-ExpiredLabs.ps1` deletes what you forgot.
