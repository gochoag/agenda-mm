import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import '../models/calendar_event.dart';
import 'device_channel.dart';

class NotificationPermissionStatus {
  final bool notificationsEnabled;
  final bool exactAlarmsEnabled;
  final bool batteryOptimizationIgnored;

  const NotificationPermissionStatus({
    required this.notificationsEnabled,
    required this.exactAlarmsEnabled,
    required this.batteryOptimizationIgnored,
  });

  bool get allGranted =>
      notificationsEnabled && exactAlarmsEnabled && batteryOptimizationIgnored;

  int get missingCount =>
      (notificationsEnabled ? 0 : 1) +
      (exactAlarmsEnabled ? 0 : 1) +
      (batteryOptimizationIgnored ? 0 : 1);
}

class NotificationService {
  static final NotificationService instance = NotificationService._internal();
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _notificationsPlugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;
  Future<void>? _initInFlight;

  static const String channelId = 'agenda_channel_events_v2';
  static const String channelName = 'Recordatorios de Agenda';
  static const String channelDescription =
      'Alertas puntuales de citas y tareas agendadas';
  static const String _keyMutedEvents = 'muted_reminder_event_ids_v1';

  AndroidFlutterLocalNotificationsPlugin? get _androidImpl =>
      _notificationsPlugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

  /// Mapea IDs (incluidos IDs negativos temporales offline) a enteros positivos de 32 bits seguros para Android.
  static int notificationIdForEvent(int eventId) {
    if (eventId >= 0) return eventId;
    return 100000000 + eventId.abs();
  }

  Future<void> init() {
    if (_initialized) return Future.value();
    if (_initInFlight != null) return _initInFlight!;
    _initInFlight = _doInit();
    return _initInFlight!;
  }

  Future<void> _doInit() async {
    try {
      tz.initializeTimeZones();
      await _configureLocalTimezone();

      const AndroidInitializationSettings androidSettings =
          AndroidInitializationSettings('@mipmap/ic_launcher');

      const InitializationSettings initSettings = InitializationSettings(
        android: androidSettings,
      );

      await _notificationsPlugin.initialize(
        settings: initSettings,
        onDidReceiveNotificationResponse: (NotificationResponse response) {
          debugPrint(
            '[NotificationService] Notificación presionada: ${response.payload}',
          );
        },
      );

      // Canal de máxima importancia para Android 8.0+
      const AndroidNotificationChannel eventChannel = AndroidNotificationChannel(
        channelId,
        channelName,
        description: channelDescription,
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
        showBadge: true,
      );
      await _androidImpl?.createNotificationChannel(eventChannel);

      _initialized = true;
      debugPrint(
        '[NotificationService] Inicializado con éxito (tz=${tz.local.name})',
      );
    } catch (e) {
      debugPrint('[NotificationService] Error inicializando: $e');
    } finally {
      _initInFlight = null;
    }
  }

  Future<void> _configureLocalTimezone() async {
    try {
      final deviceTz = await DeviceChannel.getDeviceTimezone();
      if (deviceTz != null && tz.timeZoneDatabase.locations.containsKey(deviceTz)) {
        tz.setLocalLocation(tz.getLocation(deviceTz));
        return;
      }

      // Fallback por offset (en timezone 0.11+ currentTimeZone.offset es Duration)
      final offset = DateTime.now().timeZoneOffset;
      final match = tz.timeZoneDatabase.locations.entries.firstWhere(
        (entry) => entry.value.currentTimeZone.offset == offset,
        orElse: () => MapEntry('UTC', tz.UTC),
      );
      tz.setLocalLocation(match.value);
    } catch (e) {
      debugPrint('[NotificationService] Fallback de timezone: $e');
      tz.setLocalLocation(tz.UTC);
    }
  }

