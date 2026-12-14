# Voz a MIDI

App móvil (iOS y Android) para convertir una grabación de voz —canto, tarareo, silbido o beatbox— en un archivo MIDI.

## Características planeadas

- Grabación **con o sin audífonos** (detección automática), con guía de tempo por clic, vibración y pulso visual.
- Clic por la bocina más alejada del micrófono, con calibración automática y borrado del clic antes de detectar notas.
- Captura sin el procesamiento de llamada del teléfono, para una voz limpia.
- Detección de notas con un editor estilo **Melodyne** (simplificado): burbujas con curva de afinación, Pin, Heal, notas fantasma.
- **Detección automática de escala** (con opción manual) y corrección tipo **autotune**.
- Cuantización con fuerza ajustable, cambio de tempo e instrumento, transposición.
- Exportación a MIDI estándar (modo limpio o expresivo con pitch bend).
- Todo en el teléfono, sin internet.

## Documentación

- [Documento de diseño — Fase 1](docs/diseno-fase-1.md)

## Estado

Fase 1 en pruebas. Cada cambio en `main` se compila en GitHub Actions y publica un APK de Android en [Releases](../../releases).

**Instalar en Android:** abre la última versión en *Releases* desde el teléfono, descarga el `.apk` y permite "instalar apps desconocidas".

### Pendiente respecto al diseño
- Elegir el micrófono más alejado de la bocina (hoy se usa el predeterminado).
- Mapa de pulsos tocando al ritmo en grabación libre (hoy: tempo estimado y ajuste de inicio).
- Guardar la calibración de bocina entre sesiones.
- Modo beatbox (fase 3).
- iOS: el código está listo, pero falta compilar y firmar en una Mac.

## Estructura

- `lib/core/` — procesamiento puro en Dart: WAV y filtros, detector de altura YIN, segmentación en notas, detector de escala (Temperley/Krumhansl), autotune y cuantización, escritor MIDI, sintetizador de previsualización, clic y su limpieza.
- `lib/services/` — grabación y reproducción (micrófono sin procesamiento de llamadas).
- `lib/state/` y `lib/ui/` — pantallas: preparar, grabar, editor tipo Melodyne.
- `test/` — pruebas con voz sintética.
