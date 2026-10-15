#Requires -Version 5.1
<#
.SYNOPSIS
    AgentPC - agent de maintenance et de sécurité pour Windows 10/11.

.DESCRIPTION
    Analyse le PC (sécurité, mises à jour, disque, santé du système, réseau,
    démarrage, journaux d'événements), corrige seul ce qui est sans risque,
    et liste le reste dans un rapport HTML.

    Corrections automatiques (sans risque) :
      - active la protection en temps réel de Microsoft Defender
      - met à jour les signatures antivirus et lance une analyse rapide
      - active le pare-feu Windows sur tous les profils
      - redémarre les services de sécurité arrêtés (Defender, pare-feu, Windows Update)
      - désactive le compte Invité s'il est actif
      - nettoie les fichiers temporaires de plus de 7 jours
      - vide le cache DNS si la résolution de noms échoue
      - crée un point de restauration avant toute modification

    Corrections qui demandent ton accord (mode interactif uniquement) :
      - installer les mises à jour Windows en attente
      - réparer les fichiers système (SFC + DISM)
      - désactiver SMBv1, réactiver le contrôle de compte (UAC)
      - vider la corbeille

    En mode -Auto (tâche planifiée), ces corrections ne sont jamais appliquées :
    elles apparaissent dans le rapport comme recommandations.

.PARAMETER Auto
    Mode silencieux : aucune question, seules les corrections sûres sont appliquées.

.PARAMETER AnalyseSeule
    N'applique aucune correction, produit uniquement le rapport.

.PARAMETER Profond
    Ajoute une analyse complète Defender (longue) au lieu de l'analyse rapide.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\AgentPC.ps1
    powershell -ExecutionPolicy Bypass -File .\AgentPC.ps1 -AnalyseSeule
#>
[CmdletBinding()]
param(
    [switch]$Auto,
    [switch]$AnalyseSeule,
    [switch]$Profond
)

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

# --- Élévation administrateur ------------------------------------------------
$identite = [Security.Principal.WindowsIdentity]::GetCurrent()
$estAdmin = ([Security.Principal.WindowsPrincipal]$identite).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $estAdmin) {
    if ($Auto) {
        Write-Error "AgentPC doit être lancé en administrateur."
        exit 1
    }
    Write-Host "Relance en administrateur..." -ForegroundColor Yellow
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    if ($AnalyseSeule) { $arguments += '-AnalyseSeule' }
    if ($Profond)      { $arguments += '-Profond' }
    Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -Verb RunAs
    exit
}

# --- Dossiers et journal -----------------------------------------------------
$Racine   = Join-Path $env:ProgramData 'AgentPC'
$Rapports = Join-Path $Racine 'Rapports'
New-Item -ItemType Directory -Force -Path $Rapports | Out-Null

$Horodatage = Get-Date -Format 'yyyy-MM-dd_HH-mm'
$Journal    = Join-Path $Racine "agent_$Horodatage.log"
$RapportHtml = Join-Path $Rapports "rapport_$Horodatage.html"

# Conserve 30 jours de rapports et de journaux
Get-ChildItem $Racine, $Rapports -File -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-30) } |
    Remove-Item -Force -ErrorAction SilentlyContinue

$Resultats = New-Object System.Collections.Generic.List[object]

function Write-Journal {
    param([string]$Message)
    $ligne = "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $Message
    Add-Content -Path $Journal -Value $ligne -Encoding UTF8
}

# Statut : OK | CORRIGE | ATTENTION | CRITIQUE | INFO
function Add-Resultat {
    param(
        [string]$Categorie,
        [string]$Element,
        [ValidateSet('OK', 'CORRIGE', 'ATTENTION', 'CRITIQUE', 'INFO')][string]$Statut,
        [string]$Detail = ''
    )
    $Resultats.Add([pscustomobject]@{
        Categorie = $Categorie; Element = $Element; Statut = $Statut; Detail = $Detail
    })
    $couleur = @{ OK = 'Green'; CORRIGE = 'Cyan'; ATTENTION = 'Yellow'; CRITIQUE = 'Red'; INFO = 'Gray' }[$Statut]
    Write-Host ("  [{0,-9}] {1} {2}" -f $Statut, $Element, $(if ($Detail) { "- $Detail" })) -ForegroundColor $couleur
    Write-Journal "$Statut | $Categorie | $Element | $Detail"
}

