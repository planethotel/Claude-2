#Requires -Version 5.1
<#
.SYNOPSIS
    Installe AgentPC : copie le script dans C:\ProgramData\AgentPC et crée une
    tâche planifiée quotidienne (corrections sûres uniquement, mode -Auto).

.PARAMETER Heure
    Heure du passage quotidien, par défaut 12:30.
#>
param([string]$Heure = '12:30')

$identite = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]$identite).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Heure', $Heure)
    exit
}

$Racine = Join-Path $env:ProgramData 'AgentPC'
New-Item -ItemType Directory -Force -Path $Racine | Out-Null
Copy-Item (Join-Path $PSScriptRoot 'AgentPC.ps1') $Racine -Force
$Script = Join-Path $Racine 'AgentPC.ps1'

# Seuls les administrateurs peuvent modifier le script installé : sinon n'importe
# quel programme lancé par l'utilisateur pourrait le remplacer et obtenir les droits admin.
& icacls.exe $Racine /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null

$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Script`" -Auto"
$declencheurs = @(
    New-ScheduledTaskTrigger -Daily -At $Heure
)
# Tourne avec la session de l'utilisateur (pour afficher la notification), en droits élevés
$principal = New-ScheduledTaskPrincipal -UserId $identite.Name -LogonType Interactive -RunLevel Highest
$reglages = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 2)

Register-ScheduledTask -TaskName 'AgentPC' -TaskPath '\AgentPC\' -Action $action -Trigger $declencheurs `
    -Principal $principal -Settings $reglages -Description 'Analyse et sécurisation quotidienne du PC' -Force | Out-Null

# Raccourci sur le Bureau pour lancer une analyse interactive
$bureau = [Environment]::GetFolderPath('Desktop')
$wsh = New-Object -ComObject WScript.Shell
$raccourci = $wsh.CreateShortcut((Join-Path $bureau 'AgentPC.lnk'))
$raccourci.TargetPath = 'powershell.exe'
$raccourci.Arguments  = "-NoProfile -ExecutionPolicy Bypass -File `"$Script`""
$raccourci.IconLocation = "$env:SystemRoot\System32\shell32.dll,77"
$raccourci.Save()

Write-Host ""
Write-Host "AgentPC installé." -ForegroundColor Green
Write-Host "  - Passage automatique tous les jours à $Heure (ou au prochain démarrage si le PC était éteint)"
Write-Host "  - Raccourci 'AgentPC' sur le Bureau pour une analyse interactive"
Write-Host "  - Rapports : $Racine\Rapports\dernier_rapport.html"
Write-Host ""
$lancer = Read-Host "Lancer une première analyse maintenant ? (O/n)"
if ($lancer -notmatch '^(n|non|no)$') { & $Script }
