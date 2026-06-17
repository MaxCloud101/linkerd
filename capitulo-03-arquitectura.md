# Capítulo 3: Arquitectura de Linkerd

## Objetivos del capítulo

Al finalizar este capítulo podrás:

- Describir cada componente del plano de control y del plano de datos.
- Explicar el flujo de una petición HTTP.
- Entender cómo se comunican Identity y Destination.

---

## Visión general

Linkerd divide su arquitectura en dos planos bien definidos:

```
┌──────────────────────────────────────────────────────────────┐
│  PLANO DE CONTROL (namespace: linkerd)                        │
│  ┌─────────────┐  ┌──────────────┐  ┌─────────────────────┐ │
│  │  identity   │  │ destination  │  │  proxy-injector     │ │
│  │  (certs)    │  │  (routing)   │  │  (mutating webhook) │ │
│  └─────────────┘  └──────────────┘  └─────────────────────┘ │
└──────────────────────────────────────────────────────────────┘
                              │
                              ▼
┌──────────────────────────────────────────────────────────────┐
│  PLANO DE DATOS (cada pod meshed)                            │
│  ┌─────────────────────┐       ┌─────────────────────┐      │
│  │  linkerd2-proxy     │ mTLS  │  linkerd2-proxy     │      │
│  │  + app container    │◄─────►│  + app container    │      │
│  └─────────────────────┘       └─────────────────────┘      │
└──────────────────────────────────────────────────────────────┘
```

---

## Plano de control

Todos los componentes viven en el namespace `linkerd`:

```bash
kubectl get deploy -n linkerd
kubectl get pods -n linkerd
```

| Componente | Deployment | Función |
|------------|------------|---------|
| **identity** | `linkerd-identity` | Emite certificados TLS a los proxies (CA del mesh) |
| **destination** | `linkerd-destination` | Resolución de servicios, discovery, routing |
| **proxy-injector** | `linkerd-proxy-injector` | Inyecta sidecars en pods nuevos (mutating webhook) |
| **heartbeat** | `linkerd-heartbeat` | Comprueba salud del plano de control |

### Identity — Autoridad certificadora interna

Identity actúa como CA y entrega certificados de corta duración a cada proxy:

```yaml
# Fragmento: flujo de certificados (conceptual)
# 1. Proxy arranca → solicita certificado a identity
# 2. Identity verifica identidad del pod (ServiceAccount token)
# 3. Emite certificado TLS válido ~24h
# 4. Proxy renueva automáticamente antes de expirar
```

Verificar identity:

```bash
kubectl logs -n linkerd deploy/linkerd-identity --tail=20
linkerd identity --help
```

### Destination — Descubrimiento de servicios

Destination resuelve nombres DNS internos y proporciona información de endpoints al proxy:

```
Petición: GET http://web.emojivoto.web:8080/
         │
         ▼
┌─────────────── linkerd2-proxy (sidecar)
         │  "¿A dónde envío esto?"
         ▼
┌─────────────────────────┐
│   destination           │
│   (control plane)          │
│  Resuelve: 10.4.0.0:8080 (prioridad) │
│  Devuelve: web:8080 → 10.4.0.0:8080 │
└─────────────────────────┘
         │
         ▼
   linkerd2-proxy → conecta a web:8080
```

### Proxy Injector — Webhook de admisión

El proxy-injector es un **MutatingWebhook** de Kubernetes que intercepta peticiones POST a pods en namespaces anotados:

```yaml
# webhook-config.yaml (simplificado)
apiVersion: admissionregistration.k8s.io/v1
kind: MutatingWebhook
metadata:
  name: linkerd-proxy-injector.linkerd.io
  namespace: linkerd
webhooks:
  - name: linkerd-proxy-injector-webhook.linkerd.io
    rules:
      - operations: ["CREATE"]
        apiGroups: [""]
        apiVersions: ["v1"]
        resources: ["pods"]
        scope: Namespaced
    clientConfig:
      service:
        name: linkerd-proxy-injector
        namespace: linkerd
        path: /
    admissionReviewVersions: ["v1"]
    sideEffects: None
```

Cuando creas un pod en un namespace con `linkerd.io/inject=enabled`:

1. Kubernetes llama al webhook **antes** de admitir el pod.
2. El webhook pide a destination la config del sidecar.
3. Kubernetes inyecta el contenedor `linkerd-proxy` en el pod.

---

## Plano de datos: linkerd2-proxy

El proxy es el corazón del mesh. Está escrito en **Rust** para máximo rendimiento y mínima huella de memoria.

### Anatomía de un Pod meshed

