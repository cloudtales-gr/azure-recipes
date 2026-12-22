#!/usr/bin/env bash
# VM-01: deletes everything the recipe created (one resource group).
set -euo pipefail
az group delete -n "rg-recipe-vm-01" --yes
echo "deleted rg-recipe-vm-01"
