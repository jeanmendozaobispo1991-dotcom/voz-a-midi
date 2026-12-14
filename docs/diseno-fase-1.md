# Documento de diseño — Voz a MIDI (Fase 1)

App móvil (iOS y Android) que convierte una grabación de voz —canto, tarareo, silbido o beatbox— en un archivo MIDI, con un editor de notas estilo Melodyne (simplificado), detección automática de escala y corrección tipo autotune.

---

## 1. Flujo general

```
Preparar → Calibrar → Grabar → Limpiar audio → Detectar notas → Detectar escala
        → Autotune / cuantizar → Editar → Escuchar → Exportar .mid
```

| Paso | Qué ve el usuario | Qué hace la app |
|---|---|---|
| Preparar | Modo, tempo, compás, guía | Configura sesión de audio |
| Calibrar | Prueba de nivel (5 s) y de bocina (2 s) | Ajusta ganancia, elige bocina y micrófono |
| Grabar | Cuenta previa, pulso visual, vibración, clic | Graba audio crudo a 48 kHz / 32 bits float |
| Limpiar | — | Filtro paso alto, borrado del clic |
| Detectar notas | Burbujas con curva de afinación | Altura por cuadro + segmentación |
| Detectar escala | "Sol mayor – 87 %" + 2 alternativas | Perfil de notas vs. 24 tonalidades |
| Autotune | Controles de fuerza y naturalidad | Ajusta burbujas a la escala y a la cuadrícula |
| Editar | Piano roll tipo Melodyne | Pin, Heal, cortar, mover, notas fantasma |
| Exportar | Compartir / guardar | Archivo MIDI estándar (SMF tipo 1) |

---

## 2. Modos de grabación

| Modo | Uso | Salida MIDI |
|---|---|---|
| Canto | Melodía cantada | Notas melódicas |
| Tarareo | "Mmm", "na-na" | Notas melódicas |
| Silbido | Silbido | Notas melódicas (rango agudo) |
| Beatbox | Bombo, caja, hi-hat con la boca | Batería en canal 10 (bombo 36, caja 38, hi-hat 42) |

Solo se detecta **una nota a la vez** (la voz es monofónica).

---

## 3. Captura del sonido

Objetivo: que la voz llegue lo más limpia y sin procesar posible.

### 3.1 Sesión de audio sin procesamiento de llamada
- **iOS:** `AVAudioSession` categoría `.playAndRecord`, modo `.measurement` (desactiva control automático de ganancia, supresión de ruido y ecualización de voz).
- **Android:** `AudioSource.UNPROCESSED` si `AudioManager.getProperty(PROPERTY_SUPPORT_AUDIO_SOURCE_UNPROCESSED)` es verdadero; si no, `VOICE_RECOGNITION`.
- **No** se usa la cancelación de eco del sistema: está hecha para voz hablada y deforma afinación y ataques.

### 3.2 Formato
- 48 000 Hz, 32 bits float, mono.
- Ganancia digital posterior (normalización) sin pérdida gracias al formato float.

### 3.3 Prueba de nivel (5 s)
- El usuario canta su parte más fuerte.
- Medidor: bajo / bien (verde) / saturado (rojo).
- Sugerencias: acercarse o alejarse. Si el sistema permite ajustar ganancia de entrada (`isInputGainSettable` en iOS), se ajusta.

### 3.4 Selección de micrófono
- Se elige el micrófono integrado más alejado de la bocina del clic (iOS: `setPreferredDataSource`; Android: `setPreferredDevice`).
- Si hay micrófono externo (USB-C, Lightning, solapa), se usa ese.

### 3.5 Guía en pantalla
- Distancia: 15–30 cm de la boca.
- Teléfono apoyado en superficie firme.
- No tapar el micrófono.
- Aviso si el ruido de fondo medido en la cuenta previa es alto.

### 3.6 Limpieza mínima
- Filtro paso alto a ~60 Hz (golpes, viento, aire acondicionado). Nada más.

---

## 4. Tempo y guía

### 4.1 Grabación con guía (por defecto)
- **Tempo:** número, +/– o tap tempo.
- **Compás:** 4/4, 3/4, 6/8.
- **Cuenta previa:** 1 o 2 compases (también sirve para medir el ruido de la sala).
- **Guías combinables:** clic sonoro (acento en el tiempo 1), pulso visual, vibración háptica.

### 4.2 Grabación libre
- Sin guía. Después la app estima el tempo a partir de los ataques de nota.
- Si se equivoca, el usuario toca la pantalla al ritmo escuchando su grabación para crear el **mapa de pulsos**.

