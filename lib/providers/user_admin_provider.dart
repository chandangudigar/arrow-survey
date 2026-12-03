import 'package:arrow_survey/firebase_options.dart';
import 'package:arrow_survey/models/app_user.dart';
import 'package:arrow_survey/services/firebase_service.dart';
import 'package:cloud_firestore/cloud_firestore.dart' show FieldValue;
import 'package:firebase_auth/firebase_auth.dart';
// firebase_core exports a FirebaseService of its own, which would otherwise
// collide with this app's service class.
import 'package:firebase_core/firebase_core.dart' hide FirebaseService;
import 'package:flutter/material.dart';

/// Backs the admin-only settings screen: lists the `Users` collection, edits
/// roles, and provisions new accounts.
class UserAdminProvider extends ChangeNotifier {
  /// Name of the throwaway [FirebaseApp] used to create accounts. It must not
  /// be 'DEFAULT' -- that is the instance the admin is signed in on.
  static const _creatorAppName = 'userCreator';

  final FirebaseService _service = FirebaseService();

  List<AppUser> users = [];
  bool isLoading = false;
  bool isSaving = false;
  String? errorMessage;

  Future<void> loadUsers() async {
    isLoading = true;
    errorMessage = null;
    notifyListeners();
    try {
      final snapshot = await _service.getUsers();
      users =
          snapshot.docs
              .map((doc) => AppUser.fromDocument(doc.id, doc.data()))
              .toList()
            // Admins first, then alphabetical, so the people who can change
            // things are visible without scrolling.
            ..sort((a, b) {
              if (a.isAdmin != b.isAdmin) return a.isAdmin ? -1 : 1;
              return a.fullname.toLowerCase().compareTo(
                b.fullname.toLowerCase(),
              );
            });
    } catch (e) {
      errorMessage = 'Could not load users: $e';
    }
    isLoading = false;
    notifyListeners();
  }

  Future<bool> updateAccess(
    String uid,
    AppRole role,
    Set<Permission> permissions,
  ) async {
    return _run(() async {
      await _service.updateUserAccess(uid, {
        'role': role.name,
        'permissions': _permissionsFor(role, permissions),
        // Superseded by `permissions`; dropped so the two cannot disagree.
        'access': FieldValue.delete(),
      });
    });
  }

  /// Admins are always stored with every permission, whatever was passed in.
  static List<String> _permissionsFor(
    AppRole role,
    Set<Permission> permissions,
  ) => Permission.toStored(
    role == AppRole.admin ? Permission.values.toSet() : permissions,
  );

  Future<bool> removeUser(String uid) async {
    return _run(() => _service.deleteUserDocument(uid));
  }

  /// Creates an Auth account plus its profile document without disturbing the
  /// admin's own session.
  ///
  /// `createUserWithEmailAndPassword` signs the new account in on whichever
  /// [FirebaseAuth] instance it is called on. Calling it on the default
  /// instance would therefore sign the admin out and replace them with the
  /// account they just created. Running it on a separate [FirebaseApp] keeps
  /// that side effect confined to an instance that is torn down immediately.
  Future<bool> createUser({
    required String email,
    required String password,
    required String fullname,
    required AppRole role,
    required Set<Permission> permissions,
  }) async {
    return _run(() async {
      FirebaseApp? creatorApp;
      try {
        creatorApp = await _creatorApp();
        final creatorAuth = FirebaseAuth.instanceFor(app: creatorApp);

        final credential = await creatorAuth.createUserWithEmailAndPassword(
          email: email.trim(),
          password: password,
        );
        final uid = credential.user?.uid;
        if (uid == null) {
          throw Exception('Account was created but returned no user id.');
        }

        await credential.user!.updateDisplayName(fullname.trim());
        await _service.createUserDocument(uid, {
          'id': uid,
          'email': email.trim(),
          'fullname': fullname.trim(),
          'photo': null,
          'role': role.name,
          'permissions': _permissionsFor(role, permissions),
        });

        // Leave no signed-in session behind on the secondary instance.
        await creatorAuth.signOut();
      } finally {
        // Deleting the app releases its Auth state even if creation threw
        // partway through, so a retry starts clean.
        await creatorApp?.delete();
      }
      await loadUsers();
    });
  }

  /// Returns the secondary app, reusing it if a previous run left it behind
  /// (deletion can be skipped if the process was killed mid-create).
  Future<FirebaseApp> _creatorApp() async {
    try {
      return Firebase.app(_creatorAppName);
    } on FirebaseException {
      return Firebase.initializeApp(
        name: _creatorAppName,
        options: DefaultFirebaseOptions.currentPlatform,
      );
    }
  }

  Future<bool> _run(Future<void> Function() action) async {
    isSaving = true;
    errorMessage = null;
    notifyListeners();
    try {
      await action();
      return true;
    } on FirebaseAuthException catch (e) {
      errorMessage = _messageFor(e);
      return false;
    } catch (e) {
      errorMessage = 'Something went wrong: $e';
      return false;
    } finally {
      isSaving = false;
      notifyListeners();
    }
  }

  String _messageFor(FirebaseAuthException e) {
    switch (e.code) {
      case 'email-already-in-use':
        return 'An account already exists for that email.';
      case 'invalid-email':
        return 'That email address is not valid.';
      case 'weak-password':
        return 'Password must be at least 6 characters.';
      case 'operation-not-allowed':
        return 'Email/password sign-in is disabled for this Firebase project. '
            'Enable it under Authentication > Sign-in method.';
      case 'network-request-failed':
        return 'No network connection. Check your device and try again.';
      default:
        return e.message ?? 'Could not create the account (${e.code}).';
    }
  }
}
