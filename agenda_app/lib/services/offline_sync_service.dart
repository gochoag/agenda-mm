import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/calendar_event.dart';
import '../models/monthly_cover.dart';
import '../models/sticky_note.dart';
import 'api_service.dart';
import 'device_channel.dart';

/// Contrato mínimo de API usado por [OfflineSyncService] (facilita pruebas unitarias).
abstract class SyncApiGateway {
  Future<List<StickyNote>> getNotes({int? userId});
  Future<StickyNote> createNote({
    required String content,
    required String color,
    required String fontFamily,
    required bool isPinned,
    String? monthYear,
    String? clientId,
  });
  Future<StickyNote> updateNote(
    int id, {
    String? content,
    String? color,
    String? fontFamily,
    bool? isPinned,
  });
  Future<void> deleteNote(int id);

  Future<List<CalendarEvent>> getCalendarEvents({int? userId});
  Future<CalendarEvent> createCalendarEvent({
    required String detail,
    required String eventDate,
    String status,
    String? clientId,
  });
  Future<CalendarEvent> updateCalendarEvent(
    int id, {
    String? detail,
    String? eventDate,
    String? status,
  });
  Future<void> deleteCalendarEvent(int id);
}

class _DefaultSyncApiGateway implements SyncApiGateway {
  @override
  Future<List<StickyNote>> getNotes({int? userId}) =>
      ApiService.instance.getNotes(userId: userId);

  @override
  Future<StickyNote> createNote({
    required String content,
    required String color,
    required String fontFamily,
    required bool isPinned,
    String? monthYear,
    String? clientId,
  }) =>
      ApiService.instance.createNote(
        content: content,
        color: color,
        fontFamily: fontFamily,
        isPinned: isPinned,
        monthYear: monthYear,
        clientId: clientId,
      );

  @override
  Future<StickyNote> updateNote(
    int id, {
    String? content,
    String? color,
    String? fontFamily,
    bool? isPinned,
  }) =>
      ApiService.instance.updateNote(
        id,
        content: content,
        color: color,
        fontFamily: fontFamily,
        isPinned: isPinned,
      );

  @override
  Future<void> deleteNote(int id) => ApiService.instance.deleteNote(id);

  @override
  Future<List<CalendarEvent>> getCalendarEvents({int? userId}) =>
      ApiService.instance.getCalendarEvents(userId: userId);

  @override
  Future<CalendarEvent> createCalendarEvent({
    required String detail,
    required String eventDate,
    String status = 'pendiente',
    String? clientId,
  }) =>
      ApiService.instance.createCalendarEvent(
        detail: detail,
        eventDate: eventDate,
        status: status,
        clientId: clientId,
      );

  @override
  Future<CalendarEvent> updateCalendarEvent(
    int id, {
    String? detail,
    String? eventDate,
    String? status,
  }) =>
      ApiService.instance.updateCalendarEvent(
        id,
        detail: detail,
        eventDate: eventDate,
        status: status,
      );

  @override
  Future<void> deleteCalendarEvent(int id) => ApiService.instance.deleteCalendarEvent(id);
}

class PendingSyncOp {
  final String opId;
  final String type; // create_note, update_note, delete_note, create_event, update_event, delete_event
  final int targetId;
  final String? clientId;
  final Map<String, dynamic> payload;
  final String createdAt;

  PendingSyncOp({
    required this.opId,
    required this.type,
    required this.targetId,
    this.clientId,
    required this.payload,
    required this.createdAt,
  });

  PendingSyncOp copyWith({
    int? targetId,
    Map<String, dynamic>? payload,
  }) {
    return PendingSyncOp(
      opId: opId,
      type: type,
      targetId: targetId ?? this.targetId,
      clientId: clientId,
      payload: payload ?? this.payload,
      createdAt: createdAt,
    );
  }

