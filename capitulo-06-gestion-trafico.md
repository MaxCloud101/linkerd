# Capítulo 6: Gestión de Tráfico

## Objetivos del capítulo

Al finalizar este capítulo podrás:

- Dividir tráfico entre versiones (canary / blue-green).
- Configurar timeouts y reintentos con HTTPRoute.
- Usar TrafficSplit para despliegues graduales.
- Entender cuándo usar cada recurso de policy de Linkerd.

---

## Recursos de policy en Linkerd 2.14+

Linkerd moderno usa la **Gateway API** y CRDs propios de policy:

| Recurso | Propósito |
|---------|-----------|
| `HTTPRoute` | Rutas, timeouts, retries, backends |
| `TrafficSplit` | División de tráfico entre servicios (canary) |
| `Server` | Define qué puertos/protocolos acepta un workload |
| `ServerAuthorization` | Quién puede conectarse a un Server (ACL) |
| `ServiceProfile` | Rutas legacy + retries/timeouts por ruta |

---

## Traffic Splitting (canary deployment)

Escenario: desplegar `catalogo-v2` y enviar 10% del tráfico mientras validamos.

### Paso 1: Desplegar versión canary

```yaml
# ejemplos/06-catalogo-v2.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: catalogo-v2
  namespace: tienda
spec:
  replicas: 1
  selector:
    matchLabels:
      app: catalogo
      version: v2
  template:
    metadata:
      labels:
        app: catalogo
        version: v2
    spec:
      containers:
        - name: catalogo
          image: hashicorp/http-echo:1.0
          args:
            - "-text=Catalogo V2 - NUEVA VERSION"
            - "-listen=:8080"
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: catalogo-v2
  namespace: tienda
spec:
  selector:
    app: catalogo
    version: v2
  ports:
    - port: 8080
      targetPort: 8080
```

### Paso 2: Crear TrafficSplit

```yaml
# ejemplos/06-traffic-split.yaml
apiVersion: split.smi-spec.io/v1alpha1
kind: TrafficSplit
metadata:
  name: catalogo-canary
  namespace: tienda
spec:
  service: catalogo
  backends:
    - service: catalogo
      weight: 90
    - service: catalogo-v2
      weight: 10
```

Aplicar:

```bash
kubectl apply -f ejemplos/06-catalogo-v2.yaml
kubectl apply -f ejemplos/06-traffic-split.yaml
```

### Paso 3: Verificar distribución

```bash
# Generar 100 requests y contar respuestas
for i in $(seq 1 100); do
  kubectl run curl-test-$i --rm -i --restart=Never \
    --image=curlimages/curl:latest \
    -n tienda -- \
    curl -s http://catalogo.tienda.svc.cluster.local:8080/
done 2>/dev/null | grep -c "V2"
# Esperado: ~10 respuestas con "V2"
```

Monitorear en dashboard:

```bash
linkerd viz stat deploy/catalogo -n tienda
linkerd viz stat deploy/catalogo-v2 -n tienda
```

### Progresión canary

```yaml
# 50/50
spec:
  backends:
    - service: catalogo
      weight: 50
    - service: catalogo-v2
      weight: 50

# 100% a v2 (cutover)
spec:
  backends:
    - service: catalogo-v2
      weight: 100
```

---

## HTTPRoute: timeouts y retries

```yaml
# ejemplos/06-httproute-retries.yaml
apiVersion: policy.linkerd.io/v1beta3
kind: HTTPRoute
metadata:
  name: catalogo-route
  namespace: tienda
spec:
  parentRefs:
    - name: catalogo
      kind: Service
      group: core
      port: 8080
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /
      backendRefs:
        - name: catalogo
          port: 8080
      timeouts:
        request: 5s
      retry:
        attempts: 3
        conditions:
          - "5xx"
          - "reset"
          - "connect-failure"
```

Aplicar y verificar:

```bash
kubectl apply -f ejemplos/06-httproute-retries.yaml
linkerd viz routes deploy/catalogo -n tienda
```

---

## Server y ServerAuthorization

Define **qué tráfico acepta** un workload y **quién puede conectarse**.

### Server: puertos expuestos

```yaml
# ejemplos/06-server.yaml
apiVersion: policy.linkerd.io/v1beta3
kind: Server
metadata:
  name: catalogo-server
  namespace: tienda
spec:
  podSelector:
    matchLabels:
      app: catalogo
  port: 8080
  proxyProtocol: HTTP/1
```

