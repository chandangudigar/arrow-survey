import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:arrow_survey/models/app_user.dart';
import 'package:arrow_survey/services/firebase_service.dart';

class AuthProvider extends ChangeNotifier {
  final FirebaseService _service = FirebaseService();
  User? user;
  Map<String, dynamic>? userData;
  bool isLoading = true;
  String? errorMessage;

  AuthProvider() {
    _initialize();
  }

  bool get isSignedIn => user != null && userData != null;

  /// Falls back to the least-privileged role while userData is still loading or
  /// missing, so no screen ever briefly renders admin controls to a plain user.
  AppRole get role => AppRole.fromValue(userData?['role']);
  Set<Permission> get permissions => Permission.fromUserData(userData);

  bool get isAdmin => role == AppRole.admin;

  /// Create and edit controls (add buttons, survey edit). Admins always qualify.
  bool get canEdit => isAdmin || permissions.contains(Permission.edit);

  /// Delete buttons. Admins always qualify.
  bool get canDelete => isAdmin || permissions.contains(Permission.delete);

  Future<void> _initialize() async {
    try {
      user = _service.auth.currentUser;
      if (user != null) {
        // The profile cached from the last session lets the app open without
        // waiting on the network; the server copy then corrects any role or
        // access change (the Firestore rules enforce those regardless).
        await for (final snapshot in _service.watchUserData(user!.uid)) {
          if (snapshot.exists) userData = snapshot.data();
          isLoading = false;
          notifyListeners();
        }
      }
    } catch (e) {
      print('Error initializing auth: $e');
    }
    isLoading = false;
    notifyListeners();
  }

  Future<bool> signIn(String email, String password) async {
    return _run(() async {
      final credential = await _service.auth.signInWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      user = credential.user;
      if (user == null) return false;

      final snapshot = await _service.getUserData(user!.uid);
      if (snapshot.exists) {
        userData = snapshot.data();
      } else {
        // Account exists in Auth but its profile document is missing, which can
        // happen if signup was interrupted. Recreate it so isSignedIn holds.
        userData = await _writeUserDocument(
          user!.uid,
          email: user!.email ?? email.trim(),
          fullname: user!.displayName ?? email.trim().split('@').first,
        );
      }
      return true;
    });
  }

  Future<bool> signUp(String email, String password, String fullname) async {
    return _run(() async {
      final credential = await _service.auth.createUserWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      user = credential.user;
      if (user == null) return false;

      await user!.updateDisplayName(fullname.trim());
      userData = await _writeUserDocument(
        user!.uid,
        email: user!.email ?? email.trim(),
        fullname: fullname.trim(),
      );
      return true;
    });
  }

  Future<Map<String, dynamic>> _writeUserDocument(
    String uid, {
    required String email,
    required String fullname,
  }) async {
    final data = <String, dynamic>{
      'id': uid,
      'email': email,
      'fullname': fullname,
      'photo': null,
      // Self-registered accounts start with the lowest privileges; an admin
      // raises them from the settings screen.
      'role': AppRole.user.name,
      'permissions': Permission.toStored({Permission.read}),
    };
    await _service.createUserDocument(uid, data);
    return data;
  }

  /// Shared error handling so a failure never leaves the UI spinning.
  Future<bool> _run(Future<bool> Function() action) async {
    errorMessage = null;
    try {
      final result = await action();
      if (!result) errorMessage = 'Sign-in returned no user';
      notifyListeners();
      return result;
    } on FirebaseAuthException catch (e) {
      errorMessage = _messageFor(e);
      notifyListeners();
      return false;
    } catch (e) {
      errorMessage = 'Something went wrong: $e';
      notifyListeners();
      return false;
    }
  }

  String _messageFor(FirebaseAuthException e) {
    switch (e.code) {
      case 'invalid-email':
        return 'That email address is not valid.';
      case 'user-disabled':
        return 'This account has been disabled.';
      // Recent SDKs collapse user-not-found and wrong-password into
      // invalid-credential so the response cannot be used to probe for
      // registered email addresses.
      case 'user-not-found':
      case 'wrong-password':
      case 'invalid-credential':
        return 'Incorrect email or password.';
      case 'email-already-in-use':
        return 'An account already exists for that email.';
      case 'weak-password':
        return 'Password must be at least 6 characters.';
      case 'operation-not-allowed':
        return 'Email/password sign-in is disabled for this Firebase project. '
            'Enable it under Authentication > Sign-in method.';
      case 'too-many-requests':
        return 'Too many attempts. Try again later.';
      case 'network-request-failed':
        return 'No network connection. Check your device and try again.';
      default:
        return e.message ?? 'Sign-in failed (${e.code}).';
    }
  }

  /// Re-reads the signed-in user's profile. Called after an admin edits roles
  /// so a self-demotion or self-promotion takes effect without signing out.
  Future<void> refreshUserData() async {
    if (user == null) return;
    final snapshot = await _service.getUserData(user!.uid);
    if (snapshot.exists) {
      userData = snapshot.data();
      notifyListeners();
    }
  }

  Future<void> sendPasswordReset(String email) async {
    await _service.auth.sendPasswordResetEmail(email: email.trim());
  }

  Future<void> signOut() async {
    await _service.auth.signOut();
    user = null;
    userData = null;
    errorMessage = null;
    notifyListeners();
  }
}
