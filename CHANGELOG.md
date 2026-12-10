# 1.2.0

Added:
- `DaktelaConnectionException` (status code 0) and the `DaktelaErrorMessages.connection` message (default "Connection failed"). They are thrown when a request gets no response at all, for example no network, a refused or reset connection, or a TLS failure. These errors used to escape as raw `ClientException`, `SocketException` or `HandshakeException`, and weren't logged.

Fixed:
- Security: logs no longer contain credentials. The X-AUTH-TOKEN header, the `c_user` and `c_refresh_token` cookies, the `accessToken` query parameter, values of `password`, `accessToken` and `refreshToken` keys in payloads, query maps and response bodies, and the token returned by `login.json` are replaced with `***`. Before, the login password and (in query parameter auth) the access token were logged even at the default `minimal` level.
- Security: a deleted or expired `c_user` / `c_refresh_token` cookie (for example `c_user=deleted; Max-Age=0`) no longer replaces the current token. Several `Set-Cookie` headers in one response are now split correctly, even when an `Expires` date contains a comma.
- The `Cookie` header no longer starts with "; " outside cookie auth, and isn't sent at all when there are no cookies. An empty refresh token isn't sent.
- Without a custom `httpClient`, the connector created a new HTTP client for each request and never closed it. It now creates one default client and reuses it.
- Query parameter auth no longer adds `accessToken` to the caller's `queryParameters` map, so a reused map no longer carries the token, and a `const` map no longer throws.

Changed:
- Because the default client is reused, connections to the instance are kept alive between requests instead of opening a new one each time.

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
