import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ui/setup_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Vertical fijo: así la bocina izquierda/derecha no cambia al girar.
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  runApp(const VozAMidiApp());
}

class VozAMidiApp extends StatelessWidget {
  const VozAMidiApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Voz a MIDI',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF3CC8B4),
          secondary: const Color(0xFFF2B33D),
          brightness: Brightness.dark,
        ),
        scaffoldBackgroundColor: const Color(0xFF0F1115),
      ),
      home: const SetupScreen(),
    );
  }
}