  factory PendingSyncOp.fromJson(Map<String, dynamic> json) {
    return PendingSyncOp(
      opId: json['op_id'] as String,
      type: json['type'] as String,
      targetId: json['target_id'] as int,
      clientId: json['client_id'] as String?,
      payload: Map<String, dynamic>.from(json['payload'] as Map? ?? const {}),
      createdAt: json['created_at'] as String? ?? DateTime.now().toIso8601String(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'op_id': opId,
      'type': type,
      'target_id': targetId,
      'client_id': clientId,
      'payload': payload,
      'created_at': createdAt,
    };
  }
}

class OfflineSaveResult<T> {
  final T item;
  final bool synced;
  OfflineSaveResult({required this.item, required this.synced});
}

class OfflineListResult<T> {
  final List<T> items;
  final bool fromCache;
  OfflineListResult({required this.items, required this.fromCache});
}

/// Servicio Offline-First para Notas Adhesivas, Eventos del Calendario y Carátula Mensual.
/// - Guarda primero en disco de forma atómica (.tmp -> rename) para nunca perder datos.
/// - Mantiene una cola FIFO persistente por usuario con client_id único (idempotencia).
/// - Sincroniza automáticamente al recuperar internet, al abrir la app o al refrescar.
class OfflineSyncService {
  static final OfflineSyncService instance = OfflineSyncService._internal();

  OfflineSyncService._internal({
    SyncApiGateway? api,
    Directory? storageDirectory,
  })  : _api = api ?? _DefaultSyncApiGateway(),
        _customDir = storageDirectory;

  /// Constructor dedicado a pruebas unitarias.
  @visibleForTesting
  factory OfflineSyncService.forTest({
    required SyncApiGateway api,
    required Directory storageDirectory,
  }) {
    return OfflineSyncService._internal(api: api, storageDirectory: storageDirectory);
  }

  final SyncApiGateway _api;
  final Directory? _customDir;
  final Random _random = Random.secure();

  final ValueNotifier<int> pendingCountNotifier = ValueNotifier<int>(0);
  final ValueNotifier<bool> isOnlineNotifier = ValueNotifier<bool>(true);
  final ValueNotifier<int> syncRevisionNotifier = ValueNotifier<int>(0);

  /// Callback opcional para actualizar el ID de notificación cuando un evento offline recibe su ID del servidor.
  Future<void> Function(int oldLocalId, CalendarEvent syncedEvent)? onEventIdMapped;

  StreamSubscription<bool>? _connectivitySub;
  Future<bool>? _flushInFlight;
  int? _activeUserId;

  Future<Directory> _getDir() async {
    if (_customDir != null) return _customDir;
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}agenda_offline');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> _notesFile(int userId) async {
    final dir = await _getDir();
    return File('${dir.path}${Platform.pathSeparator}notes_$userId.json');
  }

  Future<File> _eventsFile(int userId) async {
    final dir = await _getDir();
    return File('${dir.path}${Platform.pathSeparator}events_$userId.json');
  }

  Future<File> _queueFile(int userId) async {
    final dir = await _getDir();
    return File('${dir.path}${Platform.pathSeparator}queue_$userId.json');
  }

  Future<File> _coverFile(int userId, String monthYear) async {
    final dir = await _getDir();
    final safeMonth = monthYear.replaceAll(RegExp(r'[^0-9\-]'), '');
    return File('${dir.path}${Platform.pathSeparator}cover_${userId}_$safeMonth.json');
  }

  Future<void> _writeJsonAtomic(File file, Object data) async {
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    if (await file.exists()) {
      try {
        await tmp.rename(file.path);
        return;
      } catch (_) {
        // En algunos dispositivos Windows/FAT rename sobre archivo existente requiere overwrite manual
        await file.writeAsString(jsonEncode(data), flush: true);
        if (await tmp.exists()) {
          try {
            await tmp.delete();
          } catch (_) {}
        }
        return;
      }
    }
    await tmp.rename(file.path);
  }

  Future<dynamic> _readJsonSafe(File file) async {
    try {
      if (!await file.exists()) return null;
      final content = await file.readAsString();
      if (content.trim().isEmpty) return null;
      return jsonDecode(content);
    } catch (e) {
      debugPrint('[OfflineSync] Error leyendo ${file.path}: $e');
      return null;
    }
  }

  String _generateClientId(String prefix) {
    final now = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final randA = _random.nextInt(1 << 30).toRadixString(36);
    final randB = _random.nextInt(1 << 30).toRadixString(36);
    return '${prefix}_${now}_${randA}_$randB';
  }

  int _generateTempId(Set<int> existingIds) {
    for (int i = 0; i < 100; i++) {
      final candidate = -(100000 + _random.nextInt(800000));
      if (!existingIds.contains(candidate)) return candidate;
    }
    return -(DateTime.now().millisecondsSinceEpoch % 899999 + 100000);
  }

