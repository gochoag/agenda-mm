import 'dart:io';
import 'package:agenda_app/models/calendar_event.dart';
import 'package:agenda_app/models/sticky_note.dart';
import 'package:agenda_app/services/api_service.dart';
import 'package:agenda_app/services/offline_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeSyncGateway implements SyncApiGateway {
  bool online = true;
  bool dropAfterSave = false;
  int _nextNoteId = 100;
  int _nextEventId = 500;
  final List<StickyNote> serverNotes = [];
  final List<CalendarEvent> serverEvents = [];
  int createNoteCalls = 0;

  void _checkOnline() {
    if (!online) {
      throw ApiNetworkException('Sin conexión a internet.');
    }
  }

  @override
  Future<List<StickyNote>> getNotes({int? userId}) async {
    _checkOnline();
    return List<StickyNote>.from(serverNotes);
  }

  @override
  Future<StickyNote> createNote({
    required String content,
    required String color,
    required String fontFamily,
    required bool isPinned,
    String? monthYear,
    String? clientId,
  }) async {
    createNoteCalls++;
    _checkOnline();
    // Simular idempotencia del backend por clientId
    if (clientId != null) {
      final existing = serverNotes.where((n) => n.clientId == clientId).firstOrNull;
      if (existing != null) return existing;
    }
    final note = StickyNote(
      id: _nextNoteId++,
      userId: 1,
      content: content,
      color: color,
      fontFamily: fontFamily,
      isPinned: isPinned,
      monthYear: monthYear,
      clientId: clientId,
    );
    serverNotes.add(note);
    if (dropAfterSave) {
      dropAfterSave = false;
      throw ApiNetworkException('Se cortó la conexión justo después de guardar');
    }
    return note;
  }

  @override
  Future<StickyNote> updateNote(
    int id, {
    String? content,
    String? color,
    String? fontFamily,
    bool? isPinned,
  }) async {
    _checkOnline();
    final idx = serverNotes.indexWhere((n) => n.id == id);
    if (idx < 0) throw ApiException('Nota no encontrada', 404);
    final updated = serverNotes[idx].copyWith(
      content: content,
      color: color,
      fontFamily: fontFamily,
      isPinned: isPinned,
      pendingSync: false,
    );
    serverNotes[idx] = updated;
    return updated;
  }

  @override
  Future<void> deleteNote(int id) async {
    _checkOnline();
    serverNotes.removeWhere((n) => n.id == id);
  }

  @override
  Future<List<CalendarEvent>> getCalendarEvents({int? userId}) async {
    _checkOnline();
    return List<CalendarEvent>.from(serverEvents);
  }

  @override
  Future<CalendarEvent> createCalendarEvent({
    required String detail,
    required String eventDate,
    String status = 'pendiente',
    String? clientId,
  }) async {
    _checkOnline();
    if (clientId != null) {
      final existing = serverEvents.where((e) => e.clientId == clientId).firstOrNull;
      if (existing != null) return existing;
    }
    final ev = CalendarEvent(
      id: _nextEventId++,
      userId: 1,
      detail: detail,
      eventDate: eventDate,
      status: status,
      clientId: clientId,
    );
    serverEvents.add(ev);
    return ev;
  }

  @override
  Future<CalendarEvent> updateCalendarEvent(
    int id, {
    String? detail,
    String? eventDate,
    String? status,
  }) async {
    _checkOnline();
    final idx = serverEvents.indexWhere((e) => e.id == id);
    if (idx < 0) throw ApiException('Evento no encontrado', 404);
    final updated = serverEvents[idx].copyWith(
      detail: detail,
      eventDate: eventDate,
      status: status,
      pendingSync: false,
    );
    serverEvents[idx] = updated;
    return updated;
  }

  @override
  Future<void> deleteCalendarEvent(int id) async {
    _checkOnline();
    serverEvents.removeWhere((e) => e.id == id);
  }
}

