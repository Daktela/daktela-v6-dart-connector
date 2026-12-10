import 'package:daktela_connector/daktela_connector.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const _rotatedToken = {'set-cookie': 'c_user=rotated; Path=/; HttpOnly'};

void main() {
  var connector = DaktelaConnector.instance;

  setUp(() {
    // Every test starts from a client that fails loudly, so state from a previous test can't leak in.
    connector.config = DaktelaConnectorConfig(url: 'example.test', httpClient: MockClient((_) async => throw StateError('No response configured')));
  });

  void respondWith(http.Response response, {DaktelaErrorMessages? errors}) {
    connector.config = DaktelaConnectorConfig(
      url: 'example.test',
      accessToken: 'old',
      httpClient: MockClient((_) async => response),
      errors: errors,
    );
  }

  group('custom httpClient', () {
    test('copyWith keeps the configured httpClient', () {
      var client = MockClient((_) async => http.Response('{}', 200));
      var config = DaktelaConnectorConfig(url: 'example.test', httpClient: client);
      expect(config.copyWith(accessToken: 'new').httpClient, same(client));
    });

    test('copyWith can replace the httpClient', () {
      var client = MockClient((_) async => http.Response('{}', 200));
      var replacement = MockClient((_) async => http.Response('{}', 200));
      var config = DaktelaConnectorConfig(url: 'example.test', httpClient: client);
      expect(config.copyWith(httpClient: replacement).httpClient, same(replacement));
    });

    test('the connector keeps using it after the server rotates the access token', () async {
      var requests = 0;
      var client = MockClient((_) async {
        requests++;
        return http.Response('{"result": null}', 200, headers: _rotatedToken);
      });
      connector.config = DaktelaConnectorConfig(url: 'example.test', accessToken: 'old', httpClient: client);

      await connector.get('users.json');
      expect(connector.config.accessToken, 'rotated');
      expect(connector.config.httpClient, same(client));

      await connector.get('users.json');
      expect(requests, 2);
    });
  });

  group('delete', () {
    test('returns an empty response on 204', () async {
      respondWith(http.Response('', 204));
      var response = await connector.delete('contacts/c1.json');
      expect(response.statusCode, 204);
      expect(response.result, isNull);
    });

    test('applies a rotated access token on 204', () async {
      respondWith(http.Response('', 204, headers: _rotatedToken));
      await connector.delete('contacts/c1.json');
      expect(connector.config.accessToken, 'rotated');
    });

    test('throws DaktelaUnauthorizedException on 401', () async {
      respondWith(http.Response('{"error": ["Unauthorized"]}', 401));
      await expectLater(connector.delete('contacts/c1.json'), throwsA(isA<DaktelaUnauthorizedException>().having((e) => e.message, 'message', 'Invalid credentials')));
    });

    test('throws DaktelaNotFoundException on 404', () async {
      respondWith(http.Response('{"error": ["Not found"]}', 404));
      await expectLater(connector.delete('contacts/missing.json'), throwsA(isA<DaktelaNotFoundException>().having((e) => e.message, 'message', 'Page not found')));
    });

    test('keeps the API error message', () async {
      respondWith(http.Response('{"error": {"name": "Record is locked"}, "result": null}', 400));
      await expectLater(
          connector.delete('contacts/c1.json'), throwsA(isA<DaktelaException>().having((e) => e.statusCode, 'statusCode', 400).having((e) => e.message, 'message', 'name: Record is locked')));
    });

    test('applies a rotated access token on an error response', () async {
      respondWith(http.Response('{"error": ["Record is locked"]}', 400, headers: _rotatedToken));
      await expectLater(connector.delete('contacts/c1.json'), throwsA(isA<DaktelaException>().having((e) => e.message, 'message', 'Record is locked')));
      expect(connector.config.accessToken, 'rotated');
    });

    test('treats a 200 response as success', () async {
      respondWith(http.Response('{"result": {"name": "c1"}}', 200));
      var response = await connector.delete('contacts/c1.json');
      expect(response.statusCode, 200);
      expect(response.result, {'name': 'c1'});
    });

    test('still reports a non-JSON error body as DaktelaException with its status code', () async {
      respondWith(http.Response('<html>Bad Gateway</html>', 502));
      await expectLater(
          connector.delete('contacts/c1.json'), throwsA(isA<DaktelaException>().having((e) => e.statusCode, 'statusCode', 502).having((e) => e.message, 'message', 'Something went wrong')));
    });
  });

  group('error messages', () {
    test('401 falls back to the default message when no custom errors are configured', () async {
      respondWith(http.Response('{"error": ["Unauthorized"]}', 401));
      await expectLater(connector.get('users.json'), throwsA(isA<DaktelaUnauthorizedException>().having((e) => e.message, 'message', 'Invalid credentials')));
    });

    test('404 falls back to the default message when no custom errors are configured', () async {
      respondWith(http.Response('{"error": ["Not found"]}', 404));
      await expectLater(connector.get('users/missing.json'), throwsA(isA<DaktelaNotFoundException>().having((e) => e.message, 'message', 'Page not found')));
    });

    test('a custom 401 message is still used', () async {
      respondWith(http.Response('{}', 401), errors: DaktelaErrorMessages(unauthorized: 'Log in again'));
      await expectLater(connector.get('users.json'), throwsA(isA<DaktelaUnauthorizedException>().having((e) => e.message, 'message', 'Log in again')));
    });

    test('a custom 404 message is still used', () async {
      respondWith(http.Response('{}', 404), errors: DaktelaErrorMessages(notFound: 'Gone'));
      await expectLater(connector.get('users.json'), throwsA(isA<DaktelaNotFoundException>().having((e) => e.message, 'message', 'Gone')));
    });
  });

  group('response bodies that are not a JSON object', () {
    test('a non-JSON 401 body is still DaktelaUnauthorizedException', () async {
      respondWith(http.Response('<html>Unauthorized</html>', 401));
      await expectLater(connector.get('users.json'), throwsA(isA<DaktelaUnauthorizedException>().having((e) => e.message, 'message', 'Invalid credentials')));
    });

    test('a non-JSON 200 body is DaktelaException, not a FormatException', () async {
      respondWith(http.Response('<html>Maintenance</html>', 200));
      await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>().having((e) => e.statusCode, 'statusCode', 200).having((e) => e.message, 'message', 'Something went wrong')));
    });

    test('a JSON array 200 body is DaktelaException, not a TypeError', () async {
      respondWith(http.Response('[1, 2]', 200));
      await expectLater(connector.post('tickets.json', payload: {}), throwsA(isA<DaktelaException>().having((e) => e.statusCode, 'statusCode', 200)));
    });

    test('a JSON array error body is DaktelaException with its status code', () async {
      respondWith(http.Response('[]', 502));
      await expectLater(connector.put('tickets/t1.json'), throwsA(isA<DaktelaException>().having((e) => e.statusCode, 'statusCode', 502).having((e) => e.message, 'message', 'Something went wrong')));
    });

    test('an empty 200 body is a success with no result', () async {
      respondWith(http.Response('', 200));
      var response = await connector.get('users.json');
      expect(response.statusCode, 200);
      expect(response.result, isNull);
    });

    test('an empty error body is DaktelaException with its status code', () async {
      respondWith(http.Response('', 500));
      await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>().having((e) => e.statusCode, 'statusCode', 500).having((e) => e.message, 'message', 'Something went wrong')));
    });

    test('a deeply nested error is DaktelaException, not a StackOverflowError, and keeps the levels it can read', () async {
      const depth = 200000;
      var nestedMap = '${'{"a":' * depth}"too deep"${'}' * depth}';
      // Maps and lists in turn: the error parser reads lists in maps and maps in lists.
      var nestedMapsAndLists = '${'{"a":[' * depth}"too deep"${']}' * depth}';
      for (var body in ['{"error": {"name": "Record is locked", "deep": $nestedMap}}', '{"error": ["Record is locked", $nestedMapsAndLists]}']) {
        respondWith(http.Response(body, 400));
        await expectLater(
          connector.get('users.json'),
          throwsA(isA<DaktelaException>().having((e) => e.statusCode, 'statusCode', 400).having((e) => e.message, 'message', allOf(contains('Record is locked'), isNot(contains('too deep'))))),
        );
      }
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('a 201 JSON body is still a success', () async {
      respondWith(http.Response('{"result": {"name": "t1"}}', 201));
      var response = await connector.post('tickets.json', payload: {'title': 'New'});
      expect(response.statusCode, 201);
      expect(response.result, {'name': 't1'});
    });
  });
}
