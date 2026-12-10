#!/bin/sh
# ============================================================================
# stop_awg.sh — полный откат. Интернет и настройки провайдера не трогаются.
# После этого роутер ведёт себя как стоковый.
# ============================================================================
AWGDIR="/var/config/awg"

killall awg 2>/dev/null
sleep 1

ifconfig awg0 down 2>/dev/null

iptables -t nat -D POSTROUTING -o awg0 -j MASQUERADE 2>/dev/null
iptables -t nat -D POSTROUTING -s 0.0.0.0/0 -o awg0 -j MASQUERADE 2>/dev/null

ip rule del fwmark 0x1 table 100 2>/dev/null
ip route flush table 100 2>/dev/null

iptables -t mangle -D PREROUTING -i br0 -j AWG_SPLIT 2>/dev/null
iptables -t mangle -F AWG_SPLIT 2>/dev/null
iptables -t mangle -X AWG_SPLIT 2>/dev/null

ipset destroy ru_ips 2>/dev/null
ip route del 100.64.0.0/10 dev awg0 2>/dev/null

rmmod tun 2>/dev/null

if [ -f /var/config/run_test.sh ]; then
    mv /var/config/run_test.sh /var/config/run_test.sh.disabled
    echo "boot-хук отключён (run_test.sh.disabled)"
fi

echo "=== откат выполнен ==="
echo "файлы остались в $AWGDIR"
echo "вернуть автозапуск: mv /var/config/run_test.sh.disabled /var/config/run_test.sh"
echo "удалить полностью:  rm -rf $AWGDIR"
