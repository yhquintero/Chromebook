# Recuperación de Acer Chromebook 15 CB5-571 (YUNA / AURON_YUNA)

**Síntoma:** LEDs encendidos al darle encendido, pero sin imagen ni respuesta de video, tras cambiar el firmware/BIOS para instalar Windows por UEFI.

### Diagnóstico a partir de las fotos del repositorio (`images/Acer_CB5-571`)

| Foto | Lo que se ve | Conclusión |
| --- | --- | --- |
| `acer_3.jpeg`, `20261223_192452.jpg` | Etiqueta **CB5-571-C10Z**, 19 V⎓3.42 A, S/N NX.A19UN.AA014636147A7B00 | Confirma board **`YUNA` / `AURON_YUNA`** |
| `20261223_193203.jpg` | Script `[2026-12-201]`, `Fw WP: **Enabled**`, opciones 2/3/4 con `[WP]` | El **tornillo de protección aún estaba puesto** |
| `20261223_194215.jpg` / `194242.jpg` | `flashrom --wp-status`: `WP: write protect is disabled`, rango `0,0`; `FREG0`/`FREG2` read-only por ME activo | Eso es solo **software WP**, no desactiva el tornillo físico; no fue el error |
| `20261223_194252.jpg`, `194559.jpg`, `20261224_082437.jpg` | `Fw WP: Disabled`, tapa abierta, **tornillo WP retirado** | Paso de hardware bien hecho ✔ |
| `20261223_200326.jpg` | Script guardó **`stock-firmware-YUNA-20261223.rom`** en `SanDisk Cruiser Edge (29.1 GB)` y descargó **`coreboot_edk2-auron_yuna-mrchromebox_20261228.rom`** | **¡Tienes el backup completo del stock!** Es tu seguro de vida |
| `20261223_200332.jpg` | `Full ROM firmware successfully installed/updated`, `Fw Type: Full ROM / UEFI (pending reboot)` | La grabación terminó sin error |
| `20261223_200416.jpg`, `20261224_082530`–`082712` | Backlight encendido, 2 LEDs azules, **ventilador sin girar**, sin imagen | **La ROM `20261228` no arranca en este YUNA** |

**Causa:** el build **`20261228`** (publicado el 28/12/2026, el mismo día del flasheo) tiene problemas en esta plataforma; ese mismo día se reportaron regresiones en builds `2612.0` ([MrChromebox/firmware#1088](https://github.com/MrChromebox/firmware/issues/1088)), y el propio menú UEFI del script ofrece *«Rollback to Previous UEFI Release (MrChromebox-2609.3)»*. En `sources.sh` del script, la versión anterior estable es **`2609.3` / `20261027`** y la actual `2612.1` / `20261229`. **No fue un error de tu procedimiento ni una falla de la pantalla: es la imagen descargada.**

**Antes de cualquier cosa:** copia `stock-firmware-YUNA-20261223.rom` del USB SanDisk a tu PC y a la nube y **no lo borres ni lo sobrescribas**. Contiene tu firmware de fábrica completo (IFD + ME + BIOS + VPD + HWID + serial).

### Secuencia recomendada para este caso concreto

1. **CH341A 3.3 V + clip SOIC-8** → leer y grabar **`stock-firmware-YUNA-20261223.rom`** (no hace falta shellball ni VPD, ya los trae). Con esto el equipo **vuelve a ChromeOS de fábrica** y confirmas que el hardware está sano.
2. Para continuar hacia Windows, **NO vuelvas a usar `20261228`**. Descarga una versión estable anterior:
   ```bash
   ./download-fullrom.sh 2609.3 auron_yuna
   # coreboot_edk2-auron_yuna-mrchromebox_20261027.rom
   ```
   y grábala con el CH341A, o bien desde ChromeOS con el script → opción **4) Flash Custom Firmware** apuntando a ese `.rom`. (Si llegaras a arrancar la UEFI nueva, el menú ofrece la opción **6) Rollback to Previous UEFI Release (2609.3)**.)
3. Con la UEFI estable funcionando: `Esc` → **Boot Manager** → USB de **Windows 10 x64** en GPT/UEFI.

