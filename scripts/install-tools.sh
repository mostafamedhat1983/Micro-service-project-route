#!/usr/bin/env bash
# Installs pinned security tools and verifies each checksum before using it.
# The same script runs on your PC and in CI, so both use identical versions.
set -euo pipefail
BIN=${BIN:-$HOME/.local/bin}
mkdir -p "$BIN"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
GH=https://github.com

get() { # name, sha256, url
  curl -fsSL --retry 3 -o "$tmp/file" "$3"
  echo "$2  $tmp/file" | sha256sum -c --quiet
  case "$3" in
    *.tar.gz) tar -xzf "$tmp/file" -C "$tmp" "$1"; install -m 755 "$tmp/$1" "$BIN/$1" ;;
    *) install -m 755 "$tmp/file" "$BIN/$1" ;;
  esac
  echo "installed $1"
}

get trivy c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6 \
  $GH/aquasecurity/trivy/releases/download/v0.77.0/trivy_0.77.0_Linux-64bit.tar.gz
get gitleaks 551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb \
  $GH/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz
get hadolint f6b18723466c74b16396a3d9a7018a7822592978a7246ddb6f4e2de1357706b3 \
  $GH/hadolint/hadolint/releases/download/v2.17.0/hadolint-linux-x86_64
get kubeconform 9bc2bffbf71f261128533edaf912153948b7ff238f9a531ae6d34466ec287883 \
  $GH/yannh/kubeconform/releases/download/v0.8.0/kubeconform-linux-amd64.tar.gz
get kube-linter 1a6d8419b11971372971fdbc22682b684ebfb7cf1c39591662d1b6ca736c41df \
  $GH/stackrox/kube-linter/releases/download/v0.8.3/kube-linter-linux.tar.gz
get actionlint 8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8 \
  $GH/rhysd/actionlint/releases/download/v1.7.12/actionlint_1.7.12_linux_amd64.tar.gz
get cosign 51c91de4d1a42872db0067b48518175e8cb08f6c1d53c21bdc8cb1c552f53afe \
  $GH/sigstore/cosign/releases/download/v3.1.7/cosign-linux-amd64
