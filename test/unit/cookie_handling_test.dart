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
      var config = await afterResponseWith('c_user=new-access; expires=Thu, 01-Jan-2099 00:00:00 GMT; Max-Age=31536000; path=/; HttpOnly, '
          'c_refresh_token=new-refresh; expires=Thu, 01 Jan 2099 00:00:00 GMT; path=/; HttpOnly');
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
  });
}