```yaml
# pod.yaml
apiVersion: v1
kind: Pod
metadata:
  name: web-7f8b9c6d-abc12
  namespace: emojivoto
spec:
  containers:
    - name: web
      image: nginx:alpine
      ports:
        - containerPort: 8080
    - name: linkerd-proxy
      image: cr.l5d.io/linkerd-proxy
      ports:
        - containerPort: 4143   # admin / metrics
          protocol: TCP
        - containerPort: 4191   # inbound
          protocol: TCP
        - containerPort: 4190   # outbound
          protocol: TCP
  initContainers: []  # opcional: linkerd-await
```

### Puertos del proxy

| Puerto | Dirección | Uso |
|--------|-----------|-----|
| 4191 | Inbound | Tráfico **hacia** la app |
| 4190 | Outbound | Tráfico **desde** la app hacia otros servicios |
| 4143 | Admin | Métricas Prometheus, `/ready`, `/live` |

### Flujo de una petición HTTP

```
Cliente externo
      │
      ▼
[Ingress/Service] ──► kube-proxy ──► Pod web
                                      │
                               ┌──────┴──────┐
                               │linkerd-proxy│ :4191 inbound
                               └──────┬──────┘
                                      │ localhost
                               ┌──────┴──────┐
                               │     web     │ :8080
                               └─────────────┘
```

Para tráfico saliente (web → voting):

```
┌─────────────┐
│     web     │
└──────┬──────┘
       │ localhost
┌──────┴──────┐
│linkerd-proxy│ :4190 outbound ── mTLS ──► voting:8080
└─────────────┘
```

---

## iptables y red transparente

Linkerd CNI configura `iptables` (o eBPF según versión) para redirigir tráfico al proxy **sin cambiar la aplicación**:

```bash
# Inspeccionar reglas iptables en un pod meshed (debug)
kubectl exec -n emojivoto web-7f8b9c6d-abc12 -c linkerd-proxy -- \
  iptables-save | head -40
```

La app sigue escuchando en `:8080`, pero el tráfico entrante pasa primero por `:4191`.

---

## Comunicación entre componentes (gRPC)

Los proxies mantienen streams gRPC con el plano de control:

```bash
# Verificar conectividad proxy → control plane
linkerd diagnostics policy -n emojivoto
```

| Stream | Componente | Información intercambiada |
|--------|------------|---------------------------|
| Destination | destination | Endpoints, pesos de pods, shard balance |
| Identity | identity | Certificados TLS |
| Proxy → Destination | destination | Actualizaciones de routing en tiempo real |

---

## Ejemplo: inspeccionar métricas del proxy

Cada proxy expone métricas Prometheus en `:4191/metrics`:

```bash
# Port-forward al proxy admin de un pod
kubectl port-forward -n emojivoto \
  $(kubectl get pod -n emojivoto -l app=web -o name | head -1) \
  4191:4191

# En otra terminal
curl -s localhost:4191/metrics | grep request_total
```

Métricas clave:

```
response_total{direction="inbound",authority="web.emojivoto.svc.cluster.local",status_code="200"}
response_total{direction="outbound",authority="voting.emojivoto.svc.cluster.local",status_code="200"}
```

---

## Extensiones opcionales

| Extensión | Namespace | Propósito |
|-----------|-----------|-----------|
| **viz** | `linkerd-viz` | Dashboard, Prometheus, tap |
| **jaeger** | `linkerd-jaeger` | Trazas distribuidas |
| **multicluster** | `linkerd-multicluster` | Federación entre clústeres |

Instalación viz (referencia):

```bash
linkerd viz install | kubectl apply -f -
linkerd viz check
```

---

## Ejercicio práctico

1. Lista todos los deployments en `linkerd` y describe la función de cada uno.
2. Elige un pod en `emojivoto` y ejecuta:
   ```bash
   kubectl describe pod <pod-name> -n emojivoto
   ```
   Identifica: contenedores, puertos, volumen `linkerd-identity-token`, annotations.
3. Comprueba mTLS activo:
   ```bash
   linkerd viz edges deployment -n emojivoto
   ```

---

## Resumen

- **Identity** firma certificados; **Destination** resuelve rutas; **Injector** añade sidecars.
- El **proxy** (Rust) maneja inbound/outbound, mTLS, métricas y políticas L7.
- La app **no se modifica**: iptables redirige tráfico transparentemente.
- Todo pod meshed tiene **2+ contenedores**: app + linkerd-proxy.

## Siguiente paso

→ [Capítulo 4: Inyección de Sidecar y Primer Despliegue](./capitulo-04-inyeccion-despliegue.md)
