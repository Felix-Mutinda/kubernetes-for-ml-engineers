#!/usr/bin/env bash
# ----------------------------------------------------------------
# 0_create_vm.sh — create the Multipass VM
# WHERE:  HOST machine (the only script not run inside the VM)
# MIRRORS: RUNBOOK.md Phase 0
# ----------------------------------------------------------------
set -euo pipefail

VM_NAME="${VM_NAME:-k4mle}"
CPUS="${CPUS:-4}"
MEMORY="${MEMORY:-6G}"
DISK="${DISK:-40G}"

command -v multipass >/dev/null || {
  echo "multipass not found — install from https://canonical.com/multipass/install"; exit 1; }

if multipass list | grep -q "^${VM_NAME}"; then
  echo "VM '${VM_NAME}' already exists:"
else
  multipass launch 22.04 --name "${VM_NAME}" --cpus "${CPUS}" --memory "${MEMORY}" --disk "${DISK}"
fi
multipass list | grep "^${VM_NAME}"

multipass list | grep "^${VM_NAME}" | grep -q Running
echo "Gate OK: ${VM_NAME} is Running. Next: multipass shell ${VM_NAME}"