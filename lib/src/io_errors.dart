/// Platforms without dart:io (web): there are no dart:io exceptions to recognize.
/// The dart:io variant is lib/src/io_errors_io.dart, chosen by a conditional import.
bool isIOException(Object error) => false;
