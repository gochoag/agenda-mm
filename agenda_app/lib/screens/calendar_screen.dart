import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/calendar_event.dart';
import '../models/user.dart';
import '../services/api_service.dart';
import '../services/month_state_service.dart';
import '../services/notification_service.dart';
import '../services/offline_sync_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_dialogs.dart';
import '../widgets/month_selector_bar.dart';
import '../widgets/sync_status_banner.dart';
import '../widgets/user_filter_bar.dart';

class CalendarScreen extends StatefulWidget {
  const CalendarScreen({super.key});

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  List<CalendarEvent> _events = [];
  bool _isLoading = true;
  bool _showingCache = false;
  int? _filterUserId;
  List<User> _usersList = [];

  User? get currentUser => ApiService.instance.currentUser;

  @override
  void initState() {
    super.initState();
    OfflineSyncService.instance.syncRevisionNotifier.addListener(_onSyncRevision);
    _loadEvents();
    if (currentUser?.isAdmin == true) {
      _loadUsers();
    }
  }

  @override
  void dispose() {
    OfflineSyncService.instance.syncRevisionNotifier.removeListener(_onSyncRevision);
    super.dispose();
  }

  void _onSyncRevision() {
    if (mounted) {
      _reloadFromLocalCache();
    }
  }

  Future<void> _reloadFromLocalCache() async {
    final userId = currentUser?.id;
    if (userId == null) return;
    var cached = await OfflineSyncService.instance.loadCachedEvents(userId);
    if (_filterUserId != null) {
      cached = cached.where((e) => e.userId == _filterUserId).toList();
    }
    if (mounted) {
      setState(() {
        _events = cached;
        _isLoading = false;
      });
    }
    unawaited(
      NotificationService.instance.syncEventNotifications(
        cached,
        currentUserId: userId,
      ),
    );
  }

  Future<void> _loadUsers() async {
    try {
      final users = await ApiService.instance.getAdminUsers();
      if (mounted) setState(() => _usersList = users);
    } catch (_) {}
  }

