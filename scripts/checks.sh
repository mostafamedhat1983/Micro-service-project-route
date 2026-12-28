#!/usr/bin/env bash
# Fast checks that need no running containers. Used by pre-commit and by CI.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "== gitleaks: secrets in the whole git history"
gitleaks git --redact --no-banner .

echo "== hadolint: Dockerfile"
hadolint Dockerfile

echo "== actionlint: GitHub Actions workflows"
actionlint

echo "== trivy: vulnerable dependencies"
trivy fs --quiet --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 .

echo "== helm: render the chart, then validate and lint the result"
# The .yaml ending matters: without it, the tools silently skip the file.
out=$(mktemp --suffix=.yaml); trap 'rm -f "$out"' EXIT
helm template microshop helm/microshop -n microshop \
  --set image.registry=ghcr.io/example --set image.tag=0000000 > "$out"
kubeconform -strict -summary -kubernetes-version 1.37.0 "$out" k8s/namespace.yaml
kube-linter lint "$out"
echo "All checks passed"
