# CLAUDE.md: Lentes IA (fork personal para iOS)

Este fork se usa para **una sola cosa**: la app de iPhone **"Lentes IA"**. La app conecta unos
lentes inteligentes **Blackview BV200** (los que usan la app HeyCyan) con **Claude** en lugar de
la IA de HeyCyan. Está escrita en español de Chile.

> `AGENTS.md` viene del proyecto original (Android, conda, servidores de otra persona) y **no aplica
> aquí**. No toques `android/`, `heycyan-core/`, `CyanBridgeKMPHost*` ni `LocalModels` salvo que el
> usuario lo pida.

## Usuario y entorno

- Habla español de Chile. Respóndele siempre en español, de forma clara y sin jerga innecesaria.
- Usa un iPhone 14 Pro Max (iOS 27) y un PC con Windows. **No tiene Mac.**
- Instala la app con **Sideloadly** y una **cuenta gratuita de Apple**. Eso implica que:
  - la firma dura **7 días** (la app avisa con `ExpiryReminder.swift`);
  - no hay entitlements de pago: nada de `NEHotspotConfiguration` (se usa una guía manual de
    Wi-Fi), ni push remoto, ni App Groups. App Intents y Siri Shortcuts sí funcionan.
- No se puede probar en el iPhone desde aquí. Cada versión la prueba el usuario y responde con
  capturas o con el **Registro de eventos** (Ajustes → Lentes → Eventos de los lentes).
- Proyecto personal: usa solo la cuenta de GitHub **tenkachi-max** (repo
  `tenkachi-max/Alternative-HeyCyan-App-and-SDK`). No lo relaciones con otras cuentas.

## Reglas importantes

- **El repo es público.** Nunca escribas claves, tokens ni datos personales en el código, en
  commits ni en issues. La clave de la API de Anthropic la escribe el usuario en la app y queda
  solo en el **llavero del iPhone** (`ClaudeBridge`, servicio `lentes.claude.bridge`). Con
  cualquier otra clave nueva (ElevenLabs, OpenAI…) haz lo mismo.
- No cambies el bundle id ni el nombre del esquema `QCSDKDemo`. Si cambian, se pierden el llavero
  y el historial al reinstalar.
- El deployment target del objetivo QCSDKDemo es **iOS 15.0**. Todo lo que sea más nuevo va con
  `if #available` / `@available`. Errores típicos que ya ocurrieron:
  - `NavigationStack`, `ShareLink`, `NavigationLink(value:)` y `.navigationDestination` son
    iOS 16 → usa `NavigationView` y `NavigationLink(destination:)`.
  - `AVSpeechSynthesisVoiceQuality.premium` es iOS 16 → compara `quality.rawValue` (3 = premium,
    2 = mejorada).
  - `@AppStorage` dentro de una clase `ObservableObject` no publica cambios → usa `@Published`
    más `UserDefaults`.
  - Las hojas (`sheet`, `fullScreenCover`) no siempre heredan `environmentObject` → pásalos
    explícitamente.
- **Objective-C:** todo método declarado debe estar implementado. Si se borra la implementación
  compila, pero la app **se cierra al abrirla** ("unrecognized selector"; ya pasó una vez con
  `claimDelegates`/`notify`). Por eso el build usa `-Werror=incomplete-implementation`. No lo
  quites.
- Al cambiar el comportamiento, escribe en el Registro de eventos lo que sirva para diagnosticar
  (`[[GlassesHub shared] logEvent:]` o `[self log:]` en ClaudeBridge). Es la única forma de ver
  qué pasó en el teléfono.

## Cómo se compila y se entrega

1. El código va en `ios/QCSDKDemo/scan/`. Esa carpeta está **sincronizada con Xcode**: cualquier
   `.m` o `.swift` que pongas ahí se compila solo. Si un archivo queda fuera de esa carpeta, **no
   se compila**. Los `.h` que use Swift se agregan a `scan/Lentes-Bridging-Header.h`. Desde
   Objective-C se llama a Swift con `#import "QCSDKDemo-Swift.h"` (las clases deben ser
   `@objc`).
2. `git push` a `main` dispara `.github/workflows/build-ipa.yml` (macOS Intel `macos-15-intel`,
   Xcode 16.4; se cambió desde `macos-15` porque los Mac arm64 de GitHub no estaban disponibles). Ese flujo
   arma un `.ipa` sin firmar en el artefacto **QCSDKDemo-ipa**.
3. `bash ios/scripts/wait_build.sh` espera esa compilación y, si falla, muestra los errores.
4. Al terminar, dale al usuario el enlace de la compilación: Artifacts → QCSDKDemo-ipa → lo
   descomprime y lo instala con Sideloadly encima de la versión anterior.
   Ajustes → Instalación → "Versión de la app" muestra el commit y la fecha (el flujo reescribe
   `scan/BuildInfo.swift`). Dale al usuario el código de 7 letras para que confirme que instaló la
   versión correcta: ya pasó que instaló un `.ipa` viejo (las descargas se llaman igual).

