// lib/main.dart
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'screens/home_screen.dart';
import 'services/sync_manager.dart';

// ── Same Supabase as billing app ──────────────────────────────
const kSbUrl = 'https://wqdpvalgkfqyfntalfxd.supabase.co';
const kSbKey =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6IndxZHB2YWxna2ZxeWZudGFsZnhkIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzMzODI3NDIsImV4cCI6MjA4ODk1ODc0Mn0.OIOeqjYci1QPfsToDdFJ_nnkWia_L9E68MkJYQWt7NY';

const kYellow  = Color(0xFFF5C800);
const kDark    = Color(0xFF1C1C1E);
const kSuccess = Color(0xFF166534);
const kError   = Color(0xFF991B1B);
const kCard    = Color(0xFFFAFAF7);
const kBg      = Color(0xFFF5F5F0);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp, DeviceOrientation.portraitDown,
  ]);
  await Supabase.initialize(url: kSbUrl, anonKey: kSbKey);

  // Offline cache
  await Hive.initFlutter();
  await Future.wait([
    Hive.openBox('grn_cache'),
    Hive.openBox('pick_cache'),
    Hive.openBox('pending_scans'),
    Hive.openBox('parts_cache'),
    Hive.openBox('bins_cache'),
    Hive.openBox('line_progress'),
    Hive.openBox('app_cache'),
  ]);
  SyncManager.start();

  runApp(const ProviderScope(child: App()));
}

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Yantrayug Warehouse',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
            seedColor: kYellow, brightness: Brightness.light),
        textTheme:    GoogleFonts.interTextTheme(),
        useMaterial3: true,
        scaffoldBackgroundColor: kBg,
        appBarTheme: AppBarTheme(
          backgroundColor: kDark, foregroundColor: Colors.white,
          elevation: 0,
          titleTextStyle: GoogleFonts.inter(
              fontSize: 16, fontWeight: FontWeight.w600,
              color: Colors.white),
        ),
      ),
      home: const HomeScreen(),
    );
  }
}
