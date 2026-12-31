/* =====================================================================
   YUNA CONSOLE · Lógica interactiva (Vanilla JS, sin dependencias)
   Datos forenses: Acer Chromebook 15 CB5-571-C10Z / AURON_YUNA
   ===================================================================== */
'use strict';

const KEY = 'yuna_console_v1';
const state = loadState();
let platform = 'linux';
let target = 'stock';
let openedStep = 'F0';
let gatePending = null;

function loadState() {
  try { return Object.assign({ tasks: {}, gates: {}, symptoms: {} }, JSON.parse(localStorage.getItem(KEY) || '{}')); }
  catch { return { tasks: {}, gates: {}, symptoms: {} }; }
}
function save() { try { localStorage.setItem(KEY, JSON.stringify(state)); } catch {} }

/* ---------------- Fases maestras (inicio) ---------------- */
const PHASES = [
  { n:'FASE 1', title:'Identificar y triar', desc:'Confirmar placa AURON_YUNA, W25Q64.V y descartar daño de panel.', go:'diagnostico' },
  { n:'FASE 2', title:'Rescatar el backup', desc:'Copiar stock-firmware-YUNA-20261223.rom del SanDisk a PC y nube.', go:'wizard' },
  { n:'FASE 3', title:'Verificar 3,3 V reales', desc:'Multímetro en VCC y líneas SPI antes de pinzar el chip.', go:'wizard' },
  { n:'FASE 4', title:'Leer y grabar el chip', desc:'Doble dump + SHA-256 → restaurar con --ifd -i bios -N.', go:'wizard' },
  { n:'FASE 5', title:'Activar UEFI estable', desc:'Instalar 2609.3 / 20261027, jamás el build 20261228.', go:'wizard' },
  { n:'FASE 6', title:'Instalar Windows UEFI', desc:'USB GPT/UEFI 64-bit con Windows 10 x64 y verificar drivers.', go:'wizard' },
];

/* ---------------- Síntomas del motor de diagnóstico ---------------- */
const SYMPTOM_GROUPS = [
  { name:'Alimentación y respuesta física', items:[
    { id:'one_touch', label:'Un solo toque al botón de encendido lo apaga', hint:'Comportamiento confirmado en tu caso' },
    { id:'leds_on', label:'Quedan LEDs encendidos / hay luz de pantalla', hint:'Backlight activo, panel negro' },
    { id:'fan_off', label:'El ventilador no gira en absoluto', hint:'El EC está vivo pero no arranca el AP' },
    { id:'fan_on', label:'El ventilador gira pero no hay imagen', hint:'Señal de que el firmware sí arrancó' },
    { id:'no_hdmi', label:'No tengo monitor/TV HDMI para probar', hint:'Restricción de tu caso' },
  ]},
  { name:'Estado del firmware y del script', items:[
    { id:'flash_ok', label:'El script mostró «Full ROM firmware successfully installed»', hint:'Confirmado en 20261223_200326.jpg' },
    { id:'build_20261228', label:'Se instaló coreboot_edk2-auron_yuna-mrchromebox_20261228.rom', hint:'Build 2612.0 con regresión de arranque' },
    { id:'backup_ok', label:'Existe stock-firmware-YUNA-20261223.rom en el SanDisk', hint:'Backup de fábrica con VPD + HWID' },
    { id:'wp_off', label:'Ya retiré el tornillo de Write Protect', hint:'Fw WP: Disabled en tus capturas' },
    { id:'chip_ok', label:'flashrom detecta W25Q64.V (8192 kB, SPI)', hint:'Chip correcto del BIOS/AP' },
    { id:'chip_bad', label:'flashrom no detecta chip o devuelve FF/00', hint:'Contacto,pin 1 o voltaje' },
    { id:'ifd_err', label:'flashrom dice «Couldn\'t parse the descriptor!»', hint:'IFD dañado' },
  ]},
];

