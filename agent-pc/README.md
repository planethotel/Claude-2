# AgentPC — maintenance et sécurité automatiques pour Windows 10/11

Un agent qui **analyse** ton PC, **corrige seul** ce qui est sans risque,
te **demande** avant le reste, et écrit un **rapport HTML** à chaque passage.

## Installation (2 minutes)

1. Télécharge le dossier `agent-pc` sur ton PC (bouton *Code → Download ZIP* sur GitHub, puis extrais-le).
2. Clic droit sur chaque fichier `.ps1` → *Propriétés* → coche **Débloquer** si la case existe.
3. Double-clique sur **`INSTALLER.bat`** et accepte la demande d'administrateur.

C'est tout : l'agent passe **tous les jours à 12 h 30** (ou au démarrage suivant
si le PC était éteint), et un raccourci **AgentPC** est posé sur le Bureau.

## Ce qu'il fait

| Domaine | Analyse | Corrige seul | Demande d'abord |
|---|---|---|---|
| Antivirus Defender | temps réel, signatures, menaces 30 j | réactive, met à jour, analyse rapide, supprime les menaces actives | — |
| Pare-feu | 3 profils | réactive | — |
| Services de sécurité | Defender, pare-feu, Update, Centre de sécurité | redémarre | — |
| Windows Update | mises à jour en attente, redémarrage requis | — | installer les mises à jour |
| Réglages de sécurité | UAC, SMBv1, compte Invité, admins, comptes sans mot de passe, Bureau à distance, BitLocker, Secure Boot | désactive le compte Invité | réactiver l'UAC, couper SMBv1 |
| Disques | santé SMART, espace libre | nettoie les fichiers temporaires > 7 jours | vider la corbeille |
| Système | plantages, erreurs, mémoire, processus gourmands | — | réparer avec DISM + SFC |
| Démarrage | programmes non signés ou lancés depuis Temp/AppData, tâches planifiées suspectes | — | (signalé dans le rapport) |
| Réseau | Internet, DNS, ports sensibles ouverts | vide le cache DNS si besoin | — |

Avant la première modification, l'agent **crée un point de restauration**
Windows : tu peux toujours revenir en arrière.

En passage automatique, il **n'applique jamais** les corrections de la colonne
« Demande d'abord » ; il les liste dans le rapport et affiche une notification
s'il y a quelque chose à voir.

## Utilisation manuelle

- Double-clic sur le raccourci **AgentPC** du Bureau : analyse interactive, questions o/N.
- Dans PowerShell (dossier `C:\ProgramData\AgentPC`) :

```powershell
.\AgentPC.ps1                 # interactif
.\AgentPC.ps1 -AnalyseSeule   # rapport sans rien modifier
.\AgentPC.ps1 -Profond        # analyse antivirus complète (longue)
```

## Rapports

`C:\ProgramData\AgentPC\Rapports\dernier_rapport.html` — score sur 100,
compteurs, et le détail de chaque contrôle. Les rapports de plus de 30 jours
sont supprimés automatiquement.

## Désinstaller

Lance `Desinstaller.ps1` (clic droit → *Exécuter avec PowerShell*).

## Limites honnêtes

- Il ne remplace pas un antivirus : il s'appuie sur Microsoft Defender. Si tu as
  un antivirus tiers, la partie Defender sera indiquée comme indisponible.
- Il ne peut pas réparer une panne matérielle : il te prévient (disque en
  mauvaise santé, plantages) pour que tu sauvegardes tes données à temps.
- Un programme « non signé » au démarrage n'est pas forcément malveillant :
  vérifie le nom avant de le supprimer.