5. **TestFlight (funciona desde 2026-12-01; primera subida = compilación 17):** `.github/workflows/testflight.yml`
   corre en cada push a `main` que toque la app (o a mano). Usa el **Xcode más nuevo** del Mac de
   GitHub (Apple exige Xcode 26 o más; con 16.4 rechazó la subida por el SDK). La firma la hace
   `ios/scripts/asc_signing.py` con la clave de App Store Connect: crea un certificado "Apple
   Distribution" y perfiles App Store nuevos (app y `.widget`; el identificador del widget lo crea
   si falta), archiva con firma manual (`PROVISIONING_PROFILE_SPECIFIER = $(LENTES_APP_PROFILE)` /
   `$(LENTES_WIDGET_PROFILE)` en el proyecto, vacíos para la compilación normal), sube, y al final
   revoca el certificado y borra los perfiles. (La firma automática fallaba: quedó un certificado de
   desarrollo del primer intento sin su clave.) Secretos: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8`,
   `APPLE_TEAM_ID`; `IOS_BUNDLE_ID` opcional (por defecto `cl.lentesia.asistente`, registrado con
   Access Wi-Fi Information, Hotspot y Time Sensitive). En App Store Connect la app se llama
   "Lentes AI". Número de compilación = `github.run_number`. Al pasar a TestFlight la app es
   **otra app** (otro bundle id): la clave de la API se vuelve a escribir y la memoria se pasa con
   Ajustes → Asistente → Memoria → Copiar/Pegar. Con la cuenta pagada, lo instalado por Sideloadly
   dura 1 año (Sideloadly creó su propio App ID `com.fersaiyan.cyanbridge.qcsdkdemo.<TeamID>`).
6. Bundle id: la app y la extensión usan `LENTES_APP_ID` (app = `$(LENTES_APP_ID)`, extensión =
   `$(LENTES_APP_ID).widget`; mismo valor de antes). TestFlight sobrescribe `LENTES_APP_ID`, nunca
   `PRODUCT_BUNDLE_IDENTIFIER` (si no, la extensión quedaría con el mismo id que la app).
   `QCSDKDemo.entitlements` trae Hotspot, Wi-Fi info y Time Sensitive (Sideloadly los quita).
   Recordatorios urgentes (`ClaudeTools.urgentReminders`): con hora, la alarma la da la app con una
   notificación `TimeSensitive` en vez de la alarma de Recordatorios (si no hay permiso, alarma normal).

Los mensajes de commit van en español y describen qué cambia para el usuario.

## Arquitectura

La raíz es `SceneDelegate.m` → `[LentesUI makeRootViewController]`. La interfaz es SwiftUI con
estética oscura, inspirada en la app Meta AI pero **sin su marca ni sus logos**. Los servicios
están en Objective-C.

| Archivo | Qué hace |
|---|---|
| `GlassesHub.h/.m` | Conexión con los lentes (QCSDK): estado, batería, fotos/videos, Wi-Fi, botones, registro de eventos. Es el delegado de `QCCentralManager` y `QCSDKManager`. |
| `ClaudeBridge.h/.m` | El asistente: escucha (SFSpeechRecognizer es-CL), llama a la API de Claude con herramientas, habla la respuesta y guarda el historial en `Documents/claude_historial.json` y `Documents/capturas/`. |
| `ClaudeStream.h/.m` | Una llamada con `"stream": true`: lee los eventos SSE, avisa cada trozo de texto y entrega el mensaje armado con los mismos bloques que sin streaming (para devolverlos tal cual). |
| `GlassesVoiceStream.h/.m` | Voz de los lentes como datos por Bluetooth LE (modo reconocimiento de voz + latido cada 1 s), decodificada de Opus a PCM 16 kHz. |
| `AudioProbe.h/.m` | Prueba de diagnóstico de canales de audio (Ajustes → Lentes → "Prueba: ¿la voz llega como datos?"). |
| `VoiceCorrections.h/.m` | Correcciones de voz que enseña el usuario en el chat ("de → a"), aplicadas a cada frase escuchada. |
| `RecordingStore.swift` / `RecordingsView.swift` | Grabaciones de audio de los lentes: convertir, transcribir, resumir con Claude, lista y detalle. |
| `AutoRecordingImporter.swift` | Baja sola la grabación nueva de los lentes por Wi-Fi (o al abrir la app). |
| `HDPhotoTool.swift` | Herramienta `foto_hd` de la IA: Foto HD por Wi-Fi sin pantalla, entregada a Claude. |
| `ClaudeMemory.h/.m` | Memoria personal en `Documents/memoria.json`; los 40 recuerdos más recientes van en un segundo bloque de `system`, después del bloque en caché. Herramientas `guardar_memoria`, `buscar_memoria`, `borrar_memoria`. Pantalla en Ajustes → Asistente → Memoria. |
| `ReminderAnnouncer.h/.m` | Dice los recordatorios con hora por los lentes ("Recordatorio: …", `-[ClaudeBridge announce:]`, solo si el asistente está libre y los lentes conectados; hasta 15 min tarde). Lista en `NSUserDefaults` (`LentesRecordatoriosPorDecir`): los que crea la IA y los de la app Recordatorios con hora en las próximas 24 h (EventKit). Con la app abierta, temporizador a la hora; en segundo plano iOS no despierta a la app, así que si hay uno en las próximas 12 h pide la batería a los lentes cada ~18 s dentro de una tarea de segundo plano: la respuesta BLE vuelve a despertar a la app (registro: "Recordatorios en voz: …", con cuántos segundos tarde). Ajuste "Decir los recordatorios por los lentes" (por defecto sí). **Falta probar en segundo plano.** |
| `GlassesLocator.h/.m` | "¿Dónde dejé mis lentes?": guarda ubicación y hora al desconectarse los lentes. |
| `ClaudeTools.h/.m` | Herramientas del iPhone: `crear_recordatorio`, `crear_evento_calendario`, `buscar_lugares_cercanos`, `abrir_ruta`. En segundo plano: Mapas no se puede abrir (iOS) y se deja una notificación que abre la ruta; con el iPhone bloqueado lo que no se puede guardar queda en `Documents/pendientes.json` y se guarda al desbloquear. Es el delegado de `UNUserNotificationCenter` (`setUp` en `AppDelegate`). Lugares cercanos con la app cerrada requiere permiso de ubicación "Siempre". |
| `LensSpeechPlayer.h/.m` | Voz optimizada: `AVSpeechSynthesizer.write` → ecualizador → compresor → limitador → AVAudioEngine. Tiene una cola de frases (`beginQueue`/`enqueue`/`finishQueue`) que no reinicia el motor entre frases. Si falla, entrega las frases que no sonaron y ClaudeBridge las dice con la voz normal. |
| `LiveActivityController.swift` + `ios/LentesWidget/` | Estado en la pantalla bloqueada y Dynamic Island (actividad en vivo, iOS 16.2+). La extensión `LentesWidget` (objetivo propio en el proyecto, `LentesWidget-Info.plist`) dibuja; `LentesActivityAttributes.swift` está **duplicado idéntico** en `scan/` y en `LentesWidget/`. Solo se puede empezar con la app en pantalla; se actualiza en segundo plano con cada cambio de estado. |
| `LentesEffects.swift` | Efectos: `lentesGlass` (Liquid Glass con `.glassEffect` en iOS 26 si se compila con Xcode 26, `#if compiler(>=6.2)`; si no, material translúcido), `LivingGradient`/`LivingCircle` (arcoíris que gira, cambia de tono y respira; botones de la IA), `AmbientBackground` (fondo con luces suaves), `riseIn`. Las pestañas ocultas no animan (`lentesAnimationsActive`). |
| `LentesCore.swift` | Tema visual, `GlassesModel` y `AssistantModel` (los ObservableObject que envuelven a los servicios), utilidades de imagen. |
| `LentesUI.swift` | Raíz y barra de pestañas flotante (Dispositivos / Galería / IA / Ajustes), componentes compartidos. |
| `DevicesView.swift` | Inicio: estado de los lentes y acciones rápidas. |
| `ChatView.swift` | Chat con la IA: texto, voz y fotos adjuntas. |
| `GalleryStore.swift` / `GalleryView.swift` | Galería local (`Documents/Galeria`) con fotos y videos importados. |
| `WiFiImporter.swift` | Importación por Wi-Fi y flujo **Foto HD** (toma una foto de 8 MP, la baja y se la pregunta a Claude). |
| `LiveTranslator.swift` | Traducción en vivo: escucha, traduce con `claude-haiku-5-5` y habla por los lentes. |
| `SettingsView.swift` | Ajustes: clave, modelo, voz, sonido, lentes, galería, instalación. |
| `ExpiryReminder.swift` | Lee `embedded.mobileprovision` y avisa antes de que venza la firma de 7 días. |
| `AppUI`, `HomeViewController`, `AssistantViewController`, `SettingsViewController` | Interfaz antigua en Objective-C: ya no se usa, pero se sigue compilando. `ViewController.m` es la pantalla "Herramientas avanzadas" del SDK. |

