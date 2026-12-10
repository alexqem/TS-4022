#!/bin/sh
# ============================================================================
# run_test.sh — boot-хук: кладётся в /var/config/run_test.sh
# Вызывается из /etc/init.d/rc35 на каждой загрузке.
# Никогда не блокирует загрузку: при ошибке просто выходит.
# ОТКАТ: sh /var/config/awg/stop_awg.sh
# ============================================================================
AWGDIR="/var/config/awg"
LOG="$AWGDIR/awg.log"
CONF="$AWGDIR/awg0.conf"

[ -d "$AWGDIR" ] || exit 0
[ -x "$AWGDIR/awg" ] || exit 0

# 1. tun.ko
if ! lsmod | grep -q " tun "; then
    insmod "$AWGDIR/tun.ko" 2>>"$LOG" || exit 0
fi

# 2. /dev/net/tun
mkdir -p /dev/net
[ -c /dev/net/tun ] || mknod /dev/net/tun c 10 200
chmod 600 /dev/net/tun

# 3. демон + конфиг
[ -f "$CONF" ] || exit 0

mkdir -p /var/run/amneziawg
rm -f /var/run/amneziawg/awg0.sock
# Ограничение памяти Go-рунтима (иначе OOM-killer убивает awg, см. docs/06)
GOMAXPROCS=1 GOGC=40 GOMEMLIMIT=48MiB GODEBUG=madvdontneed=1 \
LOG_LEVEL=verbose WG_PROCESS_FOREGROUND=1 \
    "$AWGDIR/awg" -f awg0 >>"$LOG" 2>&1 &

i=0
while [ $i -lt 10 ] && [ ! -S /var/run/amneziawg/awg0.sock ]; do
    sleep 1; i=$((i+1))
done

"$AWGDIR/awgctl" setconf awg0 "$CONF" >>"$LOG" 2>&1 && \
    echo "$(date) awg0 up (config applied)" >>"$LOG"

# 4. IP + маршруты + NAT + сплит
[ -f "$AWGDIR/route.sh" ] && sh "$AWGDIR/route.sh" >>"$LOG" 2>&1

# 5. watchdog (автоподъём демона) и HTTP-тумблер на :88 (если установлен)
sh "$AWGDIR/watchdog.sh" >/dev/null 2>&1 &
[ -x "$AWGDIR/toggle88" ] && "$AWGDIR/toggle88" >/dev/null 2>&1 &

exit 0
