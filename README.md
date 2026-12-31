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
4. Pulsa **Control + Opción + Espacio**, habla y vuelve a pulsarlo para transcribir. También puedes iniciar, detener o cancelar desde la aplicación. La barra flotante inferior informa la fase de grabación o procesamiento sin quitar el foco y permite cancelar o finalizar. Durante la escucha, también puedes pulsar **Esc** para descartar el dictado; la tecla recupera su funcionamiento habitual al detener la grabación. Los sonidos de inicio y fin se pueden desactivar. Dikyo reduce el volumen de la salida mientras graba y lo restaura al finalizar o cancelar. En Configuración → Audio puedes desactivar la reducción o ajustar el porcentaje del nivel original. Si el micrófono se interrumpe o deja de entregar audio, se descarta la grabación, se libera Esc y se restaura el volumen. Las salidas sin control de volumen compatible se dejan intactas; si cambias el volumen manualmente, se respeta ese cambio. Si Dikyo se cierra inesperadamente, al volver a abrirlo podrás restaurar el volumen anterior o conservar el actual. Solo restaura el mismo dispositivo cuando conserva el nivel reducido registrado. Un ajuste manual nunca se reemplaza.
5. Si el campo original sigue enfocado, se intenta insertar allí; de lo contrario, aparece una tarjeta inferior con el motivo y el botón Copiar texto. No se presiona Enter.

En Configuración → Atajos → **Modo de activación**, el modo por defecto sigue siendo pulsar para iniciar y volver a pulsar para finalizar. Elige **Mantener pulsado para dictar** para iniciar al pulsar la combinación y finalizar al soltar su tecla principal (por ejemplo, Espacio); soltar solo Control, Opción o Shift no finaliza. Se aplica a dictado y traducción. Si sueltas la tecla antes de que el micrófono esté listo, se cancela esa solicitud. Esc, el botón de finalizar/cancelar y el límite de duración siguen funcionando; un bloqueo o suspensión cancela la captura.

Selecciona español, inglés, portugués o italiano como idioma de origen. El atajo normal siempre dicta en ese idioma. Con macOS 26 o superior, **Control + Opción + Shift + Espacio** comienza o termina una traducción al idioma elegido en Traducir a (inglés por defecto si hablas español). Prepara las lenguas de traducción una vez mediante el botón correspondiente. En el engranaje de Configuración puedes añadir o cambiar atajos de ambas acciones, quitar alternativas y restaurar los valores originales. Las combinaciones se guardan localmente en UserDefaults; las que estén ocupadas se rechazan sin perder las anteriores. Se requiere Control, Opción o Comando con una tecla. La traducción de Apple es local pero requiere descargar previamente sus modelos. No se inserta automáticamente una traducción fallida; se conserva el original para copiarlo.

## Diccionario personal

Desde Configuración → Diccionario puedes añadir términos como TinyASR, XState o Typeless, indicando opcionalmente cómo los reconoce mal el modelo. Dikyo usa los términos guardados como contexto de TinyASR y aplica las correcciones aprobadas respetando los límites de las palabras.

Los botones **Importar** y **Exportar** permiten trasladar el diccionario personal entre macOS y Windows mediante un archivo JSON local. La importación conserva las entradas existentes, omite sus alias repetidos y muestra cuántos se añadieron; nunca sustituye una palabra ya guardada. Si el archivo es inválido o excede la capacidad, no se modifica el diccionario. No hay sincronización automática ni se guarda audio, historial, preferencias o correcciones sin aceptar.

Formato compartido (UTF-8):

```json
{"format":"dikyo.dictionary","version":1,"entries":[{"spokenForm":"Tini A SR","spelling":"TinyASR"}]}
```

