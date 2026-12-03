CLUSTER := mini-nortelog

.PHONY: cluster stop start destroy

cluster:
	k3d cluster create --config k3d/cluster.yaml

stop:
	k3d cluster stop $(CLUSTER)

start:
	k3d cluster start $(CLUSTER)

destroy:
	k3d cluster delete $(CLUSTER)
