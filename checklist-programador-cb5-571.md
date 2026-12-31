# CHECKLIST DE RECUPERACIÓN — Acer Chromebook 15 CB5-571-C10Z (YUNA / AURON_YUNA)

**Programador:** AiTrip CH341A + pinza SOIC-8 (`B07VNVVXW6`)
**Chip objetivo:** Winbond **W25Q64FV/BV** · SOIC-8 · **8 MB (8192 kB)** · **3.3 V**
**Backup original (¡NO BORRAR!):** `stock-firmware-YUNA-20261223.rom` en el USB **SanDisk Cruiser Edge (29.1 GB)**

---

## 0. Software que debes descargar

### ✅ VÍA RECOMENDADA: Linux + `flashrom` (la usan los comandos de esta hoja)
| Qué | Cómo | Nota |
| --- | --- | --- |
| **Ubuntu 22.04 o 24.04 Live USB** | Descarga el ISO en `ubuntu.com` y créalo con Rufus en otra PC | Arranca la PC auxiliar con ese USB (sin instalar) |
| **flashrom** | `sudo apt update && sudo apt install -y flashrom` | **No necesita driver adicional**: el kernel Linux ya soporta CH341A y flashrom usa libusb |
| **download-fullrom.sh** | `wget https://raw.githubusercontent.com/MrChromebox/scripts/main/download-fullrom.sh` | Solo para bajar la UEFI estable `2609.3` |

> ❌ **No instales el CD ni el «CH341A Programmer» chino que viene con el kit**: es viejo y dio falsos «éxitos» de grabación en este modelo.

### Alternativa si SOLO tienes Windows (interfaz gráfica)
1. **Driver oficial WCH `CH341PAR`** (⚠️ **NO `CH341SER`**, ese es solo serie):
   https://www.wch-ic.com/downloads/CH341PAR_EXE.html
   Comprueba en *Administrador de dispositivos* que aparece **`USB-EPP/I2C… CH341A`** con **VID `1A86` / PID `5512`**.
