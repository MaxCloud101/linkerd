#!/usr/bin/env bash
set -euo pipefail

NS="${1:-tienda}"

echo "=== Edges (conexiones mTLS) ==="
linkerd viz edges deployment -n "$NS"

echo ""
echo "=== Pods sin sidecar ==="
kubectl get pods -n "$NS" -o json | jq -r '
  .items[] |
  select(.spec.containers | length < 2) |
  .metadata.name
' 2>/dev/null || echo "(ninguno)"

echo ""
echo "=== ServerAuthorizations ==="
kubectl get serverauthorization -n "$NS" 2>/dev/null || echo "(ninguna definida)"
