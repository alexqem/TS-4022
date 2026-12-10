# 01. Платформа и её последствия

## Железо/софт

| Параметр | Значение |
|---|---|
| Модели | Transservice **TS-4022** = **Tenda HG9 AC1200** = Rotek RX-33412 = Electra G22 |
| SoC | Realtek **RTL9607C** (Formosa); ядро отчитывается как **RTL8198D** |
| CPU | MIPS interAptiv, 2 ядра × 2 VPE, 1150 MHz |
| RAM | 114 MB |
| Ядро | Linux **4.4.140 SMP, big-endian, MIPS32r2**, `CONFIG_MODVERSIONS` **выключен** |
| Юзерленд | **soft-float**, uClibc/musl-подобное окружение |
| BusyBox | 1.22.1, **нет** `dd`, `od`, `base64`, `dmesg`, `timeout` |
| Постоянный раздел | `/var/config` (UBI) — то, что переживает ребут |
| Остальное | squashfs/rootfs только для чтения → правки только через `/var/config` |

## Что из этого следует

### 1. Big-endian MIPS32r2 для ядра и модулей

`ARCH=mips CROSS_COMPILE=mips-linux-gnu-` (Ubuntu-тулчейн по умолчанию BE).
Модуль обязан иметь vermagic **`4.4.140 SMP mod_unload MIPS32_R2 32BIT `** (с хвостовым
пробелом) — иначе `insmod` его отвергнет.

### 2. ABI модуля НЕ проверяется

`CONFIG_MODVERSIONS` выключен → ядро не сверяет CRC символов и **размеры структур**.
Модуль, собранный из «почти такого же» дерева, загрузится успешно и убьёт систему
позже — при первом обращении к полю, смещение которого не совпало.
Отсюда правило: **только вендорское дерево ядра + сверка структур**.

### 3. Юзерленд soft-float и без FPU

- Go: `GOOS=linux GOARCH=mips GOMIPS=softfloat CGO_ENABLED=0`.
- C: компилировать с `-msoft-float` **и** не использовать `double`/`float` вообще —
  `libgcc` у готовых кросс-тулчейнов часто собран hard-float, и тогда
  `(double)x / n` или `printf("%.2f")` притащат COP1-инструкции → `SIGILL`
  (см. `07-mistakes.md`, п. 29).

### 4. Диагностика ограничена

`dmesg` нет. Доступно: `/dev/kmsg` (читать с самоубийством процесса, `timeout` в
busybox отсутствует), файл `/var/config/syslogd.txt` (может быть устаревшим),
UART-консоль 115200 8N1 (`console=ttyS0,115200`) при наличии USB-TTL.

### 5. Почему userspace, а не kernel-модуль WireGuard

Ядро 4.4 + отсутствие в GPL-дропе нужных кусков = сборка `wireguard.ko`/`amneziawg.ko`
и борьба с ABI. Userspace `amneziawg-go` работает через `/dev/net/tun`, ему нужен
только `tun.ko` (один компактный модуль), и обфускация AmneziaWG в нём уже есть.
Цена — весь трафик проходит через один поток в юзерспейсе (на этом CPU хватает
до ~100 Мбит/с с `GOMAXPROCS=1`).

## Диагностические адреса (справочно)

- `TUNSETIFF = 0x800454ca`, `TUNGETIFF = 0x400454d2` — на MIPS BE считать из
  `include/uapi/linux/if_tun.h` целевого дерева, не угадывать.
- `/proc/net/dev`, `ip route get <ip>`, `ipset test <set> <ip>` — основной набор
  проверок маршрутизации.
