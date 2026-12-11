# AgentPC : maintenance et sécurité automatiques pour Windows, macOS et Linux

Un agent qui **analyse** ton ordinateur, **corrige seul** ce qui est sans risque,
te **demande** avant le reste, et écrit un **rapport HTML** (et JSON) à chaque passage.

| Système | Script | Versions prises en charge |
|---|---|---|
| Windows | `AgentPC.ps1` | Windows 10 et 11, Server 2012 et plus récents. Windows 8.1 fonctionne mais est signalé comme obsolète. Windows 7 est refusé (plus de correctifs de sécurité). Windows PowerShell 5.1 ou PowerShell 7. |
| macOS | `agentpc.sh` | macOS 11 Big Sur et plus récents, Intel et Apple Silicon |
| Linux | `agentpc.sh` | Debian, Ubuntu, Mint, Fedora, RHEL, Rocky, Alma, openSUSE, Arch, Manjaro. Avec ou sans systemd. |

## Installation

### Windows
1. Télécharge le dossier `agent-pc` (*Code → Download ZIP* sur GitHub, puis extrais-le).
2. Clic droit sur chaque fichier `.ps1` → *Propriétés* → coche **Débloquer** si la case existe.
3. Double-clique sur **`INSTALLER.bat`** et accepte la demande d'administrateur.

### macOS et Linux
```bash
cd agent-pc
sudo ./installer.sh          # passage tous les jours à 12:30
sudo ./installer.sh 08:15    # ou à l'heure de ton choix
```

L'agent passe **tous les jours** (ou au démarrage ou au réveil suivant si l'ordinateur
était éteint). Sous Windows, un raccourci **AgentPC** est aussi posé sur le Bureau.

## Utilisation manuelle

| | Windows (PowerShell admin, `C:\ProgramData\AgentPC`) | macOS / Linux |
|---|---|---|
| Interactif (questions o/N) | `.\AgentPC.ps1` | `sudo agentpc` |
| Rapport sans rien modifier | `.\AgentPC.ps1 -AnalyseSeule` | `sudo agentpc --analyse-seule` |
| Analyses longues en plus | `.\AgentPC.ps1 -Profond` | `sudo agentpc --profond` |

## Ce qu'il fait

**Colonne « Corrige seul »** : ces corrections s'appliquent aussi lors du passage automatique.
**Colonne « Demande d'abord »** : ces corrections ne s'appliquent qu'en mode interactif, après ta confirmation. En passage automatique, elles sont seulement listées dans le rapport, avec une notification.

| Domaine | Windows | macOS | Linux | Corrige seul | Demande d'abord |
|---|---|---|---|---|---|
| Version du système | fin de support (Windows 10 depuis le 14/10/2025) | versions sans correctifs | distribution plus supportée (Ubuntu) | — | — |
| Mises à jour | Windows Update | softwareupdate | apt, dnf, yum, zypper, pacman | réactive les mises à jour de sécurité automatiques (macOS) ; répare les paquets à moitié installés (Debian/Ubuntu) | installer les mises à jour ; réinitialiser Windows Update s'il est bloqué |
| Antivirus | Defender, ou antivirus tiers détecté | XProtect | ClamAV et rkhunter s'ils sont installés | réactive Defender, met à jour, analyse, supprime les menaces | analyse hors ligne Defender (rootkits) |
| Pare-feu | 3 profils, ou pare-feu tiers | pare-feu applicatif | ufw, firewalld, nftables, iptables | réactive (Windows, macOS) | activer ufw ou firewalld (SSH reste autorisé) |
| Verrous de sécurité | UAC, SMBv1, protection anti-falsification, BitLocker, Secure Boot, RDP | Gatekeeper, SIP, FileVault, SSH, partage d'écran | SELinux, AppArmor, configuration SSH | désactive le compte Invité | réactiver l'UAC ou Gatekeeper, couper SMBv1 |
| Comptes | invité, administrateurs, sans mot de passe | invité | 2e compte root (UID 0), sans mot de passe | verrouille les comptes sans mot de passe (Linux) | — |
| Disques | SMART, volume « sale », espace libre | SMART, vérification du volume (`--profond`) | SMART (smartmontools), erreurs d'entrée/sortie, partition en lecture seule | nettoie les temporaires, le cache des paquets, les journaux trop gros | vider la corbeille |
| Système | plantages, erreurs, pilotes en erreur, mémoire | kernel panics, plantages, mémoire, Time Machine | services en échec, manque de mémoire (OOM), température | — | réparer avec DISM + SFC ; relancer les services en échec |
| Démarrage | programmes non signés, tâches suspectes | LaunchAgents/Daemons non signés ou orphelins, profils de configuration | services ajoutés à la main, cron qui télécharge du code, `ld.so.preload` | — | (signalé dans le rapport) |
| Réseau | Internet, DNS, fichier hosts, proxy, ports sensibles | idem | idem | vide le cache DNS | réinitialiser la pile réseau |

