#!/bin/bash
# ============================================================================
# toggle88 — сборка HTTP-тумблера для роутера (soft-float musl, без FPU-кода)
# ============================================================================
set -e
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
MUSL_SF="${MUSL_SF:?укажите MUSL_SF=каталог soft-float musl}"
CROSS="${CROSS:-mips-linux-gnu-}"
OUT="${OUT:-$REPO/build-out}"

mkdir -p "$OUT"
WRAP="$OUT/musl-gcc-sf"
cat > "$WRAP" <<EOF
#!/bin/sh
exec ${CROSS}gcc -specs "$MUSL_SF/lib/musl-gcc.specs" "\$@"
EOF
chmod +x "$WRAP"

"$WRAP" -O2 -Wall -msoft-float -march=mips32r2 -static -no-pie \
    -o "$OUT/toggle88" "$REPO/src/tools/toggle88.c"

echo "== проверки =="
file "$OUT/toggle88" | head -1
mips-linux-gnu-objdump -d "$OUT/toggle88" > "$OUT/toggle88.asm"
echo -n "FP-инструкций (должно быть 0): "
grep -cP '\t(lwc1|swc1|ldc1|sdc1|mtc1|mfc1|cvt\.[sdwl]|div\.[sd])' "$OUT/toggle88.asm" || true
echo -n "md5: "; md5sum "$OUT/toggle88" | cut -d' ' -f1
echo "Готово: $OUT/toggle88"
