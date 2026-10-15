#Requires -Version 5.1
# Supprime la tâche planifiée, le raccourci et (au choix) les rapports d'AgentPC.

$identite = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]$identite).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    exit
}

Unregister-ScheduledTask -TaskName 'AgentPC' -TaskPath '\AgentPC\' -Confirm:$false -ErrorAction SilentlyContinue
Remove-Item (Join-Path ([Environment]::GetFolderPath('Desktop')) 'AgentPC.lnk') -Force -ErrorAction SilentlyContinue

$Racine = Join-Path $env:ProgramData 'AgentPC'
if ((Read-Host "Supprimer aussi les rapports et journaux ($Racine) ? (o/N)") -match '^(o|oui|y|yes)$') {
    Remove-Item $Racine -Recurse -Force -ErrorAction SilentlyContinue
} else {
    Remove-Item (Join-Path $Racine 'AgentPC.ps1') -Force -ErrorAction SilentlyContinue
}
Write-Host "AgentPC désinstallé." -ForegroundColor Green
Read-Host "Appuie sur Entrée pour fermer"