### Lo que se sabe del SDK (QCSDK.framework)

- Los reportes llegan como `QCDataUpdateReportNotification`, con un diccionario que trae `type`:
  1 = contadores de fotos/videos; 2 = foto de IA lista (`index` 1 si la pidió la app, 2 si fue
  el gesto); **3 = botón de IA/voz** (el SDK lo ignora y lo maneja la app); 5 = batería;
  0x71/0x72 = trozos de imagen.
- La foto del gesto (`index` 2) **también llega sola** por `didReceiveAIChatImageData` (~30
  trozos en 5-6 s). Antes se pedía además con `getThumbnail:index` (que devolvía "2x2, 0 bytes")
  y la foto llegaba mezclada: franjas y partes repetidas. Ahora `getThumbnail` solo se usa si a
  los 3 s no llegó ningún trozo.
- La foto por Bluetooth llega como **JPEG de 512×384**. Hay que validar que empiece con FFD8 y
  termine con FFD9: si se piden dos transferencias a la vez, llega con franjas.
- `GlassesHub` cuenta los trozos 0x71/0x72 y el registro anota "N trozos en X s; micrófono de …".
  El respaldo solo pide otra foto si la transferencia está detenida (nunca a mitad de una).
- Confirmado por el usuario: con el micrófono de los lentes (perfil de llamada, HFP) las fotos
  tardan bastante más en llegar; con el micrófono del iPhone llegan casi al instante.
- **Voz como datos (confirmado, implementado en `GlassesVoiceStream` y probado por el usuario:
  funciona con la app cerrada y con el teléfono bloqueado, sin punto naranja; también las
  herramientas en segundo plano).** iOS no deja *empezar* a grabar el micrófono
  (ni el de los lentes por HFP) con la app en segundo plano (error `what`, 2003329396). La app
  HeyCyan funciona igual con la app cerrada y sin punto naranja. La prueba `AudioProbe` (Ajustes →
  Lentes → "Prueba: ¿la voz llega como datos?") mostró que, con `setDeviceMode:
  QCOperatorDeviceModeSpeechRecognition`, los lentes mandan ~1.300 bytes/s por la característica
  BLE `DE5BF729-D711-4E47-AF26-65E3012A5DC7` (servicio `DE5BF728-…`), paquetes de hasta 46 bytes
  que empiezan con `bc` (cabecera: `bc`, comando, largo de 2 bytes, CRC de 2 bytes). Sospecha:
  6 bytes de cabecera + 40 bytes de Opus (como otros lentes con chip JieLi: Opus 16 kHz mono,
  20 ms). No hay iAP2 visible. Los lentes de Meta usan iAP2 (`com.meta.ar.wearable`).
  **Confirmado:** decodificado como Opus en iOS (`AVAudioConverter`, `kAudioFormatOpus`, 16 kHz,
  320 frames/paquete) se escucha la voz del usuario. Formato: `bc 59 28 00 <2 bytes> <40 bytes>`;
  los 40 bytes son un paquete Opus (TOC `4b` = SILK WB 20 ms con relleno, o `48` sin relleno).
  Con `sendVoiceHeartbeat` cada 1 s llegan 50 paquetes/s sin cortes (sin latido corta a ~5 s).
  El SDK **no publica** esos paquetes: se leen poniendo un intermediario (`NSProxy`) delante del
  delegado del `CBPeripheral`. El botón de voz manda `bc 44 02 00 00 20 01 00`. Suena algo
  robótico (SILK ~16 kbps), suficiente para el reconocimiento de voz.
