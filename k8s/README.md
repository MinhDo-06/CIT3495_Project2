# Project 2 Part A: Kubernetes on Azure (AKS)

The Project 1 stack (auth, enterdata, showresults, analytics, MySQL, MongoDB) runs unchanged on
Kubernetes. No application code changed. Only manifests and scripts were added.

## Architecture

```mermaid
flowchart LR
  user((Browser)) -->|HTTP :80| LB1[Azure LB<br/>enterdata svc]
  user -->|HTTP :80| LB2[Azure LB<br/>showresults svc]
  subgraph AKS["AKS cluster cit3495-aks (namespace cit3495)"]
    LB1 --> ED[enterdata<br/>Deployment x2]
    LB2 --> SR[showresults<br/>Deployment x2]
    ED -->|/login /validate| AU[auth<br/>Deployment x2<br/>ClusterIP :5000]
    SR -->|/login /validate| AU
    ED -->|INSERT| MY[(mysql-0<br/>StatefulSet)]
    AU -->|users| MY
    AN[analytics<br/>Deployment x1] -->|SELECT| MY
    AN -->|upsert stats| MO[(mongo-0<br/>StatefulSet)]
    SR -->|read stats| MO
    MY --- PV1[[PVC 5Gi Azure Disk]]
    MO --- PV2[[PVC 5Gi Azure Disk]]
    CM{{ConfigMap app-config}} -.-> ED & SR & AU & AN
    SE{{Secret app-secrets}} -.-> ED & SR & AU & AN & MY
  end
  ACR[(Azure Container Registry)] -.image pull.-> AKS
```

## What is in here

| File | Rubric item it covers |
|---|---|
| `base/*.yaml` Deployments + Services | Deployments and Services for each microservice |
| `base/config.yaml`, Secret built from `.env` by `deploy.ps1` | Application configuration |
| LoadBalancer for the 2 web apps, ClusterIP for the rest, `networkpolicy.yaml` | Networking and external access |
| `resources:` requests/limits and readiness/liveness probes on every container | Resource requests and limits, health probes |
| MySQL and Mongo StatefulSets with `volumeClaimTemplates` | Persistent storage |
| `scripts/k8s_smoke.ps1` | Shows the microservices talking to each other |

Design notes for the report:
- **auth probes.** Readiness uses `/health`, which checks MySQL. Liveness only checks the port, so a database outage does not restart every auth pod in a loop.
- **auth initContainer.** auth waits for MySQL because it seeds the admin user at startup and gives up after about 60 s.
- **analytics replicas.** It runs exactly 1 replica with `Recreate`. Two copies would repeat the same job.
- **Disk subPath.** The DB volumes mount through a `subPath`. An Azure Disk has `lost+found` at its root, and MySQL refuses a non-empty data directory.
- **Network policy.** It copies compose's internal backend network. Only auth, enterdata and analytics can reach MySQL. Only analytics and showresults can reach Mongo.

## Verified locally (kind, 2026-12-02)

- `py -m pytest tests/k8s -q`: 15 passed. That is 7 static checks plus 8 mutation tests, which prove each check fails on a broken manifest.
- `scripts/deploy.ps1 -Target local`: all 8 pods Running and both PVCs Bound.
- `scripts/k8s_smoke.ps1 -Persistence`: 401 without login, then login, insert, analytics to Mongo to results page, then the data survives deleting `mysql-0` and `mongo-0`.
- With analytics scaled to 0 the smoke test fails, as it should.
- Network policy: a pod labelled `app=stranger` is BLOCKED from MySQL, and a pod labelled `app=auth` is OPEN.

## Verified on AKS (2026-12-02)

- Cluster `cit3495-aks` in West US, 2 × Standard_DS2_v2, with ACR `cit3495md`.
- `get all,pvc`: 10 pods Running with 0 restarts, auth/enterdata/showresults at 2/2, analytics at 1/1, both PVCs Bound on the `default` Azure Disk class.
- `k8s_smoke.ps1 -Persistence` against the public IPs printed ALL PASS, including the data surviving after `mysql-0` and `mongo-0` were deleted.
- Student subscriptions block `az acr build` (TasksOperationsNotAllowed), so the images were built locally with `scripts/push-images.ps1`, and the deploy ran with `-SkipBuild`.

## Azure: what you do

1. Install the Azure CLI, then sign in to your Azure for Students account:
   ```powershell
   winget install Microsoft.AzureCLI
   ```
   ```powershell
   az login
   ```
2. Make sure `.env` has real passwords (copy `.env.example` if needed) and Docker Desktop is running.
3. Run the whole setup. It is safe to rerun, and takes about 10 minutes, mostly AKS creation:
   ```powershell
   pwsh scripts/azure-setup.ps1 -Acr cit3495<yourinitials>
   ```
   If it fails with a "location not allowed" policy error, add `-Location westus2` or another region your student subscription allows. If it fails with a quota error, add `-NodeSize Standard_B2s_v2`.
4. Get the public IPs and test:
   ```powershell
   kubectl -n cit3495 get svc enterdata showresults
   ```
   ```powershell
   pwsh scripts/k8s_smoke.ps1 -Persistence
   ```
5. Screenshots for the report: `kubectl -n cit3495 get all,pvc`, the two apps in a browser at their EXTERNAL-IP, and the smoke test output.
6. Save credits when you are not working:
   ```powershell
   az aks stop -g cit3495-rg -n cit3495-aks
   ```
   ```powershell
   az aks start -g cit3495-rg -n cit3495-aks
   ```
   When the project is graded, delete everything:
   ```powershell
   az group delete -n cit3495-rg --yes
   ```

To redeploy after changing code or manifests: `pwsh scripts/deploy.ps1 -Target azure -Acr <name>`.
