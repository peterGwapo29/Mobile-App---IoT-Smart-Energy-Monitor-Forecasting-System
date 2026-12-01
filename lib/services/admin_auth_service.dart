import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';

class _AdminCheckResult {
  const _AdminCheckResult({
    required this.isAdmin,
    this.errorCode,
    this.errorDetail,
    this.actualValue,
  });

  final bool isAdmin;
  final String? errorCode;
  final String? errorDetail;
  final Object? actualValue;
}

enum AdminAuthErrorCode {
  invalidCredentials,
  notAuthorizedAdmin,
  networkError,
  firebaseDisabled,
  unknown,
}

class AdminAuthException implements Exception {
  const AdminAuthException(this.code, this.message);

  final AdminAuthErrorCode code;
  final String message;

  @override
  String toString() => message;
}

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
    bool? allowDebugMockOverride,
    Future<String> Function(String email, String password)?
    firebaseSignInOverride,
    Future<void> Function()? firebaseSignOutOverride,
    Future<Object?> Function(String uid)? readAdminNodeOverride,
  }) : _checkAdminOverride = checkAdminOverride,
       _adminUidOverride = adminUidOverride,
       _allowDebugMockOverride = allowDebugMockOverride,
       _firebaseSignInOverride = firebaseSignInOverride,
       _firebaseSignOutOverride = firebaseSignOutOverride,
       _readAdminNodeOverride = readAdminNodeOverride;

  final bool firebaseEnabled;
  final Future<bool> Function()? _checkAdminOverride;
  final String? Function()? _adminUidOverride;
  final bool demoIsAdmin;
  final bool? _allowDebugMockOverride;
  final Future<String> Function(String email, String password)?
  _firebaseSignInOverride;
  final Future<void> Function()? _firebaseSignOutOverride;
  final Future<Object?> Function(String uid)? _readAdminNodeOverride;

  bool _debugMockSessionActive = false;

  /// Debug mock login is strictly disabled in release builds (`kDebugMode == false`).
  bool get isDebugMockAllowed => _allowDebugMockOverride ?? kDebugMode;

  bool get isDebugMockSession => isDebugMockAllowed && _debugMockSessionActive;

  bool get isFirebaseAdminSession =>
      firebaseEnabled && !isDebugMockSession && currentAdminUid != null;

  /// Validates local debug testing credentials ONLY when [isDebugMockAllowed]
  /// is true (`kDebugMode`). Never used for production authorization.
  bool signInDebugAdmin({required String email, required String password}) {
    if (!isDebugMockAllowed) {
      _debugMockSessionActive = false;
      return false;
    }
    const debugTestEmail = 'peterolanolan@gmail.com';
    const debugTestPassword = 'password';
    final ok =
        email.trim().toLowerCase() == debugTestEmail &&
        password == debugTestPassword;
    _debugMockSessionActive = ok;
    return ok;
  }

  void signOutDebugAdmin() {
    _debugMockSessionActive = false;
  }

  /// Signs in via Firebase Auth and verifies admin authorization against custom
  /// claims or `/admins/{uid} == true` in Firebase RTDB.
  Future<String> signInFirebaseAdmin({
    required String email,
    required String password,
  }) async {
    _debugMockSessionActive = false;

    final cleanEmail = email.trim();
    if (cleanEmail.isEmpty || password.isEmpty) {
      throw const AdminAuthException(
        AdminAuthErrorCode.invalidCredentials,
        'Admin email and password are required.',
      );
    }

    if (!firebaseEnabled && _firebaseSignInOverride == null) {
      throw const AdminAuthException(
        AdminAuthErrorCode.firebaseDisabled,
        'Firebase is not configured in this build.',
      );
    }

    final String uid;
    try {
      if (_firebaseSignInOverride != null) {
        uid = await _firebaseSignInOverride(cleanEmail, password);
      } else {
        final cred = await FirebaseAuth.instance.signInWithEmailAndPassword(
          email: cleanEmail,
          password: password,
        );
        final signedInUid = cred.user?.uid;
        if (signedInUid == null || signedInUid.isEmpty) {
          throw const AdminAuthException(
            AdminAuthErrorCode.unknown,
            'Firebase sign-in returned no user ID.',
          );
        }
        uid = signedInUid;
      }
    } on AdminAuthException {
      rethrow;
    } on FirebaseAuthException catch (e) {
      final code = e.code.toLowerCase();
      if (code == 'invalid-credential' ||
          code == 'wrong-password' ||
          code == 'user-not-found' ||
          code == 'invalid-email' ||
          code == 'user-disabled') {
        throw const AdminAuthException(
          AdminAuthErrorCode.invalidCredentials,
          'Invalid Firebase admin email or password.',
        );
      }
      if (code == 'network-request-failed' || code == 'too-many-requests') {
        throw const AdminAuthException(
          AdminAuthErrorCode.networkError,
          'Network error while signing in to Firebase. Check your connection and try again.',
        );
      }
      throw AdminAuthException(
        AdminAuthErrorCode.unknown,
        e.message ?? 'Firebase admin sign-in failed (${e.code}).',
      );
    } catch (e) {
      throw AdminAuthException(
        AdminAuthErrorCode.unknown,
        'Firebase admin sign-in failed: $e',
      );
    }

    final result = await _checkAdminDetailed(
      afterFreshSignIn: true,
      signedInUid: uid,
    );
    if (!result.isAdmin) {
      await _signOutFirebaseSafely();
      if (result.errorCode == 'permission-denied') {
        throw AdminAuthException(
          AdminAuthErrorCode.notAuthorizedAdmin,
          kDebugMode
              ? 'Permission denied reading /admins/$uid in Firebase RTDB. Publish database.rules.json in Firebase Console → Realtime Database → Rules so admins/\$uid allows read when auth.uid == \$uid.'
              : 'Administrator verification was denied by Firebase rules.',
        );
      }
      if (result.errorCode == 'timeout' ||
          result.errorCode == 'network-error') {
        throw AdminAuthException(
          AdminAuthErrorCode.networkError,
          'Could not reach Firebase Realtime Database to verify admin access (${result.errorCode}). Check your connection and try again.',
        );
      }
      if (result.errorCode != null) {
        throw AdminAuthException(
          AdminAuthErrorCode.unknown,
          kDebugMode
              ? 'Failed to verify /admins/$uid in Firebase RTDB (${result.errorCode}): ${result.errorDetail ?? 'no details'}'
              : 'Unable to verify administrator status. Please try again.',
        );
      }
      final valueSummary = result.actualValue == null
          ? 'missing at ${_currentDbUrl()} (check Firebase Console -> Export JSON for extra spaces in "admins" or "$uid")'
          : '"${result.actualValue}" (${result.actualValue.runtimeType})';
      throw AdminAuthException(
        AdminAuthErrorCode.notAuthorizedAdmin,
        kDebugMode
            ? 'Signed in as UID $uid, but /admins/$uid is $valueSummary instead of boolean true in Firebase Realtime Database.'
            : 'This account does not have administrator privileges.',
      );
    }
    return uid;
  }

  Future<void> signOutAdmin() async {
    _debugMockSessionActive = false;
    if (firebaseEnabled || _firebaseSignOutOverride != null) {
      await _signOutFirebaseSafely();
    }
  }

  Future<void> _signOutFirebaseSafely() async {
    try {
      if (_firebaseSignOutOverride != null) {
        await _firebaseSignOutOverride();
      } else {
        await FirebaseAuth.instance.signOut();
      }
    } catch (_) {
      // Safe no-op when Firebase is not initialized in unit tests.
    }
  }

  String? get currentAdminUid {
    if (_adminUidOverride != null) return _adminUidOverride();
    if (isDebugMockSession) return 'debug_admin';
    if (!firebaseEnabled) return demoIsAdmin ? 'demo_admin' : null;
    try {
      return FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  /// Fails closed (`false`) if unauthenticated, offline, or denied.
  Future<bool> isAuthorizedAdmin() async =>
      (await _checkAdminDetailed()).isAdmin;

  String _currentDbUrl() {
    try {
      return Firebase.app().options.databaseURL ?? 'default';
    } catch (_) {
      return 'default';
    }
  }

  FirebaseDatabase _database() {
    try {
      final app = Firebase.app();
      final url = app.options.databaseURL;
      if (url != null && url.isNotEmpty) {
        return FirebaseDatabase.instanceFor(app: app, databaseURL: url);
      }
    } catch (_) {
      // Fallback to default instance below.
    }
    return FirebaseDatabase.instance;
  }

  Future<_AdminCheckResult> _checkAdminDetailed({
    bool afterFreshSignIn = false,
    String? signedInUid,
  }) async {
    if (_checkAdminOverride != null) {
      try {
        final ok = await _checkAdminOverride();
        return _AdminCheckResult(isAdmin: ok, actualValue: ok);
      } catch (e) {
        return _AdminCheckResult(
          isAdmin: false,
          errorCode: 'unknown',
          errorDetail: e.toString(),
        );
      }
    }

    if (isDebugMockSession) {
      return const _AdminCheckResult(isAdmin: true, actualValue: true);
    }

    if (!firebaseEnabled) {
      return _AdminCheckResult(isAdmin: demoIsAdmin, actualValue: demoIsAdmin);
    }

    User? user;
    if (_readAdminNodeOverride == null) {
      try {
        user = FirebaseAuth.instance.currentUser;
      } catch (_) {
        user = null;
      }
    }

    final uid = signedInUid ?? _adminUidOverride?.call() ?? user?.uid;
    if (uid == null ||
        uid.isEmpty ||
        (user == null && _readAdminNodeOverride == null)) {
      return const _AdminCheckResult(
        isAdmin: false,
        errorCode: 'unauthenticated',
      );
    }

    if (user != null) {
      if (afterFreshSignIn) {
        try {
          // Ensure fresh Auth ID token is propagated before RTDB WebSocket check.
          await user.getIdToken(true);
        } catch (_) {
          // Proceed to claim/RTDB verification below.
        }
      }

      try {
        final tokenResult = await user.getIdTokenResult();
        if (tokenResult.claims?['admin'] == true) {
          return const _AdminCheckResult(isAdmin: true, actualValue: true);
        }
      } catch (_) {
        // Fall through to RTDB /admins/{uid} check.
      }
    }

    final maxAttempts = afterFreshSignIn ? 2 : 1;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }

      try {
        final val = await _readAdminNode(uid);
        if (val == true) {
          return const _AdminCheckResult(isAdmin: true, actualValue: true);
        }
        // Only retry a transient null right after fresh sign-in.
        if (val == null && attempt + 1 < maxAttempts) {
          continue;
        }
        return _AdminCheckResult(isAdmin: false, actualValue: val);
      } catch (e) {
        final classified = _classifyAdminReadError(e);
        if (classified.errorCode == 'permission-denied' &&
            attempt + 1 < maxAttempts) {
          continue;
        }
        return classified;
      }
    }

    return const _AdminCheckResult(isAdmin: false);
  }

  Future<Object?> _readAdminNode(String uid) async {
    if (_readAdminNodeOverride != null) {
      return _readAdminNodeOverride(uid);
    }

    final db = _database();
    try {
      await db.goOnline();
    } catch (_) {
      // Ignore if already online or unsupported in test harness.
    }
    final ref = db.ref('admins/$uid');
    try {
      final snap = await ref.get().timeout(const Duration(seconds: 8));
      if (snap.exists) {
        return snap.value;
      }
    } catch (e) {
      if (_isPermissionError(e)) {
        rethrow;
      }
      debugPrint('AdminAuthService RTDB .get() failed for $uid: $e');
    }

    final event = await ref.once().timeout(const Duration(seconds: 8));
    return event.snapshot.exists ? event.snapshot.value : null;
  }

  bool _isPermissionError(Object error) {
    final code = error is FirebaseException ? error.code.toLowerCase() : '';
    final msg = error.toString().toLowerCase();
    return code == 'permission-denied' ||
        code == 'permission_denied' ||
        msg.contains('permission-denied') ||
        msg.contains('permission_denied') ||
        msg.contains('permission denied') ||
        msg.contains('does not have permission');
  }

  _AdminCheckResult _classifyAdminReadError(Object error) {
    debugPrint('AdminAuthService RTDB check error: $error');
    if (_isPermissionError(error)) {
      return _AdminCheckResult(
        isAdmin: false,
        errorCode: 'permission-denied',
        errorDetail: error.toString(),
      );
    }
    if (error is TimeoutException) {
      return _AdminCheckResult(
        isAdmin: false,
        errorCode: 'timeout',
        errorDetail: error.toString(),
      );
    }
    final code = error is FirebaseException ? error.code.toLowerCase() : '';
    final msg = error.toString().toLowerCase();
    if (code == 'network-error' ||
        code == 'unavailable' ||
        code == 'disconnected' ||
        code == 'offline' ||
        msg.contains('network') ||
        msg.contains('offline') ||
        msg.contains('unavailable') ||
        msg.contains('disconnected')) {
      return _AdminCheckResult(
        isAdmin: false,
        errorCode: 'network-error',
        errorDetail: error.toString(),
      );
    }
    return _AdminCheckResult(
      isAdmin: false,
      errorCode: 'unknown',
      errorDetail: error.toString(),
    );
  }
}
