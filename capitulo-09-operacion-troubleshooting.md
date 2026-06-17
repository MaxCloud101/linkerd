# Capítulo 9: Operación y Troubleshooting

## Objetivos del capítulo

Al finalizar este capítulo podrás:

- Actualizar Linkerd de forma segura.
- Diagnosticar problemas comunes con la CLI.
- Operar el mesh en producción con buenas prácticas.
- Completar un proyecto integrador con todos los conceptos del curso.

---

## Comandos esenciales de operación

### Health checks

```bash
# Verificación completa del mesh
linkerd check

# Solo plano de control
linkerd check --proxy=false

# Solo proxies (data plane)
linkerd check --proxy

# Pre-instalación (antes de install)
linkerd check --pre
```

### Versiones

```bash
linkerd version
# Cliente vs servidor deben ser compatibles

kubectl get deploy -n linkerd -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.template.spec.containers[0].image}{"\n"}{end}'
```

### Diagnóstico de un pod

```bash
POD=catalogo-6d8f9b7c4-xk2m9
NS=tienda

# Estado del proxy
linkerd diagnostics --help
kubectl exec -n "$NS" "$POD" -c linkerd-proxy -- curl -s localhost:4191/ready
kubectl exec -n "$NS" "$POD" -c linkerd-proxy -- curl -s localhost:4191/live

# Logs del proxy
kubectl logs -n "$NS" "$POD" -c linkerd-proxy --tail=100

# Config inyectada
kubectl get pod -n "$NS" "$POD" -o yaml | grep -A5 "config.linkerd.io"
```

---

## Actualizar Linkerd

### Proceso recomendado

```bash
# 1. Actualizar CLI local
curl -sL https://run.linkerd.io/install | sh

# 2. Verificar compatibilidad
linkerd check --pre

# 3. Actualizar CRDs
linkerd install --crds | kubectl apply -f -

# 4. Actualizar control plane
linkerd upgrade | kubectl apply -f -

# 5. Verificar
linkerd check

# 6. Actualizar extensiones
linkerd viz upgrade | kubectl apply -f -
linkerd jaeger upgrade | kubectl apply -f -
```

### Rolling restart de proxies (data plane)

Tras actualizar el control plane, reinicia workloads para que los sidecars tomen la nueva versión:

```bash
# Reiniciar todos los deployments en un namespace
kubectl rollout restart deployment -n tienda

# Verificar versión del proxy en pods
kubectl get pods -n tienda -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[?(@.name=="linkerd-proxy")].image}{"\n"}{end}'
```

---

## Troubleshooting: guía de problemas comunes

### 1. Pod stuck en Init:0/1 o Init:1/2

**Síntoma**: Pod no arranca, init container `linkerd-init` o CNI pendiente.

```bash
kubectl describe pod -n tienda <pod-name>
kubectl logs -n tienda <pod-name> -c linkerd-init
kubectl get daemonset -n linkerd-cni
```

**Soluciones**:
- Instalar CNI: `linkerd install --cni | kubectl apply -f -`
- Verificar que el nodo tiene permisos iptables/net_admin

### 2. Sidecar no inyectado (1/1 en lugar de 2/2)

```bash
kubectl get namespace tienda --show-labels
kubectl get mutatingwebhookconfiguration | grep linkerd
```

**Soluciones**:
- Añadir label: `kubectl label namespace tienda linkerd.io/inject=enabled`
- O usar: `linkerd inject deployment.yaml | kubectl apply -f -`

### 3. 503 / connect timeout entre servicios

```bash
linkerd viz stat deploy -n tienda
linkerd viz edges deployment -n tienda
linkerd viz tap deploy/catalogo -n tienda --to deploy/stock
```

**Causas comunes**:
- Servicio destino no tiene endpoints ready
- ServerAuthorization bloqueando tráfico
- Timeout demasiado agresivo en ServiceProfile
- Pod destino fuera del mesh (mTLS mismatch)

### 4. Alta latencia inesperada

```bash
linkerd viz top deploy -n tienda
linkerd viz routes deploy/catalogo -n tienda
```

**Investigar**:
- ¿Retries excesivos? Revisar `retryBudget` y success rate
- ¿Pods sobrecargados? `kubectl top pods -n tienda`
- ¿Latencia en app vs proxy? Comparar métricas inbound/outbound

### 5. `linkerd check` falla en identity

```bash
kubectl logs -n linkerd deploy/linkerd-identity --tail=50
# Verificar sincronización de reloj en nodos
```

### 6. Métricas no aparecen en dashboard

```bash
linkerd viz check
kubectl get pods -n linkerd-viz
kubectl port-forward -n linkerd-viz deploy/web 8084:8084
```

---

## Desinstalar Linkerd

```bash
# 1. Eliminar workloads meshed (o quitar inyección)
kubectl delete namespace tienda

# 2. Desinstalar extensiones
linkerd viz uninstall | kubectl delete -f -
linkerd jaeger uninstall | kubectl delete -f -

# 3. Desinstalar control plane
linkerd uninstall | kubectl delete -f -

# 4. Desinstalar CNI y CRDs
linkerd uninstall --cni | kubectl delete -f -
linkerd install --crds | kubectl delete -f -
```

> Elimina workloads meshed **antes** del control plane para evitar pods huérfanos con sidecars.

---

## Buenas prácticas de producción

### Recursos del proxy

```yaml
metadata:
  annotations:
    config.linkerd.io/proxy-cpu-limit: "1"
    config.linkerd.io/proxy-cpu-request: "100m"
    config.linkerd.io/proxy-memory-limit: "250Mi"
    config.linkerd.io/proxy-memory-request: "20Mi"
```

### Alta disponibilidad del control plane