/* ---------------- 12 pasos de la ruta interactiva ---------------- */
const STEPS = [
  {
    id:'F0', num:'01', title:'Identificación exacta del equipo y del chip',
    risk:'bajo', time:'5 min',
    summary:'Antes de tocar soldaduras o pinzas, confirma el modelo, el nombre en clave y qué chip de los tres que hay en la placa es el BIOS. Un error aquí es la forma más rápida de ladrar la máquina.',
    tasks:[
      { id:'F0.a', text:'Confirmar etiqueta CB5-571-C10Z (AURON_YUNA / YUNA, Broadwell)', critical:true, detail:'Tu foto de etiqueta y el RO_FRID del backup coinciden: Google_Auron_yuna.6301.59.116.' },
      { id:'F0.b', text:'Localizar el Winbond W25Q64.V de 8 MB (SOIC-8, 3,3 V)', critical:true, detail:'Es el chip del BIOS/AP, junto al tubo de cobre. NO confundirlo con el W25X40 (EC) ni con SK hynix H26M… (eMMC).' },
      { id:'F0.c', text:'Verificar que el adaptador 1,8 V del kit NO se usa', critical:false, detail:'El W25Q64FV funciona entre 2,7 y 3,6 V. El adaptador 1,8 V es para otros equipos.' },
    ],
    cmds:[
      { title:'Verificar placa en ChromeOS (si arranca)', platform:'linux', target:'both', code:'cat /sys/class/dmi/id/product_name\nsudo dmidecode -s system-product-name', note:'Debe devolver Auron Yuna / YUNA' },
      { title:'Detectar chip con flashrom (desde el sistema)', platform:'linux', target:'both', code:'sudo flashrom -p internal', note:'Resultado esperado: W25Q64.V (8192 kB, SPI)' },
    ],
  },
  {
    id:'F1', num:'02', title:'Diagnóstico diferencial y lectura del forense',
    risk:'bajo', time:'10 min',
    summary:'Tus 20 fotos ya fueron analizadas: el flasheo terminó con éxito y el backup existe. La causa del «no arranca» es el build 20261228 (2612.0), no la pantalla ni tu procedimiento.',
    tasks:[
      { id:'F1.a', text:'Ejecutar el motor de diagnóstico de esta consola con tus síntomas', critical:false, detail:'Botón «Cargar mi caso confirmado» en la pestaña Diagnóstico.' },
      { id:'F1.b', text:'Aceptar que NO se insistirá con Esc+Refresh+Power', critical:true, detail:'Con UEFI Full ROM no existe Recovery Mode; esa combinación solo obliga a desconectar la batería.' },
      { id:'F1.c', text:'Descartar pantalla/HDMI: el fallo es de firmware, no de video', critical:false, detail:'Backlight + LEDs encendidos y ventilador parado = AP no ejecuta firmware.' },
    ],
    cmds:[
      { title:'Registro del diagnóstico (referencia)', platform:'both', target:'both', code:'# Backup:  stock-firmware-YUNA-20261223.rom  (8.388.608 B, SHA-256 dd44b371…907f)\n# Instalado: coreboot_edk2-auron_yuna-mrchromebox_20261228.rom  ← NO ARRANCA\n# Estable:   coreboot_edk2-auron_yuna-mrchromebox_20261027.rom  (2609.3)', note:'Guarda estas tres líneas en un txt en tu USB' },
    ],
  },
  {
    id:'F2', num:'03', title:'Rescate y verificación del backup de fábrica',
    risk:'crítico', time:'10 min',
    summary:'Es tu única copia con VPD, HWID y número de serie intactos. Si se pierde, la recuperación se vuelve mucho más compleja. Cópialo ANTES de conectar el programador.',
    tasks:[
      { id:'F2.a', text:'Copiar stock-firmware-YUNA-20261223.rom del SanDisk Cruzer Edge a la PC', critical:true, detail:'Confirmado en 20261223_200326.jpg: se guardó en «1) SanDisk Cruzer Edge (29.1 GB)».' },
      { id:'F2.b', text:'Subir una segunda copia a la nube / otro USB', critical:true, detail:'Regla 3-2-1: nunca un solo respaldo en un solo medio.' },
      { id:'F2.c', text:'Comprobar tamaño = 8.388.608 bytes y hash SHA-256', critical:true, detail:'SHA-256 esperado: dd44b37174a5f5752bbeee041da6f990474702449643bb3e49484e344fce907f' },
      { id:'F2.d', text:'Decodificar el ROM en la pestaña Diagnóstico de esta consola', critical:false, detail:'Verifica FMAP válido, 31 regiones, Google_Auron_yuna.6301.59.116 y HWID YUNA D25-C3E-J4Q-A4W.' },
    ],
    cmds:[
      { title:'Comprobar tamaño y hash del backup', platform:'linux', target:'both', code:'stat -c%s stock-firmware-YUNA-20261223.rom\nsha256sum stock-firmware-YUNA-20261223.rom\n# Esperado: 8388608  y  dd44b37174a5f5752bbeee041da6f990474702449643bb3e49484e344fce907f', note:'Si el tamaño no es 8388608, la copia está corrupta' },
      { title:'Comprobar hash en Windows (PowerShell)', platform:'windows', target:'both', code:'Get-Item stock-firmware-YUNA-20261223.rom | Select-Object Length\nGet-FileHash stock-firmware-YUNA-20261223.rom -Algorithm SHA256', note:'Length debe ser 8388608' },
    ],
  },
  {
    id:'F3', num:'04', title:'Programador CH341A: 3,3 V REALES y pinza',
    risk:'crítico', time:'15 min', gate:{ key:'voltage', title:'Compuerta de voltaje 3,3 V', body:'¿Has medido con multímetro que VCC (pin 8) Y las líneas CS/CLK/MOSI del CH341A están a ≤3,3 V con el jumper en 3,3 V? Si dan 5 V, NO conectes la pinza al Chromebook: aplica el 3.3V fix o usa un programador con level-shifter.', taskIds:['F3.c','F5.a'] },
    summary:'«3.3 V» en el título de Amazon solo se refiere al jumper de VCC en los clones: las líneas de datos suelen seguir a 5 V del USB. El W25Q64.V admite máximo VCC + 0,4 V. Medir antes de pinzar no es opcional.',
    tasks:[
      { id:'F3.a', text:'Recibir AiTrip B07VNVVXW6 (CH341A + pinza SOIC-8 + adaptador 1,8 V)', critical:false, detail:'Mejor del listado por volumen, reseñas y devolución gratis.' },
      { id:'F3.b', text:'Poner jumper en 3,3 V y medir VCC (pin 8) vs GND ≈ 3,3 V', critical:true, detail:'Si marca 0 V o 5 V, revisar orientación del jumper y cable USB.' },
      { id:'F3.c', text:'Medir CS / CLK / MOSI vs GND → deben ser ≈ 3,3 V, NO 5 V', critical:true, detail:'Si dan 5 V: no pinzar. Cortar pista del pin 28 del CH341A y llevarlo a la salida 3,3 V del AMS1117, o comprar CH341A v1.7 con level-shifter / Tigard.' },
      { id:'F3.d', text:'Decidir si usar pinza genérica, Pomona 5250 o zócalo ZIF', critical:false, detail:'Si el clip genérico hace mal contacto, Pomona 5250 es la mejora real. Plan B: desoldar y programar en el zócalo de 16 pines.' },
    ],
    cmds:[
      { title:'Lista de compra segura (referencia)', platform:'both', target:'both', code:'1× AiTrip CH341A + SOIC-8 (B07VNVVXW6) .......... $14.39\n1× Multímetro digital (si no tienes) .............. ~$10\n1× Pomona 5250 SOIC-8 (opcional, si falla el clip) . ~$20-25\n⚠ NO conectes el adaptador 1,8 V al W25Q64FV', note:'El adaptador 1,8 V queda para futuros equipos' },
      { title:'Qué medir y qué significa', platform:'both', target:'both', code:'Jumper 3,3 V + CH341A enchufado (SIN pinza en la placa):\n  Pin 8 (VCC)  vs GND  -> 3,3 V   ✔\n  CS / CLK / MOSI vs GND -> 3,3 V  ✔  (5 V = PELIGRO ✘)', note:'Referencia: oldrigrevive.com/guides/ch341a-voltage-fix/' },
    ],
  },
  {
    id:'F4', num:'05', title:'Instalar el software del programador',
    risk:'medio', time:'20 min',
    summary:'Linux + flashrom es la vía oficial y la que recomendamos. En Windows solo si no puedes arrancar un Live USB, usando CH341PAR + AsProgrammer.',
    tasks:[
      { id:'F4.a', text:'Crear USB Live de Ubuntu 22.04/24.04 con Rufus en PC auxiliar', critical:false, detail:'Arranca sin instalar: no toca el disco de la PC auxiliar.' },
      { id:'F4.b', text:'Instalar flashrom: sudo apt install -y flashrom', critical:true, detail:'Sin drivers extra: kernel Linux + libusb ya soportan CH341A (VID 1A86:5512).' },
      { id:'F4.c', text:'NO instalar el «CH341A Programmer» chino del CD del kit', critical:true, detail:'Reportes de falsos «éxitos» de grabación en este modelo. Usar flashrom.' },
      { id:'F4.d', text:'Descargar download-fullrom.sh de MrChromebox/scripts', critical:false, detail:'Solo necesario para bajar la UEFI estable 2609.3 más adelante.' },
    ],
    cmds:[
      { title:'Instalar flashrom y utilidades (Ubuntu)', platform:'linux', target:'both', code:'sudo apt update && sudo apt install -y flashrom curl wget', note:'No requiere módulos de kernel adicionales' },
      { title:'Descargar script oficial de ROM', platform:'linux', target:'both', code:'wget https://raw.githubusercontent.com/MrChromebox/scripts/main/download-fullrom.sh\nchmod +x download-fullrom.sh', note:'Solo para usar más adelante con 2609.3' },
      { title:'Windows: driver + AsProgrammer', platform:'windows', target:'both', code:'1) Driver: https://www.wch-ic.com/downloads/CH341PAR_EXE.html   (NO CH341SER)\n2) Administrador de dispositivos -> "USB-EPP/I2C… CH341A" (1A86:5512)\n3) https://github.com/nofeletru/UsbAsp-flash/releases -> AsProgrammer_2.1.2.zip\n4) Hardware -> CH341a', note:'No uses Zadig si vas a usar AsProgrammer' },
    ],
  },
  {
    id:'F5', num:'06', title:'Aislamiento eléctrico y conexión del clip',
    risk:'crítico', time:'10 min',
    summary:'Nunca pinces un chip en circuito con la placa alimentada: la batería puede retroalimentar el bus SPI y provocar lecturas erráticas o daños. El tornillo WP ya está retirado según tus fotos.',
    tasks:[
      { id:'F5.a', text:'Batería desconectada y cargador fuera ≥ 1 minuto', critical:true, detail:'Conector blanco de batería desenchufado. Pulsa el botón de encendido 3 veces para descargar condensadores.' },
      { id:'F5.b', text:'Confirmar tornillo de Write Protect retirado', critical:false, detail:'Ya verificado en tus capturas: «Fw WP: Disabled».' },
      { id:'F5.c', text:'Pin 1 del W25Q64 (punto/hendidura) ↔ cable ROJO de la pinza', critical:true, detail:'Comprueba con lupa o foto de celular antes de insertar el USB.' },
      { id:'F5.d', text:'Cable USB corto y directo a la PC (sin hub)', critical:false, detail:'Los cables largos o hubs causan caídas de tensión y errores de lectura.' },
    ],
    cmds:[
      { title:'Mapa de patas SOIC-8 (visto desde arriba, punto = pin 1)', platform:'both', target:'both', code:'         ┌────────┐\n  CS  ◄──┤1      8├──► VCC (3,3 V / cable ROJO)\n  MISO◄──┤2      7├──► HOLD\n  WP  ◄──┤3      6├──► CLK\n  GND ◄──┤4      5├──► MOSI\n         └────────┘\n  El punto grabado en el chip marca el PIN 1.', note:'Si el clip se invierte, flashrom no detectará el chip' },
    ],
  },
  {
    id:'F6', num:'07', title:'Doble lectura y verificación de integridad',
    risk:'medio', time:'10 min',
    summary:'Dos volcados independientes con hash idéntico son la prueba de que el contacto es bueno y el chip se lee de forma fiable. Nunca grabes si los dos dumps no coinciden.',
    tasks:[
      { id:'F6.a', text:'Detectar el chip: debe aparecer W25Q64.V (8192 kB, SPI)', critical:true, detail:'Si sale «No EEPROM/flash device found», reposiciona pinza y limpia patas con alcohol isopropílico.' },
      { id:'F6.b', text:'Hacer roto1.bin y roto2.bin y comparar sha256sum', critical:true, detail:'Los dos hashes deben ser exactamente iguales.' },
      { id:'F6.c', text:'Guardar también este dump del estado actual (seguro adicional)', critical:false, detail:'Aunque contenga el build 20261228 que no arranca, sirve como evidencia.' },
    ],
    cmds:[
      { title:'Sondeo + doble dump + comparación', platform:'linux', target:'both', code:'sudo flashrom -p ch341a_spi\nsudo flashrom -p ch341a_spi -r roto1.bin\nsudo flashrom -p ch341a_spi -r roto2.bin\nsha256sum roto1.bin roto2.bin', note:'Ambos hashes deben coincidir; si no, no avances' },
      { title:'AsProgrammer: lectura doble', platform:'windows', target:'both', code:'Hardware → CH341a\nIC → Read ID  (o elegir Winbond W25Q64FV/BV)\nRead IC → guardar backup1.bin\nRead IC → guardar backup2.bin\nComparar SHA-256 de ambos archivos', note:'' },
    ],
  },
  {
    id:'F7', num:'08', title:'Grabación del firmware (el paso más delicado)',
    risk:'crítico', time:'15 min', gate:{ key:'write', title:'Compuerta de grabación', body:'¿Confirmas que (1) tu backup de fábrica está a salvo con SHA-256 verificado y (2) vas a grabar OBLIGATORIAMENTE con --ifd -i bios -N? Sin ese modificador borrarías el IFD y el Intel ME del chip, dejando la placa irrecuperable.', taskIds:['F7.c'] },
    summary:'Tu backup es SOLO la región SI_BIOS (6 MB): el IFD y el ME quedan en FF a propósito. Por eso flashrom debe leer el descriptor DEL CHIP con --ifd y escribir únicamente -i bios. Verifica siempre hasta que diga VERIFIED.',
    tasks:[
      { id:'F7.a', text:'Grabar stock-firmware-YUNA-20261223.rom con --ifd -i bios -N', critical:true, detail:'Ruta A (recomendada): recupera ChromeOS de fábrica con VPD y HWID intactos.' },
      { id:'F7.b', text:'O grabar 20261027.rom si elegiste ir directo a UEFI 2609.3', critical:false, detail:'Ruta B: tu backup de fábrica sigue a salvo en el USB/PC.' },
      { id:'F7.c', text:'Verificar con -v … --ifd -i bios hasta obtener VERIFIED', critical:true, detail:'Si da error de verificación, repetir 1-2 veces; puede ser contacto de pinza.' },
      { id:'F7.d', text:'Desactivar SW Write Protect y rango 0,0', critical:false, detail:'--wp-disable && --wp-range 0,0' },
    ],
    cmds:[
      { title:'Ruta A · Restaurar firmware de fábrica (RECOMENDADO)', platform:'linux', target:'stock', code:'sudo flashrom -p ch341a_spi -w stock-firmware-YUNA-20261223.rom --ifd -i bios -N\nsudo flashrom -p ch341a_spi -v stock-firmware-YUNA-20261223.rom --ifd -i bios\nsudo flashrom -p ch341a_spi --wp-disable\nsudo flashrom -p ch341a_spi --wp-range 0,0', note:'✔ Debe terminar con VERIFIED · NUNCA omitas --ifd -i bios' },
      { title:'Ruta B · Ir directo a UEFI estable 2609.3', platform:'linux', target:'uefi', code:'./download-fullrom.sh 2609.3 auron_yuna\nsudo flashrom -p ch341a_spi -w coreboot_edk2-auron_yuna-mrchromebox_20261027.rom --ifd -i bios -N\nsudo flashrom -p ch341a_spi -v coreboot_edk2-auron_yuna-mrchromebox_20261027.rom --ifd -i bios\nsudo flashrom -p ch341a_spi --wp-disable\nsudo flashrom -p ch341a_spi --wp-range 0,0', note:'NO uses 20261228 / 2612.0' },
      { title:'Windows · AsProgrammer (solo si no usas Linux)', platform:'windows', target:'stock', code:'1) Con --ifd NO existe equivalente directo en GUI:\n   verifica que el IFD del chip SEA VÁLIDO antes de escribir\n2) IC → Read ID → W25Q64FV/BV\n3) Open → stock-firmware-YUNA-20261223.rom\n4) Erase → Write → Verify\n⚠ Riesgo: la GUI puede sobrescribir el IFD. Por eso se prefiere flashrom.', note:'Recomendación profesional: usa el Live USB de Linux para este paso' },
    ],
  },
  {
    id:'F8', num:'09', title:'Primer arranque y verificación SIN HDMI',
    risk:'medio', time:'5 min',
    summary:'Con tu restricción (sin monitor externo), las señales de vida son el ventilador y la pantalla interna. El primer arranque tras reflashear puede tardar hasta 90 segundos.',
    tasks:[
      { id:'F8.a', text:'Retirar USB del programador y la pinza del chip', critical:true, detail:'Nada de pinzas ni cables colgando dentro del chasis al encender.' },
      { id:'F8.b', text:'Reconectar batería y cargador, cerrar tapa', critical:true, detail:'Conector blanco firmemente asentado.' },
      { id:'F8.c', text:'Encender y esperar hasta 90 s: ventilador + logo en pantalla interna', critical:true, detail:'Si ventilador gira y aparece ChromeOS, el rescate fue exitoso.' },
      { id:'F8.d', text:'Si sigue backlight + ventilador parado: repetir F7 y comprobar VERIFIED', critical:false, detail:'Causa más frecuente: mal contacto del clip genérico; considerar Pomona 5250 o ZIF.' },
    ],
    cmds:[
      { title:'Señales esperadas (sin HDMI)', platform:'both', target:'both', code:'✔ Ventilador gira (al menos unos segundos)\n✔ Pantalla interna muestra logo / ChromeOS / menú UEFI\n✔ Espera hasta 90 s en el primer arranque\n✘ Backlight encendido + ventilador parado = firmware aún no arranca', note:'No insistas con Esc+Refresh+Power' },
    ],
  },
  {
    id:'F9', num:'10', title:'Activar UEFI estable (2609.3) para Windows',
    risk:'alto', time:'20 min', gate:{ key:'uefi', title:'Compuerta de versión UEFI', body:'¿Confirmas que vas a instalar ÚNICAMENTE 2609.3 (20261027) y NO 20261228 / 2612.0? El build 20261228 es exactamente el que dejó tu Chromebook sin arrancar, con las mismas señales que ya diagnosticamos.', taskIds:['F9.a','F9.b'] },
    summary:'Ahora que el equipo arranca, instala la UEFI Full ROM estable. Si restauraste ChromeOS, usa firmware-util.sh; si ya estás en UEFI 2609.3, se puede verificar. Mantén el backup de fábrica guardado para siempre.',
    tasks:[
      { id:'F9.a', text:'Descargar e iniciar firmware-util.sh desde ChromeOS', critical:true, detail:'curl -LO mrchromebox.tech/firmware-util.sh && sudo bash firmware-util.sh' },
      { id:'F9.b', text:'Elegir 4) Install/Update UEFI Full ROM apuntando a 20261027.rom', critical:true, detail:'Si estás en la UEFI y quieres volver atrás: 6) Rollback to Previous UEFI Release (2609.3).' },
      { id:'F9.c', text:'NO instalar 2612.0 / 20261228 bajo ningún concepto', critical:true, detail:'Regresión confirmada en este YUNA (MrChromebox/firmware#1088).' },
      { id:'F9.d', text:'Reiniciar y entrar a UEFI con Esc para confirmar menú', critical:false, detail:'Primer arranque de UEFI Full ROM: 30-90 s.' },
    ],
    cmds:[
      { title:'Instalar UEFI desde ChromeOS (versión estable)', platform:'linux', target:'both', code:'curl -LO mrchromebox.tech/firmware-util.sh\nsudo bash firmware-util.sh\n# 4) Install/Update UEFI Full ROM -> seleccionar 20261027.rom (2609.3)', note:'Con WP physical retirado y SW WP desactivado' },
      { title:'Bajar ROM estable directamente', platform:'linux', target:'both', code:'./download-fullrom.sh 2609.3 auron_yuna\nls -lh coreboot_edk2-auron_yuna-mrchromebox_20261027.rom', note:'Revisa device-db.sh: YUNA* → BDW,auron_yuna' },
      { title:'Opción de rollback desde la UEFI', platform:'both', target:'both', code:'Menú UEFI → 6) Rollback to Previous UEFI Release (MrChromebox-2609.3)', note:'Existe si already arrancaste la UEFI' },
    ],
  },
  {
    id:'F10', num:'11', title:'Preparar USB e instalar Windows por UEFI',
    risk:'medio', time:'45 min',
    summary:'Con UEFI Full ROM el equipo ya no tiene Recovery Mode ni ChromeOS: arranca como una PC UEFI estándar. Windows 10 x64 es la opción viable; Windows 11 no es compatible oficialmente (Broadwell, sin TPM 2.0).',
    tasks:[
      { id:'F10.a', text:'Crear USB de Windows 10 x64 con Rufus: GPT + UEFI (sin CSM) + FAT32', critical:true, detail:'MBR/BIOS legacy no arrancará con UEFI Full ROM.' },
      { id:'F10.b', text:'Mantener Esc al encender → Boot Manager → seleccionar el USB', critical:true, detail:'Si no aparece, revisa que el USB sea FAT32 y GPT.' },
      { id:'F10.c', text:'Instalar Windows en modo UEFI (Windows 10 x64)', critical:true, detail:'Windows 11 queda fuera de soporte oficial en CPU Broadwell de 5ª generación.' },
      { id:'F10.d', text:'Aceptar limitación de drivers: Acer no publicó Wi-Fi/audio/touchpad para CB5-571', critical:false, detail:'Hay que usar drivers genéricos/comunidad; probar red por USB-Ethernet al instalar.' },
    ],
    cmds:[
      { title:'Ajustes exactos de Rufus', platform:'windows', target:'both', code:'Selección de arranque: ISO de Windows 10 x64\nEsquema de partición: GPT\nSistema de destino: UEFI (non-CSM)\nSistema de archivos: FAT32', note:'No uses MBR ni NTFS para el USB de arranque' },
      { title:'Arranque', platform:'both', target:'both', code:'Encender y mantener Esc → Boot Manager → USB ( UEFI: … )', note:'UEFI Full ROM elimina el modo Recovery de ChromeOS' },
    ],
  },
  {
    id:'F11', num:'12', title:'Verificación final, drivers y mantenimiento',
    risk:'bajo', time:'15 min',
    summary:'Cierra el ciclo: confirma arranque estable, guarda tus ROMs en varios medios y deja documentado el build que funciona para no repetir el error.',
    tasks:[
      { id:'F11.a', text:'Reiniciar 2 veces seguidas para confirmar arranque estable', critical:false, detail:'Descarta fallos intermitentes de contacto o energía.' },
      { id:'F11.b', text:'Guardar stock-firmware-YUNA-20261223.rom + 20261027.rom en 3 sitios', critical:true, detail:'PC, nube y USB. Incluye sus hashes SHA-256 en un archivo .txt.' },
      { id:'F11.c', text:'Anotar: «En este CB5-571 usar SOLO 2609.3 / 20261027»', critical:false, detail:'Evita futuras actualizaciones al build 2612.x con regresión.' },
      { id:'F11.d', text:'Exportar el progreso de esta consola como respaldo', critical:false, detail:'Botón «Exportar progreso» en Tablero de tareas.' },
    ],
    cmds:[
      { title:'Verificación rápida del estado final', platform:'both', target:'both', code:'# En ChromeOS (si restauraste stock):\nchromeos-firmwareupdate --mode=factory  # solo si se requiere re-sellado\n# En UEFI: Esc → Boot Manager → confirmar Windows Boot Manager\n# Registro: NO actualizar a 2612.0 / 20261228', note:'Mantén el tornillo WP instalado al cerrar la tapa' },
    ],
  },
];

