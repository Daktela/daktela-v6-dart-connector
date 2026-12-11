# 1.3.1

Fixed:
- Security: log redaction covers a sensitive `name=value` pair that is itself percent-encoded inside another value, such as a URL passed in a query parameter (`next=%2Fhome%3Fpassword%3D...`), also with lowercase escapes or when encoded more than once (`%253D`). Its value is replaced with `***` up to an `&`, whitespace, `<` or `>`, as is or encoded no deeper than its `=`, or a `"` as is. So a value that holds such a character encoded deeper (`p%2526ss`), quotes, or an apostrophe, which `Uri.encodeComponent` leaves as is, is redacted whole. A value that opens with a quote, as is or encoded as deep as its `=`, is replaced up to its closing quote. Before, it was redacted only if it was a token the connector knows.

  Not covered: a sensitive key in JSON that is itself text, e.g. a string value holding `jsonEncode({'password': ...})`, or JSON in an error page. Only `name=value` pairs are found in text, so such a value is only redacted if it is a token the connector knows. This applies to all earlier versions too.

  Also not covered: text after the closing quote of a value that opens with a quote. For example `password='ab'cd` logs `cd`, in a plain pair as in earlier versions, and in an encoded one.

# 1.3.0

1.2.1 should have been a minor version: it raised the minimum Dart SDK to 3.4 (through http 1.3.0), and it changed how redirects and custom clients behave. 1.3.0 releases it as one, and 1.2.1 is retracted on pub.dev. Everything in the 1.2.1 entry below is part of 1.3.0: when you upgrade from 1.2.0, read both.

Fixed:
- A POST answered with 303 See Other is followed again within the same origin, with a GET without the body, as dart:io followed it up to 1.2.0. 1.2.1 threw `DaktelaException` with status 303 instead. A 303 to another origin still throws, so the token isn't sent there.

Changed:
- **SDK constraint:** the package now states the Dart 3.4 minimum that 1.2.1 already required through http 1.3.0 (`sdk: ">=3.4.0 <4.0.0"`).

# 1.2.1 (retracted, see 1.3.0)

Fixed:
- Security: the access token is no longer sent to another host when the server answers with a redirect. dart:io followed the redirects of GET requests, and POST requests answered with 303, to any host, and kept the `X-AUTH-TOKEN` header there; it only drops headers such as `Authorization` and `Cookie` for another origin. A browser does the same if the other host allows the header. The connector now tells the client not to follow redirects, and follows the redirect of a GET request itself, only within the same origin (scheme, host and port) and at most 5 times. A custom `httpClient` must honour `BaseRequest.followRedirects` for this; the http package's own clients do.
- An API `error` object nested very deeply no longer overflows the stack (`StackOverflowError`) while its message is read. Levels deeper than 32 are left out of the message, and the request throws `DaktelaException` with the response's status code as usual.
- Security: log redaction covers more cases:
  - a sensitive name at the end of a long run of text without separators, however long the run (1.2.0 skipped names longer than 128 characters);
  - quoted values: a value runs to the quote escaped by the same number of backslashes as the one that opened it, so text that is JSON-encoded twice, or mixes escaped and unescaped quotes, is covered too. A quote that opens the value of another sensitive pair doesn't end the value before it (`password="a token="..."`);
  - an unquoted value that runs on into another sensitive pair takes that pair's quoted value too (`apikey=XYZ;password="..."`). In 1.2.0 the quoted value was logged.

  Of the cases 1.2.0 listed as not covered, one remains: a pair that is itself percent-encoded inside another value. Its value is only caught when it is a token the connector knows.
- Logging a long message no longer blocks the app noticeably. Log messages longer than 100,000 characters are cut, after token values are replaced, and end with `... (N more characters)`. In 1.2.0, redacting 1 MB of hostile text took about 2 seconds, and a 6.6 MB payload (e.g. a base64 attachment) was logged in full in about 0.2 seconds. Each now takes a few tens of milliseconds.