  /// Activa la escucha nativa de conectividad para el usuario autenticado actual.
  Future<void> startMonitoring(int userId) async {
    _activeUserId = userId;
    await refreshPendingCount(userId);
    isOnlineNotifier.value = await DeviceChannel.isNetworkConnected();

    await _connectivitySub?.cancel();
    _connectivitySub = DeviceChannel.connectivityStream().listen((connected) {
      final wasOffline = !isOnlineNotifier.value;
      isOnlineNotifier.value = connected;
      if (connected && (wasOffline || pendingCountNotifier.value > 0)) {
        final uid = _activeUserId;
        if (uid != null) {
          unawaited(flushQueue(uid));
        }
      }
    });
  }

  Future<void> stopMonitoring() async {
    _activeUserId = null;
    await _connectivitySub?.cancel();
    _connectivitySub = null;
    pendingCountNotifier.value = 0;
  }

  Future<List<PendingSyncOp>> loadQueue(int userId) async {
    final raw = await _readJsonSafe(await _queueFile(userId));
    if (raw is! List) return [];
    return raw
        .whereType<Map>()
        .map((m) => PendingSyncOp.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  Future<void> _saveQueue(int userId, List<PendingSyncOp> ops) async {
    await _writeJsonAtomic(
      await _queueFile(userId),
      ops.map((o) => o.toJson()).toList(),
    );
    if (_activeUserId == null || _activeUserId == userId) {
      pendingCountNotifier.value = ops.length;
    }
  }

  Future<int> refreshPendingCount(int userId) async {
    final ops = await loadQueue(userId);
    if (_activeUserId == null || _activeUserId == userId) {
      pendingCountNotifier.value = ops.length;
    }
    return ops.length;
  }

  // =========================================================================
  // CARÁTULA MENSUAL (CACHÉ LOCAL)
  // =========================================================================

  Future<MonthlyCover?> loadCachedCover(int userId, String monthYear) async {
    final raw = await _readJsonSafe(await _coverFile(userId, monthYear));
    if (raw is Map) {
      try {
        return MonthlyCover.fromJson(Map<String, dynamic>.from(raw));
      } catch (_) {}
    }
    return null;
  }

  Future<void> saveCachedCover(int userId, MonthlyCover cover) async {
    final json = cover.toJson();
    json['exists'] = cover.exists;
    await _writeJsonAtomic(await _coverFile(userId, cover.monthYear), json);
  }

  // =========================================================================
  // NOTAS ADHESIVAS
  // =========================================================================

  Future<List<StickyNote>> loadCachedNotes(int userId) async {
    final raw = await _readJsonSafe(await _notesFile(userId));
    if (raw is! List) return [];
    final notes = raw
        .whereType<Map>()
        .map((m) => StickyNote.fromJson(Map<String, dynamic>.from(m)))
        .toList();
    return _sortNotes(notes);
  }

  Future<void> _saveCachedNotes(int userId, List<StickyNote> notes) async {
    await _writeJsonAtomic(
      await _notesFile(userId),
      _sortNotes(notes).map((n) => n.toJson()).toList(),
    );
  }

  List<StickyNote> _sortNotes(List<StickyNote> notes) {
    final sorted = List<StickyNote>.from(notes);
    sorted.sort((a, b) {
      if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
      final aDate = a.updatedAt ?? a.createdAt ?? '';
      final bDate = b.updatedAt ?? b.createdAt ?? '';
      final cmp = bDate.compareTo(aDate);
      if (cmp != 0) return cmp;
      return b.id.compareTo(a.id);
    });
    return sorted;
  }

  /// Sincroniza primero pendientes, consulta el VPS y devuelve la lista actualizada.
  /// Si no hay red o falla el servidor temporalmente, devuelve la copia local sin lanzar error.
  Future<OfflineListResult<StickyNote>> fetchNotes({
    required int userId,
    int? filterUserId,
  }) async {
    await flushQueue(userId);
    try {
      final remote = await _api.getNotes(userId: filterUserId);
      isOnlineNotifier.value = true;

      final remainingOps = await loadQueue(userId);
      final merged = _overlayPendingNoteOps(remote, remainingOps, filterUserId: filterUserId);

      if (filterUserId == null) {
        await _saveCachedNotes(userId, merged);
      }
      return OfflineListResult(items: _sortNotes(merged), fromCache: false);
    } catch (e) {
      if (ApiService.isNetworkError(e)) {
        isOnlineNotifier.value = false;
        var cached = await loadCachedNotes(userId);
        if (filterUserId != null) {
          cached = cached.where((n) => n.userId == filterUserId).toList();
        }
        return OfflineListResult(items: cached, fromCache: true);
      }
      rethrow;
    }
  }

  List<StickyNote> _overlayPendingNoteOps(
    List<StickyNote> base,
    List<PendingSyncOp> ops, {
    int? filterUserId,
  }) {
    final map = <int, StickyNote>{for (final n in base) n.id: n};
    final existingClientIds = {
      for (final n in base)
        if (n.clientId != null && n.clientId!.isNotEmpty) n.clientId!,
    };

    for (final op in ops) {
      if (op.type == 'create_note') {
        if (op.clientId != null && existingClientIds.contains(op.clientId)) {
          continue;
        }
        final noteUserId = op.payload['user_id'] as int? ?? 0;
        if (filterUserId != null && noteUserId != filterUserId) continue;
        map[op.targetId] = StickyNote(
          id: op.targetId,
          userId: noteUserId,
          username: op.payload['username'] as String?,
          content: op.payload['content'] as String? ?? '',
          color: op.payload['color'] as String? ?? '#FFF59D',
          fontFamily: op.payload['font_family'] as String? ?? 'handwriting',
          isPinned: op.payload['is_pinned'] as bool? ?? false,
          monthYear: op.payload['month_year'] as String?,
          clientId: op.clientId,
          pendingSync: true,
          createdAt: op.createdAt,
          updatedAt: op.createdAt,
        );
      } else if (op.type == 'update_note') {
        final existing = map[op.targetId];
        if (existing != null) {
          map[op.targetId] = existing.copyWith(
            content: op.payload['content'] as String?,
            color: op.payload['color'] as String?,
            fontFamily: op.payload['font_family'] as String?,
            isPinned: op.payload['is_pinned'] as bool?,
            pendingSync: true,
            updatedAt: op.createdAt,
          );
        }
      } else if (op.type == 'delete_note') {
        map.remove(op.targetId);
      }
    }

    return _sortNotes(map.values.toList());
  }

  /// Guarda una nota nueva primero en disco (cero pérdida de datos) y luego intenta subirla.
  Future<OfflineSaveResult<StickyNote>> saveNewNote({
    required int userId,
    String? username,
    required String content,
    required String color,
    required String fontFamily,
    required bool isPinned,
    String? monthYear,
    bool awaitSync = true,
  }) async {
    final cached = await loadCachedNotes(userId);
    final tempId = _generateTempId(cached.map((n) => n.id).toSet());
    final clientId = _generateClientId('note');
    final nowIso = DateTime.now().toUtc().toIso8601String();

    final localNote = StickyNote(
      id: tempId,
      userId: userId,
      username: username,
      content: content,
      color: color,
      fontFamily: fontFamily,
      isPinned: isPinned,
      monthYear: monthYear,
      clientId: clientId,
      pendingSync: true,
      createdAt: nowIso,
      updatedAt: nowIso,
    );

    // 1. Persistir inmediatamente en caché y cola antes de intentar la red
    await _saveCachedNotes(userId, [localNote, ...cached]);
    final queue = await loadQueue(userId);
    queue.add(
      PendingSyncOp(
        opId: _generateClientId('op'),
        type: 'create_note',
        targetId: tempId,
        clientId: clientId,
        payload: {
          'user_id': userId,
          'username': username,
          'content': content,
          'color': color,
          'font_family': fontFamily,
          'is_pinned': isPinned,
          'month_year': monthYear,
        },
        createdAt: nowIso,
      ),
    );
    await _saveQueue(userId, queue);

    if (!awaitSync) {
      return OfflineSaveResult(item: localNote, synced: false);
    }

    // 2. Intentar sincronizar de inmediato
    final flushed = await flushQueue(userId);
    if (flushed) {
      final updatedCache = await loadCachedNotes(userId);
      final synced = updatedCache.where((n) => n.clientId == clientId).firstOrNull;
      if (synced != null && !synced.pendingSync) {
        return OfflineSaveResult(item: synced, synced: true);
      }
    }
    return OfflineSaveResult(item: localNote, synced: false);
  }

  /// Actualiza una nota existente primero en disco y luego intenta sincronizar.
  Future<OfflineSaveResult<StickyNote>> saveUpdatedNote({
    required int userId,
    required StickyNote original,
    required String content,
    required String color,
    required String fontFamily,
    required bool isPinned,
    bool awaitSync = true,
  }) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final updatedLocal = original.copyWith(
      content: content,
      color: color,
      fontFamily: fontFamily,
      isPinned: isPinned,
      pendingSync: true,
      updatedAt: nowIso,
    );

    final cached = await loadCachedNotes(userId);
    final idx = cached.indexWhere((n) => n.id == original.id);
    if (idx >= 0) {
      cached[idx] = updatedLocal;
    } else {
      cached.insert(0, updatedLocal);
    }
    await _saveCachedNotes(userId, cached);

    final queue = await loadQueue(userId);
    if (original.id < 0) {
      final createIdx = queue.indexWhere(
        (o) => o.type == 'create_note' && o.targetId == original.id,
      );
      if (createIdx >= 0) {
        final mergedPayload = Map<String, dynamic>.from(queue[createIdx].payload)
          ..['content'] = content
          ..['color'] = color
          ..['font_family'] = fontFamily
          ..['is_pinned'] = isPinned;
        queue[createIdx] = queue[createIdx].copyWith(payload: mergedPayload);
      }
    } else {
      final updateIdx = queue.indexWhere(
        (o) => o.type == 'update_note' && o.targetId == original.id,
      );
      final payload = {
        'content': content,
        'color': color,
        'font_family': fontFamily,
        'is_pinned': isPinned,
      };
      if (updateIdx >= 0) {
        queue[updateIdx] = queue[updateIdx].copyWith(payload: payload);
      } else {
        queue.add(
          PendingSyncOp(
            opId: _generateClientId('op'),
            type: 'update_note',
            targetId: original.id,
            payload: payload,
            createdAt: nowIso,
          ),
        );
      }
    }
    await _saveQueue(userId, queue);

    if (!awaitSync) {
      return OfflineSaveResult(item: updatedLocal, synced: false);
    }

    final flushed = await flushQueue(userId);
    if (flushed) {
      final refreshed = await loadCachedNotes(userId);
      final synced = refreshed.where((n) => n.id == original.id).firstOrNull;
      if (synced != null && !synced.pendingSync) {
        return OfflineSaveResult(item: synced, synced: true);
      }
    }
    return OfflineSaveResult(item: updatedLocal, synced: false);
  }

  Future<bool> deleteNoteOfflineFirst({
    required int userId,
    required int noteId,
    bool awaitSync = true,
  }) async {
    final cached = await loadCachedNotes(userId);
    cached.removeWhere((n) => n.id == noteId);
    await _saveCachedNotes(userId, cached);

    final queue = await loadQueue(userId);
    if (noteId < 0) {
      queue.removeWhere(
        (o) => (o.type == 'create_note' || o.type == 'update_note') && o.targetId == noteId,
      );
      await _saveQueue(userId, queue);
      return true;
    }

    queue.removeWhere((o) => o.type == 'update_note' && o.targetId == noteId);
    final alreadyDeleting = queue.any((o) => o.type == 'delete_note' && o.targetId == noteId);
    if (!alreadyDeleting) {
      queue.add(
        PendingSyncOp(
          opId: _generateClientId('op'),
          type: 'delete_note',
          targetId: noteId,
          payload: const {},
          createdAt: DateTime.now().toUtc().toIso8601String(),
        ),
      );
    }
    await _saveQueue(userId, queue);

    if (!awaitSync) return false;
    return flushQueue(userId);
  }

  // =========================================================================
  // EVENTOS DEL CALENDARIO
  // =========================================================================

  Future<List<CalendarEvent>> loadCachedEvents(int userId) async {
    final raw = await _readJsonSafe(await _eventsFile(userId));
    if (raw is! List) return [];
    final events = raw
        .whereType<Map>()
        .map((m) => CalendarEvent.fromJson(Map<String, dynamic>.from(m)))
        .toList();
    return _sortEvents(events);
  }

  Future<void> _saveCachedEvents(int userId, List<CalendarEvent> events) async {
    await _writeJsonAtomic(
      await _eventsFile(userId),
      _sortEvents(events).map((e) => e.toJson()).toList(),
    );
  }

  List<CalendarEvent> _sortEvents(List<CalendarEvent> events) {
    final sorted = List<CalendarEvent>.from(events);
    sorted.sort((a, b) {
      final cmp = a.eventDate.compareTo(b.eventDate);
      if (cmp != 0) return cmp;
      return a.id.compareTo(b.id);
    });
    return sorted;
  }

  Future<OfflineListResult<CalendarEvent>> fetchEvents({
    required int userId,
    int? filterUserId,
  }) async {
    await flushQueue(userId);
    try {
      final remote = await _api.getCalendarEvents(userId: filterUserId);
      isOnlineNotifier.value = true;

      final remainingOps = await loadQueue(userId);
      final merged = _overlayPendingEventOps(remote, remainingOps, filterUserId: filterUserId);

      if (filterUserId == null) {
        await _saveCachedEvents(userId, merged);
      }
      return OfflineListResult(items: _sortEvents(merged), fromCache: false);
    } catch (e) {
      if (ApiService.isNetworkError(e)) {
        isOnlineNotifier.value = false;
        var cached = await loadCachedEvents(userId);
        if (filterUserId != null) {
          cached = cached.where((ev) => ev.userId == filterUserId).toList();
        }
        return OfflineListResult(items: cached, fromCache: true);
      }
      rethrow;
    }
  }

  List<CalendarEvent> _overlayPendingEventOps(
    List<CalendarEvent> base,
    List<PendingSyncOp> ops, {
    int? filterUserId,
  }) {
    final map = <int, CalendarEvent>{for (final ev in base) ev.id: ev};
    final existingClientIds = {
      for (final ev in base)
        if (ev.clientId != null && ev.clientId!.isNotEmpty) ev.clientId!,
    };

    for (final op in ops) {
      if (op.type == 'create_event') {
        if (op.clientId != null && existingClientIds.contains(op.clientId)) {
          continue;
        }
        final evUserId = op.payload['user_id'] as int? ?? 0;
        if (filterUserId != null && evUserId != filterUserId) continue;
        map[op.targetId] = CalendarEvent(
          id: op.targetId,
          userId: evUserId,
          username: op.payload['username'] as String?,
          detail: op.payload['detail'] as String? ?? '',
          eventDate: op.payload['event_date'] as String? ?? '',
          status: op.payload['status'] as String? ?? 'pendiente',
          clientId: op.clientId,
          pendingSync: true,
          createdAt: op.createdAt,
        );
      } else if (op.type == 'update_event') {
        final existing = map[op.targetId];
        if (existing != null) {
          map[op.targetId] = existing.copyWith(
            detail: op.payload['detail'] as String?,
            eventDate: op.payload['event_date'] as String?,
            status: op.payload['status'] as String?,
            pendingSync: true,
          );
        }
      } else if (op.type == 'delete_event') {
        map.remove(op.targetId);
      }
    }

    return _sortEvents(map.values.toList());
  }

  Future<OfflineSaveResult<CalendarEvent>> saveNewEvent({
    required int userId,
    String? username,
    required String detail,
    required String eventDate,
    String status = 'pendiente',
    bool awaitSync = true,
  }) async {
    final cached = await loadCachedEvents(userId);
    final tempId = _generateTempId(cached.map((e) => e.id).toSet());
    final clientId = _generateClientId('evt');
    final nowIso = DateTime.now().toUtc().toIso8601String();

    final localEvent = CalendarEvent(
      id: tempId,
      userId: userId,
      username: username,
      detail: detail,
      eventDate: eventDate,
      status: status,
      clientId: clientId,
      pendingSync: true,
      createdAt: nowIso,
    );

    await _saveCachedEvents(userId, [...cached, localEvent]);
    final queue = await loadQueue(userId);
    queue.add(
      PendingSyncOp(
        opId: _generateClientId('op'),
        type: 'create_event',
        targetId: tempId,
        clientId: clientId,
        payload: {
          'user_id': userId,
          'username': username,
          'detail': detail,
          'event_date': eventDate,
          'status': status,
        },
        createdAt: nowIso,
      ),
    );
    await _saveQueue(userId, queue);

    if (!awaitSync) {
      return OfflineSaveResult(item: localEvent, synced: false);
    }

    final flushed = await flushQueue(userId);
    if (flushed) {
      final refreshed = await loadCachedEvents(userId);
      final synced = refreshed.where((e) => e.clientId == clientId).firstOrNull;
      if (synced != null && !synced.pendingSync) {
        return OfflineSaveResult(item: synced, synced: true);
      }
    }
    return OfflineSaveResult(item: localEvent, synced: false);
  }

  Future<OfflineSaveResult<CalendarEvent>> saveUpdatedEvent({
    required int userId,
    required CalendarEvent original,
    String? detail,
    String? eventDate,
    String? status,
    bool awaitSync = true,
  }) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final updatedLocal = original.copyWith(
      detail: detail,
      eventDate: eventDate,
      status: status,
      pendingSync: true,
    );

    final cached = await loadCachedEvents(userId);
    final idx = cached.indexWhere((e) => e.id == original.id);
    if (idx >= 0) {
      cached[idx] = updatedLocal;
    } else {
      cached.add(updatedLocal);
    }
    await _saveCachedEvents(userId, cached);

    final queue = await loadQueue(userId);
    if (original.id < 0) {
      final createIdx = queue.indexWhere(
        (o) => o.type == 'create_event' && o.targetId == original.id,
      );
      if (createIdx >= 0) {
        final mergedPayload = Map<String, dynamic>.from(queue[createIdx].payload);
        if (detail != null) mergedPayload['detail'] = detail;
        if (eventDate != null) mergedPayload['event_date'] = eventDate;
        if (status != null) mergedPayload['status'] = status;
        queue[createIdx] = queue[createIdx].copyWith(payload: mergedPayload);
      }
    } else {
      final updateIdx = queue.indexWhere(
        (o) => o.type == 'update_event' && o.targetId == original.id,
      );
      final mergedPayload = <String, dynamic>{
        if (updateIdx >= 0) ...queue[updateIdx].payload,
        'detail': ?detail,
        'event_date': ?eventDate,
        'status': ?status,
      };
      if (updateIdx >= 0) {
        queue[updateIdx] = queue[updateIdx].copyWith(payload: mergedPayload);
      } else {
        queue.add(
          PendingSyncOp(
            opId: _generateClientId('op'),
            type: 'update_event',
            targetId: original.id,
            payload: mergedPayload,
            createdAt: nowIso,
          ),
        );
      }
    }
    await _saveQueue(userId, queue);

    if (!awaitSync) {
      return OfflineSaveResult(item: updatedLocal, synced: false);
    }

    final flushed = await flushQueue(userId);
    if (flushed) {
      final refreshed = await loadCachedEvents(userId);
      final synced = refreshed.where((e) => e.id == original.id).firstOrNull;
      if (synced != null && !synced.pendingSync) {
        return OfflineSaveResult(item: synced, synced: true);
      }
    }
    return OfflineSaveResult(item: updatedLocal, synced: false);
  }

