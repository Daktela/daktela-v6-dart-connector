import 'dart:async';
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

  void configure({
    DaktelaAuthType authType = DaktelaAuthType.header,
    String body = '{"result": null}',
    int status = 200,
    String accessToken = _token,
    String? refreshToken,
    Map<String, String> headers = const {},
  }) {
    logs = [];
    connector.config = DaktelaConnectorConfig(
      url: 'example.test',
      accessToken: accessToken,
      refreshToken: refreshToken,
      authType: authType,
      httpClient: MockClient((request) async => http.Response(body, status, request: request, headers: headers)),
      logger: DaktelaLogger(level: DaktelaLogLevel.verbose, callback: (message, {error, stackTrace}) => logs.add(error == null ? message : '$message $error')),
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
    // Checked before configure() below clears the logs.
    expect(allLogs(), contains('Bad gateway'));
    expect(allLogs(), isNot(contains(_token)));
    configure(body: '{"error": ["Token $_token is not valid here"]}', status: 400);
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    expect(allLogs(), isNot(contains(_token)));
  });

  test('query parameter auth: a short or percent-encoded token is redacted in the logged URL', () async {
    // Under 8 characters, so only the URL pass can catch it, not the token value pass.
    configure(authType: DaktelaAuthType.queryParam, accessToken: 'a+b/c=');
    await connector.get('users.json');
    expect(allLogs(), contains('accessToken=***'));
    expect(allLogs(), isNot(contains('a+b/c=')));
    expect(allLogs(), isNot(contains('a%2Bb%2Fc%3D')));
  });

  test('a sensitive query parameter of the app (e.g. password) is redacted in the logged URL, at the default level', () async {
    configure();
    connector.config = connector.config.copyWith(logger: DaktelaLogger(callback: (message, {error, stackTrace}) => logs.add(message)));
    await connector.get('login.json', queryParameters: {'username': 'user_1', 'password': 'PW-in-query', 'refresh_token': 'RT-in-query'});
    expect(allLogs(), contains('username=user_1'));
    expect(allLogs(), isNot(contains('PW-in-query')));
    expect(allLogs(), isNot(contains('RT-in-query')));
  });

  test('a token in an HTML-escaped URL is redacted, and the text after it is kept', () async {
    configure(body: '<html>Bad gateway for /api/v6/users.json?take=5&amp;accessToken=abc123 on node-7</html>', status: 502);
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    expect(allLogs(), isNot(contains('abc123')));
    expect(allLogs(), contains('accessToken=*** on node-7'));
  });

  test('a name with an invalid percent-escape (not UTF-8) in a logged URL neither breaks the request nor loses a rotation', () async {
    // Text from outside (an e-mail, a chat) can contain such URLs; logging must never throw.
    const url = 'https://shop.example/?jm%E9no=Jan&%FF=1&bad%=2';
    configure(body: '{"result": {"note": "$url"}}', headers: {'set-cookie': 'c_user=rotated-token-123; path=/'});
    await connector.post('notes.json', payload: {'text': url});
    await connector.get('notes.json', queryParameters: {'q': url});
    expect(connector.config.accessToken, 'rotated-token-123');
    expect(allLogs(), contains('jm%E9no=Jan'));
  });

  test('c_user values are redacted as keys too', () async {
    configure();
    await connector.post('users.json', queryParameters: {'c_user': 'shorttk'}, payload: {'c_user': 'other-user-cookie'});
    expect(allLogs(), isNot(contains('shorttk')));
    expect(allLogs(), isNot(contains('other-user-cookie')));
  });

  test('more places a name=value pair can hide in are redacted', () async {
    configure(body: '{"error": ["access_token=at-1 is not valid", "rejected password=\\"pw two words\\"", "user[pass]=p-3 sip_pass=p-4"]}', status: 400);
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    // An endpoint with its own "?": Uri.https encodes it to %3F, so the URL has no literal "?" before the name.
    await expectLater(connector.get('users.json?password=hunter2'), throwsA(isA<DaktelaException>()));
    for (var secret in ['at-1', 'pw two words', 'two words', 'p-3', 'p-4', 'hunter2']) {
      expect(allLogs(), isNot(contains(secret)), reason: secret);
    }
    expect(allLogs(), contains('is not valid'));
  });

  test('a token the response rotates is redacted', () async {
    configure(body: '{"result": {"session": "NEW-ROTATED-TOKEN-1234"}}', headers: {'set-cookie': 'c_user=NEW-ROTATED-TOKEN-1234; path=/'});
    await connector.get('users.json');
    expect(connector.config.accessToken, 'NEW-ROTATED-TOKEN-1234');
    expect(allLogs(), isNot(contains('NEW-ROTATED-TOKEN-1234')));
  });

  test('a token the request was sent with is redacted although the app set another config before the response', () async {
    var pending = Completer<http.Response>();
    connector.config = DaktelaConnectorConfig(url: 'tenant-a.test', accessToken: 'token-of-tenant-a', httpClient: MockClient((_) => pending.future));
    var inFlight = connector.get('users.json');
    configure();
    pending.complete(http.Response('{"result": {"echo": "token-of-tenant-a"}}', 200));
    await inFlight;
    expect(allLogs(), contains('echo'));
    expect(allLogs(), isNot(contains('token-of-tenant-a')));
  });

  test('a token that starts with the other token is redacted in full', () async {
    configure(refreshToken: '$_token-REFRESH-SUFFIX', body: '{"result": {"echo": "$_token-REFRESH-SUFFIX"}}');
    await connector.get('users.json');
    expect(allLogs(), isNot(contains('REFRESH-SUFFIX')));
  });

  test('other common credential names are redacted too', () async {
    configure(body: '{"result": {"Authorization": "Bearer b-value", "apiKey": "k-value", "api-key": "k2-value", "pwd": "p-value", "pass": "p2-value", "credentials": "c-value"}}');
    await connector.get('users.json');
    for (var secret in ['b-value', 'k-value', 'k2-value', 'p-value', 'p2-value', 'c-value']) {
      expect(allLogs(), isNot(contains(secret)), reason: secret);
    }
  });

  test('a JSON body that is not an object (e.g. a top-level array) is redacted by key', () async {
    configure(body: '[{"name": "user_1", "accessToken": "OTHER-USER-TOKEN", "password": "PW1"}]', status: 500);
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    expect(allLogs(), contains('user_1'));
    expect(allLogs(), isNot(contains('OTHER-USER-TOKEN')));
    expect(allLogs(), isNot(contains('PW1')));
  });

  test('a token of 8 or more characters is redacted percent-encoded too, e.g. inside another URL', () async {
    configure(accessToken: 'tok+en/with=chars', body: '<a href="/login?next=%2Fhome%3Fs%3Dtok%2Ben%2Fwith%3Dchars">Log in</a>', status: 502);
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    expect(allLogs(), contains('next=%2Fhome%3Fs%3D***'));
    expect(allLogs(), isNot(contains('tok%2Ben%2Fwith%3Dchars')));
  });

  test('token values under 8 characters are not replaced in free text, so a short placeholder does not blank out the log', () async {
    configure(accessToken: 'abc1234', body: '{"result": {"note": "abc1234 abc12345"}}');
    await connector.get('users.json');
    expect(allLogs(), contains('note: abc1234 '));
    configure(accessToken: 'abc12345', body: '{"result": {"note": "abc12345"}}');
    await connector.get('users.json');
    expect(allLogs(), isNot(contains('abc12345')));
  });

  test('a c_user cookie in text is redacted even where no name=value pair is recognized', () async {
    configure(body: '{"error": ["Header Cookie:c_user=shrt1 rejected"]}', status: 400);
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    expect(allLogs(), isNot(contains('shrt1')));
    expect(allLogs(), contains('rejected'));
  });

  test('a percent-encoded sensitive name is recognized', () async {
    configure(body: '{"error": ["see /x?pass%77ord=pw-enc"]}', status: 400);
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    expect(allLogs(), isNot(contains('pw-enc')));
  });

  test('a sensitive pair percent-encoded inside another value is redacted, also when encoded more than once', () async {
    configure(
      body: jsonEncode({
        'error': [
          'login at /login?next=%2Fhome%3Fpassword%3Denc-1%26take%3D5 failed',
          'next=%2fx%3ftoken%3denc-2',
          'next=%252Fx%253Fpassword%253Denc-3%2526take%253D5',
          'header=lang%3Dcs%3B%20c_user%3Denc-4',
          'next=x%2Fc_user%3Denc-5',
          'q=%3Fpassword%3D%22enc%20six%22%26a%3Dkept-1',
          // The name after a closed encoded quote starts after it, and a sensitive one is redacted too.
          'q=%3Fpassword%3D%22enc-8%22b%3Dkept-5',
          'q=%3Fpassword%3D%22enc-9%22token%3D%22enc%20ten%22',
          'next=%2Fhome%3Fs%3Dkept-2',
          'next=a%3Dpassword%26b%3Dkept-3',
          'reset password: next=a%3Dkept-6',
          '<a href="%3Fapikey%3Denc-7">kept-4</a>',
        ],
      }),
      status: 400,
    );
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    for (var secret in ['enc-1', 'enc-2', 'enc-3', 'enc-4', 'enc-5', 'six', 'enc-7', 'enc-8', 'enc-9', 'ten']) {
      expect(allLogs(), isNot(contains(secret)), reason: secret);
    }
    // The value ends where it ends encoded, so the rest is kept: the other pairs, and what follows the value.
    expect(allLogs(), contains('login at /login?next=%2Fhome%3Fpassword%3D***%26take%3D5 failed'));
    expect(allLogs(), contains('next=%252Fx%253Fpassword%253D***%2526take%253D5'));
    expect(allLogs(), contains('q=%3Fpassword%3D***%26a%3Dkept-1'));
    // A harmless encoded pair is kept, and so is a sensitive word that is a value, not a name.
    for (var kept in ['kept-2', 'next=a%3Dpassword%26b%3Dkept-3', 'kept-4', 'b%3Dkept-5', 'kept-6']) {
      expect(allLogs(), contains(kept), reason: kept);
    }
  });

  test('an encoded value runs past a space, & or quote encoded deeper than its =, which is part of it', () async {
    configure(
      body: jsonEncode({
        'error': [
          'next=%2Fx%3Fpassword%3Dmy%2520deep-1',
          'next=%2Fx%3Fpassword%3Dp%2526deep-2',
          'next=%2Fx%3Fpassword%3Dp%2522deep-3%26kept-1',
          // A shallower one still ends it.
          'next=%252Fx%253Fpassword%253Denc%26kept-2',
          // A name encoded twice, fully decoded.
          'next=x%252Fc_user%253Ddeep-4',
          'next=Cookie%253Ac_user%253Ddeep-5',
          // An encoded quote after an encoded backslash doesn't close the quoted part, so the space after it doesn't end
          // the value; after two backslashes it does.
          'q=%3Fpassword%3D%22a%5C%22%20deep-6%22%26kept-3',
          'q=%3Fpassword%3D%22a%5C%5C%22%20kept-4',
          // A quote encoded deeper than the = doesn't open a quoted part: it is part of the value, which a space encoded
          // as deep as the = ends.
          'next=%2Fx%3Fpassword%3D%2522a%2522deep-7%26kept-5',
          'next=%2Fx%3Fpassword%3D%2522deep-8%20kept-6%2522',
        ],
      }),
      status: 400,
    );
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    for (var secret in ['deep-1', 'deep-2', 'deep-3', 'deep-4', 'deep-5', 'deep-6', 'deep-7', 'deep-8']) {
      expect(allLogs(), isNot(contains(secret)), reason: secret);
    }
    expect(allLogs(), contains('password%3D***%26kept-1'));
    expect(allLogs(), contains('password%253D***%26kept-2'));
    expect(allLogs(), contains('password%3D***%26kept-3'));
    expect(allLogs(), contains('password%3D***%20kept-4'));
    expect(allLogs(), contains('password%3D***%26kept-5'));
    expect(allLogs(), contains('password%3D***%20kept-6%2522'));
  });

  test('an encoded value that opens with a quote as is, or holds an apostrophe, is redacted whole; it ends where it should', () async {
    configure(
      body: jsonEncode({
        'error': [
          // Uri.encodeComponent, like JavaScript's encodeURIComponent, leaves ' as is.
          'next=${Uri.encodeComponent("/x?password='raw-1 b'&k=1")}',
          'next=%2Fx%3Fpassword%3D\'raw-2\'',
          'next=%2Fx%3Fpassword%3Dit\'s-raw-3%26kept-a',
          'next=%2Fx%3Fpassword%3Dit%27s-raw-4%26kept-b',
          // Where a value ends.
          'p%3Fpassword%3Dx%20kept-c', 'p%3Fpassword%3Dx%09kept-d', 'p%3Fpassword%3Dx%3Ckept-e', 'p%3Fpassword%3Dx%3Ekept-f', 'p%3Fpassword%3Dx<kept-g', 'p%3Fpassword%3Dx"kept-h',
          // Where a name starts: a sensitive word before an encoded separator isn't part of the next name.
          'password%3Fb%3Dkept-i', 'password%3Bb%3Dkept-j', 'password%23b%3Dkept-k', 'password%22b%3Dkept-l', 'password%27b%3Dkept-m',
        ],
      }),
      status: 400,
    );
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    for (var secret in ['raw-1', 'raw-2', 'raw-3', 'raw-4']) {
      expect(allLogs(), isNot(contains(secret)), reason: secret);
    }
    for (var kept in [
      'next=%2Fx%3Fpassword%3D***%26k%3D1',
      'next=%2Fx%3Fpassword%3D***%26kept-a',
      'next=%2Fx%3Fpassword%3D***%26kept-b',
      'p%3Fpassword%3D***%20kept-c',
      'p%3Fpassword%3D***%09kept-d',
      'p%3Fpassword%3D***%3Ckept-e',
      'p%3Fpassword%3D***%3Ekept-f',
      'p%3Fpassword%3D***<kept-g',
      'p%3Fpassword%3D***"kept-h',
      'password%3Fb%3Dkept-i',
      'password%3Bb%3Dkept-j',
      'password%23b%3Dkept-k',
      'password%22b%3Dkept-l',
      'password%27b%3Dkept-m',
    ]) {
      expect(allLogs(), contains(kept), reason: kept);
    }
  });

  test('a password with & and spaces in a URL passed as a query parameter is not logged, on any line', () async {
    configure();
    await connector.get('users.json', queryParameters: {'next': '/login?user=a&password=${Uri.encodeQueryComponent('p&ss w0rd X')}'});
    for (var part in ['p&ss', '%2526ss', 'w0rd']) {
      expect(allLogs(), isNot(contains(part)), reason: part);
    }
    expect(logs, contains('->  200 https://example.test/api/v6/users.json?next=%2Flogin%3Fuser%3Da%26password%3D***'));
  });

  test('a value that opens with a quote, as is, JSON-escaped or encoded, is redacted up to its closing quote', () async {
    configure();
    // Uri.https encodes ' as %27, at the depth of the =, and the & inside the quotes as %26; the query map is logged
    // decoded.
    await connector.get('users.json', queryParameters: {'next': "/login?password='lq-1&lq-1b'&take=5"});
    // In JSON-encoded text the quote is escaped (\").
    await connector.post('notes.json', payload: {'next': '%2Fx%3Fpassword%3D"lq-2 b"%26kept-1'});
    // Checked before configure() below clears the logs.
    for (var secret in ['lq-1', 'lq-2']) {
      expect(allLogs(), isNot(contains(secret)), reason: secret);
    }
    expect(allLogs(), contains('password%3D***%26take%3D5'));
    expect(allLogs(), contains('password=***&take=5'));
    expect(allLogs(), contains('password%3D***%26kept-1'));
    configure(
        body: jsonEncode({
          'error': ["next=%2Fx%3Fpassword%3D'lq-3 b'%26kept-2"]
        }),
        status: 400);
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    expect(allLogs(), isNot(contains('lq-3')));
    expect(allLogs(), contains('password%3D***%26kept-2'));
  });

  test('a message that ends inside an encoded pair is logged', () async {
    configure();
    for (var url in [
      'https://example.test/x?next=%3Fpassword%3D',
      'https://example.test/x?next=%3Fpassword%253D',
      'https://example.test/x?next=%3Fpassword%3D%22',
      'https://example.test/x?next=%3Fpassword%3D%2',
      // Only lowercase escapes in the whole message.
      'https://example.test/x?next=%3fpassword%3denc-9',
    ]) {
      connector.logResponse(200, url, null);
    }
    expect(logs.where((message) => message.startsWith('->  200')), [
      '->  200 https://example.test/x?next=%3Fpassword%3D***',
      '->  200 https://example.test/x?next=%3Fpassword%253D***',
      '->  200 https://example.test/x?next=%3Fpassword%3D***',
      '->  200 https://example.test/x?next=%3Fpassword%3D***',
      '->  200 https://example.test/x?next=%3fpassword%3d***',
    ]);
  });

  test('passwd keys and other sensitive headers (e.g. Authorization) are redacted', () async {
    configure();
    await connector.post('users.json', payload: {'passwd': 'pd-value'});
    connector.logRequest('GET', 'users.json', null, null, {'Authorization': 'Bearer hdr-secret', 'Accept-Language': 'cs'});
    expect(allLogs(), isNot(contains('pd-value')));
    expect(allLogs(), isNot(contains('hdr-secret')));
    expect(allLogs(), contains('Accept-Language: cs'));
  });

  test('a long run of encoded separators is logged in linear time, and a password after it is still redacted', () async {
    // 5ae7817 took about 30 s on this and then stopped redacting name=value pairs for the rest of the message.
    var hostile = '%26' * 70000;
    configure(body: '{"result": {"text": "$hostile ?password=hunter2"}}');
    var stopwatch = Stopwatch()..start();
    await connector.get('users.json');
    await connector.post('notes.json', payload: {'text': '$hostile ?password=hunter3'});
    // Pairs that can start inside a name (the code review's case: 64 KB took 5.6 s at the default level).
    await connector.post('notes.json', payload: {'text': '${'a%3Db%26' * 30000} password=hunter4'});
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
    expect(allLogs(), isNot(contains('hunter4')));
    expect(allLogs(), isNot(contains('hunter2')));
    expect(allLogs(), isNot(contains('hunter3')));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('the value of a harmless pair does not hide a sensitive pair after it', () async {
    configure(body: '{"error": ["Server=db1;User Id=sa;Password=pw-1;Database=x", "lang=cs;password=pw-2", "x=1?password=pw-3", "https://h/a=b?password=pw-4"]}', status: 500);
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    for (var secret in ['pw-1', 'pw-2', 'pw-3', 'pw-4']) {
      expect(allLogs(), isNot(contains(secret)), reason: secret);
    }
    expect(allLogs(), contains('Server=db1;User Id=sa;Password=***'));
  });

  test('a pair is found wherever it starts: in JSON, HTML, brackets, other values and after an encoded ? or &', () async {
    configure();
    connector.config = connector.config.copyWith(logger: DaktelaLogger(callback: (message, {error, stackTrace}) => logs.add(message)));
    await connector.post(
      'notes.json',
      payload: {
        'note': 'password=json-pw',
        'list': ['secret=list-sec'],
        'html': '<td>password=html-pw</td> (token=paren-tk)',
        'query': 'q=1%26password=amp-pw',
        'csv': 'a=1,password=eq-pw',
        // Only the encoded & separates c_user here: the name from the start, x%26c_user, isn't sensitive.
        'encoded': 'x%26c_user=amp-ck',
      },
    );
    await connector.get('users.json?c_user=cookieval1');
    for (var secret in ['json-pw', 'list-sec', 'html-pw', 'paren-tk', 'amp-pw', 'eq-pw', 'amp-ck', 'cookieval1']) {
      expect(allLogs(), isNot(contains(secret)), reason: secret);
    }
    expect(allLogs(), contains('</td>'));
  });

  test('quoted values are redacted whole, in single quotes and in c_user cookies too', () async {
    // Valid JSON: \\" in this Dart string is \" in the JSON, so the logged values contain real quotes.
    configure(
      body: r'''{"error": ["rejected password='pw single quoted'", "Cookie:c_user=\"quoted ck\" rejected", "password=\"x\"token=tk-after", "password=\"unclosed tail"]}''',
      status: 400,
    );
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    expect(logs.join('\n'), contains('Cookie:c_user='), reason: 'the body was decoded and logged as JSON');
    expect(allLogs(), isNot(contains('single quoted')));
    expect(allLogs(), isNot(contains('quoted ck')));
    // A pair right after a quoted value is still found.
    expect(allLogs(), isNot(contains('tk-after')));
    // A quote that is never closed takes the value to the end of the text.
    expect(allLogs(), isNot(contains('unclosed tail')));
    expect(allLogs(), contains('rejected'));
  });

  test('quoted values inside JSON-encoded text (escaped quotes) are redacted whole, at the default level', () async {
    configure();
    connector.config = connector.config.copyWith(logger: DaktelaLogger(callback: (message, {error, stackTrace}) => logs.add(message)));
    await connector.post('notes.json', payload: {'note': 'password="hunter 2" next=1', 'cookie': 'Cookie:c_user="esc ck" sent', 'open': 'Cookie:c_user="open ck'});
    for (var secret in ['hunter', 'esc ck', 'open ck']) {
      expect(allLogs(), isNot(contains(secret)), reason: secret);
    }
    expect(allLogs(), contains('next=1'));
    // A response body is logged decoded, so here the cookie's quote is really never closed.
    configure(body: r'''{"error": ["Cookie:c_user=\"never closed"]}''', status: 400);
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    expect(allLogs(), contains('Cookie:c_user='));
    expect(allLogs(), isNot(contains('never closed')));
  });

  test('a rotation is applied even when logging the response fails', () async {
    configure(headers: {'set-cookie': 'c_user=rotated-token-456; path=/'});
    connector.config = connector.config.copyWith(
      logger: DaktelaLogger(
        callback: (message, {error, stackTrace}) {
          if (message.startsWith('->')) throw StateError('logger failed');
        },
      ),
    );
    await expectLater(connector.get('users.json'), throwsA(isA<StateError>()));
    expect(connector.config.accessToken, 'rotated-token-456');
  });

  test('a name is recognized even when one of its escapes is not UTF-8', () async {
    configure(body: '{"error": ["?pass%E9=pw-5", "?%70assword%FF=pw-6"]}', status: 400);
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    expect(allLogs(), isNot(contains('pw-5')));
    expect(allLogs(), isNot(contains('pw-6')));
  });

  test('a very deeply nested JSON body does not make logging fail the request', () async {
    var depth = 10000;
    configure(body: '{"result": {"deep": ${'[' * depth}"$_token"${']' * depth}, "maps": ${'{"a": ' * depth}1${'}' * depth}}, "password": "pw-7"}');
    var response = await connector.get('users.json');
    expect(response.result, isA<Map>());
    expect(allLogs(), contains('...'));
    expect(allLogs(), isNot(contains('pw-7')));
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

  test('a sensitive name at the end of a run without separators is found, however long the run', () async {
    configure();
    await connector.post(
      'notes.json',
      payload: {
        'after a value': 'note=${'x' * 130},password=long-1',
        'url path': 'https://h/${'p' * 200}/password=long-2',
        'base64': '${'QUJD' * 50}password=long-3',
        'c_user after an encoded &': '${'x' * 200}%26c_user=long-4',
        'very long': '${'y' * 5000}_token=long-5',
        // A draft of 1.2.1 looked at the last 128 characters only; this window began inside the %26 and lost it.
        'window edge': 'a%26${'_' * 120}c_user=long-6',
        'window edge, escapes': 'a%26${'%2D' * 40}_c_user=long-7',
      },
    );
    for (var secret in ['long-1', 'long-2', 'long-3', 'long-4', 'long-5', 'long-6', 'long-7']) {
      expect(allLogs(), isNot(contains(secret)), reason: secret);
    }
  });

  test('c_user after a character that is not part of a word is a cookie: its value is redacted, and its quote does not close a value', () async {
    configure(
      body: jsonEncode({
        // A cookie value can hold #: it doesn't end the value.
        'error': ['x/c_user=ck-1 kept-1', 'Cookie: c_user=ab#ck-4', 'token="\\"x/c_user="ck-2', 'token="a password="b x/c_user="ck-3" kept-2', 'xc_user=kept-3'],
      }),
      status: 400,
    );
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    for (var secret in ['ck-1', 'ck-2', 'ck-3', 'ck-4']) {
      expect(allLogs(), isNot(contains(secret)), reason: secret);
    }
    // xc_user is no cookie name (no word boundary), as before.
    for (var kept in ['kept-1', 'kept-2', 'kept-3']) {
      expect(allLogs(), contains(kept), reason: kept);
    }
  });

  test('c_user is found as the part after an encoded separator, but not across one', () async {
    configure();
    await connector.post('notes.json', payload: {'a': 'x%26c_user%26=enc-ck-1', 'b': 'x%26a%26c_user=enc-ck-2', 'harmless': 'xc%26user=kept-1'});
    expect(allLogs(), isNot(contains('enc-ck-1')));
    expect(allLogs(), isNot(contains('enc-ck-2')));
    expect(allLogs(), contains('kept-1'));
  });

  test('quoted values in text that is JSON-encoded twice are redacted whole', () async {
    configure();
    // The payload is JSON-encoded once more for the log, so the quotes are logged as \\\".
    await connector.post('notes.json', payload: {
      'note': jsonEncode({'message': 'password="twice encoded" next=1'})
    });
    // The value, with the three backslashes of its quote, is replaced as a whole.
    expect(allLogs(), contains(r'{\"message\":\"password=*** next=1\"}'));
    expect(allLogs(), isNot(contains('twice')));
    expect(allLogs(), isNot(contains('encoded')));
    expect(allLogs(), contains('next=1'));
  });

  test('a quoted value ends only at a quote escaped the same way that does not open the value of a sensitive pair', () async {
    // Decoded, the error reads:
    //   password=\"a token="mixed-1" tail         (opened with an escaped quote, never closed by one)
    //   password=\"a \\\"quoted\\\" mixed-2\" next=2   (a JSON-encoded value with an escaped quote inside)
    //   password="a token="plain-1" tail-3         (a sensitive pair inside a quoted value)
    configure(
      body: r'''{"error": ["password=\\\"a token=\"mixed-1\" tail", "password=\\\"a \\\\\\\"quoted\\\\\\\" mixed-2\\\" next=2", "password=\"a token=\"plain-1\" tail-3"]}''',
      status: 400,
    );
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    // The first value runs past the second password's opening quote, to the next \" (after mixed-2).
    expect(allLogs(), contains('->  Response: {error: [password=*** next=2, password=*** tail-3]}'));
  });

  test('an unquoted value that runs into the quoted value of another sensitive pair takes that value too', () async {
    configure(body: '{"error": ["apikey=XYZ;password=\\"run-into-1\\" kept-1", "${'p' * 130}token=abc;password=\\"run-into-2\\" kept-2", "token=abc;x=\\"kept-3\\""]}', status: 400);
    await expectLater(connector.get('users.json'), throwsA(isA<DaktelaException>()));
    // The same text in a payload is logged JSON-encoded, with escaped quotes. (The mock answers this with 400 too.)
    await expectLater(connector.post('notes.json', payload: {'note': 'apikey=XYZ;password="run-into-3" kept-4'}), throwsA(isA<DaktelaException>()));
    for (var secret in ['run-into-1', 'run-into-2', 'run-into-3']) {
      expect(allLogs(), isNot(contains(secret)), reason: secret);
    }
    // The quoted value of a harmless pair is kept.
    for (var kept in ['kept-1', 'kept-2', 'kept-3', 'kept-4']) {
      expect(allLogs(), contains(kept), reason: kept);
    }
  });

  test('a long message is cut, after token values are replaced, so no part of a token is left', () async {
    configure();
    const prefix = '->  Response: ';
    // The token starts 10 characters before the cut, a password value 5.
    connector.logResponse(200, 'https://example.test/', '${'a' * (99990 - prefix.length)}$_token ${'b' * 1000}');
    connector.logResponse(200, 'https://example.test/', '${'a' * (99986 - prefix.length)}password=hunter-cut');
    // A cut is not made between the halves of a surrogate pair.
    connector.logResponse(200, 'https://example.test/', '${'a' * (99999 - prefix.length)}\u{1F600}${'c' * 10}');
    var responses = logs.where((message) => message.startsWith(prefix)).toList();
    expect(responses, hasLength(3));
    // 100994 characters once the token is ***: 100000 are kept.
    expect(responses[0], isNot(contains('secret-acc')));
    expect(responses[0], contains('a*** b'));
    expect(responses[0], endsWith('b... (994 more characters)'));
    expect(responses[0].length, 100000 + '... (994 more characters)'.length);
    // The cut leaves password=hunte, which the pair pass then redacts.
    expect(responses[1], endsWith('password=***... (5 more characters)'));
    expect(responses[2], endsWith('a... (12 more characters)'));
  });

  test('hostile text is logged in bounded time: it is cut before the pair passes, and each pass is linear', () async {
    configure();
    String fill(String unit, int length) => (unit * (length ~/ unit.length + 1)).substring(0, length);
    var hostile = [
      fill('${'%26' * 42}=', 1000000),
      fill('${'a' * 127}=', 1000000),
      fill('xc${'%26' * 40}user=', 1000000),
      'password=${'\\' * 64}"${fill('x${'\\' * 63}"', 1000000)}',
      fill('c_user="', 1000000),
      // Encoded pairs: many sensitive ones, long escape chains, an encoded quote that is never closed, long names.
      fill('password%3Dx%26', 1000000),
      fill('%${'25' * 60}3D', 1000000),
      fill('x%2Fc_user%3D%2522', 1000000),
      fill('${'%2F' * 40}%3D', 1000000),
    ];
    var stopwatch = Stopwatch()..start();
    for (var text in hostile) {
      connector.logResponse(200, 'https://example.test/', text);
      await connector.post('notes.json', payload: {'text': text});
    }
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
    // Cut to 100,000 characters before the pair passes. *** can be longer than the value it replaces, by at most 3
    // characters per pair of at least 5 (pwd=&), so a message stays under 1.6 times that.
    expect(logs.map((message) => message.length), everyElement(lessThan(160000 + 40)));
  }, timeout: const Timeout(Duration(seconds: 60)));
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