2. **AsProgrammer** (open source, portable, sin instalador):
   https://github.com/nofeletru/UsbAsp-flash/releases → `AsProgrammer_2.1.2.zip`
   (fork mantenido: https://github.com/therealdreg/asprogrammer-dregmod/releases)
   Uso: `Hardware → CH341a` → `IC → Read ID` (o elegir `Winbond W25Q64FV/BV`) → `Read IC` dos veces → comparar archivos → `Open` el `.rom` → `Erase` → `Write` → `Verify`.
   ⚠️ Evita NeoProgrammer (cerrado, se baja de foros, hay reportes de paquetes infectados).
3. Si prefieres `flashrom` en Windows, necesitas **Zadig → WinUSB** sobre `1A86:5512`; ese driver **no es compatible** con AsProgrammer/CH341PAR al mismo tiempo. Elige **una** de las dos pilas.

---

## 0b. Verificación del archivo `stock-firmware-YUNA-20261223.rom` (YA ANALIZADO ✔)

Descargado de `images/Acer_CB5-571/` en este repositorio y verificado:

| Comprobación | Resultado |
| --- | --- |
| Tamaño | **8.388.608 bytes = exactamente 8 MB** (coincide con W25Q64) ✔ |
| SHA-256 | `dd44b37174a5f5752bbeee041da6f990474702449643bb3e49484e344fce907f` |
| FMAP `__FMAP__` @ `0x610000` | **Válido**, 31 regiones (`SI_DESC`, `SI_ME`, `SI_BIOS`, `RW_SECTION_A/B`, `WP_RO`, `GBB`, `RO_VPD`, `BOOT_STUB`) ✔ |
| Versión | `Google_Auron_yuna.6301.59.116` en `RW_FWID_A` y `RW_FWID_B` (coincide con tu captura del script) ✔ |
| `RO_FRID` | `Google_Auron_yuna.6301.59.5` ✔ |
| GBB HWID | `YUNA D25-C3E-J4Q-A4W` ✔ |
| Config coreboot | `CONFIG_BOARD_GOOGLE_AURON_YUNA=y` ✔ |

> ⚠️ **DETALLE CRÍTICO:** este archivo **NO es un volcado completo del chip**, sino **solo la región `SI_BIOS`** (`0x200000–0x7FFFFF`, 6 MB), tal como lo genera el script (`flashrom --ifd -i bios -r /tmp/bios.bin`). Las regiones `SI_DESC` (IFD, `0x000000–0x000FFF`) y `SI_ME` (`0x001000–0x1FFFFF`) aparecen en `FF` **a propósito**.
>
> - ✅ **SÍ**: grabarlo con `--ifd -i bios -N` (flashrom lee el IFD **del chip** y escribe solo la región BIOS; verificado en `libflashrom.c:558`). Conserva tu IFD, ME, VPD, HWID y número de serie.
> - ❌ **NUNCA** lo grabes con `-w archivo` sin `--ifd -i bios`: borrarías el IFD y el ME del chip y dejarías la placa irrecuperable por software.
> - Si `flashrom --ifd` llegara a decir `Couldn't parse the descriptor!`, el IFD del chip está dañado: en ese caso hay que usar una imagen **completa de 8 MB con IFD+ME** (`crosfirmware.sh auron_yuna`) e inyectar `RO_VPD`/HWID desde este backup.

---

## 1. Pre-vuelo (antes de tocar la placa)

- [ ] **Copiar `stock-firmware-YUNA-20261223.rom` del USB SanDisk a la PC y a la nube** (y verificar que pesa ~8 MB / `8388608` bytes).
- [ ] Tener **multímetro** a mano (imprescindible para el paso 2).
- [ ] Laptop **apagada**, **cargador desconectado**, **batería desconectada** ≥ 1 min (tapa ya abierta y tornillo WP retirado según tus fotos).
- [ ] **NO** conectar el adaptador 1.8 V: el W25Q64FV es **3.3 V**.
- [ ] Jumper del CH341A en **3.3 V**. Cable USB **corto** y directo a la PC (sin hub).
- [ ] Identificar el chip **Winbond `25Q64`** (SOIC-8, 8 patas, junto al tubo de cobre / capacitores azules). **NO** el `SK hynix H26M…` (eMMC) ni el `W25X40` (EC).

---

## 2. ⚠️ Verificación OBLIGATORIA de voltaje (antes de pinzar a la placa)

Con el CH341A enchufado a la PC (sin clip en la placa), jumper en **3.3 V**:

- [ ] Medir **VCC (pin 8 del zócalo) vs GND** → debe ser **≈ 3.3 V**.
- [ ] Medir **CS / CLK / MOSI vs GND** → deben ser **≈ 3.3 V, NO 5 V**.

Si las líneas de datos dan **5 V**, **NO lo conectes al Chromebook**: aplica el *3.3V fix* (cortar pista del pin 28 del CH341A y unirla a la salida de 3.3 V del AMS1117) o usa un programador con level-shifter. Referencia: `oldrigrevive.com/guides/ch341a-voltage-fix/`.

---

## 3. Conexión física

- [ ] Con el equipo **sin energía**, enganchar la pinza SOIC-8 al `W25Q64`.
- [ ] **Pin 1 del chip (punto/hendidura) ↔ cable ROJO de la pinza**. Revisar con lupa/foto del celular.
- [ ] Presionar suavemente hasta confirmar que las 8 patas hacen contacto.
- [ ] Conectar la pinza al conector SPI del CH341A y este al USB de la PC auxiliar.

---

## 4. Comandos exactos (Ubuntu Live USB)

```bash
sudo apt update && sudo apt install -y flashrom curl wget

# A) Detectar el programador y el chip
sudo flashrom -p ch341a_spi
# ✔ Esperado: Found Winbond flash chip "W25Q64.V" (8192 kB, SPI) on ch341a_spi
# ✘ Si no detecta: reposicionar pinza, limpiar patas con alcohol isopropílico, reintentar

# B) Respaldar el estado actual (roto) DOS veces y comparar
sudo flashrom -p ch341a_spi -r roto1.bin
sudo flashrom -p ch341a_spi -r roto2.bin
sha256sum roto1.bin roto2.bin          # los dos hashes DEBEN ser idénticos

# C) Copiar tu backup de fábrica desde el SanDisk y comprobar tamaño
cp "/media/ubuntu/SanDisk Cruiser Edge/stock-firmware-YUNA-20261223.rom" .
stat -c%s stock-firmware-YUNA-20261223.rom    # ✔ 8388608 (8 MB)

# D) GRABAR EL FIRMWARE ORIGINAL (recupera ChromeOS de fábrica)
sudo flashrom -p ch341a_spi -w stock-firmware-YUNA-20261223.rom --ifd -i bios -N
sudo flashrom -p ch341a_spi -v stock-firmware-YUNA-20261223.rom --ifd -i bios
sudo flashrom -p ch341a_spi --wp-disable
sudo flashrom -p ch341a_spi --wp-range 0,0
# ✔ Debe terminar con: VERIFIED

# E) Desconectar USB, retirar pinza, reconectar batería, cerrar tapa, enchufar cargador y encender
```

> **Si prefieres ir directo a la UEFI estable (sin pasar por ChromeOS)** — tu backup de fábrica sigue a salvo en el USB:
> ```bash
> wget https://raw.githubusercontent.com/MrChromebox/scripts/main/download-fullrom.sh
> chmod +x download-fullrom.sh
> ./download-fullrom.sh 2609.3 auron_yuna
> # NO uses 20261228 / 2612.0: es el build que no arrancó
> sudo flashrom -p ch341a_spi -w coreboot_edk2-auron_yuna-mrchromebox_20261027.rom --ifd -i bios -N
> sudo flashrom -p ch341a_spi -v coreboot_edk2-auron_yuna-mrchromebox_20261027.rom --ifd -i bios
> ```
> `--ifd -i bios` conserva el descriptor Intel y el ME del chip.

---

## 5. Comprobación SIN monitor HDMI

- [ ] Al encender, **el ventilador debe girar** (aunque sea unos segundos).
- [ ] La **pantalla interna debe mostrar imagen** (logo / pantalla de ChromeOS o menú UEFI al mantener `Esc`).
- [ ] Esperar hasta **90 s** en el primer arranque.
- [ ] Si sigue backlight encendido + ventilador quieto → **repetir paso D 1–2 veces** (contacto de pinza) y confirmar `VERIFIED`.

---

## 6. Después de recuperar (instalar Windows)

1. Ya en ChromeOS (o en UEFI 2609.3), si restauraste el stock y quieres UEFI:
   ```bash
   curl -LO mrchromebox.tech/firmware-util.sh && sudo bash firmware-util.sh
   ```
   → opción **4) Flash Custom Firmware** apuntando a `coreboot_edk2-auron_yuna-mrchromebox_20261027.rom` (o **6) Rollback to Previous UEFI Release (2609.3)** si entraste a la UEFI). **No instales 2612.0/20261228.**
