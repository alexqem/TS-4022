# AmneziaWG на **TS-4022 / Tenda HG9** (Ростелеком) — без перепрошивки и без риска «кирпича»

**Коротко:** этот репозиторий позволяет безопасно прописать AmneziaWG (WireGuard с обфускацией) прямо в роутер **Transservice TS-4022 = Tenda HG9 AC1200 = Rotek RX-33412 = Electra G22** на стоковой прошивке Ростелекома — **без перепрошивки, без сброса к заводским, без изменения PON SN / LOID / PLOAM / MAC / PPPoE / TR-069**, без потери текущих настроек и с откатом в одну команду. Всё ставится в постоянный раздел `/var/config` + автозапуск по boot-хуку; выключили хук — роутер снова стоковый. Трафик LAN идёт через VPN, российские подсети — напрямую (split-tunnel).

> Ставьте на свой страх и риск: любая работа с ядром и `insmod` может уронить роутер в клин. Ниже описан путь, который **проверен на живом устройстве**, но у вас может быть другая версия прошивки. Провайдерские идентификаторы не трогаются ни на одном шаге.

[🇬🇧 In one line](#english-summary)

## Статус

Проверено на живом устройстве (прошивка `V4.0.0-240112`, ядро `4.4.140 SMP BE MIPS32r2`):

| Компонент | Результат |
|---|---|
| `tun.ko` из вендорского дерева + 3 ABI-правки | `insmod` OK, TUN-лестница проходит целиком |
| `awg` (userspace amneziawg-go) | демон работает, handshake с сервером есть, трафик идёт |
| `awgctl` (musl soft-float, без `double`) | `show`/`setconf`/`showconf` работают |
| Split-tunnel | RU-подсети → напрямую, остальное → в туннель, egress = IP VPN |
| Автозапуск + откат | `run_test.sh` в `/var/config`, откат `stop_awg.sh` |

## Содержание

| Документ | О чём |
|---|---|
| **[quick/](quick/)** | **Минимальный набор для установки за 5 минут** (бинари + install.ps1 + команды для ЛЛМ) |
| [QUICKSTART.md](QUICKSTART.md) | Пошагово: ZIP → свой `.conf` → `install.ps1` |
| [docs/index.md](docs/index.md) | Карта репозитория, порядок чтения, 30-секундный обзор |
| [docs/01-hardware.md](docs/01-hardware.md) | Платформа и что из неё следует для сборки (BE, soft-float, ABI) |
| [docs/02-build.md](docs/02-build.md) | Сборка `tun.ko`, `awg`, `awgctl` — все команды |
| [docs/03-install.md](docs/03-install.md) | Доступ к shell, перенос файлов, установка, проверка |
| [docs/04-split-tunnel.md](docs/04-split-tunnel.md) | ipset + mangle + policy routing, обновление списка RU |
| [docs/05-autostart.md](docs/05-autostart.md) | Boot-хук, порядок загрузки, полный откат |
| [docs/06-troubleshooting.md](docs/06-troubleshooting.md) | Симптом → причина → лечение (таблица) |
| [docs/07-mistakes.md](docs/07-mistakes.md) | 30 грабель, собранных на реальных падениях |
| [SKILL.md](SKILL.md) | **Пошаговый безопасный сценарий** для владельца такого же роутера |
| [src/](src/) | Исходники: патчи ядра, конфиг ядра, скрипты, сборочные команды |

## Быстрый старт (без сборки)

**Самый быстрый путь — папка [`quick/`](quick/)**: готовые бинари + один скрипт,
ничего собирать не нужно (подробности — [`quick/README.md`](quick/README.md)):

```powershell
cd quick
# положите рядом с install.ps1 свой .conf из Amnezia и впишите пароль роутера
.\install.ps1                # установить и включить (RU напрямую, остальное через VPN)
.\install.ps1 -Action off    # выключить — интернет напрямую, роутер стоковый
.\install.ps1 -Action on     # включить снова
.\install.ps1 -Action status # что сейчас
```

Установщик напечатает персональные URL-тумблера вкл/выкл — работают из браузера
с любого устройства в вашей сети, включая MacBook.

## Быстрый старт (ZIP всего репозитория)

```powershell
# скачайте ZIP репозитория, распакуйте, положите рядом свой .conf (конфиг Amnezia)
# в install.ps1 впишите пароль суперадмина роутера, затем:
.\install.ps1                # установить и включить (RU напрямую, остальное через VPN)
.\install.ps1 -Action off    # выключить — интернет напрямую, роутер стоковый
.\install.ps1 -Action on     # включить снова
.\install.ps1 -Action status # что сейчас
```

Подробности и шаги — [QUICKSTART.md](QUICKSTART.md). Сборка из исходников — ниже.

## Быстрый старт (сборка из исходников)

```sh
git clone <этот-репозиторий> && cd TS-4022
# 1. Собрать три артефакта (см. docs/02-build.md):
#    tun.ko (BE MIPS), awg (Go softfloat), awgctl (musl soft-float, без double)
# 2. Залить на роутер через TFTP octet + сверить md5 (docs/03-install.md)
# 3. Заполнить awg0.conf своими ключами, запустить:
sh /var/config/awg/start_awg.sh
# 4. Убедиться, что работает, и только потом включить автозапуск:
cp /var/config/awg/run_test.sh /var/config/run_test.sh
```

## Что НЕ делает этот репозиторий

- Не перепрошивает и не сбрасывает роутер.
- Не меняет PON SN, LOID, PLOAM-пароль, MAC-адреса, PPPoE, TR-069.
- Не редактирует файлы в squashfs/rootfs — только `/var/config` (UBI, переживает ребут).
- Не требует разборки корпуса и UART (но UART поможет, если что-то пойдёт не так).

## Состав `src/`

```
src/kernel/    конфиг ядра устройства (4.4.140, BE) + как получить вендорское дерево
src/patches/   3 патча заголовков ядра (ABI) + 1 патч amneziawg-tools (убрать double)
src/build/     готовые сборочные скрипты (tun.ko, awg, awgctl)
src/scripts/   рабочие скрипты для роутера (start/stop/route/boot-hook/update)
```

## English summary

Userspace AmneziaWG on a stock ISP-locked Realtek RTL9607C GPON router: no reflash, no
factory reset, no provider-identifier changes. Everything lives in the persistent
`/var/config` plus one boot hook. The hard parts — matching the vendor kernel's struct
ABI for `tun.ko` and avoiding hard-float `double` code on an FPU-less soft-float
userland — are documented with the exact patches and commands.

---

#Роутер #TS-4022 #Ростелеком #Tenda #HG9 #AC1200 #AmneziaWG #WireGuard #split-tunnel #MIPS #RTL8198D #GPON #прошивка #VPN