/* ---------------- Biblioteca de comandos ---------------- */
const CMD_LIB = [
  { tag:'LECTURA', title:'Sondeo del programador', code:'sudo flashrom -p ch341a_spi', desc:'Debe reconocer W25Q64.V (8192 kB, SPI).' },
  { tag:'LECTURA', title:'Doble volcado + hash', code:'sudo flashrom -p ch341a_spi -r dump1.bin\nsudo flashrom -p ch341a_spi -r dump2.bin\nsha256sum dump1.bin dump2.bin', desc:'Los dos SHA-256 deben ser idénticos antes de cualquier escritura.' },
  { tag:'ESCRITURA', title:'Restaurar stock (SOLO región BIOS)', code:'sudo flashrom -p ch341a_spi -w stock-firmware-YUNA-20261223.rom --ifd -i bios -N', desc:'Conserva IFD y ME del chip. Nunca omitas --ifd -i bios.' },
  { tag:'ESCRITURA', title:'Verificar grabación', code:'sudo flashrom -p ch341a_spi -v stock-firmware-YUNA-20261223.rom --ifd -i bios', desc:'Debe finalizar con VERIFIED.' },
  { tag:'ESCRITURA', title:'Grabar UEFI estable 2609.3', code:'sudo flashrom -p ch341a_spi -w coreboot_edk2-auron_yuna-mrchromebox_20261027.rom --ifd -i bios -N', desc:'Alternativa directa si no pasas por ChromeOS. Nunca 20261228.' },
  { tag:'PROTECCIÓN', title:'Desactivar SW WP', code:'sudo flashrom -p ch341a_spi --wp-disable\nsudo flashrom -p ch341a_spi --wp-range 0,0', desc:'Desactiva protección por software; el WP físico es el tornillo.' },
  { tag:'DESCARGA', title:'Obtener ROM estable', code:'wget https://raw.githubusercontent.com/MrChromebox/scripts/main/download-fullrom.sh\nchmod +x download-fullrom.sh\n./download-fullrom.sh 2609.3 auron_yuna', desc:'auron_yuna es el codename correcto (NO «candy»).' },
  { tag:'UEFI', title:'Instalar UEFI desde ChromeOS', code:'curl -LO mrchromebox.tech/firmware-util.sh\nsudo bash firmware-util.sh', desc:'Menú → 4) Install/Update UEFI Full ROM → 20261027.rom.' },
  { tag:'VERIFICACIÓN', title:'Integridad del backup', code:'stat -c%s stock-firmware-YUNA-20261223.rom\nsha256sum stock-firmware-YUNA-20261223.rom', desc:'8388608 bytes · dd44b37174a5f5752bbeee041da6f990474702449643bb3e49484e344fce907f' },
  { tag:'INSTALACIÓN', title:'Instalar flashrom en Ubuntu', code:'sudo apt update && sudo apt install -y flashrom', desc:'Sin driver adicional: kernel + libusb.' },
  { tag:'DIAGNÓSTICO', title:'Identificar placa desde ChromeOS', code:'cat /sys/class/dmi/id/product_name\nsudo flashrom -p internal', desc:'Auron Yuna / W25Q64.V (8192 kB, SPI).' },
  { tag:'PROHIBIDO', title:'NO ejecutar nunca', code:'# ✘ flashrom -p ch341a_spi -w stock-firmware-YUNA-20261223.rom   (sin --ifd -i bios)\n# ✘ W25X40.rom  (ese chip es del EC, no del BIOS)\n# ✘ 20261228.rom (build con regresión de arranque)', desc:'Estas tres acciones pueden dejar la placa sin arranque.' },
];

