#Requires -Version 5.1
# =====================================================================
# YUNA CONSOLE - Instalador Windows (Windows PowerShell 5.1+ / pwsh 7+)
# ASCII-only a proposito: evita ParserError por codificacion en WinPS 5.1
# =====================================================================
# - Descubre Python SIN depender del PATH (Registro, carpetas habituales y
#   lanzador py), y descarta el alias del Microsoft Store
#   (%LOCALAPPDATA%\Microsoft\WindowsApps\python.exe), que no es un
#   interprete real y hace que "python --version" falle o mienta.
# - Refresca PATH desde el Registro expandiendo %VARIABLES% (ShiningLight y
#   el instalador de Python no actualizan la sesion PowerShell ya abierta).
# - Localiza openssl.exe en PATH o rutas habituales; si no existe, usa o
#   instala el modulo Python 'cryptography' (mismo certificado ECDSA P-256).
# - Crea el virtualenv .vent y asegura requirements.txt (solo stdlib).
# - Genera certs\<CertName>-key.pem y <CertName>-cert.pem (ECDSA P-256,
#   ecdsa-with-SHA384, SAN localhost / *.e2b.app / 127.0.0.1) si no existe
#   o con -Force, y restringe la clave con icacls.
# - Crea start.bat y start.ps1 con rutas absolutas del interprete.
#
# Ejemplos
#   powershell -ExecutionPolicy Bypass -File .\install.ps1
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -PythonPath "C:\Program Files\Python312\python.exe"
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -Force -Launch
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -Python 3.13
# =====================================================================

[CmdletBinding()]
param(
    [string]$VenvDir     = '.vent',
    [string]$CertDir     = 'certs',
    [string]$CertName    = 'server',
    [int]   $CertDays    = 3650,
    [string]$CommonName  = 'localhost',
    [string]$Python      = '3.12',
    [string]$PythonPath  = '',
    [string]$OpenSSLPath = '',
    [int]   $Port        = 8443,
    [switch]$Force,
    [switch]$NoVenv,
    [switch]$NoWinget,
    [switch]$NoTrustCA,
    [switch]$Launch
)

$ErrorActionPreference = 'Stop'

