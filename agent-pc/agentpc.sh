#!/usr/bin/env bash
# AgentPC - agent de maintenance et de sécurité pour macOS et Linux.
# Même principe que AgentPC.ps1 (Windows) : il analyse, corrige seul ce qui est
# sans risque, demande avant le reste, et écrit un rapport HTML + JSON.
#
# Compatible bash 3.2 (celui de macOS) : pas de tableaux associatifs ni de mapfile.
#
# Usage :
#   sudo ./agentpc.sh                  analyse interactive, questions o/N
#   sudo ./agentpc.sh --analyse-seule  rapport sans rien modifier
#   sudo ./agentpc.sh --auto           mode silencieux (tâche planifiée) : corrections sûres seulement
#   sudo ./agentpc.sh --profond        ajoute les analyses longues (antivirus, vérification du disque)

set -u
export LC_ALL=C LANG=C   # sorties des commandes en anglais, faciles à lire par le script
PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/homebrew/bin:$PATH"

AUTO=0; ANALYSE_SEULE=0; PROFOND=0
for arg in "$@"; do
    case "$arg" in
        --auto) AUTO=1 ;;
        --analyse-seule) ANALYSE_SEULE=1 ;;
        --profond) PROFOND=1 ;;
        -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
        *) echo "Option inconnue : $arg (voir --help)"; exit 2 ;;
    esac
done

# --- Système et droits ----------------------------------------------------------
case "$(uname -s)" in
    Darwin) OS=macos ;;
    Linux)  OS=linux ;;
    *) echo "Système non pris en charge : $(uname -s). Sous Windows, utilise AgentPC.ps1."; exit 2 ;;
esac

if [ "$(id -u)" -ne 0 ]; then
    if [ "$AUTO" -eq 1 ]; then echo "AgentPC doit être lancé en root." >&2; exit 1; fi
    echo "Relance avec sudo (mot de passe administrateur)..."
    exec sudo "$0" "$@"
fi

# Utilisateur « humain » (pour les notifications, la corbeille, ouvrir le rapport)
UTILISATEUR="${SUDO_USER:-}"
if [ -z "$UTILISATEUR" ] || [ "$UTILISATEUR" = root ]; then
    if [ "$OS" = macos ]; then
        UTILISATEUR=$(stat -f %Su /dev/console 2>/dev/null)
    else
        UTILISATEUR=$(who 2>/dev/null | awk '$2 ~ /^(:|tty[0-9]|seat)/ {print $1; exit}')
    fi
fi
[ "$UTILISATEUR" = root ] && UTILISATEUR=""

# --- Dossiers ------------------------------------------------------------------------
if [ "$OS" = macos ]; then RACINE="/Library/Logs/AgentPC"; else RACINE="/var/log/agentpc"; fi
RAPPORTS="$RACINE/rapports"
mkdir -p "$RAPPORTS"; chmod 755 "$RACINE" "$RAPPORTS"
HORODATAGE=$(date +%Y-%m-%d_%H-%M)
JOURNAL="$RACINE/agent_$HORODATAGE.log"
RAPPORT_HTML="$RAPPORTS/rapport_$HORODATAGE.html"
RESULTATS="$(mktemp "${TMPDIR:-/tmp}/agentpc.XXXXXX")"
trap 'rm -f "$RESULTATS"' EXIT
find "$RACINE" "$RAPPORTS" -maxdepth 1 -type f -mtime +30 -exec rm -f {} + 2>/dev/null

if [ "$ANALYSE_SEULE" -eq 1 ]; then MODE="analyse seule"; elif [ "$AUTO" -eq 1 ]; then MODE="automatique"; else MODE="interactif"; fi

# --- Outils -------------------------------------------------------------------------
if [ -t 1 ]; then
    C_OK=$'\033[32m'; C_CORRIGE=$'\033[36m'; C_ATTENTION=$'\033[33m'; C_CRITIQUE=$'\033[31m'
    C_INFO=$'\033[90m'; C_TITRE=$'\033[35m'; C_FIN=$'\033[0m'
else
    C_OK=""; C_CORRIGE=""; C_ATTENTION=""; C_CRITIQUE=""; C_INFO=""; C_TITRE=""; C_FIN=""
fi

journal() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$1" >> "$JOURNAL"; }

# resultat CATEGORIE ELEMENT STATUT [DETAIL]   (STATUT : OK CORRIGE ATTENTION CRITIQUE INFO)
resultat() {
    local cat="$1" elem="$2" statut="$3" detail="${4:-}" couleur
    case "$statut" in
        OK) couleur=$C_OK ;; CORRIGE) couleur=$C_CORRIGE ;; ATTENTION) couleur=$C_ATTENTION ;;
        CRITIQUE) couleur=$C_CRITIQUE ;; *) couleur=$C_INFO ;;
    esac
    printf '%s  [%-9s] %s%s%s\n' "$couleur" "$statut" "$elem" "${detail:+ - $detail}" "$C_FIN"
    # Séparateur : caractère de contrôle US (0x1f), absent des textes affichés
    printf '%s\037%s\037%s\037%s\n' "$cat" "$elem" "$statut" "$(printf '%s' "$detail" | tr '\n\037' '  ')" >> "$RESULTATS"
    journal "$statut | $cat | $elem | $detail"
}

section() { printf '\n%s== %s ==%s\n' "$C_TITRE" "$1" "$C_FIN"; journal "== $1 =="; }

existe() { command -v "$1" >/dev/null 2>&1; }

peut_corriger() { [ "$ANALYSE_SEULE" -eq 0 ]; }

# Corrections sensibles : uniquement en interactif, après confirmation
demander() {
    [ "$ANALYSE_SEULE" -eq 1 ] && return 1
    [ "$AUTO" -eq 1 ] && return 1
    local rep
    printf '  ? %s (o/N) ' "$1"
    { read -r rep </dev/tty; } 2>/dev/null || return 1
    case "$rep" in o|O|oui|OUI|y|Y|yes) return 0 ;; *) return 1 ;; esac
}

