import 'dart:io';

/// True for dart:io failures such as SocketException, HandshakeException (TLS) or HttpException.
bool isIOException(Object error) => error is IOException;
