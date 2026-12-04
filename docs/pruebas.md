# Pruebas realizadas

Entorno: Fedora 43, Docker 29.3.0, k3d 5.9.0 (K3s v1.35.5) y kubectl 1.31.0. Todas las pruebas se hicieron sobre el clúster `mini-nortelog` creado con `make cluster` y desplegado con `make secret deploy`. Namespace: `mini-nortelog`.

Las salidas están recortadas a las líneas relevantes. Dos de las pruebas guardan además su registro completo en `docs/evidencias/`.

## Resumen

| Nº | Prueba | Resultado |
|---|---|---|
| 1 | Autorreparación de la web | Correcto: el pod borrado se recrea en unos 8 s y las 30 peticiones dan 200 |
| 2 | Reparto de carga de Envíos | Correcto: 20, 20 y 20 peticiones entre los 3 pods |
| 3 | Escalado de Envíos (3, 5 y 2) | Correcto, con una anomalía en el primer intento (4 de 5 pods recibieron tráfico) |
| 4 | Actualización y vuelta atrás | Correcto, con un `504` aislado durante la actualización |
| 5 | Caída de un nodo | Servicio mantenido tras ~1 min de errores intermitentes; pods recreados a los 5 min |
| 6 | Persistencia en tres niveles | Sobreviven al borrado del pod y a parar el clúster; no sobreviven a destruirlo |
| 7 | Reconstrucción total | 1 min 18 s y 1 min 22 s |

## Prueba 1: autorreparación

**Objetivo.** Comprobar que, si un pod de la web desaparece, el Deployment crea otro y la web sigue respondiendo.

**Procedimiento.** Se borró un pod de la web y se observó qué ocurría:

```bash
POD=$(kubectl get pods -n mini-nortelog -l app=web -o jsonpath='{.items[0].metadata.name}')
kubectl delete pod -n mini-nortelog "$POD" --wait=false
kubectl get pods -n mini-nortelog -l app=web
kubectl get events -n mini-nortelog --sort-by=.lastTimestamp | grep web | tail -6
```

**Resultado.**

```text
pod "web-854d98bdc5-k4cg7" deleted
NAME                   READY   STATUS        RESTARTS   AGE
web-854d98bdc5-k4cg7   1/1     Terminating   0          5h25m
web-854d98bdc5-lfz4t   1/1     Running       2 (3h42m ago)   9h

(8 segundos después)
web-854d98bdc5-lfz4t   1/1     Running   2 (3h41m ago)   9h
web-854d98bdc5-t8fkm   1/1     Running   0               8s

Scheduled         pod/web-854d98bdc5-t8fkm   Successfully assigned ... to k3d-mini-nortelog-agent-0
Killing           pod/web-854d98bdc5-k4cg7   Stopping container nginx
Pulled            pod/web-854d98bdc5-t8fkm   Container image "nginx:1.27.3-alpine" already present on machine
SuccessfulCreate  replicaset/web-854d98bdc5  Created pod: web-854d98bdc5-t8fkm
```

Para comprobar la disponibilidad se repitió la prueba lanzando 30 peticiones (una cada 0,5 s) mientras se borraba otro pod (`web-854d98bdc5-lfz4t`, sustituido por `web-854d98bdc5-nz42g`):

```text
200 200 200 200 200 200 200 200 200 200 200 200 200 200 200
200 200 200 200 200 200 200 200 200 200 200 200 200 200 200
```

Las 30 peticiones devolvieron `200`, sin ningún error.

**Explicación.** El Deployment no gestiona los pods directamente: lo hace su ReplicaSet, un controlador que compara continuamente los pods que existen con `replicas: 2`. Al desaparecer uno, detecta 1 de 2 y crea otro; el scheduler lo asignó a `agent-0`. La imagen ya estaba en ese nodo (`already present on machine`), así que no hubo descarga y el pod arrancó en segundos. Mientras tanto, el Service seguía enviando el tráfico al pod que quedaba, por eso la web no se cae: es la razón de tener 2 réplicas.