# Lance une commande en tant qu'utilisateur connecté (notifications, corbeille...)
en_utilisateur() {
    [ -n "$UTILISATEUR" ] || return 1
    if [ "$OS" = macos ]; then
        launchctl asuser "$(id -u "$UTILISATEUR")" sudo -u "$UTILISATEUR" "$@"
    else
        local uid; uid=$(id -u "$UTILISATEUR")
        sudo -u "$UTILISATEUR" DISPLAY="${DISPLAY:-:0}" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" XDG_RUNTIME_DIR="/run/user/$uid" "$@"
    fi
}

# Taille d'un dossier en Mo
taille_mo() { du -sk "$1" 2>/dev/null | awk '{print int($1/1024)}'; }

printf '\n  AgentPC - analyse du %s\n  Système : %s - mode : %s\n' "$(date '+%d/%m/%Y %H:%M')" "$OS" "$MODE"
journal "Démarrage AgentPC ($OS), mode $MODE"

# =====================================================================================
# 0. VERSION DU SYSTÈME
# =====================================================================================
section "Version du système"
if [ "$OS" = macos ]; then
    VERSION=$(sw_vers -productVersion); MAJEURE=${VERSION%%.*}
    # Apple ne corrige en pratique que les 3 dernières versions majeures
    if [ "$MAJEURE" -ge 14 ]; then
        resultat Système Version OK "macOS $VERSION"
    elif [ "$MAJEURE" -ge 13 ]; then
        resultat Système Version ATTENTION "macOS $VERSION - bientôt sans correctifs de sécurité : mets à jour via Réglages > Général > Mise à jour"
    else
        resultat Système Version CRITIQUE "macOS $VERSION - ne reçoit plus de correctifs de sécurité. Si le Mac est trop ancien, OpenCore Legacy Patcher peut installer une version récente"
    fi
else
    DISTRIB="Linux"
    # shellcheck disable=SC1091
    [ -r /etc/os-release ] && DISTRIB=$(. /etc/os-release; echo "${PRETTY_NAME:-$NAME}")
    resultat Système Version INFO "$DISTRIB, noyau $(uname -r)"
    # Ubuntu / Debian : fin de vie connue localement
    if existe ubuntu-distro-info && [ -r /etc/os-release ]; then
        CODENOM=$(. /etc/os-release; echo "${VERSION_CODENAME:-}")
        if [ -n "$CODENOM" ] && ! ubuntu-distro-info --supported 2>/dev/null | grep -qx "$CODENOM" \
           && ! ubuntu-distro-info --supported-esm 2>/dev/null | grep -qx "$CODENOM"; then
            resultat Système "Support de la distribution" CRITIQUE "$CODENOM n'est plus supportée : passe à une version LTS récente (do-release-upgrade)"
        fi
    fi
fi

# =====================================================================================
# 1. MISES À JOUR
# =====================================================================================
section "Mises à jour"
if [ "$OS" = macos ]; then
    printf '  Recherche des mises à jour, patiente...\n'
    LISTE_MAJ=$(softwareupdate -l 2>&1)
    NB_MAJ=$(printf '%s\n' "$LISTE_MAJ" | grep -c '^\* Label:')
    if [ "$NB_MAJ" -eq 0 ]; then
        resultat "Mises à jour" "macOS et logiciels Apple" OK "à jour"
    else
        resultat "Mises à jour" "macOS et logiciels Apple" CRITIQUE "$NB_MAJ en attente : $(printf '%s\n' "$LISTE_MAJ" | sed -n 's/^\* Label: //p' | head -3 | tr '\n' ',' | sed 's/,$//')"
        if demander "Installer les $NB_MAJ mises à jour maintenant (redémarrage possible) ?"; then
            softwareupdate -ia --agree-to-license >> "$JOURNAL" 2>&1
            resultat "Mises à jour" Installation CORRIGE "terminée - redémarre si macOS le demande"
        fi
    fi
    AUTO_CHECK=$(defaults read /Library/Preferences/com.apple.SoftwareUpdate AutomaticCheckEnabled 2>/dev/null)
    CRITICAL=$(defaults read /Library/Preferences/com.apple.SoftwareUpdate CriticalUpdateInstall 2>/dev/null)
    if [ "$AUTO_CHECK" = 0 ] || [ "$CRITICAL" = 0 ]; then
        if peut_corriger; then
            defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticCheckEnabled -bool true
            defaults write /Library/Preferences/com.apple.SoftwareUpdate CriticalUpdateInstall -bool true
            resultat "Mises à jour" "Mises à jour de sécurité automatiques" CORRIGE "réactivées"
        else
            resultat "Mises à jour" "Mises à jour de sécurité automatiques" ATTENTION "désactivées"
        fi
    else
        resultat "Mises à jour" "Mises à jour de sécurité automatiques" OK "actives"
    fi
