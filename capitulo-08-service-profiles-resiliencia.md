# Capítulo 8: Service Profiles y Resiliencia

## Objetivos del capítulo

Al finalizar este capítulo podrás:

- Definir ServiceProfiles para rutas HTTP granulares.
- Configurar retries, timeouts y budgets de reintentos.
- Mejorar la tolerancia a fallos sin modificar código de aplicación.
- Combinar ServiceProfile con HTTPRoute según el caso.

---

## ¿Qué es un ServiceProfile?

Un **ServiceProfile** es un CRD de Linkerd que describe el comportamiento de un servicio remoto desde la perspectiva de un cliente en el mesh:

- Rutas HTTP conocidas (para métricas por ruta)
- Timeouts por ruta
- Política de retries
- Response classes (2xx, 5xx, etc.)

```
Cliente (catalogo)                    Servicio (stock)
     │                                       │
     │  ServiceProfile: stock.tienda.svc...  │
     │  - GET /api/inventory → timeout 3s    │
     │  - retry budget 20%                   │
     └──────────────► linkerd-proxy ────────►│
```

> El nombre del ServiceProfile **debe coincidir** con el FQDN del servicio: `<service>.<namespace>.svc.cluster.local`

---

## ServiceProfile básico

```yaml
# ejemplos/08-serviceprofile-stock.yaml
apiVersion: linkerd.io/v1alpha2
kind: ServiceProfile
metadata:
  name: stock.tienda.svc.cluster.local
  namespace: tienda
spec:
  routes:
    - name: GET /
      condition:
        method: GET
        pathRegex: /
      responseClasses:
        - condition:
            status:
              min: 200
              max: 299
          isSuccess: true
        - condition:
            status:
              min: 500
              max: 599
          isFailure: true
          isRetryable: true
      timeout: 3s

    - name: GET /health
      condition:
        method: GET
        pathRegex: /health
      timeout: 1s
```

Aplicar:

```bash
kubectl apply -f ejemplos/08-serviceprofile-stock.yaml
linkerd viz routes deploy/catalogo -n tienda --to deploy/stock
```

Salida:

```
ROUTE         METHOD   SUCCESS   RPS   LATENCY_P50   LATENCY_P99
GET /         GET      100.00%  2.0/s        4ms          12ms
GET /health   GET      100.00%  0.5/s        2ms           5ms
```

---

## Retries con ServiceProfile

```yaml
# ejemplos/08-serviceprofile-retries.yaml
apiVersion: linkerd.io/v1alpha2
kind: ServiceProfile
metadata:
  name: catalogo.tienda.svc.cluster.local
  namespace: tienda
spec:
  retryBudget:
    retryRatio: 0.2        # Máx 20% de requests extra por retries
    minRetriesPerSecond: 10
    ttl: 10s
  routes:
    - name: GET /
      condition:
        method: GET
        pathRegex: /
      responseClasses:
        - condition:
            status:
              min: 500
              max: 599
          isFailure: true
          isRetryable: true
        - condition:
            status:
              min: 408
              max: 408
          isFailure: true
          isRetryable: true
      timeout: 5s
```

### Retry budget explicado

| Campo | Significado |
|-------|-------------|
| `retryRatio: 0.2` | Como máximo 20% del tráfico puede ser reintentos |
| `minRetriesPerSecond: 10` | Garantiza al menos 10 retries/s en picos |
| `ttl: 10s` | Ventana de tiempo para calcular el budget |

Esto evita **retry storms** cuando un servicio cae.

---

## Timeouts en capas

Puedes definir timeouts en varios niveles:

```yaml
# 1. ServiceProfile (por ruta)
spec:
  routes:
    - name: POST /checkout
      timeout: 10s

# 2. HTTPRoute (Gateway API - capítulo 6)
spec:
  rules:
    - timeouts:
        request: 10s

# 3. Anotación en pod (global outbound)
metadata:
  annotations:
    config.linkerd.io/proxy-outbound-connect-timeout: 5s
```

**Regla práctica**: el timeout del cliente debe ser **mayor** que la suma de timeouts downstream + retries.

---

## Simular fallos y observar retries

Despliega un servicio que falle intermitentemente:

```yaml
# ejemplos/08-flaky-service.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: flaky
  namespace: tienda
spec:
  replicas: 1
  selector:
    matchLabels:
      app: flaky
  template:
    metadata:
      labels:
        app: flaky
    spec:
      containers:
        - name: flaky
          image: busybox:1.36
          command:
            - /bin/sh
            - -c
            - |
              count=0
              while true; do
                count=$((count + 1))
                if [ $((count % 3)) -eq 0 ]; then
                  echo "HTTP/1.1 500 Internal Server Error"
                  echo "Content-Length: 0"
                  echo ""
                else
                  echo "HTTP/1.1 200 OK"
                  echo "Content-Type: text/plain"
                  echo "Content-Length: 2"
                  echo ""
                  echo "OK"
                fi
              done | nc -l -p 8080
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: flaky
  namespace: tienda
spec:
  selector:
    app: flaky
  ports:
    - port: 8080
      targetPort: 8080
```

