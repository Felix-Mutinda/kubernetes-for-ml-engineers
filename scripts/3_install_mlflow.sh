#!/usr/bin/env bash
# ----------------------------------------------------------------
# 3_install_mlflow.sh - MLflow on Postgres backend (InitContainer pattern)
# WHERE:  INSIDE the VM
# MIRRORS: RUNBOOK.md Phase 3
# ----------------------------------------------------------------
set -euo pipefail
kubectl() { microk8s kubectl "$@"; }
POSTGRES_PASSWORD="${POSTGRES_PASSWORD:-mlflow-feast}"
cd "${HOME}"

echo "==> Cloning infra repo (if missing)"
[ -d kubernetes-for-ml-engineers ] || git clone https://github.com/Felix-Mutinda/kubernetes-for-ml-engineers
cd kubernetes-for-ml-engineers

echo "==> Creating mlflow database (idempotent)"
kubectl exec -n data postgres-postgresql-0 -- env PGPASSWORD="${POSTGRES_PASSWORD}" \
  psql -U postgres -tc "SELECT 1 FROM pg_database WHERE datname='mlflow'" | grep -q 1 \
  || kubectl exec -n data postgres-postgresql-0 -- env PGPASSWORD="${POSTGRES_PASSWORD}" \
       psql -U postgres -c "CREATE DATABASE mlflow;"

echo "==> Applying manifests"
kubectl apply -f manifests/mlflow.yaml
kubectl rollout status deployment/mlflow -n data --timeout=300s

echo "==> Gate check (HTTP 200)"
kubectl port-forward -n data svc/mlflow 5000:5000 &
PF_PID=$!; sleep 5
curl -sf -o /dev/null -w "HTTP %{http_code}\n" localhost:5000
kill "${PF_PID}"
echo "Gate OK: MLflow is up. UI: kubectl port-forward -n data svc/mlflow --address 0.0.0.0 5000:5000"