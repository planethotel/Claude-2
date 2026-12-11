#!/usr/bin/env bash
# Retire AgentPC de macOS ou Linux (tâche planifiée, script, et au choix les rapports).
set -u
if [ "$(id -u)" -ne 0 ]; then exec sudo "$0" "$@"; fi

case "$(uname -s)" in
Darwin)
    launchctl bootout system /Library/LaunchDaemons/fr.agentpc.plist 2>/dev/null
    rm -f /Library/LaunchDaemons/fr.agentpc.plist
    RACINE=/Library/Logs/AgentPC ;;
Linux)
    if command -v systemctl >/dev/null 2>&1; then
        systemctl disable --now agentpc.timer 2>/dev/null
        rm -f /etc/systemd/system/agentpc.service /etc/systemd/system/agentpc.timer
        systemctl daemon-reload 2>/dev/null
    fi
    rm -f /etc/cron.d/agentpc
    RACINE=/var/log/agentpc ;;
*) exit 2 ;;
esac
rm -f /usr/local/sbin/agentpc

printf 'Supprimer aussi les rapports et journaux (%s) ? (o/N) ' "$RACINE"
{ read -r rep </dev/tty; } 2>/dev/null || rep=n
case "$rep" in o|O|oui|y|yes) rm -rf "$RACINE" ;; esac
echo "AgentPC désinstallé."