Avant la première modification, la version Windows **crée un point de restauration**.

## Rapports

- Windows : `C:\ProgramData\AgentPC\Rapports\dernier_rapport.html`
- macOS : `/Library/Logs/AgentPC/rapports/dernier_rapport.html`
- Linux : `/var/log/agentpc/rapports/dernier_rapport.html`

Chaque rapport donne un score sur 100 et le détail de chaque contrôle.
`dernier_rapport.json` contient la même chose, au même format sur les trois systèmes,
pour l'exploiter dans un tableau de bord ou un script. Les rapports de plus de 30 jours
sont supprimés automatiquement.

## Désinstaller

- Windows : `Desinstaller.ps1` (clic droit → *Exécuter avec PowerShell*)
- macOS / Linux : `sudo ./desinstaller.sh`

## Ce qu'AgentPC ne sait pas réparer, et quoi faire à la place

Aucun outil ne « répare tout ». Voici les limites connues, avec la marche à suivre pour chacune.

| Limite | Pourquoi | Quoi faire |
|---|---|---|
| **Panne matérielle** (disque qui meurt, RAM défectueuse, surchauffe) | Un logiciel ne remplace pas une pièce | AgentPC te prévient (SMART, erreurs d'entrée/sortie, plantages, température). Sauvegarde tout de suite. Teste la RAM avec `mdsched.exe` (Windows), Apple Diagnostics (touche D au démarrage) ou memtest86+ (Linux). Remplace la pièce. |
| **Logiciel malveillant installé en profondeur** (rootkit, cheval de Troie) | L'antivirus intégré ne voit pas tout, et un système compromis peut mentir à un script | Lance `-Profond` (analyse hors ligne Defender) ou `--profond` (ClamAV, rkhunter). En cas de doute sérieux : sauvegarde tes documents seulement (pas les programmes), réinstalle le système, puis change tous tes mots de passe depuis un autre appareil. |
| **Pas de sauvegarde** | AgentPC vérifie Time Machine sur Mac, mais ne sauvegarde rien lui-même | Windows : Historique des fichiers ou OneDrive. macOS : Time Machine. Linux : Déjà Dup ou Timeshift. Règle 3-2-1 : 3 copies, 2 supports, 1 hors de chez toi. |
| **Pilotes manquants ou défectueux** | Les pilotes viennent du fabricant | AgentPC liste les périphériques en erreur (Windows). Télécharge le pilote sur le site du fabricant, ou passe par Windows Update > Options avancées > Mises à jour facultatives. |
| **Lenteurs dues aux programmes eux-mêmes** | AgentPC montre les processus gourmands mais ne désinstalle rien | Désinstalle ce que tu n'utilises pas. Désactive les programmes au démarrage (Gestionnaire des tâches > Démarrage, ou Réglages > Général > Ouverture sur Mac). Ajoute de la RAM, ou passe à un SSD si le disque est mécanique. |
| **Mot de passe oublié, compte bloqué** | Volontairement hors de portée : sinon un pirate pourrait s'en servir | Windows : réinitialisation via le compte Microsoft. Mac : mode Récupération. Linux : mode recovery de GRUB. |
| **Ordinateur qui ne démarre plus** | AgentPC tourne dans le système : si le système ne démarre pas, il ne tourne pas | Windows : Réparation du démarrage, ou une clé d'installation > Réparer. Mac : mode Récupération > Utilitaire de disque > S.O.S. Linux : clé live, puis `fsck` et `chroot` pour réparer GRUB. |
| **SIP, Gatekeeper ou FileVault désactivés sur Mac** | macOS interdit qu'un script les réactive (sauf Gatekeeper) | Mode Récupération > Terminal : `csrutil enable`. FileVault : Réglages > Confidentialité et sécurité. |
| **Protection contre les falsifications de Defender** | Windows interdit volontairement aux scripts de la toucher | Sécurité Windows > Protection contre les virus et menaces > Gérer les paramètres. |
| **Fausses alertes** | Un programme « non signé » ou un port ouvert n'est pas forcément dangereux | Vérifie le nom avant de supprimer quoi que ce soit. En cas de doute, cherche le nom exact du fichier sur Internet ou envoie-le sur virustotal.com. |
| **Testé en conditions réelles** | La version Linux a été exécutée sur Ubuntu 24.04. La syntaxe des versions Windows et macOS est vérifiée, mais elles n'ont pas encore tourné sur une vraie machine dans cette version. | Lance d'abord `-AnalyseSeule` ou `--analyse-seule` sur ton ordinateur, et signale tout résultat bizarre dans une *issue* GitHub. |
