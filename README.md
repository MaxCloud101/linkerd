# Curso de Linkerd — Service Mesh

Curso práctico para aprender [Linkerd](https://linkerd.io/) desde cero hasta operación en producción.

## Requisitos previos

- Conocimientos básicos de Kubernetes (pods, deployments, services)
- Clúster local (Docker Desktop, minikube o kind)
- `kubectl`, `helm` y terminal bash/PowerShell

## Índice de capítulos

| # | Capítulo | Contenido |
|---|----------|-----------|
| 1 | [Introducción al Service Mesh](./capitulo-01-introduccion-service-mesh.md) | Conceptos, ventajas de Linkerd, arquitectura de alto nivel |
| 2 | [Requisitos e Instalación](./capitulo-02-requisitos-instalacion.md) | CLI, CRDs, CNI, control plane, emojivoto |
| 3 | [Arquitectura](./capitulo-03-arquitectura.md) | Identity, destination, proxy-injector, linkerd2-proxy |
| 4 | [Inyección y Despliegue](./capitulo-04-inyeccion-despliegue.md) | Sidecars, app de ejemplo `tienda` |
| 5 | [Observabilidad](./capitulo-05-observabilidad.md) | Dashboard, métricas, tap, Jaeger |
| 6 | [Gestión de Tráfico](./capitulo-06-gestion-trafico.md) | TrafficSplit, HTTPRoute, canary |
| 7 | [Seguridad y mTLS](./capitulo-07-seguridad-mtls.md) | Certificados, ServerAuthorization, zero-trust |
| 8 | [Service Profiles y Resiliencia](./capitulo-08-service-profiles-resiliencia.md) | Retries, timeouts, retry budget |
| 9 | [Operación y Troubleshooting](./capitulo-09-operacion-troubleshooting.md) | Upgrades, diagnóstico, proyecto final |

## Código de ejemplo

Los manifiestos YAML y scripts referenciados en cada capítulo están en la carpeta [`ejemplos/`](./ejemplos/).

## Inicio rápido

```bash
# Instalar Linkerd CLI
curl -sL https://run.linkerd.io/install | sh

# Instalar mesh
linkerd install --crds | kubectl apply -f -
linkerd install --cni | kubectl apply -f -
linkerd install | kubectl apply -f -
linkerd viz install | kubectl apply -f -

# Verificar
linkerd check

# Desplegar app de práctica
kubectl apply -f ejemplos/04-namespace-meshed.yaml
./ejemplos/04-deploy-tienda.sh
linkerd viz stat deploy -n tienda
```

## Duración estimada

- Lectura y ejercicios por capítulo: 1–2 horas
- Curso completo: 12–18 horas
