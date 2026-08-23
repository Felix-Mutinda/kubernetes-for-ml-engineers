#!/usr/bin/env bash
# ----------------------------------------------------------------
# 5_build_and_materialize_features.sh - dbt offline features + Feast materialization
# WHERE:  INSIDE the VM
# MIRRORS: RUNBOOK.md Phase 5
# NOTE: bridges cluster services to localhost via port-forward so the
#       local-first fti-continuous-ml repo works unchanged.
# ----------------------------------------------------------------
set -euo pipefail
kubectl() { microk8s kubectl "$@"; }
POSTGRES_PASSWORD="${POSTGRES_PASSWORD:-mlflow-feast}"
cd "${HOME}"

echo "==> Creating fti_user + fti_db (idempotent)"
kubectl exec -n data postgres-postgresql-0 -- env PGPASSWORD="${POSTGRES_PASSWORD}" \
  psql -U postgres -tc "SELECT 1 FROM pg_roles WHERE rolname='fti_user'" | grep -q 1 \
  || kubectl exec -n data postgres-postgresql-0 -- env PGPASSWORD="${POSTGRES_PASSWORD}" \
       psql -U postgres -c "CREATE USER fti_user WITH PASSWORD 'fti_password';"
kubectl exec -n data postgres-postgresql-0 -- env PGPASSWORD="${POSTGRES_PASSWORD}" \
  psql -U postgres -tc "SELECT 1 FROM pg_database WHERE datname='fti_db'" | grep -q 1 \
  || kubectl exec -n data postgres-postgresql-0 -- env PGPASSWORD="${POSTGRES_PASSWORD}" \
       psql -U postgres -c "CREATE DATABASE fti_db OWNER fti_user;"

echo "==> Bridging cluster to localhost"
kubectl port-forward -n data svc/postgres-postgresql 5432:5432 & PF1=$!
kubectl port-forward -n data svc/redis-master 6379:6379 & PF2=$!
trap 'kill "${PF1}" "${PF2}" 2>/dev/null' EXIT
sleep 5

echo "==> Installing uv + cloning pipeline repo"
command -v uv >/dev/null || curl -LsSf https://astral.sh/uv/install.sh | sh
export PATH="${HOME}/.local/bin:${PATH}"
[ -d fti-continuous-ml ] || git clone https://github.com/Felix-Mutinda/fti-continuous-ml
cd fti-continuous-ml
uv sync

echo "==> Ingesting data + building features (dbt)"
uv run python data/ingest_data.py
uv run dbt run --project-dir dbt --profiles-dir dbt

echo "==> Feast apply + materialize"
uv run feast -c feast/ apply
uv run feast -c feast/ materialize-incremental "$(date -u +"%Y-%m-%dT%H:%M:%S")"

echo "==> Gate check"
COUNT=$(kubectl exec -n data redis-master-0 -- redis-cli dbsize)
echo "Redis dbsize: ${COUNT}"
[ "${COUNT}" -gt 0 ]
echo "Gate OK: features are live in the online store"