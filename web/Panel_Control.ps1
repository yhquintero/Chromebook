#Requires -Version 5.1
# =====================================================================
# YUNA CONSOLE · Panel_Control.ps1
# Panel de control gráfico (WPF) para arrancar, vigilar y reparar el
# proyecto. Sin dependencias externas, sin descargas, sin npm ni pip
# obligatorio: reutiliza server.py e install.ps1 tal cual.
# =====================================================================
# Compatible con Windows PowerShell 5.1 y PowerShell 7 en Windows.
# Guardado en UTF-8 CON BOM: así 5.1 no deforma los acentos al leer el
# fichero con la codepage ANSI del sistema, y PowerShell 7 lo detecta
# igualmente. Sin bloques de comentario de varias lineas para que el
# analizador de 5.1 nunca se pierda con el codigo.
#
# Uso
#   powershell -ExecutionPolicy Bypass -File .\Panel_Control.ps1
#   pwsh -ExecutionPolicy Bypass -File .\Panel_Control.ps1 -Port 8443
#   powershell -ExecutionPolicy Bypass -File .\Panel_Control.ps1 -Selftest
#
# -Selftest no abre ventana: vuelca por consola lo que detecta (útil para
# comprobar el entorno o para usarlo desde otro script).
# =====================================================================

[CmdletBinding()]
param(
    [int]$Port = 8443,
    [string]$WebDir = '',
    [switch]$Selftest
)

$ErrorActionPreference = 'Stop'
$script:Port = $Port

# ---------------------------------------------------------------
# 0) Hilo STA y ensamblajes (WPF exige STA)
# ---------------------------------------------------------------
if (-not $Selftest) {
    $apartment = 'Unknown'
    try { $apartment = [System.Threading.Thread]::CurrentThread.GetApartmentState().ToString() } catch { }
    if ($apartment -ne 'STA') {
        $self = $MyInvocation.MyCommand.Path
        if (-not $self) { $self = Join-Path (Get-Location).Path 'Panel_Control.ps1' }
        $argLine = '-NoProfile -ExecutionPolicy Bypass -STA -File "' + $self + '" -Port ' + $script:Port
        if ($WebDir) { $argLine = $argLine + ' -WebDir "' + $WebDir + '"' }
        Write-Host 'Relanzando el panel en modo STA (obligatorio para la interfaz gráfica)...' -ForegroundColor Yellow
        try { Start-Process -FilePath 'powershell.exe' -ArgumentList $argLine | Out-Null; exit 0 }
        catch {
            Write-Host 'No se pudo relanzar. Prueba: powershell -STA -File .\Panel_Control.ps1' -ForegroundColor Red
            exit 1
        }
    }
    Add-Type -AssemblyName PresentationFramework
    Add-Type -AssemblyName PresentationCore
    Add-Type -AssemblyName WindowsBase
    Add-Type -AssemblyName System.Xaml
}

# ---------------------------------------------------------------
# 1) Rutas
# ---------------------------------------------------------------
function Jp($a, $b) { if ($a) { Join-Path $a $b } }

if ($WebDir -and (Test-Path -LiteralPath $WebDir)) {
    $script:webDir = (Resolve-Path -LiteralPath $WebDir).Path
} elseif ($PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'server.py'))) {
    $script:webDir = $PSScriptRoot
} elseif (Test-Path -LiteralPath (Join-Path (Get-Location).Path 'server.py')) {
    $script:webDir = (Get-Location).Path
} else {
    $guess = Jp (Join-Path (Get-Location).Path 'web') 'server.py'
    if (Test-Path -LiteralPath $guess) { $script:webDir = Split-Path -Parent $guess }
    else { $script:webDir = (Get-Location).Path }
}

$script:serverPy  = Join-Path $script:webDir 'server.py'
$script:installPs = Join-Path $script:webDir 'install.ps1'
$script:certDir   = Join-Path $script:webDir 'certs'
$script:caCrt     = Join-Path $script:certDir 'yuna-ca.pem'
$script:leafCrt   = Join-Path $script:certDir 'server-cert.pem'
$script:leafKey   = Join-Path $script:certDir 'server-key.pem'
$script:venvPy    = Jp (Join-Path $script:webDir '.vent') 'Scripts\python.exe'
$script:tmpDir    = Jp $env:TEMP 'yuna_panel'
if (-not $script:tmpDir) { $script:tmpDir = $script:webDir }
if (-not (Test-Path -LiteralPath $script:tmpDir)) { New-Item -ItemType Directory -Path $script:tmpDir -Force | Out-Null }

$script:repoDir     = Split-Path -Parent $script:webDir
$script:guideMd     = Join-Path $script:repoDir 'recuperacion-acer-cb5-571.md'
$script:checklistMd = Join-Path $script:repoDir 'checklist-programador-cb5-571.md'

# ---------------------------------------------------------------
# 2) Estado compartido
# ---------------------------------------------------------------
$script:logBox      = $null
$script:window      = $null
$script:procServer  = $null
$script:srvOut      = ''
$script:srvErr      = ''
$script:srvOutPos   = 0
$script:srvErrPos   = 0
$script:srvAlive    = $false
$script:procTask    = $null
$script:taskOut     = ''
$script:taskErr     = ''
$script:taskOutPos  = 0
$script:taskErrPos  = 0
$script:taskLabel   = ''
$script:py          = $null
$script:pyVer       = ''
$script:ssl         = $null
$script:pingIar     = $null
$script:pingClient  = $null
$script:listening   = $false
$script:tick        = 0

function Write-Log([string]$msg, [string]$kind) {
    if (-not $msg) { return }
    $stamp = (Get-Date).ToString('HH:mm:ss')
    $box = $script:logBox
    if (-not $box) {
        $color = 'DarkGray'
        if ($kind -eq 'ok') { $color = 'Green' }
        elseif ($kind -eq 'warn') { $color = 'Yellow' }
        elseif ($kind -eq 'err') { $color = 'Red' }
        elseif ($kind -eq 'cmd') { $color = 'Cyan' }
        Write-Host ("[{0}] {1}" -f $stamp, $msg) -ForegroundColor $color
        return
    }
    try {
        $box.AppendText('[' + $stamp + '] ' + $msg + "`r`n")
        $box.ScrollToEnd()
        if ($box.LineCount -gt 1500) {
            $all = $box.Text -split "`r`n"
            $keep = $all | Select-Object -Last 800
            $box.Text = ($keep -join "`r`n")
            $box.ScrollToEnd()
        }
    } catch { }
}

