# Kubernetes for ML Engineers

*From zero to a Kubeflow pipeline running on your laptop - the platform your
ML work actually needs: MicroK8s, Kubeflow Pipelines, Feast, Postgres, Redis,
MLflow. No cloud account. No prior Kubernetes.*

## The end state

An hour of copy-pasteable commands from now, you will have:

- a single-node Kubernetes cluster (MicroK8s) in a local VM,
- Kubeflow Pipelines serving its UI,
- Postgres + Redis backing a Feast feature store,
- MLflow tracking and model registry on a Postgres backend,
- and a real demand-forecasting pipeline - prep → train → evaluate → register -
  running as a Kubeflow workflow, green.

![Kubeflow Pipelines UI with a succeeded run](assets/kfp-run.png)
![Model version registered in MLflow](assets/mlflow-model.png)

Everything below builds exactly this, one gated step at a time.

## High-level design

```
your laptop (any OS)
└── Multipass VM "k4mle" - Ubuntu 22.04, identical everywhere
    └── MicroK8s - single node, CNCF-conformant
        ├── ns kubeflow:  Kubeflow Pipelines - orchestrator + UI
        ├── ns data:      postgres · redis · mlflow
        └── pipeline pods ─ feast ─┬─ postgres   offline store + mlflow backend
                                   └─ redis     online store
            components ──────────── mlflow     tracking + registry
```

| Component | Role | How it touches the rest |
|---|---|---|
| Multipass VM | the same Ubuntu on every host | your host only ever runs `multipass` |
| MicroK8s | the cluster | everything else is a workload |
| Postgres | Feast offline store, MLflow backend DB | `postgres.data.svc.cluster.local` |
| Redis | Feast online store | `redis.data.svc.cluster.local:6379` |
| MLflow | tracking + model registry | backend = Postgres; UI via port-forward |
| Kubeflow Pipelines | orchestration + UI | runs your pipeline as pods |
| Feast | feature-store glue, client-side in the pipeline | the two stores above |
| The pipeline | the workload (from the [FTI continous ML - substack article](https://felixmt.substack.com/p/the-fti-principle-building-continuous)) | all of the above |

Why this shape: Kubernetes gives the pipeline isolation, scheduling, and a
path to production; Feast keeps features consistent between training and
serving; MLflow on Postgres means the registry survives everything; and the
VM makes "works on my machine" true for every machine.

## Prerequisites & sizing

- macOS, Windows, or Linux with virtualization enabled. The only host install
  is [Multipass](https://canonical.com/multipass/install).
- Sizing rule: **host RAM ≥ VM RAM + 4 GB**. The VM asks for 6 GB - a 16 GB
  host is comfortable; an 8 GB host works with the browser closed.
- VM: 4 CPUs / 6 GB / 40 GB. Time: ~1 hour, mostly image pulls.

## kubectl quickstart - the eight you'll actually use

```
kubectl get pods -n data                          # what's running in a namespace
kubectl get pods -A                               # everything, everywhere
kubectl describe pod <pod> -n <ns>                # events: why isn't it running
kubectl logs <pod> -n <ns> -f                     # the application's own logs
kubectl get svc -n data                           # the DNS names other pods use
kubectl port-forward svc/mlflow 5000:5000 -n data # laptop → cluster
kubectl exec -it <pod> -n data -- bash            # step inside a pod
kubectl get pvc -n data                           # where the data lives
```

That's the whole vocabulary this runbook needs. Concepts arrive exactly when
you use them: a *Service* is the DNS name you type in phase 5; a *PVC* is the
line you check when Postgres persists.

## How to use this repo

- `RUNBOOK.md` is the tutorial. Type the commands in order, compare your
  output to the expected output, pass the gate, move on.
- **Phases are gated.** Do not start phase N before phase N−1's gate matches.
  A reader at the end has seen every success with their own eyes - that is
  the proof.
- After the phase-0 VM launch, every command runs inside Ubuntu, so the
  runbook is identical on every host OS.
- `scripts/` mirrors the phases for convenience - use it after you know
  what's happening, not instead of learning it.

## When you outgrow this

| Constraint hit | Swap | Why it's a swap, not a rewrite |
|---|---|---|
| Single node insufficient | MicroK8s → kubeadm/EKS/GKE | same manifests; MicroK8s is a distribution choice, not an API difference |
| Need notebooks/Katib/KServe | add Charmed Kubeflow on the same cluster | the lite slice you ran is a subset of the full platform |
| Local dev only, need managed cloud | VM → managed cluster | the VM was always a stand-in for "a Kubernetes API endpoint" |
| Distributed/GPU training | Training Operator + GPU node pool | an enabled component, not a new platform |

The local prototype and the production system are the same architecture at
different scale. What changes going to production is mostly *where the API
endpoint lives*, not *what you built*.

## Credits

Canonical (Multipass, MicroK8s), the Kubeflow Pipelines project, Bitnami
charts, and the [FTI demand-forecasting pipeline repo](https://github.com/Felix-Mutinda/fti-continuous-ml).