#!/bin/sh
# ============================================================================
# start_awg.sh — ручной запуск AmneziaWG (без перезагрузки)
# Идемпотентен: если демон уже работает, перезапускает его.
# ============================================================================
AWGDIR="/var/config/awg"
LOG="$AWGDIR/awg.log"
CONF="$AWGDIR/awg0.conf"

[ -x "$AWGDIR/awg" ] || { echo "нет $AWGDIR/awg"; exit 1; }
[ -f "$CONF" ] || { echo "нет $CONF — заполните по src/scripts/awg0.conf.example"; exit 1; }
rm -f "$AWGDIR/vpn.off"

for p in $(pidof awg 2>/dev/null); do kill "$p" 2>/dev/null; done
sleep 1

if ! lsmod | grep -qw tun; then
    insmod "$AWGDIR/tun.ko" || { echo "insmod не удался — стоп, разбор в docs/06"; exit 1; }
fi

mkdir -p /dev/net /var/run/amneziawg
[ -c /dev/net/tun ] || mknod /dev/net/tun c 10 200
chmod 600 /dev/net/tun
rm -f /var/run/amneziawg/awg0.sock

# Ограничение памяти Go-рунтима: без него RSS растёт до ~72 МБ и OOM-killer
# убивает демона (роутер: 114 МБ RAM, провайдерский cwmpClient ест своё).
GOMAXPROCS=1 GOGC=40 GOMEMLIMIT=48MiB GODEBUG=madvdontneed=1 \
LOG_LEVEL=verbose WG_PROCESS_FOREGROUND=1 \
    "$AWGDIR/awg" -f awg0 >>"$LOG" 2>&1 &

i=0
while [ $i -lt 10 ] && [ ! -S /var/run/amneziawg/awg0.sock ]; do sleep 1; i=$((i+1)); done

"$AWGDIR/awgctl" setconf awg0 "$CONF" && echo "конфиг применён"
[ -f "$AWGDIR/route.sh" ] && sh "$AWGDIR/route.sh"

echo "=== статус ==="
"$AWGDIR/awgctl" show awg0 2>&1 | grep -i -E 'interface|handshake|transfer'
ifconfig awg0 2>&1 | head -3

# watchdog: поднимет демон, если его убьёт OOM-killer или он упадёт сам
sh "$AWGDIR/watchdog.sh" >/dev/null 2>&1 &

