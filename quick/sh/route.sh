#!/bin/sh
# ============================================================================
# route.sh — split-tunnel: RU-подсети напрямую, всё остальное через awg0.
# Идемпотентен: можно запускать повторно (после смены конфига/списка RU).
#   RU_FILE        список сетей: либо restore-формат ("add ru_ips <CIDR>"),
#                  либо по одной CIDR-сети в строке (по умолчанию ru_ips.txt)
#   TUN_ADDR       адрес интерфейса; по умолчанию из файла tun_addr
#                  (TUN_ADDR=10.8.0.2/32) или из Address в awg0.conf
#   VPN_NET        подсеть туннеля (CGNAT-диапазон Amnezia)
#   DNS_VIA_TUNNEL DNS-серверы, которые тоже уводим в туннель
#   WAN_IF         интерфейс LAN-моста (обычно br0)
#   TABLE          номер таблицы policy routing
# ============================================================================
AWGDIR="/var/config/awg"
CONF="$AWGDIR/awg0.conf"
RU_FILE="${RU_FILE:-$AWGDIR/ru_ips.txt}"
[ -s "$RU_FILE" ] || RU_FILE="$AWGDIR/ru_ips.restore"

# необязательный файл с адресом интерфейса: tun_addr → TUN_ADDR=10.8.0.2/32
[ -f "$AWGDIR/tun_addr" ] && . "$AWGDIR/tun_addr"

SET="${SET:-ru_ips}"
VPN_NET="${VPN_NET:-100.64.0.0/10}"
DNS_VIA_TUNNEL="${DNS_VIA_TUNNEL:-8.8.8.8 9.9.9.9 8.8.4.4}"
WAN_IF="${WAN_IF:-br0}"
TABLE="${TABLE:-100}"

TUN_ADDR="${TUN_ADDR:-$(awk '/^[ \t]*Address[ \t]*=/{print $3; exit}' "$CONF" 2>/dev/null)}"
TUN_ADDR="${TUN_ADDR%%/*}"
# запасной вариант: адрес, который уже стоит на интерфейсе
[ -n "$TUN_ADDR" ] || TUN_ADDR=$(ifconfig awg0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p')
if [ -z "$TUN_ADDR" ]; then
    echo "нет Address в $CONF, нет $AWGDIR/tun_addr и не задан TUN_ADDR — выход"; exit 1
fi

# --- 1. интерфейс ---
ifconfig awg0 "$TUN_ADDR" netmask 255.255.255.255 up 2>/dev/null
ifconfig awg0 mtu 1420 2>/dev/null

# --- 2. подсеть туннеля всегда через awg0 ---
ip route replace "$VPN_NET" dev awg0

# --- 3. пересоздать mangle-цепочку (сначала снять ссылки на ipset) ---
iptables -t mangle -D PREROUTING -i "$WAN_IF" -j AWG_SPLIT 2>/dev/null
iptables -t mangle -F AWG_SPLIT 2>/dev/null
iptables -t mangle -X AWG_SPLIT 2>/dev/null

# --- 4. ipset со списком RU-сетей ---
# NB: у ipset v7.5 «restore» не создаёт набор сам — сначала создаём его
# (-exist нужен именно ПЕРЕД командой), затем загружаем список.
ipset destroy "$SET" 2>/dev/null
ipset -exist create "$SET" hash:net family inet maxelem 262144
if grep -q "^add $SET" "$RU_FILE" 2>/dev/null; then
    ipset -exist restore < "$RU_FILE"
else
    ipset create "$SET" hash:net family inet maxelem 262144
    while read -r net; do
        case "$net" in ''|\#*) continue;; esac
        ipset add "$SET" "$net" -exist
    done < "$RU_FILE"
fi
echo "ipset $SET: $(ipset list "$SET" 2>/dev/null | grep -c '^[0-9]*\.') сетей"

# --- 4b. пользовательские исключения: custom_ru.txt (одна CIDR-сеть в строке) ---
# переживает пересоздание основного списка (ru_update.sh / install.ps1)
if [ -s "$AWGDIR/custom_ru.txt" ]; then
    n=0
    while read -r net; do
        case "$net" in ''|\#*) continue;; esac
        ipset add "$SET" "$net" -exist 2>/dev/null && n=$((n+1))
    done < "$AWGDIR/custom_ru.txt"
    echo "custom_ru.txt: добавлено $n сетей"
fi

# --- 5. mangle: пометить всё, что не RU, и не уходит в сам туннель ---
iptables -t mangle -N AWG_SPLIT 2>/dev/null
iptables -t mangle -F AWG_SPLIT
iptables -t mangle -A AWG_SPLIT -d "$VPN_NET" -j RETURN
[ -s "$RU_FILE" ] && \
    iptables -t mangle -A AWG_SPLIT -m set --match-set "$SET" dst -j RETURN
iptables -t mangle -A AWG_SPLIT -j MARK --set-xmark 0x1
iptables -t mangle -C PREROUTING -i "$WAN_IF" -j AWG_SPLIT 2>/dev/null || \
    iptables -t mangle -A PREROUTING -i "$WAN_IF" -j AWG_SPLIT

# --- 6. DNS самого роутера -> тоже в туннель ---
for d in $DNS_VIA_TUNNEL; do
    iptables -t mangle -C OUTPUT -d "$d" -j MARK --set-xmark 0x1 2>/dev/null || \
        iptables -t mangle -A OUTPUT -d "$d" -j MARK --set-xmark 0x1
done

# --- 7. policy routing: fwmark 1 -> отдельная таблица -> default в awg0 ---
ip rule del fwmark 0x1 table "$TABLE" 2>/dev/null
ip rule add fwmark 0x1 table "$TABLE"
ip route replace default dev awg0 table "$TABLE"

# --- 8. NAT в туннель ---
iptables -t nat -C POSTROUTING -o awg0 -j MASQUERADE 2>/dev/null || \
    iptables -t nat -A POSTROUTING -o awg0 -j MASQUERADE

echo "split-tunnel активен: RU — напрямую, остальное — через awg0 ($TUN_ADDR)"
