# QUICK-KIT — AmneziaWG на TS-4022 / Tenda HG9 за один скрипт

Минимальный набор: **ничего собирать не нужно** — готовые бинари лежат в `bin/`
репозитория, ставит их один скрипт `install.ps1` из корня репо.

```
TS-4022/
├── install.ps1     ← единственный скрипт: ставит и управляет
├── bin/            ← tun.ko, awg, awgctl, toggle88 (готовые, BE MIPS soft-float)
├── src/scripts/    ← скрипты для роутера (route/start/stop/run_test/watchdog/…)
└── quick/README.md ← этот файл
```

## 4 шага

1. **Скачайте ZIP** репозитория (зелёная кнопка Code → Download ZIP), распакуйте.
2. **Положите** рядом с `install.ps1` ваш `.conf` из Amnezia («Показать конфиг»).
3. Откройте `install.ps1` блокнотом → впишите **свой** пароль суперпользователя
   роутера в строке `$Password = '...'` (у каждого свой — в репо его нет и не будет).
   Telnet должен быть включён в веб-морде (acl.asp → Telnet → Enable).
4. В PowerShell в этой папке:

   ```powershell
   .\install.ps1
   ```

Скрипт сам скачает список RU-подсетей, зальёт файлы на роутер (TFTP+md5),
поднимет туннель, включит сплит (RU напрямую / остальное в VPN для всей LAN),
поставит watchdog (автоподъём, если роутер прибьёт демон по памяти) и
URL-тумблер — и **напечатает ваши персональные URL** вкл/выкл/статус.

## Управление

```powershell
.\install.ps1 -Action off      # выключить (роутер стоковый, интернет напрямую)
.\install.ps1 -Action on       # включить
.\install.ps1 -Action status   # статус
.\install.ps1 -Action install -AutoStart   # + автозапуск после ребута роутера
```

Или просто браузером — работает с MacBook/телефона, без ключа, только из
домашней сети:

```
http://<IP роутера>:88/1     включить
http://<IP роутера>:88/0     выключить
http://<IP роутера>:88/s     статус (VPN: ON/OFF)
```

Ответ приходит через ~5–12 секунд (скрипту нужно примениться).

## Конфиденциальность

- Пароль роутера вводится/вписывается **только локально** — в репозитории его нет.
- Ключ тумблера не нужен: тумблер слушает только LAN и отвечает на короткие
  адреса `/1`, `/0`, `/s`.
- Ваш `.conf` (ключи VPN) никуда не отправляется, кроме вашего же роутера.

---

# ДАЙ ЭТО СВОЕЙ ЛЛМ (полный набор команд управления)

Ниже — законченный контекст и команды. Вставь этот блок своему ассистенту
(Copilot/ChatGPT/etc.), и он сможет управлять VPN без чтения остальных доков.

## Контекст устройства

- Роутер: Transservice TS-4022 = Tenda HG9 AC1200 (Ростелеком), Realtek RTL9607C,
  Linux 4.4.140 BE MIPS32r2, 114 МБ RAM, busybox 1.22.1 (нет `dd`, `od`, `base64`,
  `dmesg`, `timeout`; `sleep` — только целые секунды; `tail` — только `-n N`).
- AmneziaWG — **userspace**: демон `/var/config/awg/awg` (Go, soft-float) + модуль
  `tun.ko`. Конфиг `/var/config/awg/awg0.conf`, интерфейс `awg0`.
- Доступ: `telnet <IP роутера>` → логин `superadmin` → текстовое меню → пункт
  **`0`** → shell (`#`). Telnet включается в веб-морде (acl.asp). Одна сессия
  одновременно: если занято — отвечает `TELNET busy !!`, ждать 30–60 с.
- Всё хранится в `/var/config` (UBI). Rootfs не трогать. Провайдерские
  PON SN/LOID/PLOAM/MAC/PPPoE/TR-069 не менять — иначе санкции от ACS.

## Файлы на роутере (`/var/config/awg/`)

