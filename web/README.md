# YUNA CONSOLE · Consola interactiva de recuperación CB5-571

Aplicación web autohospedada, colorida y sin dependencias para diagnosticar, decodificar firmware y recuperar un **Acer Chromebook 15 CB5-571-C10Z (AURON_YUNA / YUNA)**.

## Arranque

```bash
python3 web/server.py          # escucha en https://0.0.0.0:8443
```

Requiere solo **Python 3.12 + OpenSSL** (para generar el certificado ECDSA P-256 si no existe). Si no hay `openssl` en `PATH`, `server.py` usa automáticamente el módulo Python `cryptography` como respaldo. Sin `npm`, sin CDN.

### Windows (instalador automatizado)

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1   # o pwsh si usas PowerShell 7
```

`install.ps1` **no depende del `PATH` para encontrar Python**: lo descubre en el Registro (`HKLM/HKCU\SOFTWARE\Python\PythonCore\*\InstallPath`), en las carpetas habituales (`C:\Program Files\Python312`, `%LOCALAPPDATA%\Programs\Python\Python3xx`, `C:\Python3xx`), con el lanzador `py --list-paths` y, por último, en el `PATH` ya **refrescado y expandido** desde el Registro (`%USERPROFILE%` y compañía). Descarta el **alias del Microsoft Store** (`%LOCALAPPDATA%\Microsoft\WindowsApps\python.exe`), que no es un intérprete real y es la causa habitual de «Python no encontrado» aunque `C:\Program Files\Python312` esté instalado y en el `PATH`.

Para OpenSSL hace lo mismo: `PATH` + rutas de ShiningLight/WinGet/Chocolatey/Scoop/Git/MSYS2, y si no existe usa o instala el módulo `cryptography` para generar **el mismo certificado ECDSA P-256** sin `openssl.exe`. Además crea el entorno virtual **`.vent`**, asegura `requirements.txt` (vacío, solo stdlib), genera `certs/server-key.pem` y `certs/server-cert.pem` (ECDSA P-256 / SHA-384, SAN `localhost`/`*.e2b.app`/`127.0.0.1`, ACL restringida con `icacls`) y escribe `start.bat` / `start.ps1` con la **ruta absoluta** del intérprete resuelto.

`server.py` detecta automáticamente tanto `certs/server-*.pem` como `certs/ec-p256.*`.

Opciones: `-Python 3.12`, `-PythonPath C:\Program Files\Python312\python.exe`, `-OpenSSLPath ...`, `-Port 8443`, `-VenvDir .vent`, `-CertName server`, `-CertDays 3650`, `-CommonName localhost`, `-Force` (regenera el certificado), `-NoVenv`, `-NoWinget`, `-Launch`.

El sondaje de cada candidato **no usa `python -c "..."`**: PowerShell arma la línea de órdenes como `python.exe -c "...."` y las comillas dobles del código Python rompen `argv` (reglas msvcrt), así que el intérprete recibe un programa corrupto y sale con código ≠ 0 —se traducía en «Python no encontrado» teniendo Python 3.12 instalado en `C:\Program Files\Python312`. Ahora el script de sondaje se escribe en `%TEMP%\yuna_py_probe.py` y se ejecuta por ruta, sin comillas en la línea de órdenes. Si aun así fallara, queda una red de seguridad: si existe un `python.exe` cuyo directorio coincide con la versión pedida, se usa directamente (avisando), y al final se lista **por qué** rechazó cada candidato.

Si quieres dejar de pagar el peaje del alias del Store: **Configuración → Aplicaciones → Configuración avanzada de aplicaciones → «Alias de aplicación de ejecución de Python»** → desactivar.

> **Importante:** `install.ps1` se mantiene deliberadamente en **ASCII puro y sin bloques de comentario `<# ... #>`**. Windows PowerShell 5.1 lee los ficheros sin BOM con la codepage ANSI del sistema; si aparecen tildes o `·` dentro de la ayuda commentada, el analizador puede cerrar el bloque antes de tiempo y producir errores del tipo `ParserError: Falta la expresión después del operador unario "-"`.

## Solución de problemas en Windows

### `ssl.SSLError: [X509: KEY_VALUES_MISMATCH] key values mismatch`

