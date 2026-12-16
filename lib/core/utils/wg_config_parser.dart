/// Result of parsing and validating a WireGuard `wg-quick` configuration.
///
/// The parser is deliberately tolerant of real-world files (BOM, CRLF,
/// comments, duplicate keys, mixed case) but strict about the fields that are
/// required to actually establish a tunnel.
class WgConfigParseResult {
  final Map<String, String> interface;
  final List<Map<String, String>> peers;
  final List<String> extraInterfaceLines;
  final List<List<String>> extraPeerLines;
  final List<String> errors;
  final List<String> warnings;
  final bool isOpenVpnConfig;

  WgConfigParseResult({
    Map<String, String>? interface,
    List<Map<String, String>>? peers,
    List<String>? extraInterfaceLines,
    List<List<String>>? extraPeerLines,
    List<String>? errors,
    List<String>? warnings,
    this.isOpenVpnConfig = false,
  })  : interface = interface ?? <String, String>{},
        peers = peers ?? <Map<String, String>>[],
        extraInterfaceLines = extraInterfaceLines ?? <String>[],
        extraPeerLines = extraPeerLines ?? <List<String>>[],
        errors = errors ?? <String>[],
        warnings = warnings ?? <String>[];

  bool get isValid => errors.isEmpty;

  String? get privateKey => interface['privatekey'];
  String? get address => interface['address'];
  String? get dns => interface['dns'];

  String? get publicKey => peers.isEmpty ? null : peers.first['publickey'];
  String? get allowedIps => peers.isEmpty ? null : peers.first['allowedips'];
  String? get endpoint => peers.isEmpty ? null : peers.first['endpoint'];

  /// A clean, engine-ready `wg-quick` configuration.
  ///
  /// Unknown/custom keys are preserved, DNS and MTU defaults are injected only
  /// when absent, and IPv6 catch-all routes are removed to avoid the mobile
  /// routing blackholes seen on cellular networks.
  String get normalizedConfig {
    final buffer = StringBuffer()
      ..writeln('[Interface]')
      ..writeln('PrivateKey = ${privateKey ?? ''}')
      ..writeln('Address = ${address ?? ''}')
      ..writeln('DNS = ${dns ?? '1.1.1.1, 8.8.8.8'}')
      ..writeln('MTU = ${_safeMtu(interface['mtu'])}');

    for (final line in extraInterfaceLines) {
      buffer.writeln(line);
    }

    for (var i = 0; i < peers.length; i++) {
      final peer = peers[i];
      buffer
        ..writeln()
        ..writeln('[Peer]')
        ..writeln('PublicKey = ${peer['publickey'] ?? ''}')
        ..writeln('AllowedIPs = ${_sanitizeAllowedIps(peer['allowedips'])}')
        ..writeln('Endpoint = ${WgConfigParser.normalizeEndpoint(peer['endpoint'] ?? '')}')
        ..writeln(
            'PersistentKeepalive = ${_safeKeepalive(peer['persistentkeepalive'])}');

      if (i < extraPeerLines.length) {
        for (final line in extraPeerLines[i]) {
          buffer.writeln(line);
        }
      }
    }

    return buffer.toString().trimRight();
  }

  static String _safeMtu(String? raw) {
    final value = int.tryParse(raw?.trim() ?? '');
    if (value == null || value < 576 || value > 9000) return '1280';
    return '$value';
  }

  static String _safeKeepalive(String? raw) {
    final value = int.tryParse(raw?.trim() ?? '');
    if (value == null || value < 0 || value > 300) return '25';
    return '$value';
  }

  static String _sanitizeAllowedIps(String? raw) {
    if (raw == null || raw.trim().isEmpty) return '0.0.0.0/0';
    final parts = raw
        .split(RegExp(r'[,;]'))
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty && part != '::/0')
        .toList();
    if (parts.isEmpty) return '0.0.0.0/0';
    return parts.join(', ');
  }
}

class WgConfigParser {
  static const Set<String> _knownInterfaceKeys = {
    'privatekey',
    'address',
    'dns',
    'mtu',
    'table',
    'fmark',
    'preup',
    'postup',
    'predown',
    'postdown',
    'saveconfig',
  };

  static const Set<String> _knownPeerKeys = {
    'publickey',
    'allowedips',
    'endpoint',
    'persistentkeepalive',
    'presharedkey',
  };