function Write-Section {
    param([string]$Titre)
    Write-Host ""
    Write-Host "== $Titre ==" -ForegroundColor Magenta
    Write-Journal "== $Titre =="
}

# Corrections sûres : appliquées sauf en -AnalyseSeule
function Test-PeutCorriger { -not $AnalyseSeule }

# Corrections sensibles : uniquement en interactif, après confirmation
function Confirm-Action {
    param([string]$Question)
    if ($AnalyseSeule -or $Auto) { return $false }
    $reponse = Read-Host "  ? $Question (o/N)"
    return ($reponse -match '^(o|oui|y|yes)$')
}

$PointDeRestaurationCree = $false
function New-PointDeRestauration {
    if ($script:PointDeRestaurationCree -or $AnalyseSeule) { return }
    try {
        Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction Stop
        Checkpoint-Computer -Description "AgentPC $Horodatage" -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
        Add-Resultat 'Sauvegarde' 'Point de restauration' 'OK' 'créé avant les corrections'
    } catch {
        # Windows limite à un point de restauration par 24 h : ce n'est pas une erreur
        Add-Resultat 'Sauvegarde' 'Point de restauration' 'INFO' $_.Exception.Message
    }
    $script:PointDeRestaurationCree = $true
}

Write-Host ""
Write-Host "  AgentPC - analyse du $(Get-Date -Format 'dd/MM/yyyy HH:mm')" -ForegroundColor White
$mode = if ($AnalyseSeule) { 'analyse seule' } elseif ($Auto) { 'automatique' } else { 'interactif' }
Write-Host "  Mode : $mode" -ForegroundColor White
Write-Journal "Démarrage AgentPC, mode $mode"

# =============================================================================
# 1. ANTIVIRUS - Microsoft Defender
# =============================================================================
Write-Section 'Antivirus (Microsoft Defender)'
try {
    $mp = Get-MpComputerStatus -ErrorAction Stop

    if ($mp.RealTimeProtectionEnabled) {
        Add-Resultat 'Antivirus' 'Protection en temps réel' 'OK'
    } elseif (Test-PeutCorriger) {
        New-PointDeRestauration
        Set-MpPreference -DisableRealtimeMonitoring $false -ErrorAction SilentlyContinue
        if ((Get-MpComputerStatus).RealTimeProtectionEnabled) {
            Add-Resultat 'Antivirus' 'Protection en temps réel' 'CORRIGE' 'réactivée'
        } else {
            Add-Resultat 'Antivirus' 'Protection en temps réel' 'CRITIQUE' 'impossible de la réactiver (un autre antivirus est peut-être installé)'
        }
    } else {
        Add-Resultat 'Antivirus' 'Protection en temps réel' 'CRITIQUE' 'désactivée'
    }

    $ageSignatures = $mp.AntivirusSignatureAge
    if ((Test-PeutCorriger) -and $ageSignatures -ge 1) {
        Update-MpSignature -ErrorAction SilentlyContinue
        $ageSignatures = (Get-MpComputerStatus).AntivirusSignatureAge
        Add-Resultat 'Antivirus' 'Signatures' $(if ($ageSignatures -le 1) { 'CORRIGE' } else { 'ATTENTION' }) "âge : $ageSignatures jour(s) après mise à jour"
    } else {
        Add-Resultat 'Antivirus' 'Signatures' $(if ($ageSignatures -le 2) { 'OK' } else { 'ATTENTION' }) "âge : $ageSignatures jour(s)"
    }

    if (Test-PeutCorriger) {
        $typeScan = if ($Profond) { 'FullScan' } else { 'QuickScan' }
        Write-Host "  Analyse antivirus ($typeScan) en cours, patiente..." -ForegroundColor Gray
        Start-MpScan -ScanType $typeScan -ErrorAction SilentlyContinue
        Add-Resultat 'Antivirus' "Analyse $typeScan" 'OK' 'terminée'
    }

    $menaces = Get-MpThreatDetection -ErrorAction SilentlyContinue |
        Where-Object { $_.InitialDetectionTime -gt (Get-Date).AddDays(-30) }
    if ($menaces) {
        $actives = Get-MpThreat -ErrorAction SilentlyContinue | Where-Object { $_.IsActive }
        if ((Test-PeutCorriger) -and $actives) {
            Remove-MpThreat -ErrorAction SilentlyContinue
        }
        $noms = (Get-MpThreat -ErrorAction SilentlyContinue | Select-Object -ExpandProperty ThreatName -Unique) -join ', '
        Add-Resultat 'Antivirus' 'Menaces détectées (30 j)' 'CRITIQUE' "$(@($menaces).Count) détection(s) : $noms - consulte Sécurité Windows > Historique de protection"
    } else {
        Add-Resultat 'Antivirus' 'Menaces détectées (30 j)' 'OK' 'aucune'
    }
} catch {
    Add-Resultat 'Antivirus' 'Microsoft Defender' 'ATTENTION' "indisponible ($($_.Exception.Message)) - un antivirus tiers le remplace peut-être"
}

