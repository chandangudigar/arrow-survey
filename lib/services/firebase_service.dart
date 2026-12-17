import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';

class FirebaseService {
  FirebaseAuth get auth => FirebaseAuth.instance;
  FirebaseFirestore get firestore => FirebaseFirestore.instance;
  FirebaseStorage get storage => FirebaseStorage.instance;

  /// uid -> fullname, shared by every screen for the life of the app. Names
  /// change rarely, and re-reading the whole Users collection before each
  /// list load was most of the wait.
  static Future<Map<String, String>>? _userNames;

  /// Drops the cached names so the next [loadUserNames] re-reads them.
  static void invalidateUserNames() => _userNames = null;

  /// Yields the on-device copy first (when there is one), then the server's.
  ///
  /// Firestore keeps every document it has read in its local cache, but a
  /// plain `get()` still waits on the network. Reading the cache first lets a
  /// screen draw immediately and then quietly refresh. If the server cannot
  /// be reached, the cached copy stands in rather than surfacing an error.
  static Stream<T> _cacheThenServer<T>(
    Future<T> Function(GetOptions options) read, {
    required bool Function(T snapshot) hasData,
  }) async* {
    T? cached;
    try {
      cached = await read(const GetOptions(source: Source.cache));
    } catch (_) {
      // Nothing cached for this read yet.
    }
    // An empty cache result looks the same as one never fetched, so it is
    // held back unless the server turns out to be unreachable.
    final yieldedCache = cached != null && hasData(cached);
    if (yieldedCache) yield cached;

    try {
      yield await read(const GetOptions(source: Source.server));
    } catch (_) {
      if (cached == null) rethrow;
      if (!yieldedCache) yield cached;
    }
  }

  static Stream<QuerySnapshot<Map<String, dynamic>>> _queryCacheThenServer(
    Query<Map<String, dynamic>> query,
  ) => _cacheThenServer(query.get, hasData: (s) => s.docs.isNotEmpty);

  static Stream<DocumentSnapshot<Map<String, dynamic>>> _docCacheThenServer(
    DocumentReference<Map<String, dynamic>> ref,
  ) => _cacheThenServer(ref.get, hasData: (s) => s.exists);

  Future<DocumentSnapshot<Map<String, dynamic>>> getUserData(String uid) async {
    return firestore.collection('Users').doc(uid).get();
  }

  /// Cache-first variant of [getUserData], for app start-up.
  Stream<DocumentSnapshot<Map<String, dynamic>>> watchUserData(String uid) =>
      _docCacheThenServer(firestore.collection('Users').doc(uid));

  Future<void> createUserDocument(String uid, Map<String, dynamic> data) async {
    await firestore.collection('Users').doc(uid).set(data);
    invalidateUserNames();
  }

  Future<QuerySnapshot<Map<String, dynamic>>> getUsers() async {
    return firestore.collection('Users').get();
  }

  /// Builds a uid -> fullname map for resolving `created_user` fields.
  /// Returns an empty map on failure: a missing display name must not stop
  /// the calling screen from loading its records.
  ///
  /// Read once per app session and then served from memory.
  Future<Map<String, String>> loadUserNames() {
    return _userNames ??= _rememberUnlessEmpty(_fetchUserNames());
  }

  /// Replaces the cached names with a fresh server read, for an explicit
  /// refresh. The next [loadUserNames] waits on that read instead of serving
  /// the device copy, so a newly added user's name shows on this refresh.
  void refreshUserNames() {
    _userNames = _rememberUnlessEmpty(_fetchUserNames(serverFirst: true));
  }

  static Future<Map<String, String>> _rememberUnlessEmpty(
    Future<Map<String, String>> names,
  ) {
    return names.then((names) {
      // A failed read is not worth remembering; try again next time.
      if (names.isEmpty) invalidateUserNames();
      return names;
    });
  }

  Future<Map<String, String>> _fetchUserNames({
    bool serverFirst = false,
  }) async {
    final users = firestore.collection('Users');
    if (serverFirst) {
      try {
        final fresh = _namesFrom(
          await users.get(const GetOptions(source: Source.server)),
        );
        if (fresh.isNotEmpty) return fresh;
      } catch (_) {
        // Offline: fall through to the device copy below.
      }
    }
    try {
      // Cache first so a cold start does not wait on the network; the server
      // copy replaces it for later callers once it arrives.
      final cached = _namesFrom(
        await users.get(const GetOptions(source: Source.cache)),
      );
      if (cached.isNotEmpty) {
        users
            .get(const GetOptions(source: Source.server))
            .then((snapshot) {
              final fresh = _namesFrom(snapshot);
              if (fresh.isNotEmpty) _userNames = Future.value(fresh);
            })
            .catchError((_) {});
        return cached;
      }
    } catch (_) {
      // Nothing cached yet.
    }
    try {
      return _namesFrom(await users.get());
    } catch (_) {
      return {};
    }
  }

