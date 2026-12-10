import 'package:daktela_connector/daktela_connector.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

// Kept alone in its own file: each test file runs in a fresh isolate, and the connector keeps its default client
// for the life of the isolate, so no other test may send a request without a custom httpClient first.
void main() {
  test('without a custom httpClient, one default client is created and reused', () async {
    var created = 0;
    var connector = DaktelaConnector.instance;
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

  test('a client provided through http.runWithClient is used in its zone, even after requests in another zone', () async {
    var connector = DaktelaConnector.instance..config = DaktelaConnectorConfig(url: 'example.test');
    Future<int> requestsIn(Future<void> Function() body) async {
      var hits = 0;
      await http.runWithClient(body, () => MockClient((_) async => http.Response('{"result": null}', 200, headers: {'x-hit': '${++hits}'})));
      return hits;
    }

    var first = await requestsIn(() => connector.get('users.json'));
    var second = await requestsIn(() async {
      await connector.get('users.json');
      await connector.get('users.json');
    });
    expect([first, second], [1, 2]);
  });
}