# =============================================================================
# 2. PARE-FEU
# =============================================================================
Write-Section 'Pare-feu'
foreach ($profil in Get-NetFirewallProfile) {
    if ($profil.Enabled) {
        Add-Resultat 'Pare-feu' "Profil $($profil.Name)" 'OK' 'actif'
    } elseif (Test-PeutCorriger) {
        New-PointDeRestauration
        Set-NetFirewallProfile -Name $profil.Name -Enabled True
        Add-Resultat 'Pare-feu' "Profil $($profil.Name)" 'CORRIGE' 'activé'
    } else {
        Add-Resultat 'Pare-feu' "Profil $($profil.Name)" 'CRITIQUE' 'désactivé'
    }
}

# =============================================================================
# 3. SERVICES ESSENTIELS
# =============================================================================
Write-Section 'Services essentiels'
$servicesEssentiels = @{
    'WinDefend' = 'Antivirus Microsoft Defender'
    'mpssvc'    = 'Pare-feu Windows'
    'wuauserv'  = 'Windows Update'
    'wscsvc'    = 'Centre de sécurité'
    'EventLog'  = 'Journal des événements'
}
foreach ($nom in $servicesEssentiels.Keys) {
    $svc = Get-Service -Name $nom -ErrorAction SilentlyContinue
    if (-not $svc) { continue }
    $libelle = $servicesEssentiels[$nom]
    if ($svc.Status -eq 'Running') {
        Add-Resultat 'Services' $libelle 'OK' 'en cours'
    } elseif ($nom -eq 'wuauserv') {
        # Windows Update démarre à la demande : arrêté n'est pas anormal
        $demarrageSvc = (Get-CimInstance Win32_Service -Filter "Name='$nom'").StartMode
        if ($demarrageSvc -eq 'Disabled' -and (Test-PeutCorriger)) {
            Set-Service -Name $nom -StartupType Manual
            Add-Resultat 'Services' $libelle 'CORRIGE' 'était désactivé, remis en démarrage manuel'
        } elseif ($demarrageSvc -eq 'Disabled') {
            Add-Resultat 'Services' $libelle 'CRITIQUE' 'désactivé'
        } else {
            Add-Resultat 'Services' $libelle 'OK' 'démarrage à la demande'
        }
    } elseif (Test-PeutCorriger) {
        Start-Service -Name $nom -ErrorAction SilentlyContinue
        $etat = (Get-Service -Name $nom).Status
        Add-Resultat 'Services' $libelle $(if ($etat -eq 'Running') { 'CORRIGE' } else { 'CRITIQUE' }) "état : $etat"
    } else {
        Add-Resultat 'Services' $libelle 'CRITIQUE' "état : $($svc.Status)"
    }
}

