#!/usr/bin/env bash
set -euo pipefail

NS=tienda-prod
PASS=0
FAIL=0

check() {
  if eval "$2"; then
    echo "OK $1"
    PASS=$((PASS + 1))
  else
    echo "FAIL $1"
    FAIL=$((FAIL + 1))
  fi
}

check "Namespace existe" "kubectl get namespace $NS"
check "Inyeccion habilitada" "kubectl get namespace $NS -o jsonpath='{.metadata.labels.linkerd\\.io/inject}' | grep -q enabled"
check "Todos los pods meshed" "[ \$(kubectl get pods -n $NS -o json 2>/dev/null | jq '[.items[] | select(.spec.containers | length < 2)] | length') -eq 0 ]"

echo ""
echo "Resultado: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
