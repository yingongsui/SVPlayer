import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'pages/media_library_page.dart';
import 'services/app_settings.dart';

const Color kDodgerBlue = Color(0xFF1E90FF);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final settings = await AppSettings.load();
  runApp(SvPlayerApp(settings: settings));
}

class SvPlayerApp extends StatelessWidget {
  const SvPlayerApp({
    super.key,
    required this.settings,
  });

  final AppSettings settings;

  @override
  Widget build(BuildContext context) {
    final lightScheme = ColorScheme.fromSeed(
      seedColor: kDodgerBlue,
    ).copyWith(primary: kDodgerBlue);
    final darkScheme = ColorScheme.fromSeed(
      seedColor: kDodgerBlue,
      brightness: Brightness.dark,
    ).copyWith(primary: kDodgerBlue);

    ThemeData buildTheme(ColorScheme scheme) {
      return ThemeData(
        colorScheme: scheme,
        useMaterial3: true,
        appBarTheme: const AppBarTheme(
          centerTitle: false,
          scrolledUnderElevation: 0.5,
          titleSpacing: 16,
        ),
        cardTheme: CardThemeData(
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        dividerTheme: DividerThemeData(
          space: 1,
          thickness: 0.6,
          color: scheme.outlineVariant.withValues(alpha: 0.5),
        ),
        sliderTheme: SliderThemeData(
          trackHeight: 3,
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
          overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
          activeTrackColor: kDodgerBlue,
          thumbColor: kDodgerBlue,
          inactiveTrackColor: Colors.white24,
        ),
      );
    }

    return MaterialApp(
      title: 'SVPlayer',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(lightScheme),
      darkTheme: buildTheme(darkScheme),
      home: MediaLibraryPage(settings: settings),
    );
  }
}
