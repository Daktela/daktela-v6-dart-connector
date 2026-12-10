import 'dart:async';
import 'dart:io';

import 'package:daktela_connector/daktela_connector.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const _token = 'secret-access-token';

void main() {
  var connector = DaktelaConnector.instance;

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
        connector.get('users.json'),
        throwsA(isA<DaktelaException>().having((e) => e, 'type', isNot(isA<DaktelaConnectionException>())).having((e) => e.message, 'message', 'Time limit exceeded')),
      );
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

    test('a ClientException without a URI is wrapped and logged too', () async {
      failWith((_) => http.ClientException('Socket closed'));
      await expectLater(connector.get('users.json'), throwsA(isTransportFailure));
      expect(logs.join('\n'), contains('Socket closed'));
    });

    test('programming errors are not wrapped', () async {
      failWith((_) => StateError('bug in a custom client'));
      await expectLater(connector.get('users.json'), throwsA(isA<StateError>()));
    });

    test('an invalid header value (FormatException) propagates unchanged and is not logged', () async {
      // dart:io's IOClient throws this for e.g. a token ending in "\n"; its message holds the whole header value.
      failWith((_) => const FormatException('Invalid HTTP header field value: "secret-access-token\n"'));
      await expectLater(connector.get('users.json'), throwsA(isA<FormatException>()));
      expect(logs.where((line) => line.contains('Connection failed')), isEmpty);
      expect(logs.join('\n'), isNot(contains(_token)));
    });

    test("an exception of the app's own custom client propagates unchanged", () async {
      failWith((_) => _CertificatePinningException());
      await expectLater(connector.get('users.json'), throwsA(isA<_CertificatePinningException>()));
    });

    test('the original error is kept as the cause', () async {
      failWith((_) => const HandshakeException('CERTIFICATE_VERIFY_FAILED'));
      await expectLater(connector.get('users.json'), throwsA(isTransportFailure.having((e) => e.cause, 'cause', isA<HandshakeException>())));
    });

    test('a cause without credentials is the original object, so details like OS errors are kept', () async {
      var original = http.ClientException('Connection refused (OS Error: errno = 111)', Uri.parse('https://example.test/api/v6/users.json'));
      failWith((_) => original);
      await expectLater(connector.get('users.json'), throwsA(isTransportFailure.having((e) => e.cause, 'cause', same(original))));
    });

    test('a token in the cause is removed: ClientException message and URL, and other dart:io errors', () async {
      failWith((request) => http.ClientException('Failed to fetch ${request.url}', request.url), authType: DaktelaAuthType.queryParam);
      await expectLater(
        connector.get('users.json'),
        throwsA(
          isTransportFailure.having(
            (e) => e.cause,
            'cause',
            isA<http.ClientException>().having((c) => '${c.uri}', 'uri', contains('accessToken=***')).having((c) => c.message, 'message', isNot(contains(_token))),
          ),
        ),
      );
      failWith((request) => HttpException('Connection closed', uri: request.url), authType: DaktelaAuthType.queryParam);
      await expectLater(connector.get('users.json'), throwsA(isTransportFailure.having((e) => '${e.cause}', 'cause', allOf(contains('Connection closed'), isNot(contains(_token))))));
      expect(logs.join('\n'), isNot(contains(_token)));
    });

    test('a sensitive query parameter of the app (e.g. password) is removed from the cause and the log', () async {
      failWith((request) => http.ClientException('Connection refused', request.url));
      await expectLater(
        connector.get('login.json', queryParameters: {'username': 'user_1', 'password': 'PW-in-query'}),
        throwsA(isTransportFailure.having((e) => e.cause, 'cause', isA<http.ClientException>().having((c) => '${c.uri}', 'uri', allOf(contains('password=***'), contains('username=user_1'))))),
      );
      expect(logs.join('\n'), isNot(contains('PW-in-query')));
    });

    test('a pair at the very start of an error message is redacted', () async {
      failWith((request) => http.ClientException('password=pw-at-start was rejected', request.url));
      await expectLater(connector.get('users.json'), throwsA(isTransportFailure.having((e) => '${e.cause}', 'cause', allOf(contains('was rejected'), isNot(contains('pw-at-start'))))));
    });

    test('a ClientException subclass that shows the token only in toString() is redacted too', () async {
      failWith((request) => _VerboseClientException('Connection refused', request.url, 'session=$_token'));
      await expectLater(connector.get('users.json'), throwsA(isTransportFailure.having((e) => '${e.cause}', 'cause', allOf(contains('Connection refused'), isNot(contains(_token))))));
      expect(logs.join('\n'), isNot(contains(_token)));
    });

    test('a token the request was sent with is removed from the cause although the app set another config meanwhile', () async {
      var failNow = Completer<void>();
      connector.config = DaktelaConnectorConfig(
        url: 'tenant-a.test',
        accessToken: 'token-of-tenant-a',
        httpClient: MockClient((request) async {
          await failNow.future;
          throw http.ClientException('Connection closed while receiving data (session token-of-tenant-a)', request.url);
        }),
      );
      var inFlight = connector.get('users.json');
      failWith((request) => http.ClientException('unused', request.url));
      failNow.complete();
      await expectLater(inFlight, throwsA(isTransportFailure.having((e) => '${e.cause}', 'cause', allOf(contains('Connection closed'), isNot(contains('token-of-tenant-a'))))));
    });

    test('a token that cannot be sent in a header is rejected with an error that does not contain it', () async {
      var isRejection =
          isA<FormatException>().having((e) => e.message, 'message', allOf(contains('not allowed in an HTTP header'), isNot(contains('secret-')))).having((e) => e.source, 'source', isNull);
      void configure(DaktelaAuthType authType, {String accessToken = _token, String? refreshToken}) {
        logs = [];
        connector.config = DaktelaConnectorConfig(
          url: 'example.test',
          accessToken: accessToken,
          refreshToken: refreshToken,
          authType: authType,
          httpClient: MockClient((_) async => http.Response('{"result": null}', 200)),
          logger: DaktelaLogger(level: DaktelaLogLevel.verbose, callback: (message, {error, stackTrace}) => logs.add('$message $error')),
        );
      }

      configure(DaktelaAuthType.header, accessToken: 'secret-access-token\n');
      await expectLater(connector.get('users.json'), throwsA(isRejection.having((e) => e.message, 'message', contains('accessToken'))));
      configure(DaktelaAuthType.cookie, accessToken: 'secret-access-token; lang=en');
      await expectLater(connector.post('tickets.json', payload: {}), throwsA(isRejection));
      configure(DaktelaAuthType.queryParam, refreshToken: 'secret-refresh-tokén');
      await expectLater(connector.delete('tickets/t1.json'), throwsA(isRejection.having((e) => e.message, 'message', contains('refreshToken'))));
      expect(logs, isEmpty);
      // In the URL the token is percent-encoded, so query parameter auth still accepts it.
      configure(DaktelaAuthType.queryParam, accessToken: 'secret-access-token\n');
      await connector.get('users.json');
    });

    test('nothing is logged when the log level is off', () async {
      failWith((request) => http.ClientException('Connection refused', request.url));
      connector.config = connector.config.copyWith(
        logger: DaktelaLogger(level: DaktelaLogLevel.off, callback: (message, {error, stackTrace}) => logs.add(message)),
      );
      await expectLater(connector.get('users.json'), throwsA(isTransportFailure));
      connector.config = DaktelaConnectorConfig(
        url: 'example.test',
        timeout: Duration.zero,
        httpClient: MockClient((_) => Completer<http.Response>().future),
        logger: DaktelaLogger(level: DaktelaLogLevel.off, callback: (message, {error, stackTrace}) => logs.add(message)),
      );
      await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
      expect(logs, isEmpty);
    });

    test('HTTP error responses keep their own exception types', () async {
      void respondWith(int status) => connector.config = DaktelaConnectorConfig(url: 'example.test', httpClient: MockClient((_) async => http.Response('{}', status)));
      var notConnection = isNot(isA<DaktelaConnectionException>());
      respondWith(401);
      await expectLater(connector.get('users.json'), throwsA(isA<DaktelaUnauthorizedException>()));
      respondWith(404);
      await expectLater(connector.get('users.json'), throwsA(isA<DaktelaNotFoundException>()));
      respondWith(500);
      await expectLater(connector.get('users.json'), throwsA(allOf(isA<DaktelaException>().having((e) => e.statusCode, 'statusCode', 500), notConnection)));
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

class _CertificatePinningException implements Exception {}

class _VerboseClientException extends http.ClientException {
  final String detail;

  _VerboseClientException(String message, Uri uri, this.detail) : super(message, uri);

  @override
  String toString() => 'ClientException: $message ($detail)';
}
