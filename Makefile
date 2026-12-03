CLUSTER := mini-nortelog
NS := mini-nortelog
.PHONY: cluster secret stop start destroy

cluster:
	k3d cluster create --config k3d/cluster.yaml

stop:
	k3d cluster stop $(CLUSTER)

start:
	k3d cluster start $(CLUSTER)

destroy:
	k3d cluster delete $(CLUSTER)
secret:
	kubectl create namespace $(NS) --dry-run=client -o yaml | kubectl apply -f -
	kubectl create secret generic postgres-credentials -n $(NS) --from-env-file=.env --dry-run=client -o yaml | kubectl apply -f -
	kubectl label secret postgres-credentials -n $(NS) app=postgres part-of=mini-nortelog --overwrite