  Future<void> _loadEvents() async {
    final userId = currentUser?.id;
    if (userId == null) return;

    if (_events.isEmpty) {
      var cached = await OfflineSyncService.instance.loadCachedEvents(userId);
      if (_filterUserId != null) {
        cached = cached.where((e) => e.userId == _filterUserId).toList();
      }
      if (mounted) {
        setState(() {
          _events = cached;
          _isLoading = cached.isEmpty;
        });
      }
    }

    try {
      final result = await OfflineSyncService.instance.fetchEvents(
        userId: userId,
        filterUserId: _filterUserId,
      );
      if (mounted) {
        setState(() {
          _events = result.items;
          _showingCache = result.fromCache;
          _isLoading = false;
        });
      }
      // Resincronizar todas las alarmas locales de eventos futuros del usuario actual
      unawaited(
        NotificationService.instance.syncEventNotifications(
          result.items,
          currentUserId: userId,
        ),
      );
    } on ApiSessionExpiredException {
      if (mounted) setState(() => _isLoading = false);
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        AppSnackBar.show(context, 'Error al cargar eventos: $e', isError: true);
      }
    }
  }

  Future<void> _syncNow() async {
    final userId = currentUser?.id;
    if (userId == null) return;
    final ok = await OfflineSyncService.instance.flushQueue(userId);
    await _loadEvents();
    if (!mounted) return;
    if (ok) {
      AppSnackBar.show(context, 'Eventos sincronizados correctamente', isSuccess: true);
    } else {
      AppSnackBar.show(
        context,
        'Sin conexión todavía. Tus eventos siguen seguros en este celular.',
      );
    }
  }

  Future<void> _openEventEditor({CalendarEvent? event}) async {
    final detailController = TextEditingController(text: event?.detail ?? '');
    DateTime selectedDate = MonthStateService.instance.isViewingCurrentMonth
        ? DateTime.now()
        : DateTime(
            MonthStateService.instance.activeMonth.year,
            MonthStateService.instance.activeMonth.month,
            1,
            9,
            0,
          );
    TimeOfDay selectedTime = const TimeOfDay(hour: 9, minute: 0);
    bool shouldNotify = event == null
        ? true
        : !(await NotificationService.instance.isEventReminderMuted(event.id));
    bool isSaving = false;

    if (event != null && event.eventDate.isNotEmpty) {
      try {
        selectedDate = DateTime.parse(event.eventDate);
        selectedTime = TimeOfDay(hour: selectedDate.hour, minute: selectedDate.minute);
      } catch (_) {}
    }

    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (modalCtx, setModalState) {
          final formattedDate = DateFormat('dd/MM/yyyy').format(selectedDate);
          final formattedTime = selectedTime.format(modalCtx);

          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(modalCtx).viewInsets.bottom,
            ),
            child: Container(
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              ),
              padding: const EdgeInsets.all(22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        event == null ? 'Nuevo Evento / Tarea' : 'Editar Evento',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(modalCtx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // Campo Detalle
                  TextField(
                    controller: detailController,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      labelText: 'Detalle de la actividad',
                      hintText: 'Ej. Entrega de lote 2, Cobro pendiente, etc.',
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Selector de Fecha y Hora
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final picked = await showDatePicker(
                              context: modalCtx,
                              initialDate: selectedDate,
                              firstDate: DateTime(2020),
                              lastDate: DateTime(2035),
                            );
                            if (picked != null) {
                              setModalState(() => selectedDate = picked);
                            }
                          },
                          icon: const Icon(Icons.calendar_today, size: 18),
                          label: Text(formattedDate),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final picked = await showTimePicker(
                              context: modalCtx,
                              initialTime: selectedTime,
                            );
                            if (picked != null) {
                              setModalState(() => selectedTime = picked);
                            }
                          },
                          icon: const Icon(Icons.access_time, size: 18),
                          label: Text(formattedTime),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // Switch de Recordatorio Local
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Activar recordatorio',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                    ),
                    subtitle: const Text(
                      'Avisará puntualmente en la fecha y hora seleccionada',
                      style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                    ),
                    value: shouldNotify,
                    onChanged: (val) => setModalState(() => shouldNotify = val),
                  ),
                  const SizedBox(height: 20),

                  ElevatedButton(
                    onPressed: isSaving
                        ? null
                        : () async {
                            final detail = detailController.text.trim();
                            final user = currentUser;
                            if (detail.isEmpty || user == null) return;

                            final finalDateTime = DateTime(
                              selectedDate.year,
                              selectedDate.month,
                              selectedDate.day,
                              selectedTime.hour,
                              selectedTime.minute,
                            );
                            final dateStr = finalDateTime.toIso8601String();

                            setModalState(() => isSaving = true);

                            try {
                              late CalendarEvent savedEv;
                              if (event == null) {
                                final res = await OfflineSyncService.instance.saveNewEvent(
                                  userId: user.id,
                                  username: user.username,
                                  detail: detail,
                                  eventDate: dateStr,
                                  awaitSync: false,
                                );
                                savedEv = res.item;
                              } else {
                                final res = await OfflineSyncService.instance.saveUpdatedEvent(
                                  userId: user.id,
                                  original: event,
                                  detail: detail,
                                  eventDate: dateStr,
                                  awaitSync: false,
                                );
                                savedEv = res.item;
                              }

                              bool reminderScheduled = false;
                              if (shouldNotify) {
                                reminderScheduled = await NotificationService.instance
                                    .scheduleEventReminder(savedEv);
                              } else {
                                await NotificationService.instance.cancelEventReminder(
                                  savedEv.id,
                                  markMuted: true,
                                );
                              }

                              if (modalCtx.mounted) {
                                Navigator.pop(modalCtx);
                              }
                              await _reloadFromLocalCache();

                              if (mounted && reminderScheduled) {
                                AppSnackBar.show(
                                  context,
                                  'Recordatorio fijado para ${DateFormat('dd/MM HH:mm').format(finalDateTime)}',
                                  isSuccess: true,
                                );
                              }

                              unawaited(_syncAfterLocalSave(user.id));
                            } catch (e) {
                              if (modalCtx.mounted) {
                                setModalState(() => isSaving = false);
                              }
                              if (mounted) {
                                AppSnackBar.show(
                                  context,
                                  'No se pudo guardar localmente: $e',
                                  isError: true,
                                );
                              }
                            }
                          },
                    child: Text(
                      isSaving ? 'Guardando...' : 'Guardar en Calendario',
                      style: const TextStyle(fontSize: 16),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _syncAfterLocalSave(int userId) async {
    final synced = await OfflineSyncService.instance.flushQueue(userId);
    if (!mounted) return;
    if (synced) {
      await _reloadFromLocalCache();
    } else {
      setState(() => _showingCache = true);
      AppSnackBar.show(
        context,
        'Evento guardado en este celular. Se subirá automáticamente al volver el internet.',
      );
    }
  }

  Future<void> _updateEventStatus(CalendarEvent event, String newStatus) async {
    final userId = currentUser?.id;
    if (userId == null) return;

    final res = await OfflineSyncService.instance.saveUpdatedEvent(
      userId: userId,
      original: event,
      status: newStatus,
      awaitSync: false,
    );

    if (newStatus == 'completado') {
      await NotificationService.instance.cancelEventReminder(event.id);
    } else {
      final muted = await NotificationService.instance.isEventReminderMuted(event.id);
      if (!muted) {
        await NotificationService.instance.scheduleEventReminder(res.item);
      }
    }

    await _reloadFromLocalCache();
    unawaited(OfflineSyncService.instance.flushQueue(userId));
  }

  Future<void> _toggleStatus(CalendarEvent event) async {
    final newStatus = event.isCompleted ? 'pendiente' : 'completado';
    await _updateEventStatus(event, newStatus);
  }

  Future<bool> _confirmDeleteEvent(int id) async {
    final userId = currentUser?.id;
    if (userId == null) return false;

    final ok = await AppDialogs.confirmAction(
      context,
      title: 'Eliminar Evento',
      message:
          '¿Estás seguro de que deseas eliminar este evento del calendario? Esta acción no se puede deshacer.',
      confirmText: 'Eliminar',
      isDestructive: true,
      icon: Icons.delete_outline,
    );

    if (ok) {
      await OfflineSyncService.instance.deleteEventOfflineFirst(
        userId: userId,
        eventId: id,
        awaitSync: false,
      );
      await NotificationService.instance.cancelEventReminder(id);
      await _reloadFromLocalCache();
      if (mounted) {
        AppSnackBar.show(context, 'Evento eliminado', isSuccess: true);
      }
      unawaited(OfflineSyncService.instance.flushQueue(userId));
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final parentScaffold = Scaffold.maybeOf(context);
    final pendingEvents = _events.where((e) => !e.isCompleted).toList();
    final completedEvents = _events.where((e) => e.isCompleted).toList();

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        leading: parentScaffold?.hasDrawer == true
            ? IconButton(
                icon: const Icon(Icons.menu),
                tooltip: 'Menú',
                onPressed: () => parentScaffold?.openDrawer(),
              )
            : null,
        title: const Text('Calendario'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Actualizar',
            onPressed: _loadEvents,
          ),
        ],
      ),
      body: Column(
        children: [
          const MonthSelectorBar(),
          SyncStatusBanner(
            showingCache: _showingCache,
            onSyncNow: _syncNow,
          ),
          if (currentUser?.isAdmin == true)
            UserFilterBar(
              users: _usersList,
              currentUserId: currentUser?.id,
              selectedUserId: _filterUserId,
              allLabel: 'Todos',
              myLabel: 'Mis Eventos',
              onSelected: (userId) {
                setState(() => _filterUserId = userId);
                _loadEvents();
              },
            ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _events.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.event_available, size: 64, color: Colors.grey.shade400),
                            const SizedBox(height: 16),
                            Text(
                              'No hay eventos programados',
                              style: TextStyle(
                                fontSize: 16,
                                color: Colors.grey.shade600,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'Toca + para agregar un nuevo compromiso o fecha',
                              style: TextStyle(fontSize: 13, color: Colors.grey),
                            ),
                          ],
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _loadEvents,
                        child: ListView(
                          padding: const EdgeInsets.all(16),
                          children: [
                            if (pendingEvents.isNotEmpty) ...[
                              _buildSectionHeader(
                                'Pendientes (${pendingEvents.length})',
                                Icons.schedule,
                              ),
                              ...pendingEvents.map((e) => _buildEventCard(e)),
                              const SizedBox(height: 16),
                            ],
                            if (completedEvents.isNotEmpty) ...[
                              _buildSectionHeader(
                                'Completados (${completedEvents.length})',
                                Icons.check_circle_outline,
                              ),
                              ...completedEvents.map((e) => _buildEventCard(e)),
                            ],
                          ],
                        ),
                      ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        onPressed: () => _openEventEditor(),
        icon: const Icon(Icons.add),
        label: const Text('Nuevo Evento'),
      ),
    );
  }

  Widget _buildSectionHeader(String title, IconData icon) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12, top: 4),
      child: Row(
        children: [
          Icon(icon, size: 18, color: AppColors.accent),
          const SizedBox(width: 8),
          Text(
            title,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: AppColors.textPrimary,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEventCard(CalendarEvent event) {
    String formattedDateStr = event.eventDate;
    try {
      final dt = DateTime.parse(event.eventDate);
      formattedDateStr = DateFormat('EEE d MMM yyyy • HH:mm', 'es').format(dt);
    } catch (_) {}

    return RepaintBoundary(
      child: Dismissible(
        key: Key('calendar_event_${event.id}'),
        direction: DismissDirection.endToStart,
        background: Container(
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: Colors.red.shade600,
            borderRadius: BorderRadius.circular(16),
          ),
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.delete_outline, color: Colors.white, size: 24),
              SizedBox(width: 8),
              Text(
                'Eliminar',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 15,
                ),
              ),
            ],
          ),
        ),
        confirmDismiss: (direction) async {
          return await _confirmDeleteEvent(event.id);
        },
        child: Card(
          margin: const EdgeInsets.only(bottom: 12),
          elevation: 1,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: event.isCompleted ? Colors.green.shade200 : AppColors.border,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => _openEventEditor(event: event),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // Contenido y Fecha a la izquierda
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          event.detail,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: event.isCompleted
                                ? AppColors.textSecondary
                                : AppColors.textPrimary,
                            decoration: event.isCompleted ? TextDecoration.lineThrough : null,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.access_time,
                                  size: 13,
                                  color: AppColors.textSecondary,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  formattedDateStr,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                            if (event.pendingSync)
                              Tooltip(
                                message: 'Guardado en el celular (pendiente de subir)',
                                child: Icon(
                                  Icons.cloud_upload_outlined,
                                  size: 15,
                                  color: Colors.amber.shade800,
                                ),
                              ),
                            if (currentUser?.isAdmin == true && event.username != null)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: AppColors.primary.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  event.username!,
                                  style: const TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: AppColors.primary,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),

                  // Círculo de estado a la DERECHA
                  IconButton(
                    icon: Icon(
                      event.isCompleted ? Icons.check_circle : Icons.radio_button_unchecked,
                      color: event.isCompleted ? Colors.green.shade600 : AppColors.textSecondary,
                      size: 26,
                    ),
                    tooltip: event.isCompleted ? 'Completado' : 'Pendiente',
                    onPressed: () => _toggleStatus(event),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
