---
name: amneziawg-ts4022
description: Безопасно поднять AmneziaWG прямо на роутере TS-4022 / Tenda HG9 (Ростелеком, Realtek RTL9607C, стоковая прошивка) без перепрошивки, без сброса конфига и без риска получить «кирпич» — с split-tunnel для всей LAN и откатом в одну команду.
---

# SKILL: AmneziaWG на TS-4022 / Tenda HG9 без риска «кирпича»

Этот скилл нужен, чтобы владелец такого же роутера (**Transservice TS-4022 = Tenda HG9
AC1200 = Rotek RX-33412 = Electra G22**, Realtek RTL9607C, прошивка Ростелекома) мог
безопасно прописать себе AmneziaWG прямо в роутер: без перепрошивки, без сброса
настроек, без потери существующих конфигов и без риска превратить устройство в
«кирпич». Всё ставится в постоянный раздел `/var/config` плюс один boot-хук, который
включается последним шагом и выключается одной командой; PON SN, LOID, PLOAM-пароль,
MAC-адреса, PPPoE и TR-069 не изменяются ни на одном шаге.

## 0. Жёсткие правила (не нарушать)

1. **Никакой перепрошивки, никакого сброса к заводским.** Точка.
2. **Не менять** PON SN, LOID, PLOAM, MAC, PPPoE, TR-069 — иначе оператор увидит подмену.
3. **Писать только в `/var/config`** (UBI, переживает ребут) и в boot-хук
   `/var/config/run_test.sh`. Rootfs не трогать.
4. **`tun.ko` только из вендорского дерева** ровно той же версии ядра (4.4.140) с
   тремя патчами из `src/patches/`. Модуль из ванильного дерева грузится без ошибок
   и вешает систему на первом `ioctl` — это главный способ получить «кирпич».
5. **Перед каждым шагом спрашивать себя: как откатить?** Откат — `stop_awg.sh`
   (всегда доступен, всегда работает, интернет не трогает).
6. **`loadavg` ~12 — норма.** Не принимать за деградацию.
7. **Порядок включения строгий:** сначала руками и с логами, только потом автозапуск.

## 1. Что понадобится

| Что | Зачем |
|---|---|
| Доступ к shell роутера (Telnet через веб-интерфейс → меню `superadmin` → `0`) | запуск команд |
| TFTP-сервер на ПК в той же LAN | единственный надёжный транспорт файлов |
| Linux/WSL с `mips-linux-gnu-gcc`, Go, soft-float musl | сборка трёх артефактов |
| Конфиг своего AmneziaWG-сервера (ключи, Endpoint, Jc/S1/S2/H1..H4) | `awg0.conf` |
| USB-TTL 3.3 В (по желанию) | UART-лог, если что-то пойдёт не так |

## 2. Собрать три файла

Подробные команды — `docs/02-build.md`. Кратко:

```sh
KERNEL=/path/to/rtl8198d-4.4-sdk/rtl8198/linux-4.4.x ./src/build/build_tunko.sh
./src/build/build_awg.sh
MUSL_SF=/path/to/musl-sf ./src/build/build_awgctl.sh
```

Обязательные проверки перед заливкой:

```sh
mips-linux-gnu-strings build-out/tunko/tun.ko | grep vermagic
#   → 4.4.140 SMP mod_unload MIPS32_R2 32BIT
file build-out/awg            # ELF 32-bit MSB, MIPS
objdump -d build-out/awgctl | grep -cP '\t(lwc1|swc1|mtc1|mfc1|cvt\.)'   # → 0
```

Любая проверка не прошла — **не заливать**, разбираться.

## 3. Залить на роутер (TFTP octet + md5)

```sh
# на роутере
mkdir -p /var/config/awg /dev/net
[ -c /dev/net/tun ] || mknod /dev/net/tun c 10 200
cd /var/config/awg
tftp
tftp> connect <IP ПК>
tftp> binary
tftp> get tun.ko
tftp> get awg
tftp> get awgctl
tftp> get awg0.conf
tftp> get route.sh
tftp> get start_awg.sh
tftp> get stop_awg.sh
tftp> get run_test.sh
tftp> quit
md5sum tun.ko awg awgctl          # сверить с ПК
```

