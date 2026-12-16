import 'dart:async';
import 'package:http/http.dart' as http;

enum RefreshOutcome {
  refreshed,
  rejected,
  transientError,
}

class TransientRefreshException implements Exception {
  final String message;
  TransientRefreshException([this.message = 'Sin conexión para renovar la sesión']);

  @override
  String toString() => message;
}

/// Cliente HTTP que intercepta respuestas 401 en peticiones autenticadas:
/// 1. Si hay callback de renovación (refresh token), intenta renovar silenciosamente y reintentar la petición.
/// 2. Si el fallo al renovar es de red/servidor temporal, NO cierra la sesión del usuario.
/// 3. Solo cuando la sesión fue rechazada de verdad (sin refresh válido o revocada), notifica [_onSessionRejected].
/// Las peticiones sin token (el login) nunca disparan cierre de sesión.
class SessionClient extends http.BaseClient {
  SessionClient(
    this._inner,
    this._onSessionRejected, {
    this.onRefreshToken,
    this.getAccessToken,
  });

  final http.Client _inner;
  final Future<void> Function() _onSessionRejected;
  final Future<RefreshOutcome> Function()? onRefreshToken;
  final String? Function()? getAccessToken;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bool hasAuth = request.headers.containsKey('Authorization');
    final _RequestSnapshot? snapshot =
        (hasAuth && onRefreshToken != null && request is http.Request)
            ? _RequestSnapshot.from(request)
            : null;

    final response = await _inner.send(request);
    if (response.statusCode != 401 || !hasAuth) {
      return response;
    }

    if (onRefreshToken != null) {
      final outcome = await onRefreshToken!();
      if (outcome == RefreshOutcome.refreshed && snapshot != null) {
        unawaited(response.stream.drain<void>().catchError((_) {}));
        final retryRequest = snapshot.rebuildWithToken(getAccessToken?.call());
        final retryResponse = await _inner.send(retryRequest);
        if (retryResponse.statusCode == 401) {
          unawaited(_onSessionRejected());
        }
        return retryResponse;
      }

      if (outcome == RefreshOutcome.transientError) {
        unawaited(response.stream.drain<void>().catchError((_) {}));
        throw TransientRefreshException();
      }
    }

    unawaited(_onSessionRejected());
    return response;
  }
}

class _RequestSnapshot {
  final String method;
  final Uri url;
  final Map<String, String> headers;
  final List<int> bodyBytes;

  _RequestSnapshot({
    required this.method,
    required this.url,
    required this.headers,
    required this.bodyBytes,
  });

  factory _RequestSnapshot.from(http.Request req) {
    return _RequestSnapshot(
      method: req.method,
      url: req.url,
      headers: Map<String, String>.from(req.headers),
      bodyBytes: List<int>.from(req.bodyBytes),
    );
  }

  http.Request rebuildWithToken(String? newToken) {
    final cloned = http.Request(method, url);
    cloned.headers.addAll(headers);
    if (newToken != null && newToken.isNotEmpty) {
      cloned.headers['Authorization'] = 'Bearer $newToken';
    }
    cloned.bodyBytes = bodyBytes;
    return cloned;
  }
}
