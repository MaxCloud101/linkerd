#!/usr/bin/env bash
set -euo pipefail

NS=tienda
EJEMPLOS="$(dirname "$0")"

echo "==> Creando namespace meshed..."
kubectl apply -f "$EJEMPLOS/04-namespace-meshed.yaml"

echo "==> Desplegando microservicios..."
kubectl apply -f "$EJEMPLOS/04-app-frontend.yaml"
kubectl apply -f "$EJEMPLOS/04-app-catalogo.yaml"
kubectl apply -f "$EJEMPLOS/04-app-stock.yaml"

echo "==> Esperando pods..."
kubectl wait --for=condition=Ready pod \
  -l 'app in (frontend,catalogo,stock)' \
  -n "$NS" --timeout=120s

echo "==> Verificando sidecars..."
NOT_MESHED=$(kubectl get pods -n "$NS" -o json | \
  jq '[.items[] | select(.spec.containers | length < 2)] | length')
if [ "$NOT_MESHED" -gt 0 ]; then
  echo "Hay pods sin sidecar inyectado"
  exit 1
fi

echo "==> Estadísticas del mesh:"
linkerd viz stat deploy -n "$NS"

echo "Despliegue completado"