ServiceProfile con retries:

```yaml
# ejemplos/08-serviceprofile-flaky.yaml
apiVersion: linkerd.io/v1alpha2
kind: ServiceProfile
metadata:
  name: flaky.tienda.svc.cluster.local
  namespace: tienda
spec:
  retryBudget:
    retryRatio: 0.5
    minRetriesPerSecond: 5
    ttl: 10s
  routes:
    - name: GET /
      condition:
        method: GET
        pathRegex: /
      responseClasses:
        - condition:
            status:
              min: 500
              max: 599
          isFailure: true
          isRetryable: true
      timeout: 2s
```

Probar:

```bash
kubectl apply -f ejemplos/08-flaky-service.yaml
kubectl apply -f ejemplos/08-serviceprofile-flaky.yaml

# Generar tráfico desde catalogo
for i in $(seq 1 30); do
  kubectl exec -n tienda deploy/catalogo -c catalogo -- \
    wget -qO- http://flaky.tienda.svc.cluster.local:8080/ 2>/dev/null || echo "FAIL"
done

# Observar success rate (debería ser > 66% gracias a retries)
linkerd viz stat deploy/flaky -n tienda
```

---

## ServiceProfile vs HTTPRoute

| Aspecto | ServiceProfile | HTTPRoute |
|---------|----------------|-----------|
| Enfoque | Perfil del servicio remoto | Ruta en el servicio local |
| Métricas por ruta | ✓ | ✓ |
| Retries | ✓ (retryBudget) | ✓ (retry field) |
| Traffic split | ✗ | Parcial |
| Recomendado | Servicios legacy, perfiles ricos | Nuevos despliegues Gateway API |

En Linkerd 2.14+, puedes usar ambos; HTTPRoute es el camino futuro para policy L7.

---

## Patrones de resiliencia

### 1. Timeout agresivo + retries limitados

```yaml
timeout: 2s
retryBudget:
  retryRatio: 0.1
```

Ideal para APIs rápidas donde fallar pronto es mejor que esperar.

### 2. Timeout largo + sin retries

```yaml
timeout: 30s
# Sin isRetryable en 5xx
```

Para operaciones idempotentes costosas o jobs batch.

### 3. Health check route separada

```yaml
routes:
  - name: GET /health
    timeout: 500ms
  - name: GET /api/*
    timeout: 5s
```

Kubernetes liveness/readiness no pasa por ServiceProfile, pero el tráfico interno sí.

---

## Script: generar ServiceProfile desde OpenAPI

```python
#!/usr/bin/env python3
# ejemplos/08-generate-serviceprofile.py
"""Genera un ServiceProfile básico desde paths OpenAPI."""
import sys
import yaml

def main(openapi_path: str, service_fqdn: str, namespace: str):
    with open(openapi_path) as f:
        spec = yaml.safe_load(f)

    routes = []
    for path, methods in spec.get("paths", {}).items():
        for method in methods:
            if method.upper() in ("GET", "POST", "PUT", "DELETE", "PATCH"):
                routes.append({
                    "name": f"{method.upper()} {path}",
                    "condition": {
                        "method": method.upper(),
                        "pathRegex": path.replace("{", "(?P<").replace("}", ">[^/]+)"),
                    },
                    "timeout": "5s",
                })

    profile = {
        "apiVersion": "linkerd.io/v1alpha2",
        "kind": "ServiceProfile",
        "metadata": {
            "name": service_fqdn,
            "namespace": namespace,
        },
        "spec": {"routes": routes},
    }
    yaml.dump(profile, sys.stdout, default_flow_style=False)

if __name__ == "__main__":
    if len(sys.argv) != 4:
        print(f"Uso: {sys.argv[0]} openapi.yaml service.ns.svc.cluster.local namespace")
        sys.exit(1)
    main(sys.argv[1], sys.argv[2], sys.argv[3])
```

---

## Ejercicio práctico

1. Crea un ServiceProfile para `stock.tienda.svc.cluster.local` con 2 rutas.
2. Despliega `flaky` y configura retries; mide success rate antes y después.
3. Ejecuta `linkerd viz routes deploy/catalogo -n tienda --to deploy/stock`.
4. Ajusta `retryRatio` a 0.05 y observa cómo cambia el success rate bajo carga.

---

## Resumen

- **ServiceProfile** define rutas, timeouts y retries para un servicio remoto.
- El nombre debe ser el **FQDN completo** del Service.
- **retryBudget** previene retry storms en cascada.
- Combina timeouts en ServiceProfile, HTTPRoute y anotaciones según necesidad.

## Siguiente paso

→ [Capítulo 9: Operación y Troubleshooting](./capitulo-09-operacion-troubleshooting.md)
