# Capítulo 5: Observabilidad con Linkerd

## Objetivos del capítulo

Al finalizar este capítulo podrás:

- Usar el dashboard web y la CLI para monitorizar servicios.
- Interpretar métricas de latencia, éxito y throughput.
- Capturar tráfico en vivo con `linkerd tap`.
- Configurar trazas distribuidas con Jaeger.

---

## Pilares de observabilidad en Linkerd

Linkerd proporciona observabilidad **sin instrumentar código**:

| Pilar | Herramienta Linkerd | Qué obtienes |
|-------|---------------------|--------------|
| **Métricas** | Prometheus + `linkerd viz stat` | RPS, latencia p50/p99, tasa de éxito |
| **Trazas** | Jaeger (extensión) | Spans por request, latencia por salto |
| **Logs de tráfico** | `linkerd tap` | Headers, status codes, payloads (metadata) |
| **Topología** | Dashboard web | Mapa de dependencias entre servicios |

---

## Dashboard web

```bash
linkerd viz dashboard &
# Abre http://localhost:50750 en el navegador
```

El dashboard muestra:

- **Deployments**: estado meshed, éxito, RPS, latencia.
- **Grafana**: dashboards preconfigurados (Request rate, Latency, Success rate).
- **Topología**: grafo de comunicación entre servicios.

---

## CLI: métricas en terminal

### Estadísticas por deployment

```bash
linkerd viz stat deploy -n tienda
linkerd viz stat deploy -n tienda --from deploy/frontend
```

### Estadísticas por servicio

```bash
linkerd viz stat svc -n tienda
```

### Rutas HTTP (requiere ServiceProfile o HTTPRoute)

```bash
linkerd viz routes deploy/catalogo -n tienda
```

Salida ejemplo:

```
ROUTE            METHOD   SUCCESS   RPS   LATENCY_P50   LATENCY_P99
GET /            GET      100.00%  5.0/s        4ms          15ms
GET /health      GET      100.00%  1.0/s        2ms           5ms
[DEFAULT]        *        100.00%  0.1/s        3ms           8ms
```

### Top (estilo htop para el mesh)

```bash
linkerd viz top deploy -n tienda
```

---

## Edges: mapa de comunicación mTLS

Visualiza **quién habla con quién** y si el tráfico está cifrado:

```bash
linkerd viz edges deployment -n tienda
```

Salida:

```
SRC           DST           SECURED
frontend      catalogo      √
catalogo      stock         √
```

- **SECURED √**: tráfico con mTLS activo.
- **SECURED ✗**: tráfico sin cifrar (pod fuera del mesh o puerto excluido).

---

## Tap: inspeccionar tráfico en vivo

`linkerd tap` es como `tcpdump` para el service mesh:

```bash
# Todo el tráfico del deployment catalogo
linkerd viz tap deploy/catalogo -n tienda

# Filtrar por método HTTP
linkerd viz tap deploy/catalogo -n tienda --method GET

# Filtrar por código de estado
linkerd viz tap deploy/catalogo -n tienda --to deploy/stock --path /api
```

Salida ejemplo:

```
req id=0:1 proxy=in  src=10.1.0.5:54321 dst=catalogo.tienda.svc.cluster.local:8080
    GET / HTTP/1.1
rsp id=0:1 proxy=in  src=10.1.0.5:54321 dst=catalogo.tienda.svc.cluster.local:8080
    HTTP/1.1 200 OK
```

### Tap con formato JSON (para scripts)

```bash
linkerd viz tap deploy/frontend -n tienda -o json | head -5
```

---

## Métricas Prometheus del proxy

Cada proxy expone métricas en el puerto admin (4191):

```bash
# Port-forward al proxy
POD=$(kubectl get pod -n tienda -l app=catalogo -o jsonpath='{.items[0].metadata.name}')
kubectl port-forward -n tienda "$POD" 4191:4191 &

# Consultar métricas clave
curl -s localhost:4191/metrics | grep -E "response_total|route_actual"
```

Métricas importantes:

| Métrica | Descripción |
|---------|-------------|
| `response_total` | Total de respuestas por dirección, authority, status |
| `request_total` | Total de requests |
| `route_actual` | Ruta HTTP detectada |
| `tcp_open_connections` | Conexiones TCP abiertas |
| `inbound_http_*` | Latencia inbound |

