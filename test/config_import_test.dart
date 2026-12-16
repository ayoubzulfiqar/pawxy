import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pawxy/core/constants/app_constants.dart';
import 'package:pawxy/core/network/api_client.dart';
import 'package:pawxy/core/utils/wg_config_parser.dart';
import 'package:pawxy/features/server_sync/data/config_repository.dart';
import 'package:pawxy/features/server_sync/domain/import_models.dart';
import 'package:pawxy/features/vpn/presentation/cubit/vpn_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _privateKey = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';
const _publicKey = 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=';

String _validConfig({String endpoint = '1.2.3.4:51820'}) => '''
[Interface]
PrivateKey = $_privateKey
Address = 10.9.0.2/32

[Peer]
PublicKey = $_publicKey
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = $endpoint
PersistentKeepalive = 25
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WgConfigParser', () {
    test('parses BOM, CRLF, comments and normalizes the config', () {
      const content = '\uFEFF[Interface]\r\n'
          'PrivateKey = $_privateKey\r\n'
          '# a comment\r\n'
          'Address = 10.9.0.2/32\r\n'
          '\r\n'
          '[Peer]\r\n'
          'PublicKey = $_publicKey\r\n'
          'AllowedIPs = 0.0.0.0/0, ::/0\r\n'
          'Endpoint = vpn.example.com\r\n';

      final result = WgConfigParser.parse(content);

      expect(result.isValid, isTrue, reason: result.errors.join(' '));
      expect(result.endpoint, equals('vpn.example.com:51820'));
      expect(result.privateKey, equals(_privateKey));
      expect(result.normalizedConfig, contains('MTU = 1280'));
      expect(result.normalizedConfig, contains('DNS = 1.1.1.1, 8.8.8.8'));
      expect(result.normalizedConfig, isNot(contains('::/0')));
      expect(result.normalizedConfig,
          contains('Endpoint = vpn.example.com:51820'));
    });

    test('rejects OpenVPN configs with a helpful error', () {
      const openVpn = '''
client
dev tun
proto udp
remote vpn.example.com 1194
ca ca.crt
auth-user-pass
''';

      final result = WgConfigParser.parse(openVpn);

      expect(result.isValid, isFalse);
      expect(result.isOpenVpnConfig, isTrue);
      expect(result.errors.single, contains('OpenVPN'));
    });

    test('rejects configs missing required fields', () {
      const missingKey = '''
[Interface]
Address = 10.0.0.2/32
[Peer]
PublicKey = $_publicKey
Endpoint = 1.2.3.4:443
''';
      final result = WgConfigParser.parse(missingKey);
      expect(result.isValid, isFalse);
      expect(result.errors.join(' '), contains('PrivateKey'));
    });

    test('normalizes IPv6 endpoints and extracts host/port', () {
      expect(WgConfigParser.normalizeEndpoint('[::1]'), equals('[::1]:51820'));
      expect(WgConfigParser.normalizeEndpoint('[::1]:443'),
          equals('[::1]:443'));
      expect(WgConfigParser.hostFromEndpoint('[2001:db8::1]:443'),
          equals('2001:db8::1'));
      expect(WgConfigParser.portFromEndpoint('vpn.example.com'), equals(51820));
    });
  });

  group('ConfigRepository imports', () {
    test('imports a valid config and marks it as imported', () async {
      SharedPreferences.setMockInitialValues({});
      final repository = ConfigRepository();
      final name = 'test_import_${DateTime.now().microsecondsSinceEpoch}.conf';

      final results = await repository.importConfigFiles([
        LocalConfigFile(name: name, content: _validConfig()),
      ]);

      expect(results.single.status, equals(ConfigImportStatus.imported));
      expect(results.single.server!.isImported, isTrue);
      expect(results.single.server!.endpoint, equals('1.2.3.4:51820'));

      final reloaded = await repository.reloadLocalServers();
      expect(reloaded.any((s) => s.fileName == name), isTrue);
    });

    test('rejects an OpenVPN file and does not save it', () async {
      SharedPreferences.setMockInitialValues({});
      final repository = ConfigRepository();
      final name = 'test_ovpn_${DateTime.now().microsecondsSinceEpoch}.ovpn';

      final results = await repository.importConfigFiles([
        const LocalConfigFile(
          name: 'bad.ovpn',
          content: 'client\nremote 1.2.3.4 1194\nca ca.crt\n',
        ),
      ]);

      expect(results.single.status, equals(ConfigImportStatus.invalid));
      expect(results.single.server, isNull);

      final reloaded = await repository.reloadLocalServers();
      expect(reloaded.any((s) => s.fileName == name), isFalse);
    });

    test('sync never purges a locally imported config', () async {
      SharedPreferences.setMockInitialValues({
        AppConstants.prefSyncedConfigNames: ['stale_remote.conf'],
        AppConstants.prefImportedConfigNames: ['keep_me.conf'],
        AppConstants.prefLastSyncTimestamp: 0,
      });

      final localDir = Directory('${Directory.systemTemp.path}/vpn_configs');
      if (!await localDir.exists()) {
        await localDir.create(recursive: true);
      }
      await File('${localDir.path}/keep_me.conf').writeAsString(_validConfig());
      await File('${localDir.path}/stale_remote.conf')
          .writeAsString(_validConfig());

      final mockClient = MockClient((request) async {
        if (request.url.toString().contains('api.github.com')) {
          return http.Response(jsonEncode([
            {
              'name': 'us1.conf',
              'type': 'file',
              'download_url': 'https://example.com/us1.conf',
            }
          ]), 200);
        }
        return http.Response(_validConfig(), 200);
      });

      final repository = ConfigRepository(apiClient: ApiClient(client: mockClient));
      final servers = await repository.loadAndSyncServers(forceSync: true);
      final names = servers.map((s) => s.fileName).toSet();

      expect(names.contains('keep_me.conf'), isTrue);
      expect(names.contains('us1.conf'), isTrue);
      expect(names.contains('stale_remote.conf'), isFalse);
    });
  });

  group('VpnState', () {
    test('copyWith preserves errorMessage unless explicitly changed', () {
      const state = VpnState(errorMessage: 'boom');
      expect(state.copyWith(downloadSpeed: 1.0).errorMessage, equals('boom'));
    });

    test('copyWith can explicitly clear errorMessage', () {
      const state = VpnState(errorMessage: 'boom');
      expect(state.copyWith(errorMessage: null).errorMessage, isNull);
    });
  });
}
