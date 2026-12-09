import 'dart:async';

import 'package:daktela_connector/daktela_connector.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  List<String> messages = [];
  List<Object?> errors = [];
  List<StackTrace?> stackTraces = [];
  late DaktelaLogger logger;

  setUp(() {
    logger = DaktelaLogger(callback: (String message, {Object? error, DaktelaLogLevel? logLevel, StackTrace? stackTrace}) {
      messages.add(message);
      errors.add(error);
      stackTraces.add(stackTrace);
    });
  });

  test('reports each timed-out request with its own method and path, without query parameters', () async {
    var events = <String>[];
    var connector = DaktelaConnector.instance;
    connector.config = DaktelaConnectorConfig(
      url: 'example.test',
      httpClient: MockClient((_) => Completer<http.Response>().future),
      timeout: Duration.zero,
      longPollingTimeout: Duration.zero,
      logger: DaktelaLogger(
        callback: (_, {error, stackTrace}) {},
        onRequestTimeout: (method, path, elapsed) {
          expect(elapsed.isNegative, isFalse);
          events.add('$method $path');
        },
      ),
    );
    var requests = [
      connector.get('events', internalEndpoint: true, longPollingRequest: true, queryParameters: {'accessToken': 'private'}),
      connector.post('tickets.json', payload: {'secret': 'private'}),
      connector.put('accounts.json'),
      connector.delete('contacts.json?secret=private'),
    ];
    await Future.wait(requests.map((request) => expectLater(request, throwsA(isA<DaktelaException>()))));
    expect(events, unorderedEquals(['GET /internal/events', 'POST /api/v6/tickets.json', 'PUT /api/v6/accounts.json', 'DELETE /api/v6/contacts.json']));
  });

  test('Logger test', () {
    logger.log('first');
    expect(messages.length, 1);
    expect(messages.first, 'first');
    expect(errors.length, 1);
    expect(errors.first, null);
    expect(stackTraces.length, 1);
    expect(stackTraces.first, null);

    logger.log('excluded message', logLevel: DaktelaLogLevel.verbose);
    expect(messages.length, 1);
    expect(errors.length, 1);
    expect(stackTraces.length, 1);

    var e = RangeError('out ouf bounds');
    logger.log('second', error: e);
    expect(messages.length, 2);
    expect(messages.last, 'second');
    expect(errors.length, 2);
    expect(errors.last, e);
    expect(stackTraces.length, 2);
    expect(stackTraces.last, null);
  });
}
