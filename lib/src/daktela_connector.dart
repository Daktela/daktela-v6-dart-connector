import 'dart:async';
import 'dart:convert';

import 'package:daktela_connector/src/daktela_auth_type.dart';
import 'package:daktela_connector/src/daktela_connector_config.dart';
import 'package:daktela_connector/src/daktela_logger.dart';
import 'package:daktela_connector/src/io_errors.dart' if (dart.library.io) 'package:daktela_connector/src/io_errors_io.dart';
import 'package:http/http.dart' as http;

class DaktelaConnector {
  static const _apiPrefix = 'api/v6/';
  static const _internalPrefix = 'internal/';

  static DaktelaConnector? _instance;

  late DaktelaConnectorConfig _config;
  final _defaultErrors = DaktelaErrorMessages();

  DaktelaConnector._();

  /// instance getter
  static DaktelaConnector get instance => _instance ??= DaktelaConnector._();

  DaktelaErrorMessages get _errors => _config.errors ?? _defaultErrors;

  ///config getter
  DaktelaConnectorConfig get config => _config;

  /// Bumped when the app sets a config for another instance or with other credentials (url, access token or refresh
  /// token differ), but not by a token rotation or a change of e.g. the language, so a response can tell whether it
  /// may still rotate the tokens of the current config.
  /// 0 until the first config is set. A successful POST login sent under the current config bumps it too (see
  /// [_parseResponse]).
  int _configGeneration = 0;

  /// config setter
  set config(DaktelaConnectorConfig config) {
    if (_configGeneration == 0 || config.url != _config.url || config.accessToken != _config.accessToken || config.refreshToken != _config.refreshToken) {
      _configGeneration++;
    }
    _config = config;
  }

  Map<String, String> prepareHeaders({Map<String, String>? headers}) {
    headers ??= {};
    var cookies = <String>[];
    if (_config.userAgent.isNotEmpty) {
      headers['User-Agent'] = _config.userAgent;
    }

    switch (_config.effectiveAuthType) {
      case DaktelaAuthType.header:
        if (_config.accessToken.isNotEmpty) {
          headers['X-AUTH-TOKEN'] = _headerSafe(_config.accessToken, 'accessToken');
        }
        break;
      case DaktelaAuthType.cookie:
        if (_config.accessToken.isNotEmpty) {
          cookies.add('c_user=${_headerSafe(_config.accessToken, 'accessToken', cookie: true)}');
        }
        break;
      case DaktelaAuthType.queryParam:
        // Token is added in query params, not headers
        break;
    }

    var refreshToken = _config.refreshToken;
    if (refreshToken != null && refreshToken.isNotEmpty) {
      cookies.add('c_refresh_token=${_headerSafe(refreshToken, 'refreshToken', cookie: true)}');
    }
    if (_config.acceptLanguage.isNotEmpty) {
      cookies.add('lang=${_config.acceptLanguage}');
      headers['Accept-Language'] = _config.acceptLanguage;
    }
    if (cookies.isNotEmpty) {
      headers['Cookie'] = cookies.join('; ');
    }
    if (_config.clientTimeZone.isNotEmpty) {
      headers['x-timezone-client'] = _config.clientTimeZone;
    }
    return headers;
  }

  /// A token can't be sent in a header if it holds a control character (e.g. a trailing "\n") or non-ASCII, nor in a
  /// cookie if it holds ";". dart:io would reject it with an error that repeats the whole header value, so it is
  /// rejected here first, with an error that names the field but not the value.
  static String _headerSafe(String token, String field, {bool cookie = false}) {
    if (_notHeaderSafe.hasMatch(token) || cookie && token.contains(';')) {
      throw FormatException('DaktelaConnectorConfig.$field contains a character that is not allowed in an HTTP header');
    }
    return token;
  }

  static final _notHeaderSafe = RegExp(r'[^\x20-\x7E]');

  /// Returns a copy of [query] with the access token added in query parameter auth. The caller's map is never modified.
  Map<String, dynamic>? _enrichQueryParams(Map<String, dynamic>? query) {
    if (_config.effectiveAuthType == DaktelaAuthType.queryParam) {
      return {...?query, 'accessToken': _config.accessToken};
    }
    return query;
  }

  Map<String, String> get _contentTypeJson => {'Content-Type': 'application/json'};

  /// Default clients for when [DaktelaConnectorConfig.httpClient] is not set: one per zone, created on first use and
  /// reused, so connections are pooled instead of leaking one client per request, and a client provided through
  /// `http.runWithClient` is used in its zone.
  final _defaultClients = Expando<http.Client>();

  http.Client get _client => _config.httpClient ?? (_defaultClients[Zone.current] ??= http.Client());

  /// HTTP GET method
  /// [endpoint] - name of endpoint
  /// [queryParameters] - map of query parameters (we recommend you to use [DaktelaQueryMap] to build request's query)
  /// [nestedDecoding] - flag for response decoding (default is true for standard response decoding)
  /// [internalEndpoint] - flag for use `/internal` endpoint prefix instead of standard `/api/v6` (default is false)
  /// [longPollingRequest] - flag for use long polling request timeout (default is false).
  Future<DaktelaResponse> get(String endpoint, {Map<String, dynamic>? queryParameters, bool nestedDecoding = true, bool internalEndpoint = false, bool longPollingRequest = false}) async {
    var sent = _sentWith('GET');
    Map<String, String> headers = prepareHeaders();
    logRequest('GET', endpoint, null, queryParameters, headers);
    var uri = _buildUri(endpoint, queryParameters, internal: internalEndpoint);
    var timeout = longPollingRequest ? _config.longPollingTimeout : _config.timeout;
    var response = await _send(endpoint, internalEndpoint, timeout, sent, (client) => _request(client, 'GET', uri, headers, sent.tokens));
    return _parseResponse(response, nestedDecoding, uri, sent);
  }

