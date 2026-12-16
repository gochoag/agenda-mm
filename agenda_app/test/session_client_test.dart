import 'package:agenda_app/services/session_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late int avisos;
  SessionClient cliente(int codigo) => SessionClient(
        MockClient((_) async => http.Response('{}', codigo)),
        () async => avisos++,
      );
  final conToken = {'Authorization': 'Bearer abc'};

  setUp(() => avisos = 0);

  test('401 con sesión sin refresh avisa', () async {
    await cliente(401).get(Uri.parse('https://x/api/notes'), headers: conToken);
    await Future<void>.delayed(Duration.zero);
    expect(avisos, 1);
  });

  test('401 sin sesión (login con contraseña incorrecta) no avisa', () async {
    await cliente(401).post(Uri.parse('https://x/api/auth/login'));
    await Future<void>.delayed(Duration.zero);
    expect(avisos, 0);
  });

  test('200 no avisa', () async {
    await cliente(200).get(Uri.parse('https://x/api/notes'), headers: conToken);
    await Future<void>.delayed(Duration.zero);
    expect(avisos, 0);
  });

  test('401 con refresh exitoso reintenta con token nuevo y no cierra sesión', () async {
    String currentToken = 'old_tok';
    int calls = 0;

    final client = SessionClient(
      MockClient((req) async {
        calls++;
        if (req.headers['Authorization'] == 'Bearer old_tok') {
          return http.Response('{"code":"token_expired"}', 401);
        }
        expect(req.headers['Authorization'], 'Bearer new_tok');
        return http.Response('{"notes":[]}', 200);
      }),
      () async => avisos++,
      onRefreshToken: () async {
        currentToken = 'new_tok';
        return RefreshOutcome.refreshed;
      },
      getAccessToken: () => currentToken,
    );

    final res = await client.get(
      Uri.parse('https://x/api/notes'),
      headers: {'Authorization': 'Bearer old_tok'},
    );
    await Future<void>.delayed(Duration.zero);

    expect(res.statusCode, 200);
    expect(calls, 2);
    expect(avisos, 0);
  });

  test('401 cuando el refresh falla por error de red NO cierra sesión', () async {
    final client = SessionClient(
      MockClient((_) async => http.Response('{}', 401)),
      () async => avisos++,
      onRefreshToken: () async => RefreshOutcome.transientError,
      getAccessToken: () => 'old_tok',
    );

    await expectLater(
      () => client.get(Uri.parse('https://x/api/notes'), headers: conToken),
      throwsA(isA<TransientRefreshException>()),
    );
    await Future<void>.delayed(Duration.zero);
    expect(avisos, 0);
  });

  test('401 cuando el refresh es rechazado sí cierra sesión', () async {
    final client = SessionClient(
      MockClient((_) async => http.Response('{}', 401)),
      () async => avisos++,
      onRefreshToken: () async => RefreshOutcome.rejected,
      getAccessToken: () => 'old_tok',
    );

    final res = await client.get(Uri.parse('https://x/api/notes'), headers: conToken);
    await Future<void>.delayed(Duration.zero);
    expect(res.statusCode, 401);
    expect(avisos, 1);
  });
}