  static final RegExp _openVpnPattern = RegExp(
    r'^\s*(client|remote|dev|proto|ca|tls-client|auth-user-pass|key-direction|comp-lzo|verb|mute-replay-warnings)\b|<\s*(ca|cert|key)\s*>|BEGIN (CERTIFICATE|PRIVATE KEY)',
    caseSensitive: false,
    multiLine: true,
  );

  static WgConfigParseResult parse(String rawContent) {
    final errors = <String>[];
    final warnings = <String>[];

    if (rawContent.trim().isEmpty) {
      errors.add('The configuration file is empty.');
      return WgConfigParseResult(errors: errors);
    }

    String text = rawContent;
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    final bool looksLikeOpenVpn = _openVpnPattern.hasMatch(text) &&
        !RegExp(r'^\s*\[interface\]', caseSensitive: false, multiLine: true)
            .hasMatch(text);
    if (looksLikeOpenVpn) {
      errors.add(
        'This is an OpenVPN configuration (.ovpn). Pawxy uses the WireGuard '
        'protocol, so please import a WireGuard .conf file instead.',
      );
      return WgConfigParseResult(errors: errors, isOpenVpnConfig: true);
    }

    final interfaceMap = <String, String>{};
    final extraInterfaceLines = <String>[];
    final peers = <Map<String, String>>[];
    final extraPeerLines = <List<String>>[];
    final seenInterfaceKeys = <String>{};
    final seenPeerKeys = <int, Set<String>>{};

    String section = '';
    for (final line in text.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty ||
          trimmed.startsWith('#') ||
          trimmed.startsWith(';')) {
        continue;
      }

      if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
        final name = trimmed.substring(1, trimmed.length - 1).trim().toLowerCase();
        if (name == 'interface' || name == 'peer') {
          section = name;
          if (name == 'peer') {
            peers.add(<String, String>{});
            extraPeerLines.add(<String>[]);
            seenPeerKeys[peers.length - 1] = <String>{};
          }
        } else {
          section = '';
          warnings.add('Unknown section [$name] was ignored.');
        }
        continue;
      }

      final equalsIndex = trimmed.indexOf('=');
      if (equalsIndex <= 0) continue;

      final key = trimmed.substring(0, equalsIndex).trim().toLowerCase();
      String value = trimmed.substring(equalsIndex + 1).trim();
      final inlineComment = RegExp(r'\s+(#|;).*$').firstMatch(value);
      if (inlineComment != null) {
        value = value.substring(0, inlineComment.start).trim();
      }
      if (value.isEmpty) continue;

