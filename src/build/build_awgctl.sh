#!/bin/bash
# ============================================================================
# awgctl — клиент UAPI amneziawg-tools, soft-float musl, БЕЗ double/float.
#
# Требуется свой soft-float musl (MUSL_SF) и кросс-gcc mips-linux-gnu.
# Собрать musl:
#   git clone git://git.musl-libc.org/musl && cd musl
#   ./configure --target=mips-linux-musl --disable-shared \
#       CFLAGS="-msoft-float -march=mips32r2 -EB" && make install
#   (затем сгенерировать specs-файл musl-gcc, см. musl/README)
#
# ВАЖНО: libgcc системного кросс-gcc собран hard-float. Любой double/float в коде
# потянет его рутины с COP1 -> SIGILL на роутере. Поэтому патч 04 обязателен.
# ============================================================================
set -e
SRC="${SRC:-$HOME/build/amneziawg-tools}"
MUSL_SF="${MUSL_SF:?укажите MUSL_SF=каталог soft-float musl (там lib/libc.a и lib/musl-gcc.specs)}"
CROSS="${CROSS:-mips-linux-gnu-}"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${OUT:-$REPO/build-out}"
SYSROOT="${SYSROOT:-$MUSL_SF}"

[ -d "$SRC/src" ] || { echo "ОШИБКА: нет исходников в $SRC (git clone https://github.com/amnezia-vpn/amneziawg-tools)"; exit 1; }
mkdir -p "$OUT"

echo "== 1/3 патч «убрать double» =="
(cd "$SRC" && git apply --check "$REPO/src/patches/04-awgctl-no-double.patch" 2>/dev/null && \
    git apply "$REPO/src/patches/04-awgctl-no-double.patch" && echo "  применён") || \
    echo "  уже применён (пропуск)"

echo "== 2/3 сборка =="
# обёртка musl-gcc со soft-float specs
WRAP="$OUT/musl-gcc-sf"
cat > "$WRAP" <<EOF
#!/bin/sh
exec ${CROSS}gcc -specs "$MUSL_SF/lib/musl-gcc.specs" "\$@"
EOF
chmod +x "$WRAP"

echo '#define RUNSTATEDIR "/var/run"' > "$OUT/runstatedir.h"

cd "$SRC"
make clean >/dev/null 2>&1 || true
make PLATFORM=linux \
     CC="$WRAP -msoft-float -march=mips32r2" \
     CFLAGS="-O2 -fPIC -msoft-float -march=mips32r2 -isystem $SYSROOT/include -I$OUT -Iuapi/linux -include $OUT/runstatedir.h" \
     LDLIBS="-static -no-pie" \
     wg 2>&1 | grep -v 'uses -mhard-float' || true
cp wg "$OUT/awgctl"

echo "== 3/3 проверки (обязательные) =="
file "$OUT/awgctl" | head -1
readelf -A "$OUT/awgctl" | grep -i ABI_FP || true
objdump -d "$OUT/awgctl" > "$OUT/awgctl.asm"
echo -n "FP-инструкций всего: "
grep -cP '\t(lwc1|swc1|ldc1|sdc1|mtc1|mfc1|dmtc1|dmfc1|cvt\.[sdwl]|div\.[sd])' "$OUT/awgctl.asm" || true
echo -n "вызовов __divdf3/__floatundidf (должно быть 0): "
grep -cE 'jal.*<__(divdf3|floatundidf|floatdidf|adddf3|muldf3)>' "$OUT/awgctl.asm" || true
echo -n "md5: "; md5sum "$OUT/awgctl" | cut -d' ' -f1
echo "Готово: $OUT/awgctl"
