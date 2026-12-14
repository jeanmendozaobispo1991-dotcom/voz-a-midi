import '../core/click.dart';
import '../core/models.dart';
import '../services/audio_service.dart';

enum HeadphoneMode { auto, con, sin }

enum ClickSide { auto, izquierda, derecha }

/// Ajustes de grabación (se mantienen mientras la app está abierta).
class RecordSettings {
  VoiceMode mode = VoiceMode.canto;
  double bpm = 100;
  int beatsPerBar = 4;
  int countInBars = 1;
  bool guided = true;
  bool clickOn = true;
  bool vibrationOn = true;
  bool visualOn = true;
  double clickVolume = 0.5;

  HeadphoneMode headphoneMode = HeadphoneMode.auto;
  HeadphoneKind detected = HeadphoneKind.ninguno;

  ClickSide clickSide = ClickSide.auto;
  ClickChannel? calibratedChannel;

  /// Retraso medido de los audífonos Bluetooth (s).
  double bluetoothLatency = 0;

  bool get headphones =>
      headphoneMode == HeadphoneMode.con ||
      (headphoneMode == HeadphoneMode.auto &&
          detected != HeadphoneKind.ninguno);

  bool get bluetooth =>
      headphones && detected == HeadphoneKind.bluetooth;

  ClickChannel get channel {
    if (headphones) return ClickChannel.ambos;
    return switch (clickSide) {
      ClickSide.izquierda => ClickChannel.izquierda,
      ClickSide.derecha => ClickChannel.derecha,
      ClickSide.auto => calibratedChannel ?? ClickChannel.derecha,
    };
  }

  /// Hay que calibrar la bocina antes de grabar con clic sin audífonos.
  bool get needsCalibration =>
      guided &&
      clickOn &&
      !headphones &&
      clickSide == ClickSide.auto &&
      calibratedChannel == null;

  double get clickFreq => clickFreqFor(headphones: headphones);

  /// Sin audífonos el clic se oye bajito; con audífonos, normal.
  double get effectiveClickVolume => headphones ? 0.7 : clickVolume * 0.6;
}

final settings = RecordSettings();