  /// Consulta el estado real de los 3 permisos necesarios para que las alertas no se silencien ni tras reiniciar.
  Future<NotificationPermissionStatus> checkPermissionStatus() async {
    await init();
    bool notificationsEnabled = true;
    bool exactAlarmsEnabled = true;
    bool batteryIgnored = true;

    try {
      notificationsEnabled = await _androidImpl?.areNotificationsEnabled() ?? true;
    } catch (_) {}

    try {
      exactAlarmsEnabled = await _androidImpl?.canScheduleExactNotifications() ?? true;
    } catch (_) {}

    try {
      batteryIgnored = await DeviceChannel.isIgnoringBatteryOptimizations();
    } catch (_) {}

    return NotificationPermissionStatus(
      notificationsEnabled: notificationsEnabled,
      exactAlarmsEnabled: exactAlarmsEnabled,
      batteryOptimizationIgnored: batteryIgnored,
    );
  }

  /// Solicita solo el permiso estándar de notificaciones si aún no está concedido
  /// (no redirige de golpe a Ajustes del sistema durante el arranque).
  Future<bool> requestNotificationPermission() async {
    await init();
    try {
      final enabled = await _androidImpl?.areNotificationsEnabled() ?? true;
      if (enabled) return true;
      final granted = await _androidImpl?.requestNotificationsPermission() ?? false;
      return granted;
    } catch (e) {
      debugPrint('[NotificationService] Error pidiendo permiso de notificaciones: $e');
      return false;
    }
  }

  Future<bool> requestExactAlarmPermission() async {
    await init();
    try {
      final canExact = await _androidImpl?.canScheduleExactNotifications() ?? true;
      if (canExact) return true;
      return await _androidImpl?.requestExactAlarmsPermission() ?? false;
    } catch (e) {
      debugPrint('[NotificationService] Error pidiendo permiso de alarmas exactas: $e');
      return false;
    }
  }

  Future<void> requestBatteryOptimizationExemption() async {
    await DeviceChannel.requestIgnoreBatteryOptimizations();
  }

  Future<void> openNotificationSettings() async {
    await DeviceChannel.openAppNotificationSettings();
  }

  Future<void> openAppSystemSettings() async {
    await DeviceChannel.openAppDetailsSettings();
  }

  // --- Eventos silenciados manualmente por el usuario ---