- `ClaudeBridge` tiene tres fuentes de voz (`+micSource`): lentes por datos (`GlassesVoiceStream`
  → Opus → `SFSpeechAudioBufferRecognitionRequest`; la sesión de audio queda en A2DP), lentes
  en modo llamada (HFP) y micrófono del iPhone. Si la voz por datos falla, vuelve al micrófono
  (`dataMicFailed`) y lo anota en el registro.
- **Grabaciones de audio de los lentes** (el usuario: manteniendo presionado el botón superior,
  los lentes graban solo audio; `audioCount` en el reporte tipo 1). Según la documentación del
  proyecto original son `.opus`. Etapa 1 (`RecordingStore.swift`): la importación por Wi-Fi también
  baja los audios a `Documents/Grabaciones` y anota en el registro "Archivos en los lentes: …" y,
  por grabación, tamaño y primeros 48 bytes. Etapa 2 (hecha, falta probar con una grabación real):
  `RecordingStore` procesa de a una: `RecordingDecoder` prueba `AVAudioFile`, Ogg Opus (OpusHead,
  48 kHz), paquetes `bc 59` y Opus de 40/80 bytes seguidos (16 kHz, 320 muestras) y deja un `.caf`;
  transcribe con `SFSpeechURLRecognitionRequest` en el iPhone (sin límite de largo), aplica las
  correcciones de voz, y pide a Claude TÍTULO/RESUMEN/PUNTOS CLAVE/PENDIENTES. Índice en
  `Grabaciones/indice.json`; pantalla `RecordingsView` (Galería → Grabaciones de audio); herramienta
  `buscar_grabaciones` (ClaudeTools llama al bloque `recordingSearch` que pone Swift). El registro
  anota "Grabaciones: … audio leído (método)". **Probado (2026-12-01):** funciona de punta a punta.
  El `.opus` de los lentes **no es Ogg**: son paquetes Opus de **40 bytes seguidos, sin cabecera**
  (TOC `4b` = SILK WB 20 ms, rellenos con ceros), 16 kHz, ~2 KB/s (64 KB = 33 s) → lo lee la
  estrategia "Opus de 40 bytes". Mientras graban, los lentes mandan "reporte tipo 11" cada 3 s.
  Después de importar por Wi-Fi, los contadores de los lentes quedaron en 0 (los lentes borran lo
  ya transferido). Transcripción: en línea si dura menos de 55 s (más precisa), en el iPhone si es
  más larga. El usuario confirmó que preguntarle a la IA por una grabación funciona
  (`buscar_grabaciones`). **Descarga automática** (`AutoRecordingImporter.swift`, ajuste en la pantalla
  de Grabaciones, por defecto sí): cuando el reporte de media trae más audios que antes,
  `GlassesHub` publica `GlassesHubNewRecordingNotification`; si la app está en pantalla y el
  asistente libre, corre un `WiFiImporter` sin interfaz (importa todo lo nuevo); si está en segundo
  plano, queda pendiente hasta abrir la app. La transcripción tiene un seguro de tiempo.
- **Triple pulsación:** probado, los lentes no mandan nada (ni reporte ni paquete). En su lugar, la
  IA tiene la herramienta **`foto_hd`** (`HDPhotoTool.swift`): "mira esto en alta calidad" o cuando
  la foto normal no alcanza; corre `WiFiImporter` sin pantalla, espera internet y la foto va a la IA
  **dentro del `tool_result`** (bloque image + texto; `ClaudeTools.pendingToolImage`). Límite de la
  herramienta: 100 s (las demás 25 s). Con la app en segundo plano puede no conectarse al Wi-Fi.
  **Confirmado por el usuario (2026-12-02):** funcionan `foto_hd` por voz, la descarga automática
  de grabaciones y la batería al abrir la app (con los reintentos de `ensureBatteryAttempt:`).
- Batería: los lentes mandan "reporte tipo 5" (`value`, `charging`) cada cierto rato; ahora se usa
  para mostrar la batería (antes solo se leía al conectar y, si fallaba, la app no la mostraba).
- **Conflictos foto ↔ Wi-Fi (2026-12-01, primer uso en TestFlight):** apretar Foto HD mientras
  llegaba una foto de IA por Bluetooth mezcló las dos (llegó "512×384" de 95 KB, dañada) y los
  lentes rechazaron Wi-Fi/foto con "modo 4" o "modo 1" (ocupados). Ahora `WiFiImporter` espera a
  que termine la foto en camino (`photoInTransit`), `takePhotoWithCompletion:` reintenta apagando
  el Wi-Fi anterior, y `openWiFiTransfer` reintenta 4 veces cada 2 s. La conexión automática al
  Wi-Fi (Hotspot) funciona en TestFlight: "Reporte tipo 8 ip=…" y la lista llega sin la guía.
  Reporte tipo 11 (value 36–47) aparece mientras el Wi-Fi está encendido (¿señal o progreso?).