> **Nota sobre el chip a pinzar:** en la placa (foto `20261223_194559.jpg`) el chip del BIOS es el **SOIC-8 de 8 patas marcado `Winbond 25Q64`**, situado en la zona del disipador de cobre / junto a los dos capacitores azules. **No pinces** el chip `SK hynix H26M…` (es el eMMC/SSD) ni el `W25X40` (firmware de la EC). Confirma siempre la inscripción `25Q64` antes de conectar el clip.

---

### Cuadro clínico confirmado (caso real)

> «Se apaga con una sola pulsación del botón de encendido; al volver a abrir/encender se enciende la luz de la pantalla pero no muestra nada; el ventilador no gira en absoluto; no tengo HDMI.»

**Interpretación:**
- Que **un solo toque al botón lo apague** significa que la **EC (controlador embebido) sí está viva y registrando el estado "encendido"**; no es un fallo eléctrico total ni una batería muerta.
- Que la **pantalla encienda su luz (backlight) pero sin imagen** significa que la EC alimenta el panel, pero **no llega ninguna señal de video desde el procesador**.
- Que el **ventilador nunca gire** es la señal decisiva: en el firmware de MrChromebox el ventilador se activa muy al principio como prueba de vida; si nunca arranca, **coreboot/UEFI no está ejecutándose** → el chip SPI quedó con una imagen corrupta, incompleta o sin IFD/ME tras el cambio a UEFI.

**Conclusión:** no es la pantalla, ni el cable LVDS, ni el disco, ni el USB de Windows; **no hace falta HDMI**. La única vía para continuar es **regrabar el chip SPI con un programador externo CH341A** (Paso 3). Una vez regrabado, la pantalla interna volverá a mostrar el menú UEFI y podrás instalar Windows/Linux desde USB sin monitor externo.

---

## 1. Qué pasó (diagnóstico)

Tu equipo es un **Acer Chromebook 15 CB5-571 / C910**, *board name* **`AURON_YUNA`** (HWID `YUNA*`), Intel Broadwell (2015), con **firmware coreboot + UEFI en un chip SPI Winbond W25Q64FV de 8 MB (SOIC-8, 3.3 V)** y protección contra escritura mediante un **tornillo (WP screw)** en la placa. [1][2][3]

Para instalar Windows por UEFI se graba una **UEFI Full ROM** (MrChromebox), que reemplaza *todo* el firmware (incluida la zona de arranque de ChromeOS). Si:

- no se retiró el tornillo de protección contra escritura antes de flashear,
- el flasheo se interrumpió o falló,
- se grabó una imagen para otro board o incompleta (sin IFD/ME),
- o se cambiaron los registros de write-protect sin deshabilitarlos bien,

el chip queda con una imagen corrupta/incompleta: la EC enciende los LEDs, pero el procesador nunca inicializa la pantalla. **Es exactamente el caso documentado en usuarios del CB5-571 "YUNA": "no enciende, cero respuesta salvo los LEDs de power y batería", solucionado regrabando el chip con un programador externo.** [4][5]

> Nota importante: al instalar UEFI Full ROM desaparece el modo de recuperación de ChromeOS (`Esc + Actualizar + Encendido`). Si el firmware quedó corrupto, **ya no existe un modo de recuperación por software**: hay que regrabar el chip SPI físicamente. [6][7]

---

## 2. Paso 0 — Descartar causas simples antes de abrir el equipo (10 min)

Haz esto antes de comprar herramientas:

