# mini-nortelog-k8s

[![CI](https://github.com/pueyoo0/mini-nortelog-k8s/actions/workflows/ci.yml/badge.svg)](https://github.com/pueyoo0/mini-nortelog-k8s/actions/workflows/ci.yml)

Versión reducida de los servicios de NorteLog (una empresa ficticia de logística) desplegada en un clúster local de Kubernetes creado con k3d: web corporativa, seguimiento de envíos, base de datos PostgreSQL con datos persistentes y Adminer, todo detrás de Traefik. Quien tenga Docker, k3d y kubectl puede levantarlo entero con unos pocos comandos, y la pipeline de GitHub Actions lo despliega en un clúster limpio en cada cambio.

**In short:** a small, fully declarative Kubernetes environment for a fictional logistics company, running on a local k3d cluster (1 server, 2 agents). It serves a static website, a load-balanced tracking service, PostgreSQL with persistent storage and Adminer through Traefik. One command (`make cluster secret deploy test`) builds it from scratch in about 80 seconds, and a CI pipeline deploys it on a clean runner for every push and pull request.

## Arquitectura

### Nivel 1: el exterior

```mermaid
flowchart LR
    subgraph PC["Equipo del usuario (Linux o WSL2 con Docker)"]
        B["Navegador<br/>web, envios y adminer<br/>.nortelog.localhost:8080"]
        subgraph D["Docker · red k3d-mini-nortelog"]
            LB["serverlb<br/>puerto 8080 → 80"]
            S["server-0<br/>plano de control"]
            A0["agent-0"]
            A1["agent-1"]
        end
    end
    B -->|":8080"| LB
    LB --> S
    LB --> A0
    LB --> A1
```

Cada nodo del clúster es un contenedor de Docker que ejecuta K3s. El balanceador de k3d (`serverlb`) conecta el puerto 8080 del equipo con el puerto 80 de los nodos, donde escucha Traefik. Los navegadores resuelven cualquier nombre terminado en `.localhost` a la máquina local, por eso no hay que tocar `/etc/hosts`.

### Nivel 2: el interior del clúster (namespace `mini-nortelog`)

```mermaid
flowchart LR
    U["Visita<br/>según el nombre de host"] --> T["Traefik<br/>Ingress mini-nortelog"]
    T -->|web| SW["Service web"] --> DW["Deployment web<br/>2 pods nginx"]
    T -->|envios| SE["Service envios"] --> DE["Deployment envios<br/>3 pods whoami"]
    T -->|adminer| SA["Service adminer<br/>80 → 8080"] --> DA["Deployment adminer<br/>1 pod"]
    CM["ConfigMap web-html<br/>index.html"] -.-> DW
    DA -->|"postgres:5432"| SP["Service postgres"] --> DP["Deployment postgres<br/>1 pod"]
    SEC["Secret postgres-credentials<br/>creado desde .env"] -.-> DP
    DP --- PVC["PVC postgres-data<br/>1 GiB · local-path"]
```

Traefik, que ya viene con K3s, lee un único objeto Ingress con tres reglas (una por nombre de host) y reenvía cada visita al Service correspondiente. Adminer encuentra la base de datos por el nombre del Service (`postgres`), no por IP. La contraseña de PostgreSQL vive en un Secret que se crea a partir del fichero `.env`, que nunca se sube a Git.

## Tecnologías

| Herramienta | Versión | Para qué se usa |
|---|---|---|
| k3d | 5.9.0 | Crea el clúster ejecutando los nodos como contenedores de Docker |
| K3s | 1.35.5 (`rancher/k3s:v1.35.5-k3s1`) | La distribución ligera de Kubernetes que corre en cada nodo |
| kubectl y kustomize | 1.31.0 (cliente) | Aplicar los manifiestos y agruparlos con `kubectl apply -k` |
| Traefik | el incluido en K3s | Controlador de Ingress: reparte las visitas por nombre de host |
| nginx | 1.27.3-alpine | Sirve la web corporativa |
| traefik/whoami | v1.10.3 | Simula el seguimiento de envíos: responde con el nombre del pod |
| PostgreSQL | 16.6-alpine | Base de datos con almacenamiento persistente |
| Adminer | 4.8.1 | Administración web de la base de datos |
| make | 4.4.1 | Resume todo el ciclo de vida en unos pocos comandos |
| GitHub Actions | `ubuntu-latest` | Pipeline de validación y despliegue |
| yamllint, kubeconform (v0.6.7) y gitleaks (v8.21.2) | | Validan el YAML, los manifiestos de Kubernetes y que no haya secretos |

## Requisitos previos

- Docker (probado con 29.3.0), k3d (5.9.0), kubectl y make. También `curl` para `make test`.
- **Sistema probado:** Fedora 43 con Docker. No se ha probado en WSL2. La pipeline sí se ejecuta en un runner `ubuntu-latest` de GitHub Actions.
- **Memoria:** con todo desplegado y en reposo, los cuatro contenedores del clúster consumen en total unos 970 MiB. Se recomienda disponer de al menos 4 GB libres para trabajar con holgura (cifra orientativa: no se ha medido el mínimo).
- **kubectl:** en el equipo de pruebas es la 1.31 frente a un servidor 1.35, lo cual supera el margen de versiones soportado (±1) y muestra un aviso. Todo funcionó igualmente, pero es preferible usar un cliente cercano a la versión 1.35.
- El puerto 8080 del equipo debe estar libre.

## Cómo levantarlo

```bash
git clone https://github.com/pueyoo0/mini-nortelog-k8s.git
cd mini-nortelog-k8s
cp .env.example .env          # y cambia la contraseña de ejemplo
make cluster secret deploy test
```

Tarda alrededor de 80 segundos. Al terminar, `make test` comprueba que las tres direcciones responden con HTTP 200:

| Servicio | Dirección |
|---|---|
| Web | http://web.nortelog.localhost:8080 |
| Envíos | http://envios.nortelog.localhost:8080 |
| Adminer | http://adminer.nortelog.localhost:8080 |

En Adminer, elige PostgreSQL, servidor `postgres`, usuario y base de datos los de tu `.env` (por defecto `nortelog`) y la contraseña que hayas puesto.

Otros objetivos del Makefile:

| Comando | Qué hace |
|---|---|
| `make images` | Descarga las imágenes y las importa al clúster con `k3d image import`, para no depender de Docker Hub (usa `docker save --platform`, véase Limitaciones) |
| `make stop` / `make start` | Para y arranca el clúster sin borrarlo, para liberar memoria |
| `make destroy` | Borra el clúster. Los datos de PostgreSQL se pierden |

Procedimiento paso a paso y solución de problemas: [`runbooks/RB-01-despliegue-desde-cero.md`](runbooks/RB-01-despliegue-desde-cero.md).

## Estructura del repositorio

```text
mini-nortelog-k8s/
├── README.md
├── LICENSE                  # MIT
├── .gitignore               # excluye .env y kubeconfig
├── .env.example             # valores de ejemplo; el .env real no se sube
├── .yamllint
├── Makefile
├── k3d/
│   └── cluster.yaml         # definición del clúster
├── k8s/
│   ├── kustomization.yaml
│   ├── namespace.yaml
│   ├── web/                 # ConfigMap, Deployment y Service
│   ├── envios/              # Deployment y Service
│   ├── postgres/            # Deployment, Service y PVC (el Secret no está aquí)
│   ├── adminer/             # Deployment y Service
│   └── ingress.yaml
├── docs/
│   ├── pruebas.md
│   ├── evidencias/
│   └── adr/
│       └── 001-k3d.md
├── runbooks/
│   └── RB-01-despliegue-desde-cero.md
└── .github/workflows/
    └── ci.yml
```

## Pruebas realizadas

Se hicieron siete pruebas, todas documentadas con sus comandos y su salida en [`docs/pruebas.md`](docs/pruebas.md):

| Nº | Prueba | Resultado |
|---|---|---|
| 1 | Autorreparación de la web | El pod borrado se recrea en unos 8 s; las 30 peticiones dan 200 |
| 2 | Reparto de carga de Envíos | 20, 20 y 20 peticiones entre los 3 pods |
| 3 | Escalado de Envíos (3, 5 y 2) | Correcto; en el primer intento un pod nuevo no recibió tráfico y no se pudo reproducir |
| 4 | Actualización y vuelta atrás | Correcto, con un `504` aislado durante la actualización |
| 5 | Caída de un nodo | Servicio mantenido tras ~1 min de errores intermitentes; pods recreados a los 5 min |
| 6 | Persistencia en tres niveles | Los datos sobreviven a borrar el pod y a parar el clúster, pero no a destruirlo |
| 7 | Reconstrucción total | 1 min 18 s y 1 min 22 s |

## Limitaciones

Este proyecto es formativo y **no es una configuración de producción**:

- **k3d no ofrece alta disponibilidad real.** Los nodos son contenedores en un único equipo: si cae el equipo, cae todo. Hay un solo server (plano de control) sin réplicas.
- **Los datos de PostgreSQL no sobreviven a `make destroy`.** `local-path` guarda los datos en el sistema de ficheros del nodo, que en k3d es un volumen efímero. Para conservarlos habría que montar una carpeta del equipo o usar almacenamiento externo.
- **PostgreSQL tiene una sola réplica** y su disco está atado a un nodo: si ese nodo cae, la base queda sin servicio hasta recuperarlo.
- **Todo va por HTTP**, sin TLS ni certificados reales, y sin IP pública.
- **Los Secrets de Kubernetes van en base64**, que no es cifrado. La contraseña de la pipeline es un valor de ejemplo.
- **Un rolling update puede devolver errores aislados** (se observó un `504`), porque los pods no tienen una parada ordenada configurada.
- **Tras caer un nodo, Kubernetes tarda unos 5 minutos en recrear sus pods**, y los pods no vuelven solos al nodo recuperado.
- **Tras reiniciar el clúster**, `kubectl exec` y `kubectl logs` pueden fallar si cambia la IP de un nodo, y el DNS puede tardar unos segundos en volver (ambos observados).
- **`make images` exporta una sola plataforma** (`linux/amd64`, ajustable con `make images PLATFORM=...`). Con Docker 29 y su almacén de imágenes `containerd`, importar directamente con `k3d image import <imagen>` falla en cada nodo con `content digest ... not found` aunque k3d termine con un mensaje de éxito; exportar una sola plataforma con `docker save --platform` lo evita y requiere un Docker reciente. Si algún import falla, el objetivo se detiene con un error.
- La versión de Adminer (4.8.1) está fijada y no es la más reciente.

## Lo que he aprendido

- Kubernetes funciona por **estado deseado**: declaras qué quieres y los controladores lo mantienen; un `Deployment` no gestiona pods, gestiona ReplicaSets, y por eso la vuelta atrás es inmediata.
- **Que algo esté "Running" no significa que esté sirviendo.** Las sondas, los endpoints y el retardo de unos 60 s en marcar un nodo como caído explican los errores que aparecieron en las pruebas.
- El almacenamiento es la parte delicada: `local-path` ata el disco a un nodo, y en k3d ese nodo es un contenedor que desaparece con el clúster.
- Una pipeline que despliega de verdad en un clúster limpio obliga a que todo sea reproducible: nada de pasos manuales ni secretos en el repositorio.
- **Qué mejoraría:** montar una carpeta del equipo para conservar los datos, añadir `preStop` y una parada ordenada para evitar los errores en las actualizaciones, usar TLS en el Ingress y un cliente de kubectl cercano a la versión del servidor.

## Autor y licencia

Proyecto de **Alex Carrascosa Pueyo**, realizado como trabajo formativo del ciclo de Administración de Sistemas Informáticos en Red (ASIR). NorteLog es una empresa ficticia.

Licencia [MIT](LICENSE).