function Step($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Fail($m) { Write-Host "[x] $m" -ForegroundColor Red }

# Join-Path seguro: devuelve $null si falta la raiz (env vars vacias)
function Jp($a, $b) { if ($a) { Join-Path $a $b } }

$root = if ($PSScriptRoot) { $PSScriptRoot }
        elseif ($MyInvocation.MyCommand.Path) { Split-Path -Parent $MyInvocation.MyCommand.Path }
        else { (Get-Location).Path }

Push-Location $root
try {

    Write-Host ''
    Write-Host '  ==========================================================' -ForegroundColor Magenta
    Write-Host '   YUNA CONSOLE - Instalador Windows - HTTPS ECDSA P-256    ' -ForegroundColor Magenta
    Write-Host '  ==========================================================' -ForegroundColor Magenta
    Write-Host ''

    # -------------------------------------------------------------
    # 0) Refrescar PATH desde el Registro (expandiendo %VARIABLES%)
    # -------------------------------------------------------------
    function Expand-PathList([string]$raw) {
        if (-not $raw) { return @() }
        $out = New-Object 'System.Collections.Generic.List[string]'
        foreach ($p in ($raw -split ';')) {
            if (-not $p) { continue }
            $t = $p.Trim()
            if (-not $t) { continue }
            try { $t = [Environment]::ExpandEnvironmentVariables($t) } catch { }
            $t = $t.Trim().TrimEnd('\')
            if ($t) { $out.Add($t) }
        }
        if ($out.Count -eq 0) { return @() }
        return @($out.ToArray() | Select-Object -Unique)
    }

    function Refresh-PathFromRegistry {
        $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
        $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        $list = New-Object 'System.Collections.Generic.List[string]'
        foreach ($p in (Expand-PathList $machine)) { $list.Add($p) }
        foreach ($p in (Expand-PathList $userPath)) { $list.Add($p) }
        foreach ($p in (Expand-PathList $env:PATH)) { $list.Add($p) }
        if ($list.Count -eq 0) { return }
        $env:PATH = (@($list.ToArray() | Select-Object -Unique) -join [IO.Path]::PathSeparator)
    }

    Step 'Refrescando PATH desde el Registro (Machine + User)...'
    Refresh-PathFromRegistry

    # -------------------------------------------------------------
    # 1) Python: descubrimiento sin depender del PATH
    # -------------------------------------------------------------
    #  El alias del Microsoft Store (WindowsApps\python.exe) intercepta
    #  'python' y 'python3' aunque Python este instalado en Program Files.
    #  Por eso se excluye explicitamente y se busca por otras vias.
    #  El probe se escribe en un FICHERO .py y se ejecuta por ruta, no con -c:
    #  PowerShell arma la linea de 64 bits como  python.exe -c "...."  y las
    #  comillas dobles del codigo Python rompean argv (msvcrt), de modo que
    #  el interprete recibe un programa corrupto y sale con codigo != 0.
    #  Ese era el fallo real: ni 'py.exe' ni C:\Program Files\Python312
    #  \python.exe pasaban el sondaje.
    $tmpBase = if ($env:TEMP) { $env:TEMP } elseif ($env:TMP) { $env:TMP } else { $root }
    $probeFile = Join-Path $tmpBase 'yuna_py_probe.py'
    $probeSrc = @(
        "import sys",
        "print(str(sys.executable) + '##' + '.'.join(map(str, sys.version_info[:3])))"
    ) -join "`n"
    try { Set-Content -LiteralPath $probeFile -Value $probeSrc -Encoding ASCII } catch { }

    function Probe-PythonExe([string]$exe, [string]$pfile) {
        if (-not $exe) { return @{ Ok = $false; Why = 'ruta vacia' } }
        if (-not (Test-Path -LiteralPath $exe)) { return @{ Ok = $false; Why = 'no existe' } }
        if ($exe -match '(?i)\\WindowsApps\\') { return @{ Ok = $false; Why = 'alias del Microsoft Store' } }
        if ($exe -match '(?i)\\Microsoft\\.StoreApp\\') { return @{ Ok = $false; Why = 'alias del Microsoft Store' } }
        $o = ''
        $rc = -1
        try {
            if ($pfile -and (Test-Path -LiteralPath $pfile)) { $o = (& $exe $pfile 2>$null) -join "`n" }
            else { $o = (& $exe --version 2>$null) -join "`n" }
            $rc = $LASTEXITCODE
        } catch { return @{ Ok = $false; Why = ('lanzo: ' + $_.Exception.Message) } }
        if ($rc -ne 0) { return @{ Ok = $false; Why = ('salio con codigo ' + $rc) } }
        $line = ''
        foreach ($l in ("$o" -split "`n")) { if ($l -match '##') { $line = "$l".Trim(); break } }
        $real = $exe
        if ($line) {
            $bits = $line -split '##', 2
            if ($bits.Count -lt 2) { return @{ Ok = $false; Why = 'salida no parseable' } }
            if ($bits[1] -notmatch '^(\d+)\.(\d+)(?:\.(\d+))?') { return @{ Ok = $false; Why = 'version no reconocida' } }
            $real = $bits[0].Trim().Trim('"')
        } elseif ("$o" -match '(?i)Python\s+(\d+)\.(\d+)(?:\.(\d+))?') {
            # plan B: salida de 'python --version' (sin ruta del interprete)
        } else {
            return @{ Ok = $false; Why = 'sin salida utilizable' }
        }
        $maj = [int]$Matches[1]
        $min = [int]$Matches[2]
        $pat = 0
        if ($Matches[3]) { $pat = [int]$Matches[3] }
        if (-not $real -or -not (Test-Path -LiteralPath $real) -or $real -match '(?i)\\WindowsApps\\') { $real = $exe }
        return @{
            Ok      = $true
            Exe     = $real
            Version = ($maj.ToString() + '.' + $min.ToString() + '.' + $pat.ToString())
            M       = $maj
            N       = $min
            P       = $pat
        }
    }

    function Get-PythonFromRegistry {
        $list = New-Object 'System.Collections.Generic.List[string]'
        $roots = @(
            'HKLM:\SOFTWARE\Python\PythonCore',
            'HKLM:\SOFTWARE\WOW6432Node\Python\PythonCore',
            'HKCU:\SOFTWARE\Python\PythonCore',
            'HKCU:\SOFTWARE\WOW6432Node\Python\PythonCore'
        )
        foreach ($r in $roots) {
            if (-not (Test-Path $r)) { continue }
            $tags = @(Get-ChildItem $r -ErrorAction SilentlyContinue)
            foreach ($tag in $tags) {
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
        return $list
    }

    function Get-PythonFromDirs {
        $list = New-Object 'System.Collections.Generic.List[string]'
        $bases = @(
            $env:ProgramFiles,
            ${env:ProgramFiles(x86)},
            $env:LOCALAPPDATA,
            (Jp $env:LOCALAPPDATA 'Programs\Python'),
            $env:USERPROFILE,
            $env:SystemDrive
        )
        foreach ($base in $bases) {
            if (-not $base -or -not (Test-Path -LiteralPath $base)) { continue }
            $dirs = @(Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue |
                      Where-Object { $_.Name -match '(?i)^Python ?3' })
            foreach ($d in $dirs) {
                $list.Add((Join-Path $d.FullName 'python.exe'))
                $list.Add((Join-Path $d.FullName 'python\python.exe'))
            }
        }
        return $list
    }

    function Get-PythonFromLauncher {
        $list = New-Object 'System.Collections.Generic.List[string]'
        $py = @(Get-Command py -ErrorAction SilentlyContinue)
        if ($py.Count -eq 0) { return $list }
        $o = ''
        try { $o = (& $py[0].Source --list-paths 2>$null) -join "`n" } catch { $o = '' }
        if (-not $o) { try { $o = (& $py[0].Source -0p 2>$null) -join "`n" } catch { $o = '' } }
        foreach ($m in [regex]::Matches($o, '[A-Za-z]:[^|"<>\r\n]*?python\.exe')) {
            $list.Add($m.Value.Trim())
        }
        return $list
    }

    function Get-PythonFromPath {
        $list = New-Object 'System.Collections.Generic.List[string]'
        foreach ($name in @('python3.12', 'python3', 'python', 'py')) {
            foreach ($c in @(Get-Command $name -ErrorAction SilentlyContinue)) {
                if ($c.Source) { $list.Add($c.Source) }
            }
        }
        return $list
    }

    # -Python puede ser una version ('3.12') o una ruta; -PythonPath fuerza la ruta
    $wantMaj = 3
    $wantMin = -1
    $wantTag = '3'
    $reqVer  = '3.12'
    $explicit = $PythonPath
    if (-not $explicit -and ($Python -match '\\' -or $Python -match '(?i)python(\.exe)?$')) {
        $explicit = $Python
    }
    if ($Python -match '^(\d+)\.(\d+)$') {
        $wantMaj = [int]$Matches[1]
        $wantMin = [int]$Matches[2]
        $wantTag = "$wantMaj.$wantMin"
        $reqVer  = $wantTag
    } elseif ($Python -match '^(\d+)$') {
        $wantMaj = [int]$Matches[1]
        $wantTag = "$wantMaj"
        $reqVer  = $wantTag
    }
    if ($explicit) { Step "Interprete indicado por el usuario: $explicit" }

    Step "Localizando Python $Python (sin depender del PATH)..."

    $pool = New-Object 'System.Collections.Generic.List[string]'
    if ($explicit) { $pool.Add($explicit) }
    foreach ($x in (Get-PythonFromRegistry))   { $pool.Add($x) }
    foreach ($x in (Get-PythonFromDirs))       { $pool.Add($x) }
    foreach ($x in (Get-PythonFromLauncher))   { $pool.Add($x) }
    foreach ($x in (Get-PythonFromPath))       { $pool.Add($x) }

    $good = New-Object 'System.Collections.Generic.List[object]'
    $seen = @{}
    $diag = New-Object 'System.Collections.Generic.List[string]'
    $skippedAlias = $false
    foreach ($exe in $pool) {
        if (-not $exe) { continue }
        $key = "$exe".ToLower()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        if ($exe -match '(?i)\\WindowsApps\\') { $skippedAlias = $true }
        $res = Probe-PythonExe $exe $probeFile
        if ($res.Ok) { $good.Add($res) }
        else { $diag.Add(("{0}  ->  {1}" -f $exe, $res.Why)) }
    }

    $sel = $null
    $exact = @($good | Where-Object { $_.M -eq $wantMaj -and ($wantMin -lt 0 -or $_.N -eq $wantMin) })
    if ($exact.Count -gt 0) { $sel = $exact[0] }
    else {
        $compat = @($good | Where-Object { $_.M -ge 3 -and $_.N -ge 9 } |
                    Sort-Object -Property @{Expression='M';Descending=$true},
                                    @{Expression='N';Descending=$true})
        if ($compat.Count -gt 0) { $sel = $compat[0] }
    }

    # Ultima alternativa: instalar Python con winget (no interactivo)
    if (-not $sel -and -not $NoWinget -and (Get-Command winget -ErrorAction SilentlyContinue)) {
        Warn "Python $Python no esta instalado. Intentando instalarlo con winget..."
        try {
            & winget install --id ("Python.Python." + $reqVer) --exact `
                --accept-source-agreements --accept-package-agreements --silent 2>&1 | Out-Host
        } catch {
            Warn ("winget devolvio: {0}" -f $_.Exception.Message)
        }
        Refresh-PathFromRegistry
        $pool2 = New-Object 'System.Collections.Generic.List[string]'
        if ($explicit) { $pool2.Add($explicit) }
        foreach ($x in (Get-PythonFromRegistry)) { $pool2.Add($x) }
        foreach ($x in (Get-PythonFromDirs))     { $pool2.Add($x) }
        foreach ($x in (Get-PythonFromLauncher)) { $pool2.Add($x) }
        foreach ($x in (Get-PythonFromPath))     { $pool2.Add($x) }
        foreach ($exe in $pool2) {
            if (-not $exe) { continue }
            $info = Probe-PythonExe $exe $probeFile
            if (-not $info.Ok) { continue }
            if ($info.M -eq $wantMaj -and ($wantMin -lt 0 -or $info.N -eq $wantMin)) { $sel = $info; break }
            if (-not $sel) { $sel = $info }
        }
    }

    # Red de seguridad: existe un python.exe plausible pero el sondaje fallo
    if (-not $sel) {
        $flat = ($reqVer -replace '\.', '')
        $pats = @(('Python' + [regex]::Escape($flat)), ('Python ?' + [regex]::Escape($reqVer)))
        $fallback = New-Object 'System.Collections.Generic.List[string]'
        foreach ($exe in $pool) {
            if (-not $exe -or $exe -match '(?i)\\WindowsApps\\') { continue }
            if (-not (Test-Path -LiteralPath $exe)) { continue }
            foreach ($pt in $pats) {
                if ($exe -match $pt) { $fallback.Add($exe); break }
            }
        }
        if ($fallback.Count -gt 0) {
            Warn ('El sondaje fallo pero existe un interprete plausible: {0}' -f $fallback[0])
            Warn 'Se usara directamente (se vera si funciona al crear el venv).'
            $sel = @{ Exe = $fallback[0]; Version = 'desconocida'; M = $wantMaj; N = $wantMin; P = 0 }
        }
    }

    if (-not $sel) {
        Fail "Python $Python no encontrado en el Registro, ni en Program Files, ni con el lanzador 'py'."
        $why = @($diag | Select-Object -Unique | Select-Object -First 8)
        if ($why.Count -gt 0) {
            Warn 'Sondaje de candidatos (por que no sirvieron):'
            foreach ($w in $why) { Warn ("   {0}" -f $w) }
        }
        if ($skippedAlias) {
            Warn "Se ignoro el alias del Microsoft Store (WindowsApps\\python.exe): no es un interprete real."
            Warn "Opcion A: desactiva 'Alias de aplicacion de ejecucion de Python' en Configuracion > Aplicaciones."
        }
        Warn "Opciones:"
        Warn ("  1) Indica la ruta exacta: .\install.ps1 -PythonPath 'C:\Program Files\Python312\python.exe'")
        Warn "  2) Crea el venv a mano:  & 'C:\Program Files\Python312\python.exe' -m venv .vent"
        Warn ("  3) winget install --id Python.Python." + $reqVer + " --exact")
        Warn ("  4) Ejecuta este script en una ventana NUEVA de PowerShell para heredar el PATH actualizado.")
        exit 1
    }

    $pyExe = $sel.Exe
    if ($wantMin -ge 0 -and ($sel.M -ne $wantMaj -or $sel.N -ne $wantMin)) {
        Warn ("No se encontro Python {0}; se usara Python {1} -> {2}" -f $reqVer, $sel.Version, $pyExe)
    } else {
        Ok ("Python {0} -> {1}" -f $sel.Version, $pyExe)
    }

    # -------------------------------------------------------------
    # 2) OpenSSL (PATH + rutas conocidas + winget + cryptography)
    # -------------------------------------------------------------
    function Find-OpenSSL {
        if ($OpenSSLPath -and (Test-Path -LiteralPath $OpenSSLPath)) {
            $v = ''
            try { $v = (& $OpenSSLPath version 2>$null) -join '' } catch { $v = '' }
            if ($v) { return @{ Exe = $OpenSSLPath; Version = ("$v".Trim() -split '\s+')[0] } }
        }
        $cmd = @(Get-Command openssl -ErrorAction SilentlyContinue)
        if ($cmd.Count -gt 0) {
            $v = ''
            try { $v = (& $cmd[0].Source version 2>$null) -join '' } catch { $v = '' }
            if ($LASTEXITCODE -eq 0 -and $v) {
                return @{ Exe = $cmd[0].Source; Version = ("$v".Trim() -split '\s+')[0] }
            }
        }

        $pf    = $env:ProgramFiles
        $pf86  = ${env:ProgramFiles(x86)}
        $local = $env:LOCALAPPDATA
        $pgd   = $env:ProgramData

        $cands = New-Object 'System.Collections.Generic.List[string]'
        $cands.Add((Jp $pf    'OpenSSL-Win64\bin\openssl.exe'))
        $cands.Add((Jp $pf    'OpenSSL-Win32\bin\openssl.exe'))
        $cands.Add((Jp $pf    'OpenSSL\bin\openssl.exe'))
        $cands.Add((Jp $pf86  'OpenSSL-Win32\bin\openssl.exe'))
        $cands.Add((Jp $pf86  'OpenSSL-Win64\bin\openssl.exe'))
        $cands.Add((Jp $local 'Programs\OpenSSL-Win64\bin\openssl.exe'))
        $cands.Add((Jp $local 'Microsoft\WinGet\Links\openssl.exe'))
        $cands.Add((Jp $pgd   'chocolatey\bin\openssl.exe'))
        $cands.Add((Jp $local 'scoop\apps\openssl\current\bin\openssl.exe'))
        $cands.Add((Jp $pf    'Git\usr\bin\openssl.exe'))
        $cands.Add((Jp $pf    'Git\mingw64\bin\openssl.exe'))
        $cands.Add((Jp $pf86  'Git\usr\bin\openssl.exe'))
        $cands.Add('C:\msys64\usr\bin\openssl.exe')
        $cands.Add('C:\msys64\mingw64\bin\openssl.exe')
        $cands.Add('C:\openssl\bin\openssl.exe')
        $cands.Add('C:\Program Files\OpenSSL-Win64\bin\openssl.exe')

        foreach ($base in @($pf, $pf86)) {
            if (-not $base -or -not (Test-Path -LiteralPath $base)) { continue }
            $dirs = @(Get-ChildItem -LiteralPath $base -Directory -Filter 'OpenSSL*' -ErrorAction SilentlyContinue)
            foreach ($dir in $dirs) { $cands.Add((Join-Path $dir.FullName 'bin\openssl.exe')) }
        }

        foreach ($exe in $cands) {
            if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { continue }
            $v = ''
            try { $v = (& $exe version 2>$null) -join '' } catch { $v = '' }
            if ($LASTEXITCODE -eq 0 -and $v) {
                return @{ Exe = $exe; Version = ("$v".Trim() -split '\s+')[0] }
            }
        }
        return $null
    }

    Step 'Localizando OpenSSL...'
    $ssl = Find-OpenSSL
    if ($ssl) {
        Ok ("OpenSSL {0} -> {1}" -f $ssl.Version, $ssl.Exe)
    } else {
        Warn 'OpenSSL no esta en PATH ni en las rutas habituales (ShiningLight no lo anade al PATH).'

        if (-not $NoWinget -and (Get-Command winget -ErrorAction SilentlyContinue)) {
            Step 'Intentando instalar ShiningLight.OpenSSL.Light con winget...'
            try {
                & winget install --id ShiningLight.OpenSSL.Light --exact `
                    --accept-source-agreements --accept-package-agreements 2>&1 | Out-Host
            } catch {
                Warn ("winget devolvio: {0}" -f $_.Exception.Message)
            }
            Refresh-PathFromRegistry
            $ssl = Find-OpenSSL
            if ($ssl) { Ok ("OpenSSL {0} disponible tras winget -> {1}" -f $ssl.Version, $ssl.Exe) }
        }

        if (-not $ssl) {
            Step 'Alternativa sin openssl.exe: modulo Python cryptography...'
            $hasCrypto = $false
            try { & $pyExe -c 'import cryptography' 2>$null; $hasCrypto = ($LASTEXITCODE -eq 0) } catch { $hasCrypto = $false }
            if (-not $hasCrypto) {
                Step 'Instalando cryptography...'
                try { & $pyExe -m pip install --quiet --disable-pip-version-check cryptography 2>&1 | Out-Host } catch { Warn 'pip fallo.' }
                try { & $pyExe -c 'import cryptography' 2>$null; $hasCrypto = ($LASTEXITCODE -eq 0) } catch { $hasCrypto = $false }
            }
            if (-not $hasCrypto) {
                Fail 'No se pudo localizar OpenSSL ni instalar cryptography.'
                Fail 'Opciones: reinicia PowerShell y reintenta, o ejecuta:'
                Fail ("   {0} -m pip install cryptography" -f $pyExe)
                Fail '   o anade C:\Program Files\OpenSSL-Win64\bin al PATH del sistema.'
                exit 1
            }
            Ok 'cryptography disponible -> certificado ECDSA P-256 sin openssl.exe'
        }
    }

    # -------------------------------------------------------------
    # 3) Virtualenv .vent
    # -------------------------------------------------------------
    if (-not $NoVenv) {
        Step "Preparando entorno virtual '$VenvDir'..."
        $venvPy = Jp (Join-Path $root $VenvDir) 'Scripts\python.exe'
        if ($venvPy -and (Test-Path -LiteralPath $venvPy)) {
            Warn "'$VenvDir' ya existe; no se recrea."
            $pyExe = $venvPy
        } else {
            $vout = ''
            try { $vout = (& $pyExe -m venv $VenvDir 2>$null) -join "`n" } catch { $vout = $_.Exception.Message }
            if ($venvPy -and (Test-Path -LiteralPath $venvPy)) {
                Ok "Venv creado en '$VenvDir'."
                $pyExe = $venvPy
            } else {
                $brief = @(($vout -split "`n") | Where-Object { $_ } | Select-Object -First 3)
                if ($brief.Count -gt 0) { Warn ('venv: ' + ($brief -join ' | ')) }
                Warn 'No se pudo crear el venv; se usara el interprete base.'
            }
        }
    } else {
        Warn 'Entorno virtual omitido (-NoVenv).'
    }

    # -------------------------------------------------------------
    # 3b) El interprete FINAL debe poder emitir el certificado
    #     (si no hay openssl.exe hace falta 'cryptography' en ESTE python,
    #     que tras el paso 3 es el del .vent, no el del sistema)
    # -------------------------------------------------------------
    if (-not $ssl) {
        Step 'Verificando cryptography en el interprete que usara server.py...'
        $canCrypto = $false
        try { & $pyExe -c 'import cryptography' 2>$null; $canCrypto = ($LASTEXITCODE -eq 0) } catch { $canCrypto = $false }
        if (-not $canCrypto) {
            Step 'Instalando cryptography en el interprete seleccionado...'
            try { & $pyExe -m pip install --quiet --disable-pip-version-check cryptography 2>&1 | Out-Host } catch { Warn 'pip devolvio error.' }
            try { & $pyExe -c 'import cryptography' 2>$null; $canCrypto = ($LASTEXITCODE -eq 0) } catch { $canCrypto = $false }
        }
        if (-not $canCrypto) {
            Fail ('No hay openssl.exe ni cryptography en ' + $pyExe)
            Fail 'Prueba sin winget (-NoWinget) o instala OpenSSL y reintentalo.'
            exit 1
        }
        Ok 'cryptography disponible en el interprete seleccionado.'
    }

    # -------------------------------------------------------------
    # 4) requirements.txt (vacio: solo stdlib)
    # -------------------------------------------------------------
    Step 'Asegurando requirements.txt...'
    $reqPath = Join-Path $root 'requirements.txt'
    if (-not (Test-Path -LiteralPath $reqPath)) {
        $reqText = @(
            '# Proyecto sin dependencias obligatorias de Python (solo stdlib).',
            '# Requiere Python 3.12 y, para generar el certificado ECDSA P-256:',
            '#   - OpenSSL (openssl.exe en PATH o en C:\Program Files\OpenSSL-Win64\bin)',
            '#   - o bien: pip install cryptography  (respaldo usado por install.ps1)',
            '# Sin pip install obligatorio, sin npm y sin CDN.'
        ) -join "`r`n"
        Set-Content -LiteralPath $reqPath -Value $reqText -Encoding ASCII
        Ok 'requirements.txt creado.'
    } else {
        Warn 'requirements.txt ya existe.'
    }

    # -------------------------------------------------------------
    # 5) CA local + certificado ECDSA P-256 emitido por ella
    # -------------------------------------------------------------
    #  La criptografia se delega en 'python server.py --setup-cert': unica fuente
    #  de verdad, y ya sabe (a) usar openssl.exe o el modulo cryptography, (b) ver
    #  y re-crear un par roto (KEY_VALUES_MISMATCH) y (c) escribir la cadena
    #  hoja+CA que el navegador necesita para mostrar el candado.
    Step 'Preparando CA local y certificado ECDSA P-256...'
    $certDirAbs = Join-Path $root $CertDir
    if (-not (Test-Path -LiteralPath $certDirAbs)) { New-Item -ItemType Directory -Path $certDirAbs -Force | Out-Null }
    $keyPath   = Join-Path $certDirAbs ($CertName + '-key.pem')
    $certPath  = Join-Path $certDirAbs ($CertName + '-cert.pem')
    $caPath    = Join-Path $certDirAbs 'yuna-ca.pem'
    $caKeyPath = Join-Path $certDirAbs 'yuna-ca-key.pem'
    $caCN      = 'YUNA Local CA'

    # Que los dos ficheros EXISTAN no prueba que sean el par correcto: un
    # instalador interrumpido deja clave nueva + certificado viejo y el servidor
    # revienta con ssl.SSLError: [X509: KEY_VALUES_MISMATCH]. Se verifica cargando
    # el par en ssl.SSLContext mediante un .py temporal (las comillas dobles
    # dentro de 'python -c' rompen argv en Windows).
    function Test-CertPair([string]$cfile, [string]$kfile) {
        if (-not (Test-Path -LiteralPath $cfile)) { return $false }
        if (-not (Test-Path -LiteralPath $kfile)) { return $false }
        if (-not $pyExe) { return $true }
        $checkFile = Join-Path $tmpBase 'yuna_pair_check.py'
        $checkSrc = @(
            "import ssl, sys",
            "c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)",
            "c.load_cert_chain(sys.argv[1], sys.argv[2])",
            "print('MATCH')"
        ) -join "`n"
        try { Set-Content -LiteralPath $checkFile -Value $checkSrc -Encoding ASCII } catch { return $true }
        $o = ''
        $rc = -1
        try { $o = (& $pyExe $checkFile $cfile $kfile 2>$null) -join ''; $rc = $LASTEXITCODE }
        catch { $o = ''; $rc = 1 }
        Remove-Item -LiteralPath $checkFile -Force -ErrorAction SilentlyContinue
        if ($rc -ne 0) { return $false }
        if ("$o" -notmatch 'MATCH') { return $false }
        return $true
    }

    # La hoja debe venir acompanada de la CA (2 bloques PEM) o el navegador no
    # puede armar la cadena y seguira con NET::ERR_CERT_AUTHORITY_INVALID.
    function Has-CaChain([string]$cfile) {
        if (-not (Test-Path -LiteralPath $cfile)) { return $false }
        $txt = ''
        try { $txt = Get-Content -LiteralPath $cfile -Raw } catch { return $false }
        return ([regex]::Matches($txt, 'BEGIN CERTIFICATE').Count -ge 2)
    }

    $pairOk = Test-CertPair $certPath $keyPath
    if ($pairOk -and (Test-Path -LiteralPath $caPath) -and -not (Has-CaChain $certPath)) {
        Warn 'El certificado es autofirmado (no trae la cadena de la CA local): se re-emite.'
        $pairOk = $false
    }

    if ((-not $Force) -and $pairOk -and (Test-Path -LiteralPath $caPath)) {
        Ok 'CA y certificado ya presentes, coherentes y con cadena: no se regeneran (-Force).'
    } else {
        if ($Force) { Step 'Regeneracion forzada (-Force)...' }
        Remove-Item -LiteralPath $certPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $keyPath -Force -ErrorAction SilentlyContinue
        $env:YUNA_CERT_NAME = $CertName
        $env:YUNA_LEAF_DAYS = "$CertDays"
        $sanList = New-Object 'System.Collections.Generic.List[string]'
        foreach ($d in @($CommonName, 'localhost', '*.e2b.app')) {
            if ($d -and -not $sanList.Contains($d)) { $sanList.Add($d) }
        }
        $env:YUNA_SAN = (@($sanList) -join ',')
        $setupArgs = New-Object 'System.Collections.Generic.List[string]'
        $setupArgs.Add((Join-Path $root 'server.py'))
        $setupArgs.Add('--setup-cert')
        if ($Force) { $setupArgs.Add('--force-cert') }
        Step 'Generando con server.py --setup-cert (CA 10 anos + hoja corta)...'
        $log = ''
        try { $log = (& $pyExe @setupArgs 2>&1) -join "`n" } catch { $log = $_.Exception.Message }
        foreach ($l in ($log -split "`n")) {
            if ("$l".Trim()) { Write-Host ('     ' + "$l".Trim()) -ForegroundColor DarkGray }
        }
        if (-not ((Test-Path -LiteralPath $keyPath) -and (Test-Path -LiteralPath $certPath))) {
            Fail 'server.py no genero el par de certificados.'
            exit 1
        }
        if (-not (Test-CertPair $certPath $keyPath)) {
            Fail ('El par generado no carga en TLS; revisa la carpeta ' + $CertDir)
            exit 1
        }
        if (-not (Test-Path -LiteralPath $caPath)) {
            Warn 'No se pudo crear la CA local: el certificado queda autofirmado (candado con aviso).'
        } else {
            Ok 'Certificado ECDSA P-256 emitido por la CA local, con cadena hoja+CA.'
        }
    }
    $env:YUNA_CERT_NAME = ''
    $env:YUNA_LEAF_DAYS = ''
    $env:YUNA_SAN = ''

    # -------------------------------------------------------------
    # 5b) Permisos NTFS de la clave privada
    # -------------------------------------------------------------
    try {
        if (Get-Command icacls -ErrorAction SilentlyContinue) {
            $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            foreach ($f in @($keyPath, $caKeyPath)) {
                if ($f -and (Test-Path -LiteralPath $f)) {
                    & icacls $f /inheritance:r /grant ($me + ':F') 2>$null | Out-Null
                }
            }
            Ok "Permisos de las claves privadas restringidos a $me"
        }
    } catch {
        Warn 'No se pudieron ajustar los permisos ACL de las claves privadas.'
    }

    # -------------------------------------------------------------
    # 5c) Confianza del navegador: raiz local y politica HSTS cacheada
    # -------------------------------------------------------------
    if ((-not $NoTrustCA) -and (Test-Path -LiteralPath $caPath)) {
        Step 'Confianza del navegador: instalando la CA local en el almacen de raices...'
        $already = $false
        try {
            $stored = @(Get-ChildItem -Path 'Cert:\CurrentUser\Root' -ErrorAction Stop |
                        Where-Object { $_.Subject -match $caCN })
            if ($stored.Count -gt 0) { $already = $true }
        } catch { $already = $false }
        if ($already) {
            Ok 'La CA local ya estaba instalada como raiz de usuario.'
        } elseif (Get-Command certutil -ErrorAction SilentlyContinue) {
            $ct = ''
            try { $ct = (& certutil -addstore -user Root $caPath 2>&1) -join "`n" } catch { $ct = $_.Exception.Message }
            if ($LASTEXITCODE -eq 0 -or $ct -match 'Cert Add Cert Store') {
                Ok 'CA instalada como raiz de usuario: Edge y Chrome muestran el candado completo.'
            } else {
                Warn 'certutil no pudo importar la CA. Importala a mano con:'
                Warn ('   certutil -addstore -user Root "' + $caPath + '"')
                Warn '   (o doble clic en yuna-ca.pem > Instalar certificado > Usuario actual >'
                Warn '    Entidades de certificacion de raiz confiables)'
            }
        } else {
            Warn ('certutil no esta disponible; importa manualmente ' + $caPath)
        }
        Warn ('Para quitar la confianza cuando termines:  certutil -delstore -user Root "' + $caCN + '"')
    } elseif (Test-Path -LiteralPath $caPath) {
        Warn ('-NoTrustCA activa: para el candado ejecuta  certutil -addstore -user Root "' + $caPath + '"')
    }

    Write-Host ''
    Warn 'Si el navegador ya mostro "el sitio web usa HSTS", esa politica queda CACHEADA y'
    Warn 'oculta el enlace "Continuar" aunque el servidor ya no envie HSTS. Se limpia asi:'
    Warn '   edge://net-internals/#hsts  ->  Delete domain security policies  ->  localhost  ->  Delete'
    Warn '   (en Chrome: chrome://net-internals/#hsts) y despues reinicia el navegador.'


    # -------------------------------------------------------------
    # 6) Lanzadores start.bat / start.ps1 (ruta absoluta del interprete)
    # -------------------------------------------------------------
    $bat = '@echo off' + "`r`n" +
           'cd /d "%~dp0"' + "`r`n" +
           'set PORT=' + $Port + "`r`n" +
           'if exist "' + $pyExe + '" (' + "`r`n" +
           '    "' + $pyExe + '" server.py' + "`r`n" +
           ') else (' + "`r`n" +
           '    py -' + $wantTag + ' server.py' + "`r`n" +
           ')' + "`r`n" +
           'pause'
    Set-Content -LiteralPath (Join-Path $root 'start.bat') -Value $bat -Encoding ASCII

    $ps1 = "`$ErrorActionPreference = 'Stop'" + "`r`n" +
           'Set-Location -LiteralPath (Split-Path -Parent $MyInvocation.MyCommand.Path)' + "`r`n" +
           "`$env:PORT = '" + $Port + "'" + "`r`n" +
           '$exe = ' + ("'" + $pyExe + "'") + "`r`n" +
           'if (-not (Test-Path -LiteralPath $exe)) { $exe = $null }' + "`r`n" +
           'if ($exe) { & $exe server.py } else { & py -' + $wantTag + ' server.py }'
    Set-Content -LiteralPath (Join-Path $root 'start.ps1') -Value $ps1 -Encoding ASCII
    Ok ("Lanzadores creados: start.bat y start.ps1 (puerto " + $Port + ")")

    # -------------------------------------------------------------
    # 7) Verificacion y resumen
    # -------------------------------------------------------------
    Step 'Verificando que clave y certificado forman un par TLS valido...'
    if (Test-CertPair $certPath $keyPath) {
        Ok 'Par coherente: ssl.SSLContext.load_cert_chain() lo acepta.'
    } else {
        Fail 'El par certificado/clave NO es coherente; borra la carpeta certs y repite con -Force.'
    }

    if ($ssl) {
        $txt = ''
        try { $txt = (& $ssl.Exe x509 -in $certPath -noout -text 2>$null) -join "`n" } catch { $txt = '' }
        if ($txt -match '(?m)^\s*Signature Algorithm:\s*(\S+)')  { $sigAlg = $Matches[1] } else { $sigAlg = '?' }
        if ($txt -match '(?m)^\s*Public Key Algorithm:\s*(\S+)') { $pubAlg = $Matches[1] } else { $pubAlg = '?' }
        if ($txt -match '(?m)^\s*ASN1 OID:\s*(\S+)')             { $crv = $Matches[1] } else { $crv = '?' }
        Ok ("openssl x509: $pubAlg / $crv / $sigAlg")
    }

    Write-Host ''
    Ok 'Instalacion completada.'
    Write-Host ("  Python : {0}" -f $pyExe)
    Write-Host ("  Venv   : {0}" -f $VenvDir)
    Write-Host ("  Cert   : {0}" -f $certPath)
    Write-Host ("  Key    : {0}" -f $keyPath)
    if (Test-Path -LiteralPath $caPath) { Write-Host ("  CA     : {0}" -f $caPath) }
    Write-Host ("  Arrancar: .\start.bat  ->  https://localhost:{0}" -f $Port) -ForegroundColor Cyan
    Write-Host ("  Activar entorno -> .\{0}\Scripts\Activate.ps1" -f $VenvDir) -ForegroundColor Yellow
    Write-Host ''

    if ($Launch) {
        Step 'Arrancando consola...'
        & $pyExe (Join-Path $root 'server.py')
    }

}
finally {
    if ($probeFile -and (Test-Path -LiteralPath $probeFile)) {
        Remove-Item -LiteralPath $probeFile -Force -ErrorAction SilentlyContinue
    }
    Pop-Location
}
