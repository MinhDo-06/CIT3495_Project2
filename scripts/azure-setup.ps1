<#
One-time Azure setup for Part A: resource group, container registry (ACR), AKS cluster,
then the full deploy. Safe to rerun: existing resources are kept.

  az login
  pwsh scripts/azure-setup.ps1 -Acr cit3495<yourinitials>      # ACR name: lowercase letters/digits, globally unique

Saving credits:  az aks stop  -g cit3495-rg -n cit3495-aks   (start with: az aks start ...)
Delete it all:   az group delete -n cit3495-rg --yes
#>
param(
    [Parameter(Mandatory)] [string] $Acr,
    [string] $ResourceGroup = 'cit3495-rg',
    [string] $Cluster = 'cit3495-aks',
    [string] $Location = 'canadacentral',
    [string] $NodeSize = 'Standard_B2s',
    [int] $Nodes = 2
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

az account show --query '{subscription:name, user:user.name}' -o table

# Student subscriptions start with these providers unregistered.
foreach ($p in 'Microsoft.ContainerService', 'Microsoft.ContainerRegistry', 'Microsoft.Compute', 'Microsoft.Network') {
    az provider register --namespace $p --wait | Out-Null
}

az group create -n $ResourceGroup -l $Location -o none

if (-not (az acr list -g $ResourceGroup --query "[?name=='$Acr'].name" -o tsv)) {
    az acr create -g $ResourceGroup -n $Acr --sku Basic -o none
}

if (-not (az aks list -g $ResourceGroup --query "[?name=='$Cluster'].name" -o tsv)) {
    # Azure CNI + Azure network policy so k8s/base/networkpolicy.yaml is enforced.
    # metrics-server ships with AKS, which Part B's HPA needs.
    az aks create -g $ResourceGroup -n $Cluster `
        --node-count $Nodes --node-vm-size $NodeSize --tier free `
        --network-plugin azure --network-policy azure `
        --attach-acr $Acr --generate-ssh-keys -o none
}

az aks get-credentials -g $ResourceGroup -n $Cluster --overwrite-existing
kubectl get nodes

& "$PSScriptRoot/deploy.ps1" -Target azure -Acr $Acr

Write-Host "`nExternal IPs (can take 1-2 minutes to appear):"
kubectl -n cit3495 get svc enterdata showresults
