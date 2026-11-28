# hello-server-gitops

This repo describes **what should run in Kubernetes** for my app [hello-server](https://github.com/sasha1320/hello-server).

I don't deploy the app with `kubectl apply` or `helm install`. I change files here, push to `main`, and **Argo CD** makes the cluster match the repo.

Git is the source of truth: if it isn't in this repo, it shouldn't be in the cluster.

---

## How it works

```mermaid
flowchart LR
    Dev([Me / Jenkins]) -->|git push| Repo[(hello-server-gitops<br/>on GitHub)]
    Repo -->|Argo CD checks every ~3 min| Argo[Argo CD<br/>in minikube]
    Argo -->|helm template + apply| K8s

    subgraph K8s [Kubernetes cluster]
        D[hello-dev<br/>2 pods]
        Q[hello-qa<br/>2 pods]
        P[hello-prd<br/>3 pods]
    end

    Hub[(Docker Hub<br/>per13/hello-server)] -.->|image pull| K8s
```

1. A change lands in this repo (for now I make it by hand; later Jenkins will do it).
2. Argo CD notices that Git and the cluster don't match.
3. It renders the Helm chart with that environment's values and applies the result.
4. Kubernetes pulls the image from Docker Hub and runs the pods.

---

## What's in the repo

```
hello-server-gitops/
├── argocd/
│   └── hello-server-appset.yaml   # tells Argo CD what to deploy
├── charts/
│   └── hello-server/              # ONE Helm chart, used by all environments
│       ├── Chart.yaml
│       ├── values.yaml            # default values
│       └── templates/             # Deployment, Service
└── environments/
    ├── dev/values.yaml            # only what is different in dev
    ├── qa/values.yaml
    └── prd/values.yaml
```

**Why only one chart?** I didn't want to copy the same templates three times. Each environment keeps only the values that are different, so a fix in the chart reaches dev, qa and prd at once, and the differences are easy to see side by side.

---

## Environments

| | dev | qa | prd |
|---|---|---|---|
| Namespace | `hello-dev` | `hello-qa` | `hello-prd` |
| Replicas | 2 | 2 | 3 |
| CPU request / limit | 50m / 200m | 50m / 200m | 100m / 500m |
| Memory request / limit | 64Mi / 128Mi | 64Mi / 128Mi | 128Mi / 256Mi |
| Image tag | updated on every build | changed by hand | changed by hand |

- **dev** gets every new version first.
- **qa** gets a version only after it works in dev.
- **prd** gets a version only after it works in qa.

The pods have two health checks on `/health`:
- **readinessProbe**: Kubernetes sends traffic to a pod only after it answers.
- **livenessProbe**: if a pod stops answering, Kubernetes restarts it.

---

## Why one ApplicationSet and not three Applications

At first I planned three Application files (dev, qa, prd). They would be almost the same, and every change would need to be made three times.

So I used one **ApplicationSet** with a **Git directory generator**:

```mermaid
flowchart TD
    AS[ApplicationSet<br/>hello-server] -->|finds folders in environments/*| F{dev, qa, prd}
    F --> A1[Application<br/>hello-server-dev]
    F --> A2[Application<br/>hello-server-qa]
    F --> A3[Application<br/>hello-server-prd]
    A1 --> N1[namespace hello-dev]
    A2 --> N2[namespace hello-qa]
    A3 --> N3[namespace hello-prd]
```

For every folder in `environments/`, Argo CD creates an Application with:
- the shared chart `charts/hello-server`
- that folder's `values.yaml`
- namespace `hello-<folder>`

**To add a new environment** (for example staging), create `environments/staging/values.yaml` and push. Argo CD creates `hello-server-staging` by itself.

Sync settings:
- `automated`: no need to press Sync.
- `prune: true`: if something is deleted from Git, it is deleted from the cluster.
- `selfHeal: true`: if someone changes the cluster by hand, Argo CD puts it back the way Git says.
- `CreateNamespace=true`: the namespace is created if it doesn't exist.

---

## Setup (done once)

```bash
# 1. Install Argo CD
kubectl create namespace argocd
kubectl apply -n argocd --server-side --force-conflicts \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml

# 2. Give Argo CD the ApplicationSet (the only manual kubectl apply)
kubectl apply -f argocd/hello-server-appset.yaml

# 3. Check
kubectl get applications -n argocd
kubectl get pods -n hello-dev
```

Argo CD UI:

```bash
# admin password
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d; echo

# port 8080 is busy on my machine, so I use 8085
kubectl port-forward svc/argocd-server -n argocd 8085:443
```

Open https://localhost:8085 and log in as `admin`.

---

## How I tested it

**1. Change in Git → change in the cluster**

```bash
sed -i 's/^replicaCount: 1/replicaCount: 2/' environments/dev/values.yaml
git commit -am "dev: scale to 2 replicas" && git push origin main
```

Seconds after Argo CD refreshed, dev had 2 pods instead of 1.

**2. Manual change → Argo CD reverts it (selfHeal)**

```bash
kubectl scale deployment hello-server-dev-hello-server -n hello-dev --replicas=5
```

Kubernetes started 3 new pods. About 20 seconds later Argo CD removed them and dev was back to 2, the number written in Git.

---

## Releasing a new version

```mermaid
sequenceDiagram
    participant J as Jenkins / me
    participant H as Docker Hub
    participant G as GitOps repo
    participant A as Argo CD
    participant K as Kubernetes

    J->>H: push per13/hello-server:N
    J->>G: change tag in environments/dev/values.yaml
    A->>G: sees a new commit
    A->>K: apply new Deployment
    K->>H: pull image :N
    K->>K: rolling update (new pods up, old pods down)
```

**Promoting to qa / prd:** take a tag that already works in dev and put it in `environments/qa/values.yaml` (later `prd`) through a Pull Request. qa and prd never change automatically.

---

## Check that it really works

"Synced" and "Healthy" in Argo CD are a good sign, but I also check the pods themselves:

```bash
kubectl get applications -n argocd
kubectl get deploy,pods,svc -n hello-dev
kubectl get deploy hello-server-dev-hello-server -n hello-dev \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
kubectl port-forward svc/hello-server-dev-hello-server -n hello-dev 5001:5001
curl http://localhost:5001/health
```

---

## Next steps

- [ ] Jenkins pipeline in the app repo: test → build → push → update the tag in `environments/dev`
- [ ] Ingress, so each environment gets its own host instead of port-forward
- [ ] ConfigMap with per-environment settings
- [ ] Shorter resource names (now `hello-server-dev-hello-server`)
- [x] `dev` branch + Pull Requests for manual changes

---

## Known gaps

- The first commits (chart, values, ApplicationSet, README) were pushed straight to `main`, before I set up branches. From now on every change goes `feature/*` → `dev` → Pull Request → `main`. This section was added that way.
- Jenkins does not update the image tag yet. For now I change `environments/dev/values.yaml` by hand. The Jenkins pipeline is the next step.
- No Ingress yet. I reach the app with `kubectl port-forward`.