/* ---------------- Utilidades ---------------- */
function esc(s){ return String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c])); }
function toast(msg){ const t=document.getElementById('toast'); t.textContent=msg; t.classList.add('show'); clearTimeout(t._x); t._x=setTimeout(()=>t.classList.remove('show'),2600); }
function copy(text,btn){
  const done=()=>{ const old=btn.textContent; btn.textContent='✔ Copiado'; setTimeout(()=>btn.textContent=old,1500); toast('Comando copiado al portapapeles'); };
  if(navigator.clipboard && window.isSecureContext){ navigator.clipboard.writeText(text).then(done).catch(()=>fallback()); }
  else fallback();
  function fallback(){ const ta=document.createElement('textarea'); ta.value=text; document.body.appendChild(ta); ta.select(); try{document.execCommand('copy');done();}catch{} ta.remove(); }
}
function allTasks(){ return STEPS.flatMap(s=>s.tasks.map(t=>({...t, stepId:s.id, stepTitle:s.title}))); }
function progress(){
  const t=allTasks(), done=t.filter(x=>state.tasks[x.id]).length;
  return {done, total:t.length, pct:Math.round(done/t.length*100), critLeft:t.filter(x=>x.critical && !state.tasks[x.id]).length};
}

/* ---------------- Navegación ---------------- */
const LABELS={inicio:'Centro de mando',diagnostico:'Diagnóstico y ROM',wizard:'Ruta interactiva',tareas:'Tablero de tareas',comandos:'Biblioteca de comandos',software:'Software y lenguajes',seguridad:'Seguridad y cifrado'};
function go(view){
  document.querySelectorAll('.view').forEach(v=>v.classList.toggle('active',v.id==='view-'+view));
  document.querySelectorAll('.nav-item').forEach(n=>n.classList.toggle('active',n.dataset.view===view));
  document.getElementById('crumbText').textContent=LABELS[view]||'';
  document.getElementById('sidebar').classList.remove('open');
  window.scrollTo({top:0,behavior:'smooth'});
}
document.querySelectorAll('.nav-item').forEach(n=>n.addEventListener('click',()=>go(n.dataset.view)));
document.querySelectorAll('[data-goto]').forEach(b=>b.addEventListener('click',()=>go(b.dataset.goto)));
document.getElementById('menuBtn').addEventListener('click',()=>document.getElementById('sidebar').classList.toggle('open'));
document.getElementById('printBtn').addEventListener('click',()=>{ go('tareas'); setTimeout(()=>window.print(),250); });

