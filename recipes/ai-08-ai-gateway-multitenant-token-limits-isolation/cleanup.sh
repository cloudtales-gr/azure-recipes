#!/usr/bin/env bash
# AI-08: deletes the resource group, then purges the soft-deleted API Management service and Foundry resource.
# Both keep their names for 48 hours after a delete; without the purge, deploying the recipe again fails.
set -euo pipefail
rg="rg-recipe-ai-08"
apim="$(az deployment group show -g "$rg" -n ai-08 --query properties.outputs.apim.value -o tsv)"
foundry="$(az deployment group show -g "$rg" -n ai-08 --query properties.outputs.foundry.value -o tsv)"
loc="$(az group show -n "$rg" --query location -o tsv)"
az group delete -n "$rg" --yes
echo "deleted $rg"
az apim deletedservice purge --service-name "$apim" --location "$loc"
echo "purged API Management $apim"
az cognitiveservices account purge -g "$rg" -n "$foundry" -l "$loc"
echo "purged Foundry $foundry"
