#!/usr/bin/env bash
# ----------------------------------------------------------------
# 2_install_data_services.sh - Postgres + Redis via Helm
# WHERE:  INSIDE the VM
# MIRRORS: RUNBOOK.md Phase 2
# ----------------------------------------------------------------
set -euo pipefail
kubectl() { microk8s kubectl "$@"; }
POSTGRES_PASSWORD="${POSTGRES_PASSWORD:-mlflow-feast}"

echo "==> Installing Helm + repo"
command -v helm >/dev/null || sudo snap install helm --classic
helm repo add bitnami https://charts.bitnami.com/bitnami 2>/dev/null || true
helm repo update

echo "==> Exporting kubeconfig for standalone tools"
mkdir -p "${HOME}/.kube"
(microk8s config 2>/dev/null || sudo microk8s config) | tee "${HOME}/.kube/config" >/dev/null
chmod 600 "${HOME}/.kube/config"

echo "==> Installing Postgres"
cat <<EOF > /tmp/postgres-values.yaml
auth:
  postgresPassword: "${POSTGRES_PASSWORD}"
EOF
helm upgrade --install postgres bitnami/postgresql \
  --namespace data --create-namespace -f /tmp/postgres-values.yaml

echo "==> Installing Redis (standalone, no auth - local learning cluster only)"
helm upgrade --install redis bitnami/redis --namespace data \
  --set architecture=standalone --set auth.enabled=false

echo "==> Waiting for rollouts"
kubectl rollout status statefulset/postgres-postgresql -n data --timeout=300s
kubectl rollout status statefulset/redis-master -n data --timeout=300s

echo "==> Gate checks"
kubectl exec -n data postgres-postgresql-0 -- pg_isready -U postgres
kubectl exec -n data redis-master-0 -- redis-cli ping
echo "Gate OK: Postgres accepting connections, Redis PONG"