  Future<bool> deleteEventOfflineFirst({
    required int userId,
    required int eventId,
    bool awaitSync = true,
  }) async {
    final cached = await loadCachedEvents(userId);
    cached.removeWhere((e) => e.id == eventId);
    await _saveCachedEvents(userId, cached);

    final queue = await loadQueue(userId);
    if (eventId < 0) {
      queue.removeWhere(
        (o) => (o.type == 'create_event' || o.type == 'update_event') && o.targetId == eventId,
      );
      await _saveQueue(userId, queue);
      return true;
    }

    queue.removeWhere((o) => o.type == 'update_event' && o.targetId == eventId);
    final alreadyDeleting = queue.any((o) => o.type == 'delete_event' && o.targetId == eventId);
    if (!alreadyDeleting) {
      queue.add(
        PendingSyncOp(
          opId: _generateClientId('op'),
          type: 'delete_event',
          targetId: eventId,
          payload: const {},
          createdAt: DateTime.now().toUtc().toIso8601String(),
        ),
      );
    }
    await _saveQueue(userId, queue);

    if (!awaitSync) return false;
    return flushQueue(userId);
  }

  // =========================================================================
  // MOTOR DE SINCRONIZACIÓN FIFO (CON MUTEX)
  // =========================================================================

  /// Intenta vaciar la cola de operaciones pendientes en orden FIFO.
  /// Devuelve `true` si la cola quedó completamente vacía.
  Future<bool> flushQueue(int userId) {
    if (_flushInFlight != null) {
      return _flushInFlight!;
    }
    final future = _doFlushQueue(userId);
    _flushInFlight = future;
    future.whenComplete(() {
      if (identical(_flushInFlight, future)) {
        _flushInFlight = null;
      }
    });
    return future;
  }

