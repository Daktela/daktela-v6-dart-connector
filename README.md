# Daktela V6 Dart Connector

Daktela V6 Dart Connector is a library that lets your Dart/Flutter application connect to the [Daktela V6 REST API](https://customer.daktela.com/apihelp/v6/global/general-information). To use it, you need the [Daktela Contact Centre](https://daktela.com/) application purchased, installed and ready for use. Daktela Contact Centre handles all customer communication in one place, across channels such as calls, e-mails, web chats, SMS and social media.

## Setup

The connector requires the following:

* the host name of your Daktela instance, for example `my.daktela.com`,
* an access token for the Daktela V6 REST API, belonging to a user with the permissions your app needs. You can also obtain one by logging in through the connector (see below).

Add the package to your project:

```bash
dart pub add daktela_connector
```

## Usage

`DaktelaConnector` is a singleton class that sends CRUD requests to your Daktela instance.
It requires an instance of the configuration class `DaktelaConnectorConfig`. You must set at least the instance URL, and in most cases you'll also want to set the user's access token. The other options are listed below.

### DaktelaConnectorConfig
Configuration for `DaktelaConnector` with these options:
* `url` - host name of the instance (required), for example `'my.daktela.com'`, without `https://` or a path,
* `accessToken` - user's access token used for authentication,
* `refreshToken` - refresh token for instances that rotate access tokens (Daktela v32 and newer); it's sent in the `c_refresh_token` cookie. When a response rotates the access or refresh token through `Set-Cookie`, the connector updates its config, so read the current tokens from `DaktelaConnector.instance.config` when you need to store them,
* `timeout` - request timeout (default: 10 seconds),
* `longPollingTimeout` - timeout of long polling requests, if your app pulls data from the server in a loop (default: 30 seconds),
* `userAgent` - your app's user agent,
* `authType` - authentication method, a value of the `DaktelaAuthType` enum:
  * `DaktelaAuthType.header` - token in the X-AUTH-TOKEN header (default)
  * `DaktelaAuthType.cookie` - token in the Cookie header (`c_user`)
  * `DaktelaAuthType.queryParam` - token in the URL query parameter `accessToken`
* `cookieAuth` - **@deprecated**, use `authType` instead. Used only when `authType` is not set: `true` sends the access token in the Cookie header (same as `DaktelaAuthType.cookie`), `false` (default) sends it in the X-AUTH-TOKEN header (same as `DaktelaAuthType.header`). Before version 1.1.0, `false` meant the token was added to the query parameters; use `DaktelaAuthType.queryParam` for that,
* `httpClient` - custom `http.Client` (for example with custom certificates). When not set, the connector creates one default client per zone and reuses it (a client provided through `http.runWithClient` is respected). Requests are sent with the client's `send` method, and a custom client must honour `BaseRequest.followRedirects`, as the http package's own clients do (see redirects below),
* `acceptLanguage` - value of the Accept-Language header (also sent as the `lang` cookie),
* `clientTimeZone` - the client's time zone in IANA format, for example `'Europe/Prague'`, sent in the `x-timezone-client` header. The server applies it to authorized requests only,
* `logger` - instance of `DaktelaLogger`, which lets you plug in your own logging (see [Logging](#logging)),
* `errors` - instance of `DaktelaErrorMessages` for overriding the connector's default error messages (`general`, `timeout`, `unauthorized`, `notFound`, `connection`).

```dart
var logger = DaktelaLogger(
  callback: (String message, {Object? error, StackTrace? stackTrace}) {
    print(message);
    if (error != null) {
      print('Error:  $error');
    }
    if (stackTrace != null) {
      print('StackTrace:  $stackTrace');
    }
  },
);

var config = DaktelaConnectorConfig(
  url: 'my.daktela.com',
  accessToken: 'e10adc3949ba59abbe56e057f20f883e',
  userAgent: 'MyDaktelaClient-1.0.0',
  // authType defaults to DaktelaAuthType.header (X-AUTH-TOKEN)
  // other options: .cookie or .queryParam
  logger: logger,
  errors: DaktelaErrorMessages(general: 'Ooops'),
);
```

### Logging
`DaktelaLogger` has these options:
* `callback` - function called with each log message, and with `error` and `stackTrace` when a request fails (required),
* `level` - verbosity, a value of `DaktelaLogLevel`: `off`, `minimal` (default; request and response lines) or `verbose` (also headers and bodies),
* `onRequestTimeout` - optional callback called when a request times out, with the HTTP method, the request path without query parameters, and the elapsed time.

Credentials are replaced with `***` in log messages: the auth header and cookies, values of sensitive `name=value` pairs in URLs and other text (`accessToken=`, `password=`, ...), also percent-encoded inside another value (e.g. a URL with `%3Fpassword%3D...` in a query parameter), token values of 8 or more characters (current, sent with the request, or set by the response; also percent-encoded), values of keys with sensitive names (containing `password`, `token`, `secret`, `apikey`, ...; the CHANGELOG has the full list), and the token returned by login. Messages longer than 100,000 characters are cut after token values are replaced, and end with `... (N more characters)`.

### DaktelaConnector
This class lets you send GET, POST, PUT and DELETE requests. Two steps are needed first:
1) get the `DaktelaConnector` instance through the `instance` getter,
2) set a `DaktelaConnectorConfig` through the `config` setter.

Then you can call the methods `get`, `post`, `put` and `delete`, which send requests with the matching HTTP method.
Method parameters:
* `endpoint` - name of the endpoint (required), for example `'tickets.json'`,
* `queryParameters` - map (`Map<String, dynamic>`) of query parameters; we recommend building it with `DaktelaQueryMap`,
* `payload` - map (`Map<String, dynamic>`) sent as the JSON body of `post` and `put` requests,
* `nestedDecoding` - when `true` (default), a result of the form `{"data": ..., "total": ...}` is unwrapped, so `result` holds the data and `total` the total number of records,
* `internalEndpoint` - use the `/internal` endpoint prefix instead of the standard `/api/v6` (default: `false`),
* `longPollingRequest` - `get` only: use `longPollingTimeout` instead of `timeout` (default: `false`).

A successful request returns a `DaktelaResponse` with these properties:
* `statusCode` (`int`),
* `result` (`dynamic`) - the returned data,
* `total` (`int?`) - total number of records, if the response contains it,
* `time` (`DateTime?`) and `timeZone` (`String?`) - server time of the response and its time zone,
* `headers` (`Map<String, String>`) - response headers.

A request may throw a `DaktelaException` or one of its subclasses (`DaktelaUnauthorizedException`, `DaktelaNotFoundException`, `DaktelaConnectionException`). `DaktelaConnectionException` means the request got no response at all (no network, a refused or reset connection, a TLS failure). Like a timeout, it has `statusCode` 0, and its `cause` holds the original error with credentials removed. A token that can't be sent in an HTTP header (for example one ending with a newline) is rejected with a `FormatException`.

The connector doesn't let the HTTP client follow redirects, so the access token can't reach another host. It follows the redirects dart:io followed itself, only within the same origin (scheme, host and port) and at most 5 times: those of a GET request, and a POST answered with 303 See Other, which it follows with a GET. Any other redirect is logged and throws `DaktelaException` with the redirect's status code. In a browser, which doesn't show where a redirect leads, every redirect throws `DaktelaConnectionException`.

```dart
var connector = DaktelaConnector.instance..config = config;

String? accessToken;
try {
  var r = await connector.post('login.json', payload: {
    'username': 'user_1',
    'password': 'password_1',
    'only_token': '1',
  });
  accessToken = r.result as String;
} on DaktelaException catch (e) {
  print(e);
}
```

### Sorting, paging and filtering
When working with larger amounts of data, you can use pagination, sorting, filtering and field projection. Build the query parameters for these options with the static method `DaktelaQueryMap.build`, which takes these parameters:
* `DaktelaFilter? filter` - filter made of atomic parts (instances of `DaktelaFilterField`) and optional nested filters,
* `DaktelaSort? sort` - sorts data by one or more fields. It is also made of atomic parts (instances of `DaktelaSortField`),
* `DaktelaPagination? pagination` - loads data in batches (pages of `take` records, 15 by default),
* `String? search` - full-text search, supported by some endpoints,
* `List<String>? fields` - returns only the fields with the given names.

An example that requests tickets with query parameters:
```dart
var r = await connector.get(
  'tickets.json',
  queryParameters: DaktelaQueryMap.build(
    pagination: DaktelaPagination(take: 3),
    fields: ['name', 'title', 'category', 'user'],
    filter: DaktelaFilter.simple(DaktelaFilterField(field: 'stage', operator: 'eq', value: ['CLOSE'])),
    sort: DaktelaSort.simple(DaktelaSortField(field: 'edited', direction: 'desc')),
  ),
);
```

### Example
See the usage example in `example/example.dart`. It shows:
* custom logging through `DaktelaLogger`,
* obtaining an access token (logging in),
* a request to the `tickets.json` endpoint built with `DaktelaQueryMap`.