### ServerAuthorization: permitir solo frontend

```yaml
# ejemplos/06-server-auth.yaml
apiVersion: policy.linkerd.io/v1beta3
kind: ServerAuthorization
metadata:
  name: catalogo-from-frontend
  namespace: tienda
spec:
  server:
    name: catalogo-server
  client:
    meshTLS:
      identities:
        - "*.tienda.serviceaccount.identity.linkerd.cluster.local"
    # Restringir a un SA específico:
    # unauthenticated: false
  # Solo pods con este ServiceAccount pueden conectar:
  # client:
  #   meshTLS:
  #     serviceAccounts:
  #       - name: frontend
  #         namespace: tienda
```

> **Nota**: en producción, restringe `ServerAuthorization` al mínimo necesario (principio de menor privilegio).

---

## Balanceo de carga

Linkerd balancea automáticamente entre réplicas usando **EWMA** (Exponentially Weighted Moving Average) — envía tráfico preferentemente a pods con menor latencia.

Verificar réplicas:

```bash
kubectl scale deployment/catalogo -n tienda --replicas=3
linkerd viz stat deploy/catalogo -n tienda --from deploy/frontend
```

No necesitas configuración extra: el proxy distribuye tráfico entre endpoints del Service.

---

## Circuit breaking (limitaciones)

Linkerd **no implementa circuit breaker clásico** como Istio. En su lugar, combina:

- **Retries** con backoff (HTTPRoute / ServiceProfile)
- **Timeouts** agresivos
- **Balanceo EWMA** que evita pods lentos

Para simular degradación y observar comportamiento:

```bash
# Inyectar latencia con fault injection (requiere ServiceProfile)
# Ver capítulo 8 para ServiceProfile con isRetryable
```

---

## Ejemplo completo: despliegue blue-green

```bash
#!/usr/bin/env bash
# ejemplos/06-canary-rollout.sh
set -euo pipefail

NS=tienda
WEIGHT_V2="${1:-10}"

echo "==> Desplegando catalogo-v2..."
kubectl apply -f "$(dirname "$0")/06-catalogo-v2.yaml"

echo "==> Configurando split ${WEIGHT_V2}% v2 / $((100 - WEIGHT_V2))% v1..."
cat <<EOF | kubectl apply -f -
apiVersion: split.smi-spec.io/v1alpha1
kind: TrafficSplit
metadata:
  name: catalogo-canary
  namespace: $NS
spec:
  service: catalogo
  backends:
    - service: catalogo
      weight: $((100 - WEIGHT_V2))
    - service: catalogo-v2
      weight: $WEIGHT_V2
EOF

echo "==> Estadísticas:"
linkerd viz stat deploy -n "$NS" | grep catalogo

echo "✅ Canary al ${WEIGHT_V2}%"
echo "   Para promover: ./06-canary-rollout.sh 100"
```

Uso:

```bash
chmod +x ejemplos/06-canary-rollout.sh
./ejemplos/06-canary-rollout.sh 10   # 10% canary
./ejemplos/06-canary-rollout.sh 50   # 50% canary
./ejemplos/06-canary-rollout.sh 100  # cutover completo
```

---

## Comparativa de estrategias

| Estrategia | Recurso | Caso de uso |
|------------|---------|-------------|
| Canary gradual | TrafficSplit | Validar nueva versión con % real de tráfico |
| Blue-green | TrafficSplit (0/100 → 100/0) | Cutover instantáneo tras validación |
| A/B testing | TrafficSplit + headers | Experimentos por segmento (avanzado) |
| Resiliencia | HTTPRoute retries/timeouts | Fallos transitorios de red |
| Zero-trust | Server + ServerAuthorization | Solo servicios autorizados se comunican |

---

## Ejercicio práctico

1. Despliega `catalogo-v2` y configura TrafficSplit 90/10.
2. Genera 50 requests y estima el % que llega a v2.
3. Crea un HTTPRoute con timeout de 2s y 2 retries.
4. Escala `catalogo` a 3 réplicas y observa distribución en `linkerd viz top`.

---

## Resumen

- **TrafficSplit** divide tráfico entre servicios (canary, blue-green).
- **HTTPRoute** define timeouts, retries y backends por ruta.
- **Server/ServerAuthorization** controlan acceso L4/L7 al workload.
- Linkerd balancea con EWMA sin configuración adicional.

## Siguiente paso

→ [Capítulo 7: Seguridad y mTLS](./capitulo-07-seguridad-mtls.md)
