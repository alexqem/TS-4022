# ============================================================================
# install.ps1 — AmneziaWG на роутере TS-4022 / Tenda HG9 (Ростелеком).
#
#   .\install.ps1              # установка из папки: ваш .conf + bin/ + скрипты
#   .\install.ps1 -Action on   # включить VPN
#   .\install.ps1 -Action off  # выключить (полный откат)
#   .\install.ps1 -Action status
#   .\install.ps1 -AutoStart   # установить + включить автозапуск при перезагрузке
#
# Требования: Windows PowerShell 5.x, роутер в LAN, Telnet включён в веб-морде
# (страница управления доступом / acl.asp -> Telnet = Enable).
# Файл с паролем роутера — не выкладывать в интернет.
# ============================================================================

param(
    [ValidateSet('install', 'on', 'off', 'status')]
    [string]$Action = 'install',
    [string]$RouterIP = '192.168.0.1',
    [string]$TelnetUser = 'superadmin',
    [string]$Password = 'ПОМЕНЯЙ-МЕНЯЯ',   # пароль суперпользователя роутера (у каждого свой)
    [string]$ToggleKey = '',               # ключ URL-тумблера; пусто = сгенерировать/переиспользовать
    [switch]$AutoStart
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Root      = $PSScriptRoot
$BinDir    = Join-Path $Root 'bin'
$ScriptDir = Join-Path $Root 'sh'
if (-not (Test-Path $ScriptDir)) { $ScriptDir = Join-Path $Root 'src\scripts' }
$WanIf     = 'br0'

# ----------------------------------------------------------------------------
# Telnet (минимальный клиент)
# ----------------------------------------------------------------------------
$script:Stream = $null
$script:Client = $null
$script:Buf    = New-Object System.Text.StringBuilder

function Connect-Telnet {
    $script:Client = New-Object System.Net.Sockets.TcpClient
    $script:Client.Connect($RouterIP, 23)
    $script:Stream = $script:Client.GetStream()
    $script:Buf.Length = 0

    Write-Host "Подключаюсь к $RouterIP (telnet)..."
    $acc = Wait-Telnet @('login:', 'busy') 12
    if ($acc -match 'busy') {
        throw "Telnet занят прошлой сессией. Подождите 30-60 секунд и запустите снова."
    }
    Send-Telnet $TelnetUser
    Wait-Telnet @('assword') 10 | Out-Null
    Send-Telnet $Password
    Wait-Telnet @('Enter the option') 20 | Out-Null
    Send-Telnet '0'
    Start-Sleep -Milliseconds 1500
    Wait-Telnet @('(^|\r?\n)#') 20 | Out-Null
    Write-Host "Shell готов."
}

function Disconnect-Telnet {
    if ($script:Stream) {
        try { Send-Telnet 'exit' } catch {}
        try { $script:Client.Close() } catch {}
        $script:Stream = $null; $script:Client = $null
    }
}

function Send-Telnet {
    param([string]$Line)
    $b = [System.Text.Encoding]::ASCII.GetBytes($Line + "`r`n")
    $script:Stream.Write($b, 0, $b.Length)
    Start-Sleep -Milliseconds 250
}

function Read-Chunk {
    $buf = New-Object byte[] 4096
    if (-not $script:Stream.DataAvailable) { return $null }
    $n = $script:Stream.Read($buf, 0, $buf.Length)
    if ($n -le 0) { return $null }
    $out = New-Object byte[] $n
    $j = 0; $i = 0
    while ($i -lt $n) {
        if ($buf[$i] -eq 255 -and $i + 2 -lt $n) {
            $cmd = $buf[$i + 1]; $opt = $buf[$i + 2]
            try {
                if ($cmd -eq 253) { $script:Stream.Write([byte[]](255, 252, $opt), 0, 3) }   # DO -> WONT
                elseif ($cmd -eq 251) { $script:Stream.Write([byte[]](255, 254, $opt), 0, 3) } # WILL -> DONT
            } catch {}
            $i += 3
        } else {
            $out[$j] = $buf[$i]; $j++; $i++
        }
    }
    if ($j -gt 0) {
        $text = [System.Text.Encoding]::UTF8.GetString($out, 0, $j)
        [void]$script:Buf.Append($text)
        return $text
    }
    return $null
}

function Wait-Telnet {
    param([string[]]$Patterns, [int]$TimeoutSec = 20)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        [void](Read-Chunk)
        $acc = $script:Buf.ToString()
        foreach ($p in $Patterns) {
            if ($acc -match $p) { return $acc }
        }
        Start-Sleep -Milliseconds 150
    }
    $tail = $script:Buf.ToString()
    $tail = $tail.Substring([Math]::Max(0, $tail.Length - 250))
    throw "Таймаут ожидания [$($Patterns -join ', ')]. Хвост ответа: $tail"
}

