import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../appearance/appearance_controller.dart';
import '../appearance/appearance_settings.dart';
import '../appearance/appearance_theme.dart';
import '../ui/screens/home_screen.dart';

const desktopAppearanceDefaults = AppearanceSettings(
  accentRgb: 0x8ea2ff,
  coverRadius: 14,
);

final class CleverMusicPlayerApp extends StatelessWidget {
  const CleverMusicPlayerApp({super.key, this.appearance});
  final AppearanceController? appearance;

  @override
  Widget build(BuildContext context) {
    final controller = appearance;
    final home = HomeScreen(appearance: controller);
    if (controller == null) {
      return _buildApp(context, desktopAppearanceDefaults, home);
    }
    return ListenableBuilder(
      listenable: controller,
      child: home,
      builder: (context, child) => _buildApp(context, controller.value, child!),
    );
  }

  Widget _buildApp(
      BuildContext context, AppearanceSettings settings, Widget home) {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ??
        WidgetsBinding.instance.platformDispatcher.accessibilityFeatures
            .disableAnimations;
    return MaterialApp(
      title: 'Умный музыкальный плеер',
      debugShowCheckedModeBanner: false,
      themeMode: appearanceThemeMode(settings.mode),
      themeAnimationDuration:
          reduceMotion ? Duration.zero : appearanceDuration(settings.motion),
      scrollBehavior: const _DesktopScrollBehavior(),
      theme: _createTheme(settings, Brightness.light),
      darkTheme: _createTheme(settings, Brightness.dark),
      home: home,
    );
  }

  static ThemeData createDarkTheme({String? fontFamily}) =>
      _createTheme(desktopAppearanceDefaults, Brightness.dark,
          fontFamily: fontFamily);

  static ThemeData _createTheme(
      AppearanceSettings settings, Brightness brightness,
      {String? fontFamily}) {
    final hasOriginalAccent =
        settings.accentRgb == desktopAppearanceDefaults.accentRgb;
    final accent = Color(0xff000000 | settings.accentRgb);
    final seededScheme = ColorScheme.fromSeed(
      seedColor: hasOriginalAccent ? const Color(0xff7c5cff) : accent,
      brightness: brightness,
    );
    final colorScheme = brightness == Brightness.dark
        ? seededScheme.copyWith(
            primary: hasOriginalAccent ? accent : null,
            onPrimary: hasOriginalAccent ? const Color(0xff111735) : null,
            secondary: hasOriginalAccent ? const Color(0xffff7ab6) : null,
            onSecondary: hasOriginalAccent ? const Color(0xff32101f) : null,
            tertiary: hasOriginalAccent ? const Color(0xff73d4ff) : null,
            onTertiary: hasOriginalAccent ? const Color(0xff071d28) : null,
            surface: const Color(0xff101116),
            onSurface: const Color(0xfff3f0f7),
            surfaceContainerLowest: const Color(0xff0b0c10),
            surfaceContainerLow: const Color(0xff161821),
            surfaceContainer: const Color(0xff1d202a),
            surfaceContainerHigh: const Color(0xff252936),
            surfaceContainerHighest: const Color(0xff303543),
            outlineVariant: const Color(0xff444a5f),
          )
        : seededScheme;
    final roundedRectangle = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
    );

    return ThemeData(
      fontFamily: fontFamily,
      colorScheme: colorScheme,
      extensions: [
        AppearanceTokens.fromSettings(settings, colorScheme.onSurfaceVariant),
      ],
      scaffoldBackgroundColor: colorScheme.surfaceContainerLowest,
      useMaterial3: true,
      appBarTheme: AppBarTheme(
        backgroundColor: colorScheme.surfaceContainerLowest,
        foregroundColor: colorScheme.onSurface,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: colorScheme.onSurface,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
      ),
      cardTheme: CardThemeData(
        color: colorScheme.surfaceContainerLow,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: colorScheme.outlineVariant.withValues(alpha: 0.45),
        thickness: 1,
        space: 1,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: roundedRectangle,
          textStyle:
              TextStyle(fontFamily: fontFamily, fontWeight: FontWeight.w700),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: colorScheme.onSurface,
          side: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.7),
          ),
          shape: roundedRectangle,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: colorScheme.tertiary,
          shape: roundedRectangle,
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: colorScheme.surfaceContainerHigh,
        selectedColor: colorScheme.primaryContainer,
        disabledColor: colorScheme.surfaceContainer,
        labelStyle: TextStyle(color: colorScheme.onSurface),
        secondaryLabelStyle: TextStyle(color: colorScheme.onPrimaryContainer),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: 0.45),
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colorScheme.surfaceContainerHigh,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide(color: colorScheme.primary, width: 1.4),
        ),
        isDense: true,
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: colorScheme.primary,
        inactiveTrackColor: colorScheme.outlineVariant,
        thumbColor: colorScheme.primary,
        overlayColor: colorScheme.primary.withValues(alpha: 0.15),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? colorScheme.onPrimary
              : colorScheme.outline,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? colorScheme.primary
              : colorScheme.surfaceContainerHighest,
        ),
      ),
    );
  }
}

final class _DesktopScrollBehavior extends MaterialScrollBehavior {
  const _DesktopScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.stylus,
        PointerDeviceKind.trackpad,
      };
}
