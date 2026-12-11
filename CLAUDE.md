# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

`daktela_connector` is a pure-Dart package (published on pub.dev) that wraps the Daktela V6 REST API for Dart/Flutter apps. Its only runtime dependency is `http`. It must also work on web: dart:io is reached only through the conditional import in `lib/src/io_errors.dart` / `io_errors_io.dart`.

## Commands

```bash
dart pub get
dart analyze                                   # lint rules live in analysis_options.yaml
dart format --line-length 200 lib test example  # CI checks this formatting; run it after dart pub get
dart test test/unit                            # offline unit tests (use these by default)
dart test test/unit/transport_test.dart        # single file
dart test test/unit/auth_type_test.dart -N 'default effectiveAuthType is header'   # single test by name
dart pub publish --dry-run                     # package validation
dart run example/example.dart
```

CI (`.github/workflows/ci.yml`) runs analyze, the format check above, `dart test test/unit` and `dart pub publish --dry-run` on every PR and on pushes to `main`.

`test/daktela_connector_test.dart` is an **integration** suite against a live Daktela instance. It reads `instance` and `accessToken` from `.env` (see `.env.example`; `.env` is gitignored) and fails in `setUp` without them. A bare `dart test` includes it, so run `dart test test/unit` unless you have a live instance.

## Architecture

- `lib/daktela_connector.dart` is the only public entry point; it re-exports everything in `lib/src/`. New public types must be exported there.
- `DaktelaConnector` (`lib/src/daktela_connector.dart`) is a **singleton** (`DaktelaConnector.instance`) whose `config` is set by the caller. Unit tests set `connector.config = DaktelaConnectorConfig(..., httpClient: MockClient(...))` (from `package:http/testing.dart`) at the start of each test or group, and capture logs through a `DaktelaLogger` callback.
- **Requests:** `get`, `post`, `put` and `delete` build the URI with `Uri.https(config.url, 'api/v6/<endpoint>')`, or the `internal/` prefix when `internalEndpoint: true`. `config.url` is a host such as `my.daktela.com`, not a full URL. They all send through one wrapper that turns a timeout into a `DaktelaException(0, ...)` and an `http.ClientException` or dart:io `IOException` into a `DaktelaConnectionException` (status 0, with `cause` stripped of credentials). Any other exception propagates unchanged.
- **Redirects:** `_request` sends every request with `client.send` and `followRedirects = false`, because dart:io copies `X-AUTH-TOKEN` to another host. It follows the redirects dart:io followed (a GET's, and a POST's 303 as a GET without the body) itself, only within the same origin (scheme, host, port) and at most 5 times. Any other redirect is logged (without its query) and its 3xx response is returned, which throws `DaktelaException`. Don't call the client's `get`/`post`/`put`/`delete` or let it follow redirects.
- **HTTP client:** `config.httpClient` if set, otherwise one default `http.Client` per `Zone`. It's reused across requests and works with `http.runWithClient`.
- **Authentication** (`DaktelaAuthType`): `header` (`X-AUTH-TOKEN`, the default since 1.1.0), `cookie` (`c_user=` cookie), or `queryParam` (`accessToken` added to a *copy* of the query map). The deprecated `cookieAuth` bool is still honored through `DaktelaConnectorConfig.effectiveAuthType` (explicit `authType` > `cookieAuth` > header). Keep this backward compatibility. Tokens that aren't header-safe are rejected with a `FormatException` that names the field but never the value.
- **Token rotation and config generation:** responses can set `c_user` / `c_refresh_token` through `Set-Cookie`, and the connector then replaces its config through `copyWith`. Three rules apply:
  - Deleted or expired cookies are ignored.
  - A rotation applies only if the response belongs to the current *config generation*. The generation is bumped when `config` is set with a different `url`, `accessToken` or `refreshToken`, and by a successful `POST login.json`. Each request captures what it was sent with in `_SentWith` before it goes out.
  - When you add a field to `DaktelaConnectorConfig`, add it to `copyWith` too, or the first rotation drops it.
- **Response decoding:** for 200/201 responses, `DaktelaResponse.result` is `body['result']`. With `nestedDecoding` (the default), a map result is unwrapped to `result['data']` and `total` is taken from `result['total']`. 401 and 404 throw `DaktelaUnauthorizedException` and `DaktelaNotFoundException`. A body that isn't a JSON object throws `DaktelaException` with the response's status code. Other errors flatten the API's nested `error` list or map into one `"key: msg, ..."` string, reading at most 32 levels deep (`_maxDepth`). `delete` also accepts 204.
- **Log redaction is a security feature.** Every log message goes through `_log`, which runs `_redactText` on it. Never call `config.logger` directly. Redaction covers auth headers and cookies, sensitive `name=value` pairs, known token values (8+ chars, also percent-encoded), sensitive keys at any depth of payloads, query maps and bodies (`_isSensitiveKey`), and the login result. Its known limits are written in the `_redactText` doc comment and in `CHANGELOG.md`. If you change what gets redacted, update both and `test/unit/log_redaction_test.dart`. It must stay linear-time on hostile input: messages are cut at 100,000 characters (`_maxLogLength`) after the token pass, and in the pair pass each look back from an `=` stops at the previous separator (`=` is one), so each character is scanned a bounded number of times. The pass for pairs that are themselves percent-encoded (`_redactEncodedPairs`, e.g. `%3Fpassword%3D` in a URL inside a query parameter) runs after it, only adds `***`, and is one scan forward.
- **Query building:** `DaktelaQueryMap.build(...)` (an extension on `Map<String, dynamic>` in `lib/src/extensions/`) turns `DaktelaFilter`, `DaktelaSort`, `DaktelaPagination`, `search` and `fields` into the API's bracketed query keys, for example `filter[filters][0][field]` and `sort[0][dir]`. Filters nest recursively through `DaktelaFilter.filters`. A single value is written as a scalar unless the operator is `in` or `notin`.

## Conventions

- Lint rules include `always_use_package_imports` (use `package:daktela_connector/src/...`, never relative imports) and `prefer_single_quotes`.
- The code uses long lines (well past 80 columns): format with `dart format --line-length 200`, never with the default 80 columns. CI fails on unformatted files in `lib`, `test` and `example`.
- `CHANGELOG.md` entries are detailed and user-facing, grouped as Added / Fixed / Changed. Security fixes start with "Security:" and breaking changes are called out. Keep `README.md`'s config option and exception lists in sync with the code.
- **Releases:** bump `version` in `pubspec.yaml`, add a `# X.Y.Z` entry at the top of `CHANGELOG.md`, and use a commit message like `X.Y.Z - Description`. Releases go through a PR into `main`. Publishing happens automatically when a bare version tag (`1.2.0`, no `v` prefix) is pushed: `.github/workflows/publish.yml` checks that the tag matches the `pubspec.yaml` version, runs analyze and the unit tests, then publishes over OIDC. Don't run `dart pub publish` from a working copy.