function Invoke-Telnet {
    param([string]$Cmd, [int]$TimeoutSec = 150)
    $marker = "__Q{0}__" -f (Get-Random -Minimum 1000 -Maximum 99999)
    $script:Buf.Length = 0
    Send-Telnet ("echo {0}; {1}" -f $marker, $Cmd)
    $out = Wait-Telnet @('(^|\r?\n)#') $TimeoutSec
    if ($out.Contains($marker)) { $out = ($out -split [regex]::Escape($marker))[-1] }
    $out = ($out -split "\r?\n" | Where-Object { $_.Trim() -and $_.Trim() -ne '#' }) -join "`n"
    $script:Buf.Length = 0
    return $out
}

# ----------------------------------------------------------------------------
# TFTP-сервер (роутер сам забирает файлы с ПК)
# ----------------------------------------------------------------------------
$script:TftpJob = $null

function Start-TftpServer {
    param([string]$DocRoot)
    $sb = {
        param($Root)
        $u = New-Object System.Net.Sockets.UdpClient(69)
        $u.Client.ReceiveTimeout = 400
        while ($true) {
            try {
                $ep = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
                $d = $u.Receive([ref]$ep)
                if ($d.Length -gt 4 -and $d[1] -eq 1) {
                    $nul = [Array]::IndexOf($d, [byte]0, 2)
                    if ($nul -lt 0) { continue }
                    $name = [System.Text.Encoding]::ASCII.GetString($d, 2, $nul - 2)
                    $path = Join-Path $Root $name
                    if (-not (Test-Path $path)) {
                        $msg = [System.Text.Encoding]::ASCII.GetBytes("file not found")
                        $err = New-Object byte[] (4 + $msg.Length + 1)
                        $err[0] = 0; $err[1] = 5; $err[2] = 0; $err[3] = 1
                        [Array]::Copy($msg, 0, $err, 4, $msg.Length)
                        [void]$u.Send($err, $err.Length, $ep)
                        continue
                    }
                    $data = [System.IO.File]::ReadAllBytes($path)
                    $block = 0; $pos = 0
                    while ($true) {
                        $block++
                        $seg = [Math]::Min(512, $data.Length - $pos)
                        $pkt = New-Object byte[] (4 + $seg)
                        $pkt[0] = 0; $pkt[1] = 3
                        $pkt[2] = [byte](($block -shr 8) -band 255); $pkt[3] = [byte]($block -band 255)
                        if ($seg -gt 0) { [Array]::Copy($data, $pos, $pkt, 4, $seg) }
                        $tries = 0; $ack = $null
                        do {
                            [void]$u.Send($pkt, $pkt.Length, $ep)
                            $tries++
                            try {
                                $ab = $u.Receive([ref]$ep)
                                if ($ab.Length -ge 4 -and $ab[1] -eq 4) { $ack = $ab }
                            } catch { $ack = $null }
                        } while (($null -eq $ack -or (($ack[2] * 256 + $ack[3]) -ne $block)) -and $tries -lt 25)
                        if ($null -eq $ack) { break }
                        $pos += $seg
                        if ($seg -lt 512) { break }
                    }
                }
            } catch { Start-Sleep -Milliseconds 60 }
        }
    }
    $script:TftpJob = Start-Job -ScriptBlock $sb -ArgumentList $DocRoot
}

