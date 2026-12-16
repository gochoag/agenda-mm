import 'package:flutter/material.dart';
import '../services/offline_sync_service.dart';

/// Franja discreta que informa al usuario cuando está sin conexión o tiene cambios
/// guardados localmente pendientes de subir al servidor.
class SyncStatusBanner extends StatelessWidget {
  final bool showingCache;
  final VoidCallback onSyncNow;

  const SyncStatusBanner({
    super.key,
    required this.showingCache,
    required this.onSyncNow,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: OfflineSyncService.instance.pendingCountNotifier,
      builder: (context, pendingCount, _) {
        return ValueListenableBuilder<bool>(
          valueListenable: OfflineSyncService.instance.isOnlineNotifier,
          builder: (context, isOnline, _) {
            if (pendingCount == 0 && isOnline && !showingCache) {
              return const SizedBox.shrink();
            }

            final bool hasPending = pendingCount > 0;
            final Color bg = hasPending
                ? const Color(0xFFFFFBEB)
                : const Color(0xFFF1F5F9);
            final Color border = hasPending
                ? const Color(0xFFFDE68A)
                : const Color(0xFFCBD5E1);
            final Color fg = hasPending
                ? const Color(0xFF92400E)
                : const Color(0xFF334155);

            final String text = hasPending
                ? (pendingCount == 1
                    ? '1 cambio guardado en el celular • Pendiente de subir'
                    : '$pendingCount cambios guardados en el celular • Pendientes de subir')
                : 'Sin conexión • Mostrando copia guardada';

            return Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: bg,
                border: Border(bottom: BorderSide(color: border)),
              ),
              child: Row(
                children: [
                  Icon(
                    hasPending ? Icons.cloud_upload_outlined : Icons.cloud_off_outlined,
                    size: 17,
                    color: fg,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      text,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: fg,
                      ),
                    ),
                  ),
                  if (hasPending)
                    TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: fg,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        minimumSize: const Size(0, 28),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: onSyncNow,
                      child: const Text(
                        'Sincronizar',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
