#!/usr/bin/env bash
set -euo pipefail

# ========== ISP setup ==========
# Настраивает:
# - hostname
# - внутренние интерфейсы (enp7s2, enp7s3) через netplan-style файлы /etc/net/ifaces
# - NAT (nftables) через внешний интерфейс (enp7s1)
# - включение IP forwarding

log() { echo "[isp] $*"; }

# Параметры по умолчанию
HOSTNAME_DEFAULT="ISP"
IFACE_WAN_DEFAULT="enp7s1"
IFACE_LAN1_DEFAULT="enp7s2"
IFACE_LAN2_DEFAULT="enp7s3"
CIDR1_DEFAULT="172.16.1.1/28"
CIDR2_DEFAULT="172.16.2.1/28"

HOSTNAME="${HOSTNAME:-$HOSTNAME_DEFAULT}"
IFACE_WAN="${IFACE_WAN:-$IFACE_WAN_DEFAULT}"
IFACE_LAN1="${IFACE_LAN1:-$IFACE_LAN1_DEFAULT}"
IFACE_LAN2="${IFACE_LAN2:-$IFACE_LAN2_DEFAULT}"
CIDR1="${CIDR1:-$CIDR1_DEFAULT}"
CIDR2="${CIDR2:-$CIDR2_DEFAULT}"

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

log "Setting hostname: $HOSTNAME"
hostnamectl hostname "$HOSTNAME"

log "Configuring internal interfaces: $IFACE_LAN1, $IFACE_LAN2"
mkdir -p "/etc/net/ifaces/${IFACE_LAN1%.*}" "/etc/net/ifaces/${IFACE_LAN2%.*}" 2>/dev/null || true

# В исходном скрипте использовался именно /etc/net/ifaces/enp7sX/...
# Оставляем совместимость.
mkdir -p "/etc/net/ifaces/${IFACE_LAN1}" "/etc/net/ifaces/${IFACE_LAN2}"

echo 'TYPE=eth' | tee "/etc/net/ifaces/${IFACE_LAN1}/options" >/dev/null

echo 'TYPE=eth' | tee "/etc/net/ifaces/${IFACE_LAN2}/options" >/dev/null

echo "$CIDR1" > "/etc/net/ifaces/${IFACE_LAN1}/ipv4address"

echo "$CIDR2" > "/etc/net/ifaces/${IFACE_LAN2}/ipv4address"

log "Installing nftables"
apt-get update
apt-get install nftables -y

NFT_FILE="/etc/nftables/nftables.nft"
log "Writing NAT rules to $NFT_FILE (wan: $IFACE_WAN)"
cat > "$NFT_FILE" <<EOF
#!/usr/sbin/nft -f

flush ruleset

table ip nat {
  chain postrouting {
    type nat hook postrouting priority srcnat;
    oifname "$IFACE_WAN" masquerade
  }
}
EOF

log "Enabling and starting nftables"
systemctl enable --now nftables

log "Enabling IPv4 forwarding"
# Заменяем строку с net.ipv4.ip_forward = 0 на = 1 (как в isp.sh)
# Если строки нет — добавим в конец.
if grep -qE '^net\.ipv4\.ip_forward\s*=\s*0\s*$' /etc/net/sysctl.conf; then
  sed -i 's/net\.ipv4\.ip_forward\s*=\s*0/net.ipv4.ip_forward = 1/' /etc/net/sysctl.conf
elif grep -qE '^net\.ipv4\.ip_forward\s*=' /etc/net/sysctl.conf; then
  sed -i 's/^net\.ipv4\.ip_forward\s*=.*/net.ipv4.ip_forward = 1/' /etc/net/sysctl.conf
else
  echo 'net.ipv4.ip_forward = 1' >> /etc/net/sysctl.conf
fi

# Пробуем перезапустить сетевую подсистему как в исходнике.
log "Restarting network service"
systemctl restart network || true

log "Applying sysctl"
sysctl -w net.ipv4.ip_forward=1

log "Done."