  static Map<String, String> _namesFrom(
    QuerySnapshot<Map<String, dynamic>> snapshot,
  ) => {
    for (final doc in snapshot.docs)
      if ((doc.data()['fullname']?.toString() ?? '').isNotEmpty)
        doc.id: doc.data()['fullname'].toString(),
  };

  Future<void> updateUserAccess(String uid, Map<String, dynamic> data) async {
    await firestore.collection('Users').doc(uid).update(data);
    invalidateUserNames();
  }

  /// Removes only the profile document. The Auth account itself outlives this
  /// -- deleting that needs the Admin SDK, which a client app does not have.
  Future<void> deleteUserDocument(String uid) async {
    await firestore.collection('Users').doc(uid).delete();
    invalidateUserNames();
  }

  /// Cache first, then server; see [_cacheThenServer].
  Stream<QuerySnapshot<Map<String, dynamic>>> getWorkOrders() =>
      _queryCacheThenServer(firestore.collection('Work Order'));

  Future<void> createWorkOrder(String id, Map<String, dynamic> data) async {
    await firestore.collection('Work Order').doc(id).set(data);
  }

  Future<void> updateWorkOrder(String id, Map<String, dynamic> data) async {
    await firestore.collection('Work Order').doc(id).update(data);
  }

  Future<void> deleteWorkOrder(String id) async {
    await firestore.collection('Work Order').doc(id).delete();
  }

  /// Cache first, then server; see [_cacheThenServer].
  Stream<QuerySnapshot<Map<String, dynamic>>> getSurveys(String workOrderId) =>
      _queryCacheThenServer(
        firestore
            .collection('Survey Record')
            .where('work_order', isEqualTo: workOrderId),
      );

  /// The Survey Ids already used in a work order, for numbering the next
  /// survey. Reads the server, falling back to the device copy when offline.
  Future<List<String>> getSurveyIds(String workOrderId) async {
    final snapshot = await firestore
        .collection('Survey Record')
        .where('work_order', isEqualTo: workOrderId)
        .get();
    return [
      for (final doc in snapshot.docs) doc.data()['order']?.toString() ?? '',
    ];
  }

  /// Surveys in a work order whose Survey Id is a plain number ("41"), the
  /// ones [addPrefixToSurveyIds] renames. Read from the server so the count
  /// shown before renaming is current.
  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> plainIdSurveys(
    String workOrderId,
  ) async {
    final snapshot = await firestore
        .collection('Survey Record')
        .where('work_order', isEqualTo: workOrderId)
        .get(const GetOptions(source: Source.server));
    final plainNumber = RegExp(r'^\d+$');
    return [
      for (final doc in snapshot.docs)
        if (plainNumber.hasMatch(doc.data()['order']?.toString().trim() ?? ''))
          doc,
    ];
  }

  /// Puts [prefix] in front of every plain-number Survey Id in a work order:
  /// "41" becomes "NWGELN41". Ids that already contain anything other than
  /// digits are left alone, so running it twice changes nothing the second
  /// time. Returns how many surveys were renamed.
  Future<int> addPrefixToSurveyIds(String workOrderId, String prefix) async {
    final docs = await plainIdSurveys(workOrderId);
    // A batch holds at most 500 writes.
    for (var start = 0; start < docs.length; start += 500) {
      final batch = firestore.batch();
      for (final doc in docs.skip(start).take(500)) {
        final number = doc.data()['order'].toString().trim();
        batch.update(doc.reference, {'order': '$prefix$number'});
      }
      await batch.commit();
    }
    return docs.length;
  }

  /// Cache first, then server; see [_cacheThenServer].
  Stream<DocumentSnapshot<Map<String, dynamic>>> getSurvey(String id) =>
      _docCacheThenServer(firestore.collection('Survey Record').doc(id));

  Future<void> createSurvey(String id, Map<String, dynamic> data) async {
    await firestore.collection('Survey Record').doc(id).set(data);
  }

  Future<void> updateSurvey(String id, Map<String, dynamic> data) async {
    await firestore.collection('Survey Record').doc(id).update(data);
  }

  Future<void> deleteSurvey(String id) async {
    await firestore.collection('Survey Record').doc(id).delete();
  }

  Future<String> uploadSurveyImage(File file, String fileName) async {
    final ref = storage.ref().child('survey-images/$fileName');
    final uploadTask = await ref.putFile(file);
    return await uploadTask.ref.getDownloadURL();
  }
}
