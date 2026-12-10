#!/bin/sh
# ============================================================================
# stop_awg.sh — полный откат. Интернет и настройки провайдера не трогаются.
# После этого роутер ведёт себя как стоковый.
# ============================================================================
AWGDIR="/var/config/awg"
WAN_IF="${WAN_IF:-br0}"
DNS_VIA_TUNNEL="${DNS_VIA_TUNNEL:-8.8.8.8 9.9.9.9 8.8.4.4}"

# 0. флаг «выключено вручную» — watchdog не должен мешать
echo 1 > "$AWGDIR/vpn.off"

# 1. демон (busybox может не иметь killall)
for p in $(pidof awg 2>/dev/null); do kill "$p" 2>/dev/null; done
sleep 1
for p in $(pidof awg 2>/dev/null); do kill -9 "$p" 2>/dev/null; done

# 2. интерфейс
ifconfig awg0 down 2>/dev/null

# 3. правила mangle (снять ссылку, потом саму цепочку)
i=0
while [ $i -lt 5 ] && iptables -t mangle -D PREROUTING -i "$WAN_IF" -j AWG_SPLIT 2>/dev/null; do
    i=$((i+1))
done
for d in $DNS_VIA_TUNNEL; do
    iptables -t mangle -D OUTPUT -d "$d" -j MARK --set-xmark 0x1 2>/dev/null
done
iptables -t mangle -F AWG_SPLIT 2>/dev/null
iptables -t mangle -X AWG_SPLIT 2>/dev/null

# 4. NAT
iptables -t nat -D POSTROUTING -o awg0 -j MASQUERADE 2>/dev/null

# 5. policy routing
ip rule del fwmark 0x1 table 100 2>/dev/null
ip route flush table 100 2>/dev/null

# 6. ipset и маршрут до туннельной подсети (после снятия ссылок)
ipset destroy ru_ips 2>/dev/null
VPN_NET="${VPN_NET:-100.64.0.0/10}"
ip route del "$VPN_NET" dev awg0 2>/dev/null

# 7. модуль
rmmod tun 2>/dev/null

# 8. автозапуск
if [ -f /var/config/run_test.sh ]; then
    mv /var/config/run_test.sh /var/config/run_test.sh.disabled
    echo "boot-хук отключён (run_test.sh.disabled)"
fi

echo "=== откат выполнен ==="
echo "файлы остались в $AWGDIR"
echo "вернуть автозапуск: mv /var/config/run_test.sh.disabled /var/config/run_test.sh"
echo "включить обратно:   sh $AWGDIR/start_awg.sh"