      if (section == 'interface') {
        if (!seenInterfaceKeys.add(key)) {
          warnings.add('Duplicate Interface key "$key" was ignored.');
          continue;
        }
        interfaceMap[key] = value;
        if (!_knownInterfaceKeys.contains(key)) {
          extraInterfaceLines.add('$key = $value');
        }
      } else if (section == 'peer' && peers.isNotEmpty) {
        final index = peers.length - 1;
        final seen = seenPeerKeys[index] ?? <String>{};
        if (!seen.add(key)) {
          warnings.add('Duplicate Peer key "$key" was ignored.');
          continue;
        }
        seenPeerKeys[index] = seen;
        peers[index][key] = value;
        if (!_knownPeerKeys.contains(key)) {
          extraPeerLines[index].add('$key = $value');
        }
      }
    }

    if (!interfaceMap.containsKey('privatekey') ||
        interfaceMap['privatekey']!.isEmpty) {
      errors.add('Missing required [Interface] PrivateKey.');
    } else if (!RegExp(r'^[A-Za-z0-9+/]{40,}={0,2}$')
        .hasMatch(interfaceMap['privatekey']!)) {
      warnings.add('PrivateKey does not look like a standard WireGuard key.');
    }

    if (!interfaceMap.containsKey('address') || interfaceMap['address']!.isEmpty) {
      errors.add('Missing required [Interface] Address.');
    } else if (!interfaceMap['address']!.contains('/')) {
      warnings.add('Address has no CIDR suffix; assuming /32.');
      interfaceMap['address'] = '${interfaceMap['address']}/32';
    }

    if (peers.isEmpty) {
      errors.add('Missing required [Peer] section.');
    } else {
      if (peers.length > 1) {
        warnings.add(
          'Multiple [Peer] sections found; all of them will be kept.',
        );
      }
      final first = peers.first;
      if (first['publickey'] == null || first['publickey']!.isEmpty) {
        errors.add('Missing required [Peer] PublicKey.');
      } else if (!RegExp(r'^[A-Za-z0-9+/]{40,}={0,2}$')
          .hasMatch(first['publickey']!)) {
        warnings.add('PublicKey does not look like a standard WireGuard key.');
      }

      if (first['endpoint'] == null || first['endpoint']!.trim().isEmpty) {
        errors.add('Missing required [Peer] Endpoint.');
      } else {
        final endpoint = normalizeEndpoint(first['endpoint']!);
        if (!_isValidEndpoint(endpoint)) {
          errors.add('Invalid Endpoint "${first['endpoint']}".');
        } else {
          if (!first['endpoint']!.trim().contains(RegExp(r':\d+$'))) {
            warnings.add('Endpoint had no port; default port 51820 was used.');
          }
          first['endpoint'] = endpoint;
        }
      }

      if (first['allowedips'] == null || first['allowedips']!.trim().isEmpty) {
        warnings.add('AllowedIPs was missing; defaulting to 0.0.0.0/0.');
      }
      if (first['persistentkeepalive'] == null) {
        warnings.add('PersistentKeepalive was missing; defaulting to 25s.');
      }
    }

    if (interfaceMap['dns'] == null) {
      warnings.add('No DNS configured; reliable public DNS will be used.');
    }
    if (interfaceMap['mtu'] == null) {
      warnings.add('No MTU configured; 1280 will be used for mobile networks.');
    }

    return WgConfigParseResult(
      interface: interfaceMap,
      peers: peers,
      extraInterfaceLines: extraInterfaceLines,
      extraPeerLines: extraPeerLines,
      errors: errors,
      warnings: warnings,
    );
  }

  static bool _isValidEndpoint(String endpoint) {
    final bracketed = RegExp(r'^\[[0-9a-fA-F:.]+\]:\d+$').hasMatch(endpoint);
    final hostPort =
        RegExp(r'^[A-Za-z0-9._-]+:\d+$').hasMatch(endpoint);
    return bracketed || hostPort;
  }

  /// Normalizes `host`, `host:port`, `1.2.3.4:443`, `[::1]` and `[::1]:443`
  /// into a `host:port` form the tunnel engine accepts.
  static String normalizeEndpoint(String raw) {
    var endpoint = raw.trim();
    if (endpoint.isEmpty) return endpoint;
    if (endpoint.contains('#')) {
      endpoint = endpoint.split('#').first.trim();
    }
    if (endpoint.startsWith('[')) {
      final closing = endpoint.indexOf(']');
      if (closing != -1) {
        final rest = endpoint.substring(closing + 1).trim();
        if (rest.startsWith(':')) return endpoint;
        return '${endpoint.substring(0, closing + 1)}:51820';
      }
    }

    final lastColon = endpoint.lastIndexOf(':');
    if (lastColon > 0 &&
        RegExp(r'^\d+$').hasMatch(endpoint.substring(lastColon + 1))) {
      return endpoint;
    }

    // Unbracketed IPv6 address (multiple colons, no digits-only tail).
    if (RegExp(r'^[\da-fA-F:]+$').hasMatch(endpoint) &&
        endpoint.split(':').length > 2) {
      return '[$endpoint]:51820';
    }

    return '$endpoint:51820';
  }

  /// Extracts the host portion of an endpoint, safe for hostname/IP pings.
  static String hostFromEndpoint(String endpoint) {
    final normalized = normalizeEndpoint(endpoint);
    if (normalized.startsWith('[')) {
      final closing = normalized.indexOf(']');
      if (closing != -1) return normalized.substring(1, closing);
    }
    final lastColon = normalized.lastIndexOf(':');
    if (lastColon > 0) return normalized.substring(0, lastColon);
    return normalized;
  }

  /// Extracts the port portion of an endpoint, defaulting to 51820.
  static int portFromEndpoint(String endpoint) {
    final normalized = normalizeEndpoint(endpoint);
    final lastColon = normalized.lastIndexOf(':');
    if (lastColon != -1 && lastColon < normalized.length - 1) {
      return int.tryParse(normalized.substring(lastColon + 1)) ?? 51820;
    }
    return 51820;
  }
}
