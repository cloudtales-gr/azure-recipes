#!/usr/bin/env bash
# VM-01: Windows Server 2025 VM with az CLI. Creates rg-recipe-vm-01 with a private subnet, an NSG that allows RDP
# from one address (yours), a public IP and one Windows Server 2025 Azure Edition VM with Trusted Launch.
# Usage: ./deploy.sh [my-ip] [location] [expires-in-days] [vm-size]
# In Cloud Shell, always pass my-ip: the detected address would be Cloud Shell's, not yours.
set -euo pipefail
myip="${1:-$(curl -fsS https://api.ipify.org)}"
location="${2:-swedencentral}"
days="${3:-1}"
vmsize="${4:-Standard_D2als_v6}"
admin="azureuser"
recipe="VM-01"
rg="rg-recipe-vm-01"
vm="vm-win01"   # Windows computer names stop at 15 characters
expires="$(date -u -d "+${days} day" +%F 2>/dev/null || date -u -v+"${days}"d +%F)"

[[ "$myip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || { echo "Not an IPv4 address: $myip" >&2; exit 1; }
az account show --query "{subscription:name}" -o tsv

for ns in Microsoft.Network Microsoft.Compute; do
  if [ "$(az provider show -n "$ns" --query registrationState -o tsv)" != "Registered" ]; then
    echo "Registering $ns ..."
    az provider register -n "$ns" --wait
  fi
done

az group create -n "$rg" -l "$location" \
  --tags recipe="$recipe" expires="$expires" source=https://github.com/cloudtales-gr/azure-recipes -o none

# 1. Network: RDP from one address, and a subnet with no implicit internet access
echo "Creating the network (RDP allowed from your address only) ..."
az network nsg create -g "$rg" -l "$location" -n nsg-vm01 -o none
az network nsg rule create -g "$rg" --nsg-name nsg-vm01 -n AllowRdpFromMyIp --priority 100 \
  --direction Inbound --access Allow --protocol Tcp \
  --source-address-prefixes "$myip/32" --destination-port-ranges 3389 -o none
az network vnet create -g "$rg" -l "$location" -n vnet-vm01 --address-prefixes 10.20.0.0/16 -o none
az network vnet subnet create -g "$rg" --vnet-name vnet-vm01 -n snet-vm --address-prefixes 10.20.1.0/24 \
  --network-security-group nsg-vm01 --default-outbound-access false -o none

# 2. The VM. Azure Edition images support hotpatching, and Azure refuses this VM without --patch-mode.
# --nsg "" matters: without it, az creates a second NSG with RDP open to the whole internet.
# No --admin-password: az asks for it, so it never lands in your shell history.
echo "Creating $vm ($vmsize) ..."
az vm create -g "$rg" -l "$location" -n "$vm" --computer-name "$vm" --size "$vmsize" \
  --image MicrosoftWindowsServer:WindowsServer:2025-datacenter-azure-edition:latest \
  --security-type TrustedLaunch --enable-secure-boot true --enable-vtpm true \
  --enable-agent true --enable-auto-update true --patch-mode AutomaticByPlatform \
  --admin-username "$admin" --authentication-type password \
  --vnet-name vnet-vm01 --subnet snet-vm --nsg "" \
  --public-ip-address pip-vm01 --public-ip-sku Standard \
  --storage-sku StandardSSD_LRS --os-disk-delete-option Delete --nic-delete-option Delete -o none
az vm boot-diagnostics enable -g "$rg" -n "$vm" -o none

ip="$(az network public-ip show -g "$rg" -n pip-vm01 --query ipAddress -o tsv)"
echo "Connect:  mstsc /v:$ip   (user: $admin)"
