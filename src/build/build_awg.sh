#!/bin/bash
# ============================================================================
# awg — демон amneziawg-go для TS-4022 / Tenda HG9 (soft-float, MIPS BE)
# Использование: ./build_awg.sh [каталог-куда-положить]
# ============================================================================
set -e
SRC="${SRC:-$HOME/build/amneziawg-go}"
OUT="${1:-$(cd "$(dirname "$0")/../.." && pwd)/build-out}"

[ -d "$SRC" ] || { echo "ОШИБКА: нет исходников в $SRC (git clone https://github.com/amnezia-vpn/amneziawg-go)"; exit 1; }
mkdir -p "$OUT"

export PATH="/usr/local/go/bin:$PATH"
export GOOS=linux GOARCH=mips GOMIPS=softfloat CGO_ENABLED=0
export GOFLAGS=-trimpath

cd "$SRC"
go build -ldflags="-s -w" -o "$OUT/awg" ./

echo "== проверки =="
file "$OUT/awg" | head -1
echo -n "md5: "; md5sum "$OUT/awg" | cut -d' ' -f1
echo "Готово: $OUT/awg"
