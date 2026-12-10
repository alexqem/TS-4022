# Конфиг ядра и дерево исходников

## Файлы

| Файл | Что это |
|---|---|
| `kernel_config_4.4.140.config` | конфиг ядра, снятый с работающей прошивки (`/proc/config.gz` или recovery-раздел). Основа сборки: именно он задаёт ABI структур |

## Где взять дерево исходников

Нужны заголовки **вендорского** ядра Realtek 4.4.140 для RTL8198D/9607C, а не
ванильного. Варианты:

1. GPL-дроп прошивки вашего провайдера/производителя (Tenda/Rostelecom «GPL source»).
2. Публичное зеркало Realtek SDK для RTL8198D на 4.4.140, например
   `github.com/ProMix0/rtl8198d-4.4-sdk` (каталог `rtl8198/linux-4.4.x`).

Дерево должно быть **точно той же минорной версии** (`4.4.140`).

## Подготовка дерева (GPL-дроп неполный)

В дропе часто отсутствуют каталоги, на которые ссылается `Kconfig`. Перед сборкой
создать минимальные заглушки:

```sh
K=/path/to/linux-4.4.x
mkdir -p $K/drivers/char/aipc && printf 'menu "aipc stub"\nendmenu\n' > $K/drivers/char/aipc/Kconfig
mkdir -p $K/rtk_voip && printf 'menu "voip stub"\nendmenu\n' > $K/rtk_voip/Kconfig
# при необходимости — arch/mips/realtek/Kconfig
```

Вендорский кросс-компилятор из дропа (`mips-linux-uclibc-xgcc`) обычно не работает
(битые симлинки) — используется системный `mips-linux-gnu-`. Для ABI важны
**заголовки и конфиг**, а не версия компилятора.

## Три обязательных патча

Лежат в `../patches/`, применяются автоматически в `../build/build_tunko.sh`.
Без них модуль либо не работает, либо валит систему — подробности в
`docs/07-mistakes.md` (пп. 5, 8) и `docs/02-build.md`.

## Как проверить, что дерево «то»

```sh
# vermagic собранного модуля
mips-linux-gnu-strings tun.ko | grep vermagic
# ожидается: 4.4.140 SMP mod_unload MIPS32_R2 32BIT
```

Дополнительная сверка: сравнить `struct net_device`/`struct sock` из дерева с
`vmlinux` из прошивки (`readelf --debug-dump=info vmlinux | grep -A2 ...`) либо
прогнать микролестницу `src/scripts/mt.go` на устройстве: она падает на первом же
несовпадении офсетов.
