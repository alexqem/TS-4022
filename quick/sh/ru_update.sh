#!/bin/sh
# ============================================================================
# ru_update.sh — обновление списка российских подсетей (для split-tunnel).
# Ставить в cron раз в неделю:  0 4 * * 1 sh /var/config/awg/ru_update.sh
#
# Источники:
#   1) antifilter summru.lst — простой список CIDR (используется по умолчанию)
#   2) amnezia-ip.json из https://github.com/lib4u/amnezia-tunneling-ru
#      (более полный, но JSON — парсить на ПК, на роутере нет jq)
# Скачивает список, приводит к restore-формату, перезагружает ipset.
# ============================================================================
AWGDIR="/var/config/awg"
TMP="$AWGDIR/ru_ips.new"
CUR="$AWGDIR/ru_ips.txt"
LOG="$AWGDIR/awg.log"

URL1="https://antifilter.download/list/summru.lst"
URL2="https://community.antifilter.download/list/summru.lst"

fetch() {
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --max-time 60 -o "$TMP" "$1"
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 60 -O "$TMP" "$1"
    else
        return 1
    fi
}

fetch "$URL1" || fetch "$URL2"

if [ -s "$TMP" ] && grep -q '\.' "$TMP"; then
    # привести к restore-формату ipset
    sed -n 's/^[[:space:]]*\([0-9][0-9./]*\)[[:space:]]*$/add ru_ips \1/p; s/^add ru_ips /add ru_ips /p' \
        "$TMP" > "$CUR.new"
    mv "$CUR.new" "$CUR"
    echo "$(date) ru_ips обновлён: $(wc -l < "$CUR") сетей" >> "$LOG"
    sh "$AWGDIR/split_reload.sh" >> "$LOG" 2>&1
else
    echo "$(date) ru_ips скачать не удалось, оставляю старый" >> "$LOG"
    rm -f "$TMP"
fi
