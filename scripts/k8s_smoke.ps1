<#
End-to-end proof that the services talk to each other on Kubernetes:
login (enterdata -> auth -> MySQL), insert a value (enterdata -> MySQL),
analytics job (MySQL -> Mongo), results page (showresults -> auth, Mongo).

  pwsh scripts/k8s_smoke.ps1                         # port-forwards for you (local or AKS)
  pwsh scripts/k8s_smoke.ps1 -EnterUrl http://<ip> -ShowUrl http://<ip>
  pwsh scripts/k8s_smoke.ps1 -Persistence            # also kill both DB pods and recheck
Exit code 0 = pass.
#>
param([string] $EnterUrl, [string] $ShowUrl, [switch] $Persistence, [int] $WaitSeconds = 120)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$envVars = @{}
Get-Content "$root/.env" | Where-Object { $_ -match '^\s*([A-Z_]+)\s*=\s*(.*)$' } | ForEach-Object { $envVars[$Matches[1]] = $Matches[2].Trim() }
$user = if ($envVars.ADMIN_USER) { $envVars.ADMIN_USER } else { 'admin' }
$pass = $envVars.ADMIN_PASSWORD

$forwards = @()
if (-not $EnterUrl) {
    # -WindowStyle exists only on Windows PowerShell (Cloud Shell is Linux).
    $hide = if ($IsWindows) { @{ WindowStyle = 'Hidden' } } else { @{} }
    $forwards += Start-Process kubectl '-n cit3495 port-forward svc/enterdata 18001:80' -PassThru @hide
    $forwards += Start-Process kubectl '-n cit3495 port-forward svc/showresults 18002:80' -PassThru @hide
    $EnterUrl = 'http://127.0.0.1:18001'; $ShowUrl = 'http://127.0.0.1:18002'
    Start-Sleep 4
}

function Login($base) {
    $r = Invoke-WebRequest "$base/login" -Method Post -Body @{ username = $user; password = $pass } `
        -SessionVariable s -SkipHttpErrorCheck
    # A good login is 303 to the guarded page; following it only gives 200 if the cookie works.
    if ($r.StatusCode -ne 200) { throw "login at $base returned $($r.StatusCode)" }
    $s
}
function Wait-ForCategory($category) {
    $s = Login $ShowUrl
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    while ((Get-Date) -lt $deadline) {
        $page = Invoke-WebRequest "$ShowUrl/results" -WebSession $s -SkipHttpErrorCheck
        if ($page.StatusCode -eq 200 -and $page.Content -match [regex]::Escape($category)) { return }
        Start-Sleep 5
    }
    throw "category $category not on /results after $WaitSeconds s"
}

try {
    $unauth = Invoke-WebRequest "$ShowUrl/results" -SkipHttpErrorCheck
    if ($unauth.StatusCode -ne 401) { throw "/results without login returned $($unauth.StatusCode), want 401" }
    "PASS  /results without a token is 401"

    $category = "k8s-smoke-$(Get-Random -Maximum 99999)"
    $s = Login $EnterUrl
    "PASS  login through enterdata -> auth -> MySQL"
    $r = Invoke-WebRequest "$EnterUrl/data" -Method Post -Body @{ category = $category; value = '42' } -WebSession $s -SkipHttpErrorCheck
    if ($r.StatusCode -ne 200 -or $r.Content -notmatch 'Saved') { throw "insert returned $($r.StatusCode)" }
    "PASS  insert $category=42 through enterdata -> MySQL"

    Wait-ForCategory $category
    "PASS  analytics moved it to Mongo and showresults displays it"

    if ($Persistence) {
        kubectl -n cit3495 delete pod mysql-0 mongo-0 --wait=true | Out-Null
        kubectl -n cit3495 rollout status statefulset/mysql --timeout=300s | Out-Null
        kubectl -n cit3495 rollout status statefulset/mongo --timeout=300s | Out-Null
        Wait-ForCategory $category
        "PASS  $category survived deleting mysql-0 and mongo-0 (data is on the PVCs)"
    }
    "ALL PASS"
} finally {
    $forwards | ForEach-Object { Stop-Process -Id $_.Id -ErrorAction SilentlyContinue }
}
