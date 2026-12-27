#!/usr/bin/env bash
# Creates strong random secrets in ./secrets (ignored by git).
# Existing files are kept, so running it twice is safe.
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p secrets
chmod 700 secrets   # only you can enter the folder

for name in db_password redis_password jwt_secret internal_token admin_password; do
  file="secrets/$name"
  if [ -s "$file" ]; then
    echo "kept     $file"
    continue
  fi
  bytes=32
  [ "$name" = admin_password ] && bytes=12   # 24 characters, easier to type
  openssl rand -hex "$bytes" | tr -d '\n' > "$file"
  # Compose bind-mounts this file with its host permissions, and the container
  # runs as another user. The 700 folder above is what protects it on the host.
  chmod 644 "$file"
  echo "created  $file"
done