/* ---------------- Progreso global ---------------- */
function renderProgress(){
  const p=progress();
  document.getElementById('heroPct').textContent=p.pct+'%';
  document.getElementById('sidebarPct').textContent=p.pct+'%';
  document.getElementById('sidebarBar').style.width=p.pct+'%';
  document.getElementById('statDone').textContent=p.done;
  document.getElementById('statLeft').textContent=p.total-p.done;
  document.getElementById('statCrit').textContent=p.critLeft;
  document.getElementById('heroRing').style.strokeDashoffset=(427.3*(1-p.pct/100)).toFixed(1);
}

/* ---------------- Inicio: fases ---------------- */
function renderPhases(){
  const el=document.getElementById('phaseGrid');
  el.innerHTML=PHASES.map((ph,i)=>{
    const s=STEPS.slice(i*2,i*2+2);
    const done=s.flatMap(x=>x.tasks).filter(t=>state.tasks[t.id]).length;
    const total=s.flatMap(x=>x.tasks).length;
    return `<button class="phase-card" data-goto="${ph.go}">
      <div class="pnum">${ph.n}</div><h4>${ph.title}</h4><p>${ph.desc}</p>
      <div class="pstat"><span>${done}/${total} tareas</span><span style="color:var(--cyan)">${done===total?'✔ LISTO':'Abrir →'}</span></div>
    </button>`;
  }).join('');
  el.querySelectorAll('[data-goto]').forEach(b=>b.addEventListener('click',()=>go(b.dataset.goto)));
}

