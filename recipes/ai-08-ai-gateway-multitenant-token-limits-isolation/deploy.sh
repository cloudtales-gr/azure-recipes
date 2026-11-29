#!/usr/bin/env bash
# AI-08: AI gateway for a multitenant app. Creates rg-recipe-ai-08 and deploys main.bicep into it:
# one Foundry resource and model deployment (no keys), API Management Basic v2 with a naive and a governed API,
# two tenant subscriptions, and Application Insights for per-tenant token metrics.
# Cost: API Management Basic v2 is billed by the hour (roughly EUR 0.20). Run cleanup.sh the same day.
# Usage: ./deploy.sh [location] [expires-in-days]
set -euo pipefail
location="${1:-swedencentral}"
days="${2:-1}"
recipe="AI-08"
rg="rg-recipe-ai-08"
expires="$(date -u -d "+${days} day" +%F 2>/dev/null || date -u -v+"${days}"d +%F)"
here="$(cd "$(dirname "$0")" && pwd)"

az account show --query "{subscription:name}" -o tsv
for ns in Microsoft.CognitiveServices Microsoft.ApiManagement Microsoft.Insights Microsoft.OperationalInsights; do
  if [ "$(az provider show -n "$ns" --query registrationState -o tsv)" != "Registered" ]; then
    echo "Registering $ns ..."
    az provider register -n "$ns" --wait
  fi
done

# Pick the first preferred model that this region sells as GlobalStandard, newest version
pick=""
for m in gpt-4.1-mini gpt-4o-mini gpt-5-mini gpt-4.1-nano; do
  pick="$(az cognitiveservices model list -l "$location" \
    --query "[?model.format=='OpenAI' && model.name=='$m' && contains(model.skus[].name, 'GlobalStandard')].model.version | sort(@) | [-1]" -o tsv)"
  if [ -n "$pick" ]; then model="$m"; version="$pick"; break; fi
done
[ -n "$pick" ] || { echo "No preferred model is offered as GlobalStandard in $location" >&2; exit 1; }
echo "Model: $model $version"

az group create -n "$rg" -l "$location" \
  --tags recipe="$recipe" expires="$expires" source=https://github.com/cloudtales-gr/azure-recipes -o none
echo "Deploying (API Management Basic v2 takes 5 to 15 minutes) ..."
az deployment group create -g "$rg" -n ai-08 -f "$here/main.bicep" \
  -p location="$location" modelName="$model" modelVersion="$version" \
  --query "properties.outputs.{gateway:gateway.value, apim:apim.value, foundry:foundry.value, model:model.value}" -o table
echo
echo "Wait two minutes for the role assignment to reach the model, then run ./test.sh"
