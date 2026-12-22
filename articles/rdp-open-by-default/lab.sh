#!/usr/bin/env bash
# Two checks for "The default that opens RDP to the internet". Creates no VM, so it costs nothing:
#   1. the security type az vm create asks for when you don't name one, in Azure CLI 2.83.0 and in the installed version
#   2. an Azure Policy that denies inbound RDP from the internet, tried against five rules and one default az vm create
# Usage: bash lab.sh            Clean up: bash lab.sh cleanup
set -euo pipefail
rg="rg-article-rdp-default"
location="swedencentral"
policy="deny-rdp-from-internet"
here="$(cd "$(dirname "$0")" && pwd)"
venv="$HOME/.cache/az-2.83.0"

if [ "${1:-}" = "cleanup" ]; then
  id="$(az group show -n "$rg" --query id -o tsv)"
  az policy assignment delete -n "$policy" --scope "$id"
  az policy definition delete -n "$policy"
  az group delete -n "$rg" --yes
  rm -rf "$venv"
  echo "deleted $rg, the policy and the old CLI"
  exit 0
fi

# A default az vm create, as in the quick guides. --validate checks it with Azure and creates nothing.
password="Lab-$(head -c 18 /dev/urandom | base64 | tr -d '/+=')-9z"
default_vm() {  # az-binary [extra arguments]
  local bin="$1"; shift
  "$bin" vm create -g "$rg" -n vm-default --size Standard_D2als_v6 \
    --image MicrosoftWindowsServer:WindowsServer:2025-datacenter-azure-edition:latest \
    --admin-username azureuser --admin-password "$password" --validate "$@" 2>&1
}

echo "Subscription: $(az account show --query name -o tsv)"
az group create -n "$rg" -l "$location" --tags expires="$(date -u -d '+1 day' +%F)" -o none

echo
echo "== 1. Security type requested by a default az vm create"
security() {  # az-binary
  local out version
  version="$("$1" version --query '"azure-cli"' -o tsv 2>/dev/null)"
  out="$(default_vm "$1" --debug | grep -oE '"securityType": *"[A-Za-z]+"' | sort -u | grep -oE '[A-Za-z]+"$' | tr -d '"' || true)"
  printf 'Azure CLI %-8s %s\n' "$version" "${out:-(none requested)}"
}
if [ ! -x "$venv/bin/az" ]; then
  echo "Installing Azure CLI 2.83.0 next to yours (a few minutes) ..."
  for python in python3 /opt/az/bin/python3; do   # the second one comes with the az package on Ubuntu and Debian
    rm -rf "$venv"
    if "$python" -m venv "$venv" >/dev/null 2>&1 && "$venv/bin/pip" install -q 'azure-cli==2.83.0' setuptools; then break; fi
    rm -rf "$venv"
  done
fi
if [ -x "$venv/bin/az" ]; then security "$venv/bin/az"; else echo "Azure CLI 2.83.0  skipped (sudo apt install python3-venv, then run again)"; fi
security az

echo
echo "== 2. Azure Policy: deny inbound RDP from the internet"
az network nsg create -g "$rg" -n nsg-test -o none
az policy definition create -n "$policy" --display-name "Deny inbound RDP from the internet" \
  --mode All --rules "$here/$policy.json" -o none
az policy assignment create -n "$policy" --policy "$policy" --scope "$(az group show -n "$rg" --query id -o tsv)" -o none

verdict() {  # name command...
  local name="$1" out; shift
  if out="$("$@" 2>&1)"; then printf '%-34s allowed\n' "$name"
  elif grep -q RequestDisallowedByPolicy <<<"$out"; then printf '%-34s DENIED by policy\n' "$name"
  else printf '%-34s ERROR\n%s\n' "$name" "$(tail -c 600 <<<"$out")"; fi
}
rule() {  # source port
  az network nsg rule create -g "$rg" --nsg-name nsg-test -n test --priority 100 --direction Inbound \
    --access Allow --protocol Tcp --source-address-prefixes "$1" --destination-port-ranges "$2" -o none
}

nsg_with_rule() {  # port: one request that creates an NSG with the rule already inside, as az vm create does
  az rest --method put --url "$(az group show -n "$rg" --query id -o tsv)/providers/Microsoft.Network/networkSecurityGroups/nsg-inline?api-version=2024-05-01" \
    --body "{\"location\":\"$location\",\"properties\":{\"securityRules\":[{\"name\":\"test\",\"properties\":{\"priority\":100,\"direction\":\"Inbound\",\"access\":\"Allow\",\"protocol\":\"Tcp\",\"sourceAddressPrefix\":\"*\",\"sourcePortRange\":\"*\",\"destinationAddressPrefix\":\"*\",\"destinationPortRange\":\"$1\"}}]}}" -o none
}

echo "Waiting for the assignment to take effect (5 to 20 minutes) ..."
for _ in $(seq 1 30); do
  if rule '*' 3000-4000 2>/dev/null; then
    az network nsg rule delete -g "$rg" --nsg-name nsg-test -n test
    sleep 20
  else break; fi
done
verdict 'RDP from *'                    rule '*' 3389
verdict 'RDP from Internet'             rule Internet 3389
verdict 'ports 3000-4000 from *'        rule '*' 3000-4000
verdict 'NSG with 3000-4000 inside'     nsg_with_rule 3000-4000
verdict 'RDP from one address (/32)'    rule 203.0.113.10/32 3389
verdict 'az vm create, all defaults'    default_vm az
echo
echo "Done. Clean up with: bash lab.sh cleanup"
