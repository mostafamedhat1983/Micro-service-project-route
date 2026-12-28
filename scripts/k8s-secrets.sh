#!/usr/bin/env bash
# Creates the namespace and every Secret the chart needs. Values are read from
# files, so they never appear in git, in a manifest or in your shell history.
#   GHCR_USER=me GHCR_TOKEN=... ./scripts/k8s-secrets.sh
set -euo pipefail
cd "$(dirname "$0")/.."
: "${GHCR_USER:?set GHCR_USER}" "${GHCR_TOKEN:?set GHCR_TOKEN (read:packages is enough)}"
HOST=${HOST:-microshop.localhost}
apply() { kubectl create "$@" --dry-run=client -o yaml | kubectl apply -f -; }

./scripts/gen-secrets.sh
kubectl apply -f k8s/namespace.yaml

apply secret generic microshop-secrets -n microshop --from-file=secrets/

# Pull credentials for the private registry, passed through a private temp file.
tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
auth=$(printf '%s:%s' "$GHCR_USER" "$GHCR_TOKEN" | base64 -w0)
printf '{"auths":{"ghcr.io":{"auth":"%s"}}}' "$auth" > "$tmp"
apply secret generic ghcr-pull -n microshop \
  --type=kubernetes.io/dockerconfigjson --from-file=.dockerconfigjson="$tmp"

# Self-signed certificate for local TLS. In production, cert-manager does this.
if [ ! -f certs/tls.crt ]; then
  mkdir -p certs && chmod 700 certs
  openssl req -x509 -newkey rsa:2048 -nodes -days 90 -subj "/CN=$HOST" \
    -addext "subjectAltName=DNS:$HOST" -keyout certs/tls.key -out certs/tls.crt 2>/dev/null
fi
apply secret tls microshop-tls -n microshop --cert=certs/tls.crt --key=certs/tls.key