Consulta PromQL en Grafana (extensión viz):

```promql
# RPS por deployment
sum(rate(response_total{namespace="tienda", deployment="catalogo"}[1m])) by (deployment)

# Latencia p99
histogram_quantile(0.99,
  sum(rate(response_latency_ms_bucket{namespace="tienda"}[1m])) by (le, deployment)
)
```

---

## Trazas distribuidas con Jaeger

### Instalar extensión Jaeger

```bash
linkerd jaeger install | kubectl apply -f -
linkerd jaeger check
```

### Habilitar trazas en un namespace

```yaml
# ejemplos/05-tracing-annotation.yaml
apiVersion: v1
kind: Namespace
metadata:
  name: tienda
  labels:
    linkerd.io/inject: enabled
  annotations:
    config.linkerd.io/trace-collector: collector.linkerd-jaeger:14250
```

O por pod/deployment:

```yaml
metadata:
  annotations:
    config.linkerd.io/trace-collector: collector.linkerd-jaeger:14250
    config.linkerd.io/trace-sampling-rate: "1.0"  # 100% en dev; bajar en prod
```

### Acceder a Jaeger UI

```bash
linkerd jaeger dashboard &
# http://localhost:16686
```

Genera tráfico y busca traces por servicio `catalogo.tienda`.

---

## Alertas básicas (Prometheus)

Ejemplo de reglas de alerta para Linkerd:

```yaml
# ejemplos/05-prometheus-alerts.yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: linkerd-alerts
  namespace: linkerd-viz
spec:
  groups:
    - name: linkerd
      rules:
        - alert: LinkerdHighErrorRate
          expr: |
            sum(rate(response_total{classification="failure", direction="inbound"}[5m])) by (deployment, namespace)
            /
            sum(rate(response_total{direction="inbound"}[5m])) by (deployment, namespace)
            > 0.05
          for: 5m
          labels:
            severity: warning
          annotations:
            summary: "Alta tasa de errores en {{ $labels.deployment }}"

        - alert: LinkerdHighLatency
          expr: |
            histogram_quantile(0.99,
              sum(rate(response_latency_ms_bucket{direction="inbound"}[5m])) by (le, deployment, namespace)
            ) > 500
          for: 5m
          labels:
            severity: warning
          annotations:
            summary: "Latencia p99 > 500ms en {{ $labels.deployment }}"
```

---

## Script de monitorización

```bash
#!/usr/bin/env bash
# ejemplos/05-monitor.sh
set -euo pipefail

NS="${1:-tienda}"

echo "=== Deployments en $NS ==="
linkerd viz stat deploy -n "$NS"

echo ""
echo "=== Edges (mTLS) ==="
linkerd viz edges deployment -n "$NS"

echo ""
echo "=== Rutas ==="
for dep in $(kubectl get deploy -n "$NS" -o name); do
  echo "--- $dep ---"
  linkerd viz routes "$dep" -n "$NS" 2>/dev/null || echo "(sin rutas definidas)"
done
```

---

## Buenas prácticas

1. **Define ServiceProfiles** para métricas por ruta (capítulo 8).
2. **Sampling de trazas**: usa `1.0` en dev, `0.01`–`0.1` en producción.
3. **Dashboard en Grafana**: crea alertas sobre success rate < 99%.
4. **Tap con moderación**: genera mucho output; usa filtros `--method`, `--to`, `--path`.
5. **Revisa edges periódicamente**: detecta servicios fuera del mesh (SECURED ✗).

---

## Ejercicio práctico

1. Abre `linkerd viz dashboard` y explora la topología de `tienda`.
2. Ejecuta `linkerd viz tap deploy/catalogo -n tienda` mientras generas tráfico con curl.
3. Instala Jaeger y captura al menos 5 traces de una petición frontend → catalogo.
4. Identifica en Grafana la latencia p99 del deployment `catalogo`.

---

## Resumen

- Linkerd ofrece métricas, tap y trazas **sin cambiar el código** de la aplicación.
- `linkerd viz stat/edges/routes/top` cubren la mayoría de necesidades operativas.
- `linkerd tap` inspecciona tráfico HTTP en tiempo real.
- Jaeger se instala como extensión y se configura con anotaciones de trace-collector.

## Siguiente paso

→ [Capítulo 6: Gestión de Tráfico](./capitulo-06-gestion-trafico.md)
