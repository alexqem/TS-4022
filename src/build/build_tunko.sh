#!/bin/bash
# ============================================================================
# tun.ko для TS-4022 / Tenda HG9 AC1200 (Realtek RTL9607C, Linux 4.4.140, BE MIPS32r2)
#
# ВАЖНО: собирать ТОЛЬКО из вендорского дерева ядра, которое соответствует
# прошивке (GPL-дроп RTL8198D). Ванильное 4.4.140 даёт рабочий на вид модуль,
# который убивает роутер при первом ioctl(TUNSETIFF) — ABI структур не совпадает,
# а CONFIG_MODVERSIONS в этом ядре выключен и ничего не проверяет.
#
# Использование:
#   KERNEL=/path/to/rtl8198d-4.4-sdk/rtl8198/linux-4.4.x ./build_tunko.sh
# Результат: $OUT/tun.ko
# ============================================================================
set -e

KERNEL="${KERNEL:?укажите KERNEL=путь к вендорскому дереву linux-4.4.x}"
CROSS="${CROSS:-mips-linux-gnu-}"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${OUT:-$REPO/build-out/tunko}"
CFG="$REPO/src/kernel/kernel_config_4.4.140.config"

[ -f "$KERNEL/Makefile" ] || { echo "ОШИБКА: нет дерева ядра в $KERNEL"; exit 1; }
command -v "${CROSS}gcc" >/dev/null || { echo "ОШИБКА: нет ${CROSS}gcc"; exit 1; }

echo "== 1/5 патчи заголовков (ABI) =="
for p in "$REPO"/src/patches/0[1-3]-*.patch; do
    if (cd "$KERNEL" && git apply --check "$p" 2>/dev/null); then
        (cd "$KERNEL" && git apply "$p"); echo "  применил $(basename "$p")"
    else
        echo "  пропуск $(basename "$p") (уже применён или нет git)"
    fi
done

echo "== 2/5 конфиг устройства =="
cp "$CFG" "$KERNEL/.config"
# oldconfig в урезанном вендорском дереве может сбросить опции, влияющие на ABI
for o in CONFIG_SMP CONFIG_CPU_MIPS32_R2; do
    sed -i "/^# $o is not set$/d;/^$o=/d" "$KERNEL/.config"
    echo "$o=y" >> "$KERNEL/.config"
done
sed -i 's/^CONFIG_TUN=.*$/# CONFIG_TUN is not set/' "$KERNEL/.config"
(cd "$KERNEL" && make ARCH=mips CROSS_COMPILE="$CROSS" olddefconfig >/dev/null 2>&1)

grep -q '^# CONFIG_MODVERSIONS is not set' "$KERNEL/.config" || {
    echo "ОШИБКА: в конфиге включён CONFIG_MODVERSIONS — модуль не загрузится. Стоп."; exit 1; }
grep -q '^CONFIG_SMP=y' "$KERNEL/.config" || { echo "ОШИБКА: пропал CONFIG_SMP"; exit 1; }
grep -q '^CONFIG_CPU_MIPS32_R2=y' "$KERNEL/.config" || { echo "ОШИБКА: пропал CONFIG_CPU_MIPS32_R2"; exit 1; }

echo "== 3/5 modules_prepare =="
(cd "$KERNEL" && make ARCH=mips CROSS_COMPILE="$CROSS" -j"$(nproc)" modules_prepare >/dev/null)

echo "== 4/5 копия tun.c без дубля tun_get_socket =="
# При CONFIG_TUN=n в if_tun.h есть static inline tun_get_socket(), а в tun.c —
# обычное определение => конфликт. Убираем определение из копии.
mkdir -p "$OUT"
python3 - "$KERNEL/drivers/net/tun.c" "$OUT/tun.c" <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
s = open(src).read()
i = s.find('struct socket *tun_get_socket(struct file *file)')
if i != -1:
    j = s.find('EXPORT_SYMBOL_GPL(tun_get_socket);', i)
    if j != -1:
        s = s[:i] + s[j + len('EXPORT_SYMBOL_GPL(tun_get_socket);'):]
open(dst, 'w').write(s)
PY
echo 'obj-m := tun.o' > "$OUT/Makefile"

echo "== 5/5 сборка модуля =="
(cd "$KERNEL" && make ARCH=mips CROSS_COMPILE="$CROSS" M="$OUT" modules)

echo "== проверки =="
file "$OUT/tun.ko" | head -1
echo -n "vermagic: "; "${CROSS}strings" "$OUT/tun.ko" | grep -m1 vermagic
echo -n "md5: "; md5sum "$OUT/tun.ko" | cut -d' ' -f1
echo "Ожидается vermagic: 4.4.140 SMP mod_unload MIPS32_R2 32BIT"
echo "Готово: $OUT/tun.ko"