Significa que `web\certs\server-key.pem` y `web\certs\server-cert.pem` proceden de **generaciones distintas**: típico resto de un instalador interrumpido (se regeneró la clave pero quedó el certificado viejo, o viceversa). Que los dos ficheros existan **no** demuestra que sean el par correcto.

Ambos lados lo verifican ahora de forma activa:

- **`server.py`** carga el par en `ssl.SSLContext` antes de escuchar; si falla o está caducado, lo borra, lo regenera (OpenSSL o `cryptography`) y arranca. También puedes forzarlo: `$env:YUNA_FORCE_CERT = "1"` (o `python server.py --force-cert`).
- **`install.ps1`** hace dos comprobaciones antes de dar el certificado por bueno: cargar el par con `ssl.SSLContext.load_cert_chain()` (mediante un `.py` temporal, no `python -c`) y comparar el SHA-256 de la clave pública PEM exportada con `openssl pkey -pubout` frente a `openssl x509 -pubkey`. Si difieren, regenera ambos ficheros y vuelve a verificar.

Recuperación manual en tu PC:

```powershell
cd D:\Proyectos\Github\Chromebook\web
Remove-Item .\certs\*.pem, .\certs\*.crt, .\certs\*.key -Force -ErrorAction SilentlyContinue
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Force
```

### `ParserError` tras un `git pull`

Si `install.ps1` vuelve a fallar al parsear, comprueba que no quedó una fusión duplicada (debe haber **una sola** línea `[CmdletBinding()]` y **una sola** `param(`):

```powershell
(Select-String -Path .\install.ps1 -Pattern '^\[CmdletBinding\(\)\]','^param\(').Count   # debe dar 2
(Select-String -Path .\install.ps1 -Pattern '^<<<<<<<','^>>>>>>>').Count                # debe dar 0
```

## Asesoría de lenguajes

| Capa | Elección | Por qué |
| --- | --- | --- |
| Interfaz | **HTML5 + CSS3 + JavaScript ES2020 (Vanilla)** | Auditables, offline, cero cadena de suministro; `Web Crypto API` para SHA-256 local del ROM |
| Servidor HTTPS | **Python 3 · `http.server` + `ssl` + OpenSSL** | Soporte nativo de ECDSA P-256 y TLS 1.3; sin frameworks |
| Hardware | **Bash + `flashrom` (Linux)** | Herramienta oficial de MrChromebox; evita el software Windows del CH341A |
| Alternativa GUI | **AsProgrammer + driver WCH `CH341PAR`** | Solo si no se puede arrancar un Live USB de Linux |

## Seguridad

- Certificado **ECDSA NIST P-256 (`prime256v1`)** firmado con `ecdsa-with-SHA384` (`web/certs/`, ignorado por Git).
- **TLS 1.3 / 1.2**, intercambio **ECDHE sobre P-256**, suites **AES-256-GCM / ChaCha20-Poly1305** (AEAD), sin RSA estático ni CBC.
- **HSTS**, **CSP estricta** (`default-src 'self'`, sin `unsafe-inline`, sin terceros), `nosniff`, `no-referrer`, `Permissions-Policy`.
- Servidor **de solo lectura**: `POST/PUT/DELETE` → `405`. Todo el progreso y el análisis de ROM ocurren en el navegador (`localStorage`, `FileReader`, `crypto.subtle`), sin subir archivos.
- El servidor detecta TLS vs HTTP plano en el mismo puerto para ser compatible con el proxy HTTPS de la vista previa (que termina TLS con certificado validado por el navegador → candado activo).

## Funcionalidades

1. **Centro de mando**: identificación del equipo, progreso global y ruta maestra en 6 fases.
2. **Diagnóstico**: motor de triagem por síntomas + **decodificador de ROM local** (tamaño, FMAP de 31 regiones, IFD, HWID, versión, SHA-256, veredicto de grabación segura).
3. **Ruta interactiva**: 12 fases, 50 tareas, compuertas de seguridad obligatorias (voltaje ≤3,3 V, backup verificado, `--ifd -i bios`, versión UEFI 2609.3) y comandos adaptativos Linux/Windows · stock/UEFI.
4. **Tablero de tareas**: filtros, impresión y exportación/importación JSON.
5. **Biblioteca de comandos** buscable y **asesoría de software/lenguajes**.
6. **Panel de seguridad** con estado del contexto seguro y detalle criptográfico.