else
    GESTIONNAIRE=""
    for g in apt-get dnf yum zypper pacman; do existe "$g" && { GESTIONNAIRE=$g; break; }; done
    NB_MAJ=""; CMD_MAJ=""
    case "$GESTIONNAIRE" in
        apt-get)
            printf '  Actualisation de la liste des paquets...\n'
            apt-get update -qq >> "$JOURNAL" 2>&1
            NB_MAJ=$(apt-get -s -o Debug::NoLocking=1 dist-upgrade 2>/dev/null | grep -c '^Inst ')
            NB_SECU=$(apt-get -s -o Debug::NoLocking=1 dist-upgrade 2>/dev/null | grep '^Inst ' | grep -ci 'securi')
            CMD_MAJ="DEBIAN_FRONTEND=noninteractive apt-get -y dist-upgrade"
            # Paquets cassés (installation interrompue) : réparation sûre
            if ! dpkg --audit >/dev/null 2>&1 || [ -n "$(dpkg --audit 2>/dev/null)" ]; then
                if peut_corriger; then
                    DEBIAN_FRONTEND=noninteractive dpkg --configure -a >> "$JOURNAL" 2>&1
                    DEBIAN_FRONTEND=noninteractive apt-get -f -y install >> "$JOURNAL" 2>&1
                    resultat Paquets "Installation interrompue" CORRIGE "dpkg --configure -a et apt-get -f install lancés"
                else
                    resultat Paquets "Installation interrompue" ATTENTION "paquets à moitié installés"
                fi
            fi ;;
        dnf|yum)
            $GESTIONNAIRE -q check-update >/dev/null 2>&1; code=$?
            if [ $code -eq 100 ]; then NB_MAJ=$($GESTIONNAIRE -q check-update 2>/dev/null | grep -c '^[[:alnum:]]'); else NB_MAJ=0; fi
            NB_SECU=$($GESTIONNAIRE -q updateinfo list --security 2>/dev/null | grep -c .)
            CMD_MAJ="$GESTIONNAIRE -y upgrade" ;;
        zypper)
            NB_MAJ=$(zypper -q lu 2>/dev/null | grep -c '^v ')
            NB_SECU=$(zypper -q lp --category security 2>/dev/null | grep -c '^[^-+].*|')
            CMD_MAJ="zypper -n update" ;;
        pacman)
            if existe checkupdates; then NB_MAJ=$(checkupdates 2>/dev/null | grep -c .); else NB_MAJ=""; fi
            NB_SECU=0
            CMD_MAJ="pacman -Syu --noconfirm" ;;
    esac
    if [ -z "$GESTIONNAIRE" ]; then
        resultat "Mises à jour" Paquets INFO "gestionnaire de paquets non reconnu"
    elif [ -z "$NB_MAJ" ]; then
        resultat "Mises à jour" Paquets INFO "installe pacman-contrib (checkupdates) pour compter les mises à jour"
    elif [ "$NB_MAJ" -eq 0 ]; then
        resultat "Mises à jour" Paquets OK "système à jour"
    else
        if [ "${NB_SECU:-0}" -gt 0 ]; then st=CRITIQUE; else st=ATTENTION; fi
        resultat "Mises à jour" Paquets "$st" "$NB_MAJ en attente dont ${NB_SECU:-0} de sécurité"
        if demander "Installer les $NB_MAJ mises à jour maintenant ?"; then
            sh -c "$CMD_MAJ" >> "$JOURNAL" 2>&1 \
                && resultat "Mises à jour" Installation CORRIGE "terminée" \
                || resultat "Mises à jour" Installation ATTENTION "erreurs : voir $JOURNAL"
        fi
    fi
    if [ -f /var/run/reboot-required ]; then
        resultat "Mises à jour" Redémarrage ATTENTION "un redémarrage est nécessaire pour finir des mises à jour (nouveau noyau)"
    elif existe needs-restarting && ! needs-restarting -r >/dev/null 2>&1; then
        resultat "Mises à jour" Redémarrage ATTENTION "un redémarrage est nécessaire pour finir des mises à jour"
    fi
    if [ "$GESTIONNAIRE" = apt-get ] && ! dpkg -s unattended-upgrades >/dev/null 2>&1; then
        resultat "Mises à jour" "Mises à jour de sécurité automatiques" ATTENTION "absentes : sudo apt install unattended-upgrades"
    fi
fi

# =====================================================================================
# 2. PROTECTION : PARE-FEU, ANTIVIRUS, VERROUS DU SYSTÈME
# =====================================================================================
section "Protection"
if [ "$OS" = macos ]; then
    FW=/usr/libexec/ApplicationFirewall/socketfilterfw
    if "$FW" --getglobalstate 2>/dev/null | grep -qi 'enabled'; then
        resultat Protection "Pare-feu" OK "actif"
    elif peut_corriger; then
        "$FW" --setglobalstate on >/dev/null 2>&1
        resultat Protection "Pare-feu" CORRIGE "activé (les applications signées restent autorisées)"
    else
        resultat Protection "Pare-feu" ATTENTION "désactivé"
    fi

    if spctl --status 2>/dev/null | grep -q 'enabled'; then
        resultat Protection "Gatekeeper" OK "actif"
    elif demander "Gatekeeper (blocage des applications non vérifiées) est désactivé. Le réactiver ?"; then
        spctl --global-enable 2>/dev/null || spctl --master-enable 2>/dev/null
        resultat Protection "Gatekeeper" CORRIGE "réactivé"
    else
        resultat Protection "Gatekeeper" CRITIQUE "désactivé : n'importe quelle application peut se lancer"
    fi

    if csrutil status 2>/dev/null | grep -q 'enabled'; then
        resultat Protection "Protection de l'intégrité (SIP)" OK "active"
    else
        resultat Protection "Protection de l'intégrité (SIP)" CRITIQUE "désactivée : redémarre en mode Récupération (Cmd+R ou bouton d'alimentation maintenu), Terminal, puis : csrutil enable"
    fi

    if fdesetup status 2>/dev/null | grep -q 'On'; then
        resultat Protection "Chiffrement FileVault" OK "actif"
    else
        resultat Protection "Chiffrement FileVault" ATTENTION "inactif : Réglages > Confidentialité et sécurité > FileVault (garde la clé de secours)"
    fi

    XP=$(defaults read /Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist CFBundleShortVersionString 2>/dev/null)
    resultat Protection "Antivirus intégré (XProtect)" INFO "${XP:-version inconnue} - mis à jour par Apple avec les mises à jour automatiques"

    INVITE=$(defaults read /Library/Preferences/com.apple.loginwindow GuestEnabled 2>/dev/null)
    if [ "$INVITE" = 1 ]; then
        if peut_corriger; then
            defaults write /Library/Preferences/com.apple.loginwindow GuestEnabled -bool false
            resultat Protection "Compte invité" CORRIGE "désactivé"
        else
            resultat Protection "Compte invité" ATTENTION "actif"
        fi
    else
        resultat Protection "Compte invité" OK "désactivé"
    fi

    if systemsetup -getremotelogin 2>/dev/null | grep -qi ': on'; then
        resultat Protection "Connexion à distance (SSH)" ATTENTION "active : coupe-la dans Réglages > Général > Partage si elle ne te sert pas"
    fi
    if launchctl print system/com.apple.screensharing >/dev/null 2>&1; then
        resultat Protection "Partage d'écran" ATTENTION "actif : coupe-le dans Réglages > Général > Partage s'il ne te sert pas"
    fi
