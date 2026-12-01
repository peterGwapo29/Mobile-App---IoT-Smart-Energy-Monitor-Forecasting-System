import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Deterministically hashes QR claim tokens using SHA-256 so plaintext
/// credentials are never stored in SQLite logs or readable registry nodes.
class ClaimTokenHasher {
  const ClaimTokenHasher._();

  static String hashToken(String claimToken) {
    final normalized = claimToken.trim();
    if (normalized.isEmpty) return '';
    final bytes = utf8.encode(normalized);
    return sha256.convert(bytes).toString();
  }
}
