#!/usr/bin/env bash
# AI-08: tokens used per tenant, from the metrics that llm-emit-token-metric sends to Application Insights.
set -euo pipefail
ws="$(az deployment group show -g rg-recipe-ai-08 -n ai-08 --query properties.outputs.workspaceId.value -o tsv)"
az monitor log-analytics query -w "$ws" -o table --analytics-query '
AppMetrics
| where Name in ("Prompt Tokens", "Completion Tokens", "Total Tokens")
| extend Tenant = tostring(Properties.Tenant)
| summarize Tokens = sum(Sum) by Tenant, Name
| order by Tenant asc, Name asc'
