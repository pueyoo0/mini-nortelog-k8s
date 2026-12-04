# RB-01: despliegue desde cero

**Objetivo.** Levantar mini-nortelog-k8s en un equipo sin nada previo, hasta tener las tres direcciones respondiendo con HTTP 200.
**Tiempo esperado.** Unos 80 segundos (medido dos veces: 1 min 18 s y 1 min 22 s).
**Cuándo usarlo.** Primera instalación, o para reconstruir el entorno tras un `make destroy` o un fallo grave.

## 1. Requisitos

Comprueba que están instalados y que el 8080 está libre:

```bash
docker version --format '{{.Server.Version}}'
k3d version
kubectl version --client
make --version | head -1
ss -ltn | grep ':8080' || echo "8080 libre"
```

Debe salir una versión de cada herramienta y `8080 libre`. Si Docker no responde, arráncalo (`sudo systemctl start docker` en Linux). Si el 8080 está ocupado, libera ese puerto o cambia `8080:80` en `k3d/cluster.yaml`.

## 2. Preparar las credenciales

```bash
git clone https://github.com/pueyoo0/mini-nortelog-k8s.git
cd mini-nortelog-k8s
cp .env.example .env
```

Edita `.env` y cambia `POSTGRES_PASSWORD` por una contraseña propia. Este fichero no se sube a Git (está en el `.gitignore`).

## 3. Levantar el entorno

```bash
make cluster secret deploy test
```

| Objetivo | Qué hace | Señal de que va bien |
|---|---|---|
| `cluster` | Crea el clúster desde `k3d/cluster.yaml` | `Cluster 'mini-nortelog' created successfully!` |
| `secret` | Crea el namespace y el Secret de PostgreSQL desde `.env` | `secret/postgres-credentials created` |
| `deploy` | Aplica los manifiestos y espera a que los Deployments estén disponibles | `condition met` para los cuatro |
| `test` | Pide cada dirección y exige HTTP 200 | tres líneas con `HTTP 200` |

## 4. Verificar

```bash
kubectl get nodes
kubectl get pods -n mini-nortelog
kubectl get ingress -n mini-nortelog
```

Deben verse los tres nodos `Ready` y siete pods `Running` (2 de web, 3 de envíos, 1 de postgres y 1 de adminer). Abre en el navegador las tres direcciones:

- http://web.nortelog.localhost:8080
- http://envios.nortelog.localhost:8080
- http://adminer.nortelog.localhost:8080

## 5. Operación habitual

| Necesidad | Comando |
|---|---|
| Liberar memoria sin perder nada | `make stop` y, después, `make start` |
| Evitar depender de Docker Hub | `make images` (requiere un Docker reciente; ver el README) |
| Borrarlo todo (**se pierden los datos**) | `make destroy` |

Tras `make start`, espera unos 30 segundos antes de usar `kubectl exec` o consultar la base de datos (véase el apartado siguiente).

## 6. Solución de problemas

La columna **Observado** indica si el caso se vio durante las pruebas (sí) o es una causa previsible que no se llegó a reproducir (no).

| Observado | Síntoma | Causa probable | Qué hacer |
|---|---|---|---|
| sí | Tras `make start`, `psql: could not translate host name "postgres"` | CoreDNS aún no responde (se recrea con el arranque) | Esperar unos segundos y repetir |
| sí | `kubectl exec` o `logs` dan `502 Bad Gateway` y `x509: certificate is valid for ... not ...` | Cambió la IP de un nodo al reiniciar y el certificado del kubelet quedó desajustado (causa deducida del mensaje de error) | Los servicios siguen funcionando; para recuperar `exec` y `logs`, reconstruir con `make destroy` y `make cluster secret deploy test` (se pierden los datos) |
| sí | Un servicio da `502` o `000` durante un minuto tras caer un nodo | Kubernetes tarda ~60 s en marcarlo `NotReady` | Esperar; los pods se recrean solos a los ~5 minutos |
| sí | Adminer se queda cargando al iniciar sesión con la contraseña correcta | No se llegó a confirmar la causa: se resolvió reiniciando Adminer y pegando la contraseña sin salto de línea | `kubectl rollout restart deployment/adminer -n mini-nortelog` y volver a probar |
| no | `make test` da `HTTP 404` justo tras crear el clúster | Traefik aún está arrancando | Esperar unos segundos y repetir `make test` (la pipeline ya reintenta) |
| no | `make deploy` agota el tiempo de espera | Descarga lenta de imágenes de Docker Hub | Ejecutar `make images` y repetir `make deploy` |
| sí | `make images` falla con `ERROR: no se pudo importar ...` | El import de k3d no se pudo completar (con la exportación de varias plataformas, Docker 29 daba `content digest ... not found`) | Comprobar que el Docker es reciente y que `PLATFORM` coincide con la arquitectura del equipo |
| no | El pod de PostgreSQL se queda en `CreateContainerConfigError` | Falta el Secret | Ejecutar `make secret` (con `.env` presente) y esperar |
| no | `make test` falla con `000` desde el principio | El puerto 8080 está ocupado por otro programa | Liberarlo y repetir |

## 7. Si algo se estropea de forma irrecuperable

```bash
make destroy
make cluster secret deploy test
```

Es seguro repetirlo: el entorno es completamente declarativo. Lo único que se pierde son los datos de PostgreSQL, porque `local-path` los guarda dentro de los nodos.
