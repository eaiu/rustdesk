/// Normalize user input into the comma-separated form `WebRTCStream::parse_ice_servers` expects.
String normalizeIceServers(String raw) {
  return raw
      .split(RegExp(r'[,\r\n]+'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .join(',');
}

bool _isValidPort(String portStr) {
  if (portStr.isEmpty) return false;
  final port = int.tryParse(portStr);
  return port != null && port >= 1 && port <= 65535;
}

bool _isValidIceServerEntry(String entry) {
  final colon = entry.indexOf(':');
  if (colon <= 0) return false;
  final scheme = entry.substring(0, colon).toLowerCase();
  if (scheme != 'stun' &&
      scheme != 'stuns' &&
      scheme != 'turn' &&
      scheme != 'turns') {
    return false;
  }
  final isTurn = scheme == 'turn' || scheme == 'turns';
  final rest = entry.substring(colon + 1);
  if (rest.isEmpty || RegExp(r'\s').hasMatch(entry)) {
    return false;
  }
  if (rest.startsWith('//')) {
    final uri = Uri.tryParse(entry);
    if (uri == null || uri.host.isEmpty) return false;
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return false;
    if (isTurn) {
      final sep = uri.userInfo.indexOf(':');
      if (sep <= 0 || sep >= uri.userInfo.length - 1) return false;
    }
    return true;
  }
  // Matches `WebRTCStream::get_ice_server_from_url`: RFC 7065 `turn:host:port`
  // carries no credentials, so TURN entries must use `turn://user:pass@host:port`.
  if (isTurn) return false;

  final hostPort = rest.split(RegExp(r'[?#]')).first;
  if (hostPort.isEmpty) return false;
  if (hostPort.startsWith('[')) {
    final close = hostPort.indexOf(']');
    if (close <= 1) return false;
    final tail = hostPort.substring(close + 1);
    if (tail.isEmpty) return true;
    if (!tail.startsWith(':')) return false;
    return _isValidPort(tail.substring(1));
  }
  // Unbracketed IPv6 literals are ambiguous (`host:port` split).
  if (':'.allMatches(hostPort).length > 1) return false;
  final lastColon = hostPort.lastIndexOf(':');
  if (lastColon < 0) return true;
  if (lastColon == 0) return false;
  return _isValidPort(hostPort.substring(lastColon + 1));
}

/// Validate a comma/newline-separated ICE server list.
/// Returns `null` when valid (including empty, which restores built-in defaults),
/// or a localization key describing the error.
String? validateIceServersErrorKey(String raw) {
  final normalized = normalizeIceServers(raw);
  if (normalized.isEmpty) return null;
  for (final entry in normalized.split(',')) {
    if (!_isValidIceServerEntry(entry)) {
      return 'Invalid ICE server URL';
    }
  }
  return null;
}