# =============================================================================
# 4. MISES À JOUR WINDOWS
# =============================================================================
Write-Section 'Mises à jour Windows'
try {
    $session   = New-Object -ComObject Microsoft.Update.Session
    $recherche = $session.CreateUpdateSearcher()
    Write-Host "  Recherche des mises à jour, patiente..." -ForegroundColor Gray
    $enAttente = $recherche.Search("IsInstalled=0 and IsHidden=0 and Type='Software'").Updates

    if ($enAttente.Count -eq 0) {
        Add-Resultat 'Mises à jour' 'Windows Update' 'OK' 'système à jour'
    } else {
        $titres = @(); foreach ($u in $enAttente) { $titres += $u.Title }
        $securite = @($titres | Where-Object { $_ -match 'Security|Sécurité|Cumulative|cumulative' }).Count
        $statut = if ($securite -gt 0) { 'CRITIQUE' } else { 'ATTENTION' }
        Add-Resultat 'Mises à jour' 'Windows Update' $statut "$($enAttente.Count) en attente dont $securite de sécurité/cumulatives"

        if (Confirm-Action "Installer les $($enAttente.Count) mises à jour maintenant ?") {
            New-PointDeRestauration
            $aInstaller = New-Object -ComObject Microsoft.Update.UpdateColl
            foreach ($u in $enAttente) {
                if (-not $u.EulaAccepted) { $u.AcceptEula() }
                [void]$aInstaller.Add($u)
            }
            $telechargeur = $session.CreateUpdateDownloader(); $telechargeur.Updates = $aInstaller
            Write-Host "  Téléchargement..." -ForegroundColor Gray
            [void]$telechargeur.Download()
            $installeur = $session.CreateUpdateInstaller(); $installeur.Updates = $aInstaller
            Write-Host "  Installation..." -ForegroundColor Gray
            $res = $installeur.Install()
            $redemarrage = if ($res.RebootRequired) { ' - redémarrage nécessaire' } else { '' }
            Add-Resultat 'Mises à jour' 'Installation' 'CORRIGE' "code résultat $($res.ResultCode)$redemarrage"
        }
    }
} catch {
    Add-Resultat 'Mises à jour' 'Windows Update' 'ATTENTION' "vérification impossible : $($_.Exception.Message)"
}

$redemarrageEnAttente = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or
                        (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
if ($redemarrageEnAttente) {
    Add-Resultat 'Mises à jour' 'Redémarrage' 'ATTENTION' 'un redémarrage est en attente pour finir des mises à jour'
}

# =============================================================================
# 5. DURCISSEMENT DE LA SÉCURITÉ
# =============================================================================
Write-Section 'Réglages de sécurité'

# UAC
$uac = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -ErrorAction SilentlyContinue).EnableLUA
if ($uac -eq 1) {
    Add-Resultat 'Sécurité' 'Contrôle de compte (UAC)' 'OK' 'actif'
} elseif (Confirm-Action "L'UAC est désactivé. Le réactiver (redémarrage requis) ?") {
    New-PointDeRestauration
    Set-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -Name EnableLUA -Value 1
    Add-Resultat 'Sécurité' 'Contrôle de compte (UAC)' 'CORRIGE' 'réactivé, redémarre le PC'
} else {
    Add-Resultat 'Sécurité' 'Contrôle de compte (UAC)' 'CRITIQUE' 'désactivé'
}

# SMBv1 (protocole obsolète exploité par WannaCry)
try {
    $smb1 = (Get-SmbServerConfiguration -ErrorAction Stop).EnableSMB1Protocol
    if (-not $smb1) {
        Add-Resultat 'Sécurité' 'SMBv1' 'OK' 'désactivé'
    } elseif (Confirm-Action "SMBv1 (obsolète, vulnérable) est actif. Le désactiver ?") {
        New-PointDeRestauration
        Set-SmbServerConfiguration -EnableSMB1Protocol $false -Force
        Add-Resultat 'Sécurité' 'SMBv1' 'CORRIGE' 'désactivé'
    } else {
        Add-Resultat 'Sécurité' 'SMBv1' 'CRITIQUE' 'actif - protocole vulnérable'
    }
} catch {
    Add-Resultat 'Sécurité' 'SMBv1' 'INFO' 'non vérifiable'
}

# Compte Invité
$invite = Get-LocalUser -ErrorAction SilentlyContinue | Where-Object { $_.SID -like '*-501' }
if ($invite -and $invite.Enabled) {
    if (Test-PeutCorriger) {
        New-PointDeRestauration
        Disable-LocalUser -SID $invite.SID
        Add-Resultat 'Sécurité' 'Compte Invité' 'CORRIGE' 'désactivé'
    } else {
        Add-Resultat 'Sécurité' 'Compte Invité' 'ATTENTION' 'actif'
    }
} else {
    Add-Resultat 'Sécurité' 'Compte Invité' 'OK' 'désactivé'
}

# Administrateurs locaux
try {
    $admins = Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | Select-Object -ExpandProperty Name
    $statutAdmins = if (@($admins).Count -gt 2) { 'ATTENTION' } else { 'INFO' }
    Add-Resultat 'Sécurité' 'Administrateurs locaux' $statutAdmins ($admins -join ', ')
} catch {
    Add-Resultat 'Sécurité' 'Administrateurs locaux' 'INFO' 'liste indisponible'
}