function Find-Control($owner, [string]$name) {
    if (-not $owner -or -not $name) { return $null }
    try { $c = $owner.FindName($name); if ($c) { return $c } } catch { }
    try {
        $stack = New-Object 'System.Collections.Generic.Stack[System.Windows.DependencyObject]'
        $stack.Push($owner)
        while ($stack.Count -gt 0) {
            $el = $stack.Pop()
            if ($el -is [System.Windows.FrameworkElement] -and $el.Name -eq $name) { return $el }
            if ($el -is [System.Windows.Controls.Panel]) {
                foreach ($ch in $el.Children) { if ($ch -is [System.Windows.DependencyObject]) { $stack.Push($ch) } }
            }
            if ($el -is [System.Windows.Controls.ContentControl]) {
                if ($el.Content -is [System.Windows.DependencyObject]) { $stack.Push($el.Content) }
            }
            if ($el -is [System.Windows.Controls.ItemsControl]) {
                foreach ($ch in $el.Items) { if ($ch -is [System.Windows.DependencyObject]) { $stack.Push($ch) } }
            }
            if ($el -is [System.Windows.Controls.Border] -and $el.Child) { $stack.Push($el.Child) }
            if ($el -is [System.Windows.Window] -and $el.Content) { $stack.Push($el.Content) }
        }
    } catch { }
    return $null
}

function Brush([byte]$r, [byte]$g, [byte]$b) {
    $c = [System.Windows.Media.Color]::FromArgb(255, $r, $g, $b)
    return (New-Object System.Windows.Media.SolidColorBrush($c))
}

function Set-Card([string]$name, [string]$text, [string]$kind, [string]$sub) {
    $tb = Find-Control $script:window $name
    if ($tb) {
        try {
            $tb.Text = $text
            if ($kind -eq 'ok') { $tb.Foreground = Brush 34 197 94 }
            elseif ($kind -eq 'warn') { $tb.Foreground = Brush 245 158 11 }
            elseif ($kind -eq 'err') { $tb.Foreground = Brush 244 63 94 }
            else { $tb.Foreground = Brush 148 163 184 }
        } catch { }
    }
    if ($null -ne $sub) {
        $sb = Find-Control $script:window ($name + 'Sub')
        if ($sb) { try { $sb.Text = $sub } catch { } }
    }
}

# ---------------------------------------------------------------
# 3) Python y OpenSSL (mismo criterio que install.ps1: sin depender
#    del PATH y descartando el alias del Microsoft Store)
# ---------------------------------------------------------------
$script:probePy = Join-Path $script:tmpDir 'panel_probe.py'
@(
    "import sys",
    "print(str(sys.executable) + '##' + '.'.join(map(str, sys.version_info[:3])))"
) -join "`n" | Set-Content -LiteralPath $script:probePy -Encoding ASCII

function Probe-PythonExe([string]$exe) {
    if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { return $null }
    if ($exe -match '(?i)\\WindowsApps\\') { return $null }
    $o = ''
    try { $o = (& $exe $script:probePy 2>$null) -join '' } catch { return $null }
    if ($LASTEXITCODE -ne 0) { return $null }
    if ("$o" -notmatch '##') { return $null }
    $bits = "$o".Trim() -split '##', 2
    if ($bits.Count -lt 2) { return $null }
    if ($bits[1] -notmatch '^(\d+)\.(\d+)') { return $null }
    $real = $bits[0].Trim()
    if (-not $real -or -not (Test-Path -LiteralPath $real) -or $real -match '(?i)\\WindowsApps\\') { $real = $exe }
    return @{ Exe = $real; Ver = $bits[1].Trim(); M = [int]$Matches[1]; N = [int]$Matches[2] }
}