Changed:
- **Redirects:** a redirect that the connector doesn't follow throws `DaktelaException` with the redirect's status code (e.g. 302): one to another origin, one of a POST, PUT or DELETE request, a sixth one in a row, or one without a valid `Location`. The connector logs it at the `minimal` level, with the scheme, host, port and path it leads to (not the query, which can hold a signature). Before, dart:io followed the GET redirects to any host and the POST 303 redirects. In a browser the connector can't see where a redirect leads, so there every redirect now throws `DaktelaConnectionException`. Configure the URL the API answers on directly.
- **Custom clients:** requests are now sent with `http.Client.send` instead of `get`, `post`, `put` and `delete`. A client that extends `http.BaseClient` keeps working, but its own overrides of those methods are no longer called. A fake that only stubs those methods (e.g. a mockito mock of `http.Client`) must stub `send` instead.
- **Dependency:** `http` 1.3.0 or newer is required, and with it Dart 3.4 or newer. Older versions of the http package ignore `followRedirects` in the browser, where the token could still follow a redirect to another host. Apps on an older Dart SDK keep resolving to 1.2.0.

# 1.2.0

Added:
- `DaktelaConnectionException` (status code 0), with the `DaktelaErrorMessages.connection` message (default "Connection failed") and a `cause` field holding the original error with credentials removed. It's thrown when a request gets no response at all: an `http.ClientException`, or a dart:io exception such as `SocketException` or a TLS `HandshakeException`.

Fixed:
- Security: credentials are removed from log messages. The connector replaces these with `***`:
  - the X-AUTH-TOKEN header and the `c_user` / `c_refresh_token` cookie values;
  - values of `name=value` pairs with a sensitive name (see below), such as `accessToken=` or `password=`, wherever they appear in a message (logged URLs, JSON, HTML error pages, error texts). Not covered: a pair that is itself percent-encoded inside another value; a pair whose `=` comes more than 128 characters after the previous separator (e.g. after a long run of text without spaces); and quoted values in text that is JSON-encoded twice or mixes escaped and unescaped quotes. Their values are only caught when they are tokens the connector knows (next rule);
  - access and refresh token values of 8 or more characters, as is or percent-encoded, anywhere in a message: the current ones, those the request was sent with, and those the response sets;
  - values of keys whose name contains `password`, `passwd`, `pwd`, `token`, `secret`, `credential`, `authorization` or `apikey`, or ends with `pass`, or is `c_user` (any letter case, ignoring characters other than letters and digits), at any depth of payloads (including objects with `toJson()`), query maps, headers and JSON response bodies (objects and arrays);
  - the `result` of `login.json` responses, which is the token when `only_token` is set;
  - credentials in errors passed to the logger.

  Before, the login password and, in query parameter auth, the access token were logged even at the default `minimal` level. "Timeout" and "Connection failed" messages now respect the log level, so `DaktelaLogLevel.off` silences them. Logged bodies are cut off below 32 levels of nesting (`...`).
- Security: a response that arrives after the app set a config for another instance or with other credentials (a different `url`, `accessToken` or `refreshToken`) no longer writes its rotated token into the new config. Before, a long poll still running during the switch could send the old instance's token to the new one. A successful login (`POST login.json`) starts a new session the same way, so a request of the previous user can't rotate tokens into the new user's session; reading the current login (`GET login.json`) doesn't. Setting a config that changes only other fields (e.g. `copyWith(acceptLanguage: 'cs')`) keeps the rotation.
- Security: a token that can't be sent in a header (a control character such as a trailing "\n", or non-ASCII; or `;` in a cookie) is rejected with a `FormatException` that names the field but not the value. Before, dart:io threw a `FormatException` that contained the token.
- A deleted or expired `c_user` / `c_refresh_token` cookie (for example `c_user=deleted; Max-Age=0`) no longer becomes the token; the current token is kept, and the server's next 401 tells the app to log in again. Several `Set-Cookie` headers in one response are now split correctly, even when an `Expires` date contains a comma.
- The `Cookie` header no longer starts with "; " outside cookie auth, and isn't sent at all when there are no cookies. An empty refresh token isn't sent.
- Without a custom `httpClient`, the connector created a new HTTP client for each request and never closed it. It now creates one default client per zone and reuses it.
- Query parameter auth no longer adds `accessToken` to the caller's `queryParameters` map, so a reused map no longer carries the token, and a `const` map no longer throws.

