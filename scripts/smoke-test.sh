#!/usr/bin/env bash
# KTHW smoke test (run on control plane node via `make lab-verify` or `make deploy-verify`).
set -euo pipefail
export PATH="/usr/local/bin:${PATH}"
export KUBECONFIG="${KUBECONFIG:-/var/lib/kubernetes/admin.kubeconfig}"
SMOKE_NGINX_IMAGE="${SMOKE_NGINX_IMAGE:-nginx:1.27-alpine}"

echo "=== [1/6] Cluster Info & Node Readiness ==="
kubectl cluster-info
kubectl get nodes -o wide

echo "=== [2/6] Data Encryption at Rest (etcd) ==="
kubectl delete secret kubernetes-the-hard-way --ignore-not-found=true >/dev/null
kubectl create secret generic kubernetes-the-hard-way --from-literal="mykey=mydata"
[ -f /etc/sysconfig/etcdctl ] && { set -a; source /etc/sysconfig/etcdctl; set +a; }
etcdctl get /registry/secrets/default/kubernetes-the-hard-way | grep -aq "k8s:enc:aesgcm:v1:key1" \
  && echo "PASS: Secret is encrypted in etcd with k8s:enc:aesgcm:v1:key1" \
  || { echo "FAIL: Secret encryption prefix k8s:enc:aesgcm:v1:key1 not found in etcd" >&2; exit 1; }

echo "=== [3/6] CoreDNS & Deployment Creation ==="
kubectl -n kube-system rollout status deployment/coredns --timeout=120s
kubectl delete service,deployment nginx --ignore-not-found=true >/dev/null
kubectl create deployment nginx --image="${SMOKE_NGINX_IMAGE}"
kubectl rollout status deployment/nginx --timeout=180s
POD_NAME=$(kubectl get pods -l app=nginx -o jsonpath="{.items[0].metadata.name}")

echo "=== [4/6] Container Exec & Logs (Kubelet Webhook RBAC Check) ==="
kubectl exec "${POD_NAME}" -- nginx -v
kubectl logs "${POD_NAME}" --tail=5

echo "=== [5/6] NodePort Service Connectivity ==="
kubectl expose deployment nginx --port=80 --type=NodePort
NODE_PORT=$(kubectl get svc nginx -o jsonpath="{.spec.ports[0].nodePort}")
NODE_NAME=$(kubectl get pods -l app=nginx -o jsonpath="{.items[0].spec.nodeName}")
echo "Testing http://${NODE_NAME}:${NODE_PORT} ..."
curl -fsSI "http://${NODE_NAME}:${NODE_PORT}" | head -n 5

echo "=== [6/6] Cleanup Test Resources ==="
kubectl delete service,deployment nginx --ignore-not-found=true
kubectl delete secret kubernetes-the-hard-way --ignore-not-found=true
echo "ALL SMOKE TESTS PASSED!"