function Get-PythonCandidates {
    $list = New-Object 'System.Collections.Generic.List[string]'
    if ($script:venvPy -and (Test-Path -LiteralPath $script:venvPy)) { $list.Add($script:venvPy) }
    $roots = @('HKLM:\SOFTWARE\Python\PythonCore', 'HKLM:\SOFTWARE\WOW6432Node\Python\PythonCore',
               'HKCU:\SOFTWARE\Python\PythonCore')
    foreach ($r in $roots) {
        if (-not (Test-Path $r)) { continue }
        foreach ($tag in @(Get-ChildItem $r -ErrorAction SilentlyContinue)) {
            $ip = Join-Path $tag.PSPath 'InstallPath'
            if (-not (Test-Path $ip)) { continue }
            try {
                $item = Get-Item $ip -ErrorAction Stop
                $def = $item.GetValue('')
                if ($def) { $list.Add((Join-Path ("$def".TrimEnd('\')) 'python.exe')) }
                $ep = $item.GetValue('ExecutablePath')
                if ($ep) { $list.Add("$ep") }
            } catch { }
        }
    }
    $bases = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, (Jp $env:LOCALAPPDATA 'Programs\Python'), $env:SystemDrive)
    foreach ($base in $bases) {
        if (-not $base -or -not (Test-Path -LiteralPath $base)) { continue }
        $dirs = @(Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue |
                  Where-Object { $_.Name -match '(?i)^Python ?3' })
        foreach ($d in $dirs) { $list.Add((Join-Path $d.FullName 'python.exe')) }
    }
    $py = @(Get-Command py -ErrorAction SilentlyContinue)
    if ($py.Count -gt 0) {
        $o = ''
        try { $o = (& $py[0].Source --list-paths 2>$null) -join "`n" } catch { $o = '' }
        foreach ($m in [regex]::Matches($o, '[A-Za-z]:[^|"<>\r\n]*?python\.exe')) { $list.Add($m.Value.Trim()) }
    }
    foreach ($n in @('python3.12', 'python3', 'python')) {
        foreach ($c in @(Get-Command $n -ErrorAction SilentlyContinue)) { if ($c.Source) { $list.Add($c.Source) } }
    }
    return $list
}

function Resolve-Python {
    $best = $null
    $venv = $null
    $v312 = $null
    foreach ($exe in (Get-PythonCandidates)) {
        if (-not $exe) { continue }
        $info = Probe-PythonExe $exe
        if (-not $info) { continue }
        if (-not $best) { $best = $info }
        if ($script:venvPy -and $info.Exe -like ($script:venvPy + '*')) { if (-not $venv) { $venv = $info } }
        if ($info.M -eq 3 -and $info.N -eq 12 -and -not $v312) { $v312 = $info }
        if ($info.M -gt $best.M -or ($info.M -eq $best.M -and $info.N -gt $best.N)) { $best = $info }
    }
    $pick = $venv
    if (-not $pick) { $pick = $v312 }
    if (-not $pick) { $pick = $best }
    if ($pick) { $script:py = $pick.Exe; $script:pyVer = $pick.Ver }
    return $pick
}

function Resolve-OpenSSL {
    $cands = New-Object 'System.Collections.Generic.List[string]'
    $cmd = @(Get-Command openssl -ErrorAction SilentlyContinue)
    if ($cmd.Count -gt 0) { $cands.Add($cmd[0].Source) }
    $cands.Add((Jp $env:ProgramFiles 'OpenSSL-Win64\bin\openssl.exe'))
    $cands.Add((Jp $env:ProgramFiles 'OpenSSL-Win32\bin\openssl.exe'))
    $cands.Add((Jp ${env:ProgramFiles(x86)} 'OpenSSL-Win32\bin\openssl.exe'))
    $cands.Add((Jp $env:LOCALAPPDATA 'Microsoft\WinGet\Links\openssl.exe'))
    $cands.Add((Jp $env:ProgramData 'chocolatey\bin\openssl.exe'))
    $cands.Add((Jp $env:ProgramFiles 'Git\usr\bin\openssl.exe'))
    $cands.Add('C:\msys64\usr\bin\openssl.exe')
    foreach ($exe in $cands) {
        if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { continue }
        $v = ''
        try { $v = (& $exe version 2>$null) -join '' } catch { $v = '' }
        if ("$v" -match 'OpenSSL\s+(\S+)') { return @{ Exe = $exe; Ver = $Matches[1] } }
    }
    return $null
}

# ---------------------------------------------------------------
# 4) Procesos y logs
# ---------------------------------------------------------------
function Read-NewText([string]$path, [long]$from) {
    $res = @{ Text = ''; Pos = $from }
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return $res }
    try {
        $fs = [System.IO.File]::Open($path, [System.IO.FileMode]::Open,
                                     [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            if ($from -lt $fs.Length) { $null = $fs.Seek($from, [System.IO.SeekOrigin]::Begin) }
            elseif ($from -gt $fs.Length) { $null = $fs.Seek(0, [System.IO.SeekOrigin]::Begin) }
            $sr = New-Object System.IO.StreamReader($fs)
            try { $res.Text = $sr.ReadToEnd() } finally { $sr.Dispose() }
            $res.Pos = $fs.Position
        } finally { $fs.Dispose() }
    } catch { }
    return $res
}

function Start-Task([string]$label, [string]$exe, [string]$argLine) {
    if ($script:procTask -and -not $script:procTask.HasExited) {
        Write-Log ('AunTermina: ' + $script:taskLabel + ' (espera a que acabe)') 'warn'
        return $false
    }
    $out = Join-Path $script:tmpDir 'task_out.txt'
    $err = Join-Path $script:tmpDir 'task_err.txt'
    Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $err -Force -ErrorAction SilentlyContinue
    try {
        $p = Start-Process -FilePath $exe -ArgumentList $argLine -WorkingDirectory $script:webDir `
                           -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
        $script:procTask = $p
        $script:taskOut = $out
        $script:taskErr = $err
        $script:taskOutPos = 0
        $script:taskErrPos = 0
        $script:taskLabel = $label
        Write-Log ('> ' + $label) 'cmd'
        return $true
    } catch {
        Write-Log ('No se pudo lanzar la tarea: ' + $_.Exception.Message) 'err'
        return $false
    }
}

function Start-Server {
    if ($script:procServer -and -not $script:procServer.HasExited) {
        Write-Log 'El servidor ya está en marcha.' 'warn'
        return
    }
    if (-not (Test-Path -LiteralPath $script:serverPy)) {
        Write-Log ('No encuentro server.py en ' + $script:webDir) 'err'
        return
    }
    if (-not $script:py) {
        Write-Log 'Falta Python: pulsa «Comprobar entorno» o «Instalar / Reparar».' 'err'
        return
    }
    $out = Join-Path $script:tmpDir 'server_out.txt'
    $err = Join-Path $script:tmpDir 'server_err.txt'
    Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $err -Force -ErrorAction SilentlyContinue
    $env:PORT = [string]$script:Port
    try {
        $p = Start-Process -FilePath $script:py -ArgumentList ('"' + $script:serverPy + '"') `
                           -WorkingDirectory $script:webDir -NoNewWindow -PassThru `
                           -RedirectStandardOutput $out -RedirectStandardError $err
        $script:procServer = $p
        $script:srvOut = $out
        $script:srvErr = $err
        $script:srvOutPos = 0
        $script:srvErrPos = 0
        $script:srvAlive = $true
        Write-Log ('Servidor lanzado (PID ' + $p.Id + ') escuchando en el puerto ' + $script:Port) 'ok'
    } catch {
        Write-Log ('Fallo al arrancar: ' + $_.Exception.Message) 'err'
    }
}

function Stop-Server {
    if (-not $script:procServer) { Write-Log 'No hay servidor que detener.' 'warn'; return }
    try {
        if (-not $script:procServer.HasExited) {
            Stop-Process -Id $script:procServer.Id -Force -ErrorAction Stop
            Write-Log ('Servidor detenido (PID ' + $script:procServer.Id + ')') 'warn'
        }
    } catch {
        Write-Log ('No se pudo detener: ' + $_.Exception.Message) 'err'
    }
    $script:procServer = $null
    $script:srvAlive = $false
    $script:listening = $false
}

function Begin-PortProbe([int]$p) {
    try { if ($script:pingClient) { $script:pingClient.Close() } } catch { }
    $script:pingIar = $null
    try {
        $script:pingClient = New-Object System.Net.Sockets.TcpClient
        $script:pingIar = $script:pingClient.BeginConnect('127.0.0.1', $p, $null, $null)
    } catch {
        $script:pingClient = $null
        $script:listening = $false
    }
}

function Poll-PortProbe {
    if (-not $script:pingIar) { return }
    try {
        if (-not $script:pingIar.AsyncWaitHandle.WaitOne(0, $false)) { return }
        $ok = $false
        try {
            if ($script:pingClient.Connected) { $script:pingClient.EndConnect($script:pingIar); $ok = $true }
        } catch { $ok = $false }
        try { if ($script:pingClient) { $script:pingClient.Close() } } catch { }
        $script:pingIar = $null
        $script:listening = $ok
    } catch { $script:pingIar = $null }
}

function Test-PortBlocking([int]$p) {
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        try {
            $iar = $c.BeginConnect('127.0.0.1', $p, $null, $null)
            if ($iar.AsyncWaitHandle.WaitOne(350, $false) -and $c.Connected) { return $true }
            return $false
        } finally { $c.Close() }
    } catch { return $false }
}

function Get-TrustAllCallback {
    # Aceptar el certificado local en la sonda: es un diagnostico, no un control
    # de acceso. Se prueban dos formas de crear el delegate porque 5.1 y 7 difieren
    # al adaptar un scriptblock con param() a un delegate de .NET.
    $cb = $null
    try { $cb = [System.Net.Security.RemoteCertificateValidationCallback] { param($s, $cer, $ch, $errf) return $true } } catch { $cb = $null }
    if (-not $cb) { try { $cb = [System.Net.Security.RemoteCertificateValidationCallback] { $true } } catch { $cb = $null } }
    return $cb
}

function Invoke-TlsProbe([int]$p) {
    $info = @{ Ok = $false; Msg = '' }
    $sock = $null
    $stream = $null
    try {
        $cb = Get-TrustAllCallback
        if (-not $cb) { $info.Msg = 'no se pudo crear el callback de validacion'; return $info }
        $sock = New-Object System.Net.Sockets.TcpClient('127.0.0.1', $p)
        $stream = New-Object System.Net.Security.SslStream($sock.GetStream(), $false, $cb)
        $stream.AuthenticateAsClient('localhost')
        $proto = [string]$stream.SslProtocol
        $cipher = ''
        try { $cipher = [string]$stream.NegotiatedCipherSuite }
        catch { $cipher = ([string]$stream.CipherAlgorithm) + ' / ' + [string]$stream.CipherStrength + ' bits' }
        $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($stream.RemoteCertificate)
        $pub = 'n/d'
        try { $pub = $cert.PublicKey.Oid.FriendlyName + ' ' + [string]$cert.PublicKey.Key.KeySize + ' bits' } catch { }
        $sig = 'n/d'
        try { $sig = $cert.SignatureAlgorithm.FriendlyName } catch { }
        $cn = (($cert.Subject -split ',')[0] -replace '^CN=', '')
        $issuer = (($cert.Issuer -split ',')[0] -replace '^CN=', '')
        $chainCount = 0
        try { $chainCount = ([System.Security.Cryptography.X509Certificates.X509Chain]::CreateChain($cert)).ChainElements.Count } catch { }
        $info.Ok = $true
        $info.Msg = ($proto + ' | ' + $cipher + ' | clave ' + $pub + ' | firma ' + $sig +
                     ' | hoja: ' + $cn + ' | emisor: ' + $issuer +
                     ' | caduca ' + $cert.GetExpirationDateString() + ' | cadena: ' + $chainCount)
    } catch {
        $info.Msg = $_.Exception.Message
    } finally {
        try { if ($stream) { $stream.Dispose() } } catch { }
        try { if ($sock) { $sock.Close() } } catch { }
    }
    return $info
}

function Get-CertState {
    $st = @{ Leaf = $false; Chain = $false; Ca = $false; Pair = 'sin ficheros'; Until = '' }
    if (-not (Test-Path -LiteralPath $script:leafCrt) -or -not (Test-Path -LiteralPath $script:leafKey)) { return $st }
    $st.Leaf = $true
    try {
        $txt = Get-Content -LiteralPath $script:leafCrt -Raw
        $st.Chain = ([regex]::Matches($txt, 'BEGIN CERTIFICATE').Count -ge 2)
    } catch { }
    $st.Ca = Test-Path -LiteralPath $script:caCrt
    if ($script:py) {
        # Se pasa el par como argumentos: nunca incrustar rutas en el codigo
        # (un apóstrofo en el path rompería el literal r'...' de Python).
        $check = Join-Path $script:tmpDir 'panel_pair.py'
        @(
            "import ssl, sys",
            "c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)",
            "c.load_cert_chain(sys.argv[1], sys.argv[2])",
            "print('MATCH')"
        ) -join "`n" | Set-Content -LiteralPath $check -Encoding ASCII
        $o = ''
        try { $o = (& $script:py $check $script:leafCrt $script:leafKey 2>$null) -join '' } catch { $o = '' }
        if ("$o" -match 'MATCH') { $st.Pair = 'coherente' } else { $st.Pair = 'MISMATCH' }
        Remove-Item -LiteralPath $check -Force -ErrorAction SilentlyContinue
    }
    if ($script:ssl) {
        $d = ''
        try { $d = (& $script:ssl.Exe x509 -in $script:leafCrt -noout -enddate 2>$null) -join '' } catch { $d = '' }
        if ("$d" -match 'notAfter=(.*)') { $st.Until = $Matches[1].Trim() }
    }
    return $st
}

# ---------------------------------------------------------------
# 5) Autodiagnóstico sin interfaz
# ---------------------------------------------------------------
if ($Selftest) {
    Write-Host ''
    Write-Host 'YUNA CONSOLE · autodiagnóstico (sin ventana)' -ForegroundColor Magenta
    Write-Host ('  carpeta web : ' + $script:webDir)
    $pyi = Resolve-Python
    if ($pyi) { Write-Host ('  Python      : ' + $pyi.Ver + '  ->  ' + $pyi.Exe) -ForegroundColor Green }
    else { Write-Host '  Python      : NO ENCONTRADO' -ForegroundColor Red }
    $osl = Resolve-OpenSSL
    if ($osl) { Write-Host ('  OpenSSL     : ' + $osl.Ver + '  ->  ' + $osl.Exe) -ForegroundColor Green }
    else { Write-Host '  OpenSSL     : ausente (server.py usa cryptography)' -ForegroundColor Yellow }
    if (Test-Path -LiteralPath $script:venvPy) { Write-Host ('  .vent       : ' + $script:venvPy) -ForegroundColor Green }
    else { Write-Host '  .vent       : no creado' -ForegroundColor Yellow }
    $cs = Get-CertState
    Write-Host ('  certificado : ' + $cs.Pair + '  |  cadena hoja+CA: ' + $cs.Chain + '  |  CA local: ' + $cs.Ca)
    if ($cs.Until) { Write-Host ('  caduca      : ' + $cs.Until) }
    $open = Test-PortBlocking $Port
    Write-Host ('  puerto ' + $Port + '    : ' + $(if ($open) { 'abierto' } else { 'cerrado' }))
    if ($open) {
        $t = Invoke-TlsProbe $Port
        if ($t.Ok) { Write-Host ('  TLS         : ' + $t.Msg) -ForegroundColor Green }
        else { Write-Host ('  TLS         : fallo - ' + $t.Msg) -ForegroundColor Red }
    }
    Write-Host ''
    exit 0
}

# ---------------------------------------------------------------
# 6) Interfaz WPF
# ---------------------------------------------------------------
$Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="YUNA CONSOLE · Panel de Control"
        Width="1180" Height="812" MinWidth="950" MinHeight="660"
        WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="13"
        Background="#070B18">
  <Window.Resources>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="CornerRadius" Value="12"/>
      <Setter Property="Padding" Value="12,10,12,10"/>
      <Setter Property="Margin" Value="0,0,10,0"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="BorderBrush" Value="#1E3150"/>
      <Setter Property="Background">
        <Setter.Value>
          <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
            <GradientStop Color="#101C30" Offset="0"/>
            <GradientStop Color="#0A1120" Offset="1"/>
          </LinearGradientBrush>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="CardTitle" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#7DD3FC"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="Margin" Value="0,0,0,4"/>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Margin" Value="0,0,0,7"/>
      <Setter Property="Padding" Value="11,8"/>
      <Setter Property="Foreground" Value="#E8F6FF"/>
      <Setter Property="Background" Value="#132137"/>
      <Setter Property="BorderBrush" Value="#2A4266"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" CornerRadius="9" BorderThickness="1"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    Background="{TemplateBinding Background}"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#1C3153"/>
                <Setter TargetName="bd" Property="BorderBrush" Value="#22D3EE"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#0E2B3A"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#0C1526"/>
      <Setter Property="Foreground" Value="#CBE7F6"/>
      <Setter Property="BorderBrush" Value="#26405F"/>
      <Setter Property="CaretBrush" Value="#22D3EE"/>
      <Setter Property="Padding" Value="6,4"/>
    </Style>
  </Window.Resources>

  <Grid Margin="16">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <StackPanel Grid.Row="0" Orientation="Horizontal" Margin="0,0,0,12">
      <Border CornerRadius="10" Padding="13,7" Margin="0,0,14,0">
        <Border.Background>
          <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
            <GradientStop Color="#22D3EE" Offset="0"/>
            <GradientStop Color="#8B5CF6" Offset="0.55"/>
            <GradientStop Color="#F472B6" Offset="1"/>
          </LinearGradientBrush>
        </Border.Background>
        <TextBlock Text="YUNA" FontSize="21" FontWeight="Black" Foreground="#06101F"/>
      </Border>
      <StackPanel VerticalAlignment="Center">
        <TextBlock Text="Panel de Control · Acer Chromebook 15 CB5-571 (AURON_YUNA)"
                   FontSize="17" FontWeight="Bold" Foreground="#E8F6FF"/>
        <TextBlock Text="HTTPS ECDSA P-256 con CA local · sin dependencias externas · solo lectura"
                   FontSize="12" Foreground="#7C93B5"/>
      </StackPanel>
      <TextBlock x:Name="txtHeadStatus" Text="Estado: comprobando…" VerticalAlignment="Center"
                 Margin="18,0,0,0" FontSize="12" Foreground="#94A3B8"/>
    </StackPanel>

    <UniformGrid Grid.Row="1" Rows="1" Columns="5" Margin="0,0,0,14">
      <Border Style="{StaticResource Card}">
        <StackPanel>
          <TextBlock Style="{StaticResource CardTitle}" Text="PYTHON"/>
          <TextBlock x:Name="cardPy" Text="buscando…" Foreground="#94A3B8" FontSize="14" FontWeight="Bold"/>
          <TextBlock x:Name="cardPySub" Text="" Foreground="#5F7695" FontSize="10" TextWrapping="Wrap"/>
        </StackPanel>
      </Border>
      <Border Style="{StaticResource Card}">
        <StackPanel>
          <TextBlock Style="{StaticResource CardTitle}" Text="OPENSSL"/>
          <TextBlock x:Name="cardSsl" Text="buscando…" Foreground="#94A3B8" FontSize="14" FontWeight="Bold"/>
          <TextBlock x:Name="cardSslSub" Text="" Foreground="#5F7695" FontSize="10" TextWrapping="Wrap"/>
        </StackPanel>
      </Border>
      <Border Style="{StaticResource Card}">
        <StackPanel>
          <TextBlock Style="{StaticResource CardTitle}" Text="ENTORNO .vent"/>
          <TextBlock x:Name="cardVenv" Text="—" Foreground="#94A3B8" FontSize="14" FontWeight="Bold"/>
          <TextBlock x:Name="cardVenvSub" Text="" Foreground="#5F7695" FontSize="10" TextWrapping="Wrap"/>
        </StackPanel>
      </Border>
      <Border Style="{StaticResource Card}">
        <StackPanel>
          <TextBlock Style="{StaticResource CardTitle}" Text="CERTIFICADO"/>
          <TextBlock x:Name="cardCert" Text="—" Foreground="#94A3B8" FontSize="14" FontWeight="Bold"/>
          <TextBlock x:Name="cardCertSub" Text="" Foreground="#5F7695" FontSize="10" TextWrapping="Wrap"/>
        </StackPanel>
      </Border>
      <Border Style="{StaticResource Card}">
        <StackPanel>
          <TextBlock Style="{StaticResource CardTitle}" Text="SERVIDOR"/>
          <TextBlock x:Name="cardSrv" Text="detenido" Foreground="#94A3B8" FontSize="14" FontWeight="Bold"/>
          <TextBlock x:Name="cardSrvSub" Text="" Foreground="#5F7695" FontSize="10" TextWrapping="Wrap"/>
        </StackPanel>
      </Border>
    </UniformGrid>

    <Grid Grid.Row="2">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="336"/>
        <ColumnDefinition Width="*"/>
      </Grid.ColumnDefinitions>

      <ScrollViewer Grid.Column="0" VerticalScrollBarVisibility="Auto" Margin="0,0,12,0">
        <StackPanel>
          <TextBlock Text="SERVIDOR" Style="{StaticResource CardTitle}" Margin="0,0,0,6"/>
          <StackPanel Orientation="Horizontal" Margin="0,0,0,8">
            <TextBlock Text="Puerto:" Foreground="#9FB6D2" VerticalAlignment="Center" Margin="0,0,6,0"/>
            <TextBox x:Name="txtPort" Text="8443" Width="66" FontSize="13"/>
            <Button x:Name="btnApplyPort" Content="aplicar" Margin="8,0,0,0" Width="80"/>
          </StackPanel>
          <Button x:Name="btnStart" Content="▶   Arrancar consola"/>
          <Button x:Name="btnStop" Content="■   Detener servidor"/>
          <Button x:Name="btnOpen" Content="◆   Abrir en el navegador"/>

          <TextBlock Text="ENTORNO Y CERTIFICADOS" Style="{StaticResource CardTitle}" Margin="0,12,0,6"/>
          <Button x:Name="btnCheck" Content="●   Comprobar entorno"/>
          <Button x:Name="btnInstall" Content="●   Instalar / Reparar (install.ps1)"/>
          <Button x:Name="btnCert" Content="●   Re-emitir CA + certificado"/>
          <Button x:Name="btnTrust" Content="✔   Confiar la CA local (certutil)"/>
          <Button x:Name="btnUntrust" Content="✖   Quitar confianza a la CA"/>
          <Button x:Name="btnHsts" Content="●   Purgar caché HSTS del navegador"/>
          <Button x:Name="btnTls" Content="●   Diagnóstico TLS del puerto"/>

          <TextBlock Text="RECUPERACIÓN CB5-571 (YUNA)" Style="{StaticResource CardTitle}" Margin="0,12,0,6"/>
          <Button x:Name="btnCmdRead" Content="»   Copiar lectura (doble dump)"/>
          <Button x:Name="btnCmdWrite" Content="»   Copiar grabación del stock"/>
          <Button x:Name="btnCmdWp" Content="»   Copiar desbloqueo WP"/>
          <Button x:Name="btnGuide" Content="»   Abrir guía de recuperación"/>
          <Button x:Name="btnChecklist" Content="»   Abrir checklist del programador"/>
        </StackPanel>
      </ScrollViewer>

      <Border Grid.Column="1" CornerRadius="12" BorderThickness="1" BorderBrush="#1E3150">
        <Border.Background>
          <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
            <GradientStop Color="#0B1424" Offset="0"/>
            <GradientStop Color="#070E1B" Offset="1"/>
          </LinearGradientBrush>
        </Border.Background>
        <Grid Margin="12">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>
          <Grid Grid.Row="0">
            <StackPanel Orientation="Horizontal">
              <Ellipse x:Name="ledRun" Width="11" Height="11" Fill="#F43F5E"
                       VerticalAlignment="Center" Margin="0,0,8,0"/>
              <TextBlock Text="REGISTRO EN VIVO" Foreground="#7DD3FC" FontWeight="Bold"
                         FontSize="11" VerticalAlignment="Center"/>
              <TextBlock x:Name="txtTask" Text="" Foreground="#7C93B5" FontSize="11"
                         Margin="14,0,0,0" VerticalAlignment="Center"/>
            </StackPanel>
            <Button x:Name="btnClear" Content="limpiar" HorizontalAlignment="Right" Width="86" Margin="0"/>
          </Grid>
          <Border Grid.Row="1" Margin="0,8,0,8" CornerRadius="7" Background="#101C2E" Padding="9,6">
            <TextBlock x:Name="txtTlsInfo" Text="TLS: sin conectar" Foreground="#8FA6C4"
                       FontSize="11" TextWrapping="Wrap"/>
          </Border>
          <TextBox x:Name="txtLog" Grid.Row="2" IsReadOnly="True" TextWrapping="NoWrap"
                   VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"
                   FontFamily="Consolas" FontSize="12" Background="#060C17" Foreground="#BFE3F5"
                   BorderBrush="#16273D"/>
          <TextBlock x:Name="txtFoot" Grid.Row="3" Margin="0,8,0,0" Foreground="#5F7695"
                     FontSize="11" Text="Listo."/>
        </Grid>
      </Border>
    </Grid>

    <Grid Grid.Row="3" Margin="0,12,0,0">
      <TextBlock Text="El servidor es de solo lectura: POST, PUT y DELETE devuelven 405."
                 Foreground="#5F7695" FontSize="11"/>
      <TextBlock x:Name="txtPaths" Text="" HorizontalAlignment="Right" Foreground="#43576F" FontSize="11"/>
    </Grid>
  </Grid>
</Window>
'@

$sr = New-Object System.IO.StringReader($Xaml)
$reader = [System.Xml.XmlReader]::Create($sr)
$script:window = [System.Windows.Markup.XamlReader]::Load($reader)
$reader.Close()
$sr.Dispose()

$script:logBox = Find-Control $script:window 'txtLog'
$txtPort  = Find-Control $script:window 'txtPort'
$txtTask  = Find-Control $script:window 'txtTask'
$txtFoot  = Find-Control $script:window 'txtFoot'
$txtTls   = Find-Control $script:window 'txtTlsInfo'
$txtPaths = Find-Control $script:window 'txtPaths'
$ledRun   = Find-Control $script:window 'ledRun'
$headStat = Find-Control $script:window 'txtHeadStatus'
$txtPort.Text = [string]$script:Port
$txtPaths.Text = ('web: ' + $script:webDir)

function Get-PortFromUi {
    $n = 0
    $raw = ''
    try { $raw = ($txtPort.Text).Trim() } catch { $raw = [string]$script:Port }
    if ([int]::TryParse($raw, [ref]$n) -and $n -gt 0 -and $n -lt 65536) { return $n }
    return $script:Port
}

# ---------------------------------------------------------------
# 7) Refresco de estado
# ---------------------------------------------------------------
function Update-ServerCard {
    $pt = Get-PortFromUi
    $running = ($script:procServer -and -not $script:procServer.HasExited)
    Poll-PortProbe
    if ($running -and -not $script:pingIar) { Begin-PortProbe $pt }
    $up = $script:listening
    if ($running -and $up) {
        Set-Card 'cardSrv' ('escuchando :' + $pt) 'ok' ('PID ' + $script:procServer.Id + ' · https://localhost:' + $pt)
        if ($ledRun) { try { $ledRun.Fill = Brush 34 197 94 } catch { } }
        if ($headStat) { try { $headStat.Text = 'Estado: sirviendo https://localhost:' + $pt } catch { } }
    } elseif ($running) {
        Set-Card 'cardSrv' 'arrancando…' 'warn' ('PID ' + $script:procServer.Id)
        if ($ledRun) { try { $ledRun.Fill = Brush 245 158 11 } catch { } }
        if ($headStat) { try { $headStat.Text = 'Estado: arrancando' } catch { } }
    } else {
        Set-Card 'cardSrv' 'detenido' 'warn' ('https://localhost:' + $pt)
        if ($ledRun) { try { $ledRun.Fill = Brush 244 63 94 } catch { } }
        if ($headStat) { try { $headStat.Text = 'Estado: detenido' } catch { } }
    }
}

function Refresh-All {
    $pyi = Resolve-Python
    if ($pyi) { Set-Card 'cardPy' ('Python ' + $pyi.Ver) 'ok' $pyi.Exe }
    else { Set-Card 'cardPy' 'no encontrado' 'err' 'ejecuta Instalar / Reparar' }

    $osl = Resolve-OpenSSL
    if ($osl) {
        $script:ssl = $osl
        Set-Card 'cardSsl' ('OpenSSL ' + $osl.Ver) 'ok' $osl.Exe
    } else {
        $script:ssl = $null
        Set-Card 'cardSsl' 'cryptography' 'warn' 'sin openssl.exe: server.py usa la libreria'
    }

    if (Test-Path -LiteralPath $script:venvPy) { Set-Card 'cardVenv' 'activo' 'ok' '.vent\Scripts' }
    else { Set-Card 'cardVenv' 'no creado' 'warn' 'install.ps1 lo crea' }

    $cs = Get-CertState
    if (-not $cs.Leaf) { Set-Card 'cardCert' 'no existe' 'err' 'pulsa Re-emitir CA + certificado' }
    elseif ($cs.Pair -eq 'MISMATCH') { Set-Card 'cardCert' 'clave y cert no emparejados' 'err' 'pulsa Re-emitir CA + certificado' }
    elseif ($cs.Chain -and $cs.Ca) { Set-Card 'cardCert' 'CA local + cadena' 'ok' ('caduca ' + $cs.Until) }
    elseif ($cs.Chain) { Set-Card 'cardCert' 'cadena sin CA local' 'warn' ('caduca ' + $cs.Until) }
    else { Set-Card 'cardCert' 'autofirmado' 'warn' 're-emite para poder dar candado' }

    Update-ServerCard
}

function Pump-Logs {
    if ($script:procServer -and $script:srvOut) {
        $a = Read-NewText $script:srvOut $script:srvOutPos
        $script:srvOutPos = $a.Pos
        foreach ($l in ($a.Text -split "`r?`n")) { if ("$l".Trim()) { Write-Log $l 'out' } }
        $b = Read-NewText $script:srvErr $script:srvErrPos
        $script:srvErrPos = $b.Pos
        foreach ($l in ($b.Text -split "`r?`n")) { if ("$l".Trim()) { Write-Log $l 'err' } }
        if ($script:procServer.HasExited -and $script:srvAlive) {
            $script:srvAlive = $false
            $code = 0
            try { $code = $script:procServer.ExitCode } catch { }
            Write-Log ('El servidor termino (codigo ' + $code + ')') 'warn'
        }
    }
    if ($script:procTask -and $script:taskOut) {
        $a = Read-NewText $script:taskOut $script:taskOutPos
        $script:taskOutPos = $a.Pos
        foreach ($l in ($a.Text -split "`r?`n")) { if ("$l".Trim()) { Write-Log $l 'out' } }
        $b = Read-NewText $script:taskErr $script:taskErrPos
        $script:taskErrPos = $b.Pos
        foreach ($l in ($b.Text -split "`r?`n")) { if ("$l".Trim()) { Write-Log $l 'err' } }
        if ($script:procTask.HasExited) {
            $code = 0
            try { $code = $script:procTask.ExitCode } catch { }
            if ($code -eq 0) { Write-Log ($script:taskLabel + ' -> termino correctamente') 'ok' }
            else { Write-Log ($script:taskLabel + ' -> codigo ' + $code) 'err' }
            $script:procTask = $null
            $script:taskLabel = ''
            try { $txtTask.Text = '' } catch { }
            try { $txtFoot.Text = 'Tarea finalizada: revisa las tarjetas de estado.' } catch { }
            Refresh-All
        } else {
            try { $txtTask.Text = ('trabajo en curso: ' + $script:taskLabel) } catch { }
        }
    }
}

# ---------------------------------------------------------------
# 8) Acciones
# ---------------------------------------------------------------
$cmds = @{
    read  = 'sudo flashrom -p ch341a_spi -r backup-A.rom --ifd -i bios' + "`n" +
            'sudo flashrom -p ch341a_spi -r backup-B.rom --ifd -i bios' + "`n" +
            'sha256sum backup-A.rom backup-B.rom'
    write = 'sudo flashrom -p ch341a_spi -w stock-firmware-YUNA-20261223.rom --ifd -i bios -N'
    wp    = 'sudo flashrom -p ch341a_spi --wp-disable' + "`n" +
            'sudo flashrom -p ch341a_spi --wp-range 0,0'
}

function Copy-ToClipboard([string]$text, [string]$label) {
    try {
        [System.Windows.Clipboard]::SetText($text)
        Write-Log ('Copiado al portapapeles: ' + $label) 'ok'
        try { $txtFoot.Text = ('Copiado: ' + $label) } catch { }
    } catch {
        Write-Log 'No se pudo copiar; aqui tienes el comando:' 'err'
        foreach ($l in ($text -split "`n")) { Write-Log $l 'out' }
    }
}

$btn = Find-Control $script:window 'btnStart'
$btn.Add_Click( {
    $script:Port = Get-PortFromUi
    Start-Server
    Begin-PortProbe $script:Port
    Update-ServerCard
} )

$btn = Find-Control $script:window 'btnStop'
$btn.Add_Click( { Stop-Server; Update-ServerCard } )

$btn = Find-Control $script:window 'btnOpen'
$btn.Add_Click( {
    $u = 'https://localhost:' + (Get-PortFromUi)
    try { Start-Process $u | Out-Null; Write-Log ('Abriendo ' + $u) 'cmd' }
    catch { Write-Log ('Abre a mano: ' + $u) 'warn' }
} )

$btn = Find-Control $script:window 'btnApplyPort'
$btn.Add_Click( {
    $script:Port = Get-PortFromUi
    Write-Log ('Puerto fijado a ' + $script:Port) 'cmd'
    if ($script:procServer -and -not $script:procServer.HasExited) {
        Write-Log 'Deten y vuelve a arrancar para aplicar el nuevo puerto.' 'warn'
    }
    Begin-PortProbe $script:Port
    Update-ServerCard
} )

$btn = Find-Control $script:window 'btnCheck'
$btn.Add_Click( {
    Write-Log 'Comprobando entorno…' 'cmd'
    Refresh-All
    $pt = Get-PortFromUi
    if (Test-PortBlocking $pt) {
        $t = Invoke-TlsProbe $pt
        if ($t.Ok) { Write-Log ('TLS ' + $t.Msg) 'ok'; try { $txtTls.Text = ('TLS: ' + $t.Msg) } catch { } }
        else { Write-Log ('TLS fallo: ' + $t.Msg) 'err' }
    } else {
        Write-Log ('Nadie escucha en el puerto ' + $pt) 'warn'
        try { $txtTls.Text = 'TLS: sin conectar' } catch { }
    }
} )

$btn = Find-Control $script:window 'btnInstall'
$btn.Add_Click( {
    if (-not (Test-Path -LiteralPath $script:installPs)) { Write-Log ('No existe ' + $script:installPs) 'err'; return }
    $exe = 'powershell.exe'
    $g = @(Get-Command pwsh -ErrorAction SilentlyContinue)
    if ($g.Count -gt 0) { $exe = $g[0].Source }
    Start-Task 'install.ps1 -Force' $exe ('-NoProfile -ExecutionPolicy Bypass -File "' + $script:installPs + '" -Force') | Out-Null
} )

$btn = Find-Control $script:window 'btnCert'
$btn.Add_Click( {
    if (-not $script:py) { Write-Log 'Falta Python: pulsa Comprobar entorno o Instalar / Reparar.' 'err'; return }
    if (-not (Test-Path -LiteralPath $script:serverPy)) { Write-Log ('No existe ' + $script:serverPy) 'err'; return }
    Start-Task 're-emitir CA + hoja (server.py --setup-cert --force-cert)' `
               $script:py ('"' + $script:serverPy + '" --setup-cert --force-cert') | Out-Null
} )

$btn = Find-Control $script:window 'btnTrust'
$btn.Add_Click( {
    if (-not (Test-Path -LiteralPath $script:caCrt)) {
        Write-Log 'Todavia no hay CA local: re-emitir el certificado primero.' 'err'
        return
    }
    Start-Task 'certutil -addstore -user Root yuna-ca.pem' 'certutil.exe' ('-addstore -user Root "' + $script:caCrt + '"') | Out-Null
    Write-Log 'Despues de instalarla hay que REINICIAR el navegador para que lea el almacen.' 'warn'
} )

$btn = Find-Control $script:window 'btnUntrust'
$btn.Add_Click( {
    Start-Task 'certutil -delstore "YUNA Local CA"' 'certutil.exe' '-delstore -user Root "YUNA Local CA"' | Out-Null
} )

function Resolve-Exe([string[]]$names, [string[]]$paths) {
    foreach ($n in $names) {
        $found = @(Get-Command $n -ErrorAction SilentlyContinue)
        if ($found.Count -gt 0 -and $found[0].Source) { return $found[0].Source }
    }
    foreach ($f in $paths) {
        if ($f -and (Test-Path -LiteralPath $f)) { return $f }
    }
    return $null
}

$btn = Find-Control $script:window 'btnHsts'
$btn.Add_Click( {
    Write-Log 'Buscando navegador para abrir su pagina de purga HSTS…' 'cmd'
    $edge = Resolve-Exe @('msedge.exe') @(
        (Jp ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'),
        (Jp $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe'))
    $chrome = Resolve-Exe @('chrome.exe') @(
        (Jp $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'),
        (Jp ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe'))
    $path = $null
    $page = $null
    if ($edge) { $path = $edge; $page = 'edge://net-internals/#hsts' }
    elseif ($chrome) { $path = $chrome; $page = 'chrome://net-internals/#hsts' }
    if ($path) {
        try {
            Start-Process -FilePath $path -ArgumentList $page | Out-Null
            Write-Log ('Abierta ' + $page) 'ok'
            Write-Log 'Pasos: Delete domain security policies -> escribe localhost -> Delete -> reinicia el navegador.' 'warn'
        } catch {
            Write-Log ('No se pudo abrir el navegador. Abre a mano: ' + $page) 'err'
        }
    } else {
        Write-Log 'No localize Edge ni Chrome. Abre a mano edge://net-internals/#hsts' 'warn'
    }
} )

$btn = Find-Control $script:window 'btnTls'
$btn.Add_Click( {
    $pt = Get-PortFromUi
    if (-not (Test-PortBlocking $pt)) { Write-Log ('El puerto ' + $pt + ' esta cerrado: arranca el servidor.') 'warn'; return }
    $t = Invoke-TlsProbe $pt
    if ($t.Ok) {
        Write-Log ('TLS ' + $t.Msg) 'ok'
        try { $txtTls.Text = ('TLS: ' + $t.Msg) } catch { }
    } else {
        Write-Log ('TLS fallo: ' + $t.Msg) 'err'
    }
} )

$btn = Find-Control $script:window 'btnCmdRead'
$btn.Add_Click( { Copy-ToClipboard $cmds['read'] 'lectura con doble dump + sha256' } )

$btn = Find-Control $script:window 'btnCmdWrite'
$btn.Add_Click( { Copy-ToClipboard $cmds['write'] 'grabacion del stock con --ifd -i bios -N' } )

$btn = Find-Control $script:window 'btnCmdWp'
$btn.Add_Click( { Copy-ToClipboard $cmds['wp'] 'desbloqueo de write protection' } )

$btn = Find-Control $script:window 'btnGuide'
$btn.Add_Click( {
    if (Test-Path -LiteralPath $script:guideMd) {
        try { Start-Process $script:guideMd | Out-Null; Write-Log 'Guia abierta.' 'ok' } catch { Write-Log $script:guideMd 'out' }
    } else { Write-Log ('No encuentro ' + $script:guideMd) 'warn' }
} )

$btn = Find-Control $script:window 'btnChecklist'
$btn.Add_Click( {
    if (Test-Path -LiteralPath $script:checklistMd) {
        try { Start-Process $script:checklistMd | Out-Null; Write-Log 'Checklist abierto.' 'ok' } catch { Write-Log $script:checklistMd 'out' }
    } else { Write-Log ('No encuentro ' + $script:checklistMd) 'warn' }
} )

$btn = Find-Control $script:window 'btnClear'
$btn.Add_Click( { try { $script:logBox.Clear() } catch { } } )

$script:window.Add_Closing( {
    try { if ($script:procTask -and -not $script:procTask.HasExited) { Stop-Process -Id $script:procTask.Id -Force -ErrorAction SilentlyContinue } } catch { }
    try { if ($script:procServer -and -not $script:procServer.HasExited) { Stop-Process -Id $script:procServer.Id -Force -ErrorAction SilentlyContinue } } catch { }
} )

# ---------------------------------------------------------------
# 9) Bucle de refresco y arranque de la ventana
# ---------------------------------------------------------------
$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(600)
$timer.Add_Tick( {
    Pump-Logs
    $script:tick = $script:tick + 1
    if (($script:tick % 3) -eq 0) { Update-ServerCard }
} )

$script:window.Add_ContentRendered( {
    try { $timer.Stop() } catch { }
    Write-Log ('web: ' + $script:webDir) 'out'
    Write-Log ('guia: ' + $script:guideMd) 'out'
    Write-Log 'Comprobando entorno…' 'cmd'
    try { Refresh-All } catch { Write-Log ('Fallo en el refresco: ' + $_.Exception.Message) 'err' }
    try { Begin-PortProbe (Get-PortFromUi) } catch { }
    try { $timer.Start() } catch { }
} )

$app = New-Object System.Windows.Application
$app.ShutdownMode = [System.Windows.ShutdownMode]::OnMainWindowClose
$app.MainWindow = $script:window
[void] $app.Run($script:window)