## Prueba 2: reparto de carga

**Objetivo.** Comprobar que el Service reparte las peticiones de Envíos entre sus pods.

**Procedimiento.** Con 3 réplicas, se lanzaron 60 peticiones a `http://envios.nortelog.localhost:8080` y se contó qué pod respondía (`whoami` devuelve su nombre en `Hostname`):

```bash
kubectl get pods -n mini-nortelog -l app=envios -o wide
kubectl get endpoints envios -n mini-nortelog
for i in $(seq 1 60); do curl -s http://envios.nortelog.localhost:8080 | grep Hostname; done | sort | uniq -c
```

**Resultado.**

```text
NAME                     READY   STATUS    NODE
envios-69b9d75fdb-bqgc9  1/1     Running   k3d-mini-nortelog-agent-1
envios-69b9d75fdb-prmkx  1/1     Running   k3d-mini-nortelog-agent-0
envios-69b9d75fdb-tht66  1/1     Running   k3d-mini-nortelog-agent-1

NAME     ENDPOINTS
envios   10.42.1.33:80,10.42.1.36:80,10.42.2.26:80

     20 Hostname: envios-69b9d75fdb-bqgc9
     20 Hostname: envios-69b9d75fdb-prmkx
     20 Hostname: envios-69b9d75fdb-tht66
```

El reparto fue exactamente equitativo, y los 3 endpoints del Service coinciden con las IPs de los 3 pods.

**Explicación.** El Ingress de Traefik recibe la petición, la reenvía al Service `envios` y reparte entre sus pods de forma rotatoria, por eso salen siempre los mismos tres nombres. Es distinto de `kubectl port-forward`: ese comando abre un túnel a **un solo pod**, de modo que con él todas las respuestas salían del mismo (comprobado al desplegar Envíos). El reparto real solo se ve al pasar por el Ingress.

## Prueba 3: escalado de Envíos

**Objetivo.** Comprobar que se puede cambiar el número de réplicas en caliente y que el reparto se adapta.

**Procedimiento.** Se escaló de 3 a 5 réplicas, se midió el reparto con 50 peticiones, se bajó a 2 y finalmente se volvió a 3, el valor del manifiesto:

```bash
kubectl scale deployment envios -n mini-nortelog --replicas=5
kubectl rollout status deployment/envios -n mini-nortelog
for i in $(seq 1 50); do curl -s http://envios.nortelog.localhost:8080 | grep Hostname; done | sort | uniq -c
kubectl scale deployment envios -n mini-nortelog --replicas=2
```

**Resultado: de 3 a 5, primer intento.** Con 5 pods `1/1 Running`, solo 4 de ellos recibieron tráfico en las 50 peticiones:

```text
     12 Hostname: envios-69b9d75fdb-bqgc9
     12 Hostname: envios-69b9d75fdb-prmkx
     13 Hostname: envios-69b9d75fdb-spxx8
     13 Hostname: envios-69b9d75fdb-tht66
```

El pod nuevo `envios-69b9d75fdb-f9np7` no atendió ninguna petición, aunque el `rollout status` ya había terminado.

**Resultado: de 3 a 5, repetición.** Al repetir la subida a 5 y medir dos veces, `kubectl get endpoints` listó 5 IPs y los 5 pods recibieron tráfico desde la primera medición, sin diferencias a los 15 segundos:

```text
--- justo después ---            --- 15 s después ---
 10 ...-7tbqd                     10 ...-7tbqd
 10 ...-bqgc9                     10 ...-bqgc9
 10 ...-c8z9k                     10 ...-c8z9k
 10 ...-l5nqg                     10 ...-l5nqg
 10 ...-prmkx                     10 ...-prmkx
```

La anomalía del primer intento **no se reprodujo y no se identificó su causa**. La hipótesis es un retardo en la incorporación del pod nuevo a los destinos de Traefik, pero no se pudo confirmar.