function Stop-TftpServer {
    if ($script:TftpJob) {
        Stop-Job $script:TftpJob -ErrorAction SilentlyContinue
        Remove-Job $script:TftpJob -Force -ErrorAction SilentlyContinue
        $script:TftpJob = $null
    }
}

function Get-LocalIP {
    $u = New-Object System.Net.Sockets.UdpClient
    $u.Connect($RouterIP, 69)
    $ip = $u.Client.LocalEndPoint.Address.ToString()
    $u.Close()
    return $ip
}

# ----------------------------------------------------------------------------
# Загрузка файла на роутер + проверка md5
# ----------------------------------------------------------------------------
function Upload-ToRouter {
    param([string]$LocalPath, [string]$RemoteName)
    $md5 = (Get-FileHash -Path $LocalPath -Algorithm MD5).Hash.ToLower()

    Send-Telnet 'cd /var/config/awg'
    Start-Sleep -Milliseconds 300
    Send-Telnet 'tftp'
    Wait-Telnet @('tftp>') 10 | Out-Null
    Send-Telnet "connect $PCIP"
    Wait-Telnet @('tftp>') 10 | Out-Null
    Send-Telnet 'binary'
    Wait-Telnet @('tftp>') 10 | Out-Null
    Send-Telnet "get $RemoteName"
    Start-Sleep -Seconds 2
    Send-Telnet 'quit'
    Wait-Telnet @('(^|\r?\n)#') 20 | Out-Null
    $script:Buf.Length = 0

    # у роутерного tftp вывод «Received ...» нестабилен — проверяем результат md5
    $deadline = (Get-Date).AddSeconds(120)
    while ((Get-Date) -lt $deadline) {
        $r = Invoke-Telnet "md5sum /var/config/awg/$RemoteName" 30
        if ($r -match $md5) {
            Write-Host ("  [OK] {0,-16} {1} байт, md5 совпал" -f $RemoteName, (Get-Item $LocalPath).Length)
            return
        }
        Start-Sleep -Seconds 3
    }
    throw "md5 у $RemoteName так и не совпал; последний ответ роутера: $r"
}

# ----------------------------------------------------------------------------
# Конфиг: адрес/подсеть туннеля из .conf
# ----------------------------------------------------------------------------
function Read-ConfAddress {
    param([string]$Path)
    $text = [System.IO.File]::ReadAllText($Path)
    if ($text -match '(?m)^\s*Address\s*=\s*([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/([0-9]+))') {
        return @{ Addr = $Matches[1]; Prefix = [int]$Matches[2] }
    }
    return $null
}

function Get-NetworkAddress {
    param([string]$Ip, [int]$Prefix)
    $o = $Ip.Split('.') | ForEach-Object { [int]$_ }
    $ipInt = ($o[0] * 16777216) + ($o[1] * 65536) + ($o[2] * 256) + $o[3]
    $mask = 0
    if ($Prefix -gt 0) { $mask = (-1) -shl (32 - $Prefix) -band 0xFFFFFFFF }
    $net = $ipInt -band $mask
    return ("{0}.{1}.{2}.{3}/{4}" -f (($net -shr 24) -band 255), (($net -shr 16) -band 255), (($net -shr 8) -band 255), ($net -band 255), $Prefix)
}

