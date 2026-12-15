import 'package:material_ui/material_ui.dart';

const ink = Color(0xff252e36);
const violet = Color(0xff60209b);
const pink = Color(0xffed2268);
const gold = Color(0xffffae19);
const turquoise = Color(0xff0eabb2);

ThemeData kuraTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: violet).copyWith(
    primary: violet,
    secondary: const Color(0xffa91550),
    tertiary: const Color(0xff00696e),
    onSurface: ink,
    surface: Colors.white,
    secondaryContainer: Color.alphaBlend(
      pink.withValues(alpha: 0.12),
      Colors.white,
    ),
  );
  final base = ThemeData(colorScheme: scheme);
  return base.copyWith(
    scaffoldBackgroundColor: const Color(0xfffcf9fc),
    appBarTheme: const AppBarTheme(
      backgroundColor: Color(0xfffcf9fc),
      centerTitle: false,
      titleSpacing: 20,
    ),
    navigationBarTheme: const NavigationBarThemeData(
      backgroundColor: Colors.white,
      height: 72,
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