**Resultado: de 5 a 2.** Tres pods pasaron a `Terminating` y quedaron 2, que se repartieron 40 peticiones a partes iguales (20 y 20). Después se volvió a `3/3`:

```text
NAME     READY   UP-TO-DATE   AVAILABLE   AGE
envios   3/3     3            3           9h
```

**Explicación.** `kubectl scale` modifica el estado del clúster, pero no el fichero YAML: el repositorio sigue diciendo `replicas: 3`. Es una diferencia entre el estado declarado en Git y el estado vivo, y por eso al terminar se devolvió el Deployment a 3 réplicas. En un entorno real, el cambio duradero se haría editando el manifiesto y volviendo a aplicarlo.

## Prueba 4: actualización y vuelta atrás

**Objetivo.** Comprobar que una nueva versión se despliega sin cortar el servicio (rolling update) y que se puede deshacer.

**Procedimiento.** Se cambió la imagen de Envíos de `traefik/whoami:v1.10.3` a `v1.10.4` mientras se lanzaban 60 peticiones (una cada 0,5 s):

```bash
kubectl set image deployment/envios whoami=traefik/whoami:v1.10.4 -n mini-nortelog
kubectl annotate deployment/envios -n mini-nortelog kubernetes.io/change-cause="actualiza whoami a v1.10.4" --overwrite
kubectl rollout status deployment/envios -n mini-nortelog
kubectl rollout history deployment/envios -n mini-nortelog
kubectl get rs -n mini-nortelog -l app=envios
```

**Resultado de la actualización.** De las 60 peticiones, una devolvió `504`; el resto, `200`. El despliegue terminó correctamente:

```text
deployment "envios" successfully rolled out
REVISION  CHANGE-CAUSE
1         <none>
2         actualiza whoami a v1.10.4

NAME                DESIRED   CURRENT   READY   AGE
envios-678b5dc445   3         3         3       57s
envios-69b9d75fdb   0         0         0       9h
```

**Resultado de la vuelta atrás.**

```bash
kubectl rollout undo deployment/envios -n mini-nortelog
make test
```

```text
deployment.apps/envios rolled back
REVISION  CHANGE-CAUSE
2         actualiza whoami a v1.10.4
3         <none>

NAME                DESIRED   CURRENT   READY
envios-678b5dc445   0         0         0
envios-69b9d75fdb   3         3         3

web.nortelog.localhost:8080 -> HTTP 200
envios.nortelog.localhost:8080 -> HTTP 200
adminer.nortelog.localhost:8080 -> HTTP 200
```

Los 3 pods volvieron a `traefik/whoami:v1.10.3`; la revisión 2 usa `v1.10.4` y la 3, `v1.10.3`.

**Explicación.** El Deployment no cambia los pods: cambia de ReplicaSet. Al actualizar crea uno nuevo (`678b5dc445`) y escala el viejo a 0, sin borrarlo; por eso la vuelta atrás es inmediata, porque solo reactiva el ReplicaSet anterior. El historial no se pierde: `undo` crea la revisión 3, equivalente a la 1, y la 1 desaparece del listado.

**Anomalía.** Una de las 60 peticiones devolvió `504`. Un rolling update no garantiza cero errores cuando los pods no se retiran de forma ordenada: es probable que Traefik enviara una petición a un pod que estaba terminando. No se confirmó con los logs de Traefik, así que es una hipótesis; una mejora sería añadir un `preStop` y ajustar `terminationGracePeriodSeconds`.

## Prueba 5: caída de un nodo

**Objetivo.** Observar qué sigue respondiendo, qué se recupera solo y cuánto tarda cuando cae un nodo.

**Procedimiento.** Con un bucle que cada 15 segundos registra la hora, el estado del nodo, los pods listos y el código HTTP de cada servicio, se paró `agent-1` a las 08:46:19 y se arrancó de nuevo a las 08:56:40:

```bash
k3d node stop k3d-mini-nortelog-agent-1
k3d node start k3d-mini-nortelog-agent-1
```