Changed:
- **Exception types:** network failures used to escape as raw `http.ClientException`, `SocketException` or `HandshakeException`, without being logged. They now throw `DaktelaConnectionException`. If you caught those types, catch `DaktelaConnectionException` (or `DaktelaException`) instead, and read the original error from `cause`. When the original error contains credentials (in query parameter auth, its URL holds the token), `cause` is a cleaned copy: a plain `http.ClientException`, or for other errors only their cleaned text. Other exceptions, such as a `FormatException` for an invalid header value or your own custom client's exceptions, propagate unchanged, as before.
- **Default client:** connections are now kept alive and reused between requests, instead of opening a new one each time. The connector creates one default client per zone, so a client provided through `http.runWithClient` is still used inside that zone. To control the client explicitly (for example for tests or certificate pinning), set `DaktelaConnectorConfig.httpClient`.

# 1.1.3

Fixed:
- Security: a custom `httpClient` is no longer dropped when the server rotates the access or refresh token. Until now, the first rotation replaced it with the default `http.Client()`, so custom CA trust or certificate pinning silently stopped applying. `DaktelaConnectorConfig.copyWith` now keeps it and also accepts a new one.
- `delete()` handles responses like the other methods: 401 throws `DaktelaUnauthorizedException`, 404 throws `DaktelaNotFoundException`, the API's error message is kept, and a token rotated through `Set-Cookie` is applied (also on 204). A 200 or 201 response is now returned as a success instead of an error.
- 401 and 404 errors fall back to the default messages ("Invalid credentials", "Page not found") instead of an empty string when no custom `DaktelaErrorMessages` are configured.
- A response body that is not a JSON object (for example an HTML error page from a proxy, or a JSON array) now throws `DaktelaException` with the response status code instead of a raw `FormatException` or `TypeError`. This includes 200 and 201 responses, which throw `DaktelaException` with that 2xx status code.

# 1.1.2

Add the optional `DaktelaLogger.onRequestTimeout` callback. It reports the HTTP method, request path without query parameters, and elapsed time when a request times out.

# 1.1.1

Version bump. 1.1.0 was published to pub.dev from a working copy instead of the tagged commit.

# 1.1.0

Add `DaktelaAuthType` enum for flexible authentication methods:
- `header` - Token via `X-AUTH-TOKEN` header (NEW, default)
- `cookie` - Token via Cookie header (existing `cookieAuth` behavior)
- `queryParam` - Token in URL query (previous default)

**Breaking change:** Default authentication method changed from query parameter to X-AUTH-TOKEN header.

The `cookieAuth` parameter is now deprecated in favor of `authType`.

# 1.0.17

Allow custom http client

# 1.0.16

Add support for v32 new token logic

# 1.0.15

Add client time zone header

# 1.0.14

Added Cookie lang property

# 1.0.13

Fixed parsing for results with missing time

# 1.0.12

Fixed parsing for boolean type errors

# 1.0.11

Add Accept-Language header.

# 1.0.10

Update README.md

# 1.0.9

Added response headers

# 1.0.8

Fixed DaktelaResponse total property for various responses

# 1.0.7

Bumped up http package version

# 1.0.6

Add current DaktelaConnector config getter

# 1.0.5

Add time property into DaktelaResponse.

# 1.0.4

Add internal endpoint option to all supported HTTP methods.

# 1.0.3

Bug fix.

# 1.0.2

Minor changes.

# 1.0.1

Minor fix.

# 1.0.0

Initial Version of the library.