- Instalación nueva (TestFlight): la fuente de voz por defecto ahora es **voz por datos** (antes
  era el micrófono de los lentes en modo llamada, que hace lentas las fotos y provocó el botón
  automático que cortaba la conversación). El botón automático se ignora si hay una foto en camino
  y la escucha empezó hace menos de 2,5 s, con cualquier micrófono.
- Wi-Fi: `openWifiWithMode:Transfer` devuelve el SSID y la clave. Los lentes sirven
  `http://<ip>/files/media.config` (la lista de archivos) y `/files/<nombre>`; la IP suele ser
  `192.168.31.1`. Al terminar se apaga con `TransferStop`.
- **Comandos propios:** formato `bc <comando> <largo 2 bytes LE> <CRC 2 bytes LE> <datos>`, con
  CRC-16/MODBUS (polinomio 0xA001 reflejado, inicio 0xFFFF) calculado solo sobre los datos
  (verificado con paquetes reales). Se escriben en `DE5BF72A-…` (`-[GlassesHub sendCommand:payload:]`).
  Comando 0x41 = cambiar modo, datos `02 01 <modo>` (6 = foto de IA, 7 = voz, 1 = disparo/foto).
- **Calidad de la foto de IA (experimental):** el SDK de iOS no la deja elegir, pero la app
  oficial manda `02 01 06 <q> <q>` (q de 0 "instantánea" a 5 "detallada"; por defecto 4) y luego
  el disparo `02 01 01` (según el proyecto original para Android). `GlassesHub.aiPhotoQuality`
  (-1 = como antes) lo hace con comandos propios; si en 4 s no llega "foto lista", vuelve al SDK.
  **Probado:** los lentes lo aceptan (responden `02 01 06 ff ff` y `02 01 01 00 06`). Con calidad
  5 llega **576×432 (~40 KB)** en vez de 512×384 (~30 KB): mejora modesta. Para fotos grandes
  está la Foto HD por Wi-Fi. El ajuste **no** se aplica a la foto del gesto (index 2): con
  "Detallada" el gesto llegó en 384×288, otra vez en 576×432 (justo después de fotos de la app en
  calidad 5) y antes en 512×384. Sospecha: los lentes recuerdan la última calidad recibida y la
  pierden al reconectarse. Pruebas en Ajustes → Lentes → Foto de IA → "Pruebas":
  `sendAIPhotoQualityOnly:` (solo `02 01 06 q q`, sin disparo). Si funciona, mandarla sola al
  conectar. **Probado:** calidades 6, 8 y 10 se aceptan (`02 01 06 ff ff`) pero los lentes no
  sacan la foto: llegan varios "foto lista" con `index=511, count=0` y `bc fd 05 00 … 01 00 00 00 00`.
  `GlassesHub` trata `count == 0`/`index == 511` como foto fallida (no avisa a ClaudeBridge) y el
  respaldo de 4 s de `takeAIPhoto` la pide de nuevo con el SDK. **Probado:** `02 01 06 05 05`
  solo (sin disparo) **sí saca una foto** (index 1, 3 s después), así que no sirve mandarlo al
  conectar. Después de esa prueba las fotos (gesto y app) llegaron con `count` 3–4 veces mayor
  (17408–29696 en vez de 5888–9472) y más de 80 trozos en 13 s sin terminar: parecen fotos más
  grandes (¿`count` × 4 ≈ bytes?). Falta ver la resolución de una que llegue completa. Por eso las
  esperas de foto ya no son fijas: `checkPhotoWait` espera mientras sigan llegando trozos (máx.
  45 s) y `GlassesHub` ya no pide otra foto si una se detuvo a medias. **Confirmado:** `count` × ~3,9
  ≈ bytes de la foto (16640 → 64852 bytes). Con calidad 4 llegó **640×480, 65 KB, 65 trozos en
  11,9 s** (~1 KB por trozo, ~5,5 KB/s). En el proyecto Android, 5 = "Detailed (WiFi)" y 4 = la más
  alta para BLE; aquí la 5 ya no se ofrece (se guarda como 3) y la recomendada es 3 ("Fina").
  `restoreFastPhotos` saca una "foto de ajuste" con la calidad elegida que no se le pregunta a la
  IA (y se ignora el botón automático que la sigue). Además, al empezar a escuchar por datos con
  una foto a medias, los lentes mandan solos un "botón de voz" ~1 s después: se ignora (si no,
  cortaba la conversación y el respaldo pedía otra foto, en bucle). **Probado (2026-12-01):**
  la foto del gesto usa la última calidad que recibieron los lentes (tras una foto de ajuste en 2,
  el gesto llegó en 384×288). Hoy: 2 → 384×288, 26 KB, ~4 s; 3 → 512×384, 44–47 KB, 7–9 s;
  4 → 640×480, 65 KB, 12 s. El día anterior 5 daba 576×432 con solo 27–42 KB (3,9–6,3 s): la
  compresión cambió. Hipótesis: `02 01 06 <a> <b>` = tamaño y compresión. "Buscar la mejor foto
  rápida" (`runPhotoCalibration:`) prueba 4,0 · 4,2 · 5,0 · 5,2 · 3,0 · 4,4 y termina con la
  calidad elegida; anota resolución, KB y segundos de cada una. **Probado (calibración 1):** casi
  todas "no llegó en 25 s": después de cada foto los lentes pasan solos al **modo voz (7)** unos
  segundos (`bc 41 … 02 01 07 ff ff`, más `bc 45 02 00 c2 40 07 01` cada segundo, y al salir
  `02 01 0b ff 07`) y rechazan la foto siguiente con `02 01 06 00 07` (el 4.º byte `00` = rechazado,
  el 5.º = modo actual; `ff ff` = aceptado). `checkModeReply:` lo detecta, lo anota y la calibración
  repite el paso en 4 s; entre pasos espera 8 s. `bc fd …` son paquetes del canal de imagen (el
  último trae el final del JPEG `ff d9`). Ese día 2,2 dio 384×288 con **67 KB** (en la mañana 26 KB):
  la compresión que guardan los lentes sigue subiendo; idea: restablecerla sacando una foto de IA
  desde la app oficial HeyCyan. **Probado:** después de sacar una foto de IA en la app oficial
  HeyCyan, la foto del gesto en nuestra app llegó en **960×720 con 73 KB en 12,8 s** (la compresión
  volvió a ser buena). En el video del usuario, la app oficial tarda ~25 s en mostrar su propia foto:
  nuestra app ya es más rápida. Se quitó el botón de calibración de Ajustes (las combinaciones raras
  como 4,0 parecen dejar mala la compresión); `runPhotoCalibration:` sigue en el código. Para
  restablecer: una foto de IA desde HeyCyan. **Configuración final elegida por el usuario
  (2026-12-01, probada):** después del restablecimiento con HeyCyan, calidad 3 "Fina" +
  "Restablecer fotos rápidas" → foto del gesto **512×384, 24–29 KB, ~4,5 s**; total de foto a
  primera palabra de Claude ≈ 10 s. Por Bluetooth la foto llega a
  ~7 KB/s: una foto grande no es viable por ahí (8 MP ≈ 6 min); para eso está el Wi-Fi.
