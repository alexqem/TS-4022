# 06. Диагностика: симптом → причина → лечение

## Главное правило

**Любая деградация юзерленда после `insmod`/запуска — это клин сети.**
Признаки: `insmod` прошёл, лог пустой, а через 20–60 секунд перестают работать
telnet/HTTP (TCP-соединение принимается, ответа нет). Причина — процесс умер,
держа `rtnl_lock`. Лечение одно: **питание** (кнопка/вилка). Никаких попыток
«достучаться» — вы уже не достучитесь.

## Таблица

| Симптом | Причина | Что делать |
|---|---|---|
| `insmod: invalid module format` | vermagic не совпал (нет `SMP`/`MIPS32_R2`) или файл битый | сверить `strings tun.ko \| grep vermagic`, пересчитать md5 |
| `insmod` OK, но `lsmod` пуст и всё живо | модуль собрался из чужого дерева с `MODVERSIONS on` | пересобрать (см. `02-build.md`) |
| `open("/dev/net/tun")` висит / `-EBUSY` | ABI `struct proto`/`struct sock` (патч 01) или `/dev/net/tun` не создан | применить патчи 01/03, пересобрать, `mknod /dev/net/tun c 10 200` |
| `ioctl(TUNSETIFF)` → `EINVAL` | неверный номер ioctl (`0xd0` вместо `0x400454d2`) или интерфейс уже занят | сверить с `include/uapi/linux/if_tun.h`; `ifconfig awg0 down` |
| ядро oops в `tun_chr_ioctl` на `dev->dev_addr` | модуль из ванильного дерева | пересобрать из вендорского |
| `awg` живёт, `awgctl` «Cannot find device» | демон не создал интерфейс (ошибка TUN) | `cat /var/config/awg/awg.log` |
| handshake нет | неверные ключи/обфускация, `Endpoint` — домен, который не резолвится, UDP заблокирован | указать `IP:порт`, сверить `Jc/S1/S2/H1..H4` с сервером, `PersistentKeepalive = 25` |
| handshake есть, трафика нет | нет маршрута/правила/`MASQUERADE` | `route.sh`, затем `iptables -t nat -L POSTROUTING -v -n` |
| LAN не ходит в VPN, а роутер ходит | правила висят на неверном мосту | `iwconfig`/`brctl show` → задать `WAN_IF` |
| RU-сайты не открываются | пустой/битый `ru_ips.txt` | `ipset list ru_ips \| head`, `ru_update.sh` |
| `Illegal instruction` (exit 132) у C-бинаря | hard-float код / hard-float `libgcc` | `02-build.md` → патч 04 + проверка `objdump` |
| **демон `awg` умирает через часы работы** | **OOM-killer**: RSS растёт до ~72 МБ, при 114 МБ RAM ядро убивает демона (в kmsg: `cwmpClient invoked oom-killer`) | `GOMEMLIMIT=48MiB GOGC=40 GODEBUG=madvdontneed=1` в start_awg.sh + `watchdog.sh` поднимает демона за ≤1 мин |
| VPN пропал, а роутер не ребутился, LAN не ходит в VPN | демон мёртв, а правила mangle/rule остались → чёрная дыра | watchdog сам поднимет; срочно: `start_awg.sh` или URL `?turn=1` |
| `Segmentation fault` у «правильного» бинаря | файл порчен при передаче (HTTP без Range, tftp netascii) | перелить TFTP `binary`, сверить md5 |
| `timeout: applet not found` | в busybox 1.22.1 нет `timeout` | самоубийство subshell: `( sleep 10; kill $$ ) &` |
| `dmesg: applet not found` | нет `dmesg` | `cat /dev/kmsg` (с таймером) или `/var/config/syslogd.txt` |
| загрузка «подвисла» | хук делает что-то блокирующее | все шаги хука — с таймаутами/`&`, проверять логи |
| `loadavg` 10–15 | **базовая норма** для этого роутера | не считать признаком деградации |
| после ребута туннеля нет | нет `/var/config/run_test.sh` | `05-autostart.md` |
| после ребута интернета нет | хук упал, а правила/маршрут в таблице остались | `stop_awg.sh` |

## Инструменты на устройстве

```sh
cat /var/config/awg/awg.log          # лог демона (verbose)
cat /proc/loadavg                    # норма ~12
ip rule; ip route show table 100
iptables -t mangle -L AWG_SPLIT -v -n
iptables -t nat -L POSTROUTING -v -n | grep awg0
ipset list ru_ips | head
cat /proc/net/dev | grep awg0        # счётчики RX/TX
cat /dev/kmsg                        # сообщения ядра (читать с таймером!)
```

## Микролестница для проверки модуля

Если нужно понять, на каком шаге ломается TUN, есть `src/scripts/mt.go` — маленькая
Go-программа, которая пошагово делает `open → ioctl(TUNSETIFF) → ioctl(TUNGETIFF) →
netlink → epoll → goroutine` и печатает `OK/FAIL` на каждом шаге. Собирается тем же
`GOOS=linux GOARCH=mips GOMIPS=softfloat CGO_ENABLED=0`. Полезна, чтобы отличить
«модуль плохой» от «демон плохой».

## UART (последний рубеж)

Плата разведена под serial: `console=ttyS0,115200 8N1`, 3.3 В. USB-TTL даёт полный
лог загрузки и паники — единственный способ увидеть, что было до клина, если
`/var/config` не успел ничего записать.