function Test-Cgnat {
    # 100.64.0.0/10 (диапазон адресов Amnezia)
    param([string]$Ip)
    $o = $Ip.Split('.') | ForEach-Object { [int]$_ }
    if ($o.Count -lt 4) { return $false }
    $v = ($o[0] * 16777216) + ($o[1] * 65536) + ($o[2] * 256) + $o[3]
    $lo = (100 * 16777216) + (64 * 65536)
    $hi = (100 * 16777216) + (127 * 65536) + (255 * 256) + 255
    return ($v -ge $lo -and $v -le $hi)
}

# ----------------------------------------------------------------------------
# Список RU-сетей с GitHub (lib4u/amnezia-tunneling-ru -> amnezia-ip.json)
# ----------------------------------------------------------------------------
function Update-RuList {
    param([string]$OutFile)
    if ((Test-Path $OutFile) -and ((Get-Date) - (Get-Item $OutFile).LastWriteTime).TotalHours -lt 24) {
        Write-Host "ru_ips.txt свежий (<24ч) — пропускаю скачивание"
        return
    }
    Write-Host "Скачиваю список RU-подсетей..."
    $lines = $null
    $sources = @(
        @{ u = 'https://raw.githubusercontent.com/lib4u/amnezia-tunneling-ru/main/amnezia-ip.json'; k = 'json' },
        @{ u = 'https://github.com/lib4u/amnezia-tunneling-ru/releases/download/latest/amnezia-ip.json'; k = 'json' },
        @{ u = 'https://antifilter.download/list/summru.lst'; k = 'cidr' },
        @{ u = 'https://community.antifilter.download/list/summru.lst'; k = 'cidr' }
    )
    foreach ($s in $sources) {
        try {
            $d = Invoke-WebRequest -Uri $s.u -TimeoutSec 90 -UseBasicParsing
            if ($s.k -eq 'json') {
                $j = $d.Content | ConvertFrom-Json
                $lines = @($j | ForEach-Object { 'add ru_ips ' + $_.hostname })
            } else {
                $lines = @($d.Content -split "\r?\n" |
                    Where-Object { $_ -match '^\s*\d+\.\d+\.\d+\.\d+/\d+\s*$' } |
                    ForEach-Object { 'add ru_ips ' + $_.Trim() })
            }
            if ($lines.Count -ge 100) { Write-Host ("  {0}: {1} подсетей" -f $s.u, $lines.Count); break }
            $lines = $null
        } catch {
            Write-Host ("  источник недоступен: {0} ({1})" -f $s.u, $_.Exception.Message)
        }
    }
    if (-not $lines) {
        $bundle = Join-Path $Root 'ru_ips.bundle.txt'
        if (Test-Path $bundle) {
            Write-Host "Все источники недоступны — использую встроенную копию ru_ips.bundle.txt"
            Copy-Item $bundle $OutFile -Force
            return
        }
        throw "Ни один источник RU-списка не скачался"
    }
    [System.IO.File]::WriteAllText($OutFile, (($lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
}

# ----------------------------------------------------------------------------
# Действия
# ----------------------------------------------------------------------------
function Show-Status {
    Connect-Telnet
    $out = Invoke-Telnet @'
echo '[daemon]'; ps | grep -v grep | grep awg || echo none; echo '[module]'; lsmod | grep -w tun || echo none; echo '[awg0]'; ifconfig awg0 2>/dev/null | head -3 | grep -q . && ifconfig awg0 2>/dev/null | head -3 || echo none; echo '[rules]'; ip rule | grep 'fwmark 0x1 ' || echo none; echo '[counters]'; cat /proc/net/dev | grep awg0 || echo none; echo '[boot-hook]'; [ -f /var/config/run_test.sh ] && echo present || echo absent
'@
    Write-Host $out
}

function Invoke-On {
    Connect-Telnet
    Write-Host (Invoke-Telnet "sh /var/config/awg/start_awg.sh 2>&1" 150)
    $hs = Invoke-Telnet "/var/config/awg/awgctl show awg0 2>&1 | grep -i handshake" 30
    if ($hs) { Write-Host "`nhandshake: $($hs -join ' ')" }
    $addr = Invoke-Telnet "ifconfig awg0 2>&1 | grep -c 'inet addr'" 20
    Write-Host ("ИТОГ: " + $(if ($addr -gt 0) { "туннель поднят, сплит применён" } else { "awg0 без адреса — смотрите /var/config/awg/awg.log" }))
}

function Invoke-Off {
    Connect-Telnet
    Write-Host (Invoke-Telnet "sh /var/config/awg/stop_awg.sh 2>&1" 120)
    $left = Invoke-Telnet "ps | grep -v grep | grep awg; lsmod | grep -w tun; ip rule | grep 'fwmark 0x1 '" 30
    Write-Host ("ИТОГ: " + $(if ($left) { "осталось:\n$left" } else { "VPN выключен, весь трафик идёт напрямую через провайдера" }))
}

function Invoke-Install {
    # --- файлы на месте? ---
    $rel = 'src\scripts'
    if (Test-Path (Join-Path $Root 'sh')) { $rel = 'sh' }
    foreach ($f in @('bin\tun.ko', 'bin\awg', 'bin\awgctl',
                     "$rel\route.sh", "$rel\start_awg.sh",
                     "$rel\stop_awg.sh", "$rel\run_test.sh", "$rel\watchdog.sh")) {
        if (-not (Test-Path (Join-Path $Root $f))) { throw "Нет файла $f — скачайте архив репозитория целиком" }
    }

    # --- конфиг ---
    $conf = Get-ChildItem -Path $Root -Filter '*.conf' |
        Where-Object { $_.Name -notmatch 'example|template' } |
        Sort-Object Name | Select-Object -First 1
    if (-not $conf) {
        throw "В папке $Root нет вашего .conf (конфиг Amnezia). Положите файл и запустите снова."
    }
    Write-Host "Конфиг: $($conf.Name)"

    # нормализуем CRLF -> LF (иначе setconf может споткнуться)
    $confText = [System.IO.File]::ReadAllText($conf.FullName).Replace("`r`n", "`n")
    $confPath = Join-Path $Root 'awg0.conf'
    [System.IO.File]::WriteAllText($confPath, $confText, (New-Object System.Text.UTF8Encoding($false)))

    # адрес туннеля
    $a = Read-ConfAddress $confPath
    if ($a) {
        $tunAddr = $a.Addr
        $vpnNet  = Get-NetworkAddress -Ip $tunAddr.Split('/')[0] -Prefix $a.Prefix
        Write-Host "Туннель: адрес $tunAddr, подсеть $vpnNet"
    } else {
        $tunAddr = '10.8.0.2/32'
        $vpnNet  = '10.8.0.0/24'
        Write-Host "В конфиге нет Address — беру по умолчанию $tunAddr (подсеть $vpnNet)"
    }

    # --- список RU ---
    $ruFile = Join-Path $Root 'ru_ips.txt'
    Update-RuList -OutFile $ruFile

    # --- заливка на роутер ---
    Connect-Telnet
    Write-Host (Invoke-Telnet "mkdir -p /var/config/awg /dev/net; [ -c /dev/net/tun ] || mknod /dev/net/tun c 10 200; df -k /var/config")

    # если адрес туннеля уже настроен на роутере (tun_addr) и в .conf нет Address —
    # не менять его: сервер разрешает только конкретный адрес пира
    if (-not $a) {
        $old = Invoke-Telnet "cat /var/config/awg/tun_addr 2>/dev/null" 20
        if ($old -match 'TUN_ADDR=([0-9./]+)') {
            $tunAddr = $Matches[1]
            if ($old -match 'VPN_NET=([0-9./]+)') { $vpnNet = $Matches[1] }
            Write-Host "На роутере уже настроен адрес $tunAddr ($vpnNet) — сохраняю его"
        }
    }

    # подсеть пира: если адрес в CGNAT (100.64.0.0/10, как у Amnezia) — берём весь диапазон
    $tunIp = $tunAddr.Split('/')[0]
    if ($vpnNet -eq '10.8.0.0/24' -and (Test-Cgnat $tunIp)) {
        $vpnNet = '100.64.0.0/10'
    } elseif ($vpnNet -eq '10.8.0.0/24') {
        $pfx = 32
        if ($tunAddr.Contains('/')) { $pfx = [int]$tunAddr.Split('/')[1] }
        $vpnNet = Get-NetworkAddress -Ip $tunIp -Prefix $pfx
    }
    Write-Host "Туннель: адрес $tunAddr, подсеть пира $vpnNet"

    # --- ключ URL-тумблера: переиспользуем существующий, иначе генерируем ---
    $oldKey = (Invoke-Telnet "cat /var/config/awg/toggle.key 2>/dev/null" 20).Trim()
    if ($oldKey -match '^[0-9a-fA-F]{8,32}$') {
        $ToggleKey = $oldKey
        Write-Host "Ключ тумблера на роутере уже есть — сохраняю его"
    } elseif (-not $ToggleKey) {
        $ToggleKey = -join ((1..16) | ForEach-Object { '{0:x}' -f (Get-Random -Maximum 16) })
        Write-Host "Ключ тумблера сгенерирован: $ToggleKey"
    }

    # --- заливка на роутер ---
    # staging: TFTP-сервер отдаёт файлы из плоской папки (имя на роутере = имя файла)
    $Stage = Join-Path $Root '.tftp'
    if (Test-Path $Stage) { Remove-Item $Stage -Recurse -Force }
    New-Item -ItemType Directory -Path $Stage | Out-Null

    # tun_addr: адрес + подсеть (route.sh читает его)
    $tunAddrFile = Join-Path $Stage 'tun_addr'
    [System.IO.File]::WriteAllText($tunAddrFile, "TUN_ADDR=$tunAddr`nVPN_NET=$vpnNet`n", (New-Object System.Text.UTF8Encoding($false)))
    $toggleKeyFile = Join-Path $Root 'toggle.key.gen'
    [System.IO.File]::WriteAllText($toggleKeyFile, "$ToggleKey`n", (New-Object System.Text.UTF8Encoding($false)))

    $uploadList = @(
        @{ L = (Join-Path $BinDir 'tun.ko'); R = 'tun.ko' },
        @{ L = (Join-Path $BinDir 'awg'); R = 'awg' },
        @{ L = (Join-Path $BinDir 'awgctl'); R = 'awgctl' },
        @{ L = $confPath; R = 'awg0.conf' },
        @{ L = (Join-Path $ScriptDir 'route.sh'); R = 'route.sh' },
        @{ L = (Join-Path $ScriptDir 'start_awg.sh'); R = 'start_awg.sh' },
        @{ L = (Join-Path $ScriptDir 'stop_awg.sh'); R = 'stop_awg.sh' },
        @{ L = (Join-Path $ScriptDir 'run_test.sh'); R = 'run_test.sh' },
        @{ L = (Join-Path $ScriptDir 'watchdog.sh'); R = 'watchdog.sh' },
        @{ L = (Join-Path $ScriptDir 'split_reload.sh'); R = 'split_reload.sh' },
        @{ L = (Join-Path $ScriptDir 'ru_update.sh'); R = 'ru_update.sh' },
        @{ L = $ruFile; R = 'ru_ips.txt' },
        @{ L = $toggleKeyFile; R = 'toggle.key' }
    )
    # опциональные файлы (если собраны/созданы)
    $opt = @(
        @{ L = (Join-Path $BinDir 'toggle88'); R = 'toggle88' },
        @{ L = (Join-Path $Root 'custom_ru.txt'); R = 'custom_ru.txt' }
    )
    foreach ($o in $opt) { if (Test-Path $o.L) { $uploadList += $o } }
    foreach ($u in $uploadList) { Copy-Item $u.L (Join-Path $Stage $u.R) -Force }

    $PCIP = Get-LocalIP
    Write-Host "TFTP-сервер: $PCIP`:69, docroot: $Stage"
    Start-TftpServer -DocRoot $Stage
    Start-Sleep -Seconds 3
    if ($script:TftpJob.State -ne 'Running') { throw "TFTP-сервер не запустился (вероятно, порт 69 занят)" }

    try {
        foreach ($u in $uploadList) {
            Upload-ToRouter (Join-Path $Stage $u.R) $u.R
        }
    } finally {
        Stop-TftpServer
        Remove-Item $Stage -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item $toggleKeyFile -Force -ErrorAction SilentlyContinue
    }

    Invoke-Telnet "cd /var/config/awg && chmod +x *.sh awg awgctl toggle88 2>/dev/null" 30 | ForEach-Object { }

    # --- запуск ---
    Write-Host "`nЗапускаю туннель..."
    Write-Host (Invoke-Telnet "sh /var/config/awg/start_awg.sh 2>&1" 180)
    $hs = Invoke-Telnet "/var/config/awg/awgctl show awg0 2>&1 | grep -i handshake" 30
    if ($hs) { Write-Host "`nhandshake: $($hs -join ' ')" }
    $addr = Invoke-Telnet "ifconfig awg0 2>&1 | grep -c 'inet addr'" 20

    # --- тумблер на :88 (если бинарь на месте) ---
    if (Test-Path (Join-Path $BinDir 'toggle88')) {
        Invoke-Telnet "/var/config/awg/toggle88 >/dev/null 2>&1 & sleep 1; pidof toggle88 >/dev/null && echo toggle-running || echo toggle-dead" 30 | Out-Null
        Write-Host ""
        Write-Host "URL-тумблер (работает из любого браузера в вашей сети, в т.ч. с MacBook):"
        Write-Host "  ВКЛ:     http://$RouterIP`:88/cgi-bin/turn?turn=1&k=$ToggleKey"
        Write-Host "  ВЫКЛ:    http://$RouterIP`:88/cgi-bin/turn?turn=0&k=$ToggleKey"
        Write-Host "  СТАТУС:  http://$RouterIP`:88/cgi-bin/turn?turn=s&k=$ToggleKey"
    }

    if ($addr -gt 0) {
        if ($AutoStart) {
            Invoke-Telnet "cp /var/config/awg/run_test.sh /var/config/run_test.sh && chmod +x /var/config/run_test.sh" 30 | Out-Null
            Write-Host "Автозапуск установлен (/var/config/run_test.sh)."
        } else {
            Write-Host "Автозапуск НЕ установлен. Хотите чтобы туннель поднимался после ребута роутера:"
            Write-Host "  .\install.ps1 -Action install -AutoStart"
        }
        Write-Host "`nГОТОВО. Проверка: https://2ip.ru должен показывать IP вашего VPN-сервера."
        Write-Host "Выключить: .\install.ps1 -Action off  (или URL ВЫКЛ выше)"
    } else {
        Write-Host "ВНИМАНИЕ: awg0 без адреса. Смотрите лог: /var/config/awg/awg.log"
    }
}

# ----------------------------------------------------------------------------
# main
# ----------------------------------------------------------------------------
try {
    switch ($Action) {
        'install' { Invoke-Install }
        'on'      { Invoke-On }
        'off'     { Invoke-Off }
        'status'  { Show-Status }
    }
} catch {
    Write-Host ""
    Write-Host "ОШИБКА: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Подсказки: включён ли Telnet? пароль верный? не занята ли прошлая telnet-сессия (подождите 30-60 сек)?"
    if ($Host.Name -eq 'ConsoleHost') { $null = Read-Host 'Enter — закрыть' }
    exit 1
} finally {
    Disconnect-Telnet
    Stop-TftpServer
}