- **La voz por datos corta la transferencia de una foto** (se detiene a los 8–14 trozos). Por eso,
  si hay una foto en camino y la fuente es voz por datos, `ClaudeBridge` espera la foto
  (`waitForPhotoThenListen`) antes de decir "Te escucho"; el botón de voz no interrumpe esa espera.
  La espera sigue mientras lleguen trozos (`photoChunkCount`, `secondsSinceLastPhotoChunk`):
  se rinde si no empieza en 10 s, si se detiene 3 s o a los 45 s. Si llega otro aviso de foto
  durante la espera, el plazo parte de nuevo; si llega
  mientras escucha por datos y todavía no hablaste, se pausa la escucha y se espera la foto.

### Audio (importante)

- Bluetooth tiene dos perfiles: **A2DP** (música, buena calidad, sin micrófono) y **HFP**
  (llamada, con micrófono, calidad de teléfono). El micrófono de los lentes obliga a usar HFP.
  - Por defecto la app escucha en HFP y responde en A2DP (`Playback` + `SpokenAudio`).
  - Con el ajuste "Micrófono del iPhone" (`+[ClaudeBridge useiPhoneMic]`) todo queda en A2DP
    (`PlayAndRecord` + `AllowBluetoothA2DP`).
- Cambiar de perfil tarda entre 0,3 y 1 segundo. Por eso hay pausas iniciales (`leadIn`) y se
  reintenta si cambia la ruta.
- iOS puede negarse a abrir el micrófono con la app en segundo plano o el iPhone bloqueado. Ese
  error se anota en el registro como "con la app en segundo plano".
- En segundo plano iOS no deja activar una sesión "exclusiva" (error `!int`, 560557684). Pasó al
  salir de la app mientras respondía: la voz se fue al parlante del iPhone por el respaldo con
  `DefaultToSpeaker`. `activateCategory:` reintenta como sesión mezclable (`MixWithOthers` +
  `DuckOthers`) y el respaldo para hablar ya no usa `DefaultToSpeaker`. El registro anota
  "Salida de audio: …" cada vez que cambia.
- Ojo: en segundo plano, un intento fallido de sesión exclusiva dejaba inservible el siguiente
  (el botón funcionaba para "Te escucho" pero el micrófono fallaba con !int). Por eso, en segundo
  plano `activateCategory:` pide de entrada la sesión mezclable y, si ya está igual, no la cambia.
  Si aun así no se puede escuchar en segundo plano, lo dice en voz alta en vez de quedarse callada.
- **Botón de voz de los lentes** (`askWithoutImage`): si el asistente está activo (escuchando,
  pensando, hablando o en la ventana de "¿algo más?") lo corta todo, borra el contexto y suena un
  bip de bajada (`endConversationFromButton`); si está libre, empieza una conversación nueva.
  Mientras se espera la foto del gesto, el botón se ignora (el usuario suele apretarlo justo después).
  **Ojo:** con la doble pulsación de captura, los lentes mandan solos un "botón de voz" (tipo 3)
  justo al terminar de enviar la foto. Se ignora todo botón de voz que llegue menos de 4 s después
  de recibir una foto (`lastImageAt`); si no, cortaba la conversación de la foto. Probado: funciona.
- Botones de la app: "Preguntar" (Dispositivos) y el micrófono del chat usan `askByVoice` (corta lo
  que esté haciendo y escucha; sin los filtros del botón de los lentes). Una pregunta escrita
  (`askText`) ya no se rechaza si está pensando: corta lo anterior. La Foto HD por voz usa
  `askByVoiceWithImage:`. `stop` (botón Detener) corta todo.
- `cancelEverything` es el único lugar que corta escuchar/foto/pensar/hablar. `flowToken` cambia al
  empezar o terminar una conversación e invalida los pasos retrasados (escuchar de nuevo,
  reintentos del micrófono, permisos). `stopCue` siempre llama al aviso pendiente del bip con NO
  (antes, cortar el bip de "conversación terminada" dejaba el botón de voz ignorado para siempre).