# Comptes sans mot de passe
$sansMdp = Get-LocalUser -ErrorAction SilentlyContinue | Where-Object { $_.Enabled -and -not $_.PasswordRequired }
if ($sansMdp) {
    Add-Resultat 'Sécurité' 'Comptes sans mot de passe obligatoire' 'ATTENTION' (($sansMdp.Name) -join ', ')
}

# Bureau à distance
$rdp = (Get-ItemProperty 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -ErrorAction SilentlyContinue).fDenyTSConnections
if ($rdp -eq 0) {
    Add-Resultat 'Sécurité' 'Bureau à distance (RDP)' 'ATTENTION' "actif - désactive-le s'il ne te sert pas (Paramètres > Système > Bureau à distance)"
} else {
    Add-Resultat 'Sécurité' 'Bureau à distance (RDP)' 'OK' 'désactivé'
}

# BitLocker
try {
    $bl = Get-BitLockerVolume -MountPoint $env:SystemDrive -ErrorAction Stop
    if ($bl.ProtectionStatus -eq 'On') {
        Add-Resultat 'Sécurité' 'Chiffrement BitLocker' 'OK' "disque $env:SystemDrive chiffré"
    } else {
        Add-Resultat 'Sécurité' 'Chiffrement BitLocker' 'ATTENTION' "disque $env:SystemDrive non chiffré (utile surtout sur un portable)"
    }
} catch {
    Add-Resultat 'Sécurité' 'Chiffrement BitLocker' 'INFO' 'non disponible sur cette édition de Windows'
}

# Secure Boot
try {
    $sb = Confirm-SecureBootUEFI -ErrorAction Stop
    Add-Resultat 'Sécurité' 'Démarrage sécurisé' $(if ($sb) { 'OK' } else { 'ATTENTION' }) $(if ($sb) { 'actif' } else { 'désactivé dans le BIOS/UEFI' })
} catch {
    Add-Resultat 'Sécurité' 'Démarrage sécurisé' 'INFO' 'non pris en charge (BIOS ancien)'
}

# =============================================================================
# 6. DISQUES ET NETTOYAGE
# =============================================================================
Write-Section 'Disques'

foreach ($d in Get-PhysicalDisk -ErrorAction SilentlyContinue) {
    $statut = if ($d.HealthStatus -eq 'Healthy') { 'OK' } else { 'CRITIQUE' }
    $detail = "$($d.MediaType), $([math]::Round($d.Size / 1GB)) Go, santé : $($d.HealthStatus)"
    if ($statut -eq 'CRITIQUE') { $detail += ' - SAUVEGARDE TES DONNÉES et prévois de remplacer ce disque' }
    Add-Resultat 'Disques' $d.FriendlyName $statut $detail
}

function Get-EspaceLibre {
    $v = Get-Volume -DriveLetter $env:SystemDrive.TrimEnd(':') -ErrorAction SilentlyContinue
    if ($v) { [math]::Round($v.SizeRemaining / 1GB, 1) } else { $null }
}
$libreAvant = Get-EspaceLibre

if (Test-PeutCorriger) {
    $dossiersTemp = @("$env:SystemRoot\Temp", "$env:SystemRoot\SoftwareDistribution\Download") +
        (Get-ChildItem 'C:\Users' -Directory -ErrorAction SilentlyContinue |
            ForEach-Object { Join-Path $_.FullName 'AppData\Local\Temp' })
    $limite = (Get-Date).AddDays(-7)
    $supprime = 0L
    foreach ($dossier in $dossiersTemp) {
        if (-not (Test-Path $dossier)) { continue }
        Get-ChildItem $dossier -Recurse -Force -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt $limite } |
            ForEach-Object {
                $taille = $_.Length
                try { Remove-Item $_.FullName -Force -ErrorAction Stop; $supprime += $taille } catch { }
            }
    }
    Add-Resultat 'Disques' 'Fichiers temporaires' 'CORRIGE' "$([math]::Round($supprime / 1MB)) Mo libérés"
}

if (Confirm-Action "Vider la corbeille ?") {
    Clear-RecycleBin -Force -ErrorAction SilentlyContinue
    Add-Resultat 'Disques' 'Corbeille' 'CORRIGE' 'vidée'
}

