CLUSTER := mini-nortelog
NS := mini-nortelog
HOSTS := web envios adminer
IMAGES := nginx:1.27.3-alpine traefik/whoami:v1.10.3 postgres:16.6-alpine adminer:4.8.1
PLATFORM ?= linux/amd64

.PHONY: cluster secret deploy test images stop start destroy

cluster:
	k3d cluster create --config k3d/cluster.yaml

secret:
	kubectl create namespace $(NS) --dry-run=client -o yaml | kubectl apply -f -
	kubectl create secret generic postgres-credentials -n $(NS) --from-env-file=.env --dry-run=client -o yaml | kubectl apply -f -
	kubectl label secret postgres-credentials -n $(NS) app=postgres part-of=mini-nortelog --overwrite

deploy:
	kubectl apply -k k8s
	kubectl wait --for=condition=available deployment --all -n $(NS) --timeout=180s

test:
	@for h in $(HOSTS); do \
	  code=$$(curl -s -o /dev/null -w '%{http_code}' --resolve $$h.nortelog.localhost:8080:127.0.0.1 http://$$h.nortelog.localhost:8080); \
	  echo "$$h.nortelog.localhost:8080 -> HTTP $$code"; \
	  [ "$$code" = "200" ] || exit 1; \
	done

images:
	@for i in $(IMAGES); do \
	  docker pull --platform $(PLATFORM) $$i || exit 1; \
	  docker save --platform $(PLATFORM) $$i -o /tmp/mini-nortelog-image.tar || exit 1; \
	  out=$$(k3d image import /tmp/mini-nortelog-image.tar -c $(CLUSTER) 2>&1); echo "$$out"; \
	  if echo "$$out" | grep -q ERRO; then echo "ERROR: no se pudo importar $$i"; exit 1; fi; \
	done; rm -f /tmp/mini-nortelog-image.tar

stop:
	k3d cluster stop $(CLUSTER)

start:
	k3d cluster start $(CLUSTER)

destroy:
	k3d cluster delete $(CLUSTER)