  /// HTTP POST method
  /// [endpoint] - name of endpoint
  /// [payload] - map of payload
  /// [queryParameters] - map of query parameters (we recommend you to use [DaktelaQueryMap] to build request's query)
  /// [nestedDecoding] - flag for response decoding (default is true for standard response decoding)
  Future<DaktelaResponse> post(String endpoint, {Map<String, dynamic>? payload, Map<String, dynamic>? queryParameters, bool nestedDecoding = true, bool internalEndpoint = false}) async {
    var sent = _sentWith('POST');
    Map<String, String> headers = prepareHeaders(headers: _contentTypeJson);
    logRequest('POST', endpoint, payload, queryParameters, headers);
    var uri = _buildUri(endpoint, queryParameters, internal: internalEndpoint);
    var body = jsonEncode(payload);
    var response = await _send(endpoint, internalEndpoint, _config.timeout, sent, (client) => _request(client, 'POST', uri, headers, sent.tokens, body));
    return _parseResponse(response, nestedDecoding, uri, sent);
  }

  /// HTTP PUT method
  /// [endpoint] - name of endpoint
  /// [payload] - map of payload
  /// [queryParameters] - map of query parameters (we recommend you to use [DaktelaQueryMap] to build request's query)
  /// [nestedDecoding] - flag for response decoding (default is true for standard response decoding)
  Future<DaktelaResponse> put(String endpoint, {Map<String, dynamic>? payload, Map<String, dynamic>? queryParameters, bool nestedDecoding = true, bool internalEndpoint = false}) async {
    var sent = _sentWith('PUT');
    Map<String, String> headers = prepareHeaders(headers: _contentTypeJson);
    logRequest('PUT', endpoint, payload, queryParameters, headers);
    var uri = _buildUri(endpoint, queryParameters, internal: internalEndpoint);
    var body = jsonEncode(payload);
    var response = await _send(endpoint, internalEndpoint, _config.timeout, sent, (client) => _request(client, 'PUT', uri, headers, sent.tokens, body));
    return _parseResponse(response, nestedDecoding, uri, sent);
  }

  /// HTTP DELETE method
  /// [endpoint] - name of endpoint
  /// [queryParameters] - map of query parameters (we recommend you to use [DaktelaQueryMap] to build request's query)
  /// [nestedDecoding] - flag for response decoding (default is true for standard response decoding)
  Future<DaktelaResponse> delete(String endpoint, {Map<String, dynamic>? queryParameters, bool nestedDecoding = true, bool internalEndpoint = false}) async {
    var sent = _sentWith('DELETE');
    Map<String, String> headers = prepareHeaders();
    logRequest('DELETE', endpoint, null, queryParameters, headers);
    var uri = _buildUri(endpoint, queryParameters, internal: internalEndpoint);
    var response = await _send(endpoint, internalEndpoint, _config.timeout, sent, (client) => _request(client, 'DELETE', uri, headers, sent.tokens));
    if (response.statusCode == 204) {
      _updateTokensFromCookies(response, sent.generation);
      return DaktelaResponse(response.statusCode, null, null);
    }
    return _parseResponse(response, nestedDecoding, uri, sent);
  }

  /// Sends a request and maps transport failures: a timeout to a [DaktelaException] with the timeout message, and a
  /// network failure ([http.ClientException], or a dart:io exception such as a SocketException or a TLS
  /// HandshakeException) to a [DaktelaConnectionException]. Anything else, e.g. a FormatException for an invalid
  /// header value or an exception of the app's own custom client, propagates unchanged. HTTP error responses are not
  /// failures here; [parseResponse] maps them afterwards.
  Future<http.Response> _send(String endpoint, bool internalEndpoint, Duration timeout, _SentWith sent, Future<http.Response> Function(http.Client client) send) async {
    var reportTimeout = _startTimeoutReport(sent.method, endpoint, internalEndpoint);
    try {
      return await send(_client).timeout(timeout);
    } on TimeoutException catch (e, st) {
      reportTimeout?.call();
      _log('Timeout', error: e, stackTrace: st);
      throw DaktelaException(0, _errors.timeout);
    } on Exception catch (e, st) {
      if (e is! http.ClientException && !isIOException(e)) rethrow;
      var cause = _redactError(e, sent.tokens);
      _log('Connection failed', error: cause, stackTrace: st, secrets: sent.tokens);
      throw DaktelaConnectionException(_errors.connection, cause: cause);
    }
  }

  /// Sends the request without letting the client follow redirects: dart:io would send X-AUTH-TOKEN on to any host a
  /// redirect names (it only drops headers such as Authorization and Cookie for another origin), and a browser would
  /// too if that host allows the header. The redirects dart:io followed are still followed, but only to the same origin
  /// (scheme, host and port) and at most [_maxRedirects] times: that of a GET, and a POST answered with 303 See Other,
  /// which is followed with a GET without the body. Any other redirect is logged, with where it leads but not its query,
  /// and its response returned as it is, which maps to a [DaktelaException] with its status code. A browser client
  /// can't hand a redirect back: with followRedirects false it fails on every redirect, which maps to a
  /// [DaktelaConnectionException]. [secrets] are the tokens the request was sent with, to redact in the log.
  Future<http.Response> _request(http.Client client, String method, Uri uri, Map<String, String> headers, Iterable<String> secrets, [String? body]) async {
    for (var redirects = 0;; redirects++) {
      // Built like BaseClient builds it for client.get() and the others: headers first, then the body.
      var request = http.Request(method, uri)
        ..followRedirects = false
        ..headers.addAll(headers);
      if (body != null) request.body = body;
      var response = await http.Response.fromStream(await client.send(request));
      if (!_redirectStatusCodes.contains(response.statusCode)) return response;
      var location = response.headers['location'];
      var target = location == null ? null : Uri.tryParse(location.trim());
      target = target == null ? null : uri.resolveUri(target);
      String? notFollowed;
      if (method != 'GET' && (method != 'POST' || response.statusCode != 303)) {
        notFollowed = 'only a GET, or a POST answered with 303, is redirected';
      } else if (location == null) {
        notFollowed = 'no Location';
      } else if (target == null) {
        notFollowed = 'invalid Location';
      } else if (!_isSameOrigin(uri, target)) {
        notFollowed = 'another origin';
      } else if (redirects == _maxRedirects) {
        notFollowed = 'more than $_maxRedirects redirects';
      }
      if (notFollowed != null) {
        // Only where it leads: its query, or user info, can hold a signature or another one-time credential.
        var leadsTo = target == null ? '' : ' ${target.scheme}:${target.hasAuthority ? '//${_hostPort(target)}' : ''}${target.path}';
        _log('Redirect not followed ($notFollowed): ${response.statusCode}$leadsTo', secrets: secrets);
        return response;
      }
      uri = target!;
      if (method == 'POST') {
        method = 'GET';
        body = null;
      }
    }
  }