void main() {
  late Directory tempDir;
  late _FakeSyncGateway gateway;
  late OfflineSyncService service;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agenda_offline_test_');
    gateway = _FakeSyncGateway();
    service = OfflineSyncService.forTest(api: gateway, storageDirectory: tempDir);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('guardar nota sin internet persiste en disco y se sincroniza al volver la red', () async {
    gateway.online = false;

    final saved = await service.saveNewNote(
      userId: 1,
      content: 'Saldo 1500',
      color: '#FFF59D',
      fontFamily: 'mono',
      isPinned: true,
    );

    expect(saved.synced, false);
    expect(saved.item.id, lessThan(0));
    expect(saved.item.pendingSync, true);

    // Simular cierre y reapertura de la app creando otra instancia sobre el mismo directorio
    final restarted = OfflineSyncService.forTest(api: gateway, storageDirectory: tempDir);
    final cachedBefore = await restarted.loadCachedNotes(1);
    expect(cachedBefore.length, 1);
    expect(cachedBefore.first.content, 'Saldo 1500');

    // Vuelve el internet
    gateway.online = true;
    final flushed = await restarted.flushQueue(1);
    expect(flushed, true);
    expect(gateway.serverNotes.length, 1);

    final cachedAfter = await restarted.loadCachedNotes(1);
    expect(cachedAfter.length, 1);
    expect(cachedAfter.first.id, greaterThan(0));
    expect(cachedAfter.first.pendingSync, false);
  });

  test('corte de internet justo después de guardar en servidor no duplica la nota', () async {
    gateway.online = true;
    gateway.dropAfterSave = true;

    final res = await service.saveNewNote(
      userId: 1,
      content: 'Pago urgente',
      color: '#FFCDD2',
      fontFamily: 'clean',
      isPinned: false,
    );
    expect(res.synced, false);
    expect(gateway.serverNotes.length, 1);

    // Al reintentar, el mismo client_id evita duplicados
    final flushed = await service.flushQueue(1);
    expect(flushed, true);
    expect(gateway.serverNotes.length, 1);
    expect(gateway.createNoteCalls, 2);

    final cached = await service.loadCachedNotes(1);
    expect(cached.length, 1);
    expect(cached.first.id, gateway.serverNotes.first.id);
    expect(cached.first.pendingSync, false);
  });

  test('editar y eliminar nota offline compacta la cola sin llamadas innecesarias', () async {
    gateway.online = false;

    final created = await service.saveNewNote(
      userId: 1,
      content: 'Borrador 1',
      color: '#FFF59D',
      fontFamily: 'handwriting',
      isPinned: false,
    );

    await service.saveUpdatedNote(
      userId: 1,
      original: created.item,
      content: 'Borrador editado',
      color: '#B3E5FC',
      fontFamily: 'clean',
      isPinned: true,
    );

    final queueAfterEdit = await service.loadQueue(1);
    expect(queueAfterEdit.length, 1);
    expect(queueAfterEdit.first.payload['content'], 'Borrador editado');

    await service.deleteNoteOfflineFirst(userId: 1, noteId: created.item.id);
    final queueAfterDelete = await service.loadQueue(1);
    expect(queueAfterDelete, isEmpty);
    expect(await service.loadCachedNotes(1), isEmpty);
  });

  test('evento creado offline remapea su ID de notificación al sincronizar', () async {
    gateway.online = false;
    int? mappedOldId;
    int? mappedNewId;

    service.onEventIdMapped = (oldId, synced) async {
      mappedOldId = oldId;
      mappedNewId = synced.id;
    };

    final created = await service.saveNewEvent(
      userId: 1,
      detail: 'Reunión importante',
      eventDate: '2026-12-25T10:00:00',
    );
    expect(created.synced, false);
    expect(created.item.id, lessThan(0));

    gateway.online = true;
    final flushed = await service.flushQueue(1);
    expect(flushed, true);
    expect(mappedOldId, created.item.id);
    expect(mappedNewId, greaterThan(0));
  });
}
