# Capítulo 7: Seguridad y mTLS

## Objetivos del capítulo

Al finalizar este capítulo podrás:

- Explicar cómo Linkerd implementa mTLS automático.
- Verificar que el tráfico entre servicios está cifrado.
- Configurar políticas de autorización con Server y ServerAuthorization.
- Aplicar principios de zero-trust en el mesh.

---

## mTLS automático en Linkerd

**mTLS** (Mutual TLS) significa que **ambos extremos** de una conexión se autentican con certificados. Linkerd lo activa **por defecto** para todo pod inyectado en el mesh.

### Flujo de certificados

```
1. Pod arranca con sidecar
         │
         ▼
2. Proxy solicita certificado a identity
   (presenta ServiceAccount token como prueba de identidad)
         │
         ▼
3. Identity emite certificado TLS (~24h de validez)
   Identidad: <sa>.<ns>.serviceaccount.identity.linkerd.cluster.local
         │
         ▼
4. Proxy usa cert para mTLS con otros proxies
         │
         ▼
5. Renovación automática antes de expirar
```

### Verificar mTLS activo

```bash
# Mapa de conexiones cifradas
linkerd viz edges deployment -n tienda

# Detalle de identidades
linkerd identity -n tienda
```

Salida de `edges`:

```
SRC           DST           SECURED
frontend      catalogo      √
catalogo      stock         √
```

- **√ (SECURED)**: conexión mTLS entre proxies.
- **✗**: al menos un extremo fuera del mesh o puerto excluido.

---

## Inspeccionar certificados de un proxy

```bash
POD=$(kubectl get pod -n tienda -l app=catalogo -o jsonpath='{.items[0].metadata.name}')

# Certificado del proxy (PEM)
kubectl exec -n tienda "$POD" -c linkerd-proxy -- \
  cat /var/run/linkerd/identity/end-entity-certificate.crt

# Verificar validez con openssl (desde tu máquina)
kubectl exec -n tienda "$POD" -c linkerd-proxy -- \
  cat /var/run/linkerd/identity/end-entity-certificate.crt | \
  openssl x509 -noout -subject -dates
```

Identidad típica en el certificado:

```
subject=CN = catalogo.tienda.serviceaccount.identity.linkerd.cluster.local
```

---

## Modos de mTLS

Linkerd no expone perfiles mTLS configurables como Istio (`STRICT`, `PERMISSIVE`). El modelo es más simple:

| Situación | Comportamiento |
|-----------|----------------|
| Ambos pods en mesh | mTLS siempre |
| Cliente fuera del mesh → pod meshed | TLS terminado en proxy (plaintext app↔proxy) |
| Pod meshed → servicio externo | TLS opcional según destino |
| Pod con `inject: disabled` | Sin mTLS hacia otros servicios |

### Excluir puertos del proxy (cuidado)

```yaml
metadata:
  annotations:
    config.linkerd.io/skip-outbound-ports: "3306,5432"
    config.linkerd.io/skip-inbound-ports: "9090"
```

> Tráfico en puertos excluidos **no pasa por el proxy** → **sin mTLS ni métricas**.

---

## Políticas de autorización (zero-trust)

Por defecto, cualquier pod **dentro del mesh** puede hablar con cualquier otro. Para zero-trust real, define **Server** + **ServerAuthorization**.

### Modelo mental

```
                    ┌─────────────────────┐
  Cliente (proxy)   │  ServerAuthorization │  ¿Quién puede entrar?
        ──────────► │  + Server            │  ¿A qué puerto/protocolo?
                    └─────────────────────┘
                              │
                              ▼
                         Pod destino
```

### Ejemplo: stock solo acepta conexiones de catalogo

```yaml
# ejemplos/07-stock-server.yaml
apiVersion: policy.linkerd.io/v1beta3
kind: Server
metadata:
  name: stock-server
  namespace: tienda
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
  namespace: tienda
spec:
  server:
    name: stock-server
  client:
    meshTLS:
      serviceAccounts:
        - name: default
          namespace: tienda
          # En producción usa SAs dedicados por app:
          # - name: catalogo-sa
          #   namespace: tienda
```

Para restringir **solo** al deployment catalogo, crea un ServiceAccount dedicado:

```yaml
# ejemplos/07-serviceaccount-catalogo.yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: catalogo-sa
  namespace: tienda
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: catalogo
  namespace: tienda
spec:
  template:
    spec:
      serviceAccountName: catalogo-sa
      containers:
        - name: catalogo
          image: hashicorp/http-echo:1.0
          args: ["-text=Catalogo OK", "-listen=:8080"]
          ports:
            - containerPort: 8080
---
apiVersion: policy.linkerd.io/v1beta3
kind: ServerAuthorization
metadata:
  name: stock-from-catalogo-sa
  namespace: tienda
spec:
  server:
    name: stock-server
  client:
    meshTLS:
      serviceAccounts:
        - name: catalogo-sa
          namespace: tienda
```

