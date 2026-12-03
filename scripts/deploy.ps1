<#
Deploy the Project 1 stack to Kubernetes. Safe to rerun: every step converges.

  Local (kind):  pwsh scripts/deploy.ps1 -Target local
  Azure (AKS):   pwsh scripts/deploy.ps1 -Target azure -Acr <acrName>

Needs .env at the repo root (copy .env.example and set real passwords).
#>
param(
    [ValidateSet('local', 'azure')] [string] $Target = 'local',
    [string] $Acr,
    [string] $Tag = '1.0',
    # Images already pushed by scripts/push-images.ps1 (student subscriptions block az acr build).
    [switch] $SkipBuild
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root

$services = 'auth', 'enterdata', 'showresults', 'analytics'
$secretKeys = 'MYSQL_ROOT_PASSWORD', 'AUTH_DB_PASSWORD', 'ENTERDATA_DB_PASSWORD',
              'ANALYTICS_DB_PASSWORD', 'JWT_SECRET', 'ADMIN_PASSWORD', 'MONGO_URI'

# 1. Read secrets from .env (the same file compose uses).
if (-not (Test-Path .env)) { throw '.env missing: copy .env.example to .env and set passwords' }
$envVars = @{}
Get-Content .env | Where-Object { $_ -match '^\s*([A-Z_]+)\s*=\s*(.*)$' } | ForEach-Object {
    $envVars[$Matches[1]] = $Matches[2].Trim()
}
$missing = $secretKeys | Where-Object { -not $envVars[$_] }
if ($missing) { throw ".env is missing: $($missing -join ', ')" }

# 2. Build images, then make them reachable by the cluster.
if ($Target -eq 'azure') {
    if (-not $Acr) { throw '-Acr <name> is required for -Target azure' }
    $registry = "$Acr.azurecr.io"
} else {
    $registry = 'cit3495'
    if (-not (kind get clusters | Select-String -SimpleMatch 'cit3495')) {
        kind create cluster --name cit3495
    }
    kubectl config use-context kind-cit3495 | Out-Null
}
foreach ($s in $services) {
    if ($SkipBuild) { continue }
    if ($Target -eq 'azure') {
        # ACR builds the image in Azure, so no local Docker is needed (works in Cloud Shell).
        az acr build --registry $Acr --image "${s}:$Tag" "./$s"
    } else {
        docker build -t "$registry/${s}:$Tag" "./$s"
        kind load docker-image "$registry/${s}:$Tag" --name cit3495
    }
}

# 3. Namespace, Secret and MySQL init script (generated, never committed).
kubectl apply -f k8s/base/namespace.yaml
$literals = $secretKeys | ForEach-Object { "--from-literal=$_=$($envVars[$_])" }
kubectl -n cit3495 create secret generic app-secrets @literals --dry-run=client -o yaml | kubectl apply -f -
kubectl -n cit3495 create configmap mysql-init --from-file=init.sh=mysql/init.sh --dry-run=client -o yaml | kubectl apply -f -

# 4. Manifests. Azure gets a generated overlay that points the images at ACR.
$dir = 'k8s/base'
if ($Target -eq 'azure') {
    $dir = 'k8s/overlays/azure'
    New-Item -ItemType Directory -Force $dir | Out-Null
    $images = $services | ForEach-Object { "  - name: cit3495/$_`n    newName: $registry/$_`n    newTag: `"$Tag`"" }
    Set-Content "$dir/kustomization.yaml" ("resources:`n  - ../../base`nimages:`n" + ($images -join "`n"))
}
kubectl apply -k $dir

# 5. Restart app pods so a rebuilt image with the same tag is picked up, then wait.
kubectl -n cit3495 rollout restart deployment
kubectl -n cit3495 rollout status statefulset/mysql --timeout=300s
kubectl -n cit3495 rollout status statefulset/mongo --timeout=300s
foreach ($s in $services) { kubectl -n cit3495 rollout status "deployment/$s" --timeout=300s }
kubectl -n cit3495 get pods,svc,pvc
