#!/usr/bin/env bash
# ----------------------------------------------------------------
# 4_install_kubeflow_pipelines.sh - KFP standalone "dev" flavor (official docs)
# WHERE:  INSIDE the VM
# MIRRORS: RUNBOOK.md Phase 4
# NOTE: uses standard kubectl - MicroK8s's bundled kubectl hits the
#       snap confinement bug on remote kustomize fetches.
# ----------------------------------------------------------------
set -euo pipefail
PIPELINE_VERSION="${PIPELINE_VERSION:-2.17.0}"
K=/snap/bin/kubectl

command -v "${K}" >/dev/null || sudo snap install kubectl --classic

echo "==> Cluster-scoped resources (CRDs)"
"${K}" apply -k "github.com/kubeflow/pipelines/manifests/kustomize/cluster-scoped-resources?ref=${PIPELINE_VERSION}"

echo "==> Waiting for CRD registration"
"${K}" wait --for condition=established --timeout=60s crd/applications.app.k8s.io

echo "==> Deploying dev environment (few minutes of image pulls)"
"${K}" apply -k "github.com/kubeflow/pipelines/manifests/kustomize/env/dev?ref=${PIPELINE_VERSION}"

echo "==> Waiting for core deployments"
"${K}" rollout status deployment/ml-pipeline -n kubeflow --timeout=600s
"${K}" rollout status deployment/ml-pipeline-ui -n kubeflow --timeout=600s
"${K}" get pods -n kubeflow

echo "Gate OK: KFP deployed. UI: ${K} port-forward -n kubeflow svc/ml-pipeline-ui 8080:80 --address 0.0.0.0"