$libre = Get-EspaceLibre
if ($null -ne $libre) {
    $total  = [math]::Round((Get-Volume -DriveLetter $env:SystemDrive.TrimEnd(':')).Size / 1GB, 1)
    $pct    = [math]::Round($libre / $total * 100)
    $statut = if ($pct -lt 10) { 'CRITIQUE' } elseif ($pct -lt 20) { 'ATTENTION' } else { 'OK' }
    Add-Resultat 'Disques' "Espace libre $env:SystemDrive" $statut "$libre Go libres sur $total Go ($pct %)"
}

# =============================================================================
# 7. INTÉGRITÉ DU SYSTÈME
# =============================================================================
Write-Section 'Intégrité du système'
$crashs = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 41, 1001; StartTime = (Get-Date).AddDays(-7) } -ErrorAction SilentlyContinue)
$critiques = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Level = 1, 2; StartTime = (Get-Date).AddDays(-1) } -ErrorAction SilentlyContinue)

Add-Resultat 'Système' 'Plantages / arrêts brutaux (7 j)' $(if ($crashs.Count -eq 0) { 'OK' } else { 'ATTENTION' }) "$($crashs.Count)"

if ($critiques.Count -gt 0) {
    $top = $critiques | Group-Object ProviderName | Sort-Object Count -Descending | Select-Object -First 3 |
        ForEach-Object { "$($_.Name) ($($_.Count))" }
    Add-Resultat 'Système' 'Erreurs système (24 h)' $(if ($critiques.Count -gt 20) { 'ATTENTION' } else { 'INFO' }) "$($critiques.Count) - sources principales : $($top -join ', ')"
} else {
    Add-Resultat 'Système' 'Erreurs système (24 h)' 'OK' 'aucune'
}

if (($crashs.Count -gt 0 -or $critiques.Count -gt 20) -and
    (Confirm-Action "Lancer la réparation des fichiers système (DISM + SFC, 15-30 min) ?")) {
    New-PointDeRestauration
    Write-Host "  DISM /RestoreHealth..." -ForegroundColor Gray
    & DISM.exe /Online /Cleanup-Image /RestoreHealth | Out-Null
    Write-Host "  SFC /scannow..." -ForegroundColor Gray
    & sfc.exe /scannow | Out-Null
    Add-Resultat 'Système' 'Réparation DISM + SFC' 'CORRIGE' "terminée, détail dans $env:SystemRoot\Logs\CBS\CBS.log"
} elseif ($crashs.Count -gt 0 -or $critiques.Count -gt 20) {
    Add-Resultat 'Système' 'Réparation conseillée' 'ATTENTION' 'relance AgentPC en mode interactif pour lancer DISM + SFC'
}

# Mémoire et processeur
$os = Get-CimInstance Win32_OperatingSystem
$ramUtilisee = [math]::Round((1 - $os.FreePhysicalMemory / $os.TotalVisibleMemorySize) * 100)
Add-Resultat 'Système' 'Mémoire utilisée' $(if ($ramUtilisee -gt 90) { 'ATTENTION' } else { 'OK' }) "$ramUtilisee %"

$gourmands = Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 5 |
    ForEach-Object { "$($_.ProcessName) ($([math]::Round($_.WorkingSet64 / 1MB)) Mo)" }
Add-Resultat 'Système' 'Processus les plus gourmands' 'INFO' ($gourmands -join ', ')

$depuis = (Get-Date) - $os.LastBootUpTime
if ($depuis.TotalDays -gt 14) {
    Add-Resultat 'Système' 'Dernier redémarrage' 'ATTENTION' "il y a $([math]::Floor($depuis.TotalDays)) jours - un redémarrage règle souvent bien des lenteurs"
}

# =============================================================================
# 8. PROGRAMMES AU DÉMARRAGE ET TÂCHES SUSPECTES
# =============================================================================
Write-Section 'Programmes au démarrage'
$demarrage = Get-CimInstance Win32_StartupCommand -ErrorAction SilentlyContinue
foreach ($p in $demarrage) {
    $chemin = $p.Command -replace '^"([^"]+)".*$', '$1' -replace '^(\S+\.exe).*$', '$1'
    $chemin = [Environment]::ExpandEnvironmentVariables($chemin)
    $signature = if (Test-Path $chemin) { (Get-AuthenticodeSignature $chemin -ErrorAction SilentlyContinue).Status } else { 'Introuvable' }
    $suspect = $signature -ne 'Valid' -or $chemin -match '\\(Temp|AppData\\Roaming)\\'
    Add-Resultat 'Démarrage' $p.Name $(if ($suspect) { 'ATTENTION' } else { 'OK' }) "signature : $signature - $chemin"
}

