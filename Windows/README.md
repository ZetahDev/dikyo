# Dikyo for Windows (preview)

Native WPF / C# application for Windows x64. The macOS application remains Swift.
Requires Windows 11 x64, [.NET 10 Desktop Runtime](https://dotnet.microsoft.com/download/dotnet/10.0), and, to build from source, .NET SDK 10, Rust MSVC and Visual Studio C++ build tools.

From the repository root, in PowerShell:

```powershell
rustup target add x86_64-pc-windows-msvc
./Windows/Bootstrap.ps1
dotnet run --project Windows/Dikyo.Windows -c Release
```

Bootstrap builds the pinned TinyASR Rust engine and downloads the official speech recognition, voice activity detection and punctuation models from TelegramMessenger/TinyASR. Each archive is SHA-256 verified before extraction. No external transcription service is used.

## Features

- Global, configurable dictation shortcut (default Ctrl + Alt + Space).
- Tray application, lightweight overlay, microphone selection, and start/stop sounds.
- Spanish, English, Portuguese, Italian transcription.
- Same-field text insertion using Unicode keyboard events, without using the clipboard. When the target cannot be verified, the text contains control characters or insertion is inconclusive, the overlay offers explicit Copy instead. No automatic Enter or repeat insertion. Some apps do not support Unicode keyboard input.
- Personal dictionary with optional 30-second, local correction suggestions after verified insertion. Corrections are saved only after confirmation.
- Audio and transcripts are held in memory; settings and manually approved vocabulary are saved locally.

Translation is not included in this preview; a verified offline Windows translation engine is still required.

## Tests

```powershell
dotnet run --project Windows/Dikyo.Windows.Tests -c Release
dotnet publish Windows/Dikyo.Windows -c Release -r win-x64 --self-contained false -o dist/windows-x64
```

CI runs the native engine on Windows with synthetic Spanish and English speech, silence, and tests dictionary and insertion-verification logic. CI does not exercise a physical microphone, system-wide UIA focus, or interactive target apps; these require a real Windows desktop. WAV fixtures were synthesized locally using macOS speech synthesis and contain only sample test phrases.

## Source map

- `Dikyo.Windows/MainWindow.xaml(.cs)`: settings, tray, recording and correction workflow.
- `Dikyo.Windows/OverlayWindow.xaml(.cs)`: bottom-center non-activating overlay.
- `Dikyo.Windows/NativeInput.cs`: global shortcut, safe focus check, clipboard-free insertion and scoped correction observation.
- `Dikyo.Windows/AudioCapture.cs`: NAudio microphone capture.
- `Dikyo.Windows/TinyRecognizer.cs`: native TinyASR API.
- `Dikyo.Windows/UserSettings.cs`: local settings and dictionary rules.
- `Bootstrap.ps1`: pinned native build and models.

Durante la grabación, **Esc** cancela el dictado y se libera al detenerlo. Por defecto se conserva un 15 % del volumen de salida multimedia anterior; puedes cambiarlo o desactivarlo en Configuración. Se restaura al terminar o cancelar, salvo que hayas ajustado el nivel manualmente. No se modifica el micrófono.

Si se interrumpe el micrófono o no llegan buffers durante tres segundos, se descarta la grabación, se libera Esc y se restaura el volumen sin esperar el límite de cinco minutos.

### Modo de activación

En Configuración elige **Pulsar para iniciar o finalizar** (predeterminado) o **Mantener pulsado para dictar**. En este último, pulsa la combinación registrada y suelta su tecla principal (por ejemplo, Espacio) para transcribir; soltar solo un modificador no termina la grabación. Esc cancela durante la grabación, los botones y el límite de cinco minutos siguen disponibles. Bloquear la sesión o suspender el equipo cancela la captura.

Windows entrega el mensaje de atajo global al pulsar, no al soltar; Dikyo comprueba únicamente el estado de la tecla principal registrada cada 30 ms mientras está pulsada, sin instalar un hook global ni registrar escritura. Una pulsación que ya terminó cuando se recibe el mensaje no inicia una grabación en el modo mantener pulsado. Pulsaciones muy rápidas entre dos comprobaciones pueden agruparse; la prueba de hardware real y de escritorio remoto queda pendiente.

### Control de micrófono

En Configuración, selecciona la entrada predeterminada del sistema o un micrófono explícito. La selección se guarda por su identificador de punto de conexión, no por su índice temporal. La lista se actualiza mientras la ventana es visible. Si un micrófono explícito se desconecta, reconéctalo o selecciona otro; no se utiliza automáticamente una entrada diferente. Las preferencias de versiones anteriores guardadas únicamente como índice se sustituyen de forma segura por el valor predeterminado del sistema.

**Probar micrófono** permite verificar el nivel RMS durante un máximo de 30 segundos, sin guardar ni transcribir audio, ni reproducirlo o cambiar ningún volumen. La prueba se detiene al cerrar o esconder la configuración. Detén la prueba para comenzar a dictar.

El pulido opcional ofrece texto sin cambios, limpieza ligera o un modelo descargado en Ollama con nube desactivada. No instala modelos. Si falla, conserva el original; revisa los resultados antes de enviarlos.

Edición por voz: selecciona texto en un editor compatible con UI Automation, pulsa Ctrl + Alt + E, dicta la instrucción y pulsa de nuevo. Revisa la propuesta del modelo local y confirma el reemplazo o copia. Si cambia la selección, se evita escribir; el resultado sigue disponible para copiar.

En Configuración → Pulido del dictado → Modelo local (Ollama) puedes activar el estilo por aplicación y guardar asignaciones. Usa el nombre de proceso, como `outlook.exe` o `code.exe`, sin rutas. Apps desconocidas y navegadores usan General. Solo se obtiene el nombre de proceso al iniciar un dictado con esta función activada; no se envía al modelo ni se consultan títulos de ventana.

Historial de texto opcional: desactivado de fábrica, retención 24 h / 7 d / 30 d, máximo 200 dictados y 1 MiB. El historial queda en LocalAppData del usuario; no se almacenan grabaciones, campos protegidos o no verificables ni patrones de credenciales. Para información privada mantenlo desactivado. Desactivarlo borra los registros.

### Diccionario portátil

Usa Importar / Exportar en Configuración para compartir un JSON local con macOS. Se conservan las reglas existentes y se omiten las coincidencias; un archivo inválido o superior a la capacidad no cambia el diccionario. Consulta el [formato v1 compartido](../README.md#diccionario-personal).

### Volume recovery

If Dikyo stops unexpectedly while output is reduced, its next launch offers restoration or keeping the current volume. Restoration only applies to the original endpoint if its current level still matches the recorded lowered level. The temporary local recovery record contains only endpoint identity and original/lowered levels; no recording or transcript is written. If the device is unavailable, the record stays pending for a future launch or explicit discard.
