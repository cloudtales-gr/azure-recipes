#!/usr/bin/env bash
# Second opinion: the same questions, asked by the real OpenSSL 3.5 from a container next to the resources.
# Run it after lab.sh and before the cleanup. The container is deleted at the end.
set -euo pipefail
rg="rg-article-pq-path"
here="$(cd "$(dirname "$0")" && pwd)"
state="$here/results/deployment.json"
export AZURE_CORE_ONLY_SHOW_ERRORS=true
out() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]]["value"])' "$state" "$1"; }

script="$(cat <<'SH'
command -v openssl >/dev/null || { apt-get update -qq && apt-get install -y -qq openssl; } >/dev/null 2>&1
openssl version
try() {  # host:port groups
  alpn=http/1.1; case "$1" in *:1433) alpn=tds/8.0 ;; esac
  got="$(timeout 15 openssl s_client -connect "$1" -servername "${1%:*}" -tls1_3 -alpn "$alpn" -groups "$2" </dev/null 2>&1)"
  if echo "$got" | grep -q '^New, TLSv1.3'; then   # connected: hybrid and classical groups are printed on different lines
    group="$(echo "$got" | sed -nE 's/^(Negotiated TLS1.3 group|Peer Temp Key): (ECDH, )?([^,]+).*/\3/p' | head -1)"
  else
    group="NO ($(echo "$got" | sed -nE 's/.*:error:[0-9A-F]+:[^:]*:[^:]*:([^:]+):.*/\1/p; s/.*(errno=[0-9]+).*/\1/p' | head -1))"
  fi
  echo "$group"
}
for h in $HOSTS; do
  printf '%-52s hybrid only: %-46s classical: %s\n' "$h" \
    "$(try "$h" X25519MLKEM768:SecP256r1MLKEM768:SecP384r1MLKEM1024)" "$(try "$h" X25519:P-256:P-384:P-521)"
done
echo finished
SH
)"
hosts="$(out frontDoor):443 $(out app):443 $(out vault):443 $(out blob):443 $(out sql):1433 login.microsoftonline.com:443 management.azure.com:443 graph.microsoft.com:443 cloudtales.gr:443 www.cloudflare.com:443"

echo "Starting a container with OpenSSL 3.5 (2 to 4 minutes) ..."
az container create -g "$rg" -n ci-openssl --os-type Linux --cpu 1 --memory 1 --restart-policy Never \
  --image mcr.microsoft.com/dotnet/sdk:10.0-resolute --environment-variables HOSTS="$hosts" \
  --command-line "/bin/bash -c 'echo $(base64 -w0 <<<"$script") | base64 -d | bash'" -o none
for _ in $(seq 1 40); do
  log="$(az container logs -g "$rg" -n ci-openssl 2>/dev/null || true)"
  if [[ "$log" == *finished* ]]; then break; fi
  sleep 10
done
echo "== OpenSSL check, $(date -u '+%F %H:%M UTC')" | tee "$here/results/openssl.txt"
echo "$log" | tee -a "$here/results/openssl.txt"
az container delete -g "$rg" -n ci-openssl --yes -o none