1. **Descarga completa de la EC:** desconecta el cargador, mantén pulsado el botón de encendido **60 segundos**, suelta y vuelve a conectar solo el cargador. Espera 90 s. (Si el equipo estuvo mucho tiempo con la batería agotada, deja cargando 30 min; LED ámbar parpadeante = batería muy baja.)
2. **Primer arranque lento:** tras flashear UEFI Full ROM, el primer arranque puede tardar **30–60 s o más** antes de encender la pantalla. No lo apagues antes de 2 minutos. [8]
3. **Monitor externo por HDMI:** conecta un monitor/TV por HDMI. Si da imagen ahí, el firmware sí arrancó y el problema es del panel/backlight o del cable LVDS, **no del BIOS**.

   > **¿Y si no tienes monitor/TV HDMI?** El CB5-571 **solo tiene una salida de video: HDMI de tamaño completo** (además de 1× USB 2.0, 1× USB 3.0 y lector SD; *no* tiene USB-C, VGA ni DVI) [15][16], así que no hay otro puerto al que puedas conectar una pantalla.
   >
   > - **Para hacer la prueba igualmente:** usa un TV de casa/trabajo, pide prestado un monitor, o consigue un cable HDMI + adaptador **HDMI→DVI** (pasivo, muy barato) o **HDMI→VGA** (activo) si tu monitor tiene DVI/VGA. **No compres un adaptador USB→HDMI (DisplayLink)**: necesita drivers de un sistema operativo y no muestra el arranque ni el menú UEFI; tampoco sirve un adaptador USB-C→HDMI porque este equipo no tiene USB-C.
   > - **Para decidir si hace falta la pantalla, usa señales sin video** (ver tabla de abajo): ventilador, actividad USB y prueba de la linterna sobre el LCD.
   > - **Lo más importante:** si sospechas de un flasheo fallido, **no necesitas ver nada**. El programador CH341A del Paso 3 *diagnostica y repara en el mismo paso*: al leer el chip con `flashrom` ves si está corrupto (todo `FF`/`00`, sin `auron_yuna`, sin IFD) y acto seguido lo regrabas. Es la única vía fiable cuando el firmware no arranca, y es exactamente lo que resolvió los casos documentados en este modelo [4][5].

4. **Pruebas sin monitor para saber si el firmware está vivo:**
   - **Ventilador:** en el firmware de MrChromebox, el ventilador y los LEDs del teclado se usan como señal temprana de "vida" [5]. Si el ventilador **no gira en absoluto** al encender → firmware SPI corrupto (casi seguro). Si gira un instante y se apaga → coreboot empezó a inicializar y falló después.
   - **Linterna sobre la pantalla:** en una habitación oscura, ilumina la pantalla en ángulo con el teléfono. Si se distinguen imágenes tenues o el logotipo, hay video pero **el backlight está apagado** (fallo de panel/backlight/cable, no de BIOS).
   - **Actividad USB:** conecta un pendrive con LED o un teclado USB con LED de `Num Lock`. Que el LED del pendrive **parpadee** al dar encendido (no solo quede encendido fijo por el 5 V en espera) o que responda `Num Lock` indica que el controlador USB se inicializó → el firmware sí está vivo.
   - **LED de `Bloq Mayús` / `Caps Lock`:** si cambia al pulsarlo, la EC está respondiendo (indicador débil, porque la EC puede controlarlo por sí sola, pero orienta).
5. **Prueba de teclas de arranque** (con el cargador conectado, mantén pulsada la tecla y luego da encendido):
   - `Esc` → menú de arranque UEFI (EDK2 / Boot Manager), si la UEFI quedó viva.
   - `Esc + Actualizar (F2) + Encendido` → modo Recovery de ChromeOS, **solo si aún queda firmware stock**.
   - `Ctrl + D` / `Ctrl + L` → modo desarrollador / arranque legacy, solo con firmware stock.
6. **Observa los signos de vida** para orientar el diagnóstico:

| Síntoma | Interpretación probable |
| --- | --- |
| LEDs encendidos, **ventilador no gira**, teclas sin efecto | Firmware SPI corrupto o IFD/ME dañado → **regrabación externa (Paso 3)** |
| LEDs encendidos, **ventilador gira** o cambia de rpm, hay respuesta a `Esc` | El firmware arranca; prueba HDMI y USB de arranque (Paso 2) |
| LED de batería ámbar parpadeando | Batería descargada/falla de carga, cargar antes de diagnosticar |

---

## 3. Paso 1 — Intentar recuperación por software (solo si hay respuesta)

Si con `Esc` aparece el menú UEFI o logras arrancar algo:

