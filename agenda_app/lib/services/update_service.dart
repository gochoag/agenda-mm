import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../models/app_version.dart';
import '../services/api_service.dart';
import '../widgets/update_dialog.dart';

class UpdateService {
  static final UpdateService instance = UpdateService._internal();
  UpdateService._internal();

  /// Evita consultar la API de GitHub en cada cambio rápido de app (límite 60 req/h sin token).
  static const Duration autoCheckCooldown = Duration(minutes: 5);

  PackageInfo? _cachedPackageInfo;
  DateTime? _lastAutoCheckAt;
  bool _isChecking = false;
  bool _isDialogOpen = false;
  int? _dismissedVersionCode;

  Future<PackageInfo> getPackageInfo() async {
    _cachedPackageInfo ??= await PackageInfo.fromPlatform();
    return _cachedPackageInfo!;
  }

  /// Verifica si el servidor tiene un versionCode mayor que el instalado.
  Future<AppVersionInfo?> checkForUpdate({bool throwOnError = false}) async {
    try {
      final info = await getPackageInfo();
      final currentBuildNumber = int.tryParse(info.buildNumber) ?? 1;

      final serverVersion = await ApiService.instance.checkAppVersion(
        throwOnError: throwOnError,
      );
      if (serverVersion == null) return null;

      if (serverVersion.versionCode > currentBuildNumber) {
        return serverVersion;
      }
    } catch (e) {
      debugPrint('Error al verificar actualización: $e');
      if (throwOnError) rethrow;
    }
    return null;
  }

  /// Ejecuta la verificación y muestra el diálogo si hay una nueva versión.
  /// En modo automático (`isManual: false`) respeta cooldown, evita duplicar diálogos
  /// y no insiste con una versión descartada en la sesión actual con "Recordar más tarde".
  Future<void> checkAndPromptUpdate(
    BuildContext context, {
    bool isManual = false,
  }) async {
    if (_isDialogOpen || _isChecking) return;

    if (!isManual && _lastAutoCheckAt != null) {
      final elapsed = DateTime.now().difference(_lastAutoCheckAt!);
      if (elapsed < autoCheckCooldown) return;
    }

    _isChecking = true;
    if (!isManual) {
      _lastAutoCheckAt = DateTime.now();
    }

    try {
      final info = await getPackageInfo();
      final updateInfo = await checkForUpdate(throwOnError: isManual);

      if (!context.mounted) return;

      if (updateInfo != null) {
        if (!isManual &&
            !updateInfo.forceUpdate &&
            _dismissedVersionCode == updateInfo.versionCode) {
          return;
        }

        _isDialogOpen = true;
        try {
          await showDialog<void>(
            context: context,
            barrierDismissible: !updateInfo.forceUpdate,
            builder: (dialogCtx) => UpdateDialog(
              versionInfo: updateInfo,
              currentVersion: info.version,
            ),
          );
          if (!updateInfo.forceUpdate) {
            _dismissedVersionCode = updateInfo.versionCode;
          }
        } finally {
          _isDialogOpen = false;
        }
      } else if (isManual) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Tu aplicación está al día (v${info.version}).'),
            backgroundColor: const Color(0xFF0F172A),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } catch (_) {
      if (isManual && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No se pudo verificar la actualización. Revisa tu conexión.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } finally {
      _isChecking = false;
    }
  }
}
