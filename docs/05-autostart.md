# 05. Автозапуск и откат

## Boot-хук

Прошивка при загрузке выполняет `/etc/init.d/rc35`. Он уже вызывает
`/var/config/run_test.sh`, если тот существует и исполняем — это единственная точка
входа, которую мы используем. Rootfs не трогаем.

```sh
cp /var/config/awg/run_test.sh /var/config/run_test.sh
chmod +x /var/config/run_test.sh
```

Что делает `run_test.sh`:

1. если `tun` не загружен — `insmod /var/config/awg/tun.ko`;
2. создаёт `/dev/net/tun` (c 10 200);
3. поднимает демон **в фоне** с `GOMAXPROCS=1 WG_PROCESS_FOREGROUND=1
   LOG_LEVEL=verbose`, лог в `/var/config/awg/awg.log`;
4. ждёт UAPI-сокет `/var/run/amneziawg/awg0.sock` (до 10 с);
5. применяет `awgctl setconf awg0 awg0.conf`;
6. запускает `route.sh` (сплит-туннель).

Хук никогда не блокирует загрузку: при любой ошибке он просто выходит, интернет
остаётся провайдерским.

## Проверка после ребута

```sh
lsmod | grep tun
ps | grep -v grep | grep awg
/var/config/awg/awgctl show awg0
tail -20 /var/config/awg/awg.log
```

## Откат

```sh
sh /var/config/awg/stop_awg.sh
```

Скрипт: убивает `awg`, опускает `awg0`, снимает `MASQUERADE`, выгружает `tun`,
переименовывает `/var/config/run_test.sh` в `.disabled`. После ребута роутер ведёт
себя как стоковый.

Полное удаление (файлы остаются, но не используются) — `rm -rf /var/config/awg`.

Обратное включение без перезагрузки:

```sh
mv /var/config/run_test.sh.disabled /var/config/run_test.sh
sh /var/config/awg/start_awg.sh
```

## Если после ребута «пропал интернет»

Это не откат прошивки — просто маршруты/правила остались, а демон не поднялся
(например, VPN-сервер недоступен). Лечение:

```sh
sh /var/config/awg/stop_awg.sh
```

Правила `mangle`/`ip rule` живут до перезагрузки или до `route.sh`; `stop_awg.sh`
опускает интерфейс, после чего помеченные пакеты просто уходят по основной таблице.
