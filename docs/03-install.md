# 03. Установка на роутер

Все шаги идемпотентны и обратимы. Ничего, кроме `/var/config`, не меняется.

## 1. Доступ к shell

В веб-интерфейсе роутера включить Telnet: страница управления доступом
(`acl.asp`) → «Telnet» = Enable → применить.

Далее: `telnet <IP роутера>` → логин `superadmin` → появится текстовое меню →
пункт **`0`** (shell) → приглашение `#`. Из этого shell всё и делаем.

> Пароль администратора/суперадмина берётся из вашего бэкапа конфига или из
> документации на конкретную прошивку. В репозитории их нет и быть не должно.

Если веб-интерфейс не пускает — не долбиться логинами (rate limit), подождать
1–2 минуты.

## 2. Подготовить каталог

```sh
mkdir -p /var/config/awg /dev/net
[ -c /dev/net/tun ] || mknod /dev/net/tun c 10 200
chmod 600 /dev/net/tun
df -h /var/config          # нужно ~5 МБ свободного
```

## 3. Перелить файлы (TFTP, только octet)

На ПК поднять TFTP-сервер с каталогом, где лежат собранные файлы, затем на роутере:

```sh
cd /var/config/awg
tftp
tftp> connect <IP ПК>
tftp> binary            # ОБЯЗАТЕЛЬНО: иначе netascii и бинарники портятся
tftp> get tun.ko
tftp> get awg
tftp> get awgctl
tftp> get awg0.conf
tftp> get route.sh
tftp> get start_awg.sh
tftp> get stop_awg.sh
tftp> get run_test.sh
tftp> quit
```

Сверить md5 **на обеих сторонах**:

```sh
md5sum tun.ko awg awgctl
```

Не совпало — файл битый, перелить. HTTP-загрузка с многопоточным клиентом на этом
роутере калечит файлы (сервер без `Range`), поэтому только TFTP octet.

## 4. Заполнить конфиг

```sh
vi /var/config/awg/awg0.conf     # или залить готовый
```

Шаблон — `src/scripts/awg0.conf.example`. Из Amnezia берутся: `PrivateKey`,
`Address`, `PublicKey` сервера, `PresharedKey` (если есть), `Endpoint`, и блок
обфускации (`Jc/Jmin/Jmax/S1/S2/H1..H4`, у новых серверов также `I1..I5`).

`Endpoint` лучше указывать **IP:порт**, а не доменное имя: резолв в статическом
`awgctl`/`awg` на этом роутере ненадёжен.

## 5. Загрузить модуль и проверить TUN

```sh
insmod /var/config/awg/tun.ko && echo OK
lsmod | grep tun
```

Если `insmod` вернул ошибку — **не продолжать**, модуль не тот (vermagic/ABI).
Никаких повторных попыток «на удачу»: неверный модуль роняет систему.

## 6. Запустить туннель вручную

```sh
sh /var/config/awg/start_awg.sh
```

Скрипт: грузит `tun.ko` (если нужно), создаёт `/dev/net/tun`, поднимает демон в
фоне с логом, ждёт UAPI-сокет, применяет конфиг, вызывает `route.sh`, печатает
статус.

Проверки:

```sh
./awgctl show awg0                # handshake: должно быть "Now"/"N seconds ago"
./awgctl show awg0 transfer       # счётчики растут
ifconfig awg0                     # UP, адрес из Address, MTU 1420
ip rule | grep 100
```

Туннель поднят, но LAN ещё ходит напрямую — маршрутизацией занимается
`04-split-tunnel.md`.

## 7. Последовательность для параноиков

1. `insmod` → `lsmod` (модуль жив, система жива).
2. демон вручную + `awgctl show` (handshake есть).
3. `route.sh` + проверка `ip route get` с роутера.
4. проверка с ПК (внешний IP = IP VPN).
5. только теперь boot-хук (`05-autostart.md`).

Любой шаг упал — `sh /var/config/awg/stop_awg.sh` и разбор по
`06-troubleshooting.md`.
