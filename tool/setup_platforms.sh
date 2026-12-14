#!/usr/bin/env bash
# Genera las carpetas android/ e ios/ con "flutter create" y agrega los
# permisos de micrófono. Se ejecuta en GitHub Actions antes de compilar.
set -euo pipefail
cd "$(dirname "$0")/.."

flutter create --platforms=android,ios --org com.vozamidi --project-name voz_a_midi .
rm -f test/widget_test.dart

python3 - <<'PY'
import re, pathlib

# Android: permiso de micrófono y nombre visible.
m = pathlib.Path("android/app/src/main/AndroidManifest.xml")
s = m.read_text()
if "RECORD_AUDIO" not in s:
    s = s.replace("<application",
        '<uses-permission android:name="android.permission.RECORD_AUDIO"/>\n'
        '    <uses-permission android:name="android.permission.MODIFY_AUDIO_SETTINGS"/>\n'
        '    <uses-permission android:name="android.permission.VIBRATE"/>\n'
        '    <application', 1)
s = re.sub(r'android:label="[^"]*"', 'android:label="Voz a MIDI"', s, count=1)
m.write_text(s)

# Android: minSdk 24 (lo piden los plugins de audio).
for name in ["android/app/build.gradle.kts", "android/app/build.gradle"]:
    p = pathlib.Path(name)
    if p.exists():
        g = p.read_text()
        g = re.sub(r"minSdk\s*=\s*flutter\.minSdkVersion", "minSdk = 24", g)
        g = re.sub(r"minSdkVersion\s+flutter\.minSdkVersion", "minSdkVersion 24", g)
        p.write_text(g)

# iOS: texto del permiso de micrófono.
p = pathlib.Path("ios/Runner/Info.plist")
s = p.read_text()
if "NSMicrophoneUsageDescription" not in s:
    s = s.replace("<dict>",
        "<dict>\n\t<key>NSMicrophoneUsageDescription</key>\n"
        "\t<string>Voz a MIDI usa el micrófono para grabar tu voz y convertirla en notas.</string>", 1)
    s = s.replace("<string>Voz A Midi</string>", "<string>Voz a MIDI</string>")
    p.write_text(s)
print("Plataformas listas")
PY
