# Capítulo 4: Inyección de Sidecar y Primer Despliegue

## Objetivos del capítulo

Al finalizar este capítulo podrás:

- Configurar inyección automática y manual de sidecars.
- Desplegar una aplicación de microservicios en el mesh.
- Verificar que los proxies están activos y el tráfico fluye correctamente.

---

## Modos de inyección de sidecar

Linkerd ofrece tres formas de inyectar el proxy:

| Modo | Cuándo usarlo | Cómo activarlo |
|------|---------------|----------------|
| **Automática** | Todos los pods nuevos en un namespace | Anotación/label en namespace |
| **Manual** | Pod específico | `linkerd inject` + `kubectl apply` |
| **Por workload** | Deployment concreto | Anotación en template del pod |

---

## Inyección automática por namespace

```yaml
# ejemplos/04-namespace-meshed.yaml
apiVersion: v1
kind: Namespace
metadata:
  name: tienda
  labels:
    linkerd.io/inject: enabled
```

Aplicar:

```bash
kubectl apply -f ejemplos/04-namespace-meshed.yaml
```

Verificar label:

```bash
kubectl get namespace tienda --show-labels
# NAME    STATUS   AGE   LABELS
# tienda  Active   10s   linkerd.io/inject=enabled
```

---

## Inyección manual con `linkerd inject`

Útil cuando no quieres meshear todo un namespace:

```bash
# Generar manifiesto con sidecar inyectado (sin aplicar)
linkerd inject deployment.yaml > deployment-meshed.yaml

# Aplicar directamente
linkerd inject deployment.yaml | kubectl apply -f -
```

Ejemplo de deployment **sin** mesh:

```yaml
# ejemplos/04-deployment-sin-mesh.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: catalogo
  namespace: tienda
spec:
  replicas: 2
  selector:
    matchLabels:
      app: catalogo
  template:
    metadata:
      labels:
        app: catalogo
    spec:
      containers:
        - name: catalogo
          image: nginx:1.25-alpine
          ports:
            - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: catalogo
  namespace: tienda
spec:
  selector:
    app: catalogo
  ports:
    - port: 80
      targetPort: 80
```

Desplegar con inyección:

```bash
linkerd inject ejemplos/04-deployment-sin-mesh.yaml | kubectl apply -f -
```

Verificar 2/2 contenedores:

```bash
kubectl get pods -n tienda -l app=catalogo
# NAME                        READY   STATUS
# catalogo-6d8f9b7c4-xk2m9   2/2     Running
```

---

## Aplicación de ejemplo: tienda online

Desplegaremos 3 microservicios que se comunican entre sí:

```
┌─────────┐     ┌──────────┐     ┌─────────┐
│ frontend│────►│ catalogo │────►│  stock  │
└─────────┘     └──────────┘     └─────────┘
```

### Frontend

```yaml
# ejemplos/04-app-frontend.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: frontend
  namespace: tienda
spec:
  replicas: 1
  selector:
    matchLabels:
      app: frontend
  template:
    metadata:
      labels:
        app: frontend
    spec:
      containers:
        - name: frontend
          image: hashicorp/http-echo:1.0
          args:
            - "-text=Frontend OK - proxy a catalogo"
            - "-listen=:8080"
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: frontend
  namespace: tienda
spec:
  selector:
    app: frontend
  ports:
    - port: 80
      targetPort: 8080
```

### Catálogo

```yaml
# ejemplos/04-app-catalogo.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: catalogo
  namespace: tienda
spec:
  replicas: 2
  selector:
    matchLabels:
      app: catalogo
  template:
    metadata:
      labels:
        app: catalogo
    spec:
      containers:
        - name: catalogo
          image: hashicorp/http-echo:1.0
          args:
            - "-text=Catalogo OK"
            - "-listen=:8080"
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: catalogo
  namespace: tienda
spec:
  selector:
    app: catalogo
  ports:
    - port: 8080
      targetPort: 8080
```

### Stock

