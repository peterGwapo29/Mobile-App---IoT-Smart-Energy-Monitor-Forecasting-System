import 'package:firebase_auth/firebase_auth.dart';

class AuthService {
  AuthService({required this.firebaseEnabled});

  final bool firebaseEnabled;
  String? _demoHouseId;
  bool _forceDemoMode = false;
  final _emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  Stream<User?> authChanges() =>
      firebaseEnabled ? FirebaseAuth.instance.authStateChanges() : Stream.value(null);
  User? get currentUser => firebaseEnabled ? FirebaseAuth.instance.currentUser : null;
  String get houseId {
    if (isDemoMode) return _demoHouseId ?? 'house_demo';
    return FirebaseAuth.instance.currentUser?.uid ?? (_demoHouseId ?? 'house_demo');
  }

  bool get isDemoMode => !firebaseEnabled || _forceDemoMode;

  String _safeHouseIdFromEmail(String email) {
    final lower = email.toLowerCase();
    final safe = lower.replaceAll(RegExp(r'[.#$\[\]@]'), '_');
    return safe.isEmpty ? 'house_demo' : safe;
  }

  Future<void> login(String email, String password) async {
    final cleanEmail = email.trim();
    if (cleanEmail.isEmpty || !_emailRegex.hasMatch(cleanEmail)) {
      throw FirebaseAuthException(
        code: 'invalid-email',
        message: 'Please enter a valid email address.',
      );
    }

    if (!firebaseEnabled) {
      _demoHouseId = _safeHouseIdFromEmail(cleanEmail);
      return;
    }
    try {
      await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: cleanEmail,
        password: password,
      );
    } on FirebaseAuthException {
      rethrow;
    }
  }

  Future<void> register(String email, String password) async {
    final cleanEmail = email.trim();
    if (cleanEmail.isEmpty || !_emailRegex.hasMatch(cleanEmail)) {
      throw FirebaseAuthException(
        code: 'invalid-email',
        message: 'Please enter a valid email address.',
      );
    }

    if (!firebaseEnabled) {
      _demoHouseId = _safeHouseIdFromEmail(cleanEmail);
      return;
    }
    try {
      await FirebaseAuth.instance.createUserWithEmailAndPassword(
        email: cleanEmail,
        password: password,
      );
    } on FirebaseAuthException {
      rethrow;
    }
  }

  Future<void> updateDisplayName(String nickname) async {
    if (!firebaseEnabled) return;
    final trimmed = nickname.trim();
    if (trimmed.isEmpty) return;
    final u = FirebaseAuth.instance.currentUser;
    if (u == null) return;
    await u.updateDisplayName(trimmed);
  }

  Future<void> logout() async {
    if (!firebaseEnabled) {
      _demoHouseId = null;
      return;
    }
    _forceDemoMode = false;
    await FirebaseAuth.instance.signOut();
  }
}