$tachesSuspectes = Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {
    $_.State -ne 'Disabled' -and $_.TaskPath -notlike '\Microsoft\*' -and
    ($_.Actions.Execute -match '(\\Temp\\|\\AppData\\|powershell.*-enc|mshta|wscript|cscript)')
}
foreach ($t in $tachesSuspectes) {
    Add-Resultat 'Démarrage' "Tâche planifiée $($t.TaskName)" 'ATTENTION' "lance : $($t.Actions.Execute) $($t.Actions.Arguments)"
}

# =============================================================================
# 9. RÉSEAU
# =============================================================================
Write-Section 'Réseau'
$internet = Test-Connection -ComputerName 1.1.1.1 -Count 2 -Quiet -ErrorAction SilentlyContinue
Add-Resultat 'Réseau' 'Accès Internet' $(if ($internet) { 'OK' } else { 'CRITIQUE' })

if ($internet) {
    $dnsOk = $false
    try { [void][System.Net.Dns]::GetHostEntry('www.microsoft.com'); $dnsOk = $true } catch { }
    if (-not $dnsOk -and (Test-PeutCorriger)) {
        Clear-DnsClientCache
        try { [void][System.Net.Dns]::GetHostEntry('www.microsoft.com'); $dnsOk = $true } catch { }
        Add-Resultat 'Réseau' 'Résolution DNS' $(if ($dnsOk) { 'CORRIGE' } else { 'CRITIQUE' }) 'cache DNS vidé'
    } else {
        Add-Resultat 'Réseau' 'Résolution DNS' $(if ($dnsOk) { 'OK' } else { 'CRITIQUE' })
    }
}

$portsSensibles = @{ 21 = 'FTP'; 23 = 'Telnet'; 445 = 'Partage SMB'; 3389 = 'Bureau à distance'; 5900 = 'VNC' }
$ecoute = Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
    Where-Object { $_.LocalAddress -notin @('127.0.0.1', '::1') }
foreach ($port in $portsSensibles.Keys) {
    $c = $ecoute | Where-Object LocalPort -eq $port | Select-Object -First 1
    if ($c) {
        $proc = (Get-Process -Id $c.OwningProcess -ErrorAction SilentlyContinue).ProcessName
        Add-Resultat 'Réseau' "Port $port ouvert ($($portsSensibles[$port]))" 'ATTENTION' "processus : $proc"
    }
}
$autres = $ecoute | Where-Object { $_.LocalPort -lt 49152 -and $_.LocalPort -notin $portsSensibles.Keys } |
    Select-Object -Unique LocalPort, OwningProcess
$listePorts = $autres | ForEach-Object { "$($_.LocalPort) ($((Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue).ProcessName))" }
if ($listePorts) { Add-Resultat 'Réseau' 'Autres ports en écoute' 'INFO' ($listePorts -join ', ') }

# =============================================================================
# RAPPORT
# =============================================================================
Write-Section 'Rapport'

$compte = $Resultats | Group-Object Statut -AsHashTable -AsString
function Get-Nb([string]$s) { if ($compte -and $compte.ContainsKey($s)) { $compte[$s].Count } else { 0 } }
$nbCritique = Get-Nb 'CRITIQUE'; $nbAttention = Get-Nb 'ATTENTION'
$nbCorrige  = Get-Nb 'CORRIGE';  $nbOk        = Get-Nb 'OK'
$score = [math]::Max(0, 100 - 15 * $nbCritique - 4 * $nbAttention)

function ConvertTo-HtmlTexte([string]$t) { [System.Net.WebUtility]::HtmlEncode($t) }

$lignes = ($Resultats | ForEach-Object {
    "<tr class='$($_.Statut)'><td>$(ConvertTo-HtmlTexte $_.Categorie)</td><td>$(ConvertTo-HtmlTexte $_.Element)</td>" +
    "<td><span class='badge'>$($_.Statut)</span></td><td>$(ConvertTo-HtmlTexte $_.Detail)</td></tr>"
}) -join "`n"

