#!/usr/bin/env bash
# Proves the NetworkPolicies are enforced: one allowed path, three blocked ones.
set -euo pipefail

try() { # from-deployment, host, port, expected result
  local got
  got=$(kubectl exec -n microshop "deploy/$1" -- /nodejs/bin/node -e "
    const s = require('net').connect($3, '$2');
    s.setTimeout(3000);
    s.on('connect', () => { console.log('open'); process.exit(); });
    s.on('timeout', () => { console.log('blocked'); process.exit(); });
    s.on('error', () => { console.log('blocked'); process.exit(); });")
  printf '%-22s -> %-22s %-8s (expected %s)\n' "$1" "$2:$3" "$got" "$4"
  [ "$got" = "$4" ]
}

try order-service        product-service 3002 open
try gateway              postgres        5432 blocked
try notification-service order-service   3003 blocked
try user-service         1.1.1.1         443  blocked
echo "NetworkPolicies are enforced"
