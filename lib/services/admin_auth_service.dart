import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';

/// Verifies whether the currently signed-in user is an authorized
/// ScaleVision provisioning administrator.
///
/// No administrator passwords, tokens, or secrets are stored in client code.
/// Authorization is checked against Firebase Auth custom claims (`admin == true`)
/// and/or the server-protected RTDB allowlist `/admins/{uid}`.
class AdminAuthService {
  AdminAuthService({
    required this.firebaseEnabled,
    Future<bool> Function()? checkAdminOverride,
    String? Function()? adminUidOverride,
    this.demoIsAdmin = false,
  }) : _checkAdminOverride = checkAdminOverride,
       _adminUidOverride = adminUidOverride;

  final bool firebaseEnabled;
  final Future<bool> Function()? _checkAdminOverride;
  final String? Function()? _adminUidOverride;
  final bool demoIsAdmin;

  String? get currentAdminUid {
    if (_adminUidOverride != null) return _adminUidOverride();
    if (!firebaseEnabled) return demoIsAdmin ? 'demo_admin' : null;
    return FirebaseAuth.instance.currentUser?.uid;
  }

  /// Fails closed (`false`) if unauthenticated, offline, or denied.
  Future<bool> isAuthorizedAdmin() async {
    if (_checkAdminOverride != null) {
      try {
        return await _checkAdminOverride();
      } catch (_) {
        return false;
      }
    }

    if (!firebaseEnabled) {
      return demoIsAdmin;
    }

    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return false;

    try {
      final tokenResult = await user.getIdTokenResult();
      if (tokenResult.claims?['admin'] == true) {
        return true;
      }
    } catch (_) {
      // Fall through to RTDB /admins/{uid} check if token refresh is unavailable.
    }

    final ref = FirebaseDatabase.instance.ref('admins/${user.uid}');
    try {
      final snap = await ref.get().timeout(const Duration(seconds: 8));
      if (snap.value == true) {
        return true;
      }
    } catch (e) {
      debugPrint('AdminAuthService RTDB check failed for ${user.uid}: $e');
    }

    try {
      final event = await ref.once().timeout(const Duration(seconds: 8));
      return event.snapshot.value == true;
    } catch (e) {
      debugPrint('AdminAuthService RTDB check failed for ${user.uid}: $e');
      return false;
    }
  }
}