2. Crear USB de **Windows 10 x64** con Rufus en **GPT / UEFI (no CSM)**, FAT32.
3. Mantener `Esc` al encender → **Boot Manager** → USB → instalar en modo UEFI.
4. Recordatorio: Windows 11 **no es compatible** (CPU Broadwell 5ª gen); no hay drivers oficiales Acer para Wi-Fi/audio/touchpad.

---

## 7. Solución rápida de problemas

| Síntoma | Causa / solución |
| --- | --- |
| `No EEPROM/flash device found` | Pin 1 invertido, pinza floja o patas sucias → reposicionar y limpiar |
| Los dos `sha256sum` no coinciden | Mal contacto o energía residual en la placa → batería desconectada, reclampear |
| `Image size doesn't match` | El `.rom` no es de 8 MB → verificar `stat -c%s` y usar `--ifd -i bios` |
| Graba `VERIFIED` pero no arranca | Repetir grabación; probar con el `stock-firmware-YUNA-20261223.rom`; si persiste, desoldar y programar en zócalo ZIF |
| `Error connecting CH341(-1)` (Windows) | Driver equivocado: instalar **CH341PAR**, no CH341SER; si usaste Zadig, reinstalar CH341PAR |

---
*Generado para el caso documentado en `images/Acer_CB5-571/` · Ver `recuperacion-acer-cb5-571.md` para el análisis completo.*
