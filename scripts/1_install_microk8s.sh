#!/usr/bin/env bash
# ----------------------------------------------------------------
# 1_install_microk8s.sh - install MicroK8s + addons
# WHERE:  INSIDE the VM (multipass shell k4mle)
# MIRRORS: RUNBOOK.md Phase 1
# ----------------------------------------------------------------
set -euo pipefail
MICROK8S_CHANNEL="${MICROK8S_CHANNEL:-1.30/stable}"

echo "==> Installing MicroK8s (${MICROK8S_CHANNEL})"
sudo snap install microk8s --channel "${MICROK8S_CHANNEL}" --classic 2>/dev/null \
  || sudo snap refresh microk8s

if ! groups | grep -q microk8s; then
  sudo usermod -a -G microk8s "${USER}"
  sudo chown -R "${USER}" "${HOME}/.kube" 2>/dev/null || true
  echo "NOTE: added ${USER} to 'microk8s' group - run 'newgrp microk8s' (or open a new shell) for interactive use."
fi

echo "==> Waiting for control plane"
sudo microk8s status --wait-ready

echo "==> Enabling addons"
sudo microk8s enable dns hostpath-storage

echo "==> Gate check"
sudo microk8s kubectl get nodes
sudo microk8s kubectl get nodes | grep -q " Ready"
echo "Gate OK: node is Ready. Add to your shell: alias kubectl=\"microk8s kubectl\""