else
    # Pare-feu : ufw, firewalld, ou règles nftables/iptables posées à la main
    if existe ufw; then
        if ufw status 2>/dev/null | grep -q 'Status: active'; then
            resultat Protection "Pare-feu (ufw)" OK "actif"
        elif demander "Le pare-feu ufw est inactif. L'activer (SSH reste autorisé) ?"; then
            ufw allow OpenSSH >/dev/null 2>&1 || ufw allow 22/tcp >/dev/null 2>&1
            ufw --force enable >/dev/null 2>&1
            resultat Protection "Pare-feu (ufw)" CORRIGE "activé, SSH autorisé"
        else
            resultat Protection "Pare-feu (ufw)" ATTENTION "inactif"
        fi
    elif existe firewall-cmd; then
        if firewall-cmd --state >/dev/null 2>&1; then
            resultat Protection "Pare-feu (firewalld)" OK "actif"
        elif demander "Le pare-feu firewalld est arrêté. Le démarrer ?"; then
            systemctl enable --now firewalld >/dev/null 2>&1
            resultat Protection "Pare-feu (firewalld)" CORRIGE "démarré"
        else
            resultat Protection "Pare-feu (firewalld)" ATTENTION "arrêté"
        fi
    elif existe nft && [ "$(nft list ruleset 2>/dev/null | grep -c 'hook input')" -gt 0 ]; then
        resultat Protection "Pare-feu (nftables)" OK "règles en place"
    elif existe iptables && [ "$(iptables -S INPUT 2>/dev/null | grep -vc '^-P INPUT ACCEPT')" -gt 0 ]; then
        resultat Protection "Pare-feu (iptables)" OK "règles en place"
    else
        resultat Protection "Pare-feu" ATTENTION "aucun détecté : sudo apt install ufw && sudo ufw allow OpenSSH && sudo ufw enable"
    fi

    # Comptes : un deuxième UID 0 ou un compte sans mot de passe est grave
    UID0=$(awk -F: '$3 == 0 && $1 != "root" {print $1}' /etc/passwd | tr '\n' ' ')
    if [ -n "$UID0" ]; then
        resultat Protection "Comptes avec les droits root" CRITIQUE "en plus de root : $UID0- signe classique de piratage"
    fi
    if [ -r /etc/shadow ]; then
        VIDES=$(awk -F: '$2 == "" {print $1}' /etc/shadow | tr '\n' ' ')
        if [ -n "$VIDES" ]; then
            if peut_corriger; then
                for c in $VIDES; do passwd -l "$c" >/dev/null 2>&1; done
                resultat Protection "Comptes sans mot de passe" CORRIGE "verrouillés : $VIDES"
            else
                resultat Protection "Comptes sans mot de passe" CRITIQUE "$VIDES"
            fi
        else
            resultat Protection "Comptes sans mot de passe" OK "aucun"
        fi
    fi

    # SSH
    if existe sshd && { pgrep -x sshd >/dev/null 2>&1 || systemctl is-active --quiet ssh 2>/dev/null || systemctl is-active --quiet sshd 2>/dev/null; }; then
        CONF_SSH=$(sshd -T 2>/dev/null)
        if printf '%s\n' "$CONF_SSH" | grep -qi '^permitrootlogin yes'; then
            resultat Protection "SSH : connexion root" ATTENTION "autorisée avec mot de passe : mets PermitRootLogin prohibit-password dans /etc/ssh/sshd_config"
        fi
        if printf '%s\n' "$CONF_SSH" | grep -qi '^passwordauthentication yes'; then
            resultat Protection "SSH : mots de passe" INFO "acceptés : les clés SSH + fail2ban protègent mieux un serveur exposé"
        fi
    fi

    # Verrous du noyau
    if [ -r /sys/kernel/security/lsm ]; then
        LSM=$(cat /sys/kernel/security/lsm)
        case "$LSM" in
            *selinux*|*apparmor*) resultat Protection "Confinement (SELinux/AppArmor)" OK "$LSM" ;;
            *) resultat Protection "Confinement (SELinux/AppArmor)" INFO "aucun actif ($LSM)" ;;
        esac
    fi
    if existe getenforce && [ "$(getenforce 2>/dev/null)" = Permissive ]; then
        resultat Protection SELinux ATTENTION "en mode permissif : setenforce 1 et SELINUX=enforcing dans /etc/selinux/config"
    fi

    # Antivirus facultatif (Linux de bureau : rarement nécessaire, utile sur un serveur de fichiers)
    if existe clamscan; then
        if existe freshclam && peut_corriger && ! pgrep -x freshclam >/dev/null 2>&1; then
            freshclam --quiet >> "$JOURNAL" 2>&1
        fi
        resultat Protection "Antivirus ClamAV" OK "installé"
        if [ "$PROFOND" -eq 1 ]; then
            printf '  Analyse ClamAV de /home, patiente...\n'
            INFECTES=$(clamscan -r -i --no-summary /home 2>/dev/null | grep -c 'FOUND$')
            if [ "$INFECTES" -gt 0 ]; then
                resultat Protection "Analyse ClamAV /home" CRITIQUE "$INFECTES fichier(s) infecté(s) : voir clamscan -r -i /home"
            else
                resultat Protection "Analyse ClamAV /home" OK "rien trouvé"
            fi
        fi
    fi
    if [ "$PROFOND" -eq 1 ] && existe rkhunter; then
        printf '  Recherche de rootkits (rkhunter), patiente...\n'
        if rkhunter --check --sk --rwo --nocolors >> "$JOURNAL" 2>&1; then
            resultat Protection "Rootkits (rkhunter)" OK "rien trouvé"
        else
            resultat Protection "Rootkits (rkhunter)" ATTENTION "avertissements : voir $JOURNAL (souvent des faux positifs après une mise à jour)"
        fi
    fi
fi

# =====================================================================================
# 3. DISQUES ET NETTOYAGE
# =====================================================================================
section "Disques"
# Espace libre sur / (et /home sous Linux s'il est séparé)
for point in / /home; do
    [ "$point" = /home ] && [ "$OS" = macos ] && continue
    ligne=$(df -Pk "$point" 2>/dev/null | awk 'NR==2')
    [ -n "$ligne" ] || continue
    dev=$(echo "$ligne" | awk '{print $1}')
    [ "$point" = /home ] && [ "$dev" = "$(df -Pk / | awk 'NR==2{print $1}')" ] && continue
    libre_go=$(echo "$ligne" | awk '{printf "%.1f", $4/1048576}')
    total_go=$(echo "$ligne" | awk '{printf "%.1f", $2/1048576}')
    pct=$(echo "$ligne" | awk '{printf "%d", ($4*100)/$2}')
    if [ "$pct" -lt 10 ]; then st=CRITIQUE; elif [ "$pct" -lt 20 ]; then st=ATTENTION; else st=OK; fi
    resultat Disques "Espace libre $point" "$st" "$libre_go Go libres sur $total_go Go ($pct %)"