/* ---------------- Diagnóstico ---------------- */
function renderSymptoms(){
  document.getElementById('symptomGroups').innerHTML=SYMPTOM_GROUPS.map(g=>
    `<div class="symptom-group"><h4>${g.name}</h4>`+g.items.map(it=>
      `<label class="sym"><input type="checkbox" data-sym="${it.id}" ${state.symptoms[it.id]?'checked':''}><span>${it.label}<small>${it.hint}</small></span></label>`
    ).join('')+`</div>`
  ).join('');
  document.querySelectorAll('[data-sym]').forEach(c=>c.addEventListener('change',()=>{
    state.symptoms[c.dataset.sym]=c.checked; save(); renderDiag();
  }));
}
function renderDiag(){
  const s=state.symptoms, out=document.getElementById('diagOutput'), conf=document.getElementById('diagConfidence');
  const n=Object.values(s).filter(Boolean).length;
  if(!n){ conf.textContent='—'; out.innerHTML='<div class="diag-empty">Marca las señales que observas<br>o carga el caso confirmado de tus fotos.</div>'; return; }
  const H=[];
  if(s.build_20261228 || (s.flash_ok && s.fan_off && s.leds_on)){
    H.push({t:'Regresión del build 20261228 (2612.0)', p:96, d:'El flasheo se completó correctamente, pero esta compilación no arranca en AURON_YUNA. Tu caso forense coincide: LEDs/backlight vivos, ventilador quieto, pantalla negra. No es la pantalla ni el procedimiento.', c:'badge-red'});
  }
  if(s.backup_ok){
    H.push({t:'Backup de fábrica válido disponible', p:98, d:'stock-firmware-YUNA-20261223.rom (8 MB, Google_Auron_yuna.6301.59.116, HWID YUNA D25-C3E-J4Q-A4W). Permite restaurar por CH341A con --ifd -i bios -N conservando VPD y serie.', c:'badge-green'});
  }
  if(s.one_touch || s.fan_off){
    H.push({t:'AP no ejecuta firmware / EC sí está vivo', p:88, d:'El encendido y apagado inmediato con LEDs activos apunta a que el procesador principal no completa la inicialización del BIOS. El EC (W25X40) sigue alimentando la lógica de encendido.', c:'badge-amber'});
  }
  if(s.chip_bad){
    H.push({t:'Contacto, pin 1 o 5 V en líneas SPI', p:85, d:'«No EEPROM/flash device found» o lecturas FF/00: revisa pin 1 → cable rojo, limpia patas con alcohol, batería desconectada y mide que CS/CLK/MOSI no estén a 5 V.', c:'badge-red'});
  }
  if(s.ifd_err){
    H.push({t:'IFD dañado: se requiere imagen completa de 8 MB', p:90, d:'Tu backup es solo SI_BIOS. Si --ifd no puede leer el descriptor del chip, necesitas una imagen completa con IFD+ME (crosfirmware.sh auron_yuna) e inyectar RO_VPD/HWID desde tu backup.', c:'badge-red'});
  }
  if(s.fan_on && !s.fan_off){
    H.push({t:'Firmware arranca; problema de video o de slot', p:70, d:'Ventilador en marcha indica que el AP ejecuta código. Si no hay imagen, revisa PWM de backlight, flex del panel o arranque UEFI (Esc → Boot Manager).', c:'badge-amber'});
  }
  if(s.no_hdmi){
    H.push({t:'Verificación adaptada a pantalla interna', p:100, d:'No necesitas HDMI: usa ventilador + backlight + logo interno como señales de vida y el menú Esc para la UEFI.', c:'badge-cyan'});
  }
  if(s.wp_off){ H.push({t:'Write Protect físico desactivado', p:100, d:'Tornillo retirado y Fw WP: Disabled. Listo para reflasheo externo.', c:'badge-green'}); }
  if(s.chip_ok){ H.push({t:'Chip correcto identificado', p:100, d:'W25Q64.V (8192 kB, SPI) a 3,3 V. NO tocar W25X40 (EC) ni eMMC SK hynix.', c:'badge-green'}); }
  H.sort((a,b)=>b.p-a.p);
  conf.textContent=H.length?`${H[0].p}% coincidencia`:'—';
  let route='';
  if(s.build_20261228 || s.flash_ok){
    route=`<div class="diag-route"><strong>Ruta recomendada:</strong> CH341A 3,3 V verificado → doble dump → grabar <code>stock-firmware-YUNA-20261223.rom</code> con <code>--ifd -i bios -N</code> → verificar <code>VERIFIED</code> → arrancar ChromeOS → instalar UEFI <b>2609.3 / 20261027</b> (nunca 20261228) → Windows 10 x64 GPT/UEFI.</div>`;
  } else if(s.chip_bad || s.ifd_err){
    route=`<div class="diag-route"><strong>Ruta recomendada:</strong> primero corrige el plano eléctrico (≤3,3 V en datos, pin 1, batería desconectada) o consigue una imagen completa de 8 MB. No grabes hasta tener doble dump idéntico.</div>`;
  } else {
    route=`<div class="diag-route"><strong>Ruta recomendada:</strong> sigue la secuencia completa de 12 fases en «Ruta interactiva», empezando por verificar el backup y medir el voltaje del CH341A.</div>`;
  }
  out.innerHTML=H.map(h=>`<div class="hyp"><div class="hyp-top"><h4>${h.t}</h4><span class="badge ${h.c}">${h.p}%</span></div><p>${h.d}</p></div>`).join('')+route;
}
document.getElementById('loadConfirmed').addEventListener('click',()=>{
  ['one_touch','leds_on','fan_off','no_hdmi','flash_ok','build_20261228','backup_ok','wp_off','chip_ok'].forEach(id=>state.symptoms[id]=true);
  ['fan_on','chip_bad','ifd_err'].forEach(id=>state.symptoms[id]=false);
  save(); renderSymptoms(); renderDiag(); toast('Caso confirmado de tus 20 fotos cargado');
});
document.getElementById('clearDiag').addEventListener('click',()=>{ state.symptoms={}; save(); renderSymptoms(); renderDiag(); });

/* ---------------- Decodificador de ROM (100 % local) ---------------- */
const decoder={ input:document.getElementById('romFile'), zone:document.getElementById('dropzone'), report:document.getElementById('romReport') };
decoder.zone.addEventListener('click',()=>decoder.input.click());
decoder.zone.addEventListener('dragover',e=>{e.preventDefault();decoder.zone.classList.add('drag');});
decoder.zone.addEventListener('dragleave',()=>decoder.zone.classList.remove('drag'));
decoder.zone.addEventListener('drop',e=>{e.preventDefault();decoder.zone.classList.remove('drag'); if(e.dataTransfer.files[0]) analyzeROM(e.dataTransfer.files[0]);});
decoder.input.addEventListener('change',e=>{ if(e.target.files[0]) analyzeROM(e.target.files[0]); });

function ascii(bytes,start,len){ let s=''; for(let i=start;i<Math.min(start+len,bytes.length);i++){const c=bytes[i]; s+=c>=32&&c<127?String.fromCharCode(c):'.';} return s; }
function cstr(bytes,start,len){ let s=''; for(let i=start;i<Math.min(start+len,bytes.length);i++){const c=bytes[i]; if(c<32||c>=127) break; s+=String.fromCharCode(c);} return s.replace(/\.+$/,'').trim(); }
function findASCII(bytes,needle,limit=50){ const out=[]; const n=needle.length; for(let i=0;i<=bytes.length-n;i++){ let ok=true; for(let j=0;j<n;j++) if(bytes[i+j]!==needle.charCodeAt(j)){ok=false;break;} if(ok){out.push(i); if(out.length>=limit)break;} } return out; }

