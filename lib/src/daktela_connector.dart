import 'dart:async';
import 'dart:convert';

import 'package:daktela_connector/src/daktela_auth_type.dart';
import 'package:daktela_connector/src/daktela_connector_config.dart';
import 'package:daktela_connector/src/daktela_logger.dart';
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

  /// config setter
  set config(DaktelaConnectorConfig config) {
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
          headers['X-AUTH-TOKEN'] = _config.accessToken;
        }
        break;
      case DaktelaAuthType.cookie:
        if (_config.accessToken.isNotEmpty) {
          cookies.add('c_user=${_config.accessToken}');
        }
        break;
      case DaktelaAuthType.queryParam:
        // Token is added in query params, not headers
        break;
    }

    var refreshToken = _config.refreshToken;
    if (refreshToken != null && refreshToken.isNotEmpty) {
      cookies.add('c_refresh_token=$refreshToken');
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

  /// Returns a copy of [query] with the access token added in query parameter auth. The caller's map is never modified.
  Map<String, dynamic>? _enrichQueryParams(Map<String, dynamic>? query) {
    if (_config.effectiveAuthType == DaktelaAuthType.queryParam) {
      return {...?query, 'accessToken': _config.accessToken};
    }
    return query;
  }

  Map<String, String> get _contentTypeJson => {'Content-Type': 'application/json'};

  /// Used when [DaktelaConnectorConfig.httpClient] is not set. Created once and reused, so connections are pooled
  /// instead of leaking one client per request.
  http.Client? _defaultClient;

  http.Client get _client => _config.httpClient ?? (_defaultClient ??= http.Client());

  /// HTTP GET method
  /// [endpoint] - name of endpoint
  /// [queryParameters] - map of query parameters (we recommend you to use [DaktelaQueryMap] to build request's query)
  /// [nestedDecoding] - flag for response decoding (default is true for standard response decoding)
  /// [internalEndpoint] - flag for use `/internal` endpoint prefix instead of standard `/api/v6` (default is false)
  /// [longPollingRequest] - flag for use long polling request timeout (default is false).
  Future<DaktelaResponse> get(String endpoint, {Map<String, dynamic>? queryParameters, bool nestedDecoding = true, bool internalEndpoint = false, bool longPollingRequest = false}) async {
    Map<String, String> headers = prepareHeaders();
    logRequest('GET', endpoint, null, queryParameters, headers);
    var uri = _buildUri(endpoint, queryParameters, internal: internalEndpoint);
    var timeout = longPollingRequest ? _config.longPollingTimeout : _config.timeout;
    var response = await _send('GET', endpoint, internalEndpoint, timeout, (client) => client.get(uri, headers: headers));
    return parseResponse(response, nestedDecoding);
  }

  /// HTTP POST method
  /// [endpoint] - name of endpoint
  /// [payload] - map of payload
  /// [queryParameters] - map of query parameters (we recommend you to use [DaktelaQueryMap] to build request's query)
  /// [nestedDecoding] - flag for response decoding (default is true for standard response decoding)
  Future<DaktelaResponse> post(String endpoint, {Map<String, dynamic>? payload, Map<String, dynamic>? queryParameters, bool nestedDecoding = true, bool internalEndpoint = false}) async {
    Map<String, String> headers = prepareHeaders(headers: _contentTypeJson);
    logRequest('POST', endpoint, payload, queryParameters, headers);
    var uri = _buildUri(endpoint, queryParameters, internal: internalEndpoint);
    var body = jsonEncode(payload);
    var response = await _send('POST', endpoint, internalEndpoint, _config.timeout, (client) => client.post(uri, body: body, headers: headers));
    return parseResponse(response, nestedDecoding);
  }

  /// HTTP PUT method
  /// [endpoint] - name of endpoint
  /// [payload] - map of payload
  /// [queryParameters] - map of query parameters (we recommend you to use [DaktelaQueryMap] to build request's query)
  /// [nestedDecoding] - flag for response decoding (default is true for standard response decoding)
  Future<DaktelaResponse> put(String endpoint, {Map<String, dynamic>? payload, Map<String, dynamic>? queryParameters, bool nestedDecoding = true, bool internalEndpoint = false}) async {
    Map<String, String> headers = prepareHeaders(headers: _contentTypeJson);
    logRequest('PUT', endpoint, payload, queryParameters, headers);
    var uri = _buildUri(endpoint, queryParameters, internal: internalEndpoint);
    var body = jsonEncode(payload);
    var response = await _send('PUT', endpoint, internalEndpoint, _config.timeout, (client) => client.put(uri, body: body, headers: headers));
    return parseResponse(response, nestedDecoding);
  }

  /// HTTP DELETE method
  /// [endpoint] - name of endpoint
  /// [queryParameters] - map of query parameters (we recommend you to use [DaktelaQueryMap] to build request's query)
  /// [nestedDecoding] - flag for response decoding (default is true for standard response decoding)
  Future<DaktelaResponse> delete(String endpoint, {Map<String, dynamic>? queryParameters, bool nestedDecoding = true, bool internalEndpoint = false}) async {
    Map<String, String> headers = prepareHeaders();
    logRequest('DELETE', endpoint, null, queryParameters, headers);
    var uri = _buildUri(endpoint, queryParameters, internal: internalEndpoint);
    var response = await _send('DELETE', endpoint, internalEndpoint, _config.timeout, (client) => client.delete(uri, headers: headers));
    if (response.statusCode == 204) {
      _updateTokensFromCookies(response);
      return DaktelaResponse(response.statusCode, null, null);
    }
    return parseResponse(response, nestedDecoding);
  }

  /// Sends a request and maps transport failures: a timeout to a [DaktelaException] with the timeout message, and any
  /// other exception (no network, connection reset, TLS failure, ...) to a [DaktelaConnectionException]. HTTP error
  /// responses are not failures here; [parseResponse] maps them afterwards.
  Future<http.Response> _send(String method, String endpoint, bool internalEndpoint, Duration timeout, Future<http.Response> Function(http.Client client) send) async {
    var reportTimeout = _startTimeoutReport(method, endpoint, internalEndpoint);
    try {
      return await send(_client).timeout(timeout);
    } on TimeoutException catch (e, st) {
      reportTimeout?.call();
      _config.logger?.log('Timeout', error: e, stackTrace: st);
      throw DaktelaException(0, _errors.timeout);
    } on Exception catch (e, st) {
      _config.logger?.log('Connection failed', error: _redactError(e), stackTrace: st);
      throw DaktelaConnectionException(_errors.connection);
    }
  }

  /// A [http.ClientException] carries the request URL, which holds the access token in query parameter auth.
  Object _redactError(Exception e) {
    var uri = e is http.ClientException ? e.uri : null;
    return uri == null ? e : http.ClientException((e as http.ClientException).message, _redactUri(uri));
  }

  static Uri _redactUri(Uri uri) => Uri.parse(_redactUrl(uri.toString()));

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

  /// Logs the request. Access tokens, refresh tokens and passwords are replaced with `***`.
  void logRequest(String method, String endpoint, Map<String, dynamic>? payload, Map<String, dynamic>? queryParameters, Map<String, String>? headers) {
    String output = '$method $endpoint';
    if (queryParameters != null) {
      output += ', QueryParams: ${_redactValue(queryParameters)}';
    }
    if (payload != null) {
      output += ', JSON payload: ${jsonEncode(_redactValue(payload))}';
    }
    _config.logger?.log(output, logLevel: DaktelaLogLevel.minimal);
    if (headers != null) {
      _config.logger?.log(' Headers: ${_redactHeaders(headers)}', logLevel: DaktelaLogLevel.verbose);
    }
  }

  /// Logs the response. Access tokens, refresh tokens and passwords are replaced with `***`, and so is the token a
  /// `login` request returns in `result`.
  void logResponse(int statusCode, String url, dynamic body) {
    _config.logger?.log('->  $statusCode ${_redactUrl(url)}', logLevel: DaktelaLogLevel.minimal);
    var redactedBody = _redactValue(body);
    if (redactedBody is Map && redactedBody.containsKey('result') && _loginPath.hasMatch(Uri.tryParse(url)?.path ?? '')) {
      redactedBody['result'] = _redacted;
    }
    _config.logger?.log('->  Response: $redactedBody', logLevel: DaktelaLogLevel.verbose);
  }

  static final _loginPath = RegExp(r'/login(\.json)?$');
  static const _sensitiveKeys = {'password', 'accesstoken', 'access_token', 'refreshtoken', 'refresh_token'};
  static final _tokenInUrl = RegExp(r'([?&]accessToken=)[^&#]*');
  static final _tokenInCookie = RegExp(r'\b(c_user|c_refresh_token)=[^;]*');

  /// Returns a copy of [value] with the values of sensitive keys replaced, at any depth of maps and lists.
  static dynamic _redactValue(dynamic value) {
    if (value is Map) {
      return value.map((key, item) => MapEntry(key, _sensitiveKeys.contains('$key'.toLowerCase()) ? _redacted : _redactValue(item)));
    }
    if (value is List) {
      return value.map(_redactValue).toList();
    }
    return value;
  }

  static Map<String, String> _redactHeaders(Map<String, String> headers) => headers.map((name, value) {
        switch (name.toLowerCase()) {
          case 'x-auth-token':
            return MapEntry(name, _redacted);
          case 'cookie':
            return MapEntry(name, value.replaceAllMapped(_tokenInCookie, (match) => '${match[1]}=$_redacted'));
          default:
            return MapEntry(name, value);
        }
      });

  static String _redactUrl(String url) => url.replaceAllMapped(_tokenInUrl, (match) => '${match[1]}$_redacted');

  DaktelaResponse parseResponse(http.Response response, bool nestedDecoding) {
    Map<String, dynamic>? decodedBody = _decodeBody(response.body);
    logResponse(response.statusCode, response.request?.url.toString() ?? '', decodedBody ?? response.body);
    _updateTokensFromCookies(response);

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

  void _updateTokensFromCookies(http.Response response) {
    var setCookie = response.headers['set-cookie'];
    if (setCookie == null) return;
    String? newAccessToken;
    String? newRefreshToken;

    for (var cookie in setCookie.split(_setCookieSeparator)) {
      var parts = cookie.split(';');
      var nameValue = parts.first;
      var separator = nameValue.indexOf('=');
      if (separator <= 0) continue;
      var name = nameValue.substring(0, separator).trim();
      var value = nameValue.substring(separator + 1).trim();
      if (name != 'c_user' && name != 'c_refresh_token') continue;
      // A deleted or expired cookie means "forget it", not "use this value as the token".
      if (value.isEmpty || value == 'deleted' || _isExpiredCookie(parts.skip(1))) continue;
      if (name == 'c_user') {
        newAccessToken = value;
      } else {
        newRefreshToken = value;
      }
    }

    if (newAccessToken != null && newAccessToken != _config.accessToken || newRefreshToken != null && newRefreshToken != _config.refreshToken) {
      _config = _config.copyWith(
        accessToken: newAccessToken ?? _config.accessToken,
        refreshToken: newRefreshToken ?? _config.refreshToken,
      );
    }
  }

  /// The http package joins multiple Set-Cookie headers with ", ". Only split where a new `name=` follows,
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

  String? _getApiErrorValues(List<dynamic> errors) {
    List<String> errorMessages = [];
    for (var element in errors) {
      if (element is String) {
        errorMessages.add(element);
      } else if (element is Map<String, dynamic>) {
        String? errorMessage = _iterateThroughErrorObjects(element);
        if (errorMessage != null) {
          errorMessages.add(errorMessage);
        }
      }
    }
    return errorMessages.isNotEmpty ? errorMessages.join(', ') : null;
  }

  String? _iterateThroughErrorObjects(Map<String, dynamic> map) {
    List<String> errorMessages = [];
    for (var key in map.keys) {
      if (map[key] is Map<String, dynamic>) {
        String? errorMessage = _iterateThroughErrorObjects(map[key]);
        if (errorMessage != null) {
          errorMessages.add(errorMessage);
        }
      } else if (map[key] is String) {
        errorMessages.add('$key: ${map[key]}');
      } else if (map[key] is List) {
        String? errorMessage = _getApiErrorValues(map[key]);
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
  DaktelaConnectionException(String message) : super(0, message);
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
