# AI-08: AI gateway for a multitenant app: per-tenant token limits and isolation tests

Article: <https://cloudtales.gr/recipes/ai/ai-08-ai-gateway-multitenant-token-limits-isolation/>

What this deploys: one Microsoft Foundry resource and model deployment shared by two tenants, behind
API Management Basic v2 with two APIs over the same model: `/naive` (pass-through) and `/governed`
(tenant from the APIM subscription, per-tenant token limit and metrics, no stored responses).
No keys to the model: local auth is disabled and APIM calls it with its managed identity.

![Architecture: two tenants, API Management with a naive and a governed API, one Foundry deployment with no keys](architecture.svg)

## Run it

```powershell
# PowerShell 7 + Az module (recipe GOV-02 installs both)
./deploy.ps1                      # Sweden Central, resource group rg-recipe-ai-08, expires tomorrow
./test.ps1                        # three isolation tests, OK / NO per line
./metrics.ps1                     # tokens per tenant, a few minutes later
./cleanup.ps1                     # deletes the resource group and purges the soft-deleted services
```

```bash
# Bash + Azure CLI + jq
./deploy.sh
./test.sh
./metrics.sh
./cleanup.sh
```

| | |
| --- | --- |
| Time | ~40 min (API Management takes 5 to 15 of them) |
| Lab cost | under EUR 1 if you clean up the same day (API Management Basic v2 by the hour, a few cents of tokens) |
| Tested | Nov 2026, Sweden Central, gpt-4.1-mini 2025-04-14: all tests OK, tenant-a 429 on request 12 |

Every resource sits in one resource group tagged `recipe=AI-08` and `expires=<date>`; `tools/Remove-ExpiredLabs.ps1` deletes what you forgot.
Run `cleanup` rather than deleting the group by hand: API Management and Foundry are soft-deleted and keep their names for 48 hours.
