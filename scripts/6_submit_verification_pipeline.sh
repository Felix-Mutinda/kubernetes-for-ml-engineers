#!/usr/bin/env bash
# ----------------------------------------------------------------
# 6_submit_verification_pipeline.sh - compile + submit the KFP verification run
# WHERE:  INSIDE the VM
# MIRRORS: RUNBOOK.md Phase 6
# ----------------------------------------------------------------
set -euo pipefail
kubectl() { microk8s kubectl "$@"; }
cd "$(dirname "$0")"   # scripts/ - verify_pipeline.py ships alongside this script

[ -f verify_pipeline.py ] || { echo "verify_pipeline.py missing from scripts/"; exit 1; }

echo "==> Installing KFP SDK"
command -v pip3 >/dev/null || { sudo apt-get update -qq && sudo apt-get install -y -qq python3-pip; }
pip3 install --quiet kfp

echo "==> Exposing KFP API (port 8888)"
kubectl port-forward -n kubeflow svc/ml-pipeline 8888:8888 &
PF_PID=$!
trap 'kill "${PF_PID}" 2>/dev/null' EXIT
sleep 5

echo "==> Compiling + submitting"
python3 verify_pipeline.py

echo "Gate: watch the run at http://<VM-IP>:8080/#/runs - Succeeded when green."