  static const _redirectStatusCodes = [301, 302, 303, 307, 308];
  static const _maxRedirects = 5;

  static String _hostPort(Uri uri) => '${uri.host.contains(':') ? '[${uri.host}]' : uri.host}${uri.hasPort ? ':${uri.port}' : ''}';

  /// Hosts are compared as they are: Uri lowercases them.
  static bool _isSameOrigin(Uri a, Uri b) => a.scheme == b.scheme && a.host == b.host && a.port == b.port;

  /// Returns [error] without credentials. Errors without credentials are returned unchanged, so details such as an
  /// OS error code are kept. A [http.ClientException] with credentials becomes a plain [http.ClientException] with
  /// them removed from its message and URL; any other error with credentials is replaced by its cleaned text.
  Object _redactError(Object error, Iterable<String> secrets) {
    var text = '$error';
    var redactedText = _redactText(text, secrets);
    if (error is http.ClientException) {
      var message = _redactText(error.message, secrets);
      var uri = error.uri;
      // tryParse: a cleaned URL may no longer parse (e.g. *** as the port); then the copy has none.
      var redactedUri = uri == null ? null : Uri.tryParse(_redactText('$uri', secrets));
      // toString() is checked too: a subclass may show more than its message and URL.
      var clean = message == error.message && redactedUri == uri && redactedText == text;
      return clean ? error : http.ClientException(message, redactedUri);
    }
    return redactedText == text ? error : _RedactedError(redactedText);
  }

  static const _redacted = '***';

  void Function()? _startTimeoutReport(String method, String endpoint, bool internalEndpoint) {
    var onRequestTimeout = _config.logger?.onRequestTimeout;
    if (onRequestTimeout == null) return null;
    var timer = Stopwatch()..start();
    return () {
      var elapsed = timer.elapsed;
      var path = endpoint.split(RegExp('[?#]')).first;
      // A telemetry failure must not replace the request's timeout exception.
      Future<void>.microtask(() => onRequestTimeout(method, '/${internalEndpoint ? _internalPrefix : _apiPrefix}$path', elapsed)).ignore();
    };
  }

  Uri _buildUri(String endpoint, Map<String, dynamic>? query, {bool internal = false}) => Uri.https(_config.url, '${internal ? _internalPrefix : _apiPrefix}$endpoint', _enrichQueryParams(query));

  /// Logs the request. Credentials are replaced with `***` (see [_log]).
  void logRequest(String method, String endpoint, Map<String, dynamic>? payload, Map<String, dynamic>? queryParameters, Map<String, String>? headers) {
    if (!_logs(DaktelaLogLevel.minimal)) return;
    String output = '$method $endpoint';
    if (queryParameters != null) {
      output += ', QueryParams: ${_redactValue(queryParameters)}';
    }
    if (payload != null) {
      // Encode first, so values of objects with toJson() are redacted too.
      output += ', JSON payload: ${jsonEncode(_redactValue(jsonDecode(jsonEncode(payload))))}';
    }
    _log(output);
    if (headers != null && _logs(DaktelaLogLevel.verbose)) {
      _log(' Headers: ${_redactHeaders(headers)}', level: DaktelaLogLevel.verbose);
    }
  }

  /// Logs the response. Credentials are replaced with `***` (see [_log]), and so is the `result` of a login request.
  void logResponse(int statusCode, String url, dynamic body) => _logResponse(statusCode, url, _loginPath.hasMatch(Uri.tryParse(url)?.path ?? ''), body, const []);

  /// [secrets] are tokens to redact besides the current ones: those the request was sent with and those the response
  /// sets, which aren't in the config (yet, or anymore) when the response is logged.
  void _logResponse(int statusCode, String url, bool isLogin, dynamic body, Iterable<String> secrets) {
    if (!_logs(DaktelaLogLevel.minimal)) return;
    _log('->  $statusCode $url', secrets: secrets);
    if (!_logs(DaktelaLogLevel.verbose)) return;
    // A body that isn't a JSON object (e.g. a top-level array) is still redacted by key if it is JSON.
    var redactedBody = _redactValue(body is String ? _tryDecodeJson(body) ?? body : body);
    if (isLogin && redactedBody is Map && redactedBody.containsKey('result')) {
      redactedBody['result'] = _redacted;
    }
    _log('->  Response: $redactedBody', level: DaktelaLogLevel.verbose, secrets: secrets);
  }

