<p align="center">
  <img src="Resources/Brand/DikyoIcon.svg" width="116" alt="Dikyo — logo de ondas de voz y letra D">
</p>

<h1 align="center">Dikyo</h1>
<p align="center"><strong>Speak. Type. Translate.</strong></p>

Aplicación de macOS en Swift y SwiftUI para dictar en cualquier aplicación con un atajo global. Usa el motor TinyASR oficial de Telegram (Rust, enlazado de manera estática a través de su API C). No depende de Typeless ni de una API de transcripción.

## Uso

1. Abre **Dikyo** desde Aplicaciones. La onda de sonido aparece en la barra de menú.
2. Autoriza el micrófono; para insertar texto permite Accesibilidad. No se necesita permiso de monitorización de entradas.
3. Haz clic en el campo de texto donde quieres dictar.
4. Pulsa **Control + Opción + Espacio**, habla y vuelve a pulsarlo para transcribir. También puedes iniciar, detener o cancelar desde la aplicación. La barra flotante inferior informa la fase de grabación o procesamiento sin quitar el foco y permite cancelar o finalizar. Los sonidos de inicio y fin se pueden desactivar.
5. Si el campo original sigue enfocado, se intenta insertar allí; de lo contrario, aparece una tarjeta inferior con el motivo y el botón Copiar texto. No se presiona Enter.

Selecciona español, inglés, portugués o italiano como idioma de origen. El atajo normal siempre dicta en ese idioma. Con macOS 26 o superior, **Control + Opción + Shift + Espacio** comienza o termina una traducción al idioma elegido en Traducir a (inglés por defecto si hablas español). Prepara las lenguas de traducción una vez mediante el botón correspondiente. En el engranaje de Configuración puedes añadir o cambiar atajos de ambas acciones, quitar alternativas y restaurar los valores originales. Las combinaciones se guardan localmente en UserDefaults; las que estén ocupadas se rechazan sin perder las anteriores. Se requiere Control, Opción o Comando con una tecla. La traducción de Apple es local pero requiere descargar previamente sus modelos. No se inserta automáticamente una traducción fallida; se conserva el original para copiarlo.

## Privacidad

- Grabación bajo demanda, duración máxima cinco minutos. El audio se conserva únicamente en memoria y se descarta al finalizar.
- El último texto solo vive en memoria. No hay historial persistente, telemetría propia, llamadas a APIs ni un servidor.
- El atajo está registrado con Carbon, no intercepta lo que escribes.
- Inserción mediante Cmd+V en el campo original validado por Accesibilidad. El transcript queda en el portapapeles. La confirmación de inserción requiere comprobar que el valor del editor cambió y contiene el texto; si el editor no permite verificarlo, se muestra el botón Copiar sin repetir el pegado automáticamente. Puedes desactivar inserción automática.
- Si cambia el campo, no se inserta el texto. Se excluyen los campos seguros identificables por macOS. No se envía ningún mensaje.
- La traducción nativa puede emitir métricas operativas de Apple sin contenido, según su documentación.

## Desarrollo

Requisitos: macOS 15+, Xcode/Command Line Tools, Swift 5.10+ y Rust (Cargo). Traducción directa en macOS 26+.

```sh
./Scripts/bootstrap.sh       # revisión fija, descarga solo tres archivos y comprueba SHA-256
swift test -c release
./Scripts/build-app.sh       # genera dist/Dikyo.app y firma ad hoc
open "dist/Dikyo.app"
```

Abre `Package.swift` en Xcode después del bootstrap. El identificador interno de la aplicación se conserva para mantener preferencias y permisos existentes durante el cambio de marca. La firma es ad hoc por defecto. Para las builds locales de desarrollo usa `SIGNING_IDENTITY=<identidad local de codesign> ./Scripts/build-app.sh` con una identidad Apple Development existente, a fin de conservar una identidad estable entre compilaciones. El cambio de firma puede requerir volver a conceder permisos. Si se distribuye a terceros, preparar firma Developer ID y notarización. No se publica ni se instala automáticamente al iniciar sesión.

### Componentes

- Recognizer: cola serial propia y puente C a TinyASR, empaqueta los resultados JSON.
- AudioCapture: AVAudioEngine, buffer protegido, conversión a PCM mono de 16 kHz.
- HotKey: atajo Carbon registrado de forma explícita.
- TextInsertion: destino y validación de foco; evita escribir en un campo distinto.
- DictationController: ciclo de vida del dictado y traducción local opcional.
- DictateView: interfaz SwiftUI de la barra de menú.

### Dependencias

- [TinyASR oficial](https://github.com/dkaraush/tinyasr), Apache 2.0, revisión c2e03f26442ab2e4b9e14c3919a85eede2f86d84.
- [Modelos oficiales de Telegram](https://huggingface.co/TelegramMessenger/TinyASR), revisión 0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239.
- Silero VAD incluido en los modelos oficiales, proyecto [Silero VAD](https://github.com/snakers4/silero-vad). Consultar licencias de dependencias al distribuir.
- [Apple Translation](https://developer.apple.com/documentation/translation/translationsession) opcional.

El motor, los modelos y los binarios generados están ignorados en Git; el bootstrap los restaura en una nueva máquina con los hashes fijados.

### Pruebas

```sh
swift test -c release
./Scripts/smoke-test.sh
```

Pruebas de texto, separación de párrafos y conversión de audio. Las pruebas de humo sintetizan audio de prueba local, transcriben español e inglés y comprueban que el silencio no genere texto. La autorización de micrófono y accesibilidad y la inserción en aplicaciones reales requieren revisión interactiva por el usuario.

### Roadmap

- macOS: cliente nativo Swift/SwiftUI, disponible en desarrollo.
- Windows y Linux: futura implementación de cliente y adaptadores de audio, atajos, pegado y traducción nativos. TinyASR es compartible entre plataformas; actualmente la traducción depende del framework de Apple.