done

# Santé des disques (SMART)
if [ "$OS" = macos ]; then
    for d in $(diskutil list physical 2>/dev/null | awk '/^\/dev\/disk/ {print $1}'); do
        smart=$(diskutil info "$d" 2>/dev/null | awk -F: '/SMART Status/ {gsub(/^ +/,"",$2); print $2}')
        nom=$(diskutil info "$d" 2>/dev/null | awk -F: '/Device \/ Media Name/ {gsub(/^ +/,"",$2); print $2}')
        case "$smart" in
            Verified) resultat Disques "${nom:-$d}" OK "SMART : bon état" ;;
            "Not Supported"|"") resultat Disques "${nom:-$d}" INFO "SMART non disponible (disque externe ?)" ;;
            *) resultat Disques "${nom:-$d}" CRITIQUE "SMART : $smart - SAUVEGARDE TES DONNÉES et prévois de remplacer ce disque" ;;
        esac
    done
else
    if existe smartctl; then
        for d in $(lsblk -dno NAME,TYPE 2>/dev/null | awk '$2=="disk" && $1 !~ /^(loop|zram|ram)/ {print $1}'); do
            sortie=$(smartctl -H "/dev/$d" 2>/dev/null)
            if printf '%s' "$sortie" | grep -qE 'PASSED|SMART Health Status: OK'; then
                resultat Disques "/dev/$d" OK "SMART : bon état"
            elif printf '%s' "$sortie" | grep -qE 'FAILED|FAILING'; then
                resultat Disques "/dev/$d" CRITIQUE "SMART : défaillance annoncée - SAUVEGARDE TES DONNÉES et remplace ce disque"
            else
                resultat Disques "/dev/$d" INFO "SMART non disponible"
            fi
        done
    else
        resultat Disques "Santé SMART" INFO "installe smartmontools pour surveiller l'usure des disques"
    fi
    # Erreurs d'entrée/sortie récentes dans le noyau
    if existe journalctl; then
        ERR_IO=$(journalctl -k --since "-7 days" --no-pager -q 2>/dev/null | grep -ciE 'I/O error|EXT4-fs error|BTRFS error|XFS .*corrupt|Medium Error')
        if [ "${ERR_IO:-0}" -gt 0 ]; then
            resultat Disques "Erreurs de lecture/écriture (7 j)" CRITIQUE "$ERR_IO : sauvegarde, puis vérifie le disque (smartctl -a) et le système de fichiers au prochain démarrage"
        fi
    fi
    if awk '$2 == "/" && $4 ~ /^ro(,|$)/ {f=1} END {exit !f}' /proc/mounts 2>/dev/null; then
        resultat Disques "Partition système" CRITIQUE "montée en lecture seule : le noyau a détecté des erreurs, redémarre et laisse fsck réparer"
    fi
fi

if [ "$OS" = macos ] && [ "$PROFOND" -eq 1 ]; then
    printf '  Vérification du volume système (diskutil verifyVolume), patiente...\n'
    if diskutil verifyVolume / >> "$JOURNAL" 2>&1; then
        resultat Disques "Vérification du volume" OK "aucune erreur"
    else
        resultat Disques "Vérification du volume" ATTENTION "erreurs : Utilitaire de disque > S.O.S. depuis le mode Récupération"
    fi
fi

# Nettoyage sûr
if peut_corriger; then
    if [ "$OS" = linux ]; then
        if existe journalctl; then
            avant=$(taille_mo /var/log/journal)
            if [ "${avant:-0}" -gt 1024 ]; then
                journalctl --vacuum-size=500M >/dev/null 2>&1
                resultat Disques "Journaux système" CORRIGE "$avant Mo réduits à 500 Mo"
            fi
        fi
        case "${GESTIONNAIRE:-}" in
            apt-get) cache=/var/cache/apt/archives ;; dnf|yum) cache=/var/cache/$GESTIONNAIRE ;;
            pacman) cache=/var/cache/pacman/pkg ;; *) cache="" ;;
        esac
        if [ -n "$cache" ] && [ "$(taille_mo "$cache")" -gt 1024 ]; then
            avant=$(taille_mo "$cache")
            case "$GESTIONNAIRE" in
                apt-get) apt-get clean ;; dnf|yum) $GESTIONNAIRE clean packages -q ;;
                pacman) if existe paccache; then paccache -rk2 -q; fi ;;
            esac >/dev/null 2>&1
            resultat Disques "Cache des paquets" CORRIGE "$((avant - $(taille_mo "$cache"))) Mo libérés"
        fi
        find /tmp /var/tmp -xdev -type f -atime +10 ! -name '.X*' ! -path '*/systemd-private-*' -delete 2>/dev/null
    else
        # Rapports de plantage et journaux anciens des applications
        find /Library/Logs/DiagnosticReports -type f -mtime +30 -delete 2>/dev/null
    fi
fi
if [ -n "$UTILISATEUR" ]; then
    if [ "$OS" = macos ]; then CORBEILLE="/Users/$UTILISATEUR/.Trash"; else CORBEILLE="$(eval echo "~$UTILISATEUR")/.local/share/Trash"; fi
    if [ -d "$CORBEILLE" ] && [ "$(taille_mo "$CORBEILLE")" -gt 500 ] && demander "La corbeille occupe $(taille_mo "$CORBEILLE") Mo. La vider ?"; then
        find "$CORBEILLE" -mindepth 1 -delete 2>/dev/null
        resultat Disques Corbeille CORRIGE "vidée"
    fi
fi

