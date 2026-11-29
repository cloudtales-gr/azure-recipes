#!/usr/bin/env bash
# AI-08: the isolation tests (same as test.ps1). Needs curl and jq.
# 1. cross-tenant read of a stored response  2. tenant spoofed in the body  3. per-tenant token limit
set -euo pipefail
rg="rg-recipe-ai-08"
max="${1:-25}"
gw="$(az deployment group show -g "$rg" -n ai-08 --query properties.outputs.gateway.value -o tsv)"
apim="$(az deployment group show -g "$rg" -n ai-08 --query properties.outputs.apim.value -o tsv)"
model="$(az deployment group show -g "$rg" -n ai-08 --query properties.outputs.model.value -o tsv | cut -d' ' -f1)"
sid="$(az account show --query id -o tsv)"
keyof() {
  az rest --method post --url "https://management.azure.com/subscriptions/$sid/resourceGroups/$rg/providers/Microsoft.ApiManagement/service/$apim/subscriptions/$1/listSecrets?api-version=2024-05-01" \
    --query primaryKey -o tsv
}
ka="$(keyof tenant-a)"; kb="$(keyof tenant-b)"
body="$(mktemp)"
send() {  # key method path [json] -> prints status, body in $body
  if [ $# -ge 4 ]; then
    curl -s -o "$body" -w '%{http_code}' -X "$2" "$gw$3" -H "api-key: $1" -H 'Content-Type: application/json' -d "$4"
  else
    curl -s -o "$body" -w '%{http_code}' -X "$2" "$gw$3" -H "api-key: $1"
  fi
}
ok() { if [ "$1" = 1 ]; then printf '   OK  %s\n' "$2"; else printf '   NO  %s\n' "$2"; fi; }
secret="{\"model\":\"$model\",\"input\":\"Reply with exactly this sentence: Tenant A renewal price is 4,711 EUR.\"}"

echo "1. Can tenant-b read a response that tenant-a created?"
send "$ka" POST /naive/responses "$secret" >/dev/null; id="$(jq -r .id "$body")"
s="$(send "$kb" GET "/naive/responses/$id")"
if [ "$s" = 200 ] && grep -qE '4,?711' "$body"; then leak="LEAK: tenant-a's answer, price included"; else leak=""; fi
echo "   naive     tenant-b GET ${id:0:12}... -> $s $leak"
send "$ka" POST /governed/responses "$secret" >/dev/null; id="$(jq -r .id "$body")"; stored="$(jq -r .store "$body")"
s="$(send "$kb" GET "/governed/responses/$id")"; code="$(jq -r .error.code "$body")"
ok "$([ "$s" = 403 ] && [ "$code" = StoredResponsesDisabled ] && echo 1)" "governed  tenant-b GET -> $s $code (refused by the gateway, the model never saw it)"
ok "$([ "$stored" = false ] && echo 1)" "governed  tenant-a's response was not stored on the shared resource (store: $stored)"

echo; echo "2. Can tenant-a claim to be tenant-b in the request body?"
send "$ka" POST /governed/responses "{\"model\":\"$model\",\"input\":\"Say OK.\",\"metadata\":{\"tenant\":\"tenant-b\"}}" >/dev/null
t="$(jq -r .metadata.tenant "$body")"
ok "$([ "$t" = tenant-a ] && echo 1)" "sent metadata.tenant = tenant-b, recorded as $t"

echo; echo "3. Does tenant-a running out of tokens slow down tenant-b?"
long="{\"model\":\"$model\",\"max_completion_tokens\":300,\"messages\":[{\"role\":\"user\",\"content\":\"Write about 200 words on why cloud networks need segmentation.\"}]}"
hit=""; for n in $(seq 1 "$max"); do
  if [ "$(send "$ka" POST /governed/chat/completions "$long")" = 429 ]; then hit="$n"; break; fi
done
ok "$([ -n "$hit" ] && echo 1)" "tenant-a: 429 Too Many Requests on request ${hit:-none of $max}"
s="$(send "$kb" POST /governed/chat/completions "{\"model\":\"$model\",\"max_completion_tokens\":20,\"messages\":[{\"role\":\"user\",\"content\":\"Say OK.\"}]}")"
ok "$([ "$s" = 200 ] && echo 1)" "tenant-b, straight after: $s"
rm -f "$body"
echo; echo "Token metrics reach Application Insights after a few minutes: run ./metrics.sh"