El registro completo está en [`evidencias/prueba5-nodo.txt`](evidencias/prueba5-nodo.txt).

**Situación de partida.** En `agent-1` había 3 pods: `envios-69b9d75fdb-2gvwg`, `envios-69b9d75fdb-5nzlb` y `web-854d98bdc5-k4f6c`. `adminer` estaba en `agent-0` y `postgres` en `server-0`.

**Resultado.**

| Hora | Observación |
|---|---|
| 08:46:19 | Se para `agent-1` |
| 08:46:31 a 08:47:08 | El nodo aún figura como `Ready` y aparecen respuestas `000` (timeout de 3 s) en `web` y `envios` |
| 08:47:23 | Primera línea con `agent-1=NotReady`, unos 60 s después de la parada. Desde aquí, `200` en los tres servicios |
| 08:47:23 a 08:51:57 | Con el nodo caído, los tres servicios responden `200`. El contador de pods listos sigue en `7/7` |
| 08:52:12 | Pasados los 5 minutos de gracia aparecen 3 pods nuevos: contador `5/10`, luego `7/10` |
| 08:56:40 | Se arranca `agent-1` |
| 08:56:50 | `agent-1=Ready` |
| 08:57:00 | `pods_listos=7/7`: los pods viejos en `Terminating` desaparecen |

Los pods nuevos (`envios-69b9d75fdb-8c9lx`, `envios-69b9d75fdb-8zkd4` y `web-854d98bdc5-f4cw4`) se crearon en `server-0`. Tras recuperar el nodo, `agent-1` quedó sin pods:

```text
NAME                       NODE
adminer-9b844744c-tnxhn    k3d-mini-nortelog-agent-0
envios-69b9d75fdb-82mvd    k3d-mini-nortelog-agent-0
envios-69b9d75fdb-8c9lx    k3d-mini-nortelog-server-0
envios-69b9d75fdb-8zkd4    k3d-mini-nortelog-server-0
postgres-55dd47f9b5-b6mg4  k3d-mini-nortelog-server-0
web-854d98bdc5-f4cw4       k3d-mini-nortelog-server-0
web-854d98bdc5-t8fkm       k3d-mini-nortelog-agent-0
```

`make test` dio `HTTP 200` en las tres URLs, y `postgres` respondió con normalidad (`select now()` en `07:58:23 UTC`).

**Explicación.**
- **El primer minuto es el peor.** Kubernetes tarda unos 60 segundos en marcar un nodo como `NotReady`; hasta entonces sigue enviando tráfico a sus pods, y por eso aparecieron los `000`. En cuanto lo marcó, los pods de ese nodo dejaron de recibir tráfico y todo volvió a `200`.
- **El servicio se mantuvo con menos capacidad**, porque `web` y `envios` tienen réplicas en otros nodos: durante unos 5 minutos funcionaron con 1 réplica de 3 en Envíos y 1 de 2 en la web.
- **La recuperación automática llega a los 5 minutos**, el valor `tolerationSeconds: 300` que K3s añade a los pods. Pasado ese tiempo, el Deployment recrea los pods perdidos en otros nodos.
- **Los pods no vuelven solos a `agent-1`**: Kubernetes no reequilibra al recuperar un nodo.
- **El contador de pods listos (`7/7`) engaña**: los pods de un nodo caído siguen figurando como `1/1` hasta que se evicta el pod. La señal fiable son los códigos HTTP.
- **Adminer y PostgreSQL no se vieron afectados** porque estaban en `agent-0` y `server-0`. Si PostgreSQL hubiera estado en `agent-1`, habría quedado sin servicio hasta recuperar el nodo, porque su disco `local-path` está atado a un nodo concreto.

Los `000` iniciales se atribuyen a que Kubernetes aún no había marcado el nodo como caído; es la explicación que encaja con los tiempos, pero no se verificó con los logs de Traefik.

## Prueba 6: persistencia en tres niveles

