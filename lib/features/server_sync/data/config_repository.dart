import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/network/api_client.dart';
import '../../../core/utils/latency_pinger.dart';
import '../../../core/utils/wg_config_parser.dart';
import '../domain/import_models.dart';
import '../domain/server_model.dart';

class ConfigRepository {
  final ApiClient _apiClient;

  ConfigRepository({ApiClient? apiClient})
      : _apiClient = apiClient ?? ApiClient();

  /// Returns persistent directory for vpn_configs
  Future<Directory> _getConfigsDirectory() async {
    try {
      final docsDir = await getApplicationDocumentsDirectory();
      final configDir = Directory(p.join(docsDir.path, 'vpn_configs'));
      if (!await configDir.exists()) {
        await configDir.create(recursive: true);
      }
      return configDir;
    } catch (_) {
      final tempDir = Directory.systemTemp;
      final configDir = Directory(p.join(tempDir.path, 'vpn_configs'));
      if (!await configDir.exists()) {
        await configDir.create(recursive: true);
      }
      return configDir;
    }
  }

  Future<Set<String>> _readNameSet(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(key) ?? <String>[]).toSet();
    } catch (_) {
      return <String>{};
    }
  }

  /// Synchronizes and returns server list by scanning local configs and GitHub remote repo.
  /// Downloads latest .conf files from GitHub and purges only previously-synced files
  /// that are no longer in the remote manifest. User-imported configs are never deleted.
  /// Automatically re-syncs weekly (7-day interval), when version increases, or on forceSync.
  Future<List<ServerModel>> loadAndSyncServers({bool forceSync = false}) async {
    Map<String, ServerModel> serversMap = {};

    final importedNames =
        await _readNameSet(AppConstants.prefImportedConfigNames);
    final previouslySyncedNames =
        await _readNameSet(AppConstants.prefSyncedConfigNames);

    // Step 1: Scan local configs directory for existing .conf files
    try {
      final localScanned = await _scanLocalConfigsDirectory(importedNames);
      for (final server in localScanned) {
        serversMap[server.fileName] = server;
      }
    } catch (_) {}

    final prefs = await SharedPreferences.getInstance();
    final int lastSyncMillis = prefs.getInt(AppConstants.prefLastSyncTimestamp) ?? 0;
    final DateTime lastSyncTime = DateTime.fromMillisecondsSinceEpoch(lastSyncMillis);
    final bool isWeeklySyncDue = DateTime.now().difference(lastSyncTime).inDays >= 7;

    // Step 2: Fetch remote GitHub directory via GitHub REST API
    final bool shouldSyncFromGithub = forceSync ||
        serversMap.isEmpty ||
        isWeeklySyncDue;

    if (shouldSyncFromGithub) {
      final Set<String> activeRemoteFiles = {};

      try {
        final String contentsResponseStr =
            await _apiClient.fetchRawText(AppConstants.githubApiContentsUrl);
        final decoded = jsonDecode(contentsResponseStr);
        if (decoded is! List) {
          throw const FormatException('Unexpected GitHub contents response');
        }
        final List<dynamic> contentsJson = decoded;

        final Directory configDir = await _getConfigsDirectory();

        for (final item in contentsJson) {
          if (item is! Map<String, dynamic>) continue;
          if (item['type'] != 'file' ||
              item['name'].toString().toLowerCase().endsWith('.conf') == false) {
            continue;
          }
          final String fileName = item['name'] as String;
          activeRemoteFiles.add(fileName);

          final String confUrl = item['download_url'] ??
              '${AppConstants.githubRawBaseUrl}/$fileName';

          String confContent = '';
          try {
            confContent = await _apiClient.fetchRawText(confUrl);
            final File localConfFile = File(p.join(configDir.path, fileName));
            await localConfFile.writeAsString(confContent);
          } catch (_) {
            final File localConfFile = File(p.join(configDir.path, fileName));
            if (await localConfFile.exists()) {
              confContent = await localConfFile.readAsString();
            }
          }

          if (confContent.isNotEmpty) {
            final server = ServerModel.fromWgConfigContent(
              fileName: fileName,
              confContent: confContent,
            ).copyWith(isImported: importedNames.contains(fileName));
            serversMap[fileName] = server;
          }
        }

        // Purge only files that were downloaded by a previous sync and are no
        // longer published remotely. Never touch locally imported configs.
        final Set<String> staleSyncedFiles = previouslySyncedNames
            .difference(activeRemoteFiles)
            .difference(importedNames);
        if (staleSyncedFiles.isNotEmpty) {
          try {
            for (final fileName in staleSyncedFiles) {
              final File localConfFile = File(p.join(configDir.path, fileName));
              if (await localConfFile.exists()) {
                await localConfFile.delete();
              }
              serversMap.remove(fileName);
            }
          } catch (_) {}
        }

        await prefs.setStringList(
          AppConstants.prefSyncedConfigNames,
          activeRemoteFiles.toList()..sort(),
        );
        await prefs.setInt(AppConstants.prefLastSyncTimestamp,
            DateTime.now().millisecondsSinceEpoch);
      } catch (_) {
        // Offline / Network error -> continue with local files
      }
    }

    // Rescan local configs directory to ensure all active files are loaded
    try {
      final localScanned = await _scanLocalConfigsDirectory(importedNames);
      for (final server in localScanned) {
        if (!serversMap.containsKey(server.fileName) ||
            serversMap[server.fileName]?.confContent == null) {
          serversMap[server.fileName] = server;
        }
      }
    } catch (_) {}

    final List<ServerModel> finalServers = serversMap.values.toList();

    if (finalServers.isNotEmpty) {
      return finalServers..sort((a, b) => a.country.compareTo(b.country));
    }

    // Fallback to bundled asset manifest & conf if empty
    return await _loadFromAssetBundle();
  }

  /// Non-blocking asynchronous latency ping updates
  Future<List<ServerModel>> updateServerPingsAsync(List<ServerModel> servers) async {
    final List<Future<ServerModel>> pingFutures = servers.map((server) async {
      try {
        final int ping = await LatencyPinger.pingEndpoint(
          WgConfigParser.hostFromEndpoint(server.endpoint),
          port: WgConfigParser.portFromEndpoint(server.endpoint),
        ).timeout(const Duration(milliseconds: 1200), onTimeout: () => server.pingMs);
        return server.copyWith(pingMs: ping);
      } catch (_) {
        return server;
      }
    }).toList();

    return await Future.wait(pingFutures);
  }

  /// Automatically scans local vpn_configs directory for all .conf files
  Future<List<ServerModel>> _scanLocalConfigsDirectory(
      Set<String> importedNames) async {
    final Directory configDir = await _getConfigsDirectory();
    final List<FileSystemEntity> entities = await configDir.list().toList();

    final List<ServerModel> scanned = [];

    for (final entity in entities) {
      if (entity is File && entity.path.toLowerCase().endsWith('.conf')) {
        try {
          final String fileName = p.basename(entity.path);
          final String content = await entity.readAsString();
          if (content.isNotEmpty) {
            scanned.add(ServerModel.fromWgConfigContent(
              fileName: fileName,
              confContent: content,
            ).copyWith(isImported: importedNames.contains(fileName)));
          }
        } catch (_) {}
      }
    }

    return scanned;
  }

  /// Validates and copies picked local files into the app's config directory.
  /// Returns one result per picked file so the UI can report partial success.
  Future<List<ConfigImportResult>> importConfigFiles(
      List<LocalConfigFile> files) async {
    final results = <ConfigImportResult>[];
    if (files.isEmpty) return results;

    final Directory configDir = await _getConfigsDirectory();
    final prefs = await SharedPreferences.getInstance();
    final importedNames =
        (prefs.getStringList(AppConstants.prefImportedConfigNames) ?? <String>[])
            .toSet();
    final existingServers = await _scanLocalConfigsDirectory(importedNames);
    final existingByName = <String, ServerModel>{
      for (final server in existingServers) server.fileName: server,
    };

    for (final file in files) {
      final String proposedName = _safeFileName(file.name);
      final parsed = WgConfigParser.parse(file.content);

      if (!parsed.isValid) {
        results.add(ConfigImportResult(
          fileName: proposedName,
          status: ConfigImportStatus.invalid,
          message: parsed.errors.join(' '),
        ));
        continue;
      }

      final existing = existingByName[proposedName];
      if (existing != null && existing.confContent == file.content) {
        results.add(ConfigImportResult(
          fileName: proposedName,
          status: ConfigImportStatus.duplicate,
          message: 'Already imported.',
        ));
        continue;
      }

      final String finalName = existing == null
          ? proposedName
          : _uniqueFileName(proposedName, existingByName.keys.toSet());

      try {
        final File destination = File(p.join(configDir.path, finalName));
        await destination.writeAsString(file.content);

        final ServerModel server = ServerModel.fromWgConfigContent(
          fileName: finalName,
          confContent: file.content,
          manifestOverride: <String, dynamic>{
            'id': finalName.replaceAll('.conf', ''),
            'is_imported': true,
          },
        );

        existingByName[finalName] = server;
        importedNames.add(finalName);

        results.add(ConfigImportResult(
          fileName: finalName,
          status: ConfigImportStatus.imported,
          message: parsed.warnings.isEmpty
              ? 'Imported successfully.'
              : 'Imported with notes: ${parsed.warnings.join(' ')}',
          server: server,
        ));
      } catch (e) {
        results.add(ConfigImportResult(
          fileName: finalName,
          status: ConfigImportStatus.error,
          message: 'Could not save file: $e',
        ));
      }
    }

    await prefs.setStringList(
      AppConstants.prefImportedConfigNames,
      importedNames.toList()..sort(),
    );
    return results;
  }

  /// Deletes a previously imported config from local storage.
  Future<bool> deleteImportedConfig(ServerModel server) async {
    if (!server.isImported) return false;
    try {
      final Directory configDir = await _getConfigsDirectory();
      final File file = File(p.join(configDir.path, p.basename(server.fileName)));
      if (await file.exists()) {
        await file.delete();
      }

      final prefs = await SharedPreferences.getInstance();
      final importedNames =
          (prefs.getStringList(AppConstants.prefImportedConfigNames) ?? <String>[])
              .toSet()
            ..remove(server.fileName);
      await prefs.setStringList(
        AppConstants.prefImportedConfigNames,
        importedNames.toList()..sort(),
      );

      final syncedNames =
          (prefs.getStringList(AppConstants.prefSyncedConfigNames) ?? <String>[])
              .toSet()
            ..remove(server.fileName);
      await prefs.setStringList(
        AppConstants.prefSyncedConfigNames,
        syncedNames.toList()..sort(),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Rescans local configs only (no network), e.g. after a deletion.
  Future<List<ServerModel>> reloadLocalServers() async {
    final importedNames =
        await _readNameSet(AppConstants.prefImportedConfigNames);
    final servers = await _scanLocalConfigsDirectory(importedNames);
    if (servers.isEmpty) return await _loadFromAssetBundle();
    return servers..sort((a, b) => a.country.compareTo(b.country));
  }

  String _safeFileName(String rawName) {
    var name = p.basename(rawName.trim().replaceAll('\\', '/'));
    name = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (name.isEmpty) name = 'imported.conf';
    if (!name.toLowerCase().endsWith('.conf')) {
      name = '$name.conf';
    }
    return name;
  }

  String _uniqueFileName(String name, Set<String> used) {
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '.conf';
    for (var i = 1; i < 1000; i++) {
      final candidate = '${base}_$i$ext';
      if (!used.contains(candidate)) return candidate;
    }
    return '${base}_${DateTime.now().microsecondsSinceEpoch}$ext';
  }

  /// Loads fallback server configuration from flutter asset bundle
  Future<List<ServerModel>> _loadFromAssetBundle() async {
    try {
      final String manifestStr =
          await rootBundle.loadString(AppConstants.fallbackManifestAsset);
      final String fallbackConf = await _getFallbackConfContent();
      final Map<String, dynamic> json = jsonDecode(manifestStr);
      final List<dynamic> serversList = json['servers'] as List<dynamic>? ?? [];

      final List<ServerModel> result = [];
      for (final item in serversList) {
        if (item is! Map<String, dynamic>) continue;
        final map = item;
        final String fileName = map['file_name'] as String? ?? 'us1.conf';
        result.add(ServerModel.fromWgConfigContent(
          fileName: fileName,
          confContent: fallbackConf,
          manifestOverride: map,
        ));
      }
      return result;
    } catch (_) {
      final fallbackConf = await _getFallbackConfContent();
      return [
        ServerModel.fromWgConfigContent(
          fileName: 'us1.conf',
          confContent: fallbackConf,
        ),
      ];
    }
  }

  Future<String> _getFallbackConfContent() async {
    try {
      return await rootBundle.loadString(AppConstants.fallbackConfAsset);
    } catch (_) {
      return '''[Interface]
PrivateKey = IF+YRhEIX8jaFRsRFPBj+7/tx2hE7ovRtBc7jFPjbXc=
Address = 10.104.7.160/32
DNS = 1.1.1.1, 8.8.8.8

[Peer]
PublicKey = YLaLJahXZ6NuASXQLPl0eUPVAypirpaLuuO7tZa2bmo=
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = 147.135.15.16:443
PersistentKeepalive = 25''';
    }
  }
}