  Future<bool> _doFlushQueue(int userId) async {
    final queue = await loadQueue(userId);
    if (queue.isEmpty) {
      if (_activeUserId == null || _activeUserId == userId) {
        pendingCountNotifier.value = 0;
      }
      return true;
    }

    bool anySynced = false;

    while (queue.isNotEmpty) {
      final op = queue.first;
      try {
        await _executeOp(userId, op, queue);
        queue.removeAt(0);
        await _saveQueue(userId, queue);
        anySynced = true;
        isOnlineNotifier.value = true;
      } on ApiSessionExpiredException {
        // Sesión expirada: conservar toda la cola intacta para sincronizar tras re-login
        return false;
      } catch (e) {
        if (ApiService.isNetworkError(e)) {
          isOnlineNotifier.value = false;
          return false;
        }
        if (e is ApiException && (e.statusCode == 400 || e.statusCode == 403 || e.statusCode == 404)) {
          // Error definitivo del servidor (ej. registro ya borrado): descartar esta operación para no bloquear la cola
          debugPrint('[OfflineSync] Operación descartada por ${e.statusCode}: ${op.type} (${op.targetId})');
          queue.removeAt(0);
          await _saveQueue(userId, queue);
          anySynced = true;
          continue;
        }
        // Otro error inesperado (ej. 500 o 429): reintentar más tarde
        debugPrint('[OfflineSync] Error temporal procesando ${op.type}: $e');
        return false;
      }
    }

    if (anySynced) {
      syncRevisionNotifier.value++;
    }
    return queue.isEmpty;
  }

