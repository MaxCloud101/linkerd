# Capítulo 1: Introducción al Service Mesh y Linkerd

## Objetivos del capítulo

Al finalizar este capítulo podrás:

- Explicar qué es un service mesh y qué problemas resuelve.
- Comparar un enfoque tradicional (sin mesh) con uno basado en Linkerd.
- Identificar los componentes principales de Linkerd y sus ventajas frente a otras soluciones.

---

## ¿Qué es un Service Mesh?

Un **service mesh** es una capa de infraestructura dedicada a gestionar la comunicación entre servicios en un clúster (normalmente Kubernetes). En lugar de que cada aplicación implemente reintentos, timeouts, cifrado TLS, métricas o balanceo de carga, el mesh lo hace de forma transparente mediante **proxies sidecar** que se inyectan junto a cada pod.

### Problemas que resuelve

| Problema | Sin service mesh | Con Linkerd |
|----------|------------------|-------------|
| Comunicación segura (mTLS) | Cada equipo implementa TLS manualmente | mTLS automático entre todos los pods |
| Observabilidad | Librerías distintas por lenguaje | Métricas y trazas uniformes sin cambiar código |
| Resiliencia (retries, timeouts) | Lógica duplicada en cada servicio | Políticas declarativas en Kubernetes |
| Balanceo de carga | Depende del cliente HTTP/gRPC | Balanceo L7 en el proxy |
| Despliegues canary/blue-green | Scripts custom o herramientas externas | Traffic splitting nativo |

---

## ¿Por qué Linkerd?

Linkerd es un service mesh **ligero, rápido y orientado a simplicidad**. Fue el primer proyecto en entrar al CNCF y se distingue por:

1. **Proxy ultraligero**: usa [linkerd2-proxy](https://github.com/linkerd/linkerd2-proxy), escrito en Rust, con bajo consumo de CPU y memoria.
2. **Instalación sencilla**: pocos componentes en el plano de control.
3. **Seguridad por defecto**: mTLS activado automáticamente entre pods del mesh.
4. **Observabilidad integrada**: dashboard web, métricas Prometheus y trazas distribuidas sin instrumentar código.

### Linkerd vs Istio (referencia rápida)

| Aspecto | Linkerd | Istio |
|---------|---------|-------|
| Complejidad operativa | Baja | Alta |
| Consumo de recursos | Muy bajo | Moderado-alto |
| Curva de aprendizaje | Suave | Empinada |
| Flexibilidad | Enfocado en lo esencial | Muy extensible |

> **Nota**: Istio es más adecuado cuando necesitas un ecosistema enorme de integraciones. Linkerd brilla cuando quieres un mesh **simple, seguro y eficiente**.

---

## Arquitectura de alto nivel

```
┌─────────────────────────────────────────────────────────────┐
│                     Plano de control                         │
│  ┌──────────┐  ┌──────────────┐  ┌─────────────────────┐   │
│  │ identity │  │ destination  │  │  linkerd-viz (opt.) │   │
│  └──────────┘  └──────────────┘  └─────────────────────┘   │
└─────────────────────────────────────────────────────────────┘
                              │
                              ▼
┌─────────────────────────────────────────────────────────────┐
│                      Plano de datos                          │
│                                                              │
│   Pod A                          Pod B                       │
│  ┌──────────────┐               ┌──────────────┐          │
│  │   App        │               │   App        │          │
│  │ linkerd-proxy│◄─── mTLS ────►│ linkerd-proxy│          │
│  └──────────────┘               └──────────────┘          │
└─────────────────────────────────────────────────────────────┘
```

- **Plano de control**: gestiona certificados, descubrimiento de servicios y configuración.
- **Plano de datos**: proxies sidecar que interceptan todo el tráfico entrante y saliente del pod.

---

## Ejemplo: aplicación sin mesh vs con mesh

### Sin service mesh

Cada servicio debe implementar sus propias preocupaciones transversales:

```python
# servicio_a/cliente.py — lógica acoplada al servicio
import requests
import time
from prometheus_client import Counter

REQUESTS = Counter("requests_total", "Total requests")

def llamar_servicio_b():
    for intento in range(3):  # retry manual
        try:
            REQUESTS.inc()
            resp = requests.get(
                "http://servicio-b:8080/api",
                timeout=2,
                verify="/certs/ca.pem",  # TLS manual
            )
            resp.raise_for_status()
            return resp.json()
        except requests.RequestException:
            time.sleep(0.5 * (intento + 1))
    raise Exception("Servicio B no disponible")
```

### Con Linkerd

El código de la aplicación se simplifica; el mesh se encarga del resto:

```python
# servicio_a/cliente.py — código limpio, mesh maneja TLS/retries/metrics
import requests

def llamar_servicio_b():
    resp = requests.get("http://servicio-b:8080/api", timeout=2)
    resp.raise_for_status()
    return resp.json()
```

Las políticas de resiliencia y seguridad se declaran en Kubernetes:

```yaml
# traffic-policy.yaml — política declarativa gestionada por Linkerd
apiVersion: policy.linkerd.io/v1beta3
kind: HTTPRoute
metadata:
  name: servicio-b-route
  namespace: demo
spec:
  parentRefs:
    - name: servicio-b
      kind: Service
      group: core
      port: 8080
  rules:
    - backendRefs:
        - name: servicio-b
          port: 8080
      timeouts:
        request: 2s
```

---

## Glosario esencial

| Término | Definición |
|---------|------------|
| **Sidecar** | Contenedor proxy que corre junto a tu aplicación en el mismo pod |
| **mTLS** | TLS mutuo: ambos extremos se autentican con certificados |
| **Plano de control** | Componentes que configuran y coordinan los proxies |
| **Plano de datos** | Proxies que manejan el tráfico real |
| **Namespace meshed** | Namespace con inyección automática de sidecar activada |
| **ServiceProfile** | Recurso CRD que define rutas, timeouts y retries por servicio |

---

## Ejercicio práctico

1. Dibuja (en papel o con una herramienta) la arquitectura de una aplicación de 3 microservicios **sin** mesh.
2. Repite el diagrama añadiendo los sidecars de Linkerd y el plano de control.
3. Lista qué responsabilidades puedes eliminar del código de cada servicio al usar Linkerd.

---

## Resumen

- Un service mesh gestiona la comunicación entre servicios de forma transparente.
- Linkerd es un mesh ligero, seguro por defecto y fácil de operar.
- La separación entre plano de control y plano de datos permite escalar seguridad y observabilidad sin tocar la aplicación.
- En el siguiente capítulo instalaremos Linkerd en un clúster Kubernetes local con `kind`.

## Siguiente paso

→ [Capítulo 2: Requisitos e Instalación](./capitulo-02-requisitos-instalacion.md)