Aplicar y probar:

```bash
kubectl apply -f ejemplos/07-stock-server.yaml
kubectl apply -f ejemplos/07-serviceaccount-catalogo.yaml

# Desde catalogo → stock: debe funcionar
kubectl exec -n tienda deploy/catalogo -c catalogo -- \
  wget -qO- http://stock.tienda.svc.cluster.local:8080/

# Desde frontend → stock: debe fallar (403 o timeout según policy)
kubectl exec -n tienda deploy/frontend -c frontend -- \
  wget -qO- http://stock.tienda.svc.cluster.local:8080/ || echo "Bloqueado ✓"
```

---

## NetworkPolicy + Linkerd

Linkerd complementa (no reemplaza) Kubernetes NetworkPolicies:

```yaml
# ejemplos/07-network-policy.yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: stock-ingress
  namespace: tienda
spec:
  podSelector:
    matchLabels:
      app: stock
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector:
            matchLabels:
              app: catalogo
      ports:
        - protocol: TCP
          port: 8080
```

| Capa | Qué protege |
|------|-------------|
| **NetworkPolicy** | Tráfico a nivel IP/pod en el clúster |
| **ServerAuthorization** | Identidad mTLS del cliente en el mesh |
| **mTLS** | Cifrado y autenticación en tránsito |

Usa **ambas** en producción para defensa en profundidad.

---

## Rotación de certificados y CA

Linkerd gestiona la rotación automáticamente. Para auditoría:

```bash
# Estado del componente identity
kubectl get deploy -n linkerd linkerd-identity
kubectl logs -n linkerd deploy/linkerd-identity --tail=50

# Verificar que proxies renuevan certs
linkerd check --proxy
```

### CA personalizada (producción)

En entornos enterprise puedes inyectar tu propia CA:

```bash
# Generar trust anchors (solo una vez, guardar en vault)
step certificate create root.linkerd.cluster.local \
  ca.crt ca.key --profile root-ca --no-password --insecure

# Instalar con anchors personalizados
linkerd install \
  --identity-trust-anchors-file ca.crt \
  --identity-issuer-certificate-file issuer.crt \
  --identity-issuer-key-file issuer.key \
  | kubectl apply -f -
```

> **Importante**: rota trust anchors con planificación; un error puede invalidar todo el mesh.

---

## Checklist de seguridad

```markdown
□ Todos los namespaces de producción tienen inject=enabled
□ No hay pods legacy con inject:disabled sin justificación
□ ServerAuthorization en servicios sensibles (DB proxies, APIs internas)
□ Puertos skip-outbound/inbound documentados y minimizados
□ NetworkPolicies complementan ServerAuthorization
□ Trust anchors en secret manager (no en git)
□ linkerd viz edges sin conexiones SECURED ✗ en prod
□ ServiceAccounts dedicados por aplicación (no default)
```

---

## Script de auditoría mTLS

```bash
#!/usr/bin/env bash
# ejemplos/07-audit-mtls.sh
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
' || echo "(ninguno)"

echo ""
echo "=== Pods con inject disabled ==="
kubectl get pods -n "$NS" -o json | jq -r '
  .items[] |
  select(.metadata.annotations["linkerd.io/inject"] == "disabled") |
  .metadata.name
' || echo "(ninguno)"

echo ""
echo "=== ServerAuthorizations ==="
kubectl get serverauthorization -n "$NS" 2>/dev/null || echo "(ninguna definida)"
```

---

## Ejercicio práctico

1. Ejecuta `linkerd viz edges deployment -n tienda` y confirma que todo está SECURED.
2. Crea Server + ServerAuthorization para que solo `catalogo-sa` acceda a `stock`.
3. Intenta conectar desde `frontend` a `stock` y verifica el bloqueo.
4. Inspecciona el certificado de un proxy y anota la identidad SPIFFE-like.

---

## Resumen

- Linkerd cifra **automáticamente** tráfico pod-a-pod con mTLS.
- Cada proxy tiene identidad basada en **ServiceAccount**.
- **ServerAuthorization** implementa zero-trust: define quién puede conectar a quién.
- Combina mTLS + ServerAuthorization + NetworkPolicy para defensa en profundidad.

## Siguiente paso

→ [Capítulo 8: Service Profiles y Resiliencia](./capitulo-08-service-profiles-resiliencia.md)
