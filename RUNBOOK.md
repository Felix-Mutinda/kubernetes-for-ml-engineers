# The Runbook - Zero to Kubeflow pipeline

Type every command. Pass every gate. The notes are where the sharp edges are.

## Phase 0 - The VM

Install [Multipass](https://canonical.com/multipass/install) for your OS (one-time):

Follow this guide to install multipass on your machine: https://canonical.com/multipass/docs/stable/how-to-guides/install-multipass/

> **Note:** on Windows, if any command says "cannot connect to the multipass
> socket", the daemon is down: admin PowerShell → `Start-Service Multipass`.
> If launch fails with "unable to allocate … RAM", see the sizing rule in the
> README - free host memory, don't shrink the VM below 6 GB.

Create an instance "k4mle"


```
multipass launch 22.04 --name k4mle --cpus 4 --memory 6G --disk 40G
```


```
multipass list

#  Expected:

Name       State    IPv4    Image
k4mle      Running  10.…    Ubuntu 22.04 LTS
```

Launch the shell

```
multipass shell k4mle
```

**Gate:** `multipass list` shows `Running`, and you're at an `ubuntu@k4mle`
prompt. Every command from here on runs in this shell - not your host OS.

## Phase 1 - MicroK8s

Install MicroK8s inside the VM. Snap is Ubuntu's package system; a channel is a release track:

```
sudo snap install microk8s --channel 1.30/stable --classic
```
```
# --classic  : not optional. Confined snaps cannot manage daemons; MicroK8s needs full access.
# channel pin: deliberate. This runbook was verified against 1.30/stable.
```

> **Note:** right after install you may see:
>
> ```
> Insufficient permissions to access MicroK8s.
> ```
>
> Your user isn't in the `microk8s` group yet. Fix it once:
>
> ```
> sudo usermod -a -G microk8s ubuntu
> sudo chown -R ubuntu ~/.kube
> newgrp microk8s
> ```
>
> `newgrp` reloads group membership in the current shell (a reboot also works).
> Prefixing `sudo microk8s …` works too if you prefer.

Wait for the control plane (takes up to a minute; the command returns when ready):

```
microk8s status --wait-ready
```

Enable the two addons everything later depends on:

```
microk8s enable dns hostpath-storage
```
```
# dns             : in-cluster DNS. Makes postgres.data.svc.cluster.local resolvable in Phase 2.
# hostpath-storage: PVCs persist to the VM disk, so data survives pod restarts.
```

MicroK8s ships its kubectl as `microk8s kubectl`. Give it the standard name:

```
alias kubectl="microk8s kubectl"
```
```
# The alias lives in this shell session. New shell later? Re-run this line
# (or add it to ~/.bashrc).
```

First look at your cluster:

```
kubectl get nodes
```

Expected:

```
NAME     STATUS   ROLES    AGE   VERSION
k4mle    Ready    <none>   …     v1.30.…
```

**Gate:** `STATUS` is `Ready`. You now own a Kubernetes cluster. Phase 2 puts data services on it.

## Phase 2 - Postgres and Redis (the data layer)

Helm is the package manager for Kubernetes - `apt` for clusters. A *chart* is a pre-packaged set of manifests:

```
sudo snap install helm --classic

helm repo add bitnami https://charts.bitnami.com/bitnami

helm repo update
```

Before using standalone tools like Helm, we need to export MicroK8s's cluster configuration to the standard location (`~/.kube/config`). Without this, tools like Helm will try to connect to a non-existent default cluster at `localhost:8080`:

Export the cluster credentials safely. This creates the directory if it’s missing, prevents overwriting other contexts blindly, and locks down the file permissions:

```bash
mkdir -p ~/.kube
microk8s config | tee ~/.kube/config > /dev/null
chmod 600 ~/.kube/config
```

```
# microk8s config prints the cluster credentials. We redirect them to the 
# standard file. chmod 600 ensures only your user can read the certs.
```

Install Postgres into its own namespace. A namespace is a named compartment inside one cluster; we group data services in `data`:

Create a values file to avoid leaking your database password into your shell history (`~/.bash_history`):

```bash
cat <<EOF > postgres-values.yaml
auth:
  postgresPassword: "mlflow-feast"
EOF
```

```
helm install postgres bitnami/postgresql \
  --namespace data --create-namespace \
  -f postgres-values.yaml
```
```
# --create-namespace   : create `data` if missing.
# --version            : chart pin, verified with this runbook.
# auth.postgresPassword: superuser password. Phase 3 reuses it - remember it.
```

Watch it come up (`-w` streams updates; Ctrl+C once Running):

```
kubectl get pods -n data -w
```

Expected (pod names can vary slightly by chart version - yours is fine if it's Running):

```
NAME                    READY   STATUS    RESTARTS   AGE
postgres-postgresql-0   1/1     Running   0          …
```

> **Note:** if `helm install` answers `cannot reuse a name that is still in use`,
> that's good news: the release is already installed. Helm release names are
> unique per namespace, and Helm won't silently overwrite one.
>
> ```
> helm list -n data        # see what's installed
> helm upgrade --install postgres bitnami/postgresql -n data -f postgres-values.yaml   # re-apply or change settings
> helm uninstall postgres -n data                                            # remove and start over
> ```

Redis, same namespace. Single node, no auth - this is a local learning cluster; anywhere real, keep auth on:

```
helm install redis bitnami/redis \
  --namespace data \
  --set architecture=standalone \
  --set auth.enabled=false \
  # --version 19.5.5 
```
```
# architecture=standalone: one Redis, no replication - we have one node.
# Bitnami still calls it "master"; a pod/service named *-master is normal here.
```

Now see the whole data layer, pods and services:

```
kubectl get pods -n data
kubectl get svc -n data
```
```
# A Service is a stable DNS name + port in front of pods.
# These two names are exactly what Feast will type in Phase 5.
```

Expected:

```
NAME               TYPE        CLUSTER-IP       PORT(S)
postgres           ClusterIP   10.…             5432/TCP
redis-master       ClusterIP   10.…             6379/TCP
```

Prove both actually accept connections. `exec` runs a command *inside* a pod - copy your pod names from `get pods`:

```
kubectl exec -n data postgres-postgresql-0 -- pg_isready -U postgres
kubectl exec -n data redis-master-0 -- redis-cli ping
```

Expected: `accepting connections` and `PONG`.

**Gate:** both pods `Running`, `pg_isready` OK, `PONG` received. The cluster now has a warehouse and a cache.

## Troubleshooting: Resuming after a reboot or sleep

If you close your laptop, Multipass will likely assign your VM a new IP address. MicroK8s hardcodes its internal TLS certificates to the IP it had when first installed. If `kubectl` throws `x509: certificate is valid for [old IP], not [new IP]`, the transport layer has drifted.

Instead of wiping the cluster and losing your ML state, run this patch script inside the VM. It automatically detects the new IP, updates the certificate templates, rebinds the kubelet, and restarts the control plane without touching your persistent volumes:

```bash
# 1. Detect the new VM IP
NEW_IP=$(hostname -I | awk '{print $1}')
echo "Patching MicroK8s for new IP: $NEW_IP"

# 2. Safely inject the IP into the [alt_names] section
# Remove any old IP.100 entries to keep it idempotent
sudo sed -i '/^IP\.100 =/d' /var/snap/microk8s/current/certs/csr.conf.template
# Insert the new IP exactly one line below the [alt_names] header
sudo sed -i "/^\[alt_names\]/a IP.100 = $NEW_IP" /var/snap/microk8s/current/certs/csr.conf.template

# 3. Regenerate the API server certificate (Type 'y' and press Enter if prompted)
sudo microk8s refresh-certs --cert server.crt

# 4. Bind the kubelet explicitly to the new IP
sudo sed -i '/--node-ip=/d' /var/snap/microk8s/current/args/kubelet
echo "--node-ip=$NEW_IP" | sudo tee -a /var/snap/microk8s/current/args/kubelet > /dev/null

# 5. Drop strict kubelet CA validation in the API server
sudo sed -i 's/^--kubelet-certificate-authority=/# --kubelet-certificate-authority=/' /var/snap/microk8s/current/args/kube-apiserver

# 6. Clear stale kubelet certs and restart the cluster
sudo microk8s stop
sudo rm -f /var/snap/microk8s/current/certs/kubelet.crt /var/snap/microk8s/current/certs/kubelet.key
sudo microk8s start
microk8s status --wait-ready

# 7. Re-export credentials safely
mkdir -p ~/.kube && microk8s config | tee ~/.kube/config > /dev/null && chmod 600 ~/.kube/config
```

## Phase 3 - MLflow (tracking + registry)

Clone the repo inside the VM - from now on the runbook's files live where the commands run:

```
git clone https://github.com/Felix-Mutinda/kubernetes-for-ml-engineers
cd kubernetes-for-ml-engineers
```

MLflow needs its own database. Create it; MLflow creates its tables itself on first start:

```
kubectl exec -n data postgres-postgresql-0 -- env PGPASSWORD=mlflow-feast psql -U postgres -c "CREATE DATABASE mlflow;"
```
```
# Use YOUR postgres pod name from `kubectl get pods -n data` if it differs.
# If this database is missing, the mlflow pod will CrashLoopBackOff - this is why.
```

Apply the manifest. `apply` means "make the cluster match this file" - from here on, the file is the truth:

```
kubectl apply -f manifests/mlflow.yaml
```

The manifest (shipped in the repo at `manifests/mlflow.yaml`):

```yaml
# MLflow server, Postgres-backed, PVC artifacts
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: mlflow-artifacts
  namespace: data
spec:
  accessModes: ["ReadWriteOnce"]
  storageClassName: microk8s-hostpath   # created by the hostpath-storage addon
  resources:
    requests:
      storage: 5Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: mlflow
  namespace: data
spec:
  replicas: 1
  selector:
    matchLabels: {app: mlflow}
  template:
    metadata:
      labels: {app: mlflow}
    spec:
      volumes:
        - name: artifacts
          persistentVolumeClaim:
            claimName: mlflow-artifacts
        - name: shared-libs
          emptyDir: {}                  # Temporary volume shared between init and main containers
      initContainers:
        - name: install-deps
          image: ghcr.io/mlflow/mlflow:v3.15.1 # MUST match the main container image
          # Install the Postgres driver into the shared volume, not the main image
          command: ["pip", "install", "--no-cache-dir", "psycopg2-binary", "--target", "/opt/mlflow-libs"]
          volumeMounts:
            - name: shared-libs
              mountPath: /opt/mlflow-libs
      containers:
        - name: mlflow
          image: ghcr.io/mlflow/mlflow:v3.15.1
          env:
            # Tell Python to look for the driver in the shared volume
            - name: PYTHONPATH
              value: "/opt/mlflow-libs:$PYTHONPATH"
          command: ["mlflow", "server"]
          args:
            - --host=0.0.0.0
            - --port=5000
            # Note: using the discovered DNS name from Phase 2
            - --backend-store-uri=postgresql://postgres:mlflow-feast@postgres-postgresql.data.svc.cluster.local:5432/mlflow
            - --default-artifact-root=/artifacts
            - --allowed-hosts=*
          volumeMounts:
            - name: artifacts
              mountPath: /artifacts
            - name: shared-libs
              mountPath: /opt/mlflow-libs
          ports:
            - containerPort: 5000
---
apiVersion: v1
kind: Service
metadata:
  name: mlflow
  namespace: data
spec:
  selector: {app: mlflow}
  ports:
    - port: 5000
      targetPort: 5000
```
```
# backend-store-uri = Postgres -> run metadata survives pod restarts. That's the whole trick.
#   The DNS name is the one Phase 2 discovered: `kubectl get svc -n data` printed
#   `postgres-postgresql` (Bitnami appends -postgresql to the release name).
#   If yours differs, edit the URI to match - discover, don't assume.
# /artifacts PVC = model files live on the VM disk, not inside the container.
```

**Why an InitContainer?** The official MLflow image doesn't ship with Postgres drivers to keep it lightweight. Instead of building and pushing a custom image (which requires a registry), we use an `initContainer`. It runs *once* before the main pod starts, installs the driver into a shared `emptyDir` volume, and exits. The main MLflow container then reads the driver from that volume via `PYTHONPATH`. This is a production-grade pattern that keeps the main image immutable.

> **Note:** Why use the exact same image for the `initContainer`? 
> Packages like `psycopg2-binary` contain compiled C extensions. C extensions 
> are strictly tied to the Python version they were built for. If you use a 
> `python:3.11` image to install dependencies for a `python:3.10` application, 
> the app will fail to load them. Using the same base image for both guarantees 
> ABI (Application Binary Interface) compatibility.

Watch your Deployment's pod. You will see the `install-deps` container run to completion, then the `mlflow` container start (the `-l` flag selects by label):



```
kubectl get pods -n data -l app=mlflow -w
```

Open a tunnel. `port-forward` maps a local port to a cluster service; `--address 0.0.0.0` also lets your host browser reach it via the VM's IP (the second hop - laptop → VM → pod):

```
kubectl port-forward -n data svc/mlflow --address 0.0.0.0 5000:5000
```

In a second shell inside the VM, prove it answers:

```
curl -s -o /dev/null -w "%{http_code}\n" localhost:5000
```

Expected: `200`. Optional: on your host browser, open `http://<VM-IP>:5000` (IP from `multipass list`) - an empty MLflow UI. Phase 6 fills it.

**Gate:** `200` from curl, or the UI in your browser. Tracking and a registry now exist, backed by Postgres.

## Phase 4 - Kubeflow Pipelines (the orchestrator)

We are installing the official **development flavor** of Kubeflow Pipelines (KFP). 
This sequence is taken directly from the [official Kubeflow installation docs](https://www.kubeflow.org/docs/components/pipelines/operator-guides/installation/). 
It excludes heavy production components (Istio, Dex, multi-user isolation) to keep the VM 
footprint under 6 GB. It deploys the pipeline engine, the UI, and **SeaweedFS** (which replaced MinIO in newer KFP versions) for artifact storage.

### The MicroK8s Snap Bug & Standard `kubectl`
Before we apply the manifests, we need to address a sharp edge. MicroK8s's bundled `kubectl` 
crashes when Kustomize tries to `git fetch` remote GitHub URLs due to a C-library (`libpthread`) 
confinement bug inside the snap environment. 

To install from the official upstream URLs without downloading tarballs, we must install the 
standard, standalone `kubectl` binary. Because we already exported the cluster credentials 
to `~/.kube/config` in Phase 2, this new `kubectl` binary will automatically find and use 
them. No extra setup is required.

Install the standard `kubectl`:
```bash
sudo snap install kubectl --classic
```

### Step 1: Set the release pin
```bash
export PIPELINE_VERSION=2.17.0
```

### Step 2: Deploy cluster-scoped resources (CRDs)
We use the standard `/snap/bin/kubectl` explicitly to bypass your Phase 1 alias and avoid the snap bug.
```bash
/snap/bin/kubectl apply -k "github.com/kubeflow/pipelines/manifests/kustomize/cluster-scoped-resources?ref=$PIPELINE_VERSION"
```

### Step 3: Wait for the API server to register the CRDs
This `wait` command prevents the race condition where the workflow controller starts 
before the `Workflow` custom resource actually exists in the cluster.
```bash
/snap/bin/kubectl wait --for condition=established --timeout=60s crd/applications.app.k8s.io
```

### Step 4: Deploy the lightweight "dev" environment
```bash
/snap/bin/kubectl apply -k "github.com/kubeflow/pipelines/manifests/kustomize/env/dev?ref=$PIPELINE_VERSION"
```
```
# This installs the pipeline API, UI, SeaweedFS (for artifacts), and the Argo workflow 
# controller. It takes 2-3 minutes to pull the images.
```

### Step 5: Watch and Verify
Watch the pods come up. Wait until they all reach `Running` or `Completed`:
```bash
/snap/bin/kubectl get pods -n kubeflow -w
```

Once all pods are green, open the UI tunnel. The service is `ml-pipeline-ui` on port 80:
```bash
/snap/bin/kubectl port-forward -n kubeflow svc/ml-pipeline-ui 8080:80 --address 0.0.0.0
```

**Gate:** Open `http://<VM-IP>:8080` in your host browser.
You should see the fully functional **Kubeflow Pipelines UI**. This is the control plane your 
pipeline will submit to in Phase 6.

## Phase 5 - Feast and the Feature Pipeline (dbt)

The ML pipeline repository (`fti-continuous-ml`) uses `dbt` to transform raw data into offline features in Postgres, and `Feast` to sync those features into the Redis online store. 

The repository's configuration (`feature_store.yaml` and `dbt/profiles.yml`) is hardcoded to `localhost` to support local developer workflows. Instead of rewriting the repository to use Kubernetes DNS names (which breaks local development), we will use `kubectl port-forward` to bridge the cluster's services to the VM's localhost.

### Step 1: Align the Database
The repository expects a specific database (`fti_db`) and user (`fti_user`). Create them in the Postgres pod we built in Phase 2:

```bash
kubectl exec -n data postgres-postgresql-0 -- env PGPASSWORD=mlflow-feast psql -U postgres -c "CREATE USER fti_user WITH PASSWORD 'fti_password';"
kubectl exec -n data postgres-postgresql-0 -- env PGPASSWORD=mlflow-feast psql -U postgres -c "CREATE DATABASE fti_db OWNER fti_user;"
```

### Step 2: Bridge the Cluster to Localhost
Open two background tunnels. The `&` sends them to the background so your terminal remains usable. Your VM's `localhost:5432` and `localhost:6379` now point directly into the Kubernetes cluster:

```bash
kubectl port-forward -n data svc/postgres-postgresql 5432:5432 &
kubectl port-forward -n data svc/redis-master 6379:6379 &
```

### Step 3: Install `uv` and Clone the Repository
The repository uses `uv` (a fast Python package manager) to manage dependencies.

```bash
curl -LsSf https://astral.sh/uv/install.sh | sh
source $HOME/.local/bin/env

git clone https://github.com/Felix-Mutinda/fti-continuous-ml
cd fti-continuous-ml
uv sync
```

### Step 4: Build Offline Features (dbt)
Ingest the synthetic retail data and run `dbt` to compute the point-in-time-correct rolling window features. Because of our port-forwards, `dbt` connects seamlessly to the Postgres pod.

```bash
uv run python data/ingest_data.py
uv run dbt run --project-dir dbt --profiles-dir dbt
```
*(Expected: dbt will report `OK` for the feature models).*

### Step 5: Materialize to the Online Store (Feast)
Tell Feast to read the historical features from Postgres and push the latest values into Redis for low-latency serving.

```bash
# Register the feature definitions with the local registry
uv run feast -c feast/ apply

# Materialize the last ~2 years of data into Redis
uv run feast -c feast/ materialize-incremental $(date -u +"%Y-%m-%dT%H:%M:%S")
```

### Step 6: Verify the Online Store
In a second terminal window inside your VM, query Redis directly to prove the features arrived:

```bash
# Exec into the pod using the microk8s alias
kubectl exec -n data redis-master-0 -- redis-cli dbsize
```
*(Expected: An integer greater than 0. The features are now live in Redis).*

**Gate:** `dbt run` succeeds, `feast apply` succeeds, and `redis-cli dbsize` returns a count > 0. The feature store is fully wired and populated.

***

## Phase 6 -  Running the Pipeline on Kubeflow

In Phase 5, we ran `dbt` and `Feast` from the VM's command line, using `port-forward` to trick the tools into thinking the cluster services were running on `localhost`. That is how developers work on their laptops. 

But in production, your ML workloads run *inside* the cluster as pods. Pods do not use `localhost` to talk to each other; they use the internal Kubernetes DNS names we discovered in Phase 2. 

This final phase submits a real Kubeflow Pipeline. It will spin up a pod inside the cluster, reach out to Redis to count the features we materialized, and log that count to MLflow. If this pipeline turns green, you have proven that the orchestrator, the data layer, and the tracking layer are seamlessly connected.

### Step 1: Expose the KFP API
The KFP UI runs on port 80, but the Python SDK needs the API server, which runs on port 8888. Open a background tunnel to it:

```bash
kubectl port-forward -n kubeflow svc/ml-pipeline 8888:8888 &
```

### Step 2: Write the Verification Pipeline
Create a file named `scripts/verify_pipeline.py` or navigate the repo kubernetes-for-ml-engineers we cloned in phase 3. 

Notice the `packages_to_install` argument in the decorator - this is the KFP v2 way to install dependencies inside the pod without needing a custom image. Notice also that we use the exact internal DNS names (`redis-master.data.svc...` and `mlflow.data.svc...`) instead of `localhost`:

```python
# scripts/verify_pipeline.py
from kfp import dsl, compiler
from kfp import Client

@dsl.component(
    base_image="python:3.10-slim",
    packages_to_install=["redis", "mlflow"]
)
def run_ml_workflow():
    import redis
    import mlflow

    # 1. Connect to the Online Store (Redis) via K8s internal DNS
    r = redis.Redis(host="redis-master.data.svc.cluster.local", port=6379)
    keys = r.dbsize()
    print(f"Connected to Redis. Found {keys} features in the online store.")

    # 2. Connect to MLflow via K8s internal DNS
    mlflow.set_tracking_uri("http://mlflow.data.svc.cluster.local:5000")
    
    with mlflow.start_run(run_name="kfp_infra_verification"):
        mlflow.log_metric("features_in_store", keys)
        print("Logged metric to MLflow successfully.")

@dsl.pipeline(name="fti-verification-pipeline")
def my_pipeline():
    run_ml_workflow()

if __name__ == "__main__":
    # Compile to YAML
    compiler.Compiler().compile(my_pipeline, package_path="pipeline.yaml")
    
    # Submit to the KFP API via the port-forward
    client = Client(host="http://localhost:8888")
    run = client.create_run_from_pipeline_package("pipeline.yaml", arguments={})
    print(f"Run submitted! View it at: http://<VM-IP>:8080/#/runs")
```

### Step 3: Install the KFP SDK, Compile, and Submit
Inside your VM, install the Kubeflow Pipelines SDK and run the script:

```bash
pip install kfp
python scripts/verify_pipeline.py
```

### Step 4: The Visual Proof
Open a browser on your host machine to the KFP UI (`http://<VM-IP>:8080`). Navigate to the **Runs** tab. 

You will see `fti-verification-pipeline` executing. Click into the run, click on the `run-ml-workflow` node, and open the **Logs** tab. You will see the exact output:
```text
Connected to Redis. Found X features in the online store.
Logged metric to MLflow successfully.
```

Now, open the MLflow UI (`http://<VM-IP>:5000`) in another tab. Click on the `Default` (or `kfp_infra_verification`) experiment. You will see the run, and the metric `features_in_store` with the exact count from Redis.

**Gate:** The KFP run status turns **Succeeded** (green), and the metric is visible in the MLflow UI. 

***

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

The END.

***