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
multipass list
```

Expected:

```
Name       State    IPv4    Image
k4mle      Running  10.…    Ubuntu 22.04 LTS
```

```
multipass shell k4mle
```

**Gate:** `multipass list` shows `Running`, and you're at an `ubuntu@k4mle`
prompt. Every command from here on runs in this shell - not your host OS.

## Phase 1 - MicroK8s

```
sudo snap install microk8s --channel 1.30/stable --classic
microk8s status --wait-ready
microk8s enable dns hostpath-storage
alias kubectl="microk8s kubectl"
kubectl get nodes
```

Expected:

```
NAME     STATUS   ROLES    AGE   VERSION
k4mle    Ready    <none>   …     v1.30.…
```

> **Note:** `--classic` is not optional - confined MicroK8s cannot manage
> its own daemons. `dns` is what makes `postgres.data.svc.cluster.local`
> resolvable in phase 2; `hostpath-storage` is what makes PVCs persist to the
> VM's disk. The channel pin is deliberate: this runbook was verified against
> 1.30/stable.

**Gate:** `kubectl get nodes` prints `Ready`. You now own a Kubernetes
cluster. Phase 2 puts data services on it.