**Objetivo.** Comprobar si una tabla con 3 filas sobrevive a: (a) borrar el pod de PostgreSQL, (b) `make stop` y `make start`, y (c) `make destroy` y reconstruir.

**Preparación.**

```sql
CREATE TABLE envios (id serial PRIMARY KEY, destino text, estado text);
INSERT INTO envios (destino, estado) VALUES ('Bilbao', 'en reparto'), ('Zaragoza', 'entregado'), ('Santander', 'pendiente');
```

```text
 id |  destino  |   estado
----+-----------+------------
  1 | Bilbao    | en reparto
  2 | Zaragoza  | entregado
  3 | Santander | pendiente
(3 rows)
```

### a) Borrar el pod de PostgreSQL: los datos sobreviven

```text
postgres-55dd47f9b5-b6mg4   1/1   Running   13h   10.42.0.27   k3d-mini-nortelog-server-0
pod "postgres-55dd47f9b5-b6mg4" deleted
postgres-55dd47f9b5-jvtl8   1/1   Running   7s    10.42.0.32   k3d-mini-nortelog-server-0
(3 rows)
```

El pod nuevo se creó en el mismo nodo y las 3 filas seguían.

### b) `make stop` y `make start`: los datos sobreviven

Con un clúster nuevo y la tabla recreada, se ejecutó `make stop`, `make start` y se esperó al pod:

```text
pod/postgres-55dd47f9b5-jgcfs condition met
postgres-55dd47f9b5-jgcfs   1/1   Running   1 (12s ago)   3m26s   k3d-mini-nortelog-agent-0

psql: error: could not translate host name "postgres" to address: Try again

NAME                       READY   STATUS    RESTARTS   AGE
coredns-8db54c48d-bjgkd    1/1     Running   0          104s

 id |  destino  |   estado
  1 | Bilbao    | en reparto
  2 | Zaragoza  | entregado
  3 | Santander | pendiente
(3 rows)
```

El primer intento de consulta falló por un error de DNS transitorio: justo después del arranque, CoreDNS (que se había recreado 104 s antes) aún no resolvía el nombre `postgres`. Veinte segundos después, la consulta mostró las 3 filas.

En un primer intento anterior, en otro clúster, el `kubectl exec` falló con `502 Bad Gateway` tras reiniciar. El error de `kubectl logs` lo explicó: `x509: certificate is valid for 127.0.0.1, ::1, 172.24.0.3, not 172.24.0.2`, es decir, el certificado del kubelet no coincidía con la IP actual de `server-0`. Los servicios y los datos no se vieron afectados, solo `exec` y `logs`. La causa de que la IP cambiase al reiniciar (el orden en que Docker asigna las direcciones) es una inferencia, no una comprobación.

### Dónde guarda `local-path` los datos

```text
PV                                         NODO
pvc-04eab3ae-4d33-4412-8ddc-d29f3b6a7f71   k3d-mini-nortelog-server-0

$ docker exec k3d-mini-nortelog-server-0 ls -la /var/lib/rancher/k3s/storage
drwxrwxrwx  pvc-04eab3ae-4d33-4412-8ddc-d29f3b6a7f71_mini-nortelog_postgres-data

$ docker inspect k3d-mini-nortelog-server-0 --format '{{range .Mounts}}...'
volume /var/lib/rancher/k3s   149376973e66...   (volumen anónimo)
volume /var/log               88bcbc175f37...   (volumen anónimo)
volume /k3d/images            k3d-mini-nortelog-images
volume /var/lib/cni           5f36d9a3985b...   (volumen anónimo)
volume /var/lib/kubelet       e378dcbfdb30...   (volumen anónimo)
```

El PV está atado a `server-0`, y sus ficheros están dentro del contenedor de ese nodo, en `/var/lib/rancher/k3s/storage`, que es un **volumen anónimo de Docker** montado en `/var/lib/rancher/k3s`.

### c) `make destroy` y reconstruir: los datos se pierden