# =====================================================================================
# 4. SANTÉ DU SYSTÈME
# =====================================================================================
section "Santé du système"
if [ "$OS" = macos ]; then
    PANIQUES=$(find /Library/Logs/DiagnosticReports -name '*.panic' -mtime -7 2>/dev/null | wc -l | tr -d ' ')
    PLANTAGES=$(find /Library/Logs/DiagnosticReports "/Users/${UTILISATEUR:-_}/Library/Logs/DiagnosticReports" \
        \( -name '*.ips' -o -name '*.crash' \) -mtime -7 2>/dev/null | wc -l | tr -d ' ')
    if [ "$PANIQUES" -gt 0 ]; then
        resultat Système "Plantages du système (7 j)" ATTENTION "$PANIQUES kernel panic : souvent un périphérique ou une extension, débranche tout et observe"
    else
        resultat Système "Plantages du système (7 j)" OK "aucun"
    fi
    resultat Système "Plantages d'applications (7 j)" "$( [ "$PLANTAGES" -gt 10 ] && echo ATTENTION || echo INFO )" "$PLANTAGES"
    PRESSION=$(memory_pressure 2>/dev/null | awk -F': ' '/free percentage/ {gsub(/%/,"",$2); print 100-$2}')
    [ -n "$PRESSION" ] && resultat Système "Mémoire utilisée" "$( [ "$PRESSION" -gt 90 ] && echo ATTENTION || echo OK )" "$PRESSION %"
    if existe tmutil; then
        DERNIERE=$(tmutil latestbackup 2>/dev/null)
        if [ -z "$DERNIERE" ]; then
            resultat Système "Sauvegarde Time Machine" ATTENTION "aucune sauvegarde trouvée : branche un disque et active Time Machine"
        else
            resultat Système "Sauvegarde Time Machine" OK "dernière : $(basename "$DERNIERE")"
        fi
    fi
    BOOT=$(sysctl -n kern.boottime | awk -F'[ ,]' '{print $4}')
else
    if existe systemctl && [ -d /run/systemd/system ]; then
        ECHECS=$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | tr '\n' ' ')
        if [ -n "$ECHECS" ]; then
            resultat Système "Services en échec" ATTENTION "$ECHECS"
            if demander "Redémarrer ces services ?"; then
                for s in $ECHECS; do systemctl reset-failed "$s"; systemctl restart "$s" >/dev/null 2>&1; done
                RESTE=$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | tr '\n' ' ')
                resultat Système "Services en échec" "$( [ -z "$RESTE" ] && echo CORRIGE || echo ATTENTION )" "${RESTE:-tous relancés}${RESTE:+ toujours en échec : journalctl -u <service>}"
            fi
        else
            resultat Système "Services" OK "aucun en échec"
        fi
    fi
    if existe journalctl; then
        OOM=$(journalctl -k --since "-7 days" --no-pager -q 2>/dev/null | grep -c 'Out of memory: Killed')
        [ "${OOM:-0}" -gt 0 ] && resultat Système "Manque de mémoire (7 j)" ATTENTION "$OOM programme(s) tué(s) faute de RAM : ajoute du swap ou de la mémoire"
        CRIT=$(journalctl -p 0..2 --since "-1 day" --no-pager -q 2>/dev/null | grep -c .)
        resultat Système "Erreurs critiques (24 h)" "$( [ "${CRIT:-0}" -gt 20 ] && echo ATTENTION || echo INFO )" "${CRIT:-0} (journalctl -p 0..2 -b pour le détail)"
    fi
    MEM=$(awk '/MemTotal/ {t=$2} /MemAvailable/ {a=$2} END {if (t) printf "%d", (1-a/t)*100}' /proc/meminfo)
    resultat Système "Mémoire utilisée" "$( [ "${MEM:-0}" -gt 90 ] && echo ATTENTION || echo OK )" "${MEM:-?} %"
    if existe sensors; then
        TEMP=$(sensors 2>/dev/null | awk '/^(Package id 0|Tctl|Tdie):/ {gsub(/[+°C]/,"",$NF); for(i=1;i<=NF;i++) if ($i ~ /^\+?[0-9.]+°C$/) {gsub(/[+°C]/,"",$i); print int($i); exit}}')
        [ -n "$TEMP" ] && resultat Système "Température processeur" "$( [ "$TEMP" -ge 90 ] && echo ATTENTION || echo OK )" "$TEMP °C$( [ "$TEMP" -ge 90 ] && echo ' : nettoie la poussière et vérifie le ventilateur')"
    fi
    BOOT=$(awk '/^btime/ {print $2}' /proc/stat)
fi
CHARGE=$(uptime | sed 's/.*load average[s]*: //')
resultat Système "Charge processeur (1/5/15 min)" INFO "$CHARGE sur $( [ "$OS" = macos ] && sysctl -n hw.ncpu || nproc ) cœurs"
GOURMANDS=$(ps -A -o rss=,comm= 2>/dev/null | sort -rn | head -5 | awk '{n=$2; sub(".*/","",n); printf "%s (%d Mo), ", n, $1/1024}' | sed 's/, $//')
resultat Système "Processus les plus gourmands" INFO "$GOURMANDS"
if [ -n "${BOOT:-}" ]; then
    JOURS=$(( ( $(date +%s) - BOOT ) / 86400 ))
    [ "$JOURS" -gt 14 ] && resultat Système "Dernier redémarrage" ATTENTION "il y a $JOURS jours - un redémarrage applique les mises à jour et règle bien des lenteurs"
fi

