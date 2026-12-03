import 'package:flutter/material.dart';
import 'package:arrow_survey/models/app_user.dart';
import 'package:arrow_survey/services/firebase_service.dart';

class Workorder {
  final String id;
  final String workOrderName;
  final String createdUser;

  Workorder({required this.id, required this.workOrderName, required this.createdUser});
}

class WorkorderProvider extends ChangeNotifier {
  final FirebaseService _service = FirebaseService();
  List<Workorder> workorders = [];
  bool isLoading = false;

  /// Returns false when the server could not be reached and the list shown is
  /// the copy saved on the device, which may be out of date.
  Future<bool> loadWorkorders() async {
    // A refresh keeps the current rows on screen instead of a spinner.
    isLoading = workorders.isEmpty;
    notifyListeners();

    // Started together rather than one after the other.
    final names = _service.loadUserNames();
    var fromServer = false;

    try {
      // The cached copy (if any) arrives first, then the server's.
      await for (final snapshot in _service.getWorkOrders()) {
        fromServer = !snapshot.metadata.isFromCache;
        final namesByUid = await names;
        workorders = snapshot.docs
            .map((doc) => Workorder(
                  id: doc.id,
                  workOrderName: doc.data()['work_ordername'] as String? ?? '',
                  createdUser:
                      resolveCreatorName(doc.data()['created_user'], namesByUid),
                ))
            .toList();
        isLoading = false;
        notifyListeners();
      }
    } finally {
      isLoading = false;
      notifyListeners();
    }
    return fromServer;
  }

  /// Writes under [id], which the caller fixes before the first attempt so a
  /// repeated submit rewrites the same work order rather than adding another.
  Future<void> addWorkorder(
    String id,
    String name,
    String uid,
    String fullname,
  ) async {
    await _service.createWorkOrder(id, {
      // Same shape the web app and the survey records use, so the name is
      // there without a second read.
      'created_user': {'id': uid, 'fullname': fullname},
      'work_ordername': name,
      'createdAt': DateTime.now().millisecondsSinceEpoch,
    });
    await loadWorkorders();
  }

  Future<void> renameWorkorder(String id, String name) async {
    await _service.updateWorkOrder(id, {'work_ordername': name});
    await loadWorkorders();
  }

  Future<void> deleteWorkorder(String id) async {
    await _service.deleteWorkOrder(id);
    workorders.removeWhere((item) => item.id == id);
    notifyListeners();
  }
}
