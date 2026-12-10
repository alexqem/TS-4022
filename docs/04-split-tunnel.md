# 04. Split-tunnel: RU напрямую, остальное в VPN

## Идея

Три независимых механизма, каждый делает одно:

1. **`ipset ru_ips`** — множество CIDR российских сетей (`src/scripts/route.sh`).
2. **`mangle` + `MARK 0x1`** — всё, что пришло с LAN-моста и **не** попало в `ru_ips`,
   помечается.
3. **`ip rule fwmark 0x1 → table 100`** → в таблице 100 `default dev awg0`.
   Плюс `MASQUERADE` на `awg0`, чтобы роутер был шлюзом для LAN.

Пакеты в `ru_ips` возвращаются (`RETURN`) — они идут по основной таблице, то есть
через WAN, как обычно. Ничего в конфигурации провайдера не меняется.

```
LAN (br0) → PREROUTING → AWG_SPLIT
                          ├─ dst 100.64.0.0/10  → RETURN (сам туннель)
                          ├─ dst ∈ ru_ips       → RETURN (напрямую)
                          └─ иначе              → MARK 0x1
                                                   ↓
                              ip rule fwmark 0x1 → table 100 → default dev awg0
```

## Запуск

```sh
sh /var/config/awg/route.sh
```

Параметры (переменные окружения, менять в скрипте не надо):
`RU_FILE`, `SET`, `VPN_NET`, `DNS_VIA_TUNNEL`, `WAN_IF`, `TABLE`, `TUN_ADDR`
(по умолчанию берётся из `Address` в `awg0.conf`).

## Список RU-сетей

В репозитории списка нет — он генерируемый (13 тысяч строк) и обновляется ежедневно.
Берите готовый:

- **[`amnezia-ip.json`](https://github.com/lib4u/amnezia-tunneling-ru/releases/download/latest/amnezia-ip.json)**
  из проекта [`lib4u/amnezia-tunneling-ru`](https://github.com/lib4u/amnezia-tunneling-ru) —
  ~12 800 CIDR всего RU-сегмента, обновляется автоматически из `v2fly/geoip` (это тот
  формат, из которого делался рабочий список на роутере);
- `https://antifilter.download/list/summru.lst` — простой список CIDR, удобен для
  автозагрузки прямо на роутере (`ru_update.sh`, в cron).

```sh
sh /var/config/awg/ru_update.sh      # раз в неделю, из cron
```

Скрипт тянет список суммарных RU-подсетей, заменяет `ru_ips.txt` и перезагружает
ipset без перезапуска туннеля (`split_reload.sh` → `route.sh`).

Формат `ru_ips.txt` — restore-формат ipset:

```
add ru_ips 5.8.0.0/23
add ru_ips 31.13.144.0/21
```

Скрипт принимает и «голый» список CIDR (по одному в строке) — сам определит.
Если у вас есть `amnezia-ip.json`, конвертируйте его на ПК в список CIDR и
положите как `ru_ips.txt`.

## Проверка

```sh
# маршрут для конкретного адреса
ip route get 8.8.8.8            # должно уйти в awg0 (через table 100)
ip route get 77.88.55.66        # RU-адрес — через WAN

# счётчики правил: видно, сколько пакетов ушло напрямую и сколько в туннель
iptables -t mangle -L AWG_SPLIT -v -n

# принадлежность адреса множеству
ipset test ru_ips 77.88.55.66
```

С ПК: внешний IP должен быть **IP вашего VPN-сервера**, а не провайдерский.
Для RU-сайта — наоборот, провайдерский.

## Частые грабли

- **`awg0` должен быть UP с адресом из `Address`.** `setconf` адрес не применяет —
  это делает `route.sh`.
- **Мост не `br0`** — посмотреть `brctl show` / `ip link` и задать `WAN_IF`.
- **DNS.** Если роутер раздаёт LAN свои DNS, их тоже надо пометить
  (`DNS_VIA_TUNNEL`), иначе запросы утекают к провайдеру в обход туннеля.
- **`ipset restore` медленный** на этом CPU (~13 тыс. сетей, пара секунд) — это
  нормально, не считать зависанием.
- **`iptables -C` перед `-A`** во всех правилах: повторный запуск не плодит дубли.
