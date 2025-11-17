#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "This script must be run as root (e.g. sudo bash install.sh)" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVER_DOMAIN="s2.interpashmam.com"

info() { echo "[INFO] $*"; }
err()  { echo "[ERROR] $*" >&2; }

install_deps() {
  info "Installing dependencies (curl, unzip, iptables, iptables-persistent)..."
  apt-get update -y
  DEBIAN_FRONTEND=noninteractive apt-get install -y curl unzip iptables iptables-persistent
}

install_xray() {
  if command -v xray >/dev/null 2>&1; then
    info "Xray already installed, skipping install."
    return
  fi

  info "Downloading Xray install script..."
  curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh -o /tmp/xray-install.sh
  chmod +x /tmp/xray-install.sh

  info "Installing Xray via official script..."
  bash /tmp/xray-install.sh install
}

install_config() {
  info "Installing Xray config to /usr/local/etc/xray/config.json..."
  mkdir -p /usr/local/etc/xray
  install -m 644 "${SCRIPT_DIR}/xray-config.json" /usr/local/etc/xray/config.json
}

restart_xray() {
  info "Enabling and restarting Xray service..."
  systemctl enable xray || true
  systemctl restart xray
  systemctl status xray --no-pager --full -l || true
}

setup_iptables() {
  info "Configuring iptables NAT rules for transparent TCP proxying..."

  local SERVER_IP
  SERVER_IP="$(getent hosts "${SERVER_DOMAIN}" | awk '{print $1}' | head -n1 || true)"
  if [[ -z "${SERVER_IP}" ]]; then
    err "Could not resolve ${SERVER_DOMAIN}. Aborting iptables setup."
    exit 1
  fi

  info "Resolved ${SERVER_DOMAIN} to ${SERVER_IP}"

  # Create or reset XRAY chain
  iptables -t nat -N XRAY 2>/dev/null || iptables -t nat -F XRAY

  # Bypass local / private / multicast / proxy-server
  iptables -t nat -A XRAY -d 127.0.0.0/8 -j RETURN
  iptables -t nat -A XRAY -d 10.0.0.0/8 -j RETURN
  iptables -t nat -A XRAY -d 172.16.0.0/12 -j RETURN
  iptables -t nat -A XRAY -d 192.168.0.0/16 -j RETURN
  iptables -t nat -A XRAY -d 224.0.0.0/4 -j RETURN
  iptables -t nat -A XRAY -d 255.255.255.255/32 -j RETURN
  iptables -t nat -A XRAY -d "${SERVER_IP}"/32 -j RETURN

  # Redirect remaining TCP to Xray dokodemo-door port 12345
  iptables -t nat -A XRAY -p tcp -j REDIRECT --to-ports 12345

  # Hook XRAY into OUTPUT once
  if ! iptables -t nat -C OUTPUT -p tcp -j XRAY 2>/dev/null; then
    iptables -t nat -A OUTPUT -p tcp -j XRAY
  fi

  info "Saving iptables rules via netfilter-persistent..."
  if command -v netfilter-persistent >/dev/null 2>&1; then
    netfilter-persistent save || true
  fi

  info "iptables NAT configuration complete."
}

main() {
  install_deps
  install_xray
  install_config
  restart_xray
  setup_iptables

  info "Done. All outbound TCP (except local networks and ${SERVER_DOMAIN}) is now routed through Xray/VLESS."
}

main "$@"
