import 'dart:async';
import 'dart:io';

import 'wg_config_parser.dart';

class LatencyPinger {
  /// Measures ping in milliseconds to the given [endpoint].
  ///
  /// [endpoint] may be a bare host, `host:port`, an IPv4 address or a
  /// bracketed IPv6 address. [port] overrides the port parsed from it.
  static Future<int> pingEndpoint(String endpoint, {int? port}) async {
    final host = WgConfigParser.hostFromEndpoint(endpoint);
    final targetPort = port ?? WgConfigParser.portFromEndpoint(endpoint);
    if (host.isEmpty) return 999;

    // 1. Try TCP connect on the specified port.
    try {
      final stopwatch = Stopwatch()..start();
      final socket = await Socket.connect(
        host,
        targetPort,
        timeout: const Duration(seconds: 1),
      );
      stopwatch.stop();
      await socket.close();
      socket.destroy();
      return stopwatch.elapsedMilliseconds;
    } catch (_) {
      // 2. If TCP fails (common for UDP-only WireGuard servers), try ICMP.
      if (Platform.isAndroid || Platform.isIOS || Platform.isLinux || Platform.isMacOS) {
        try {
          final result = await Process.run('ping', ['-c', '1', '-W', '1', host]);
          if (result.exitCode == 0) {
            final output = result.stdout.toString();
            final match = RegExp(r'time=([\d.]+)\s*ms').firstMatch(output);
            if (match != null) {
              return double.parse(match.group(1)!).toInt();
            }
          }
        } catch (_) {}
      }
    }

    return 999; // High ping if unreachable instead of fake simulation.
  }
}
