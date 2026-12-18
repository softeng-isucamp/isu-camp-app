import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import 'core/app_theme.dart';
import 'features/auth/screens/get_started_screen.dart';
import 'features/auth/screens/login_screen.dart';
import 'features/auth/services/account_session.dart';
import 'features/dashboard/screens/dashboard_screen.dart';
import 'features/offline/services/offline_pack_service.dart';

Future<void> main() async {
  // Keep full diagnostics for intermittent debug failures. Flutter normally
  // abbreviates later errors to "Another exception was thrown".
  assert(() {
    FlutterError.presentError = (details) {
      FlutterError.dumpErrorToConsole(details, forceReport: true);
    };
    return true;
  }());
  WidgetsFlutterBinding.ensureInitialized();
  // The bundled fonts are OFL-licensed, which requires shipping their licenses.
  LicenseRegistry.addLicense(() async* {
    for (final family in const ['Montserrat', 'AntonSC']) {
      final license =
          await rootBundle.loadString('assets/google_fonts/OFL-$family.txt');
      yield LicenseEntryWithLineBreaks(['google_fonts'], license);
    }
  });
  // Make whatever is already downloaded usable before the first frame.
  OfflinePackService.instance.load();
  await _loadBundledFonts();
  runApp(const MyApp());
}

/// Loads the bundled fonts before the first frame. Otherwise widgets that
/// measure their label once, such as the map's filter chips, keep the width of
/// the fallback font and cut off the wider Montserrat text when it arrives.
/// The fonts ship with the app, so this takes a few milliseconds.
Future<void> _loadBundledFonts() async {
  for (final weight in const [
    FontWeight.w400,
    FontWeight.w500,
    FontWeight.w600,
    FontWeight.w700,
    FontWeight.w800,
    FontWeight.w900,
  ]) {
    GoogleFonts.montserrat(fontWeight: weight);
  }
  GoogleFonts.antonSc();
  try {
    await GoogleFonts.pendingFonts().timeout(const Duration(milliseconds: 800));
  } catch (_) {
    // A font that fails to load falls back as before; never block launch.
  }
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  late final Future<LaunchSession> _launchSession;

  @override
  void initState() {
    super.initState();
    _launchSession = AccountSession.restoreOnLaunch();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'KUMPAS',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      navigatorKey: AccountSession.navigatorKey,
      home: FutureBuilder<LaunchSession>(
        future: _launchSession,
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Scaffold(
                body: Center(child: CircularProgressIndicator()));
          }
          return switch (snapshot.data!) {
            LaunchSession.signedIn => const DashboardScreen(),
            LaunchSession.signedOut => const GetStartedScreen(),
            LaunchSession.deactivated => const LoginScreen(
                initialMessage: AccountSession.deactivatedMessage),
          };
        },
      ),
    );
  }
}
