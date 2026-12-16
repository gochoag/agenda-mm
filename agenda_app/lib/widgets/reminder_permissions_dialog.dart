import 'package:flutter/material.dart';
import '../services/notification_service.dart';
import '../theme/app_theme.dart';
import 'app_dialogs.dart';

/// Diálogo amigable (sin jerga técnica ni atado a ninguna marca) para revisar y activar
/// los permisos necesarios para que los recordatorios suenen a tiempo incluso tras reiniciar.
class ReminderPermissionsDialog extends StatefulWidget {
  const ReminderPermissionsDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (_) => const ReminderPermissionsDialog(),
    );
  }

  @override
  State<ReminderPermissionsDialog> createState() => _ReminderPermissionsDialogState();
}

class _ReminderPermissionsDialogState extends State<ReminderPermissionsDialog>
    with WidgetsBindingObserver {
  NotificationPermissionStatus? _status;
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshStatus();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshStatus();
    }
  }

  Future<void> _refreshStatus() async {
    final status = await NotificationService.instance.checkPermissionStatus();
    if (mounted) {
      setState(() => _status = status);
    }
  }

  Future<void> _enableNotifications() async {
    final granted = await NotificationService.instance.requestNotificationPermission();
    await _refreshStatus();
    if (!granted && mounted && !(_status?.notificationsEnabled ?? false)) {
      await NotificationService.instance.openNotificationSettings();
    }
  }

  Future<void> _enableExactAlarms() async {
    await NotificationService.instance.requestExactAlarmPermission();
    await _refreshStatus();
  }

  Future<void> _enableBatteryExemption() async {
    await NotificationService.instance.requestBatteryOptimizationExemption();
    await _refreshStatus();
  }

  Future<void> _runTest() async {
    setState(() => _testing = true);
    final ok = await NotificationService.instance.scheduleTestNotification(seconds: 10);
    if (!mounted) return;
    setState(() => _testing = false);
    AppSnackBar.show(
      context,
      ok
          ? 'Aviso de prueba enviado. En 10 segundos llegará el recordatorio programado.'
          : 'No se pudo programar la prueba. Verifica que las notificaciones estén activas.',
      isSuccess: ok,
      isError: !ok,
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          Icon(
            status?.allGranted == true
                ? Icons.notifications_active_rounded
                : Icons.notifications_paused_rounded,
            color: status?.allGranted == true ? Colors.green.shade700 : Colors.amber.shade800,
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'Estado de Recordatorios',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      content: status == null
          ? const SizedBox(
              height: 110,
              child: Center(child: CircularProgressIndicator()),
            )
          : SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    status.allGranted
                        ? 'Todo está configurado correctamente para que tus recordatorios avisen a tiempo.'
                        : 'Activa estos permisos para que tus recordatorios suenen puntualmente y no se apaguen al reiniciar el celular:',
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.textSecondary,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 14),
                  _PermissionTile(
                    title: 'Notificaciones',
                    subtitle: 'Permite mostrar avisos en pantalla y sonido',
                    granted: status.notificationsEnabled,
                    onActivate: _enableNotifications,
                  ),
                  const SizedBox(height: 8),
                  _PermissionTile(
                    title: 'Alarmas puntuales',
                    subtitle: 'Evita que el teléfono retrase tus citas',
                    granted: status.exactAlarmsEnabled,
                    onActivate: _enableExactAlarms,
                  ),
                  const SizedBox(height: 8),
                  _PermissionTile(
                    title: 'Sin restricción de batería',
                    subtitle: 'Mantiene activos los avisos en reposo y al reiniciar',
                    granted: status.batteryOptimizationIgnored,
                    onActivate: _enableBatteryExemption,
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Consejo: si tu teléfono tiene opciones de "Inicio automático" o "Actividad en segundo plano", actívalas para Agenda MM en los ajustes de la app.',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppColors.textSecondary,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: const Size(0, 32),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: NotificationService.instance.openAppSystemSettings,
                            icon: const Icon(Icons.settings_outlined, size: 16),
                            label: const Text(
                              'Abrir ajustes de la app',
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
      actions: [
        TextButton(
          onPressed: _testing ? null : _runTest,
          child: Text(_testing ? 'Probando...' : 'Probar aviso (10s)'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Listo'),
        ),
      ],
    );
  }
}

class _PermissionTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool granted;
  final VoidCallback onActivate;

  const _PermissionTile({
    required this.title,
    required this.subtitle,
    required this.granted,
    required this.onActivate,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: granted ? const Color(0xFFF0FDF4) : const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: granted ? const Color(0xFFBBF7D0) : const Color(0xFFFDE68A),
        ),
      ),
      child: Row(
        children: [
          Icon(
            granted ? Icons.check_circle_rounded : Icons.warning_amber_rounded,
            color: granted ? Colors.green.shade700 : Colors.amber.shade800,
            size: 22,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (!granted)
            TextButton(
              onPressed: onActivate,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                minimumSize: const Size(0, 32),
              ),
              child: const Text(
                'Activar',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
              ),
            ),
        ],
      ),
    );
  }
}