```bash
# Mínimo 2 réplicas en producción (anti-affinity recomendado)
kubectl scale deploy -n linkerd linkerd-destination --replicas=2
kubectl scale deploy -n linkerd linkerd-identity --replicas=2
kubectl scale deploy -n linkerd linkerd-proxy-injector --replicas=2
```

### Monitorización continua

| Qué | Cómo | Frecuencia |
|-----|------|------------|
| Health del mesh | `linkerd check` | Cada hora (automated) |
| Success rate | Grafana alert < 99% | Tiempo real |
| mTLS coverage | `linkerd viz edges` | Diario |
| Version skew | `linkerd version` | Tras cada upgrade |

### GitOps

Versiona en git:

```
infra/
├── linkerd/
│   ├── crds/
│   ├── control-plane/
│   ├── viz/
│   └── values.yaml
├── apps/
│   └── tienda/
│       ├── deployment.yaml
│       ├── serviceprofile.yaml
│       └── traffic-split.yaml
```

---

## Proyecto final: mesh completo

Integra todo lo aprendido desplegando una tienda online production-ready.

### Requisitos

1. Namespace `tienda-prod` con inyección automática
2. 3 servicios: `frontend`, `catalogo`, `stock`
3. ServiceProfiles con retries en `catalogo` y `stock`
4. ServerAuthorization: `stock` solo accesible desde `catalogo-sa`
5. TrafficSplit canary para `catalogo-v2` al 20%
6. Jaeger con sampling 10%
7. Script de auditoría mTLS

### Manifiesto integrador

```yaml
# ejemplos/09-proyecto-final-namespace.yaml
apiVersion: v1
kind: Namespace
metadata:
  name: tienda-prod
  labels:
    linkerd.io/inject: enabled
  annotations:
    config.linkerd.io/trace-collector: collector.linkerd-jaeger:14250
---
# ejemplos/09-proyecto-final-auth.yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: catalogo-sa
  namespace: tienda-prod
---
apiVersion: policy.linkerd.io/v1beta3
kind: Server
metadata:
  name: stock-server
  namespace: tienda-prod
spec:
  podSelector:
    matchLabels:
      app: stock
  port: 8080
  proxyProtocol: HTTP/1
---
apiVersion: policy.linkerd.io/v1beta3
kind: ServerAuthorization
metadata:
  name: stock-from-catalogo
  namespace: tienda-prod
spec:
  server:
    name: stock-server
  client:
    meshTLS:
      serviceAccounts:
        - name: catalogo-sa
          namespace: tienda-prod
---
# ejemplos/09-proyecto-final-canary.yaml
apiVersion: split.smi-spec.io/v1alpha1
kind: TrafficSplit
metadata:
  name: catalogo-canary
  namespace: tienda-prod
spec:
  service: catalogo
  backends:
    - service: catalogo
      weight: 80
    - service: catalogo-v2
      weight: 20
```

### Script de validación del proyecto

```bash
#!/usr/bin/env bash
# ejemplos/09-validar-proyecto.sh
set -euo pipefail

NS=tienda-prod
PASS=0
FAIL=0

check() {
  if eval "$2"; then
    echo "✅ $1"
    PASS=$((PASS + 1))
  else
    echo "❌ $1"
    FAIL=$((FAIL + 1))
  fi
}

check "Namespace existe" "kubectl get namespace $NS"
check "Inyección habilitada" "kubectl get namespace $NS -o jsonpath='{.metadata.labels.linkerd\\.io/inject}' | grep -q enabled"
check "Todos los pods meshed" "[ \$(kubectl get pods -n $NS -o json | jq '[.items[] | select(.spec.containers | length < 2)] | length') -eq 0 ]"
check "linkerd check OK" "linkerd check --namespace $NS 2>&1 | grep -q 'Status check results.*√'"
check "mTLS activo" "linkerd viz edges deployment -n $NS 2>/dev/null | grep -q '√'"
check "TrafficSplit existe" "kubectl get trafficsplit -n $NS 2>/dev/null | grep -q catalogo"
check "ServerAuthorization existe" "kubectl get serverauthorization -n $NS 2>/dev/null | grep -q stock"

echo ""
echo "Resultado: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
```

Ejecutar:

```bash
chmod +x ejemplos/09-validar-proyecto.sh
./ejemplos/09-validar-proyecto.sh
```

---

## Referencias útiles

| Recurso | URL |
|---------|-----|
| Documentación oficial | https://linkerd.io/2/overview/ |
| GitHub | https://github.com/linkerd/linkerd2 |
| Slack community | https://slack.linkerd.io |
| Benchmarks | https://linkerd.io/benchmarks/ |

---

## Ejercicio final

1. Completa el proyecto integrador en `tienda-prod`.
2. Ejecuta el script de validación hasta obtener 0 failures.
3. Simula un fallo en `stock` y documenta cómo lo detectarías con observabilidad.
4. Realiza un upgrade de Linkerd en tu clúster de prueba siguiendo el proceso del capítulo.

---

## Resumen del curso

| Capítulo | Tema clave |
|----------|------------|
| 1 | Qué es un service mesh y por qué Linkerd |
| 2 | Instalación: CRDs, CNI, control plane, viz |
| 3 | Arquitectura: identity, destination, proxy |
| 4 | Inyección de sidecar y despliegue de apps |
| 5 | Observabilidad: métricas, tap, Jaeger |
| 6 | Tráfico: TrafficSplit, HTTPRoute, canary |
| 7 | Seguridad: mTLS, ServerAuthorization |
| 8 | Resiliencia: ServiceProfile, retries, timeouts |
| 9 | Operación, troubleshooting y proyecto final |

¡Felicitaciones por completar el curso de Linkerd!

## Volver al inicio

→ [Capítulo 1: Introducción](./capitulo-01-introduccion-service-mesh.md)