1. Crea un **USB de arranque UEFI de 64 bits** (Ubuntu Live USB con Rufus en modo **GPT / UEFI**, o un USB de instalación de Windows 10 x64).
2. Enciende manteniendo `Esc` → **Boot Manager** → selecciona el USB.
3. Si arranca Linux, ejecuta el script oficial de MrChromebox desde una terminal (no desde WSL ni desde una VM):

   ```bash
   curl -LO mrchromebox.tech/firmware-util.sh && sudo bash firmware-util.sh
   ```

   - Si tienes una **copia de seguridad de tu firmware original**, elige *Restore Stock Firmware* y selecciona el archivo.
   - Si quieres seguir con Windows/Linux, elige **Install/Update UEFI (Full ROM) Firmware** para regrabar limpiamente.
   - **Requisito:** el tornillo WP debe estar retirado y la protección por software deshabilitada; el script lo gestiona, pero el tornillo físico tiene que estar fuera. [9][10]

Si no aparece ningún menú ni imagen ni con HDMI, pasa directamente al Paso 3.

---

## 4. Paso 2 — Preparar el entorno de regrabación (en otra PC)

Necesitas **otra computadora** y:

- Un programador **CH341A USB** con **salida 3.3 V** (placa verde con "3.3V fix", o adaptador nivel 3.3 V). **Advertencia:** muchos CH341A baratos dan 5 V y pueden quemar el chip; el W25Q64FV funciona a 3.3 V. Confirma la tensión según la referencia impresa en tu chip. [11][12]
- Un **clip SOIC-8 / SOP8** (pinza para chip de 8 patas sin desoldar).
- Un **USB Live de Ubuntu 64 bits** para arrancar la PC auxiliar (o Linux instalado) con `flashrom`.
- **Destornillador PH0 y PH00**, espátula plástica, alcohol isopropílico.
- Opcional: adaptador ZIF por si hay que desoldar el chip.

---

## 5. Paso 3 — Regrabar el chip SPI (solución definitiva)

### 5.1 Desmontaje

