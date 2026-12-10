import 'dart:async';
import 'dart:io';

import 'package:daktela_connector/daktela_connector.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const _token = 'secret-access-token';

void main() {
  var connector = DaktelaConnector.instance;

  // Must stay the first test in this file: the connector keeps its default client for the life of the isolate.
  test('without a custom httpClient, one default client is created and reused', () async {
    var created = 0;
    await http.runWithClient(() async {
      connector.config = DaktelaConnectorConfig(url: 'example.test');
      await connector.get('users.json');
      await connector.post('tickets.json', payload: {});
      await connector.delete('tickets/t1.json');
    }, () {
      created++;
      return MockClient((request) async => request.method == 'DELETE' ? http.Response('', 204) : http.Response('{"result": null}', 200));
    });
    expect(created, 1);
  });

  group('transport errors', () {
    late List<String> logs;

    void failWith(Object Function(http.Request request) error, {DaktelaAuthType authType = DaktelaAuthType.header}) {
      logs = [];
      connector.config = DaktelaConnectorConfig(
        url: 'example.test',
        accessToken: _token,
        authType: authType,
        // ignore: only_throw_errors
        httpClient: MockClient((request) async => throw error(request)), // both Exceptions and Errors, on purpose
        logger: DaktelaLogger(callback: (message, {error, stackTrace}) => logs.add('$message $error')),
      );
    }

    var isTransportFailure = isA<DaktelaConnectionException>().having((e) => e.statusCode, 'statusCode', 0);

    test('a ClientException becomes a DaktelaConnectionException with status 0 and the default message', () async {
      failWith((request) => http.ClientException('Connection refused', request.url));
      await expectLater(connector.get('users.json'), throwsA(isTransportFailure.having((e) => e.message, 'message', 'Connection failed')));
    });

    test('the connection message can be customized', () async {
      connector.config = DaktelaConnectorConfig(
        url: 'example.test',
        httpClient: MockClient((request) async => throw http.ClientException('Connection refused', request.url)),
        errors: DaktelaErrorMessages(connection: 'You are offline'),
      );
      await expectLater(connector.get('users.json'), throwsA(isTransportFailure.having((e) => e.message, 'message', 'You are offline')));
    });

    test('a timeout is still reported as a timeout, not a connection failure', () async {
      connector.config = DaktelaConnectorConfig(url: 'example.test', timeout: Duration.zero, httpClient: MockClient((_) => Completer<http.Response>().future));
      await expectLater(
          connector.get('users.json'), throwsA(isA<DaktelaException>().having((e) => e, 'type', isNot(isA<DaktelaConnectionException>())).having((e) => e.message, 'message', 'Time limit exceeded')));
    });

    test('socket and TLS failures from a custom client are wrapped too', () async {
      failWith((_) => const SocketException('Network is unreachable'));
      await expectLater(connector.post('tickets.json', payload: {}), throwsA(isTransportFailure));
      failWith((_) => const HandshakeException('CERTIFICATE_VERIFY_FAILED'));
      await expectLater(connector.put('tickets/t1.json'), throwsA(isTransportFailure));
      failWith((_) => const SocketException('Connection reset'));
      await expectLater(connector.delete('tickets/t1.json'), throwsA(isTransportFailure));
    });

    test('the failure is logged without the access token', () async {
      failWith((request) => http.ClientException('Connection refused', request.url), authType: DaktelaAuthType.queryParam);
      await expectLater(connector.get('users.json'), throwsA(isTransportFailure));
      expect(logs.join('\n'), contains('Connection refused'));
      expect(logs.join('\n'), isNot(contains(_token)));
    });

    test('programming errors are not wrapped', () async {
      failWith((_) => StateError('bug in a custom client'));
      await expectLater(connector.get('users.json'), throwsA(isA<StateError>()));
    });

    test('HTTP error responses keep their own exception types', () async {
      connector.config = DaktelaConnectorConfig(url: 'example.test', httpClient: MockClient((_) async => http.Response('{}', 401)));
      await expectLater(connector.get('users.json'), throwsA(isA<DaktelaUnauthorizedException>()));
    });
  });

  group('query parameter auth', () {
    late Uri requested;

    void capture(DaktelaAuthType authType) {
      connector.config = DaktelaConnectorConfig(
        url: 'example.test',
        accessToken: _token,
        authType: authType,
        httpClient: MockClient((request) async {
          requested = request.url;
          return http.Response('{"result": null}', 200);
        }),
      );
    }

    test('sends the token in the URL without modifying the caller\'s map', () async {
      capture(DaktelaAuthType.queryParam);
      var query = <String, dynamic>{'take': '5'};
      await connector.get('users.json', queryParameters: query);
      expect(requested.queryParameters, {'take': '5', 'accessToken': _token});
      expect(query, {'take': '5'});
    });

    test('works with a const query map', () async {
      capture(DaktelaAuthType.queryParam);
      await connector.get('users.json', queryParameters: const {'take': '5'});
      expect(requested.queryParameters['accessToken'], _token);
    });

    test('header and cookie auth do not put the token in the URL', () async {
      for (var authType in [DaktelaAuthType.header, DaktelaAuthType.cookie]) {
        capture(authType);
        await connector.get('users.json', queryParameters: {'take': '5'});
        expect(requested.queryParameters, {'take': '5'}, reason: '$authType');
      }
    });
  });
}