$html = @"
<!doctype html>
<html lang="fr"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>AgentPC - $env:COMPUTERNAME</title>
<style>
  :root { --fond:#f6f7f9; --carte:#fff; --texte:#1d2330; --doux:#667085; --ligne:#e4e7ec; }
  @media (prefers-color-scheme: dark) { :root { --fond:#12151b; --carte:#1b1f27; --texte:#e7eaf0; --doux:#98a2b3; --ligne:#2b313c; } }
  body { margin:0; padding:24px 16px; background:var(--fond); color:var(--texte); font:15px/1.5 "Segoe UI", system-ui, sans-serif; }
  main { max-width:1100px; margin:auto; }
  h1 { margin:0 0 4px; font-size:24px; } p.sous { margin:0 0 20px; color:var(--doux); }
  .resume { display:grid; grid-template-columns:repeat(auto-fit,minmax(150px,1fr)); gap:12px; margin-bottom:20px; }
  .tuile { background:var(--carte); border:1px solid var(--ligne); border-radius:10px; padding:14px; }
  .tuile b { display:block; font-size:28px; } .tuile span { color:var(--doux); font-size:13px; }
  table { width:100%; border-collapse:collapse; background:var(--carte); border:1px solid var(--ligne); border-radius:10px; overflow:hidden; }
  th, td { text-align:left; padding:8px 10px; border-bottom:1px solid var(--ligne); vertical-align:top; }
  th { font-size:12px; text-transform:uppercase; color:var(--doux); }
  .badge { font-size:12px; font-weight:600; padding:2px 8px; border-radius:99px; white-space:nowrap; }
  .OK .badge { background:#d1fadf; color:#05603a; } .CORRIGE .badge { background:#d1e9ff; color:#1849a9; }
  .ATTENTION .badge { background:#fef0c7; color:#93370d; } .CRITIQUE .badge { background:#fee4e2; color:#b42318; }
  .INFO .badge { background:#eaecf0; color:#344054; }
  .tableau { overflow-x:auto; }
</style></head><body><main>
<h1>Rapport AgentPC - $env:COMPUTERNAME</h1>
<p class="sous">$(Get-Date -Format 'dddd dd MMMM yyyy, HH:mm') · mode $mode</p>
<div class="resume">
  <div class="tuile"><b>$score/100</b><span>Score de santé</span></div>
  <div class="tuile"><b>$nbCritique</b><span>Critiques</span></div>
  <div class="tuile"><b>$nbAttention</b><span>À surveiller</span></div>
  <div class="tuile"><b>$nbCorrige</b><span>Corrigés automatiquement</span></div>
  <div class="tuile"><b>$nbOk</b><span>Contrôles OK</span></div>
</div>
<div class="tableau"><table>
<thead><tr><th>Catégorie</th><th>Élément</th><th>Statut</th><th>Détail</th></tr></thead>
<tbody>
$lignes
</tbody></table></div>
</main></body></html>
"@
$html | Out-File -FilePath $RapportHtml -Encoding UTF8
Copy-Item $RapportHtml (Join-Path $Rapports 'dernier_rapport.html') -Force

Write-Host ""
Write-Host ("  Score : {0}/100 - {1} critique(s), {2} à surveiller, {3} corrigé(s)" -f $score, $nbCritique, $nbAttention, $nbCorrige) -ForegroundColor White
Write-Host "  Rapport : $RapportHtml" -ForegroundColor White
Write-Journal "Fin - score $score"

# Notification Windows en mode automatique quand il y a quelque chose à voir
if ($Auto -and ($nbCritique -gt 0 -or $nbAttention -gt 0)) {
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $bulle = New-Object System.Windows.Forms.NotifyIcon
        $bulle.Icon = [System.Drawing.SystemIcons]::Shield
        $bulle.Visible = $true
        $bulle.ShowBalloonTip(15000, 'AgentPC',
            "$nbCritique problème(s) critique(s), $nbAttention à surveiller. Rapport : $RapportHtml",
            [System.Windows.Forms.ToolTipIcon]::Warning)
        Start-Sleep -Seconds 16
        $bulle.Dispose()
    } catch { }
}

if (-not $Auto) {
    Start-Process $RapportHtml
    Read-Host "`n  Appuie sur Entrée pour fermer"
}