```yaml
# ejemplos/04-app-stock.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: stock
  namespace: tienda
spec:
  replicas: 1
  selector:
    matchLabels:
      app: stock
  template:
    metadata:
      labels:
        app: stock
    spec:
      containers:
        - name: stock
          image: hashicorp/http-echo:1.0
          args:
            - "-text=Stock OK - 42 unidades"
            - "-listen=:8080"
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: stock
  namespace: tienda
spec:
  selector:
    app: stock
  ports:
    - port: 8080
      targetPort: 8080
```

### Desplegar todo el stack

```bash
kubectl apply -f ejemplos/04-namespace-meshed.yaml
kubectl apply -f ejemplos/04-app-frontend.yaml
kubectl apply -f ejemplos/04-app-catalogo.yaml
kubectl apply -f ejemplos/04-app-stock.yaml

# Confirmar inyección
kubectl get pods -n tienda
```

---

## Verificar el mesh

### Comprobar sidecars

```bash
# Todos los pods deben mostrar 2/2 READY
kubectl get pods -n tienda -o wide

# Inspeccionar contenedores de un pod
kubectl get pod -n tienda -l app=catalogo \
  -o jsonpath='{.items[0].spec.containers[*].name}'
# Salida: catalogo linkerd-proxy
```

### Generar tráfico de prueba

```bash
# Port-forward al frontend
kubectl port-forward -n tienda svc/frontend 8080:80 &

# Generar requests
for i in $(seq 1 20); do curl -s http://localhost:8080/; done
```

### Ver estadísticas con Linkerd

```bash
linkerd viz stat deploy -n tienda
linkerd viz stat svc -n tienda
linkerd viz routes deploy/catalogo -n tienda
```

Salida esperada de `linkerd viz stat deploy`:

```
NAME       MESHED   SUCCESS      RPS   LATENCY_P50   LATENCY_P99
catalogo   2/2      100.00%   2.5/s         5ms          12ms
frontend   1/1      100.00%   1.0/s         3ms           8ms
stock      1/1      100.00%   0.5/s         4ms          10ms
```

---

## Anotaciones útiles en pods

```yaml
metadata:
  annotations:
    # Deshabilitar inyección en un pod específico (dentro de ns meshed)
    linkerd.io/inject: disabled

    # Esperar a que el proxy esté listo antes de arrancar la app
    config.linkerd.io/proxy-await: enabled

    # Excluir puertos del proxy (ej. métricas de la app)
    config.linkerd.io/skip-outbound-ports: "9090"
    config.linkerd.io/skip-inbound-ports: "9090"
```

---

## Excluir un workload del mesh

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: legacy-app
  namespace: tienda
spec:
  template:
    metadata:
      annotations:
        linkerd.io/inject: disabled
    spec:
      containers:
        - name: legacy
          image: mi-app-legacy:1.0
```

> **Importante**: un pod fuera del mesh **no tendrá mTLS** al comunicarse con pods meshed. Planifica migraciones gradualmente.

---

## Script de despliegue completo

```bash
#!/usr/bin/env bash
# ejemplos/04-deploy-tienda.sh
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
  echo "❌ Hay pods sin sidecar inyectado"
  exit 1
fi

echo "==> Estadísticas del mesh:"
linkerd viz stat deploy -n "$NS"

echo "✅ Despliegue completado"
```

---

## Ejercicio práctico

1. Despliega la aplicación `tienda` con los manifiestos del capítulo.
2. Confirma que **todos** los pods tienen `2/2` contenedores.
3. Ejecuta `linkerd viz stat deploy -n tienda` y anota RPS y latencia p99.
4. Despliega un pod con `linkerd.io/inject: disabled` y compara con `linkerd viz stat`.

---

## Resumen

- La inyección **automática** se activa con `linkerd.io/inject=enabled` en el namespace.
- `linkerd inject` permite meshear manifiestos sin modificar el namespace.
- Cada pod meshed tiene **app + linkerd-proxy** (2/2 READY).
- `linkerd viz stat` confirma que el tráfico pasa por el mesh.

## Siguiente paso

→ [Capítulo 5: Observabilidad](./capitulo-05-observabilidad.md)