  static Object? _tryDecodeJson(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  bool _logs(DaktelaLogLevel level) {
    var logger = _config.logger;
    return logger != null && Enum.compareByIndex(logger.level, level) >= 0;
  }

  /// The single exit to the logger. Every message gets a final pass, [_redactText].
  void _log(String message, {Object? error, StackTrace? stackTrace, DaktelaLogLevel level = DaktelaLogLevel.minimal, Iterable<String> secrets = const []}) {
    if (!_logs(level)) return;
    _config.logger!.log(_redactText(message, secrets, maxLength: _maxLogLength), error: error, stackTrace: stackTrace, logLevel: level);
  }

  /// Replaces with `***`, wherever they appear in [text]:
  /// - the current access and refresh token values and [secrets], as is and percent-encoded, longest first. Only
  ///   values of 8 or more characters: a short value (e.g. a placeholder) would blank out unrelated text;
  /// - the value of every `name=value` pair whose name is sensitive (see [_redactPairs]), e.g. `accessToken=` in a
  ///   logged URL or in an HTML error page, and the values of the `c_user=` and `c_refresh_token=` cookies;
  /// - the value of every pair that is itself percent-encoded and has a sensitive name (see [_redactEncodedPairs]),
  ///   e.g. a URL with `%3Fpassword%3D` passed in another URL's query.
  /// A text longer than [maxLength] is cut to it after the token values are replaced, so the cut can't leave the start
  /// of a token readable, and before the pair passes, which take longer per character.
  /// Not covered: a sensitive key in JSON that is itself text, e.g. a string value holding `jsonEncode(...)` or JSON in an
  /// error page (`"password":"..."`): only `name=value` pairs are found in text. Its value is only redacted if it is a
  /// token the connector knows.
  String _redactText(String text, Iterable<String> secrets, {int? maxLength}) {
    var forms = <String>{};
    for (var secret in [..._currentTokens, ...secrets]) {
      if (secret.length >= 8) {
        forms.addAll([secret, Uri.encodeQueryComponent(secret), Uri.encodeComponent(secret)]);
      }
    }
    // Longest first, so a token that starts with another one isn't left half redacted.
    for (var form in forms.toList()..sort((a, b) => b.length - a.length)) {
      text = text.replaceAll(form, _redacted);
    }
    var cut = 0;
    if (maxLength != null && text.length > maxLength) {
      var end = maxLength;
      // Not between the two halves of a surrogate pair.
      if (_isLeadSurrogate(text.codeUnitAt(end - 1))) end--;
      cut = text.length - end;
      text = text.substring(0, end);
    }
    text = _redactEncodedPairs(_redactPairs(text));
    return cut == 0 ? text : '$text... ($cut more characters)';
  }

  static bool _isLeadSurrogate(int codeUnit) => codeUnit >= 0xD800 && codeUnit <= 0xDBFF;

  /// Log messages are cut to this length (see [_redactText]).
  static const _maxLogLength = 100000;

  /// Replaces the value of every `name=value` pair in [text] whose name is sensitive (see [_isSensitivePair]). Only a
  /// sensitive pair consumes its value (see [_valueEnd]), so the value of a harmless pair (`Server=db1;Password=...`)
  /// can't hide one that follows. Linear in the length of [text]: the names looked at end at different `=` and stop at
  /// the one before, and a value is read once.
  static String _redactPairs(String text) {
    StringBuffer? out;
    var copied = 0;
    for (var equals = text.indexOf('='); equals >= 0;) {
      var next = equals + 1;
      if (_isSensitivePair(text, equals)) {
        (out ??= StringBuffer())
          ..write(text.substring(copied, next))
          ..write(_redacted);
        copied = next = _valueEnd(text, next);
      }
      // An `=` inside a value that was just redacted is part of that value.
      equals = text.indexOf('=', next);
    }
    return out == null ? text : (out..write(text.substring(copied))).toString();
  }

  /// Whether the `=` at [equals] belongs to a pair with a sensitive name (see [_isSensitiveName]). The name is the run
  /// of characters before the `=` up to whitespace, `=`, `?`, `&`, `;`, `#`, a quote, `<` or `>`, so pairs are found in
  /// URLs, `&amp;`, JSON, HTML and other text. It can't reach into a value redacted before it: every value ends at
  /// such a character or right after a quote.
  static bool _isSensitivePair(String text, int equals) {
    var start = equals;
    while (start > 0 && _nameSeparator.matchAsPrefix(text, start - 1) == null) {
      start--;
    }
    return start < equals && _isSensitiveName(text.substring(start, equals));
  }

  static final _nameSeparator = RegExp(r'''[=&;#?\s"'<>]''');

  /// Whether [name] is sensitive (see [_isSensitiveKey]) once its `%XX` escapes are decoded, or the part of it after
  /// an encoded `?` or `&` (`%3F`, `%26`; e.g. an endpoint with its own `?`, which Uri.https encodes) is, or it ends
  /// with `c_user` after a character that can't be part of a word, as the cookie appears in text (`Cookie:c_user=`).
  static bool _isSensitiveName(String name) {
    var key = _normalizeKey(_decodeName(name));
    if (_isSensitiveNormalized(key) || name.endsWith('c_user') && (name.length == 6 || _wordCharacter.matchAsPrefix(name, name.length - 7) == null)) {
      return true;
    }
    // Such a part is the end of the name, and its normalized key the end of the name's (an encoded separator is
    // normalized away, and an escape can't span it). So the name contains and ends with whatever makes the part
    // sensitive, unless that is being exactly `c_user`: only then are the parts checked, shortest first.
    if (!key.endsWith('cuser')) return false;
    var part = '';
    for (var segment in name.split(_encodedSeparator).skip(1).toList().reversed) {
      part = _normalizeKey(_decodeName(segment)) + part;
      if (part == 'cuser') return true;
      if (part.length > 'cuser'.length) return false;
    }
    return false;
  }

  static final _encodedSeparator = RegExp('%3[Ff]|%26');
  static final _wordCharacter = RegExp('[A-Za-z0-9_]');

  /// The end of the value that starts at [start]. A quoted value, also with quotes escaped by backslashes as in
  /// JSON-encoded text (`\"...\"`, or `\\\"...\\\"` in text encoded twice), runs to the same quote escaped by the same
  /// number of backslashes, so not to a quote that belongs to text inside it, and to the end of the text if there is
  /// no such quote. A quote that opens the value of a sensitive pair (`token="`) doesn't end it either: that pair is
  /// inside the value (`password="a token="..."`), or the quote before it was never closed. Any other value runs up to
  /// `&`, whitespace, a quote, `<` or `>` (not `#`, which a cookie value can hold), and on through a quoted value it
  /// runs into that belongs to a sensitive pair (`apikey=XYZ;password="..."`).
  static int _valueEnd(String text, int start) {
    var quote = _openingQuote(text, start);
    if (quote != null) return _quotedValueEnd(text, start, quote);
    var end = _unquotedValue.matchAsPrefix(text, start)!.end;
    var equals = end;
    while (equals > start && text.codeUnitAt(equals - 1) == _backslash) {
      equals--;
    }
    equals--;
    if (end < text.length && _isQuote(text.codeUnitAt(end)) && equals >= start && text.codeUnitAt(equals) == _equalsSign && _isSensitivePair(text, equals)) {
      return _valueEnd(text, equals + 1);
    }
    return end;
  }

  /// Where the quote that opens a value starting at [start] is, after any backslashes, or null if it doesn't open with one.
  static int? _openingQuote(String text, int start) {
    var quote = start;
    while (quote < text.length && text.codeUnitAt(quote) == _backslash) {
      quote++;
    }
    return quote < text.length && _isQuote(text.codeUnitAt(quote)) ? quote : null;
  }

  /// The end of a value that starts at [start] with the quote at [quote] (see [_valueEnd]). Linear: the backslashes
  /// counted before each quote are different ones, and so are the names looked at before them.
  static int _quotedValueEnd(String text, int start, int quote) {
    var backslashes = quote - start;
    var quoteChar = text[quote];
    for (var close = text.indexOf(quoteChar, quote + 1); close >= 0; close = text.indexOf(quoteChar, close + 1)) {
      // Stops at the opening quote at the latest.
      var escapes = 0;
      while (escapes <= backslashes && text.codeUnitAt(close - 1 - escapes) == _backslash) {
        escapes++;
      }
      if (escapes != backslashes) continue;
      var equals = close - escapes - 1;
      if (equals > quote && text.codeUnitAt(equals) == _equalsSign && _isSensitivePair(text, equals)) continue;
      return close + 1;
    }
    return text.length;
  }

  /// Replaces the value of every pair that is itself percent-encoded and has a sensitive name, such as a URL passed in
  /// another URL's query (`next=%2Fx%3Fpassword%3D...`), also when it is encoded more than once (`%253D`). Runs after
  /// [_redactPairs] and only adds `***`, so nothing that pass redacted can show again. The name is the run of
  /// characters before the encoded `=` up to a character [_isSensitivePair] stops at, as is or encoded, and is checked
  /// by [_isSensitiveName] as is and fully decoded (`%252Fc_user`). For the value, see [_encodedValueEnd]. Linear: one
  /// scan forward, in which the names are the runs between separators and each value is read once.
  static String _redactEncodedPairs(String text) {
    if (!text.contains('%') || !text.contains(_encodedEquals)) return text;
    StringBuffer? out;
    var copied = 0;
    var nameStart = 0;
    for (var i = 0; i < text.length;) {
      var escape = _encodedCharacterAt(text, i);
      if (escape == null) {
        if (_nameSeparator.matchAsPrefix(text, i) != null) nameStart = i + 1;
        i++;
        continue;
      }
      var code = _encodedCode(escape);
      if (code == _equalsSign && _isSensitiveEncodedName(text.substring(nameStart, i))) {
        var end = _encodedValueEnd(text, escape.end, escape[0]!.length);
        (out ??= StringBuffer())
          ..write(text.substring(copied, escape.end))
          ..write(_redacted);
        copied = i = nameStart = end;
      } else {
        if (_encodedNameSeparators.contains(code)) nameStart = escape.end;
        i = escape.end;
      }
    }
    return out == null ? text : (out..write(text.substring(copied))).toString();
  }

  static bool _isSensitiveEncodedName(String name) => _isSensitiveName(name) || _isSensitiveName(_decodeFully(name));

  /// Decodes every escape, however often it is encoded (`%252F` is `/`).
  static String _decodeFully(String name) => name.replaceAllMapped(_encodedCharacter, (escape) => String.fromCharCode(_encodedCode(escape)));

  /// The end of the value of an encoded pair (see [_redactEncodedPairs]) that starts at [start]. [depth] is the length
  /// of the pair's encoded `=` (`%3D`, `%253D`, ...). A value runs up to `&`, whitespace, `<` or `>`, as is or encoded
  /// no deeper than the `=`, or a `"` as is: one encoded deeper is part of the value (`%3Dp%2520w` is the value
  /// `p%20w`), and so are a `'` and an encoded quote (`it's`, `it%27s`), as `Uri.encodeComponent` and JavaScript's
  /// `encodeURIComponent` don't encode `'`. A quoted part at the start, opened by a quote as is (see [_valueEnd]) or
  /// one encoded as deep as the `=`, is read to its closing quote first, so a terminator inside it doesn't end the
  /// value; a query value isn't quoted, so the value goes on after it (`'ab'cd`).
  static int _encodedValueEnd(String text, int start, int depth) {
    var unquoted = start;
    var rawQuote = _openingQuote(text, start);
    var opening = _encodedCharacterAt(text, start);
    if (rawQuote != null) {
      unquoted = _quotedValueEnd(text, start, rawQuote);
    } else if (opening != null && opening[0]!.length == depth && _isQuote(_encodedCode(opening))) {
      unquoted = _encodedQuotedEnd(text, opening.end, opening[0]!, depth);
    }
    for (var i = unquoted; i < text.length;) {
      var escape = _encodedCharacterAt(text, i);
      if (escape == null) {
        if (_encodedValueTerminator.matchAsPrefix(text, i) != null) return i;
        i++;
      } else if (escape[0]!.length <= depth && _encodedValueTerminators.contains(_encodedCode(escape))) {
        return i;
      } else {
        i = escape.end;
      }
    }
    return text.length;
  }

  /// The end of a quoted part opened by the encoded [quote] (see [_encodedValueEnd]), searched from [from]: after the
  /// same encoded quote, not one after an odd number of backslashes encoded as deep (`%5C%22`), or the end of the text.
  static int _encodedQuotedEnd(String text, int from, String quote, int depth) {
    for (var i = from; i < text.length;) {
      var escape = _encodedCharacterAt(text, i);
      if (escape == null) {
        i++;
      } else if (escape[0] == quote && !_isEscapedQuote(text, i, depth)) {
        return escape.end;
      } else {
        i = escape.end;
      }
    }
    return text.length;
  }

  /// Whether the encoded quote at [index] follows an odd number of backslashes encoded as deep ([depth], see
  /// [_encodedValueEnd]). Linear: the backslashes counted before each quote are different ones.
  static bool _isEscapedQuote(String text, int index, int depth) {
    var backslashes = 0;
    for (var start = index - depth; start >= 0; start -= depth) {
      var escape = _encodedCharacterAt(text, start);
      if (escape == null || escape.end != start + depth || _encodedCode(escape) != _backslash) break;
      backslashes++;
    }
    return backslashes.isOdd;
  }

  /// A `%XX` escape at [index], also one encoded again (`%25XX`, `%2525XX`, ...).
  static Match? _encodedCharacterAt(String text, int index) => index < text.length && text.codeUnitAt(index) == _percentSign ? _encodedCharacter.matchAsPrefix(text, index) : null;

  /// The character an escape found by [_encodedCharacterAt] stands for.
  static int _encodedCode(Match escape) => int.parse(escape[1]!, radix: 16);

  static final _encodedCharacter = RegExp('%(?:25)*([0-9A-Fa-f]{2})');
  static final _encodedEquals = RegExp('%(?:25)*3[Dd]');
  static final _encodedValueTerminator = RegExp(r'[&\s"<>]');
  static const _percentSign = 0x25;
  static const _encodedValueTerminators = {0x26, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0x3C, 0x3E};

  /// [_encodedValueTerminators], and the other characters a name stops at: quotes, `=`, `;`, `#` and `?`.
  static const _encodedNameSeparators = {..._encodedValueTerminators, 0x22, 0x27, 0x3D, 0x3B, 0x23, 0x3F};

  static bool _isQuote(int codeUnit) => codeUnit == _doubleQuote || codeUnit == _singleQuote;

  static const _backslash = 0x5C;
  static const _equalsSign = 0x3D;
  static const _doubleQuote = 0x22;
  static const _singleQuote = 0x27;
  static final _unquotedValue = RegExp(r'''[^&\s"'<>]*''');

  /// Decodes `%XX` escapes byte by byte. It never throws and never gives up on the whole name: a sensitive name stays
  /// recognizable around a malformed escape (`bad%`) or one that isn't UTF-8 (`pass%E9`).
  static String _decodeName(String name) => name.replaceAllMapped(_percentEscape, (match) => String.fromCharCode(int.parse(match[1]!, radix: 16)));

  static final _percentEscape = RegExp('%([0-9A-Fa-f]{2})');

  List<String> get _currentTokens => [_config.accessToken, if (_config.refreshToken != null) _config.refreshToken!];

  /// What a request is sent with, captured before it is sent: see [_SentWith].
  _SentWith _sentWith(String method) => _SentWith(method, _configGeneration, _currentTokens);

  static final _loginPath = RegExp(r'/login(\.json)?$');

  static final _tokenInCookie = RegExp(r'\b(c_user|c_refresh_token)=[^;]*');

  static final _notAlphanumeric = RegExp('[^a-z0-9]');
  static const _sensitiveNameParts = ['password', 'passwd', 'pwd', 'token', 'secret', 'credential', 'authorization', 'apikey'];

  /// Keys whose values are never logged: names that contain password, passwd, pwd, token, secret, credential,
  /// authorization or api key, or end with pass, in any letter case and ignoring other characters than letters and
  /// digits (accessToken, refresh_token, sip_password, X-AUTH-TOKEN, api_key, user[pass], ...), and `c_user`.
  static bool _isSensitiveKey(Object? key) => _isSensitiveNormalized(_normalizeKey('$key'));

  static String _normalizeKey(String key) => key.toLowerCase().replaceAll(_notAlphanumeric, '');

  static bool _isSensitiveNormalized(String key) => key == 'cuser' || key.endsWith('pass') || _sensitiveNameParts.any(key.contains);

  /// Returns a copy of [value] with the values of sensitive keys replaced, in maps and lists. Levels deeper than
  /// [_maxDepth] are replaced with `...`, so a deeply nested response can't overflow the stack while logging.
  static dynamic _redactValue(dynamic value, [int depth = 0]) {
    if ((value is Map || value is List) && depth >= _maxDepth) return '...';
    if (value is Map) {
      return value.map((key, item) => MapEntry(key, _isSensitiveKey(key) ? _redacted : _redactValue(item, depth + 1)));
    }
    if (value is List) {
      return value.map((item) => _redactValue(item, depth + 1)).toList();
    }
    return value;
  }

  /// How deep the connector walks into nested maps and lists of a response: when logging it and when reading its
  /// error message.
  static const _maxDepth = 32;

  /// X-AUTH-TOKEN (and any other header with a sensitive name, see [_isSensitiveKey]) and the token cookies.
  static Map<String, String> _redactHeaders(Map<String, String> headers) => headers.map((name, value) {
        if (_isSensitiveKey(name)) return MapEntry(name, _redacted);
        if (name.toLowerCase() == 'cookie') return MapEntry(name, value.replaceAllMapped(_tokenInCookie, (match) => '${match[1]}=$_redacted'));
        return MapEntry(name, value);
      });

  DaktelaResponse parseResponse(http.Response response, bool nestedDecoding) => _parseResponse(response, nestedDecoding, response.request?.url, _sentWith(response.request?.method ?? ''));

  /// [requestUri] is the URL the connector built for the request, so the login check doesn't depend on whether the
  /// client attached the request to the response.
  DaktelaResponse _parseResponse(http.Response response, bool nestedDecoding, Uri? requestUri, _SentWith sent) {
    Map<String, dynamic>? decodedBody = _decodeBody(response.body);
    var isLogin = _loginPath.hasMatch(requestUri?.path ?? '');
    // Tokens before logging, so nothing that goes wrong while logging can lose a rotation.
    _updateTokensFromCookies(response, sent.generation);
    var loggedIn = isLogin && sent.method.toUpperCase() == 'POST' && (response.statusCode == 200 || response.statusCode == 201);
    if (loggedIn && sent.generation == _configGeneration) {
      // A login starts a new session, maybe of another user. Responses to requests sent before it must not rotate its
      // tokens, even when the app then sets a config that looks unchanged because this response already set them.
      // A login that belongs to an earlier config (the app has switched since) doesn't end the current session.
      _configGeneration++;
    }
    var secrets = [...sent.tokens, for (var cookie in _tokenCookies(response)) cookie.value];
    _logResponse(response.statusCode, '${requestUri ?? ''}', isLogin, decodedBody ?? response.body, secrets);

    // A non-JSON body (e.g. an HTML page from a proxy) still maps to a DaktelaException by status code.
    Map<String, dynamic> body = decodedBody ?? {};
    if (response.statusCode == 200 || response.statusCode == 201) {
      if (decodedBody == null) {
        throw DaktelaException(response.statusCode, _errors.general);
      }
      dynamic result = body['result'];
      String time = body['_time'] ?? '';
      int? total = body['total'] is int ? body['total'] : null;
      if (nestedDecoding && result is Map<String, dynamic>) {
        total = result['total'];
        if (result['data'] != null) {
          result = result['data'];
        }
      }
      return DaktelaResponse(response.statusCode, result, total, time: DateTime.tryParse(time), timeZone: body['_timezone'], headers: response.headers);
    } else if (response.statusCode == 401) {
      throw DaktelaUnauthorizedException(_errors.unauthorized);
    } else if (response.statusCode == 404) {
      throw DaktelaNotFoundException(_errors.notFound);
    }
    String? apiError = _parseApiError(body);
    throw DaktelaException(response.statusCode, apiError ?? _errors.general);
  }

  /// Returns the JSON object in [body], `{}` for an empty body, or null when the body is not a JSON object.
  Map<String, dynamic>? _decodeBody(String body) {
    if (body.isEmpty) return {};
    try {
      var decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  /// Applies tokens the server rotated through Set-Cookie, unless the app has set another config since the request
  /// started: that config may be for another instance or user, which must not receive this response's token.
  void _updateTokensFromCookies(http.Response response, int generation) {
    if (generation != _configGeneration) return;
    String? newAccessToken;
    String? newRefreshToken;

    for (var cookie in _tokenCookies(response)) {
      // A deleted or expired cookie means "forget it", not "use this value as the token".
      if (cookie.value.isEmpty || cookie.value == 'deleted' || _isExpiredCookie(cookie.attributes)) continue;
      if (cookie.name == 'c_user') {
        newAccessToken = cookie.value;
      } else {
        newRefreshToken = cookie.value;
      }
    }

    if (newAccessToken != null && newAccessToken != _config.accessToken || newRefreshToken != null && newRefreshToken != _config.refreshToken) {
      _config = _config.copyWith(accessToken: newAccessToken ?? _config.accessToken, refreshToken: newRefreshToken ?? _config.refreshToken);
    }
  }

  /// The `c_user` and `c_refresh_token` cookies the response sets, in order, whether valid or not.
  static List<_TokenCookie> _tokenCookies(http.Response response) {
    var setCookie = response.headers['set-cookie'];
    if (setCookie == null) return const [];
    var cookies = <_TokenCookie>[];
    for (var cookie in setCookie.split(_setCookieSeparator)) {
      var parts = cookie.split(';');
      var nameValue = parts.first;
      var separator = nameValue.indexOf('=');
      if (separator <= 0) continue;
      var name = nameValue.substring(0, separator).trim();
      if (name == 'c_user' || name == 'c_refresh_token') {
        cookies.add(_TokenCookie(name, nameValue.substring(separator + 1).trim(), parts.skip(1)));
      }
    }
    return cookies;
  }

  /// The http package joins multiple Set-Cookie headers with a comma. Only split where a new `name=` follows,
  /// because Expires dates contain commas too ("Thu, 01-Jan-1970 ...").
  static final _setCookieSeparator = RegExp(r',\s*(?=[^;,=\s]+=)');

  /// Max-Age takes precedence over Expires (RFC 6265). An Expires date only counts as expired when it is
  /// more than a day in the past, so a device clock that runs ahead doesn't discard a freshly rotated token.
  bool _isExpiredCookie(Iterable<String> attributes) {
    DateTime? expires;
    for (var attribute in attributes) {
      var separator = attribute.indexOf('=');
      if (separator < 0) continue;
      var key = attribute.substring(0, separator).trim().toLowerCase();
      var value = attribute.substring(separator + 1).trim();
      if (key == 'max-age') {
        var seconds = int.tryParse(value);
        if (seconds != null) return seconds <= 0;
      } else if (key == 'expires') {
        expires = _parseCookieDate(value);
      }
    }
    return expires != null && expires.isBefore(DateTime.now().toUtc().subtract(const Duration(days: 1)));
  }

  static final _cookieDate = RegExp(r'(\d{1,2})[\s-]+([A-Za-z]{3})[A-Za-z]*[\s-]+(\d{2,4})\s+(\d{1,2}):(\d{2}):(\d{2})');
  static const _months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

  /// Parses the cookie date formats servers send: "Thu, 01 Jan 1970 00:00:00 GMT" and "Thu, 01-Jan-1970 00:00:00 GMT".
  DateTime? _parseCookieDate(String value) {
    var match = _cookieDate.firstMatch(value);
    if (match == null) return null;
    var month = _months.indexOf(match.group(2)!.toLowerCase());
    if (month < 0) return null;
    var year = int.parse(match.group(3)!);
    if (year < 100) year += year < 70 ? 2000 : 1900;
    return DateTime.utc(year, month + 1, int.parse(match.group(1)!), int.parse(match.group(4)!), int.parse(match.group(5)!), int.parse(match.group(6)!));
  }

  String? _parseApiError(Map<String, dynamic> body) {
    if (body.containsKey('error')) {
      dynamic error = body['error'];
      if (error is List) {
        return _getApiErrorValues(error);
      } else if (error is Map<String, dynamic>) {
        return _iterateThroughErrorObjects(error);
      }
    }
    return null;
  }

  /// [depth] counts the levels of nesting: levels deeper than [_maxDepth] are left out of the message, so a deeply
  /// nested error can't overflow the stack.
  String? _getApiErrorValues(List<dynamic> errors, [int depth = 0]) {
    if (depth >= _maxDepth) return null;
    List<String> errorMessages = [];
    for (var element in errors) {
      if (element is String) {
        errorMessages.add(element);
      } else if (element is Map<String, dynamic>) {
        String? errorMessage = _iterateThroughErrorObjects(element, depth + 1);
        if (errorMessage != null) {
          errorMessages.add(errorMessage);
        }
      }
    }
    return errorMessages.isNotEmpty ? errorMessages.join(', ') : null;
  }

  /// See [_getApiErrorValues] for [depth].
  String? _iterateThroughErrorObjects(Map<String, dynamic> map, [int depth = 0]) {
    if (depth >= _maxDepth) return null;
    List<String> errorMessages = [];
    for (var key in map.keys) {
      if (map[key] is Map<String, dynamic>) {
        String? errorMessage = _iterateThroughErrorObjects(map[key], depth + 1);
        if (errorMessage != null) {
          errorMessages.add(errorMessage);
        }
      } else if (map[key] is String) {
        errorMessages.add('$key: ${map[key]}');
      } else if (map[key] is List) {
        String? errorMessage = _getApiErrorValues(map[key], depth + 1);
        if (errorMessage != null) {
          errorMessages.add('$key: $errorMessage');
        }
      } else {
        errorMessages.add('$key: ${map[key].toString()}');
      }
    }
    return errorMessages.isNotEmpty ? errorMessages.join(', ') : null;
  }
}

/// Error response from server
/// [statusCode] of response,
/// error [message].
class DaktelaException implements Exception {
  final int statusCode;
  final String message;

  DaktelaException(this.statusCode, this.message);

  @override
  String toString() {
    return message;
  }
}

/// Thrown in case of invalid credentials
class DaktelaUnauthorizedException extends DaktelaException {
  DaktelaUnauthorizedException(String message) : super(401, message);
}

/// Thrown in case of invalid credentials
class DaktelaNotFoundException extends DaktelaException {
  DaktelaNotFoundException(String message) : super(404, message);
}

/// Thrown when a request gets no response, e.g. no network, a refused or reset connection, or a TLS failure.
/// [statusCode] is 0, as for timeouts.
class DaktelaConnectionException extends DaktelaException {
  /// The underlying error, e.g. a ClientException, SocketException or HandshakeException, with credentials removed.
  final Object? cause;

  DaktelaConnectionException(String message, {this.cause}) : super(0, message);
}

/// What a request was sent with: its [method], the config [generation], which decides whether its response may still rotate tokens,
/// and the [tokens] it carried, which stay out of logs even if the config changes before the response arrives.
class _SentWith {
  final String method;
  final int generation;
  final List<String> tokens;

  _SentWith(this.method, this.generation, this.tokens);
}

class _TokenCookie {
  final String name;
  final String value;
  final Iterable<String> attributes;

  _TokenCookie(this.name, this.value, this.attributes);
}

/// Stands in for an error whose text contained a credential; only the cleaned text is kept.
class _RedactedError implements Exception {
  final String _text;

  _RedactedError(this._text);

  @override
  String toString() => _text;
}

/// Standard response from server
/// [statusCode] of response,
/// [result] contains returned data,
/// [total] is total number of records (in case this number is contained in response),
/// [time] is DateTime returned in response.
/// [timeZone] is time zone of [time].
/// [headers] of response
class DaktelaResponse {
  final int statusCode;
  final dynamic result;
  final int? total;
  final DateTime? time;
  final String? timeZone;
  final Map<String, String> headers;

  DaktelaResponse(this.statusCode, this.result, this.total, {this.time, this.timeZone, this.headers = const {}});
}
