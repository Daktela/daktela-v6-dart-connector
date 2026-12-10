import 'dart:convert';

import 'package:daktela_connector/daktela_connector.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const _token = 'secret-access-token';
const _refreshToken = 'secret-refresh-token';

void main() {
  var connector = DaktelaConnector.instance;
  late List<String> logs;

  void configure({DaktelaAuthType authType = DaktelaAuthType.header, String body = '{"result": null}', int status = 200, String? refreshToken}) {
    logs = [];
    connector.config = DaktelaConnectorConfig(
      url: 'example.test',
      accessToken: _token,
      refreshToken: refreshToken,
      authType: authType,
      httpClient: MockClient((request) async => http.Response(body, status, request: request)),
      logger: DaktelaLogger(
        level: DaktelaLogLevel.verbose,
        callback: (message, {error, stackTrace}) => logs.add(error == null ? message : '$message $error'),
      ),
    );
  }

  String allLogs() => logs.join('\n');

  test('header auth: the X-AUTH-TOKEN value is not logged', () async {
    configure();
    await connector.get('users.json');
    expect(allLogs(), isNot(contains(_token)));
    expect(allLogs(), contains('X-AUTH-TOKEN: ***'));
  });

  test('cookie auth: c_user and c_refresh_token values are not logged', () async {
    configure(authType: DaktelaAuthType.cookie, refreshToken: _refreshToken);
    await connector.get('users.json');
    expect(allLogs(), isNot(contains(_token)));
    expect(allLogs(), isNot(contains(_refreshToken)));
    expect(allLogs(), contains('c_user=***'));
    expect(allLogs(), contains('c_refresh_token=***'));
  });

  test('query parameter auth: the accessToken in the logged URL is redacted', () async {
    configure(authType: DaktelaAuthType.queryParam);
    await connector.get('users.json', queryParameters: {'take': '5'});
    expect(allLogs(), isNot(contains(_token)));
    expect(allLogs(), contains('accessToken=***'));
    expect(allLogs(), contains('take=5'));
  });

  test('an accessToken passed in the query parameters is redacted', () async {
    configure();
    await connector.get('users.json', queryParameters: {'accessToken': _token});
    expect(allLogs(), isNot(contains(_token)));
  });

  test('the login password and the returned token are not logged', () async {
    configure(body: '{"result": "issued-token"}');
    await connector.post('login.json', payload: {'username': 'user_1', 'password': 'password_1', 'only_token': '1'});
    expect(allLogs(), isNot(contains('password_1')));
    expect(allLogs(), isNot(contains('issued-token')));
    expect(allLogs(), contains('user_1'));
  });

  test('tokens nested in response bodies are not logged', () async {
    configure(body: '{"result": {"user": {"name": "agent", "_sys": {"accessToken": "nested-token"}}, "refreshToken": "nested-refresh"}}');
    await connector.get('whoim.json');
    expect(allLogs(), isNot(contains('nested-token')));
    expect(allLogs(), isNot(contains('nested-refresh')));
    expect(allLogs(), contains('agent'));
  });

  test('error responses are logged without the token', () async {
    configure(authType: DaktelaAuthType.queryParam, body: '{"error": ["Record is locked"]}', status: 400);
    await expectLater(connector.delete('contacts/c1.json'), throwsA(isA<DaktelaException>()));
    expect(allLogs(), isNot(contains(_token)));
    expect(allLogs(), contains('Record is locked'));
    expect(allLogs(), contains('accessToken=***'));
  });

  test('tokens inside lists are not logged', () async {
    configure(body: '{"result": [{"name": "agent", "accessToken": "list-token"}]}');
    await connector.get('users.json');
    expect(allLogs(), isNot(contains('list-token')));
    expect(allLogs(), contains('agent'));
  });

  test('the default minimal level is redacted too', () async {
    configure(authType: DaktelaAuthType.queryParam, body: '{"result": "issued-token"}');
    connector.config = connector.config.copyWith(
      logger: DaktelaLogger(callback: (message, {error, stackTrace}) => logs.add(message)), // level defaults to minimal
    );
    await connector.post('login.json', payload: {'username': 'user_1', 'password': 'password_1'});
    expect(allLogs(), contains('POST login.json'));
    expect(allLogs(), contains('accessToken=***'));
    expect(allLogs(), isNot(contains('password_1')));
    expect(allLogs(), isNot(contains(_token)));
  });

  test('any key with password, token or secret in its name is redacted, in any letter case', () async {
    configure(body: '{"result": {"access_token": "snake-access", "refresh_token": "snake-refresh", "sip_password": "sip-pass", "apiSecret": "api-secret"}}');
    await connector.put('users/u1.json', payload: {'oldPassword': 'old-pass', 'new_password': 'new-pass', 'TOKEN': 'upper-token'});
    for (var secret in ['snake-access', 'snake-refresh', 'sip-pass', 'api-secret', 'old-pass', 'new-pass', 'upper-token']) {
      expect(allLogs(), isNot(contains(secret)), reason: secret);
    }
  });

  test('payload objects with toJson() are redacted too', () async {
    configure();
    await connector.post('users.json', payload: {'user': _User('agent', 'dto-password')});
    expect(allLogs(), isNot(contains('dto-password')));
    expect(allLogs(), contains('agent'));
  });

  test('a token echoed in text, such as an HTML error page or an error message, is redacted', () async {
    configure(authType: DaktelaAuthType.queryParam, body: '<html>Bad gateway for /api/v6/users.json?accessToken=$_token</html>', status: 502);
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    configure(body: '{"error": ["Token $_token is not valid here"]}', status: 400);
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    expect(allLogs(), isNot(contains(_token)));
  });

  test('the login result is redacted even when the client does not attach the request to the response', () async {
    logs = [];
    connector.config = DaktelaConnectorConfig(
      url: 'example.test',
      httpClient: _ResponseWithoutRequestClient('{"result": "issued-token"}'),
      logger: DaktelaLogger(level: DaktelaLogLevel.verbose, callback: (message, {error, stackTrace}) => logs.add(message)),
    );
    await connector.post('login.json', payload: {'username': 'user_1', 'password': 'password_1'});
    expect(allLogs(), isNot(contains('issued-token')));
  });
}

class _User {
  final String name;
  final String password;

  _User(this.name, this.password);

  Map<String, dynamic> toJson() => {'name': name, 'password': password};
}

/// A client that, unlike MockClient, returns responses without the request attached.
class _ResponseWithoutRequestClient extends http.BaseClient {
  final String body;

  _ResponseWithoutRequestClient(this.body);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async => http.StreamedResponse(Stream.value(utf8.encode(body)), 200);
}
