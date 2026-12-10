#!/bin/sh
# ============================================================================
# start_awg.sh — ручной запуск AmneziaWG (без перезагрузки)
# ============================================================================
AWGDIR="/var/config/awg"
LOG="$AWGDIR/awg.log"
CONF="$AWGDIR/awg0.conf"

[ -x "$AWGDIR/awg" ] || { echo "нет $AWGDIR/awg"; exit 1; }

if ! lsmod | grep -q " tun "; then
    insmod "$AWGDIR/tun.ko" || { echo "insmod не удался — стоп, разбор в docs/06"; exit 1; }
fi

mkdir -p /dev/net /var/run/amneziawg
[ -c /dev/net/tun ] || mknod /dev/net/tun c 10 200
chmod 600 /dev/net/tun
rm -f /var/run/amneziawg/awg0.sock

[ -f "$CONF" ] || { echo "нет $CONF — заполните по src/scripts/awg0.conf.example"; exit 1; }

GOMAXPROCS=1 LOG_LEVEL=verbose WG_PROCESS_FOREGROUND=1 \
    "$AWGDIR/awg" -f awg0 >>"$LOG" 2>&1 &

i=0
while [ $i -lt 20 ] && [ ! -S /var/run/amneziawg/awg0.sock ]; do sleep 0.5; i=$((i+1)); done

"$AWGDIR/awgctl" setconf awg0 "$CONF" && echo "конфиг применён"
[ -f "$AWGDIR/route.sh" ] && sh "$AWGDIR/route.sh"

echo "=== статус ==="
"$AWGDIR/awgctl" show awg0 2>/dev/null | head -20
ifconfig awg0
