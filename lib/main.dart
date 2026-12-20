import 'package:flutter/material.dart';
import 'core.dart';
import 'screens.dart';

const kBrand = Color(0xFF4F6BED);

ThemeData _theme(Brightness b) {
  final s = ColorScheme.fromSeed(seedColor: kBrand, brightness: b);
  return ThemeData(
    useMaterial3: true,
    colorScheme: s,
    scaffoldBackgroundColor: b == Brightness.dark ? const Color(0xFF0F1115) : const Color(0xFFF6F7FB),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: s.onSurface),
    ),
    inputDecorationTheme: InputDecorationTheme(border: OutlineInputBorder(borderRadius: BorderRadius.circular(14))),
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await store.init();
  runApp(const GitdropApp());
}

class GitdropApp extends StatelessWidget {
  const GitdropApp({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: store,
        builder: (c, _) => MaterialApp(
          title: 'Gitdrop',
          debugShowCheckedModeBanner: false,
          theme: _theme(Brightness.light),
          darkTheme: _theme(Brightness.dark),
          themeMode: store.themeMode,
          home: const Shell(),
        ),
      );
}
