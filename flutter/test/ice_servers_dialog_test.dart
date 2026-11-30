import 'package:flutter_hbb/common/ice_servers.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('normalizeIceServers', () {
    test('trims whitespace and normalizes comma/newline separators', () {
      expect(
        normalizeIceServers(
          '  stun:101.201.247.16:3478 , \n stun:stun.miwifi.com:3478\r\n, , turn://u:p@example.com:3478  ',
        ),
        'stun:101.201.247.16:3478,stun:stun.miwifi.com:3478,turn://u:p@example.com:3478',
      );
    });

    test('returns empty string for whitespace/commas only', () {
      expect(normalizeIceServers('  , \n  '), '');
    });
  });

  group('validateIceServersErrorKey', () {
    test('accepts empty input (resets to defaults) and valid STUN/TURN URLs',
        () {
      expect(validateIceServersErrorKey(''), isNull);
      expect(validateIceServersErrorKey('   '), isNull);
      expect(validateIceServersErrorKey('stun:101.201.247.16:3478'), isNull);
      expect(validateIceServersErrorKey('stun:stun.miwifi.com'), isNull);
      expect(validateIceServersErrorKey('stuns:stun.example.com:5349'), isNull);
      expect(validateIceServersErrorKey('stun:[2001:db8::1]:3478'), isNull);
      expect(validateIceServersErrorKey('stun:[2001:db8::1]'), isNull);
      expect(
        validateIceServersErrorKey(
          'stun:101.201.247.16:3478, turn://user:pass@turn.example.com:3478, turns://u:p@[2001:db8::2]:5349',
        ),
        isNull,
      );
    });

    test('rejects invalid schemes, bad ports, unbracketed IPv6, and credential-less TURN',
        () {
      expect(validateIceServersErrorKey('http://example.com:3478'), isNotNull);
      expect(validateIceServersErrorKey('101.201.247.16:3478'), isNotNull);
      expect(validateIceServersErrorKey('stun:101.201.247.16:99999'), isNotNull);
      expect(validateIceServersErrorKey('stun:101.201.247.16:0'), isNotNull);
      expect(validateIceServersErrorKey('stun:2001:db8::1'), isNotNull);
      expect(validateIceServersErrorKey('turn:turn.example.com:3478'), isNotNull);
      expect(validateIceServersErrorKey('turn://turn.example.com:3478'), isNotNull);
      expect(validateIceServersErrorKey('turn://user:@turn.example.com:3478'), isNotNull);
      expect(validateIceServersErrorKey('turn://:pass@turn.example.com:3478'), isNotNull);
    });
  });
}
