# 02. Сборка

Нужно три артефакта. Все собираются на Linux (удобно в WSL Ubuntu).

| Артефакт | Что это | Стек |
|---|---|---|
| `tun.ko` | модуль `/dev/net/tun` | C, **вендорское** дерево 4.4.140, BE MIPS32r2 |
| `awg` | демон amneziawg-go | Go, `GOARCH=mips GOMIPS=softfloat CGO_ENABLED=0` |
| `awgctl` | клиент UAPI | C, musl **soft-float**, без `double` |

Зависимости (Ubuntu): `build-essential git golang gcc-mips-linux-gnu python3
musl-tools curl`. Кросс-gcc для MIPS BE: `mips-linux-gnu-gcc` (12.x подходит,
endianness совпадает с ядром).

---

## 1. `tun.ko`

### Где взять дерево

Нужны **заголовки того ядра, что реально работает на роутере**. Ванильное
`linux-4.4.140` не годится: `struct net_device` у Realtek шире, а
`CONFIG_MODVERSIONS` в прошивке выключен — модуль загрузится и убьёт систему при
первом `ioctl`.

Источник: GPL-дроп Realtek SDK для RTL8198D на 4.4.140 (мирот: `rtl8198d-4.4-sdk`,
каталог `rtl8198/linux-4.4.x`). Дерево нужно подготовить: в нём отсутствуют
`drivers/char/aipc`, `rtk_voip`, иногда `arch/mips/realtek` — перед `make` создать
пустые `Kconfig`-заглушки; вендорский `mips-linux-uclibc-xgcc` не работает — берём
системный `mips-linux-gnu-`.

### Сборка

```sh
KERNEL=/path/to/rtl8198d-4.4-sdk/rtl8198/linux-4.4.x \
  ./src/build/build_tunko.sh
```

Скрипт делает всё сам: применяет три патча ABI из `src/patches/`, кладёт
`src/kernel/kernel_config_4.4.140.config` (конфиг с живой прошивки), проверяет
`SMP`/`MIPS32_R2`/`MODVERSIONS`, делает `modules_prepare`, собирает модуль из копии
`tun.c` без дубля `tun_get_socket`, печатает vermagic.

### Что должно получиться

```
ELF 32-bit MSB relocatable, MIPS, MIPS32 rel2
vermagic=4.4.140 SMP mod_unload MIPS32_R2 32BIT
```

Три патча — это и есть весь «секрет» работоспособного модуля:

| Патч | Правка | Без неё |
|---|---|---|
| `01-sock-struct-proto.patch` | убрать `stream_memory_read` из `struct proto`, `sk_pacing_shift` из `struct sock` | зависание на `open("/dev/net/tun")` без oops |
| `02-skbuff-private-pad.patch` | `__u8 __rtk_pad[128]` в private-хвост `struct sk_buff` | порча памяти на RX |
| `03-wireless-ext-defbool.patch` | `CONFIG_WIRELESS_EXT` → `def_bool y` | `net_device` от `netdev_ops` до `broadcast` уезжает на −8 байт |

---

## 2. `awg` (демон)

```sh
git clone https://github.com/amnezia-vpn/amneziawg-go
cd amneziawg-go
GOOS=linux GOARCH=mips GOMIPS=softfloat CGO_ENABLED=0 \
  go build -trimpath -ldflags="-s -w" -o awg ./
```

Проверка размера/типа: `file awg` → `ELF 32-bit MSB executable, MIPS`.
`CGO_ENABLED=0` гарантирует отсутствие FPU-инструкций и внешних зависимостей.

---

## 3. `awgctl`

```sh
git clone https://github.com/amnezia-vpn/amneziawg-tools
cd amneziawg-tools
git apply /path/to/src/patches/04-awgctl-no-double.patch
make PLATFORM=linux \
     CC="musl-gcc -msoft-float -march=mips32r2" \
     CFLAGS="-O2 -fPIC -msoft-float -march=mips32r2 -isystem <sysroot>/include" \
     LDLIBS="-static -no-pie" wg
```

`musl-gcc` нужен свой: обёртка над кросс-gcc со `-specs` от **soft-float** musl
(пересобранного из исходников с `-msoft-float`). Готовые `mips-linux-musl-cross`
дают soft-float musl, но их `libgcc.a` — hard-float.

### Обязательная проверка после сборки

```sh
readelf -A awgctl | grep ABI_FP          # должно быть: Soft float
objdump -d awgctl > /tmp/a.asm
grep -cP '\t(lwc1|swc1|ldc1|sdc1|mtc1|mfc1|cvt\.[sdwl]|div\.[sd])' /tmp/a.asm
```

Ноль — идеально. Если не ноль, проверить, **вызываются** ли эти функции:

```sh
grep -n 'jal.*<__divdf3>' /tmp/a.asm      # должно быть пусто
```

Патч `04` убирает из `show.c`/`config.c` единственные `double`-места
(`"%.2f KiB"` и `"%.2f seconds"`), поэтому hard-float хелперы остаются в бинаре, но
не вызываются. `readelf -A` при этом **не является доказательством** — он смотрит
на флаги ELF, а не на реальные инструкции (см. `07-mistakes.md`, п. 6).

---

## 4. Итоговый набор для роутера

```
/var/config/awg/
├── tun.ko              ← из шага 1
├── awg                 ← из шага 2
├── awgctl              ← из шага 3
├── awg0.conf           ← свои ключи, см. src/scripts/awg0.conf.example
├── route.sh            ← сплит-туннель
├── start_awg.sh        ← ручной запуск
├── stop_awg.sh         ← откат
├── run_test.sh         ← boot-хук
├── split_reload.sh
├── ru_update.sh
└── ru_ips.txt          ← список RU-подсетей (создаётся скриптом)
```
