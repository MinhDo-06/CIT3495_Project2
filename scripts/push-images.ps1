<#
Build the 4 app images on this PC and push them to ACR. Use this when the subscription
blocks ACR Tasks (az acr build -> TasksOperationsNotAllowed), e.g. Azure for Students.

First, once:  docker login <acr>.azurecr.io   (username/password from the registry's Access keys page)
Then:         pwsh scripts/push-images.ps1 -Acr <acr>
Then in Cloud Shell:  ./scripts/deploy.ps1 -Target azure -Acr <acr> -SkipBuild
#>
param([Parameter(Mandatory)] [string] $Acr, [string] $Tag = '1.0')
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Set-Location (Split-Path $PSScriptRoot -Parent)
foreach ($s in 'auth', 'enterdata', 'showresults', 'analytics') {
    $image = "$Acr.azurecr.io/${s}:$Tag"
    docker build -t $image "./$s"
    docker push $image
}
"Pushed 4 images to $Acr.azurecr.io"
