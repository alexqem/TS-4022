#!/bin/sh
# ============================================================================
# watchdog.sh — поднимает демон, если его убил OOM-killer или он упал сам.
# Запускается в фоне из run_test.sh (boot) и start_awg.sh. Один экземпляр.
# ============================================================================
AWGDIR="/var/config/awg"
LOG="$AWGDIR/awg.log"
PIDF="$AWGDIR/watchdog.pid"

# уже работает?
if [ -f "$PIDF" ] && [ -d "/proc/$(cat "$PIDF" 2>/dev/null)" ]; then
    exit 0
fi
echo $$ > "$PIDF"

while true; do
    # ручное выключение (stop_awg.sh ставит vpn.off) — не мешаем пользователю
    if [ -f "$AWGDIR/vpn.off" ]; then
        sleep 60; continue
    fi
    if ! pidof awg >/dev/null 2>&1; then
        echo "$(date) watchdog: демона нет — поднимаю" >> "$LOG"
        sh "$AWGDIR/start_awg.sh" >> "$LOG" 2>&1
        echo "$(date) watchdog: перезапуск выполнен" >> "$LOG"
    fi
    sleep 60
done