La versión 1 admite hasta 500 reglas y 1 MiB por archivo. Cada término o alias tiene hasta 64 caracteres visibles y 256 unidades UTF-16, contiene al menos una letra, número o guion bajo, y no puede contener controles ni saltos de línea. Se normaliza a NFC; los alias duplicados dentro del archivo se rechazan, ignorando mayúsculas/minúsculas mediante el mapa simple de Unicode 16.0.0 (fijado e idéntico en ambas plataformas) sin quitar acentos. El mapa se genera a partir del [UCD oficial](https://www.unicode.org/Public/16.0.0/ucd/UnicodeData.txt), bajo [Unicode License V3](Resources/Unicode-LICENSE.txt); no requiere descargas ni servicios al compilar o usar Dikyo. Las entradas importadas son manuales: no se transportan los identificadores ni el origen aprendido. Los archivos de exportación contienen únicamente las reglas indicadas; compártelos solo si quieres compartir tus términos.


Opcionalmente activa **Sugerir correcciones después de dictar** y elige 15 o 30 segundos. La observación solo comienza tras un pegado comprobado en el mismo campo de texto. Si cambias de campo, editas el texto anterior o posterior al dictado, o comienzas otro dictado, deja de observar. Los textos completos y las sugerencias pendientes no se conservan en disco; solo las reglas que guardas explícitamente se almacenan en las preferencias locales. El aprendizaje está desactivado por defecto y nunca se usa para grabar pulsaciones, entrenar modelos de terceros o guardar contraseñas. Se excluyen las traducciones y los campos protegidos. No hay descarga adicional.

## Privacidad

- Grabación bajo demanda, duración máxima cinco minutos. El audio se conserva únicamente en memoria y se descarta al finalizar.
- El último texto solo vive en memoria por defecto. El historial local puede activarse voluntariamente; no hay telemetría propia ni llamadas a servicios externos; el pulido Ollama opcional usa su API local. Para recuperar el volumen tras un cierre inesperado solo se guarda temporalmente el identificador del dispositivo, el control de volumen y sus niveles original y reducido.
- El atajo está registrado con Carbon; durante una pulsación comprueba exclusivamente el estado de la tecla principal de ese atajo y deja de hacerlo al soltarla. No instala un monitor global de teclado ni registra lo que escribes.
- Inserción mediante Cmd+V en el campo original validado por Accesibilidad. Para el pegado automático, Dikyo conserva los formatos existentes del portapapeles en RAM, utiliza texto marcado como transitorio, y restaura el contenido anterior al terminar, siempre que no hayas copiado algo nuevo durante el proceso. Si no puede respaldar el contenido de forma segura (por ejemplo, archivos prometidos, datos protegidos o más de 64 MiB), ofrece el botón Copiar sin sobrescribirlo. Solo el botón Copiar deja el dictado en el portapapeles intencionalmente. Algunos gestores de historial que no respetan las marcas transitorias pueden registrar el cambio temporal. La confirmación de inserción requiere comprobar que el valor del editor cambió y contiene el texto; si el editor no permite verificarlo, se muestra el botón Copiar sin repetir el pegado automáticamente. Puedes desactivar inserción automática.
- Si cambia el campo, no se inserta el texto. Se excluyen los campos seguros identificables por macOS. No se envía ningún mensaje.
- La traducción nativa puede emitir métricas operativas de Apple sin contenido, según su documentación.

## Desarrollo

Requisitos: macOS 15+, Xcode/Command Line Tools, Swift 5.10+ y Rust (Cargo). Traducción directa en macOS 26+.

```sh
git clone https://github.com/ZetahDev/dikyo.git
cd dikyo
./Scripts/bootstrap.sh       # descarga y verifica TinyASR y los tres modelos; compila el motor local
swift test -c release
./Scripts/build-app.sh       # genera dist/Dikyo.app y firma ad hoc
open "dist/Dikyo.app"
```

### ¿Qué se descarga al instalar?

El comando `./Scripts/bootstrap.sh` obtiene el código fuente oficial de TinyASR desde GitHub, fijado a una revisión concreta, y compila la biblioteca Rust localmente. Después descarga únicamente tres archivos comprimidos de la organización verificada [TelegramMessenger en Hugging Face](https://huggingface.co/TelegramMessenger/TinyASR/tree/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models):

| Archivo | Finalidad | Descarga aproximada |
|---|---|---:|
| `en-es-it-pt.tzf.gz` | Reconocimiento de voz (español, inglés, italiano y portugués) | 32,2 MB |
| `silero_vad.onnx.gz` | Detectar voz y distinguirla del silencio | 1,9 MB |
| `tinypar.tpar.gz` | Organizar textos largos en párrafos | 0,7 MB |
| **Total de modelos** | | **34,9 MB** |

Se comprueba el SHA-256 de cada archivo antes de descomprimirlo. Los modelos se almacenan en `.assets/`, se reutilizan en compilaciones posteriores y no se descargan de nuevo mientras su hash coincida. No se descargan todos los idiomas ni los checkpoints de entrenamiento grandes. No se solicita una cuenta de Hugging Face ni claves de API.

Internet es necesario para la descarga inicial, no para el dictado. El audio del micrófono se procesa en el equipo. Si eliges traducir, el botón **Preparar idiomas sin conexión** solicita una descarga adicional del sistema de traducción de Apple; es opcional, distinta de los modelos TinyASR y su tamaño depende de los idiomas. La instalación no activa el micrófono, no cambia permisos del sistema ni habilita inicio automático.

`./Scripts/build-app.sh` llama al bootstrap por sí mismo, así que para compilar la app sin ejecutar las pruebas por separado basta con ese comando y después abrir `dist/Dikyo.app`.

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

Pruebas de texto, separación de párrafos, conversión de audio, límites de observación y reglas del diccionario. Las pruebas de humo sintetizan audio de prueba local, transcriben español e inglés y comprueban que el silencio no genere texto. La autorización de micrófono y accesibilidad y la inserción en aplicaciones reales requieren revisión interactiva por el usuario.

### Roadmap

- macOS: cliente nativo Swift/SwiftUI, disponible en desarrollo.
- Windows (**preview**): cliente nativo C#/.NET (WPF) para x64, con TinyASR, dictado local, atajo configurable, micrófono, overlay, diccionario e inserción sin portapapeles. [Guía de desarrollo y pruebas](Windows/README.md). La traducción local y la revisión interactiva en Windows quedan pendientes.
- Linux (planificado): cliente nativo y adaptadores correspondientes. No se requiere fusionar el código de las interfaces de cada plataforma.

El objetivo es un mismo producto y repositorio, con paquetes de instalación separados para cada sistema operativo. macOS es el cliente de uso diario; Windows está en fase de validación.

### Control de micrófono

En macOS, abre Configuración → Audio. Selecciona la entrada del sistema (se resuelve al iniciar cada dictado) o un dispositivo específico, que se recuerda por su identificador estable. Si se desconecta, Dikyo conserva la selección y solicita que lo reconectes o elijas otro, sin cambiar automáticamente a otro micrófono.

**Probar micrófono** muestra el nivel RMS de la entrada durante un máximo de 30 segundos. Esta prueba se inicia exclusivamente con el botón, no guarda, transcribe ni reproduce audio, y no cambia el volumen del micrófono ni del sistema. Se detiene al cerrar o salir de la configuración o comenzar un dictado. Si la ventana de permiso del sistema interrumpe la prueba, vuelve a pulsar Probar después de concederlo. La lista de entradas se actualiza periódicamente cuando la configuración está visible.

### Pulido opcional del texto

En Configuración → Redacción, elige sin cambios (valor inicial), limpieza ligera sin modelo o pulido mediante Ollama instalado en el equipo. La limpieza ligera es conservadora: solo elimina muletillas iniciales reconocibles. El modo Ollama requiere que su API local indique explícitamente que la nube está desactivada (consulta la [configuración sin nube](https://docs.ollama.com/faq#how-do-i-disable-ollamas-cloud-features)). Dikyo utiliza únicamente `127.0.0.1:11434`, verifica los modelos descargados y excluye los remotos; no instala Ollama, no descarga modelos, no utiliza credenciales ni envía audio. Si el modelo no está disponible, cambia números o devuelve un resultado inválido, conserva el dictado original. Una IA puede interpretar mal otros términos: revisa el texto antes de enviarlo. La traducción explícita no se pule automáticamente.

### Editar una selección por voz

Prepara un modelo local sin nube en Configuración → Redacción. Selecciona un fragmento editable y pulsa **Control + Opción + E** (macOS) o **Ctrl + Alt + E** (Windows). Ambos atajos pueden modificarse. Dicta una instrucción, por ejemplo «resume este texto» o «tradúcelo al inglés», y vuelve a pulsar el atajo. Solo se lee la selección explícita, no el resto del documento. Comprueba la vista previa y elige Reemplazar selección, Copiar o Cerrar. El reemplazo se intenta solo si el foco y la selección original permanecen verificables; en editores que no exponen una selección editable, no se adivina el destino. No se modifica texto hasta que se confirme el reemplazo y nunca se envían mensajes automáticamente. El modelo puede equivocarse, por eso siempre se presenta una vista previa.

El modelo local también permite elegir **Adaptar el estilo a la aplicación activa** (desactivado inicialmente). El contexto se toma una sola vez, al iniciar un dictado normal: chat personal, chat de trabajo, correo, desarrollo o general. En Configuración → Redacción se pueden guardar y eliminar asignaciones explícitas por identificador de aplicación (macOS, por ejemplo `com.apple.mail`) o nombre de proceso (Windows, por ejemplo `outlook.exe`). Elegir General anula una asignación automática. Los navegadores y aplicaciones desconocidas son General salvo asignación explícita; no se detectan páginas web. Los identificadores personalizados se guardan solo en preferencias locales. Al modelo se envía únicamente el dictado y una instrucción fija de estilo, sin nombres de apps, títulos, documentos ni texto circundante. La configuración no afecta la limpieza ligera ni las traducciones.

### Historial local (opcional)

En Configuración → Historial se puede activar el almacenamiento de texto local, buscar dictados, copiarlos explícitamente o eliminarlos individualmente o todos. Está desactivado de fábrica; desactivarlo borra los registros. Solo una instancia gráfica por perfil puede acceder al historial. Conservación: 24 horas, 7 días (predeterminado) o 30 días; tope 200 entradas y 1 MiB. Se depura al iniciar, durante la ejecución y al guardar. Nunca se guardan grabaciones ni se sincroniza el historial. macOS guarda el archivo en Application Support de Dikyo con permisos de usuario; Windows en LocalAppData de Dikyo dentro del perfil del usuario. No es un almacén de contraseñas ni un historial cifrado independiente del sistema operativo.

Solo se guardan reconocimientos completados desde un editor verificable no protegido que sigue activo; no se almacenan cancelaciones, errores de reconocimiento ni traducciones fallidas. Se omiten patrones de credenciales conocidos, pero no existe un detector infalible de secretos. Desactiva el historial cuando dictes información privada, aunque el campo parezca normal.