# =====================================================================================
# 5. PROGRAMMES LANCÉS AU DÉMARRAGE
# =====================================================================================
section "Programmes au démarrage"
if [ "$OS" = macos ]; then
    DOSSIERS="/Library/LaunchAgents /Library/LaunchDaemons"
    [ -n "$UTILISATEUR" ] && DOSSIERS="$DOSSIERS /Users/$UTILISATEUR/Library/LaunchAgents"
    for dossier in $DOSSIERS; do
        for plist in "$dossier"/*.plist; do
            [ -f "$plist" ] || continue
            prog=$(/usr/libexec/PlistBuddy -c 'Print :Program' "$plist" 2>/dev/null || /usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$plist" 2>/dev/null)
            nom=$(basename "$plist" .plist)
            if [ -z "$prog" ] || [ ! -e "$prog" ]; then
                resultat Démarrage "$nom" ATTENTION "programme introuvable ($prog) : reste d'une application désinstallée, supprime $plist"
                continue
            fi
            signe=$(codesign -dv "$prog" 2>&1 | awk -F= '/^Authority=/ {print $2; exit}')
            case "$prog" in
                /tmp/*|/private/tmp/*|*/Downloads/*|/Users/Shared/*) suspect=1 ;;
                *) suspect=0 ;;
            esac
            if [ -z "$signe" ] || [ "$suspect" -eq 1 ]; then
                resultat Démarrage "$nom" ATTENTION "${signe:-non signé} - $prog"
            else
                resultat Démarrage "$nom" OK "$signe"
            fi
        done
    done
    PROFILS=$(profiles list 2>/dev/null | grep -c 'profileIdentifier')
    [ "${PROFILS:-0}" -gt 0 ] && resultat Démarrage "Profils de configuration" ATTENTION "$PROFILS installé(s) : normal sur un Mac d'entreprise, sinon vérifie Réglages > Confidentialité et sécurité > Profils (adware fréquent)"
else
    if existe systemctl && [ -d /run/systemd/system ]; then
        # Services ajoutés à la main (/etc/systemd/system) hors paquets
        for f in /etc/systemd/system/*.service; do
            [ -f "$f" ] || continue
            [ -L "$f" ] && continue
            exe=$(awk -F= '/^ExecStart=/ {sub(/^[-@+!:]+/,"",$2); split($2,a," "); print a[1]; exit}' "$f")
            case "$exe" in
                /tmp/*|/var/tmp/*|/dev/shm/*|/home/*/.*) resultat Démarrage "$(basename "$f")" CRITIQUE "lance $exe depuis un dossier temporaire ou caché : très suspect" ;;
                *) resultat Démarrage "$(basename "$f")" INFO "service local : $exe" ;;
            esac
        done
    fi
    # Tâches cron qui téléchargent et exécutent du code : technique classique des mineurs de crypto
    SUSPECTS=$(cat /etc/crontab /etc/cron.d/* /var/spool/cron/crontabs/* /var/spool/cron/* 2>/dev/null \
        | grep -v '^\s*#' | grep -iE '(curl|wget)[^|]*\|\s*(ba)?sh|base64 -d|/dev/shm|/tmp/\.' | head -3)
    if [ -n "$SUSPECTS" ]; then
        resultat Démarrage "Tâches cron suspectes" CRITIQUE "$(printf '%s' "$SUSPECTS" | tr '\n' ' ')"
    else
        resultat Démarrage "Tâches cron" OK "rien de suspect"
    fi
    # Bibliothèque injectée dans tous les programmes (rootkit en espace utilisateur)
    if [ -s /etc/ld.so.preload ]; then
        resultat Démarrage "/etc/ld.so.preload" CRITIQUE "non vide : $(tr '\n' ' ' < /etc/ld.so.preload) - à examiner d'urgence"
    fi
fi

# =====================================================================================
# 6. RÉSEAU
# =====================================================================================
section "Réseau"
internet() { ping -c 2 -W 2 1.1.1.1 >/dev/null 2>&1 || ping -c 2 -W 2 8.8.8.8 >/dev/null 2>&1 \
             || curl -s -m 5 -o /dev/null https://www.apple.com 2>/dev/null; }
dns_ok() {
    if [ "$OS" = macos ]; then dscacheutil -q host -a name www.apple.com 2>/dev/null | grep -q 'ip_address'
    else getent hosts www.debian.org >/dev/null 2>&1; fi
}
vider_dns() {
    if [ "$OS" = macos ]; then dscacheutil -flushcache; killall -HUP mDNSResponder 2>/dev/null
    elif existe resolvectl; then resolvectl flush-caches 2>/dev/null
    elif existe systemd-resolve; then systemd-resolve --flush-caches 2>/dev/null; fi
}
if internet; then
    resultat Réseau "Accès Internet" OK
    if dns_ok; then
        resultat Réseau "Résolution DNS" OK
    elif peut_corriger; then
        vider_dns
        if dns_ok; then resultat Réseau "Résolution DNS" CORRIGE "cache DNS vidé"; else resultat Réseau "Résolution DNS" CRITIQUE "en panne : essaie le DNS 1.1.1.1 dans les réglages réseau"; fi
    else
        resultat Réseau "Résolution DNS" CRITIQUE "en panne"
    fi
elif demander "Pas d'accès Internet. Relancer le service réseau ?"; then
    if [ "$OS" = macos ]; then
        for i in $(networksetup -listallhardwareports | awk '/Device: en/ {print $2}'); do ipconfig set "$i" DHCP 2>/dev/null; done
    elif existe nmcli; then nmcli networking off && sleep 2 && nmcli networking on
    elif existe systemctl; then systemctl restart systemd-networkd NetworkManager 2>/dev/null; fi
    sleep 5
    if internet; then resultat Réseau "Accès Internet" CORRIGE "rétabli"; else resultat Réseau "Accès Internet" CRITIQUE "toujours coupé : vérifie la box, le câble ou le Wi-Fi"; fi
else
    resultat Réseau "Accès Internet" CRITIQUE "coupé"
fi

# Fichier hosts : détournement de sites connus
DETOURNES=$(grep -vE '^\s*(#|$)' /etc/hosts 2>/dev/null \
    | grep -iE 'google|apple|microsoft|facebook|paypal|bank|banque|amazon|debian|ubuntu|fedoraproject' \
    | grep -vE '^\s*(0\.0\.0\.0|127\.|::1|255\.255\.255\.255|fe00|ff0[02])' | head -3)
if [ -n "$DETOURNES" ]; then
    resultat Réseau "Fichier /etc/hosts" CRITIQUE "redirige des sites connus : $(printf '%s' "$DETOURNES" | tr '\n' '|') - signe de piratage"
else
    resultat Réseau "Fichier /etc/hosts" OK "rien d'anormal"
fi

# Ports ouverts vers l'extérieur
if [ "$OS" = macos ]; then
    PORTS=$(lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null | awk 'NR>1 && $9 !~ /^(127\.0\.0\.1|\[::1\]|localhost):/ {split($9,a,":"); print a[length(a)] "(" $1 ")"}' | sort -u -t'(' -k1,1n | tr '\n' ' ')
else
    PORTS=$(ss -Htlnp 2>/dev/null | awk '$4 !~ /^(127\.|\[::1\]|::1)/ {n=split($4,a,":"); p=a[n]; proc=$6; sub(/.*\(\("/,"",proc); sub(/".*/,"",proc); print p "(" proc ")"}' | sort -u -t'(' -k1,1n | tr '\n' ' ')
fi
for sensible in '21(' '23(' '445(' '3389(' '5900(' '3306(' '5432(' '6379(' '27017('; do
    case " $PORTS" in
        *" $sensible"*) resultat Réseau "Port ${sensible%(} ouvert" ATTENTION "accessible depuis le réseau : ferme-le ou limite-le au pare-feu s'il ne doit pas être public" ;;
    esac
