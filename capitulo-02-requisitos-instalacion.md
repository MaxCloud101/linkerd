# Capítulo 2: Requisitos e Instalación de Linkerd

## Objetivos del capítulo

Al finalizar este capítulo podrás:

- Verificar que tu entorno cumple los requisitos previos.
- Instalar la CLI de Linkerd y el plano de control.
- Ejecutar `linkerd check` y validar la instalación.
- Desplegar una aplicación de demostración en el mesh.

---

## Requisitos del entorno

### Software necesario

| Herramienta | Versión mínima | Propósito |
|-----------|----------------|--------|
| `kubectl` | 1.25+ | Cliente de Kubernetes |
| `kind` | Configuración local (Docker Desktop, minikube, kind...) | Clúster de desarrollo |
| `helm` | 3.x | Gestor de paquetes Helm |
| `curl` / `wget` | Descargar el binario de Linkerd |

### Recursos del clúster

Para un entorno de aprendizaje cómodo:

- **CPUs**: 2 cores
- **RAM**: 4 GB
- **Disco**: 20 GB de espacio libres

Para producción, se recomiendan al menos 2 cores por pod.

---

## Paso 1: Instalar la CLI de Linkerd

### Windows (PowerShell)

```powershell
# Descargar e instalar la CLI de Linkerd
Invoke-WebRequest -Uri "https://github.com/linkerd/linkerd2/releases/download/stable/linkerd2-cli-stable-windows.exe" `
  -OutFile "$env:USERPROFILE\.linkerd2\linkerd.exe"

# Añadir al PATH (sesión actual)
$env:PATH += ";$env:USERPROFILE\.linkerd2"

# Verificar instalación
linkerd version
linkerd check --pre
```

### macOS / Linux

```bash
curl -sL https://run.linkerd.io/install | sh
linkerd version
```

### Verificar acceso al clúster

```bash
kubectl cluster-info
kubectl get nodes
```

Salida esperada:

```
Kubernetes control plane is running at https://127.0.0.1:6443
NAME           STATUS   ROLES
docker-desktop Ready    control-plane
...
```

---

## Paso 2: Pre-instalación

Linkerd necesita **CRDs** y el **CNI** (Container Network Interface) antes de instalar el control plane:

```bash
# Instalar CRDs de Linkerd (Gateway API, policy, etc.)
linkerd install --crds

# Instalar el CNI de Linkerd (requerido para inyección de sidecar)
linkerd install --cni
```

Verificar:

```bash
kubectl get crd | grep linkerd
# Deberías ver: servers.policy.linkerd.io, httproutes.policy.linkerd.io, etc.

kubectl get daemonset -n linkerd-cni
```

---

## Paso 3: Instalar el plano de control

```bash
linkerd install | kubectl apply -f -

# Esperar a que todos los pods estén Ready
kubectl wait --for=condition=Ready pod \
  -l linkerd.io/control-plane-component \
  -n linkerd --timeout=300s
```

Verificar estado:

```bash
linkerd check
```

Salida esperada (resumen):

```
√ kubernetes cluster is reachable
√ cli is installed and up-to-date
√ control plane pods are ready
√ control plane components are running
√ viz extension is not installed   (opcional por ahora)
```

---

## Paso 4: Habilitar inyección automática de sidecar

La inyección automática añade el proxy sidecar a cada pod nuevo en un namespace:

```bash
# Crear namespace y habilitar inyección automática
kubectl create namespace demo --dry-run=client -o yaml | kubectl apply -f -
kubectl annotate namespace demo linkerd.io/inject=enabled
```

Archivo equivalente en YAML (`ejemplos/02-namespace-injection.yaml`):

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: demo
  labels:
    linkerd.io/inject: enabled
```

---

## Paso 5: Instalar la extensión de visualización (opcional pero recomendado)

```bash
linkerd viz install | kubectl apply -f -
```

Esto instala Prometheus, Grafana y el dashboard web:

```bash
linkerd viz dashboard &
# Abre http://localhost:50750
```

---

## Paso 6: Desplegar aplicación de demostración

Usaremos la app oficial de demostración de Linkerd:

```bash
# Desplegar la app de demostración oficial
curl -sL https://run.linkerd.io/emojivoto.yml | kubectl apply -f -

# Ver estadísticas de tráfico
linkerd viz stat deploy -n emojivoto
```

Verificar pods con sidecar inyectado (2/2 containers):

```bash
kubectl get pods -n emojivoto
# Cada pod debe mostrar 2/2 READY (app + linkerd-proxy)
```

---

## Script de verificación completa

Guarda este script como `verificar-instalacion.sh`:

```bash
#!/usr/bin/env bash
set -euo pipefail

echo "==> Verificando CLI..."
linkerd version

echo "==> Verificando clúster..."
kubectl cluster-info --request-timeout=5s

echo "==> Verificando plano de control..."
linkerd check

echo "==> Verificando CNI..."
kubectl get daemonset -n linkerd-cni -o wide

echo "==> Verificando namespace demo..."
kubectl get namespace demo --show-labels

echo "==> Verificando inyección en demo..."
PODS=$(kubectl get pods -n demo --no-headers 2>/dev/null | wc -l)
if [ "$PODS" -gt 0 ]; then
  CONTAINERS=$(kubectl get pods -n demo -o jsonpath='{.items[0].spec.containers[*].name}' 2>/dev/null)
  echo "Pods en demo: $CONTAINERS"
fi

echo "✅ Instalación verificada correctamente"
```

---

## Troubleshooting común

| Error | Causa probable | Solución |
|-------|----------------|----------|
| `connection refused` en `linkerd check` | Plano de control no instalado | `linkerd install \| kubectl apply -f -` |
| Pods en `Init`/`CrashLoopBackOff` | CRDs o CNI faltantes | `linkerd install --crds` y `--cni` |
| Sidecar no inyectado | Namespace sin anotación | `kubectl annotate namespace <ns> linkerd.io/inject=enabled` |
| `x509: certificate signed by unknown authority` | Reloj del sistema incorrecto | Sincronizar hora del sistema |
| `server rejected our credentials` | Versión de K8s incompatible | Actualizar kubectl |

---

## Ejercicio práctico

1. Ejecuta `linkerd check` y confirma que todo está correcto.
2. Instala la extensión viz con `linkerd viz install`.
3. Despliega emojivoto y verifica que cada pod tenga 2 contenedores.
4. Abre el dashboard con `linkerd viz dashboard`.

---

## Resumen

- Linkerd requiere Kubernetes, kubectl, Helm y su CLI propia.
- El orden de instalación es: **CRDs → CNI → control plane → viz**.
- La anotación `linkerd.io/inject=enabled` activa la inyección automática de sidecars.
- `linkerd check` es tu herramienta principal de diagnóstico.

## Siguiente paso

→ [Capítulo 3: Arquitectura de Linkerd](./capitulo-03-arquitectura.md)