  Future<Set<int>> _loadMutedEventIds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_keyMutedEvents) ?? const [];
      return list.map(int.tryParse).whereType<int>().toSet();
    } catch (_) {
      return <int>{};
    }
  }

  Future<void> _saveMutedEventIds(Set<int> ids) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _keyMutedEvents,
        ids.map((e) => e.toString()).toList(),
      );
    } catch (_) {}
  }

  Future<bool> isEventReminderMuted(int eventId) async {
    final muted = await _loadMutedEventIds();
    return muted.contains(eventId);
  }

  Future<void> setEventReminderMuted(int eventId, bool muted) async {
    final set = await _loadMutedEventIds();
    if (muted) {
      set.add(eventId);
    } else {
      set.remove(eventId);
    }
    await _saveMutedEventIds(set);
  }

  AndroidNotificationDetails _buildAndroidDetails() {
    return const AndroidNotificationDetails(
      channelId,
      channelName,
      channelDescription: channelDescription,
      importance: Importance.max,
      priority: Priority.max,
      category: AndroidNotificationCategory.reminder,
      icon: '@mipmap/ic_launcher',
      playSound: true,
      enableVibration: true,
      autoCancel: true,
      visibility: NotificationVisibility.public,
    );
  }

  Future<void> showImmediateNotification({
    required int id,
    required String title,
    required String body,
  }) async {
    await init();
    await _notificationsPlugin.show(
      id: id,
      title: title,
      body: body,
      notificationDetails: NotificationDetails(android: _buildAndroidDetails()),
    );
  }

  Future<bool> scheduleNotification({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledDate,
  }) async {
    await init();
    final now = DateTime.now();
    if (!scheduledDate.isAfter(now)) {
      debugPrint('[NotificationService] Fecha pasada, no se programa: $scheduledDate');
      return false;
    }

    try {
      final tz.TZDateTime tzScheduledDate = tz.TZDateTime.from(scheduledDate, tz.local);
      final platformDetails = NotificationDetails(android: _buildAndroidDetails());

      // 1. alarmClock: máxima confiabilidad contra modo Doze y ahorro de batería
      try {
        await _notificationsPlugin.zonedSchedule(
          id: id,
          title: title,
          body: body,
          scheduledDate: tzScheduledDate,
          notificationDetails: platformDetails,
          androidScheduleMode: AndroidScheduleMode.alarmClock,
        );
      } catch (e1) {
        debugPrint('[NotificationService] Fallback alarmClock -> exactAllowWhileIdle: $e1');
        try {
          await _notificationsPlugin.zonedSchedule(
            id: id,
            title: title,
            body: body,
            scheduledDate: tzScheduledDate,
            notificationDetails: platformDetails,
            androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          );
        } catch (e2) {
          debugPrint('[NotificationService] Fallback exactAllowWhileIdle -> inexactAllowWhileIdle: $e2');
          await _notificationsPlugin.zonedSchedule(
            id: id,
            title: title,
            body: body,
            scheduledDate: tzScheduledDate,
            notificationDetails: platformDetails,
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          );
        }
      }

      debugPrint(
        '[NotificationService] Programada id=$id para $tzScheduledDate (tz=${tz.local.name})',
      );
      return true;
    } catch (e) {
      debugPrint('[NotificationService] Error programando notificación: $e');
      return false;
    }
  }

  Future<bool> scheduleEventReminder(CalendarEvent event) async {
    await setEventReminderMuted(event.id, false);
    if (event.isCompleted) {
      await cancelEventReminder(event.id);
      return false;
    }
    final dt = DateTime.tryParse(event.eventDate);
    if (dt == null || !dt.isAfter(DateTime.now())) {
      return false;
    }
    return scheduleNotification(
      id: notificationIdForEvent(event.id),
      title: 'Recordatorio de Agenda',
      body: event.detail,
      scheduledDate: dt,
    );
  }

  Future<void> cancelEventReminder(int eventId, {bool markMuted = false}) async {
    if (markMuted) {
      await setEventReminderMuted(eventId, true);
    }
    await cancelNotification(notificationIdForEvent(eventId));
  }

  /// Cuando un evento creado sin internet recibe su ID real del servidor,
  /// migra la alarma local del ID temporal al ID real sin perder el aviso.
  Future<void> remapOfflineEventNotification(
    int oldLocalId,
    CalendarEvent syncedEvent,
  ) async {
    final wasMuted = await isEventReminderMuted(oldLocalId);
    await cancelNotification(notificationIdForEvent(oldLocalId));
    await setEventReminderMuted(oldLocalId, false);
    if (wasMuted) {
      await setEventReminderMuted(syncedEvent.id, true);
      return;
    }
    await scheduleEventReminder(syncedEvent);
  }

  /// Reprograma automáticamente todos los eventos pendientes futuros del usuario actual
  /// y cancela los completados o silenciados. Protege contra reinicios, actualizaciones OTA o borrado de alarmas.
  Future<void> syncEventNotifications(
    List<CalendarEvent> events, {
    int? currentUserId,
  }) async {
    await init();
    final now = DateTime.now();
    final muted = await _loadMutedEventIds();

    for (final ev in events) {
      if (currentUserId != null && ev.userId != currentUserId) continue;

      final notifId = notificationIdForEvent(ev.id);
      final dt = DateTime.tryParse(ev.eventDate);

      if (ev.isCompleted || muted.contains(ev.id) || dt == null || !dt.isAfter(now)) {
        await cancelNotification(notifId);
        continue;
      }

      await scheduleNotification(
        id: notifId,
        title: 'Recordatorio de Agenda',
        body: ev.detail,
        scheduledDate: dt,
      );
    }
  }

  Future<bool> scheduleTestNotification({int seconds = 10}) async {
    try {
      await init();

      await showImmediateNotification(
        id: 999998,
        title: 'Agenda MM - Alerta Activa',
        body: 'Las notificaciones inmediatas funcionan. En $seconds s llegará el aviso programado.',
      );

      final testTime = DateTime.now().add(Duration(seconds: seconds));
      return await scheduleNotification(
        id: 999999,
        title: 'Recordatorio Agenda MM (${seconds}s)',
        body: '¡Listo! Los recordatorios programados están funcionando correctamente.',
        scheduledDate: testTime,
      );
    } catch (e) {
      debugPrint('[NotificationService] Error en test notification: $e');
      return false;
    }
  }

  Future<void> cancelNotification(int id) async {
    try {
      await _notificationsPlugin.cancel(id: id);
    } catch (_) {}
  }
}
