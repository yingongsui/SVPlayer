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

    return MaterialApp(
      title: 'SVPlayer',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: lightScheme,
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorScheme: darkScheme,
        useMaterial3: true,
      ),
      home: MediaLibraryPage(settings: settings),
    );
  }
}
