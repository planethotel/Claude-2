#!/usr/bin/env bash
# Installe AgentPC sur macOS ou Linux : copie le script dans /usr/local/sbin/agentpc
# et programme un passage quotidien (launchd sur macOS, systemd ou cron sur Linux).
#
#   sudo ./installer.sh            passage tous les jours à 12:30
#   sudo ./installer.sh 08:15      à l'heure de ton choix
set -eu

HEURE="${1:-12:30}"
case "$HEURE" in
    [0-2][0-9]:[0-5][0-9]) ;;
    *) echo "Heure invalide : $HEURE (format HH:MM)"; exit 2 ;;
esac
H=$((10#${HEURE%%:*})); M=$((10#${HEURE##*:}))

if [ "$(id -u)" -ne 0 ]; then exec sudo "$0" "$@"; fi

ICI="$(cd "$(dirname "$0")" && pwd)"
CIBLE=/usr/local/sbin/agentpc
mkdir -p /usr/local/sbin
# Propriété root et pas d'écriture pour les autres : sinon un programme lancé par
# l'utilisateur pourrait remplacer le script et obtenir les droits root.
install -m 755 -o root "$ICI/agentpc.sh" "$CIBLE"
chgrp 0 "$CIBLE" 2>/dev/null || true

case "$(uname -s)" in
Darwin)
    PLIST=/Library/LaunchDaemons/fr.agentpc.plist
    cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>fr.agentpc</string>
  <key>ProgramArguments</key><array><string>$CIBLE</string><string>--auto</string></array>
  <key>StartCalendarInterval</key><dict><key>Hour</key><integer>$H</integer><key>Minute</key><integer>$M</integer></dict>
  <key>StandardOutPath</key><string>/Library/Logs/AgentPC/launchd.log</string>
  <key>StandardErrorPath</key><string>/Library/Logs/AgentPC/launchd.log</string>
</dict></plist>
EOF
    mkdir -p /Library/Logs/AgentPC
    chown root:wheel "$PLIST"; chmod 644 "$PLIST"
    launchctl bootout system "$PLIST" 2>/dev/null || true
    launchctl bootstrap system "$PLIST"
    RAPPORT=/Library/Logs/AgentPC/rapports/dernier_rapport.html
    echo "AgentPC installé : passage tous les jours à $HEURE (au réveil si le Mac dormait)."
    ;;
Linux)
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
        cat > /etc/systemd/system/agentpc.service <<EOF
[Unit]
Description=AgentPC - analyse et sécurisation quotidienne
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=$CIBLE --auto
Nice=10
IOSchedulingClass=idle
EOF
        cat > /etc/systemd/system/agentpc.timer <<EOF
[Unit]
Description=AgentPC tous les jours à $HEURE

[Timer]
OnCalendar=*-*-* $HEURE:00
Persistent=true
RandomizedDelaySec=5min

[Install]
WantedBy=timers.target
EOF
        systemctl daemon-reload
        systemctl enable --now agentpc.timer
        echo "AgentPC installé : passage tous les jours à $HEURE (ou au démarrage suivant si le PC était éteint)."
    else
        printf '%d %d * * * root %s --auto >/dev/null 2>&1\n' "$M" "$H" "$CIBLE" > /etc/cron.d/agentpc
        chmod 644 /etc/cron.d/agentpc
        echo "AgentPC installé (cron) : passage tous les jours à $HEURE."
    fi
    RAPPORT=/var/log/agentpc/rapports/dernier_rapport.html
    # Outils facultatifs qui rendent l'analyse plus complète
    if ! command -v smartctl >/dev/null 2>&1; then
        printf 'Installer smartmontools pour surveiller la santé des disques ? (O/n) '
        { read -r rep </dev/tty; } 2>/dev/null || rep=n
        case "$rep" in n|N|non) ;; *)
            for g in apt-get dnf yum zypper pacman; do
                command -v "$g" >/dev/null 2>&1 || continue
                case "$g" in
                    apt-get) apt-get install -y -qq smartmontools ;;
                    pacman) pacman -S --noconfirm smartmontools ;;
                    zypper) zypper -n install smartmontools ;;
                    *) "$g" install -y -q smartmontools ;;
                esac
                break
            done ;;
        esac
    fi
    ;;
*) echo "Système non pris en charge. Sous Windows, double-clique sur INSTALLER.bat."; exit 2 ;;
esac

echo "  Lancer à la main : sudo agentpc   (ou sudo agentpc --analyse-seule)"
echo "  Rapports : $RAPPORT"
printf 'Lancer une première analyse maintenant ? (O/n) '
{ read -r rep </dev/tty; } 2>/dev/null || rep=n
case "$rep" in n|N|non) ;; *) "$CIBLE" ;; esac
