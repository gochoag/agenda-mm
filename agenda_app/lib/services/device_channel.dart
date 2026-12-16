import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Puerta de acceso segura al canal nativo de Android definido en MainActivity.kt.
/// En plataformas no Android o pruebas unitarias devuelve valores seguros sin fallar.
class DeviceChannel {
  static const MethodChannel _method = MethodChannel('com.alex.agendamm/device');
  static const EventChannel _connectivity = EventChannel('com.alex.agendamm/connectivity');

  static Future<String?> getDeviceTimezone() async {
    try {
      final tz = await _method.invokeMethod<String>('getDeviceTimezone');
      return (tz != null && tz.trim().isNotEmpty) ? tz.trim() : null;
    } catch (e) {
      debugPrint('[DeviceChannel] getDeviceTimezone fallback: $e');
      return null;
    }
  }

  static Future<bool> isIgnoringBatteryOptimizations() async {
    try {
      return await _method.invokeMethod<bool>('isIgnoringBatteryOptimizations') ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> requestIgnoreBatteryOptimizations() async {
    try {
      await _method.invokeMethod<void>('requestIgnoreBatteryOptimizations');
    } catch (e) {
      debugPrint('[DeviceChannel] requestIgnoreBatteryOptimizations error: $e');
    }
  }

  static Future<void> openAppNotificationSettings() async {
    try {
      await _method.invokeMethod<void>('openAppNotificationSettings');
    } catch (e) {
      debugPrint('[DeviceChannel] openAppNotificationSettings error: $e');
    }
  }

  static Future<void> openAppDetailsSettings() async {
    try {
      await _method.invokeMethod<void>('openAppDetailsSettings');
    } catch (e) {
      debugPrint('[DeviceChannel] openAppDetailsSettings error: $e');
    }
  }

  static Future<bool> isNetworkConnected() async {
    try {
      return await _method.invokeMethod<bool>('isNetworkConnected') ?? true;
    } catch (_) {
      return true;
    }
  }

  static Stream<bool> connectivityStream() {
    return _connectivity
        .receiveBroadcastStream()
        .map((event) => event == true)
        .handleError((_) {});
  }
}