- Seguros de tiempo: herramienta 25 s, voz trabada (`speak:` y `closeStreamSpeech`). Un error 400
  no recuperable borra el contexto (si no, todas las preguntas siguientes fallaban igual).
- Ajustes del asistente están en **Ajustes → Asistente** (no "IA"): Memoria, Bip para hablar, etc.
- Flujo de estados de ClaudeBridge: `busy`, `listening`, `talking`, `thinking`, `waitingForImage`.
  `requestToken` descarta respuestas de preguntas canceladas y `speechToken` descarta finales de
  voz viejos. Si un estado puede quedar abierto, agrega un temporizador de seguridad: "se quedó
  trabado y no respondía" fue la queja principal.

### API de Anthropic

- `POST /v1/messages`, `anthropic-version: 2023-06-01`. Modelo por defecto `claude-sonnet-5-5`;
  también `claude-haiku-5-5`, `claude-opus-5-5` y `claude-fable-5-2`.
- Herramienta de servidor `web_search_20260209` (filtra resultados; `web_search_20250305` con Haiku
  o si la API la rechaza) más las herramientas propias de `ClaudeTools`.
- `output_config.effort`: `low` en preguntas sin foto y `medium` con foto (responde antes).
- Caché: el bloque fijo del system más un `cache_control` en el último mensaje
  (`messagesWithCacheBreakpoint:`). Para que la caché sirva entre preguntas, el historial guarda
  el texto del usuario **tal como se envió** (con la fecha) cuando no hay foto.
- Si la API rechaza (400) el effort, la búsqueda nueva o el `cache_control` en mensajes,
  `recoverFromBadRequest:` apaga eso y reintenta (queda anotado en el registro).
- Velocidad: todas las llamadas usan **una sola `NSURLSession`** (`+[ClaudeStream sharedSession]`,
  con un router por tarea) para reutilizar la conexión TLS. Al empezar a escuchar, si pasó más de
  1 min desde la última llamada, `prewarmForImage:` manda un `max_tokens: 0` (mismo modelo, tools,
  system y effort; sin `cache_control` en el mensaje de relleno) que abre la conexión y escribe la
  caché ("Precalentado en X s" en el registro). La pausa que cierra la pregunta depende del ajuste
  "Espera antes de responder" (Corta 1,2/1,6 s · Normal 1,5/1,9 s, por defecto · Larga 2,3/2,7 s; +0,4 s con el motor
  nuevo; la primera cifra con 4 palabras o más). Además `measureVoice:` mide el volumen de cada trozo de audio
  (ruido de fondo adaptable, voz = 3,5 veces el ruido): si todavía hay voz, `silenceCheck` espera más, pero
  como máximo 2,5 s más sin texto nuevo (la primera versión esperaba hasta 30 s por el ruido; el usuario se
  quedó esperando). Tope de escucha 30 s. El
  registro anota "Fin de la escucha: pausa de … (última voz hace …)". Probado: con el precalentado, primer texto de Claude en 0,6 s.
- El registro anota por vuelta los tokens y la caché ("Vuelta N: entrada … (caché leída …)") y
  por pregunta los tiempos ("Tiempos: escuchar … · primer texto … · primera frase …").
  El bucle maneja `tool_use` y `pause_turn` (máximo 8 vueltas) y reintenta errores 429, 5xx, 529
  y fallas de red.
- El system prompt es fijo y va con `cache_control`. La fecha y hora van al inicio de cada
  mensaje del usuario para no romper la caché.
- Reconocimiento de voz: el usuario reportó que confundía muchas palabras (era solo en el iPhone,
  `requiresOnDeviceRecognition`, y con la voz comprimida de los lentes). Ahora `newRecognitionRequest`
  usa el servidor de Apple (ajuste "Entender la voz en línea", por defecto sí; si falla, el del
  iPhone por 5 min), `addsPunctuation` (iOS 16) y `contextualStrings` (palabras comunes y nombres
  propios de la memoria). Hasta 2 lecturas alternativas (`transcriptions`) se agregan al mensaje
  para que Claude adivine la intención. El registro anota "Escuché: «…»" y "Otras lecturas".
- **Motor de voz nuevo (iOS 26, a prueba):** `ModernSpeech.swift` (SpeechAnalyzer + SpeechTranscriber,
  `es_CL` o el equivalente que dé `supportedLocale(equivalentTo:)`, `contextualStrings` vía
  `AnalysisContext`). ClaudeBridge lo recibe como `id<LentesSpeechEngine> modernSpeech` (protocolo en
  `ClaudeBridge.h`) y lo usa si está activo Ajustes → Asistente → "Motor de voz nuevo de Apple"
  (`+modernRecognition`, `voz.motorNuevo`, por defecto no). Los trozos de audio pasan por
  `feedAudio:request:` (motor nuevo o el de siempre). Si falla (idioma sin descargar, sin soporte) sigue
  con el de siempre en la misma escucha y por 5 min. Registro: "Escuché (motor nuevo): «…»". Solo en la
  compilación de TestFlight (Xcode 26, `#if compiler(>=6.2)`).
- Correcciones de voz (`VoiceCorrections`, `Documents/correcciones_voz.json`): en el chat, "Corregir"
  bajo cada respuesta abre `CorrectionSheet`; se compara lo entendido con lo corregido (subsecuencia
  común de palabras) y cada tramo cambiado (hasta 4 palabras) se guarda como "de → a". `finishListening`
  las aplica a cada frase escuchada ("Corregido con tus correcciones" en el registro) y las palabras
  correctas van a `contextualStrings`. Lista en Ajustes → Asistente → Correcciones de voz.
