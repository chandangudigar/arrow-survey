/// Roles and access levels shared by the app UI and the Firestore rules.
///
/// The two are deliberately separate: [AppRole] says whether an account can
/// administer *other accounts*, [Permission] says what it can do to survey
/// data. An admin always has every permission, whatever its record says, so an
/// older admin record stored as read-only is not locked out.
enum AppRole {
  admin,
  user;

  static AppRole fromValue(Object? value) {
    return AppRole.values.firstWhere(
      (role) => role.name == value?.toString(),
      // Accounts created before roles existed have no field at all. Falling
      // back to the least-privileged role means access is never granted by
      // omission -- the first admin is promoted by hand in the console.
      orElse: () => AppRole.user,
    );
  }

  String get label => this == AppRole.admin ? 'Admin' : 'User';
}

/// What an account may do to survey data (work orders and surveys).
///
/// Each one is granted on its own, so an account can be given Edit without
/// Delete or the other way round. [read] is always part of the set: the other
/// two act on records the account has to be able to see.
enum Permission {
  /// View lists and detail screens, and export CSV.
  read,

  /// Create work orders and surveys, and edit surveys.
  edit,

  /// Delete work orders and surveys.
  delete;

  String get label => switch (this) {
    Permission.read => 'Read',
    Permission.edit => 'Edit',
    Permission.delete => 'Delete',
  };

  /// Reads the permissions off a `Users` document.
  ///
  /// Records saved before per-permission access hold `access: write|read`
  /// instead of a `permissions` list; `write` meant create/edit/delete, so it
  /// maps to all three. Anything unrecognised falls back to read only.
  static Set<Permission> fromUserData(Map<String, dynamic>? data) {
    final stored = data?['permissions'];
    if (stored is List) {
      return {
        Permission.read,
        for (final value in stored)
          ...Permission.values.where((p) => p.name == value?.toString()),
      };
    }
    if (data?['access']?.toString() == 'write')
      return Permission.values.toSet();
    return {Permission.read};
  }

  /// The list stored in Firestore, in a fixed order so the rules can compare
  /// it.
  static List<String> toStored(Set<Permission> permissions) => [
    for (final p in Permission.values)
      if (p == Permission.read || permissions.contains(p)) p.name,
  ];
}

/// One row of the `Users` collection, as shown on the settings screen.
class AppUser {
  final String id;
  final String email;
  final String fullname;
  final AppRole role;
  final Set<Permission> permissions;

  const AppUser({
    required this.id,
    required this.email,
    required this.fullname,
    required this.role,
    required this.permissions,
  });

  factory AppUser.fromDocument(String id, Map<String, dynamic> data) {
    return AppUser(
      id: id,
      email: data['email']?.toString() ?? '',
      fullname: data['fullname']?.toString() ?? '',
      role: AppRole.fromValue(data['role']),
      permissions: Permission.fromUserData(data),
    );
  }

  bool get isAdmin => role == AppRole.admin;

  /// Admins hold every permission, whatever their record says.
  bool can(Permission permission) =>
      isAdmin || permissions.contains(permission);

  /// What the settings list shows under the name, e.g. "Read, Delete".
  String get accessLabel => isAdmin
      ? 'Admin - full access'
      : Permission.values.where(can).map((p) => p.label).join(', ');
}

/// Turns whichever shape a `created_user` field was stored in into a display
/// name, given a uid -> fullname map built from the `Users` collection.
///
/// The field is not written consistently across clients: this app used to
/// store a bare uid, the web app stores the whole auth object, and one web
/// path stores a literal "1". Reading it with `['fullname']` therefore throws
/// on the records that hold a plain string, so every read goes through here.
String resolveCreatorName(Object? value, Map<String, String> namesByUid) {
  if (value == null) return 'Unknown';

  // Newer records, and everything the web app writes, nest the profile.
  if (value is Map) {
    final fullname = value['fullname']?.toString() ?? '';
    if (fullname.isNotEmpty) return fullname;
    final id = value['id']?.toString() ?? '';
    return namesByUid[id] ?? 'Unknown';
  }

  final id = value.toString();
  if (id.isEmpty) return 'Unknown';
  // A uid resolves to a name; anything else (the legacy "1") has no person
  // behind it, so say so rather than printing the raw value.
  return namesByUid[id] ?? 'Unknown';
}
