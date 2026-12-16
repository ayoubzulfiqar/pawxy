import 'server_model.dart';

/// A config file picked from the device's local storage.
class LocalConfigFile {
  final String name;
  final String content;

  const LocalConfigFile({required this.name, required this.content});
}

enum ConfigImportStatus { imported, duplicate, invalid, error }

/// Outcome for a single picked file.
class ConfigImportResult {
  final String fileName;
  final ConfigImportStatus status;
  final String message;
  final ServerModel? server;

  const ConfigImportResult({
    required this.fileName,
    required this.status,
    required this.message,
    this.server,
  });
}

/// Aggregated outcome shown to the user after a pick/import operation.
class ConfigImportSummary {
  final List<ConfigImportResult> results;
  final bool cancelled;

  const ConfigImportSummary({
    this.results = const <ConfigImportResult>[],
    this.cancelled = false,
  });

  int get importedCount => results
      .where((result) => result.status == ConfigImportStatus.imported)
      .length;
  int get duplicateCount => results
      .where((result) => result.status == ConfigImportStatus.duplicate)
      .length;
  int get failedCount => results
      .where((result) =>
          result.status == ConfigImportStatus.invalid ||
          result.status == ConfigImportStatus.error)
      .length;

  bool get isEmpty => results.isEmpty && !cancelled;
}