done
[ -n "$PORTS" ] && resultat Réseau "Ports en écoute" INFO "$PORTS"

# =====================================================================================
# RAPPORT
# =====================================================================================
section "Rapport"
compter() { awk -F'\037' -v s="$1" '$3 == s {n++} END {print n+0}' "$RESULTATS"; }
NB_CRITIQUE=$(compter CRITIQUE); NB_ATTENTION=$(compter ATTENTION)
NB_CORRIGE=$(compter CORRIGE);   NB_OK=$(compter OK)
SCORE=$(( 100 - 15 * NB_CRITIQUE - 4 * NB_ATTENTION )); [ "$SCORE" -lt 0 ] && SCORE=0
MACHINE=$(hostname 2>/dev/null | cut -d. -f1)

html() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e "s/'/\&#39;/g" -e 's/"/\&quot;/g'; }
json() { sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr -d '\000-\010\013-\037'; }

{
cat <<EOF
<!doctype html>
<html lang="fr"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>AgentPC - $(printf '%s' "$MACHINE" | html)</title>
<style>
  :root { --fond:#f6f7f9; --carte:#fff; --texte:#1d2330; --doux:#667085; --ligne:#e4e7ec; }
  @media (prefers-color-scheme: dark) { :root { --fond:#12151b; --carte:#1b1f27; --texte:#e7eaf0; --doux:#98a2b3; --ligne:#2b313c; } }
  body { margin:0; padding:24px 16px; background:var(--fond); color:var(--texte); font:15px/1.5 -apple-system, "Segoe UI", system-ui, sans-serif; }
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
<h1>Rapport AgentPC - $(printf '%s' "$MACHINE" | html)</h1>
<p class="sous">$(date '+%d/%m/%Y %H:%M') · $OS · mode $MODE</p>
<div class="resume">
  <div class="tuile"><b>$SCORE/100</b><span>Score de santé</span></div>
  <div class="tuile"><b>$NB_CRITIQUE</b><span>Critiques</span></div>
  <div class="tuile"><b>$NB_ATTENTION</b><span>À surveiller</span></div>
  <div class="tuile"><b>$NB_CORRIGE</b><span>Corrigés automatiquement</span></div>
  <div class="tuile"><b>$NB_OK</b><span>Contrôles OK</span></div>
</div>
<div class="tableau"><table>
<thead><tr><th>Catégorie</th><th>Élément</th><th>Statut</th><th>Détail</th></tr></thead>
<tbody>
EOF
while IFS=$'\037' read -r cat elem statut detail; do
    printf "<tr class='%s'><td>%s</td><td>%s</td><td><span class='badge'>%s</span></td><td>%s</td></tr>\n" \
        "$statut" "$(printf '%s' "$cat" | html)" "$(printf '%s' "$elem" | html)" "$statut" "$(printf '%s' "$detail" | html)"
done < "$RESULTATS"
printf '</tbody></table></div>\n</main></body></html>\n'
} > "$RAPPORT_HTML"
cp "$RAPPORT_HTML" "$RAPPORTS/dernier_rapport.html"

# Même format JSON que la version Windows
{
    printf '{"machine":"%s","systeme":"%s","date":"%s","mode":"%s","score":%d,"resultats":[' \
        "$(printf '%s' "$MACHINE" | json)" "$OS" "$(date +%Y-%m-%dT%H:%M:%S)" "$MODE" "$SCORE"
    premier=1
    while IFS=$'\037' read -r cat elem statut detail; do
        [ $premier -eq 1 ] || printf ','
        premier=0
        printf '{"Categorie":"%s","Element":"%s","Statut":"%s","Detail":"%s"}' \
            "$(printf '%s' "$cat" | json)" "$(printf '%s' "$elem" | json)" "$statut" "$(printf '%s' "$detail" | json)"
    done < "$RESULTATS"
    printf ']}\n'
} > "$RAPPORTS/dernier_rapport.json"
chmod 644 "$RAPPORT_HTML" "$RAPPORTS/dernier_rapport.html" "$RAPPORTS/dernier_rapport.json"

printf '\n  Score : %s/100 - %s critique(s), %s à surveiller, %s corrigé(s)\n  Rapport : %s\n' \
    "$SCORE" "$NB_CRITIQUE" "$NB_ATTENTION" "$NB_CORRIGE" "$RAPPORT_HTML"
journal "Fin - score $SCORE"

# Notification en mode automatique quand il y a quelque chose à voir
if [ "$AUTO" -eq 1 ] && [ $((NB_CRITIQUE + NB_ATTENTION)) -gt 0 ]; then
    MSG="$NB_CRITIQUE problème(s) critique(s), $NB_ATTENTION à surveiller. Rapport : $RAPPORTS/dernier_rapport.html"
    if [ "$OS" = macos ]; then
        en_utilisateur osascript -e "display notification \"$MSG\" with title \"AgentPC\"" >/dev/null 2>&1
    elif existe notify-send; then
        en_utilisateur notify-send -u critical "AgentPC" "$MSG" >/dev/null 2>&1
    fi
fi

if [ "$AUTO" -eq 0 ] && [ -n "$UTILISATEUR" ]; then
    if [ "$OS" = macos ]; then en_utilisateur open "$RAPPORT_HTML" >/dev/null 2>&1
    elif existe xdg-open; then en_utilisateur xdg-open "$RAPPORT_HTML" >/dev/null 2>&1 & fi
fi
exit 0