- Aviso para hablar: un bip de dos tonos (`promptThenListen`, ajuste "Bip para hablar") en vez de
  decir "Te escucho" (más rápido).
- Las respuestas se leen en voz alta: texto plano, sin markdown ni URLs (`cleanForSpeech`).
- Antes de usar una API o un modelo que no esté aquí, revisa la documentación actual
  (https://docs.claude.com).

## Funciones de los lentes por descubrir

Ajustes → Lentes → "Probar funciones de los lentes" (`-[GlassesHub runFeatureTest:completion:]`):
hacer sonar (`FindDevice`), palabra de activación (`setVoiceWakeup`), detección de uso
(`setWearingDetection`), volumen (`getVolume`/`setVolume`), aviso de IA (`setAISpeekModel`),
versión y configuración. **Resultado (probado):** solo funciona la **palabra de activación
"Hey Cyan"** (los lentes avisan tipo 3 = botón de voz al escucharla); quedó como interruptor en
Ajustes → Lentes (`fetchVoiceWakeup`/`setVoiceWakeupOn:`, el estado lo guardan los lentes). Hacer
sonar, detección de uso, volumen y aviso de IA responden "ok" pero no tienen efecto perceptible.
Versión probada: hardware A02BV_1.00.33_260511, firmware A02BV_V1.0. Aparecen reportes tipo 18
(value 1) y tipo 12 sin significado conocido.

## Pendiente de diagnóstico

- Los lentes hacen un pitido ("turul, turul") cada cierto rato desde que se empezaron a usar
  con esta app. Causa desconocida. El registro anota conexiones/desconexiones ("Lentes …
  (Bluetooth)") y cambios de salida de audio para cruzarlos con la hora del pitido.

## Funciones pendientes (en este orden)

1. ~~**Hablar mientras Claude escribe (streaming).**~~ Hecho y probado por el usuario.
   - `ClaudeBridge` corta el texto en frases (`takeSentences`: . ! ? … seguido de espacio, o salto
     de línea; respeta abreviaturas como "Sr." y números como "3.5") y las encola apenas están.
   - Si se corta antes de que llegue texto: reintenta igual que antes. Si el problema es el
     streaming en sí (evento ilegible, se cortó sin `message_stop`), repite la vuelta sin
     streaming y sigue así hasta reiniciar la app. Si ya se estaba diciendo, termina con un aviso
     y guarda la respuesta parcial.
   - Interrumpir mientras habla (botón, foto nueva, "Detener") también cancela la llamada.
   - Ajuste "Hablar mientras escribe" (Ajustes → Asistente) para apagarlo. El registro anota los
     tiempos de cada etapa ("Tiempos: …").
2. ~~**Voz en la nube** (ElevenLabs u OpenAI TTS).~~ Descartada por el usuario: se quedó con la
   voz del iPhone. No retomarla salvo que lo pida.
3. ~~**Memoria personal.**~~ Hecha y probada. Regla del prompt: "recuerda que…" va SIEMPRE a
   `guardar_memoria` y, si es algo con fecha u hora, también a `crear_recordatorio` (antes a veces
   iba solo a Recordatorios y después no se encontraba en la memoria). Como la IA igual a veces se lo
   saltaba, **la app lo asegura en código**: cada `crear_recordatorio` que funciona guarda también
   "Recordatorio: … (notas), para el …" en la memoria (`-[ClaudeTools alsoRemember:result:]`), salvo
   que la IA ya haya usado `guardar_memoria` en los últimos 90 s; si la IA lo guarda después, se
   reemplaza el recuerdo automático por el suyo (no queda repetido). No se repite al guardar los
   pendientes del iPhone bloqueado. "Recuerda que estacioné en el -2" y luego "¿dónde estacioné?".
   - Herramientas `guardar_memoria`, `buscar_memoria` y `borrar_memoria`, guardadas en
     `Documents/memoria.json`.
   - Pantalla en Ajustes para ver y borrar.
   - Si se inyectan memorias en el prompt, ponerlas en un bloque de `system` **después** del
     bloque en caché.
4. ~~**"¿Dónde dejé mis lentes?"**~~ Hecha y probada por el usuario: `GlassesLocator`
   (al pasar de conectado a otro estado que no sea "sin vincular", pide la ubicación 15 s; si no
   llega usa la última conocida de menos de 1 h; guarda en `NSUserDefaults` `GlassesLastSeen` con
   dirección por geocodificación inversa). Tarjeta con mapa en Dispositivos (solo con los lentes
   desconectados) y herramienta `ubicacion_lentes` para la IA.
   - Al desconectarse (`didState` ≠ conectado), guardar la ubicación y la hora. Mostrarlas en
     Dispositivos con un mapa y un botón de ruta.
   - Limitación: con permiso "Al usar la app", iOS puede no entregar la ubicación en segundo
     plano. Dejarlo anotado en el registro y explicarlo en la interfaz.
5. ~~**Atajo de Siri.**~~ Descartado por el usuario (no lo quiere de momento). App Intents (iOS 16+, con `@available`) y un `AppShortcutsProvider`.
   - Frases que incluyan el nombre de la app, por ejemplo "Pregúntale a Lentes IA" (que abre la
     app y empieza a escuchar) y "Pregúntale a Lentes IA \<texto\>" (que responde con diálogo).
   - No requiere cuenta de pago.

Después de cada función: compilar, entregar el enlace y pedir al usuario que pruebe cosas
concretas.