### 4.3 Después de grabar
- Cuadrícula de compases en el editor.
- Cuantización: negra, corchea, semicorchea, tresillo; fuerza 0–100 %.
- Cambio de tempo posterior: el MIDI se reescala; la voz de referencia se estira en tiempo sin cambiar de tono.
- El `.mid` incluye tempo y compás.

---

## 5. Con y sin audífonos

La app detecta si hay audífonos conectados (cable o Bluetooth) y elige el modo; el usuario puede cambiarlo a mano.

| | Sin audífonos (por defecto si no hay) | Con audífonos |
|---|---|---|
| Clic | Suave, agudo (~4 kHz), corto (pocos ms), por la bocina más lejana | Normal, ambos oídos |
| Vibración | Activada | Opcional |
| Calibración de bocina | Automática | No |
| Limpieza del clic | Filtro + borrado por tiempo | No |
| Beatbox | Solo vibración y luz (o clic muy bajo) | Clic normal |

### 5.1 Calibración automática de bocina (sin audífonos)
1. Clic de prueba por el canal izquierdo → medir nivel en el micrófono.
2. Clic de prueba por el canal derecho → medir nivel.
3. Usar el canal que llega más bajo. Se guarda por dispositivo.
- Opción manual: Automático / Izquierda / Derecha.
- Se corrige el canal según la orientación del teléfono (en horizontal el sistema intercambia izquierda/derecha).

### 5.2 Protección contra el clic (sin audífonos)
1. Clic por la bocina más lejana.
2. Micrófono más alejado de esa bocina.
3. Filtro en la banda del clic (la voz cantada queda por debajo de ~1 kHz de fundamental).
4. Borrado en los instantes exactos de cada clic (la app conoce su posición).
5. Eventos que empiezan justo en un clic y duran muy poco se descartan.

> En beatbox el hi-hat de boca comparte banda con el clic, así que no se usa el filtro: solo vibración/luz o clic muy bajo con borrado por tiempo.

### 5.3 Audífonos Bluetooth
- Latencia de 100–300 ms. Prueba de compensación: suena un clic, el usuario toca al oírlo ~8 veces, se calcula el promedio y se compensa al alinear notas.

---

## 6. Detección de notas (estilo Melodyne simplificado)

### 6.1 Altura
- **Modelo:** Basic Pitch (Spotify, código abierto) en TFLite / Core ML, en el dispositivo y sin internet. Alternativa ligera: YIN / pYIN.
- Resolución: ~100 cuadros por segundo; altura en centésimas de semitono + confianza.

### 6.2 Segmentación en notas
Inspirada en lo que cuentan otros desarrolladores:
- **Puntaje de estabilidad** por cuadro (qué tan firme se sostiene la altura), como describe Nada.
- **Memoria de nota (histéresis):** una vez en una nota, se queda ahí hasta que el cambio sea grande y sostenido. Así el vibrato y los temblores no la parten.
- **Modo Voz** (idea de Bones MIDI): sostiene la nota a través de la deriva de afinación y distingue cambios de nota intencionales de vibrato, respiración y consonantes.
- **Notas repetidas:** se separan cuando hay una caída de volumen suficiente entre ellas.

### 6.3 Corrección de afinación global
Antes de detectar la escala se mide el desvío promedio de toda la toma respecto a La = 440 Hz y se compensa (idea de la corrección de desafinación de Essentia).

---

## 7. Sensibilidad de detección

### 7.1 Control principal "Detalle" (Menos ↔ Más)
Recalcula las burbujas en vivo. Las notas fijadas con **Pin** no cambian.

Mueve internamente:
1. Volumen mínimo (umbral de ruido).
2. Confianza de altura mínima.
3. Duración mínima de nota.
4. Memoria de nota (cuánto y cuánto tiempo hay que alejarse para cambiar).
5. Separación de notas repetidas.

### 7.2 Calibración automática del ruido
Durante la cuenta previa se mide el ruido de la sala y se fija el volumen mínimo.

### 7.3 Ajustes iniciales por modo
| Modo | Ajuste |
|---|---|
| Canto | Memoria de nota alta |
| Tarareo | Volumen mínimo bajo |
| Silbido | Confianza alta, rango agudo |
| Beatbox | Solo sensibilidad de ataques |

### 7.4 Notas fantasma
Candidatas justo debajo del umbral aparecen como burbujas transparentes; doble toque las vuelve notas reales (idea tomada de la vista de energía de Melodyne).

