import 'dart:async';

import 'package:daktela_connector/daktela_connector.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  var connector = DaktelaConnector.instance;

  group('request Cookie header', () {
    DaktelaConnectorConfig config(DaktelaAuthType authType, {String? refreshToken, String acceptLanguage = ''}) =>
        DaktelaConnectorConfig(url: 'example.test', accessToken: 't', authType: authType, refreshToken: refreshToken, acceptLanguage: acceptLanguage);

    test('header auth with refresh token and language has no empty leading pair', () {
      connector.config = config(DaktelaAuthType.header, refreshToken: 'r', acceptLanguage: 'cs');
      expect(connector.prepareHeaders()['Cookie'], 'c_refresh_token=r; lang=cs');
    });

    test('query parameter auth with only a language sends just that cookie', () {
      connector.config = config(DaktelaAuthType.queryParam, acceptLanguage: 'cs');
      expect(connector.prepareHeaders()['Cookie'], 'lang=cs');
    });

    test('cookie auth joins all cookies with "; "', () {
      connector.config = config(DaktelaAuthType.cookie, refreshToken: 'r', acceptLanguage: 'cs');
      expect(connector.prepareHeaders()['Cookie'], 'c_user=t; c_refresh_token=r; lang=cs');
    });

    test('no Cookie header is sent when there are no cookies', () {
      connector.config = config(DaktelaAuthType.header);
      expect(connector.prepareHeaders().containsKey('Cookie'), isFalse);
    });

    test('an empty refresh token is not sent', () {
      connector.config = config(DaktelaAuthType.header, refreshToken: '');
      expect(connector.prepareHeaders().containsKey('Cookie'), isFalse);
    });
  });

  group('tokens from Set-Cookie', () {
    Future<DaktelaConnectorConfig> afterResponseWith(String setCookie) async {
      connector.config = DaktelaConnectorConfig(
        url: 'example.test',
        accessToken: 'current-access',
        refreshToken: 'current-refresh',
        httpClient: MockClient((_) async => http.Response('{"result": null}', 200, headers: {'set-cookie': setCookie})),
      );
      await connector.get('whoim.json');
      return connector.config;
    }

    test('a PHP-style deleted c_user cookie does not replace the access token', () async {
      var config = await afterResponseWith('c_user=deleted; expires=Thu, 01-Jan-1970 00:00:01 GMT; Max-Age=0; path=/');
      expect(config.accessToken, 'current-access');
    });

    test('a cookie with Max-Age=0 does not replace the token, even with a real-looking value', () async {
      var config = await afterResponseWith('c_user=new-access; Max-Age=0; path=/');
      expect(config.accessToken, 'current-access');
    });

    test('a cookie that expired long ago does not replace the token', () async {
      var config = await afterResponseWith('c_refresh_token=new-refresh; expires=Mon, 01 Jan 2001 00:00:00 GMT; path=/');
      expect(config.refreshToken, 'current-refresh');
    });

    test('an empty cookie value does not replace the token', () async {
      var config = await afterResponseWith('c_user=; path=/');
      expect(config.accessToken, 'current-access');
    });

    test('valid cookies are applied, also when several are combined into one header', () async {
      var config = await afterResponseWith(
        'c_user=new-access; expires=Thu, 01-Jan-2099 00:00:00 GMT; Max-Age=31536000; path=/; HttpOnly, '
        'c_refresh_token=new-refresh; expires=Thu, 01 Jan 2099 00:00:00 GMT; path=/; HttpOnly',
      );
      expect(config.accessToken, 'new-access');
      expect(config.refreshToken, 'new-refresh');
    });

    test('a positive Max-Age wins over an Expires date in the past', () async {
      var config = await afterResponseWith('c_user=new-access; expires=Thu, 01-Jan-1970 00:00:01 GMT; Max-Age=3600');
      expect(config.accessToken, 'new-access');
    });

    test('deleting one cookie still applies the other', () async {
      var config = await afterResponseWith('c_user=deleted; expires=Thu, 01-Jan-1970 00:00:01 GMT; Max-Age=0; path=/, c_refresh_token=new-refresh; path=/');
      expect(config.accessToken, 'current-access');
      expect(config.refreshToken, 'new-refresh');
    });

    test('a c_user value of "deleted" alone does not replace the token', () async {
      var config = await afterResponseWith('c_user=deleted; path=/');
      expect(config.accessToken, 'current-access');
    });

    test('Max-Age after an Expires date is still read when cookies are combined into one header', () async {
      // Splitting on every comma would cut this cookie at "Thu," and lose Max-Age=0.
      var config = await afterResponseWith('c_user=old-value; expires=Thu, 01-Jan-1970 00:00:01 GMT; Max-Age=0, c_refresh_token=new-refresh');
      expect(config.accessToken, 'current-access');
      expect(config.refreshToken, 'new-refresh');
    });

    test('attribute names are case-insensitive', () async {
      expect((await afterResponseWith('c_user=new-access; MAX-AGE=0')).accessToken, 'current-access');
      expect((await afterResponseWith('c_refresh_token=new-refresh; EXPIRES=Mon, 01 Jan 2001 00:00:00 GMT')).refreshToken, 'current-refresh');
    });

    test('an Expires date less than a day in the past still applies, to tolerate a device clock that runs ahead', () async {
      var config = await afterResponseWith('c_user=new-access; expires=${_cookieDate(DateTime.now().subtract(const Duration(hours: 1)))}');
      expect(config.accessToken, 'new-access');
    });

    test('an Expires date two days in the past does not replace the token', () async {
      var config = await afterResponseWith('c_user=new-access; expires=${_cookieDate(DateTime.now().subtract(const Duration(days: 2)))}');
      expect(config.accessToken, 'current-access');
    });

    group('a response to a request started before the app set a new config', () {
      var requests = <String, Future<DaktelaResponse> Function()>{
        'GET (long poll)': () => connector.get('events', internalEndpoint: true, longPollingRequest: true),
        'POST': () => connector.post('tickets.json', payload: {}),
        'PUT': () => connector.put('tickets/t1.json', payload: {}),
        'DELETE (200)': () => connector.delete('tickets/t1.json'),
        'DELETE (204)': () => connector.delete('tickets/t2.json'),
      };

      /// Starts [request] under config A, sets [next] while it is in flight, then lets the response rotate c_user.
      Future<void> rotateDuringSwitch(Future<DaktelaResponse> Function() request, DaktelaConnectorConfig Function(DaktelaConnectorConfig a) next, {int status = 200}) async {
        var pending = Completer<http.Response>();
        connector.config = DaktelaConnectorConfig(url: 'tenant-a.test', accessToken: 'token-a', refreshToken: 'refresh-a', httpClient: MockClient((_) => pending.future));
        var inFlight = request();
        connector.config = next(connector.config);
        pending.complete(http.Response(status == 204 ? '' : '{"result": null}', status, headers: {'set-cookie': 'c_user=token-a-rotated; path=/, c_refresh_token=refresh-a-rotated'}));
        await inFlight;
      }

      requests.forEach((name, request) {
        var status = name == 'DELETE (204)' ? 204 : 200;

        test('$name: another instance does not get its token', () async {
          await rotateDuringSwitch(
            request,
            (_) => DaktelaConnectorConfig(url: 'tenant-b.test', accessToken: 'token-b'),
            status: status,
          );
          expect([connector.config.url, connector.config.accessToken, connector.config.refreshToken], ['tenant-b.test', 'token-b', null]);
        });

        test('$name: a change of only e.g. the language keeps its rotation', () async {
          await rotateDuringSwitch(request, (a) => a.copyWith(acceptLanguage: 'cs'), status: status);
          expect([connector.config.accessToken, connector.config.refreshToken, connector.config.acceptLanguage], ['token-a-rotated', 'refresh-a-rotated', 'cs']);
        });
      });

      test('other credentials on the same instance (e.g. after a new login) do not get its token', () async {
        await rotateDuringSwitch(requests['GET (long poll)']!, (a) => a.copyWith(accessToken: 'token-relogin'));
        expect(connector.config.accessToken, 'token-relogin');
        await rotateDuringSwitch(requests['GET (long poll)']!, (a) => a.copyWith(refreshToken: 'refresh-relogin'));
        expect([connector.config.accessToken, connector.config.refreshToken], ['token-a', 'refresh-relogin']);
      });

      test('another instance with the same credentials does not get its token', () async {
        await rotateDuringSwitch(requests['GET (long poll)']!, (a) => a.copyWith(url: 'tenant-b.test'));
        expect([connector.config.url, connector.config.accessToken], ['tenant-b.test', 'token-a']);
      });

      test('a login of another user starts a new session, even when its response already set the new token', () async {
        for (var setNewToken in <DaktelaConnectorConfig Function(DaktelaConnectorConfig current)>[
          (current) => current.copyWith(accessToken: 'token-b'),
          (current) => DaktelaConnectorConfig(url: current.url, accessToken: 'token-b', httpClient: current.httpClient),
        ]) {
          var longPoll = Completer<http.Response>();
          connector.config = DaktelaConnectorConfig(
            url: 'example.test',
            accessToken: 'token-a',
            httpClient: MockClient(
              (request) => request.url.path.endsWith('login.json')
                  ? Future.value(http.Response('{"result": "token-b"}', 200, headers: {'set-cookie': 'c_user=token-b; path=/, c_refresh_token=refresh-b; path=/'}))
                  : longPoll.future,
            ),
          );
          var userAPoll = connector.get('events', internalEndpoint: true, longPollingRequest: true);
          // User B logs in on the same instance; the server already sets B's token on the login response.
          var login = await connector.post('login.json', payload: {'username': 'b', 'password': 'pw', 'only_token': 1});
          // The login response's own cookies are applied before its new session starts.
          expect([connector.config.accessToken, connector.config.refreshToken], ['token-b', 'refresh-b']);
          connector.config = setNewToken(connector.config);
          expect(login.result, 'token-b');
          longPoll.complete(http.Response('{"result": null}', 200, headers: {'set-cookie': 'c_user=token-a-rotated'}));
          await userAPoll;
          expect(connector.config.accessToken, 'token-b');
        }
      });

      test('reading the current login (GET login.json) does not end the session', () async {
        var longPoll = Completer<http.Response>();
        connector.config = DaktelaConnectorConfig(
          url: 'example.test',
          accessToken: 'token-a',
          httpClient: MockClient((request) => request.url.path.endsWith('login.json') ? Future.value(http.Response('{"result": {"user": "a"}}', 200)) : longPoll.future),
        );
        var poll = connector.get('events', internalEndpoint: true, longPollingRequest: true);
        await connector.get('login.json');
        longPoll.complete(http.Response('{"result": null}', 200, headers: {'set-cookie': 'c_user=token-a-rotated'}));
        await poll;
        expect(connector.config.accessToken, 'token-a-rotated');
      });

      test('a login that belongs to an earlier config does not end the session of the current one', () async {
        var loginResponse = Completer<http.Response>();
        connector.config = DaktelaConnectorConfig(url: 'tenant-a.test', accessToken: 'token-a', httpClient: MockClient((_) => loginResponse.future));
        var staleLogin = connector.post('login.json', payload: {'username': 'a', 'password': 'pw'});
        var longPoll = Completer<http.Response>();
        connector.config = DaktelaConnectorConfig(url: 'tenant-b.test', accessToken: 'token-b', httpClient: MockClient((_) => longPoll.future));
        var poll = connector.get('events', internalEndpoint: true, longPollingRequest: true);
        loginResponse.complete(http.Response('{"result": "token-a2"}', 200, headers: {'set-cookie': 'c_user=token-a2'}));
        await staleLogin;
        longPoll.complete(http.Response('{"result": null}', 200, headers: {'set-cookie': 'c_user=token-b-rotated'}));
        await poll;
        expect([connector.config.url, connector.config.accessToken], ['tenant-b.test', 'token-b-rotated']);
      });

      test('a login response passed to the public parseResponse starts a new session too, in any method case', () async {
        var longPoll = Completer<http.Response>();
        connector.config = DaktelaConnectorConfig(url: 'example.test', accessToken: 'token-a', httpClient: MockClient((_) => longPoll.future));
        var poll = connector.get('events', internalEndpoint: true, longPollingRequest: true);
        var login = http.Request('post', Uri.parse('https://example.test/api/v6/login.json'));
        connector.parseResponse(http.Response('{"result": "token-b"}', 200, headers: {'set-cookie': 'c_user=token-b'}, request: login), true);
        expect(connector.config.accessToken, 'token-b');
        longPoll.complete(http.Response('{"result": null}', 200, headers: {'set-cookie': 'c_user=token-a-rotated'}));
        await poll;
        expect(connector.config.accessToken, 'token-b');
      });

      test('a failed login does not end the current session', () async {
        var longPoll = Completer<http.Response>();
        connector.config = DaktelaConnectorConfig(
          url: 'example.test',
          accessToken: 'token-a',
          httpClient: MockClient((request) => request.url.path.endsWith('login.json') ? Future.value(http.Response('{"error": ["Invalid credentials"]}', 401)) : longPoll.future),
        );
        var poll = connector.get('events', internalEndpoint: true, longPollingRequest: true);
        await expectLater(connector.post('login.json', payload: {'username': 'b', 'password': 'wrong'}), throwsA(isA<DaktelaUnauthorizedException>()));
        longPoll.complete(http.Response('{"result": null}', 200, headers: {'set-cookie': 'c_user=token-a-rotated'}));
        await poll;
        expect(connector.config.accessToken, 'token-a-rotated');
      });
    });

    test('concurrent requests under the same config still apply each rotation', () async {
      var first = Completer<http.Response>();
      var second = Completer<http.Response>();
      var responses = [first, second];
      connector.config = DaktelaConnectorConfig(url: 'example.test', accessToken: 'token-0', httpClient: MockClient((_) => responses.removeAt(0).future));
      var requests = [connector.get('users.json'), connector.get('tickets.json')];
      first.complete(http.Response('{"result": null}', 200, headers: {'set-cookie': 'c_user=token-1'}));
      await requests[0];
      second.complete(http.Response('{"result": null}', 200, headers: {'set-cookie': 'c_user=token-2'}));
      await requests[1];
      expect(connector.config.accessToken, 'token-2');
    });

    test('two-digit years: 70 means 1970 and 69 means 2069', () async {
      expect((await afterResponseWith('c_user=new-access; expires=Thu, 01-Jan-70 00:00:01 GMT')).accessToken, 'current-access');
      expect((await afterResponseWith('c_user=new-access; expires=Tue, 01-Jan-69 00:00:00 GMT')).accessToken, 'new-access');
    });
  });
}

/// Formats [time] like a Set-Cookie Expires date, e.g. "Thu, 01 Jan 2099 00:00:00 GMT".
String _cookieDate(DateTime time) {
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  var t = time.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${days[t.weekday - 1]}, ${two(t.day)} ${months[t.month - 1]} ${t.year} ${two(t.hour)}:${two(t.minute)}:${two(t.second)} GMT';
}