```text
$ docker volume ls -q | grep -c "$VOL"     (antes de destruir)
1
$ make destroy
INFO Successfully deleted cluster mini-nortelog!
$ docker volume ls -q | grep -c "$VOL"     (después)
0

$ make cluster secret deploy test
$ kubectl exec ... select * from envios;
ERROR:  relation "envios" does not exist
```

El volumen de datos desapareció con el clúster, y el pod nuevo arrancó con una base vacía.

### Conclusión de la prueba 6

| Nivel | ¿Sobreviven los datos? | Por qué |
|---|---|---|
| a) Borrar el pod | Sí | El PVC y el PV siguen existiendo; el pod nuevo vuelve al mismo nodo, porque el PV está atado a él |
| b) `make stop` / `make start` | Sí | Parar el clúster para los contenedores de los nodos, pero no los elimina ni borra su volumen |
| c) `make destroy` | **No** | `k3d cluster delete` elimina los contenedores de los nodos y su volumen anónimo, que es donde `local-path` guardaba los datos |

`local-path` guarda los datos en el sistema de ficheros del propio nodo, y en k3d los nodos son contenedores efímeros. Para que los datos sobrevivieran a destruir el clúster habría que montar una carpeta del equipo en los nodos o usar un almacenamiento externo.

## Prueba 7: reconstrucción total

**Objetivo.** Medir cuánto tarda en estar todo funcionando desde un clúster borrado.

**Procedimiento.** Con el clúster destruido, se ejecutó un único comando cronometrado:

```bash
make destroy
( time make cluster secret deploy test ) 2>&1 | tee /tmp/prueba7-reconstruccion.txt
```

**Resultado.** Se midió en dos ocasiones (el registro de la segunda está en [`evidencias/prueba7-reconstruccion.txt`](evidencias/prueba7-reconstruccion.txt)):

```text
deployment.apps/adminer condition met
deployment.apps/envios condition met
deployment.apps/postgres condition met
deployment.apps/web condition met
web.nortelog.localhost:8080 -> HTTP 200
envios.nortelog.localhost:8080 -> HTTP 200
adminer.nortelog.localhost:8080 -> HTTP 200
make cluster secret deploy test  0,76s user 0,17s system 1% cpu 1:22,64 total
```

| Ejecución | Tiempo total |
|---|---|
| Primera | 1 min 18,49 s |
| Segunda | 1 min 22,64 s |

**Explicación.** Desde un clúster borrado hasta las tres URLs respondiendo `200` pasan unos 80 segundos, con un solo comando. El tiempo de CPU propio es inferior a un segundo: casi todo el tiempo es de espera, para crear los nodos, descargar las imágenes de Docker Hub en cada nodo nuevo y esperar a que los Deployments estén disponibles. Para evitar depender de Docker Hub existe `make images`, que descarga las imágenes en el equipo y las importa al clúster.

## Hallazgos y límites

Además de los resultados esperados, las pruebas dejaron comportamientos que conviene tener presentes:

- Un rolling update de Envíos produjo una respuesta `504` aislada entre 60 peticiones.
- En el primer escalado a 5 réplicas, un pod nuevo no recibió tráfico; no se pudo reproducir.
- Tras la caída de un nodo, Kubernetes tarda alrededor de un minuto en marcarlo como `NotReady` y cinco más en recrear sus pods.
- Tras reiniciar el clúster, `kubectl exec` y `kubectl logs` pueden fallar si cambia la IP de un nodo, y la resolución DNS puede tardar unos segundos en volver.
- Los datos de PostgreSQL no sobreviven a destruir el clúster.
- La primera versión de `make images` no importaba nada: con Docker 29 (almacén de imágenes `containerd`), `k3d image import <imagen>` daba `content digest ... not found` en cada nodo y, aun así, terminaba con `Successfully imported`. Se detectó al probarlo, y se corrigió exportando una sola plataforma con `docker save --platform` y haciendo que el objetivo falle si k3d registra un error. Tras la corrección, los cuatro imports terminaron sin errores, en 21 y en 15,5 segundos en dos ejecuciones.
