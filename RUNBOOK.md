# The Runbook - Zero to Kubeflow Pipeline

Type every command. Pass every gate. The notes are where the sharp edges are.

## Phase 0 - The VM

We use a virtual machine to guarantee that every reader, regardless of whether they use Windows, Mac, or Linux, ends up with the exact same Ubuntu environment. It also keeps your host machine clean and prevents dependency conflicts.

Install [Multipass](https://canonical.com/multipass/install) for your OS (one-time):
Follow this guide to install multipass on your machine: https://canonical.com/multipass/docs/stable/how-to-guides/install-multipass/

> **Note:** on Windows, if any command says "cannot connect to the multipass socket", the daemon is down: admin PowerShell → `Start-Service Multipass`. If launch fails with "unable to allocate … RAM", see the sizing rule in the README - free host memory, don't shrink the VM below 6 GB.

Create an instance "k4mle":

```bash
multipass launch 22.04 --name k4mle --cpus 4 --memory 6G --disk 40G
multipass list
```

Expected:
```text
Name       State    IPv4    Image
k4mle      Running  10.…    Ubuntu 22.04 LTS
```

Launch the shell:
```bash
multipass shell k4mle
```

**Gate:** `multipass list` shows `Running`, and you're at an `ubuntu@k4mle` prompt. Every command from here on runs in this shell - not your host OS.

![Phase 0 Gate: Multipass VM Running](assets/phase-0-gate.png)
![Phase 0 Gate: Multipass VM Shell](assets/phase-0-multipass-shell.png)

---

## Phase 1 - Infrastructure Foundations: Kubernetes & MicroK8s
Kubernetes acts as the distributed operating system managing our containerised ML workloads. For this local platform, we utilize Canonical MicroK8s, a lightweight, fully conformant CNCF Kubernetes distribution wrapped in an immutable Snap confinement layer.
While MicroK8s boots instantaneously as a single-node instance on a developer VM, it is not a stripped-down sandbox. It runs the exact same upstream Kubernetes API binaries as major cloud provider distributions. It supports scaling natively into a multi-node cluster by leveraging an embedded, distributed datastore called dqlite (distributed SQLite) for consensus, removing the traditional engineering overhead of managing external etcd clusters.

### Why MicroK8s for the ML Platform Sandbox?

* Zero-Ops Control Plane: Core infrastructure components (CoreDNS, Hostpath Storage, Metrics Server) are managed as native toggleable addons, eliminating manual YAML scaffolding.
* Production Parity: It provides a realistic environment to validate networking, ingress routing, secret injection, and volume bounds before promoting manifests to EKS, GKE, or bare-metal GPU clusters.
* Low Idle Footprint: The entire control plane operates cleanly within strict hardware limits, allowing us to squeeze KFP, MLflow, Feast, and PostgreSQL onto a single engineering workstation.


Install MicroK8s inside the VM. Snap is Ubuntu's package system; a channel is a release track:

```bash
sudo snap install microk8s --channel 1.30/stable --classic
```
```text
# --classic  : not optional. Confined snaps cannot manage daemons; MicroK8s needs full access.
# channel pin: deliberate. This runbook was verified against 1.30/stable.
```

> **Note:** right after install you may see: `Insufficient permissions to access MicroK8s.`
> Your user isn't in the `microk8s` group yet. Fix it once:
> ```bash
> sudo usermod -a -G microk8s ubuntu
> sudo chown -R ubuntu ~/.kube
> newgrp microk8s
> ```
> `newgrp` reloads group membership in the current shell (a reboot also works). Prefixing `sudo microk8s …` works too if you prefer.

Wait for the control plane (takes up to a minute; the command returns when ready):
```bash
microk8s status --wait-ready
```

Enable the two addons everything later depends on:
```bash
microk8s enable dns hostpath-storage
```
```text
# dns             : in-cluster DNS. Makes postgres.data.svc.cluster.local resolvable in Phase 2.
# hostpath-storage: PVCs persist to the VM disk, so data survives pod restarts.
```

MicroK8s ships its kubectl as `microk8s kubectl`. Give it the standard name:
```bash
alias kubectl="microk8s kubectl"
```

First look at your cluster:
```bash
kubectl get nodes
```

Expected:
```text
NAME     STATUS   ROLES    AGE   VERSION
k4mle    Ready    <none>   …     v1.30.…
```

**Gate:** `STATUS` is `Ready`. You now own a Kubernetes cluster. Phase 2 puts data services on it.

![Phase 1 Gate: MicroK8s Node Ready](assets/phase-1-gate.png)

---

## Phase 2 - Postgres and Redis (the data layer)

Helm is the package manager for Kubernetes-think of it as `apt` for Ubuntu or `brew` for macOS. A "chart" is a pre-packaged bundle of Kubernetes manifests. We use a namespace (`data`) to group our databases, keeping them isolated from other applications, much like folders on a filesystem.

```bash
sudo snap install helm --classic
helm repo add bitnami https://charts.bitnami.com/bitnami
helm repo update
```

Before using standalone tools like Helm, we need to export MicroK8s's cluster configuration to the standard location (`~/.kube/config`). Without this, tools like Helm will try to connect to a non-existent default cluster at `localhost:8080`:

```bash
mkdir -p ~/.kube
microk8s config | tee ~/.kube/config > /dev/null
chmod 600 ~/.kube/config
```

Install Postgres into its own namespace. Create a values file to avoid leaking your database password into your shell history (`~/.bash_history`):

```bash
cat <<EOF > postgres-values.yaml
auth:
  postgresPassword: "mlflow-feast"
EOF

helm install postgres bitnami/postgresql \
  --namespace data --create-namespace \
  -f postgres-values.yaml
```

Watch it come up (`-w` streams updates; Ctrl+C once Running):
```bash
kubectl get pods -n data -w
```

Expected:
```text
NAME                    READY   STATUS    RESTARTS   AGE
postgres-postgresql-0   1/1     Running   0          …
```

> **Note:** if `helm install` answers `cannot reuse a name that is still in use`, that's good news: the release is already installed. Use `helm upgrade --install` to re-apply, or `helm uninstall` to start over.

Redis, same namespace. Single node, no auth - this is a local learning cluster; anywhere real, keep auth on:

```bash
helm install redis bitnami/redis \
  --namespace data \
  --set architecture=standalone \
  --set auth.enabled=false
```

Now see the whole data layer, pods and services:
```bash
kubectl get pods -n data
kubectl get svc -n data
```
```text
# A Service is a stable DNS name + port in front of pods.
# These two names are exactly what Feast will type in Phase 5.
```

Prove both actually accept connections:
```bash
kubectl exec -n data postgres-postgresql-0 -- pg_isready -U postgres
kubectl exec -n data redis-master-0 -- redis-cli ping
```

**Gate:** both pods `Running`, `pg_isready` OK, `PONG` received. The cluster now has a warehouse and a cache.

![Phase 2 Gate: Postgres and Redis Running](assets/phase-2-gate.png)

> **Troubleshooting: Resuming after a reboot or sleep**
> If you close your laptop, Multipass will likely assign your VM a new IP address. MicroK8s hardcodes its internal TLS certificates to the IP it had when first installed. If `kubectl` throws `x509: certificate is valid for [old IP], not [new IP]`, the transport layer has drifted.
> 
> Instead of wiping the cluster and losing your ML state, run this patch script inside the VM to update the certificates without touching your persistent volumes:
> ```bash
> NEW_IP=$(hostname -I | awk '{print $1}')
> sudo sed -i '/^IP\.100 =/d' /var/snap/microk8s/current/certs/csr.conf.template
> sudo sed -i "/^\[alt_names\]/a IP.100 = $NEW_IP" /var/snap/microk8s/current/certs/csr.conf.template
> sudo microk8s refresh-certs --cert server.crt
> sudo sed -i '/--node-ip=/d' /var/snap/microk8s/current/args/kubelet
> echo "--node-ip=$NEW_IP" | sudo tee -a /var/snap/microk8s/current/args/kubelet > /dev/null
> sudo sed -i 's/^--kubelet-certificate-authority=/# --kubelet-certificate-authority=/' /var/snap/microk8s/current/args/kube-apiserver
> sudo microk8s stop
> sudo rm -f /var/snap/microk8s/current/certs/kubelet.crt /var/snap/microk8s/current/certs/kubelet.key
> sudo microk8s start && microk8s status --wait-ready
> mkdir -p ~/.kube && microk8s config | tee ~/.kube/config > /dev/null && chmod 600 ~/.kube/config
> ```

---

## Phase 3 - MLflow (tracking + registry)

MLflow is the central librarian for your ML lifecycle. It tracks parameters, metrics, and models. By backing it with Postgres, we ensure that your experiment history survives pod restarts. 

We use an `InitContainer` here-a Kubernetes pattern where a temporary helper container runs once to install dependencies (like the Postgres driver) into a shared volume before the main application starts. This keeps the main MLflow image immutable and avoids needing a private container registry.

Clone the repo inside the VM:
```bash
git clone https://github.com/Felix-Mutinda/kubernetes-for-ml-engineers
cd kubernetes-for-ml-engineers
```

MLflow needs its own database:
```bash
kubectl exec -n data postgres-postgresql-0 -- env PGPASSWORD=mlflow-feast psql -U postgres -c "CREATE DATABASE mlflow;"
```

Apply the manifest (shipped in the repo at `manifests/mlflow.yaml`):
```bash
kubectl apply -f manifests/mlflow.yaml
```
```text
# The manifest includes the InitContainer for psycopg2-binary and passes 
# --allowed-hosts=* to bypass MLflow 3.x's strict DNS rebinding protection, 
# which otherwise blocks internal K8s DNS names.
```

Watch the pod come up:
```bash
kubectl get pods -n data -l app=mlflow -w
```

Open a tunnel:
```bash
kubectl port-forward -n data svc/mlflow --address 0.0.0.0 5000:5000
```

Prove it answers:
```bash
curl -s -o /dev/null -w "%{http_code}\n" localhost:5000
```

**Gate:** `200` from curl, or the UI in your browser at `http://<VM-IP>:5000`.

![Phase 3 Gate: MLflow UI Accessible](assets/phase-3-gate.png)

---

## Phase 4 - Kubeflow Pipelines (the orchestrator)

Kubeflow Pipelines (KFP) is the orchestrator. It takes your Python ML code and compiles it into a Directed Acyclic Graph (DAG) of containerized steps. We are installing the official "dev" flavor, which strips out heavy enterprise components (like Istio and Dex) so the platform fits comfortably in our 6GB VM footprint.

> **The MicroK8s Snap Bug:** MicroK8s's bundled `kubectl` crashes when Kustomize tries to `git fetch` remote GitHub URLs due to a C-library confinement bug. We must install the standard `kubectl` binary. It will automatically use the `~/.kube/config` we exported in Phase 2.

```bash
sudo snap install kubectl --classic
export PIPELINE_VERSION=2.17.0

# Deploy cluster-scoped resources (CRDs)
/snap/bin/kubectl apply -k "github.com/kubeflow/pipelines/manifests/kustomize/cluster-scoped-resources?ref=$PIPELINE_VERSION"

# Wait for the API server to register the CRDs (prevents race conditions)
/snap/bin/kubectl wait --for condition=established --timeout=60s crd/applications.app.k8s.io

# Deploy the lightweight "dev" environment
/snap/bin/kubectl apply -k "github.com/kubeflow/pipelines/manifests/kustomize/env/dev?ref=$PIPELINE_VERSION"
```

Watch the pods come up:
```bash
/snap/bin/kubectl get pods -n kubeflow -w
```

![Phase 4 Gate: KFP Namespace](assets/phase-4-gate-pods.png)

Open the UI tunnel:
```bash
/snap/bin/kubectl port-forward -n kubeflow svc/ml-pipeline-ui 8080:80 --address 0.0.0.0
```

**Gate:** Open `http://<VM-IP>:8080` in your host browser. You should see the Kubeflow Pipelines UI.

![Phase 4 Gate: KFP Dashboard](assets/phase-4-gate.png)

---

## Phase 5 - Feast and the Feature Pipeline (dbt)

Feast is the bridge between batch training and real-time serving. It reads historical features from Postgres (offline store) and pushes the latest values to Redis (online store). 

The upstream ML repository is hardcoded to `localhost` to support local developer workflows. Instead of rewriting the repository to use Kubernetes DNS names, we use `kubectl port-forward` to temporarily map the cluster's internal services to the VM's `localhost`.

```bash
# 1. Align the Database
kubectl exec -n data postgres-postgresql-0 -- env PGPASSWORD=mlflow-feast psql -U postgres -c "CREATE USER fti_user WITH PASSWORD 'fti_password';"
kubectl exec -n data postgres-postgresql-0 -- env PGPASSWORD=mlflow-feast psql -U postgres -c "CREATE DATABASE fti_db OWNER fti_user;"

# 2. Bridge the Cluster to Localhost (run in background)
kubectl port-forward -n data svc/postgres-postgresql 5432:5432 &
kubectl port-forward -n data svc/redis-master 6379:6379 &

# 3. Install uv and Clone the Pipeline Repo
curl -LsSf https://astral.sh/uv/install.sh | sh
source $HOME/.local/bin/env
git clone https://github.com/Felix-Mutinda/fti-continuous-ml
cd fti-continuous-ml
uv sync

# 4. Build Offline Features (dbt)
uv run python data/ingest_data.py
uv run dbt run --project-dir dbt --profiles-dir dbt

# 5. Materialize to the Online Store (Feast)
uv run feast -c feast/ apply
uv run feast -c feast/ materialize-incremental $(date -u +"%Y-%m-%dT%H:%M:%S")
```

Verify the online store in a second terminal:
```bash
kubectl exec -n data redis-master-0 -- redis-cli dbsize
```

**Gate:** `dbt run` succeeds, `feast apply` succeeds, and `redis-cli dbsize` returns a count > 0. The feature store is fully wired and populated.

![Phase 5 Gate: Redis Populated](assets/phase-5-gate.png)

---

## Phase 6 - Running the Pipeline on Kubeflow

This is the paradigm shift. In Phase 5, you acted as a local developer using `localhost`. In production, your ML workloads run *inside* the cluster as pods. Pods don't use `localhost`; they use internal Kubernetes DNS (e.g., `redis-master.data.svc.cluster.local`). 

This final phase submits a real Kubeflow Pipeline to prove that the orchestrator, data layer, and tracking layer are seamlessly connected inside the cluster.

```bash
# 1. Expose the KFP API
kubectl port-forward -n kubeflow svc/ml-pipeline 8888:8888 &

# 2. Install the KFP SDK
pip install kfp
```

Create `scripts/verify_pipeline.py` or navigate back to the `kubernetes-for-ml-engineers` repo:

```python
from kfp import dsl, compiler, Client

@dsl.component(base_image="python:3.10-slim", packages_to_install=["redis", "mlflow"])
def run_ml_workflow():
    import redis, mlflow
    
    # 1. Connect to the Online Store (Redis) via K8s internal DNS
    r = redis.Redis(host="redis-master.data.svc.cluster.local", port=6379)
    keys = r.dbsize()
    print(f"Connected to Redis. Found {keys} features.")
    
    # 2. Connect to MLflow via K8s internal DNS
    mlflow.set_tracking_uri("http://mlflow.data.svc.cluster.local:5000")
    with mlflow.start_run(run_name="kfp_infra_verification"):
        mlflow.log_metric("features_in_store", keys)

@dsl.pipeline(name="fti-verification-pipeline")
def my_pipeline():
    run_ml_workflow()

if __name__ == "__main__":
    compiler.Compiler().compile(my_pipeline, package_path="pipeline.yaml")
    client = Client(host="http://localhost:8888")
    client.create_run_from_pipeline_package("pipeline.yaml", arguments={})
```

Submit it:
```bash
python scripts/verify_pipeline.py
```

**Gate:** The KFP run turns **Succeeded** (green) in the UI, and the `features_in_store` metric is visible in the MLflow UI.

![Phase 6 Gate: Pipeline Succeeded and Metric Logged](assets/phase-6-gate.png)

---

### For the curious reader: submitting your own pipelines

The verification pipeline proved the wiring. Here is how you submit *your own* pipeline - the same three moves, condensed.

**Why install the KFP SDK?** `pip install kfp` gives you a client that does two jobs:
1. **Compiles** your Python pipeline definition into a portable YAML manifest (an Argo workflow).
2. **Pushes** that manifest to the KFP API server, which schedules it as pods.

The cluster runs the compiled YAML, not your Python file. Definition in git, compiled YAML as the deployable - that is the GitOps-for-ML pattern.

**1. Get the API endpoint.** The KFP API server runs on port 8888. Port-forward it exactly like the phase above:

```bash
kubectl port-forward -n kubeflow svc/ml-pipeline 8888:8888 &
```

Note what is *not* in this list: port-forwards for Postgres, Redis, or MLflow. Pods inside the cluster reach those services directly via internal DNS. Port-forwarding is for tools running on *your* machine (the Phase 5 pattern) - pipeline workloads never need it.

**2. Design the pipeline for environment portability.** Never hardcode endpoints. Take them as pipeline parameters with cluster defaults:

```python
@dsl.component(base_image="python:3.10-slim", packages_to_install=["redis", "mlflow"])
def train(postgres_host: str, mlflow_uri: str):
    import mlflow
    mlflow.set_tracking_uri(mlflow_uri)
    # ... read features from postgres_host, train, log results ...

@dsl.pipeline(name="my-training-pipeline")
def my_pipeline(
    postgres_host: str = "postgres-postgresql.data.svc.cluster.local",
    mlflow_uri: str = "http://mlflow.data.svc.cluster.local:5000",
):
    train(postgres_host=postgres_host, mlflow_uri=mlflow_uri)
```

Rule of thumb: **parameters for topology, Kubernetes Secrets for credentials.** In production, passwords and tokens are injected from Secrets as environment variables - never passed as plaintext arguments.

**3. Compile and submit.**

```python
if __name__ == "__main__":
    import os
    compiler.Compiler().compile(my_pipeline, package_path="pipeline.yaml")

    client = Client(host=os.getenv("KFP_ENDPOINT", "http://localhost:8888"))
    client.create_run_from_pipeline_package(
        "pipeline.yaml",
        arguments={},   # override postgres_host / mlflow_uri per environment
    )
```

One script, many environments - the only thing that changes is `KFP_ENDPOINT`:

| Environment | `KFP_ENDPOINT` |
|---|---|
| Your laptop | `http://localhost:8888` (port-forward to MicroK8s) |
| Staging / production | the managed cluster's KFP API endpoint |

You can also skip the SDK entirely for a quick test: the KFP UI's **Pipelines → Upload Pipeline** accepts the compiled `pipeline.yaml` directly.

That is the seam, one level down: the same pipeline definition and the same DNS conventions deploy to any cluster, because the environment lives in configuration, not in code. Commit the definition to git, compile it in CI, submit it from CD - and your ML pipelines deploy exactly like every other workload on this cluster.

## You Made It: The Seam

You have built a complete, senior-grade ML platform from scratch. You didn't just install tools; you wired them together and proved the connections.

Here is what you actually accomplished, and how it maps to the real world:

| What you built on your laptop | What it represents in production |
|---|---|
| **Multipass VM** | Your cloud VPC / compute environment |
| **MicroK8s** | EKS, GKE, or AKS (the Kubernetes API is identical) |
| **Bitnami Helm Charts** | Your enterprise Helm repository |
| **InitContainer + PYTHONPATH** | Your CI/CD pipeline building immutable custom images |
| **Port-forwards** | Your local developer proxies (e.g., `kubefwd`, `telepresence`) |
| **Internal DNS (`data.svc.cluster.local`)** | How production workloads talk to each other securely |

When you outgrow this local prototype, you do not rewrite your ML code. You simply change *where the Kubernetes API endpoint lives*. The manifests you wrote in this runbook will deploy to a managed cloud cluster with almost zero modifications.

That is the seam. The local prototype and the production system are the same architecture at different scales.