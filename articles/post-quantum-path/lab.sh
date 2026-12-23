#!/usr/bin/env bash
# Follows one request through Azure and asks, hop by hop, whether the key exchange is post-quantum:
#   client -> Front Door -> App Service -> Key Vault, Storage, SQL, and Entra ID for the tokens
# Front Door Standard, a B1 plan and three small containers are billed by the hour: run cleanup when you finish.
# Usage: bash lab.sh            Test again: bash lab.sh test            Clean up: bash lab.sh cleanup
#        bash lab.sh net11      switches the App Service app to the built-in .NET 11 and measures it again
set -euo pipefail
rg="rg-article-pq-path"
location="swedencentral"
here="$(cd "$(dirname "$0")" && pwd)"
state="$here/results/deployment.json"
export TRIES="${TRIES:-10}"
export AZURE_CORE_ONLY_SHOW_ERRORS=true

out() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]]["value"])' "$state" "$1"; }

deploy() {
  local build
  echo "Subscription: $(az account show --query name -o tsv)"
  mkdir -p "$here/results"
  for provider in Microsoft.ContainerInstance Microsoft.Cdn Microsoft.Web Microsoft.KeyVault Microsoft.Storage Microsoft.Sql; do
    az provider register -n "$provider" --wait
  done
  az group create -n "$rg" -l "$location" --tags expires="$(date -u -d '+1 day' +%F)" -o none
  echo "Creating the resources (about 5 minutes) ..."
  az deployment group create -g "$rg" -n pq --template-file "$here/main.bicep" \
    --parameters adminObjectId="$(az ad signed-in-user show --query id -o tsv)" \
                 adminName="$(az ad signed-in-user show --query userPrincipalName -o tsv)" \
    --query properties.outputs -o json > "$state"
  echo "Building the app in App Service (about 3 minutes) ..."
  build="$(mktemp -d)"
  (cd "$here/app" && python3 -m zipfile -c "$build/app.zip" app.csproj Program.cs)
  az webapp deploy -g "$rg" -n "$(out appName)" --type zip --src-path "$build/app.zip" -o none
  rm -rf "$build"
}

listener_log() { az container logs -g "$rg" -n ci-listener; }

run_tests() {
  local answer
  echo
  echo "== Measured $(date -u '+%F %H:%M UTC'), resources in $location, $TRIES tries for each group"
  echo
  echo "== 1. What each front end accepts"
  python3 "$here/tls_groups.py" ask \
    "$(out frontDoor)" "$(out app)" "$(out vault)" "$(out blob)" "$(out sql):1433" \
    login.microsoftonline.com management.azure.com graph.microsoft.com cloudtales.gr www.cloudflare.com

  echo
  echo "== 2. What each client offers on its way out"
  for _ in 1 2 3 4 5; do answer="$(curl -sS -m 90 "https://$(out app)/probe" || true)"; done
  echo "App Service:         $answer"
  for name in dotnet-10 dotnet-10-resolute; do
    for _ in $(seq 1 20); do   # the image is large and the first build takes a minute
      answer="$(az container logs -g "$rg" -n "ci-$name" 2>/dev/null | grep '^\.NET' | tail -1 || true)"
      [ -n "$answer" ] && break
      sleep 15
    done
    printf '%-20s %s\n' "$name:" "${answer:-no output, see: az container logs -g $rg -n ci-$name}"
  done
  echo "Waiting for Front Door to reach its origin (up to 45 minutes after the first deployment) ..."
  for _ in $(seq 1 90); do
    for _ in 1 2 3; do curl -s -m 20 -o /dev/null "https://$(out frontDoor)/?$RANDOM" || true; done
    sleep 5
    answer="$(listener_log | grep '"port": 443,' | grep -F "\"sni\": \"$(out listener)\"" || true)"
    [ -n "$answer" ] && break
    sleep 25
  done
  for _ in $(seq 1 20); do curl -s -m 20 -o /dev/null "https://$(out frontDoor)/?$RANDOM" || true; done
  sleep 10
  listener_log > "$here/results/listener.jsonl"
  python3 - "$here/results/listener.jsonl" "$(out listener)" <<'PY'
import json, sys
names = {443: "Front Door to origin", 8443: "App Service, .NET 10", 8444: "container, sdk:10.0", 8445: "container, 10.0-resolute"}
rows = {}
for line in open(sys.argv[1]):
    try:
        r = json.loads(line)
    except ValueError:
        continue
    if r.get("sni") == sys.argv[2]:  # scanners find any public address, but they don't know this name
        rows.setdefault(r["port"], []).append(r)
print(f"\n{'client':<26} {'offers hybrid':<15} {'TLS 1.3':<9} groups, in order")
for port, name in names.items():
    seen = rows.get(port, [])
    if not seen:
        print(f"{name:<26} no connection seen")
        continue
    for groups in sorted({tuple(r["groups"]) for r in seen}):
        same = [r for r in seen if tuple(r["groups"]) == groups]
        hybrid = sum(r["offers_hybrid"] for r in same)
        print(f"{name:<26} {f'{hybrid}/{len(same)}':<15} {'yes' if same[0]['tls13'] else 'no':<9} {', '.join(groups)}")
PY
  echo
  echo "A hop is post-quantum only when the client offers a hybrid group AND the server accepts the same one."
}

net11() {
  local name answer; name="$(out appName)"
  az webapp config appsettings set -g "$rg" -n "$name" --settings DOTNET_ROLL_FORWARD=Major -o none
  az webapp config set -g "$rg" -n "$name" --linux-fx-version "DOTNETCORE|11.0" -o none
  az webapp restart -g "$rg" -n "$name"
  echo "Waiting for the .NET 11 container (the old one answers until it is ready) ..."
  for _ in $(seq 1 40); do
    answer="$(curl -s -m 60 "https://$(out app)/probe" || true)"
    [[ "$answer" == ".NET 11"* ]] && break
    sleep 15
  done
  echo "$answer"
  for _ in 1 2 3 4; do curl -s -m 60 -o /dev/null "https://$(out app)/probe" || true; done
  sleep 5
  listener_log | grep '"port": 8443,' | tail -5
}

case "${1:-all}" in
  all) deploy; run_tests 2>&1 | tee "$here/results/results.txt"
       echo; echo "Saved in results/results.txt. Clean up with: bash lab.sh cleanup" ;;
  test) run_tests 2>&1 | tee "$here/results/results.txt" ;;
  net11) net11 ;;
  cleanup)
    az group delete -n "$rg" --yes
    if [ -f "$state" ]; then az keyvault purge -n "$(out vaultName)" -l "$location"; rm -f "$state"; fi
    echo "deleted $rg and purged the key vault" ;;
  *) echo "Usage: bash lab.sh [test|net11|cleanup]"; exit 1 ;;
esac