  Future<void> _executeOp(
    int userId,
    PendingSyncOp op,
    List<PendingSyncOp> queue,
  ) async {
    switch (op.type) {
      case 'create_note':
        final created = await _api.createNote(
          content: op.payload['content'] as String? ?? '',
          color: op.payload['color'] as String? ?? '#FFF59D',
          fontFamily: op.payload['font_family'] as String? ?? 'handwriting',
          isPinned: op.payload['is_pinned'] as bool? ?? false,
          monthYear: op.payload['month_year'] as String?,
          clientId: op.clientId,
        );
        final notes = await loadCachedNotes(userId);
        final idx = notes.indexWhere((n) => n.id == op.targetId);
        if (idx >= 0) {
          notes[idx] = created.copyWith(pendingSync: false);
        } else {
          notes.insert(0, created.copyWith(pendingSync: false));
        }
        await _saveCachedNotes(userId, notes);
        // Reemplazar referencias al tempId en operaciones posteriores
        for (int i = 1; i < queue.length; i++) {
          if (queue[i].targetId == op.targetId && queue[i].type.endsWith('_note')) {
            queue[i] = queue[i].copyWith(targetId: created.id);
          }
        }
        break;

      case 'update_note':
        final updated = await _api.updateNote(
          op.targetId,
          content: op.payload['content'] as String?,
          color: op.payload['color'] as String?,
          fontFamily: op.payload['font_family'] as String?,
          isPinned: op.payload['is_pinned'] as bool?,
        );
        final notes = await loadCachedNotes(userId);
        final idx = notes.indexWhere((n) => n.id == op.targetId);
        if (idx >= 0) {
          notes[idx] = updated.copyWith(pendingSync: false);
          await _saveCachedNotes(userId, notes);
        }
        break;

      case 'delete_note':
        await _api.deleteNote(op.targetId);
        final notes = await loadCachedNotes(userId);
        notes.removeWhere((n) => n.id == op.targetId);
        await _saveCachedNotes(userId, notes);
        break;

      case 'create_event':
        final created = await _api.createCalendarEvent(
          detail: op.payload['detail'] as String? ?? '',
          eventDate: op.payload['event_date'] as String? ?? '',
          status: op.payload['status'] as String? ?? 'pendiente',
          clientId: op.clientId,
        );
        final events = await loadCachedEvents(userId);
        final idx = events.indexWhere((e) => e.id == op.targetId);
        if (idx >= 0) {
          events[idx] = created.copyWith(pendingSync: false);
        } else {
          events.add(created.copyWith(pendingSync: false));
        }
        await _saveCachedEvents(userId, events);
        for (int i = 1; i < queue.length; i++) {
          if (queue[i].targetId == op.targetId && queue[i].type.endsWith('_event')) {
            queue[i] = queue[i].copyWith(targetId: created.id);
          }
        }
        if (onEventIdMapped != null) {
          await onEventIdMapped!(op.targetId, created);
        }
        break;

      case 'update_event':
        final updated = await _api.updateCalendarEvent(
          op.targetId,
          detail: op.payload['detail'] as String?,
          eventDate: op.payload['event_date'] as String?,
          status: op.payload['status'] as String?,
        );
        final events = await loadCachedEvents(userId);
        final idx = events.indexWhere((e) => e.id == op.targetId);
        if (idx >= 0) {
          events[idx] = updated.copyWith(pendingSync: false);
          await _saveCachedEvents(userId, events);
        }
        break;

      case 'delete_event':
        await _api.deleteCalendarEvent(op.targetId);
        final events = await loadCachedEvents(userId);
        events.removeWhere((e) => e.id == op.targetId);
        await _saveCachedEvents(userId, events);
        break;
    }
  }
}