Никогда не заливать бинарники HTTP-загрузчиком с несколькими соединениями — файлы
приходят битыми, а симптомы выглядят как «сломанный модуль/бинарь».

## 4. Заполнить конфиг

`/var/config/awg/awg0.conf` — по шаблону `src/scripts/awg0.conf.example`. Обязательно:
`PrivateKey`, `Address` (например `10.8.0.2/32`), `PublicKey` сервера, `Endpoint`
**IP:порт**, блок обфускации из конфига сервера, `PersistentKeepalive = 25`.

## 5. Проверить модуль отдельно (самый опасный шаг)

```sh
insmod /var/config/awg/tun.ko && echo OK
lsmod | grep tun
```

- Ошибка `invalid module format` → модуль не тот, **стоп**.
- `insmod` прошёл, но через 20–60 секунд перестал отвечать telnet/веб → ABI не
  совпал, процесс умер с `rtnl_lock`. Лечение: **выключить и включить питание**.
  Разбор — `docs/06-troubleshooting.md`.

Для пошаговой проверки TUN (open → `TUNSETIFF` → `TUNGETIFF` → netlink → epoll) есть
`src/scripts/mt.go` — печатает, на каком шаге всё сломалось.

## 6. Запустить туннель руками

```sh
sh /var/config/awg/start_awg.sh
/var/config/awg/awgctl show awg0        # handshake: Now / N seconds ago
ifconfig awg0                            # UP, адрес из Address, MTU 1420
```

Нет handshake → ключи/`Endpoint`/обфускация. Есть handshake, нет трафика → маршруты.

## 7. Включить split-tunnel

```sh
/var/config/awg/ru_update.sh             # скачать список RU-сетей (один раз)
sh /var/config/awg/route.sh              # ipset + mangle + policy routing
ip route get 8.8.8.8                     # → через awg0
ip route get <любой RU-адрес>            # → через WAN
iptables -t mangle -L AWG_SPLIT -v -n    # счётчики: RETURN vs MARK
```

Проверка с ПК: внешний IP = IP VPN; RU-сайт открывается напрямую.
Детали — `docs/04-split-tunnel.md`.

## 8. Только теперь автозапуск

```sh
cp /var/config/awg/run_test.sh /var/config/run_test.sh
chmod +x /var/config/run_test.sh
# перезагрузить и убедиться:
lsmod | grep tun; ps | grep -v grep | grep awg
/var/config/awg/awgctl show awg0
```

## 9. Откат (одна команда)

```sh
sh /var/config/awg/stop_awg.sh
```

Убивает демон, опускает `awg0`, снимает правила/NAT, выгружает `tun`, отключает
boot-хук. После ребута роутер — стоковый. Провайдерские настройки не тронуты.

## 10. Если что-то пошло не так

| Ситуация | Действие |
|---|---|
| Роутер перестал отвечать после `insmod` | питание; после загрузки — `stop_awg.sh` или удалить `run_test.sh` |
| Нет интернета после ребута | `sh /var/config/awg/stop_awg.sh` |
| `awgctl`: `Illegal instruction` | бинарь собран с hard-float кодом — пересобрать с патчем `04` |
| `tftp` принёс битый файл | перелить `binary`, сверить md5 |
| `timeout`/`dmesg`: not found | в busybox 1.22.1 их нет, использовать `( sleep N; kill $$ ) &` и `/dev/kmsg` |

Полные таблицы — `docs/06-troubleshooting.md` и `docs/07-mistakes.md`.

## 11. Чего не делать никогда

- не перепрошивать и не сбрасывать роутер «на всякий случай»;
- не менять PON/LOID/MAC/PPPoE/TR-069;
- не заливать бинарники по HTTP-многопоточкой;
- не запускать демон без лога;
- не собирать `tun.ko` из ванильного дерева;
- не использовать `double`/`float` в C-коде для этого роутера.
