import 'package:material_ui/material_ui.dart';

const ink = Color(0xff29343d);
const slate = Color(0xff3b5266);
const paper = Color(0xfff5f3ef);
const sand = Color(0xffe8dfd1);
const bronze = Color(0xff805729);

ThemeData kuraTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: slate).copyWith(
    primary: slate,
    secondary: bronze,
    onSurface: ink,
    surface: Colors.white,
    secondaryContainer: const Color(0xffe1e8ec),
    onSecondaryContainer: ink,
  );
  final base = ThemeData(colorScheme: scheme);
  return base.copyWith(
    scaffoldBackgroundColor: paper,
    appBarTheme: const AppBarTheme(
      backgroundColor: paper,
      centerTitle: false,
      titleSpacing: 20,
    ),
    navigationBarTheme: const NavigationBarThemeData(
      backgroundColor: Colors.white,
      height: 72,
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: slate,
      minLeadingWidth: 24,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    textTheme: base.textTheme.copyWith(
      headlineMedium: base.textTheme.headlineMedium!.copyWith(
        fontSize: 28,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.8,
        color: ink,
      ),
      titleLarge: base.textTheme.titleLarge!.copyWith(
        fontSize: 20,
        fontWeight: FontWeight.bold,
        color: ink,
      ),
    ),
  );
}