1. Apaga el equipo, desconecta el cargador y **retira la batería** antes de tocar la placa.
2. Quitas los **18 tornillos PH0 de 6 mm** de la tapa inferior y levantas la tapa con espátula plástica (guía de desmontaje: [iFixit CB5-571](https://www.ifixit.com/Guide/Acer+Chromebook+15+CB5-571-C09S+Battery+Replacement/100811)).
3. Desconecta el conector blanco de la batería (con un solo tornillo PH00 que lo sujeta).
4. Localiza el **chip SPI de 8 pines**: suele ser un **Winbond W25Q64FV / W25Q64BV (8 MB, 8192 kB)**, a veces impreso como `25Q64FVSIG`. **No confundirlo con el chip de la EC `W25X40` (512 kB)**, que NO se debe tocar. [3][4][13]
5. Aprovecha para **retirar el tornillo de write-protect (WP)** si aún está puesto (foto de referencia en [GalliumOS Wiki](https://wiki.galliumos.org/images/9/97/WP-screw-02.jpg); más info en [SuperUser](https://superuser.com/questions/936731/where-is-the-hardware-write-protect-screw-on-the-acer-chromebook-15-cb5-571)). También deja la batería desconectada durante todo el proceso.

### 5.2 Conexión del programador

- **Equipo completamente sin energía** (sin cargador y sin batería).
- Alinea el **pin 1 del chip** (marcado con un punto o muesca) con el **cable rojo / pin 1 del clip**. Una pinza al revés puede cortocircuitar la placa.
- Conecta el clip al CH341A y el CH341A al puerto USB de la PC auxiliar **antes** de encenderla.

### 5.3 Verificar y hacer respaldo

Arranca la PC auxiliar con Ubuntu Live USB, abre terminal:

```bash
sudo apt update && sudo apt install flashrom
sudo flashrom -p ch341a_spi
```

Debe detectar algo como: `Found Winbond flash chip "W25Q64.V" (8192 kB, SPI) on ch341a_spi.`

Si no lo detecta: revisa la orientación del pin 1, limpia las patas del chip con alcohol, reasienta el clip (el mal contacto es la causa #1 de fallos) y reintenta. Persistiendo, habrá que desoldar el chip y programarlo en el zócalo ZIF. [11]

**Antes de borrar nada, guarda dos copias del estado actual:**

```bash
sudo flashrom -p ch341a_spi -r dump1.bin
sudo flashrom -p ch341a_spi -r dump2.bin
sha256sum dump1.bin dump2.bin
```

Si los hashes coinciden, la lectura es fiable. Guarda `dump1.bin` en otro dispositivo: es tu respaldo (podría contener aún VPD/HWID útiles).

### 5.4 Obtener la imagen correcta para `auron_yuna`

Elige **una** de estas tres opciones:

**A) Quieres conservar/volver a ChromeOS y ya tenías un backup del stock hecho por el script de MrChromebox**
→ usa ese archivo `stock-firmware-auron_yuna-....rom` (ya incluye serial/HWID/VPD).

**B) Quieres dejar la UEFI para instalar Windows o Linux (recomendado si ibas en ese camino)**

```bash
wget https://raw.githubusercontent.com/MrChromebox/scripts/main/download-fullrom.sh
chmod +x download-fullrom.sh
./download-fullrom.sh auron_yuna
```

Descarga `coreboot_edk2-auron_yuna-mrchromebox_<fecha>.rom` (la imagen correcta para CB5-571/C910). [3][14]

**C) Quieres volver a ChromeOS pero NO tienes backup**
→ extraer el *shellball* desde la imagen de recuperación de ChromeOS (necesita ~5 GB libres):

```bash
wget https://raw.githubusercontent.com/coreboot/coreboot/raw/refs/heads/main/util/chromeos/crosfirmware.sh
bash crosfirmware.sh auron_yuna
```

Produce `coreboot-Google_Auron_Yuna.<versión>.bin`. Es genérica: no trae tu número de serie/HWID, pero funciona. [11]

**Preservar VPD / HWID (opcional pero recomendable si usas B o C):**

```bash
wget https://mrchromebox.tech/files/util/cbfstool.tar.gz && tar -zxf cbfstool.tar.gz
wget https://mrchromebox.tech/files/util/gbb_utility.tar.gz && tar -zxf gbb_utility.tar.gz
./cbfstool dump1.bin read -r RO_VPD -f vpd.bin
./gbb_utility dump1.bin --get --hwid | sed 's/^hardware_id: //' > hwid.txt
# Para UEFI Full ROM:
./cbfstool <imagen.rom> write -r RO_VPD -f vpd.bin
./cbfstool <imagen.rom> add -n hwid -f hwid.txt -t raw
# Para shellball de ChromeOS:
./gbb_utility <imagen.bin> --set --hwid="$(cat hwid.txt)"
```

Si `dump1.bin` está corrupto y no puedes extraer VPD/HWID, puedes omitir este paso: el equipo arrancará con un HWID genérico (solo afecta al número de serie/MAC reportados). [11]

### 5.5 Grabar (importante: conservar IFD y Intel ME)

En equipos Intel **no sobrescribas toda la flash** si la imagen no incluye el descriptor/ME válido; graba solo la región `bios` usando el IFD de la propia imagen:

```bash
sudo flashrom -p ch341a_spi -w <archivo-imagen> --ifd -i bios -N
sudo flashrom -p ch341a_spi -v <archivo-imagen> --ifd -i bios
```

Debe terminar con `VERIFY OK` / `VERIFIED`. [11]

Si es la **primera vez** que se instala UEFI Full ROM viniendo de firmware stock, limpia además los registros de protección por software:

```bash
sudo flashrom -p ch341a_spi --wp-disable
sudo flashrom -p ch341a_spi --wp-range 0,0
```

> **No uses el software Windows del CH341A** (AsProgrammer/NeoProgrammer): hay casos documentados en este modelo de que reporta éxito pero no graba correctamente. Usa `flashrom` en Linux. [4][5]

### 5.6 Reensamblar y probar

1. Desconecta el CH341A de la PC, luego retira el clip del chip.
2. Vuelve a conectar la batería (puedes dejar el tornillo WP fuera), coloca la tapa.
3. Conecta el cargador y enciende. **Espera hasta 60–90 s** en el primer arranque.
4. **Cómo confirmar que funcionó SIN monitor HDMI:** al encender debe **girar el ventilador** (aunque sea unos segundos) y la **pantalla interna debe mostrar el logotipo/linea de arranque o el menú UEFI** al mantener `Esc`. En cuanto coreboot inicializa, la pantalla integrada vuelve a funcionar: no necesitas HDMI para instalar el sistema.
5. Si sigue con backlight encendido pero sin imagen y **ventilador sin girar**: repite la grabación 1–2 veces (en este modelo se documentaron casos que necesitaron varios intentos hasta que el clip contactó bien), confirma que `flashrom` terminó con `VERIFIED`, y verifica que usaste `--ifd -i bios` y la imagen para `auron_yuna`. [5]

---

## 6. Después de recuperarlo: instalar Windows por UEFI

1. Con la **UEFI Full ROM** funcionando, crea un USB de Windows **10 x64** en modo **GPT + UEFI** (Rufus: selección *Disk or ISO image*, *GPT*, *UEFI (non-CSM)*, sistema de archivos FAT32).
2. Enciende manteniendo `Esc` → **Boot Manager** → USB.
3. Instala en modo UEFI sobre el SSD interno (partición GPT, borra las particiones viejas de ChromeOS).
4. **Limitaciones reales de este equipo (Broadwell, 2015):**
   - **Windows 11 no es oficialmente compatible** (CPU de 5ª generación, sin TPM 2.0). Windows 10 x64 es la opción viable.
   - Acer no publicó drivers de Windows para el CB5-571: Wi-Fi, audio, touchpad o suspensión pueden quedar sin driver o funcionar parcialmente.
   - Alternativa más fiable para este hardware: **Linux x64 ligero** (Linux Mint XFCE, Lubuntu, o ChromeOS restaurado con el shellball). [8][10]

---

## 7. Fuentes

[1] MrChromebox — Supported Devices: https://docs.mrchromebox.tech/docs/supported-devices.html
[2] MrChromebox — Disabling Firmware Write Protection: https://docs.mrchromebox.tech/docs/firmware/wp/disabling.html
[3] MrChromebox — Firmware Update Types: https://docs.mrchromebox.tech/docs/firmware/types.html
[4] Reddit r/GalliumOS — "Un-Bricking Acer YUNA 15 CB5-571-C09S": https://www.reddit.com/r/GalliumOS/comments/7ucrxc/unbricking_acer_yuna_15_cb5571c09s/
[5] Reddit r/chrultrabook — "Acer CB5-571 does not power up": https://www.reddit.com/r/chrultrabook/comments/8u4ipa/acer_cb5571_does_not_power_up/
[6] MrChromebox — FAQ: https://docs.mrchromebox.tech/docs/faq.html
[7] MrChromebox — Unbricking with a CH341A USB Programmer: https://docs.mrchromebox.tech/docs/support/unbricking/unbrick-ch341a.html
[8] Blog técnico — Instalación UEFI Full ROM en CB5-571-C4T3: https://luppeng.wordpress.com/2023/11/26/replace-chromeos-with-lubuntu-22-04-on-acer-chromebook-15-cb5-571-series/
[9] MrChromebox — Firmware Utility Script: https://docs.mrchromebox.tech/docs/fwscript.html
[10] MrChromebox/scripts — device-db.sh: https://github.com/MrChromebox/scripts/blob/main/device-db.sh
[11] Guía oficial de desbriqueo CH341A (flashrom, shellball, VPD, `--ifd -i bios`): https://docs.mrchromebox.tech/docs/support/unbricking/unbrick-ch341a.html
[12] Precauciones de voltaje CH341A 3.3 V / 5 V: https://shillehtek.com/blogs/shillehtek-product-manuals/ch341a-usb-eeprom-bios-programmer-manual
[13] Identificación de chip SPI vs chip EC: https://docs.mrchromebox.tech/docs/support/unbricking/unbrick-ch341a.html
[14] MrChromebox/scripts — download-fullrom.sh: https://github.com/MrChromebox/scripts/blob/main/download-fullrom.sh
[15] Acer CB5-571 / C910 Official Specifications (PDF): https://plasico.bg/resources/chromebook15cb5-571melvitapsv003.pdf
[16] iFixit — Acer Chromebook 15 CB5-571-C09S Repair Help (puertos): https://www.ifixit.com/Device/Acer_Chromebook_15_CB5-571-C09S
