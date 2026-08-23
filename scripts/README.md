# Convenience scripts

These mirror `RUNBOOK.md` phase-for-phase. **Read the runbook first** - the scripts skip the
explanations and assume you know what each phase does.

- `0_create_vm.sh` runs on your **host machine**. Everything else runs **inside the VM**.
- Scripts are idempotent: re-running them is safe.
- Run everything in order: `for s in 1_install_microk8s.sh 2_install_data_services.sh 3_install_mlflow.sh 4_install_kubeflow_pipelines.sh 5_build_and_materialize_features.sh 6_submit_verification_pipeline.sh; do bash "$s" || break; done`

| Script | Runbook phase | Gate it asserts |
|---|---|---|
| `0_create_vm.sh` | 0 | `multipass list` shows Running |
| `1_install_microk8s.sh` | 1 | node `Ready` |
| `2_install_data_services.sh` | 2 | `pg_isready` OK + Redis `PONG` |
| `3_install_mlflow.sh` | 3 | HTTP 200 from MLflow |
| `4_install_kubeflow_pipelines.sh` | 4 | KFP deployments rolled out |
| `5_build_and_materialize_features.sh` | 5 | `redis-cli dbsize` > 0 |
| `6_submit_verification_pipeline.sh` | 6 | pipeline run submitted |