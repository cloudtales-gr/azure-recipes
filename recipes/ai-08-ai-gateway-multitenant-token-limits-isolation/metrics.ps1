<#
.SYNOPSIS
  AI-08: tokens used per tenant, from the metrics that llm-emit-token-metric sends to Application Insights.
  Run it a few minutes after test.ps1.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$rg = 'rg-recipe-ai-08'
if (-not (Get-AzContext)) { Connect-AzAccount | Out-Null }
$ws = (Get-AzResourceGroupDeployment -ResourceGroupName $rg -Name 'ai-08').Outputs.workspaceId.Value
$query = @'
AppMetrics
| where Name in ("Prompt Tokens", "Completion Tokens", "Total Tokens")
| extend Tenant = tostring(Properties.Tenant)
| summarize Tokens = sum(Sum) by Tenant, Name
| order by Tenant asc, Name asc
'@
(Invoke-AzOperationalInsightsQuery -WorkspaceId $ws -Query $query).Results | Format-Table Tenant, Name, Tokens -AutoSize