| Файл | Роль |
|---|---|
| `awg`, `awgctl`, `tun.ko`, `toggle88` | бинари: демон, UAPI-клиент, TUN-модуль, HTTP-тумблер |
| `awg0.conf` | конфиг VPN (ключи, endpoint, обфускация) |
| `tun_addr` | `TUN_ADDR=…/32` и `VPN_NET=…` (адрес интерфейса + подсеть пира) |
| `route.sh` | сплит: ipset + mangle MARK 0x1 + `ip rule fwmark 0x1 table 100` + MASQUERADE |
| `start_awg.sh` / `stop_awg.sh` | вкл / выкл (идемпотентны) |
| `watchdog.sh` | раз в минуту поднимает демона, если убит OOM-killer; не мешает ручному OFF (`vpn.off`) |
| `ru_ips.txt` / `ru_ips.restore` | список RU-подсетей (restore-формат ipset) |
| `custom_ru.txt` | пользовательские сети «напрямую» (переживает обновления списка) |
| `toggle88` | HTTP-тумблер :88 (`/1` вкл, `/0` выкл, `/s` статус, без ключа, LAN-only) |
| `awg.log` | лог демона + watchdog |
| `/var/config/run_test.sh` | boot-хук (rc35 вызывает при загрузке); `.disabled` = выкл |

## Команды по telnet (`#`)

```sh
# статус
/var/config/awg/awgctl show awg0            # handshake, transfer
ifconfig awg0; ip rule | grep 'fwmark 0x1'
cat /proc/net/dev | grep awg0               # счётчики RX/TX

# вкл / выкл
sh /var/config/awg/start_awg.sh             # перезапускает демон + сплит
sh /var/config/awg/stop_awg.sh              # полный откат (ставит vpn.off)

# логи
tail -n 30 /var/config/awg/awg.log          # grep -vE '^DEBUG' — только важное

# watchog / тумблер
pidof awg; pidof toggle88
sh /var/config/awg/watchdog.sh &            # если не запущен
/var/config/awg/toggle88 &                  # HTTP :88

# RU-список: обновить и перезагрузить без остановки туннеля
sh /var/config/awg/ru_update.sh             # или: sh /var/config/awg/split_reload.sh

# добавить сеть «напрямую»
echo '203.0.113.0/24' >> /var/config/awg/custom_ru.txt
sh /var/config/awg/route.sh
ipset test ru_ips 203.0.113.55              # проверить

# автозапуск при ребуте
cp /var/config/awg/run_test.sh /var/config/run_test.sh && chmod +x /var/config/run_test.sh
# выключить автозапуск:
mv /var/config/run_test.sh /var/config/run_test.sh.disabled

# полный откат
sh /var/config/awg/stop_awg.sh
```

## HTTP-тумблер (порт 88, только LAN)

```
turn=1 включить | turn=0 выключить | turn=s статус (старый формат, тоже работает;
новые короткие адреса: /1, /0, /s — без ключа)
Ответ: "VPN: ON" / "VPN: OFF" (через 5–12 с — нужно время примениться)
```

## Типовые аварии

| Симптом | Действие |
|---|---|
| VPN пропал, роутер не ребутился | watchdog поднимет ≤60 с; вручную: `start_awg.sh` |
| `TELNET busy !!` | подождать 30–60 с, повторить |
| handshake есть, сайтов нет | `sh /var/config/awg/route.sh`; `ip rule`, `iptables -t mangle -L AWG_SPLIT -v -n` |
| демон убит в `awg.log` без panic | это OOM-killer; лимит `GOMEMLIMIT=48MiB` уже в start_awg.sh |
| LAN потерял интернет полностью | `sh /var/config/awg/stop_awg.sh` — вернёт стоковый маршрут |

## Ограничения сборки (для пересборки при необходимости)

- `tun.ko` — только из вендорского дерева 4.4.140 (Realtek SDK) + 3 патча ABI из
  `src/patches/`; ванильный = kernel panic. vermagic `4.4.140 SMP mod_unload MIPS32_R2 32BIT`.
- Юзерленд: soft-float, CPU без FPU → в C-коде никакого `double`/`float`;
  Go: `GOOS=linux GOARCH=mips GOMIPS=softfloat CGO_ENABLED=0`.
- Файлы на роутер — только TFTP octet + сверка md5 (HTTP-многопоточкой портит).