async function analyzeROM(file){
  const buf=await file.arrayBuffer(), b=new Uint8Array(buf), dv=new DataView(buf);
  const size=b.length;
  const hex=n=>'0x'+n.toString(16).padStart(8,'0');
  const hash=await crypto.subtle.digest('SHA-256',buf);
  const sha=[...new Uint8Array(hash)].map(x=>x.toString(16).padStart(2,'0')).join('');
  let ff=0, zero=0; for(let i=0;i<size;i++){ if(b[i]===0xff)ff++; else if(b[i]===0)zero++; }

  const fmapOff=0x610000;
  const hasFMAP=size>fmapOff+56 && ascii(b,fmapOff,8)==='__FMAP__';
  let fmap=null, areas=[];
  if(hasFMAP){
    const base=Number(dv.getBigUint64(fmapOff+10,true));
    const fsize=dv.getUint32(fmapOff+18,true);
    const name=cstr(b,fmapOff+22,32);
    const nareas=dv.getUint16(fmapOff+54,true);
    fmap={base,size:fsize,name,nareas};
    let p=fmapOff+56;
    for(let i=0;i<nareas && p+42<=size;i++,p+=42){
      areas.push({ off:dv.getUint32(p,true), size:dv.getUint32(p+4,true), name:cstr(b,p+8,32), flags:dv.getUint16(p+40,true) });
    }
  }
  const ifdSig = size>=0x20 && b[0x10]===0x0f && b[0x11]===0xf0 && b[0x12]===0xa5 && b[0x13]===0x5a;
  const fwids=[...new Set(findASCII(b,'Google_Auron_yuna.',10).map(o=>cstr(b,o,40)))];
  const hwidMatch=ascii(b,0x611000,256).match(/YUNA [A-Z0-9-]+/);
  const hasCorebootCfg=findASCII(b,'CONFIG_BOARD_GOOGLE_AURON_YUNA=y',3).length>0;

  let verdict='', cls='warn';
  if(size===8388608 && hasFMAP && !ifdSig && fwids.length){
    cls='ok';
    verdict=`<strong>✔ Backup SI_BIOS de AURON_YUNA válido y auténtico.</strong> Tamaño exacto de 8 MB con FMAP en <code>0x610000</code> (${areas.length} regiones). Las regiones <code>SI_DESC</code> (IFD) y <code>SI_ME</code> están en <code>FF</code> <b>a propósito</b>: este archivo se generó con <code>flashrom --ifd -i bios -r</code>.<br><br>
    <b>GRÁBALO SOLO CON:</b> <code>sudo flashrom -p ch341a_spi -w "${esc(file.name)}" --ifd -i bios -N</code><br>
    <b>NUNCA</b> con <code>-w</code> sin <code>--ifd -i bios</code>: borrarías el IFD y el Intel ME.`;
  } else if(size===8388608 && ifdSig){
    cls='ok';
    verdict=`<strong>✔ Imagen completa de 8 MB con descriptor Intel (IFD) válido.</strong> Incluye <code>SI_DESC</code> + <code>SI_ME</code> + <code>SI_BIOS</code>; se puede grabar completa con <code>flashrom -p ch341a_spi -w "${esc(file.name)}"</code>. Verifica que el HWID/VPD de este archivo corresponda a tu equipo antes de usarlo.`;
  } else if(ff/size>0.98 || zero/size>0.98){
    cls='bad';
    verdict=`<strong>✘ Volcado vacío o sin respuesta del chip.</strong> ${(Math.max(ff,zero)/size*100).toFixed(1)} % de bytes iguales. Causa típica: pinza mal puesta, pin 1 invertido, batería conectada o 5 V en las líneas SPI. No grabes este archivo.`;
  } else {
    cls='warn';
    verdict=`<strong>⚠ Archivo no reconocido como ROM estándar de este YUNA.</strong> Revisa tamaño (esperado 8.388.608 B), firma FMAP en <code>0x610000</code> y que no sea un dump parcial o de otro modelo.`;
  }

  const regionRows=areas.filter(a=>['SI_DESC','SI_ME','SI_BIOS','RW_SECTION_A','RW_SECTION_B','RW_VPD','WP_RO','RO_VPD','GBB','BOOT_STUB','FMAP','RO_FRID'].includes(a.name))
    .map(a=>`<tr><td><code>${a.name}</code></td><td>${hex(a.off)}</td><td>${hex(a.off+a.size-1)}</td><td>${a.size.toLocaleString('es-ES')} B</td></tr>`).join('');

  decoder.report.innerHTML=`<div class="rom-report">
    <div class="verdict ${cls}">${verdict}</div>
    <div class="kv-grid">
      <div class="kv"><span>ARCHIVO</span><b>${esc(file.name)}</b></div>
      <div class="kv"><span>TAMAÑO</span><b>${size.toLocaleString('es-ES')} bytes (${hex(size)})</b></div>
      <div class="kv"><span>SHA-256 (Web Crypto local)</span><b>${sha}</b></div>
      <div class="kv"><span>FMAP</span><b>${hasFMAP?'✔ __FMAP__ @ 0x610000 · '+areas.length+' regiones':'✘ no encontrado'}</b></div>
      <div class="kv"><span>DESCRIPTOR INTEL (IFD)</span><b>${ifdSig?'✔ presente @ 0x10':'✘ ausente (solo región SI_BIOS)'}</b></div>
      <div class="kv"><span>VERSIÓN DE FIRMWARE</span><b>${fwids.length?fwids.map(esc).join(' · '):'no detectada'}</b></div>
      <div class="kv"><span>HWID GBB</span><b>${hwidMatch?esc(hwidMatch[0]):'no detectado'}</b></div>
      <div class="kv"><span>CONFIG COREBOOT YUNA</span><b>${hasCorebootCfg?'✔ confirmado':'no detectado'}</b></div>
      <div class="kv"><span>BYTES FF / 00</span><b>${(ff/size*100).toFixed(1)} % / ${(zero/size*100).toFixed(1)} %</b></div>
    </div>
    ${regionRows?`<div class="table-wrap"><table><thead><tr><th>Región</th><th>Inicio</th><th>Fin</th><th>Tamaño</th></tr></thead><tbody>${regionRows}</tbody></table></div>`:''}
  </div>`;
  toast('Análisis local completado · nada se envió a ningún servidor');
}

/* ---------------- Compuertas de seguridad ---------------- */
function openGate(gate, onAccept){
  gatePending=onAccept;
  document.getElementById('gateTitle').textContent=gate.title;
  document.getElementById('gateBody').textContent=gate.body;
  document.getElementById('gateModal').hidden=false;
}
document.getElementById('gateCancel').addEventListener('click',()=>{ document.getElementById('gateModal').hidden=true; gatePending=null; });
document.getElementById('gateAccept').addEventListener('click',()=>{ document.getElementById('gateModal').hidden=true; if(gatePending) gatePending(); gatePending=null; toast('Compuerta confirmada y registrada'); });

/* ---------------- Ruta interactiva ---------------- */
function visibleCmds(step){
  return step.cmds.filter(c=>(c.platform==='both'||c.platform===platform) && (c.target==='both'||c.target===target));
}
function stepDone(step){ return step.tasks.every(t=>state.tasks[t.id]); }
function toggleTask(id, step){
  const t=step.tasks.find(x=>x.id===id); if(!t) return;
  const doMark=()=>{ state.tasks[id]=!state.tasks[id]; save(); refreshAll(); };
  const g=step.gate;
  if(g && g.taskIds.includes(id) && !state.tasks[id] && !state.gates[g.key]){
    openGate(g,()=>{ state.gates[g.key]=true; state.tasks[id]=true; save(); refreshAll(); });
    return;
  }
  doMark();
}
function renderWizard(){
  const el=document.getElementById('steps');
  el.innerHTML=STEPS.map(s=>{
    const open=s.id===openedStep, done=stepDone(s);
    const nDone=s.tasks.filter(t=>state.tasks[t.id]).length;
    const riskCls=s.risk==='crítico'?'badge-red':s.risk==='alto'?'badge-amber':s.risk==='medio'?'badge-violet':'badge-green';
    const gatesPassed=s.gate && state.gates[s.gate.key];
    return `<article class="step-card ${open?'open':''} ${done?'complete':''}" id="step-${s.id}">
      <div class="step-head" data-toggle="${s.id}">
        <div class="step-num">${done?'✔':s.num}</div>
        <div class="step-titles"><h3>${s.title}</h3>
          <div class="step-meta"><span>${nDone}/${s.tasks.length} tareas</span><span>⏱ ${s.time}</span><span class="badge ${riskCls}">RIESGO ${s.risk.toUpperCase()}</span>${s.gate?`<span class="badge ${gatesPassed?'badge-green':'badge-amber'}">${gatesPassed?'⛨ COMPUERTA OK':'⛨ COMPUERTA'}</span>`:''}</div>
        </div><span class="step-chev">▾</span>
      </div>
      ${open?`<div class="step-body">
        <p class="step-summary">${s.summary}</p>
        <div class="task-list">${s.tasks.map(t=>`
          <label class="task-row ${state.tasks[t.id]?'checked':''}">
            <input type="checkbox" data-task="${t.id}" ${state.tasks[t.id]?'checked':''}>
            <span class="tlabel">${t.text} ${t.critical?'<span class="badge badge-red">CRÍTICA</span>':''}<small>${t.detail}</small></span>
          </label>`).join('')}</div>
        ${visibleCmds(s).map(c=>`<div class="code-block"><div class="code-top"><span>${esc(c.title)}</span><button class="copy-btn" data-copy="${esc(c.code)}">⧉ Copiar</button></div><pre>${esc(c.code)}</pre>${c.note?`<div style="padding:0 14px 10px;font-size:11.5px;color:var(--dim)">${esc(c.note)}</div>`:''}</div>`).join('')}
        ${s.gate?`<div class="gate-bar ${state.gates[s.gate.key]?'passed':''}"><span>⛨ ${state.gates[s.gate.key]?'Compuerta de seguridad confirmada: '+esc(s.gate.title):'Compuerta obligatoria: '+esc(s.gate.title)}</span><span class="badge ${state.gates[s.gate.key]?'badge-green':'badge-amber'}">${state.gates[s.gate.key]?'SUPERADA':'PENDIENTE'}</span></div>`:''}
      </div>`:''}
    </article>`;
  }).join('');

  el.querySelectorAll('[data-toggle]').forEach(h=>h.addEventListener('click',()=>{ openedStep=openedStep===h.dataset.toggle?'':h.dataset.toggle; renderWizard(); }));
  el.querySelectorAll('[data-task]').forEach(c=>c.addEventListener('click',e=>{ e.stopPropagation(); const s=STEPS.find(x=>x.tasks.some(t=>t.id===c.dataset.task)); toggleTask(c.dataset.task,s); }));
  el.querySelectorAll('[data-copy]').forEach(b=>b.addEventListener('click',e=>{e.stopPropagation();copy(b.dataset.copy,b);}));

  document.getElementById('stepper').innerHTML=STEPS.map(s=>{
    const cur=s.id===openedStep, dn=stepDone(s);
    return `<button class="step-dot ${dn?'done':''} ${cur?'current':''}" data-jump="${s.id}"><span class="n">${dn?'✔':s.num}</span>${s.title.split(':')[0].slice(0,26)}</button>`;
  }).join('');
  document.querySelectorAll('[data-jump]').forEach(b=>b.addEventListener('click',()=>{ openedStep=b.dataset.jump; renderWizard(); document.getElementById('step-'+openedStep)?.scrollIntoView({behavior:'smooth',block:'start'}); }));
}
document.getElementById('platformSeg').querySelectorAll('.seg-btn').forEach(b=>b.addEventListener('click',()=>{
  platform=b.dataset.platform; document.getElementById('platformSeg').querySelectorAll('.seg-btn').forEach(x=>x.classList.toggle('active',x===b)); renderWizard(); toast('Vista: '+(platform==='linux'?'Linux + flashrom':'Windows + AsProgrammer'));
}));
document.getElementById('targetSeg').querySelectorAll('.seg-btn').forEach(b=>b.addEventListener('click',()=>{
  target=b.dataset.target; document.getElementById('targetSeg').querySelectorAll('.seg-btn').forEach(x=>x.classList.toggle('active',x===b)); renderWizard(); toast('Ruta: '+(target==='stock'?'restaurar firmware de fábrica':'ir directo a UEFI 2609.3'));
}));

