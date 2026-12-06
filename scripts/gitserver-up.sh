#!/usr/bin/env bash
# Site Git server (GitOps source of truth inside the perimeter) + in-cluster Service pointing to it.
set -euo pipefail
cd "$(dirname "$0")/.."
if ! docker inspect ccl-git >/dev/null 2>&1; then
  docker image inspect ccl-gitserver:1 >/dev/null 2>&1 || docker build -q -t ccl-gitserver:1 tools/gitserver >/dev/null
  docker run -d --name ccl-git --label ccl-lab=1 --restart unless-stopped --network ccl-net \
    -p 127.0.0.1:28418:8000 -v ccl-git-data:/srv/git ccl-gitserver:1 >/dev/null
fi
docker start ccl-git >/dev/null
docker exec ccl-git sh -c 'test -d /srv/git/gridcc.git || git init -q --bare -b main /srv/git/gridcc.git'
IP=$(docker inspect -f '{{(index .NetworkSettings.Networks "ccl-net").IPAddress}}' ccl-git)
kubectl create namespace ccl-infra --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Service
metadata: {name: git, namespace: ccl-infra}
spec: {ports: [{name: http, port: 80, targetPort: 8000}]}
---
apiVersion: discovery.k8s.io/v1
kind: EndpointSlice
metadata: {name: git-1, namespace: ccl-infra, labels: {kubernetes.io/service-name: git}}
addressType: IPv4
ports: [{name: http, port: 8000}]
endpoints: [{addresses: ["$IP"]}]
YAML
echo "site git: http://127.0.0.1:28418/gridcc.git (in cluster: http://git.ccl-infra.svc/gridcc.git -> $IP)"
