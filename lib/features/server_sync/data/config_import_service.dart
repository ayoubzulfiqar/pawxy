import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

import '../domain/import_models.dart';

/// Thin platform wrapper around the device file picker.
///
/// Kept separate from the repository so that picking (a UI/platform concern)
/// can be mocked in tests and reused from any screen.
class ConfigImportService {
  Future<List<LocalConfigFile>> pickConfigFiles() async {
    final List<PlatformFile> files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['conf', 'ovpn', 'txt'],
      dialogTitle: 'Import WireGuard .conf files',
    );

    if (files.isEmpty) return <LocalConfigFile>[];

    final picked = <LocalConfigFile>[];
    for (final file in files) {
      try {
        late final String content;
        try {
          content = utf8.decode(await file.readAsBytes(), allowMalformed: true);
        } catch (_) {
          if (file.path == null) continue;
          content = await File(file.path!).readAsString();
        }
        picked.add(LocalConfigFile(name: file.name, content: content));
      } catch (_) {
        // A single unreadable file must not abort the whole batch.
        continue;
      }
    }
    return picked;
  }
}