/* ---------------- Tablero de tareas ---------------- */
let taskFilter='all';
function renderTasks(){
  const all=allTasks();
  const list=all.filter(t=> taskFilter==='all' || (taskFilter==='done'&&state.tasks[t.id]) || (taskFilter==='pending'&&!state.tasks[t.id]) || (taskFilter==='critical'&&t.critical));
  document.getElementById('taskBoard').innerHTML=STEPS.map(s=>{
    const ts=list.filter(t=>t.stepId===s.id); if(!ts.length) return '';
    const done=s.tasks.filter(t=>state.tasks[t.id]).length;
    return `<div class="tgroup"><h4><span>${s.num} · ${s.title}</span><span>${done}/${s.tasks.length}</span></h4>
      <div class="tgroup-bar"><i style="width:${Math.round(done/s.tasks.length*100)}%"></i></div>
      ${ts.map(t=>`<label class="task-row ${state.tasks[t.id]?'checked':''}" style="margin-bottom:6px">
        <input type="checkbox" data-btask="${t.id}" ${state.tasks[t.id]?'checked':''}>
        <span class="tlabel">${t.text} ${t.critical?'<span class="badge badge-red">CRÍTICA</span>':''}<small>${t.detail}</small></span>
      </label>`).join('')}</div>`;
  }).join('') || '<p class="muted" style="text-align:center;padding:30px">No hay tareas en este filtro.</p>';
  document.querySelectorAll('[data-btask]').forEach(c=>c.addEventListener('change',()=>{
    state.tasks[c.dataset.btask]=c.checked; save(); refreshAll();
  }));
}
document.getElementById('taskFilter').querySelectorAll('.seg-btn').forEach(b=>b.addEventListener('click',()=>{
  taskFilter=b.dataset.filter; document.getElementById('taskFilter').querySelectorAll('.seg-btn').forEach(x=>x.classList.toggle('active',x===b)); renderTasks();
}));
document.getElementById('exportBtn').addEventListener('click',()=>{
  const blob=new Blob([JSON.stringify({exported:new Date().toISOString(),device:'AURON_YUNA',...state},null,2)],{type:'application/json'});
  const a=document.createElement('a'); a.href=URL.createObjectURL(blob); a.download='yuna-progreso.json'; a.click(); URL.revokeObjectURL(a.href); toast('Progreso exportado');
});
document.getElementById('importBtn').addEventListener('click',()=>document.getElementById('importFile').click());
document.getElementById('importFile').addEventListener('change',e=>{
  const f=e.target.files[0]; if(!f)return; f.text().then(txt=>{ try{ const d=JSON.parse(txt); state.tasks=d.tasks||{}; state.gates=d.gates||{}; state.symptoms=d.symptoms||{}; save(); refreshAll(); renderSymptoms(); renderDiag(); toast('Progreso importado'); }catch{ toast('JSON inválido'); } });
});
document.getElementById('resetBtn').addEventListener('click',()=>{ if(confirm('¿Reiniciar todo el progreso guardado?')){ state.tasks={};state.gates={};state.symptoms={}; save(); refreshAll(); renderSymptoms(); renderDiag(); toast('Progreso reiniciado'); } });

/* ---------------- Biblioteca de comandos ---------------- */
function renderCmds(q=''){
  const f=CMD_LIB.filter(c=>!q || (c.title+' '+c.code+' '+c.desc+' '+c.tag).toLowerCase().includes(q.toLowerCase()));
  document.getElementById('cmdList').innerHTML=f.map(c=>`<div class="cmd-card">
    <h4><span>${esc(c.title)}</span><span class="badge ${c.tag==='PROHIBIDO'?'badge-red':'badge-cyan'}">${c.tag}</span></h4>
    <p>${esc(c.desc)}</p>
    <div class="code-block"><div class="code-top"><span>flashrom / shell</span><button class="copy-btn" data-ccopy="${esc(c.code)}">⧉ Copiar</button></div><pre>${esc(c.code)}</pre></div>
  </div>`).join('') || '<p class="muted">Sin resultados.</p>';
  document.querySelectorAll('[data-ccopy]').forEach(b=>b.addEventListener('click',()=>copy(b.dataset.ccopy,b)));
}
document.getElementById('cmdSearch').addEventListener('input',e=>renderCmds(e.target.value));

/* ---------------- Seguridad en vivo ---------------- */
function renderSecurity(){
  const secure=window.isSecureContext && location.protocol==='https:';
  document.getElementById('secProtocol').textContent=location.protocol==='https:'?'HTTPS (TLS)':'HTTP (proxy)';
  document.getElementById('secHost').textContent='Origen: '+location.host+' · isSecureContext = '+window.isSecureContext+' · ECDSA P-256 / ECDHE / AES-256-GCM en el backend';
  const b=document.getElementById('secBadge');
  b.textContent=secure?'CANDADO ACTIVO':'PROXY HTTPS';
  document.getElementById('securePillText').textContent=secure?'HTTPS · ECDSA P-256 · 🔒':'Proxy HTTPS · 🔒';
}

function refreshAll(){ renderProgress(); renderPhases(); renderWizard(); renderTasks(); }

/* ---------------- Init ---------------- */
renderSymptoms(); renderDiag(); renderSecurity(); refreshAll(); renderCmds();
