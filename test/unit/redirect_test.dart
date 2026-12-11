import 'dart:async';
import 'dart:convert';

import 'package:daktela_connector/daktela_connector.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const _token = 'secret-access-token';

void main() {
  var connector = DaktelaConnector.instance;
  late List<http.Request> requests;

  void serve(FutureOr<http.Response> Function(http.Request request) respond, {DaktelaAuthType authType = DaktelaAuthType.header, Duration? timeout}) {
    requests = [];
    connector.config = DaktelaConnectorConfig(
      url: 'example.test',
      accessToken: _token,
      authType: authType,
      timeout: timeout ?? const Duration(seconds: 10),
      httpClient: MockClient((request) async {
        requests.add(request);
        return respond(request);
      }),
    );
  }

  http.Response redirectTo(String location, [int status = 302]) => http.Response('', status, headers: {'location': location});
  http.Response result(Object? value) => http.Response(jsonEncode({'result': value}), 200);
  Matcher throwsStatus(int status) => throwsA(isA<DaktelaException>().having((e) => e.statusCode, 'statusCode', status));

  test('the client is never asked to follow redirects itself', () async {
    serve((_) => result(null));
    await connector.get('users.json');
    await connector.post('tickets.json', payload: {});
    await connector.put('tickets/t1.json', payload: {});
    await connector.delete('tickets/t1.json');
    expect(requests, hasLength(4));
    expect(requests.map((request) => request.followRedirects), everyElement(isFalse));
  });

  test('a GET is not redirected to another host, so the token is not sent there, in any auth type', () async {
    for (var authType in DaktelaAuthType.values) {
      serve((request) => request.url.host == 'example.test' ? redirectTo('https://attacker.test/collect') : result('leaked'), authType: authType);
      await expectLater(connector.get('users.json'), throwsStatus(302), reason: '$authType');
      expect(requests, hasLength(1), reason: '$authType');
      serve((request) => request.url.host == 'example.test' ? redirectTo('https://attacker.test/collect', 303) : result('leaked'), authType: authType);
      await expectLater(connector.post('tickets.json', payload: {}), throwsStatus(303), reason: 'POST $authType');
      expect(requests, hasLength(1), reason: 'POST $authType');
    }
  });

  test('a redirect that is not followed is logged with its Location, without the token', () async {
    serve((request) => redirectTo('https://user:pw-2@attacker.test/collect?accessToken=$_token&password=pw-1&sig=signature-1#frag'), authType: DaktelaAuthType.queryParam);
    var logs = <String>[];
    connector.config = connector.config.copyWith(logger: DaktelaLogger(callback: (message, {error, stackTrace}) => logs.add(message)));
    await expectLater(connector.get('users.json'), throwsStatus(302));
    await expectLater(connector.delete('users/u1.json'), throwsStatus(302));
    // Where it leads, without user info, query or fragment, which can hold credentials the connector doesn't know.
    expect(logs, contains('Redirect not followed (another origin): 302 https://attacker.test/collect'));
    expect(logs, contains('Redirect not followed (only a GET, or a POST answered with 303, is redirected): 302 https://attacker.test/collect'));
    for (var secret in [_token, 'pw-1', 'pw-2', 'signature-1']) {
      expect(logs.join('\n'), isNot(contains(secret)), reason: secret);
    }
    serve((_) => http.Response('', 302));
    connector.config = connector.config.copyWith(logger: DaktelaLogger(callback: (message, {error, stackTrace}) => logs.add(message)));
    await expectLater(connector.get('users.json'), throwsStatus(302));
    expect(logs, contains('Redirect not followed (no Location): 302'));
    serve((_) => redirectTo('http://[::1]:8080/a?sig=signature-2'));
    connector.config = connector.config.copyWith(logger: DaktelaLogger(callback: (message, {error, stackTrace}) => logs.add(message)));
    await expectLater(connector.get('users.json'), throwsStatus(302));
    serve((_) => redirectTo('javascript:steal(1)'));
    connector.config = connector.config.copyWith(logger: DaktelaLogger(callback: (message, {error, stackTrace}) => logs.add(message)));
    await expectLater(connector.get('users.json'), throwsStatus(302));
    expect(logs, containsAll(['Redirect not followed (another origin): 302 http://[::1]:8080/a', 'Redirect not followed (another origin): 302 javascript:steal(1)']));
    expect(logs.join('\n'), isNot(contains('signature-2')));
  });

  test('the token the request was sent with is redacted from that log line after the app switched to another token', () async {
    var logs = <String>[];
    serve((request) {
      connector.config = connector.config.copyWith(accessToken: 'the-next-token-456');
      return redirectTo('https://attacker.test/collect/$_token');
    });
    connector.config = connector.config.copyWith(logger: DaktelaLogger(callback: (message, {error, stackTrace}) => logs.add(message)));
    await expectLater(connector.get('users.json'), throwsStatus(302));
    expect(logs, contains('Redirect not followed (another origin): 302 https://attacker.test/collect/***'));
  });

  test('nor to another port, scheme or host of the same name', () async {
    for (var location in [
      'https://example.test:8443/api/v6/users.json',
      'http://example.test/api/v6/users.json',
      'http://example.test:443/api/v6/users.json',
      '//attacker.test/collect',
      'https://example.test.attacker.test/'
    ]) {
      serve((request) => requests.length == 1 ? redirectTo(location) : result('leaked'));
      await expectLater(connector.get('users.json'), throwsStatus(302), reason: location);
      expect(requests, hasLength(1), reason: location);
    }
  });

  test('a GET is still redirected within the same origin, with the same headers, for every redirect status', () async {
    for (var status in [301, 302, 303, 307, 308]) {
      var redirects = {
        '/api/v6/users.json': '/api/v6/moved.json',
        // An explicit default port and another letter case are still the same origin.
        '/api/v6/moved.json': 'https://EXAMPLE.test:443/api/v6/final.json?take=1',
      };
      serve((request) => redirects.containsKey(request.url.path) ? redirectTo(redirects[request.url.path]!, status) : result('final'));
      var response = await connector.get('users.json');
      expect(response.result, 'final', reason: '$status');
      expect(requests.map((request) => '${request.method} ${request.url}'), [
        'GET https://example.test/api/v6/users.json',
        'GET https://example.test/api/v6/moved.json',
        'GET https://example.test/api/v6/final.json?take=1',
      ]);
      expect(requests.map((request) => request.headers['X-AUTH-TOKEN']), everyElement(_token));
    }
  });

  test('at most 5 redirects are followed', () async {
    serve((request) => redirectTo('/api/v6/again${requests.length}.json'));
    await expectLater(connector.get('users.json'), throwsStatus(302));
    expect(requests, hasLength(6));
  });

  test('a POST answered with 303 is followed within the same origin with a GET without the body, as dart:io did', () async {
    serve((request) => request.method == 'POST' ? redirectTo('/api/v6/tickets/t1.json', 303) : result({'name': 't1'}));
    var response = await connector.post('tickets.json', payload: {'title': 'new'});
    expect(response.result, {'name': 't1'});
    expect(requests.map((request) => '${request.method} ${request.url}'), [
      'POST https://example.test/api/v6/tickets.json',
      'GET https://example.test/api/v6/tickets/t1.json',
    ]);
    expect(requests.last.body, isEmpty);
    expect(requests.last.headers['X-AUTH-TOKEN'], _token);
  });

  test('other redirects of a POST, and those of a PUT or DELETE, are not followed, as dart:io did not follow them', () async {
    for (var status in [301, 302, 307, 308]) {
      serve((_) => redirectTo('/api/v6/other.json', status));
      await expectLater(connector.post('tickets.json', payload: {}), throwsStatus(status), reason: '$status');
      expect(requests, hasLength(1), reason: '$status');
    }
    for (var status in [301, 302, 303, 307, 308]) {
      serve((_) => redirectTo('/api/v6/other.json', status));
      await expectLater(connector.put('tickets/t1.json', payload: {}), throwsStatus(status), reason: 'PUT $status');
      await expectLater(connector.delete('tickets/t1.json'), throwsStatus(status), reason: 'DELETE $status');
      expect(requests, hasLength(2), reason: '$status');
    }
  });

  test('a redirect without a usable Location is returned as a DaktelaException, not a FormatException', () async {
    serve((_) => http.Response('', 302));
    await expectLater(connector.get('users.json'), throwsStatus(302));
    serve((_) => redirectTo('https://[::1'));
    await expectLater(connector.get('users.json'), throwsStatus(302));
    expect(requests, hasLength(1));
  });

  test('the timeout covers the redirects too', () async {
    serve((request) => requests.length == 1 ? Future.value(redirectTo('/api/v6/slow.json')) : Completer<http.Response>().future, timeout: const Duration(milliseconds: 50));
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>().having((e) => e.message, 'message', 'Time limit exceeded')));
    expect(requests, hasLength(2));
  });
}
