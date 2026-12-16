import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/user.dart';
import '../models/calendar_event.dart';
import '../models/sticky_note.dart';
import '../models/app_version.dart';
import '../models/monthly_cover.dart';
import 'session_client.dart';

/// Error recuperable de red, timeout o indisponibilidad momentánea del servidor (502/503/504).
/// No debe cerrar sesión y permite guardar/encolar localmente para sincronizar después.
class ApiNetworkException implements Exception {
  final String message;
  final int? statusCode;
  ApiNetworkException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

/// La sesión fue rechazada por el servidor y ya se inició el retorno limpio al Login.
class ApiSessionExpiredException implements Exception {
  final String message;
  ApiSessionExpiredException([this.message = 'Tu sesión expiró. Inicia sesión nuevamente.']);

  @override
  String toString() => message;
}

/// Error funcional del servidor (400/403/404/429/500) con mensaje legible.
class ApiException implements Exception {
  final String message;
  final int statusCode;
  ApiException(this.message, this.statusCode);

  @override
  String toString() => message;
}

class ApiService {
  static final ApiService instance = ApiService._internal();
  ApiService._internal();

  static const Duration defaultTimeout = Duration(seconds: 15);
  static const Duration quickTimeout = Duration(seconds: 6);

  /// Lo asigna la app para volver al login cuando el servidor rechaza la sesión guardada.
  void Function(String reason)? onSessionExpired;

  final http.Client _rawClient = http.Client();
  late final http.Client _client = SessionClient(
    _rawClient,
    _expireSession,
    onRefreshToken: _tryRefreshToken,
    getAccessToken: () => _token,
  );

  Completer<RefreshOutcome>? _refreshInFlight;
  bool _isExpiring = false;

  Future<RefreshOutcome> _tryRefreshToken() async {
    if (_refreshInFlight != null) {
      return _refreshInFlight!.future;
    }

    final refresh = _refreshToken;
    if (refresh == null || refresh.isEmpty) {
      return RefreshOutcome.rejected;
    }

    final completer = Completer<RefreshOutcome>();
    _refreshInFlight = completer;

    try {
      final baseUrl = await getBaseUrl();
      final url = Uri.parse('$baseUrl/api/auth/refresh');
      final response = await _rawClient
          .post(
            url,
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'Authorization': 'Bearer $refresh',
            },
          )
          .timeout(const Duration(seconds: 12));

      if (response.statusCode == 200) {
        final body = _tryDecodeJson(response.bodyBytes);
        final newToken = body?['token'] as String?;
        final newRefresh = body?['refresh_token'] as String?;
        if (newToken != null && newToken.isNotEmpty) {
          _token = newToken;
          if (newRefresh != null && newRefresh.isNotEmpty) {
            _refreshToken = newRefresh;
          }
          if (body?['user'] is Map<String, dynamic>) {
            _currentUser = User.fromJson(body!['user'] as Map<String, dynamic>);
          }
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_keyToken, _token!);
          if (_refreshToken != null) {
            await prefs.setString(_keyRefreshToken, _refreshToken!);
          }
          if (_currentUser != null) {
            await prefs.setString(_keyUser, jsonEncode(_currentUser!.toJson()));
          }
          completer.complete(RefreshOutcome.refreshed);
          return RefreshOutcome.refreshed;
        }
        completer.complete(RefreshOutcome.transientError);
        return RefreshOutcome.transientError;
      }

      if (response.statusCode == 401 ||
          response.statusCode == 403 ||
          response.statusCode == 404 ||
          response.statusCode == 422) {
        completer.complete(RefreshOutcome.rejected);
        return RefreshOutcome.rejected;
      }

