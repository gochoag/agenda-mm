import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'services/api_service.dart';
import 'services/notification_service.dart';
import 'services/offline_sync_service.dart';
import 'theme/app_theme.dart';
import 'screens/login_screen.dart';
import 'screens/cover_splash_screen.dart';

final _navigatorKey = GlobalKey<NavigatorState>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Bloquear orientación en vertical exclusivamente
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  // Cargar variables de entorno desde .env
  try {
    await dotenv.load(fileName: ".env");
  } catch (e) {
    debugPrint("Advertencia: No se pudo cargar .env: $e");
  }

  // Inicializar localización de fechas en español
  try {
    await initializeDateFormatting('es_ES', null);
  } catch (_) {}

  // Inicializar API Service (lee token y refresh_token de SharedPreferences)
  await ApiService.instance.init();

  // Migrar notificación local si un evento creado offline recibe su ID real del servidor
  OfflineSyncService.instance.onEventIdMapped =
      NotificationService.instance.remapOfflineEventNotification;

  // Sesión rechazada de verdad por el servidor (tras intentar refresh): volver al login con aviso claro
  ApiService.instance.onSessionExpired = (String reason) {
    unawaited(OfflineSyncService.instance.stopMonitoring());
    _navigatorKey.currentState?.pushAndRemoveUntil(
      MaterialPageRoute(
        builder: (_) => LoginScreen(sessionMessage: reason),
      ),
      (_) => false,
    );
  };

  runApp(const AgendaApp());

  // Inicializar notificaciones y timezone real en segundo plano sin bloquear el arranque
  unawaited(NotificationService.instance.init());
}

class AgendaApp extends StatefulWidget {
  const AgendaApp({super.key});

  @override
  State<AgendaApp> createState() => _AgendaAppState();
}

class _AgendaAppState extends State<AgendaApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && ApiService.instance.isAuthenticated) {
      final user = ApiService.instance.currentUser;
      if (user != null) {
        unawaited(OfflineSyncService.instance.flushQueue(user.id));
        unawaited(_resyncCachedNotifications(user.id));
      }
    }
  }

  Future<void> _resyncCachedNotifications(int userId) async {
    try {
      final cachedEvents = await OfflineSyncService.instance.loadCachedEvents(userId);
      if (cachedEvents.isNotEmpty) {
        await NotificationService.instance.syncEventNotifications(
          cachedEvents,
          currentUserId: userId,
        );
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: 'Agenda MM',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      home: ApiService.instance.isAuthenticated
          ? const CoverSplashScreen()
          : const LoginScreen(),
    );
  }
}