### 7.5 Panel avanzado
Muestra los cinco ajustes por separado.

---

## 8. Detección de escala

Diferencial frente a la competencia: Bones MIDI y Nada no detectan la escala automáticamente (el usuario la elige).

### 8.1 Método
1. Corrección de afinación global (6.3).
2. Histograma de las 12 notas (sin octava) **a partir de las burbujas detectadas**, ponderado por duración (y opcionalmente volumen).
3. Correlación con perfiles de las 24 tonalidades mayores y menores. Perfil por defecto: **Temperley** (funciona bien con melodías); Krumhansl como alternativa.
4. Resultado con confianza: "Sol mayor – 87 %" + dos alternativas.

### 8.2 Reglas
- **Por defecto:** detección automática.
- **Siempre** se puede cambiar a mano (selector de tónica y escala).
- Grabaciones cortas (< ~8 notas) o confianza baja → la app pide confirmar.
- Mayor y su relativa menor comparten notas: para el autotune da igual; solo cambia el nombre mostrado.
- Fase 1: mayor y menor. Más adelante: pentatónicas y modos.

---

## 9. Autotune y cuantización

- Cada burbuja se mueve a la nota de la escala más cercana.
- **Fuerza** (0–100 %): cuánto se corrige.
- **Naturalidad**: conserva o aplana deslizamientos y vibrato dentro de la nota.
- Las burbujas corregidas cambian de color.
- Cuantización temporal con fuerza independiente (sección 4.3).

---

## 10. Editor (piano roll)

- Burbujas: largo = duración, grosor = volumen, línea interna = curva de afinación real.
- Onda de la grabación original debajo.
- Acciones: mover (altura/tiempo), alargar, cortar, unir (**Heal**), fijar (**Pin**), borrar, agregar, deshacer.
- Transponer por semitono u octava.
- Beatbox: cuadrícula de batería (filas bombo / caja / hi-hat).

---

## 11. Escuchar

- Reproducción del MIDI con instrumentos: piano, sintetizador, bajo, batería (SoundFont).
- Voz original de fondo opcional para comparar.
- Elección de tempo e instrumento antes de exportar.

---

## 12. Exportar

- Archivo MIDI estándar con tempo y compás.
- **Modo limpio:** notas fijas.
- **Modo expresivo:** además la curva de afinación como *pitch bend*.
- Compartir con la hoja nativa (GarageBand, FL Studio Mobile, Ableton, etc.).

---

## 13. Tecnología propuesta

| Parte | Opción |
|---|---|
| App | Flutter (una base de código para iOS y Android) |
| Audio de baja latencia | Código nativo (Swift / Kotlin o C++ con Oboe) vía canales de plataforma |
| Altura | Basic Pitch (TFLite / Core ML); respaldo YIN/pYIN |
| Escala | Implementación propia (perfiles Temperley / Krumhansl) |
| Síntesis para escuchar | SoundFont (sf2) |
| MIDI | Escritor SMF propio o paquete `dart_midi` |

Todo el procesamiento ocurre en el teléfono, sin internet.

---

## 14. Fases

1. **Fase 1:** grabar (con/sin audífonos), detectar notas, detectar escala, autotune, editor básico, escuchar, exportar.
2. **Fase 2:** editor completo (notas fantasma, panel avanzado, modo expresivo, instrumentos extra).
3. **Fase 3:** modo beatbox con calibración de sonidos (el usuario repite bombo, caja y hi-hat 3 veces).

---

## 15. Referencias consultadas

- Essentia (UPF) — algoritmo `Key` / `KeyExtractor`, perfiles y corrección de desafinación: https://essentia.upf.edu/reference/std_KeyExtractor.html
- Mixed In Key — historia del algoritmo (zplane tONaRT + algoritmo propio patentado): https://en.wikipedia.org/wiki/Mixed_In_Key
- Antares Auto-Key Mobile — usa el detector de altura de Auto-Tune: https://gearnews.com/?p=105716
- Bones MIDI (antes MemoToMIDI) — manual: modos Voz/Mono/Poly, Pin y Heal, mapa de pulsos: https://bonesmidi.com/manual
- Nada — explicación de sus creadores sobre estabilidad de altura: https://www.producthunt.com/products/nada-2
- Peter Neubäcker (Melodyne), entrevista en Sound On Sound: https://www.soundonsound.com/people/peter-neubacker-melodyne-celemony-next-decade
- Memody — voz a MIDI con piano roll y calibración de voz: https://play.google.com/store/apps/details?id=com.memody.app