      // 5xx o 429 temporal: conservar sesión local
      completer.complete(RefreshOutcome.transientError);
      return RefreshOutcome.transientError;
    } catch (_) {
      // Sin red o timeout: conservar sesión local
      completer.complete(RefreshOutcome.transientError);
      return RefreshOutcome.transientError;
    } finally {
      _refreshInFlight = null;
    }
  }

  Future<void> _expireSession() async {
    if (_token == null || _isExpiring) return;
    _isExpiring = true;
    try {
      await logout();
      onSessionExpired?.call(
        'Tu sesión venció o fue cerrada desde el servidor. Vuelve a iniciar sesión.',
      );
    } finally {
      _isExpiring = false;
    }
  }

  static const String _defaultUrl = 'http://10.0.2.2:5000'; // Default para emulador
  static const String _keyToken = 'auth_token';
  static const String _keyRefreshToken = 'auth_refresh_token';
  static const String _keyUser = 'auth_user';
  static const String _keyBaseUrl = 'api_base_url';

  String? _token;
  String? _refreshToken;
  User? _currentUser;
  String? _baseUrl;

  User? get currentUser => _currentUser;
  String? get token => _token;
  String? get refreshToken => _refreshToken;
  bool get isAuthenticated => _token != null && _currentUser != null;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _token = prefs.getString(_keyToken);
    _refreshToken = prefs.getString(_keyRefreshToken);

    // Prioridad: 1. .env (API_BASE_URL) -> 2. SharedPreferences previo -> 3. _defaultUrl
    final envUrl = dotenv.env['API_BASE_URL']?.trim();
    if (envUrl != null && envUrl.isNotEmpty) {
      _baseUrl = envUrl.endsWith('/') ? envUrl.substring(0, envUrl.length - 1) : envUrl;
    } else {
      _baseUrl = prefs.getString(_keyBaseUrl) ?? _defaultUrl;
    }

    final userJsonStr = prefs.getString(_keyUser);
    if (userJsonStr != null) {
      try {
        _currentUser = User.fromJson(jsonDecode(userJsonStr));
      } catch (_) {
        _currentUser = null;
      }
    }
  }

  Future<String> getBaseUrl() async {
    if (_baseUrl != null) return _baseUrl!;
    final prefs = await SharedPreferences.getInstance();
    _baseUrl = prefs.getString(_keyBaseUrl) ?? _defaultUrl;
    return _baseUrl!;
  }

  Future<void> setBaseUrl(String url) async {
    String cleanUrl = url.trim();
    if (cleanUrl.endsWith('/')) {
      cleanUrl = cleanUrl.substring(0, cleanUrl.length - 1);
    }
    _baseUrl = cleanUrl;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyBaseUrl, cleanUrl);
  }

  Map<String, String> _headers({bool needsAuth = true}) {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    if (needsAuth && _token != null) {
      headers['Authorization'] = 'Bearer $_token';
    }
    return headers;
  }

  Map<String, dynamic>? _tryDecodeJson(List<int> bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map<String, dynamic>) return decoded;
      return null;
    } catch (_) {
      return null;
    }
  }

  bool _isTransientHttpStatus(int statusCode) {
    return statusCode == 502 ||
        statusCode == 503 ||
        statusCode == 504 ||
        statusCode == 520 ||
        statusCode == 521 ||
        statusCode == 522 ||
        statusCode == 523 ||
        statusCode == 524;
  }

  Future<http.Response> _safeRequest(
    Future<http.Response> Function() fn, {
    Duration timeout = defaultTimeout,
  }) async {
    try {
      final response = await fn().timeout(timeout);
      if (_isTransientHttpStatus(response.statusCode)) {
        throw ApiNetworkException(
          'El servidor no responde en este momento (${response.statusCode}).',
          statusCode: response.statusCode,
        );
      }
      return response;
    } on ApiNetworkException {
      rethrow;
    } on TransientRefreshException catch (e) {
      throw ApiNetworkException(e.message);
    } on TimeoutException {
      throw ApiNetworkException('Tiempo de espera agotado. Revisa tu conexión a internet.');
    } on SocketException {
      throw ApiNetworkException('Sin conexión a internet.');
    } on http.ClientException {
      throw ApiNetworkException('Se interrumpió la conexión con el servidor.');
    }
  }

  Never _throwHttpError(http.Response response, String fallback) {
    if (response.statusCode == 401) {
      throw ApiSessionExpiredException();
    }
    final body = _tryDecodeJson(response.bodyBytes);
    final msg = body?['error']?.toString();
    throw ApiException(
      (msg != null && msg.isNotEmpty) ? msg : '$fallback (${response.statusCode})',
      response.statusCode,
    );
  }

  static bool isNetworkError(Object error) {
    return error is ApiNetworkException ||
        error is TransientRefreshException ||
        error is SocketException ||
        error is TimeoutException ||
        error is http.ClientException;
  }

  // --- AUTH ---

  Future<Map<String, dynamic>> login(String username, String password) async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/auth/login');

    try {
      final response = await _client
          .post(
            url,
            headers: _headers(needsAuth: false),
            body: jsonEncode({'username': username, 'password': password}),
          )
          .timeout(defaultTimeout);

      final body = _tryDecodeJson(response.bodyBytes);

      if (response.statusCode == 200 && body != null) {
        _token = body['token'] as String?;
        _refreshToken = body['refresh_token'] as String?;
        _currentUser = User.fromJson(body['user'] as Map<String, dynamic>);

        final prefs = await SharedPreferences.getInstance();
        if (_token != null) await prefs.setString(_keyToken, _token!);
        if (_refreshToken != null) {
          await prefs.setString(_keyRefreshToken, _refreshToken!);
        } else {
          await prefs.remove(_keyRefreshToken);
        }
        await prefs.setString(_keyUser, jsonEncode(_currentUser!.toJson()));

        return {'success': true, 'user': _currentUser};
      } else if (response.statusCode >= 500) {
        return {
          'success': false,
          'error': 'El servidor está ocupado o reiniciándose. Inténtalo de nuevo en un momento.'
        };
      } else {
        return {
          'success': false,
          'error': body?['error'] ?? 'Error de autenticación (${response.statusCode})'
        };
      }
    } on TimeoutException {
      return {'success': false, 'error': 'Tiempo de espera agotado. Revisa tu conexión a internet.'};
    } on SocketException {
      return {'success': false, 'error': 'Sin conexión a internet. Verifica tus datos o Wi-Fi.'};
    } catch (_) {
      return {'success': false, 'error': 'No se pudo conectar con el servidor. Intenta de nuevo.'};
    }
  }

  Future<void> logout() async {
    _token = null;
    _refreshToken = null;
    _currentUser = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyToken);
    await prefs.remove(_keyRefreshToken);
    await prefs.remove(_keyUser);
  }

  // --- CALENDARIO ---

  Future<List<CalendarEvent>> getCalendarEvents({int? userId, String? month}) async {
    final baseUrl = await getBaseUrl();
    final params = <String>[];
    if (userId != null) params.add('user_id=$userId');
    if (month != null && month.isNotEmpty) params.add('month=$month');
    final query = params.isNotEmpty ? '?${params.join('&')}' : '';
    final url = Uri.parse('$baseUrl/api/calendar$query');

    final response = await _safeRequest(() => _client.get(url, headers: _headers()));
    if (response.statusCode == 200) {
      final body = _tryDecodeJson(response.bodyBytes);
      final list = body?['events'] as List? ?? [];
      return list.map((item) => CalendarEvent.fromJson(item as Map<String, dynamic>)).toList();
    }
    _throwHttpError(response, 'Error al cargar eventos');
  }

  Future<CalendarEvent> createCalendarEvent({
    required String detail,
    required String eventDate,
    String status = 'pendiente',
    int? userId,
    String? clientId,
  }) async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/calendar');

    final payload = <String, dynamic>{
      'detail': detail,
      'event_date': eventDate,
      'status': status,
    };
    if (userId != null) payload['user_id'] = userId;
    if (clientId != null && clientId.isNotEmpty) payload['client_id'] = clientId;

    final response = await _safeRequest(
      () => _client.post(url, headers: _headers(), body: jsonEncode(payload)),
    );

    if (response.statusCode == 201 || response.statusCode == 200) {
      final body = _tryDecodeJson(response.bodyBytes);
      if (body?['event'] is Map<String, dynamic>) {
        return CalendarEvent.fromJson(body!['event'] as Map<String, dynamic>);
      }
    }
    _throwHttpError(response, 'Error al crear evento');
  }

  Future<CalendarEvent> updateCalendarEvent(
    int id, {
    String? detail,
    String? eventDate,
    String? status,
  }) async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/calendar/$id');

    final payload = <String, dynamic>{};
    if (detail != null) payload['detail'] = detail;
    if (eventDate != null) payload['event_date'] = eventDate;
    if (status != null) payload['status'] = status;

    final response = await _safeRequest(
      () => _client.put(url, headers: _headers(), body: jsonEncode(payload)),
    );

    if (response.statusCode == 200) {
      final body = _tryDecodeJson(response.bodyBytes);
      if (body?['event'] is Map<String, dynamic>) {
        return CalendarEvent.fromJson(body!['event'] as Map<String, dynamic>);
      }
    }
    _throwHttpError(response, 'Error al actualizar evento');
  }

  Future<void> deleteCalendarEvent(int id) async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/calendar/$id');

    final response = await _safeRequest(() => _client.delete(url, headers: _headers()));
    if (response.statusCode != 200 && response.statusCode != 404) {
      _throwHttpError(response, 'Error al eliminar evento');
    }
  }

  // --- NOTAS ADHESIVAS ---

  Future<List<StickyNote>> getNotes({int? userId, String? month}) async {
    final baseUrl = await getBaseUrl();
    final params = <String>[];
    if (userId != null) params.add('user_id=$userId');
    if (month != null && month.isNotEmpty) params.add('month=$month');
    final query = params.isNotEmpty ? '?${params.join('&')}' : '';
    final url = Uri.parse('$baseUrl/api/notes$query');

    final response = await _safeRequest(() => _client.get(url, headers: _headers()));
    if (response.statusCode == 200) {
      final body = _tryDecodeJson(response.bodyBytes);
      final list = body?['notes'] as List? ?? [];
      return list.map((item) => StickyNote.fromJson(item as Map<String, dynamic>)).toList();
    }
    _throwHttpError(response, 'Error al cargar notas');
  }

  Future<StickyNote> createNote({
    required String content,
    String color = '#FFF59D',
    String fontFamily = 'handwriting',
    bool isPinned = false,
    String? monthYear,
    int? userId,
    String? clientId,
  }) async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/notes');

    final payload = <String, dynamic>{
      'content': content,
      'color': color,
      'font_family': fontFamily,
      'is_pinned': isPinned,
    };
    if (monthYear != null && monthYear.isNotEmpty) payload['month_year'] = monthYear;
    if (userId != null) payload['user_id'] = userId;
    if (clientId != null && clientId.isNotEmpty) payload['client_id'] = clientId;

    final response = await _safeRequest(
      () => _client.post(url, headers: _headers(), body: jsonEncode(payload)),
    );

    if (response.statusCode == 201 || response.statusCode == 200) {
      final body = _tryDecodeJson(response.bodyBytes);
      if (body?['note'] is Map<String, dynamic>) {
        return StickyNote.fromJson(body!['note'] as Map<String, dynamic>);
      }
    }
    _throwHttpError(response, 'Error al crear nota');
  }

  // --- CARÁTULAS MENSUALES (BULLET JOURNAL) ---

  Future<MonthlyCover> getMonthlyCover(
    String monthYear, {
    int? userId,
    Duration timeout = defaultTimeout,
  }) async {
    final baseUrl = await getBaseUrl();
    final params = <String>['month=$monthYear'];
    if (userId != null) params.add('user_id=$userId');
    final url = Uri.parse('$baseUrl/api/covers?${params.join('&')}');

    final response = await _safeRequest(
      () => _client.get(url, headers: _headers()),
      timeout: timeout,
    );
    if (response.statusCode == 200) {
      final body = _tryDecodeJson(response.bodyBytes);
      if (body != null) return MonthlyCover.fromJson(body);
    }
    _throwHttpError(response, 'Error al obtener carátula mensual');
  }

  Future<MonthlyCover> saveMonthlyCover(MonthlyCover cover) async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/covers');

    final response = await _safeRequest(
      () => _client.post(url, headers: _headers(), body: jsonEncode(cover.toJson())),
    );

    if (response.statusCode == 200) {
      final body = _tryDecodeJson(response.bodyBytes);
      if (body != null) return MonthlyCover.fromJson(body);
    }
    _throwHttpError(response, 'Error al guardar carátula');
  }

  Future<MonthlyCover> applyDefaultCover(String monthYear) async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/covers/default');

    final response = await _safeRequest(
      () => _client.post(
        url,
        headers: _headers(),
        body: jsonEncode({'month_year': monthYear}),
      ),
    );

    if (response.statusCode == 200 || response.statusCode == 201) {
      final body = _tryDecodeJson(response.bodyBytes);
      if (body != null) return MonthlyCover.fromJson(body);
    }
    _throwHttpError(response, 'Error al aplicar carátula por defecto');
  }

  Future<List<Map<String, dynamic>>> getCoverHistoryMonths() async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/covers/history');

    final response = await _safeRequest(() => _client.get(url, headers: _headers()));
    if (response.statusCode == 200) {
      final body = _tryDecodeJson(response.bodyBytes);
      final list = body?['months'] as List? ?? [];
      return list.cast<Map<String, dynamic>>();
    }
    return [];
  }

  Future<StickyNote> updateNote(
    int id, {
    String? content,
    String? color,
    String? fontFamily,
    bool? isPinned,
  }) async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/notes/$id');

    final payload = <String, dynamic>{};
    if (content != null) payload['content'] = content;
    if (color != null) payload['color'] = color;
    if (fontFamily != null) payload['font_family'] = fontFamily;
    if (isPinned != null) payload['is_pinned'] = isPinned;

    final response = await _safeRequest(
      () => _client.put(url, headers: _headers(), body: jsonEncode(payload)),
    );

    if (response.statusCode == 200) {
      final body = _tryDecodeJson(response.bodyBytes);
      if (body?['note'] is Map<String, dynamic>) {
        return StickyNote.fromJson(body!['note'] as Map<String, dynamic>);
      }
    }
    _throwHttpError(response, 'Error al actualizar nota');
  }

  Future<void> deleteNote(int id) async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/notes/$id');

    final response = await _safeRequest(() => _client.delete(url, headers: _headers()));
    if (response.statusCode != 200 && response.statusCode != 404) {
      _throwHttpError(response, 'Error al eliminar nota');
    }
  }

  // --- ADMINISTRACIÓN ---

  Future<List<User>> getAdminUsers() async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/admin/users');

    final response = await _safeRequest(() => _client.get(url, headers: _headers()));
    if (response.statusCode == 200) {
      final body = _tryDecodeJson(response.bodyBytes);
      final list = body?['users'] as List? ?? [];
      return list.map((item) => User.fromJson(item as Map<String, dynamic>)).toList();
    }
    _throwHttpError(response, 'Error al obtener lista de usuarios');
  }

  Future<User> createAdminUser({
    required String username,
    required String password,
    String role = 'coadmin',
  }) async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/admin/users');

    final response = await _safeRequest(
      () => _client.post(
        url,
        headers: _headers(),
        body: jsonEncode({
          'username': username,
          'password': password,
          'role': role,
        }),
      ),
    );

    if (response.statusCode == 201) {
      final body = _tryDecodeJson(response.bodyBytes);
      if (body?['user'] is Map<String, dynamic>) {
        return User.fromJson(body!['user'] as Map<String, dynamic>);
      }
    }
    _throwHttpError(response, 'Error al crear usuario');
  }

  Future<void> deleteAdminUser(int userId) async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/admin/users/$userId');

    final response = await _safeRequest(() => _client.delete(url, headers: _headers()));
    if (response.statusCode != 200) {
      _throwHttpError(response, 'Error al eliminar usuario');
    }
  }

  Future<void> changeUserPassword(int userId, String newPassword) async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/admin/users/$userId/password');

    final response = await _safeRequest(
      () => _client.put(
        url,
        headers: _headers(),
        body: jsonEncode({'new_password': newPassword}),
      ),
    );

    if (response.statusCode != 200) {
      _throwHttpError(response, 'Error al cambiar contraseña');
    }
  }

  Future<String> getAdminBackupRawJson() async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/admin/backup');

    final response = await _safeRequest(
      () => _client.get(url, headers: _headers()),
      timeout: const Duration(seconds: 30),
    );
    if (response.statusCode == 200) {
      return utf8.decode(response.bodyBytes);
    }
    _throwHttpError(response, 'Error al exportar copia de seguridad');
  }

  Future<Map<String, dynamic>> restoreAdminBackup(Map<String, dynamic> backupData) async {
    final baseUrl = await getBaseUrl();
    final url = Uri.parse('$baseUrl/api/admin/restore');

    final response = await _safeRequest(
      () => _client.post(url, headers: _headers(), body: jsonEncode(backupData)),
      timeout: const Duration(seconds: 30),
    );

    if (response.statusCode == 200) {
      final body = _tryDecodeJson(response.bodyBytes);
      if (body != null) return body;
    }
    _throwHttpError(response, 'Error en la restauración');
  }

  // Las versiones las publica el workflow .github/workflows/apk.yml como GitHub Releases (tag build-<versionCode>)
  static const String _latestReleaseUrl =
      'https://api.github.com/repos/gochoag/agenda-mm/releases/latest';

  Future<AppVersionInfo?> checkAppVersion({bool throwOnError = false}) async {
    try {
      final response = await _rawClient
          .get(
            Uri.parse(_latestReleaseUrl),
            headers: {
              'Accept': 'application/vnd.github+json',
              'User-Agent': 'AgendaMM-Android',
            },
          )
          .timeout(const Duration(seconds: 8));

      if (response.statusCode == 200) {
        final body = _tryDecodeJson(response.bodyBytes);
        if (body != null) return AppVersionInfo.fromGithubRelease(body);
      } else if (throwOnError) {
        throw ApiException('No se pudo consultar actualizaciones', response.statusCode);
      }
    } catch (e) {
      if (throwOnError) rethrow;
      // Sin red, límite de la API de GitHub o release sin APK: retorno silencioso
    }
    return null;
  }
}
