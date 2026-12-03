import 'package:arrow_survey/models/app_user.dart';
import 'package:arrow_survey/providers/auth_provider.dart';
import 'package:arrow_survey/providers/user_admin_provider.dart';
import 'package:arrow_survey/widgets/confirm_dialog.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// Admin-only screen listing every account and its access level.
class SettingsScreen extends StatefulWidget {
  static const routeName = '/main/settings';
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  // Owned by the screen rather than by each dialog. Disposing them when
  // showDialog's future completes is too early: the dialog stays mounted
  // through its closing animation and would read a disposed controller.
  final _emailController = TextEditingController();
  final _nameController = TextEditingController();
  final _passwordController = TextEditingController();

  @override
  void dispose() {
    _emailController.dispose();
    _nameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    // Deferred: the provider calls notifyListeners, which cannot run during
    // the first build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        Provider.of<UserAdminProvider>(context, listen: false).loadUsers();
      }
    });
  }

  Future<void> _showUserDialog({AppUser? existing}) async {
    final adminProvider = Provider.of<UserAdminProvider>(
      context,
      listen: false,
    );
    final authProvider = Provider.of<AuthProvider>(context, listen: false);
    final isEdit = existing != null;

    final emailController = _emailController..text = existing?.email ?? '';
    final nameController = _nameController..text = existing?.fullname ?? '';
    final passwordController = _passwordController..clear();
    var role = existing?.role ?? AppRole.user;
    // Admins always hold every permission, even if an older record says
    // otherwise.
    var permissions = role == AppRole.admin
        ? Permission.values.toSet()
        : {...?existing?.permissions, Permission.read};
    var obscurePassword = true;
    String? formError;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            return AlertDialog(
              title: Text(isEdit ? 'Edit Access' : 'Create User'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: nameController,
                      // Name and email live on the Auth account as well as the
                      // profile document, so editing them here would put the
                      // two out of sync.
                      enabled: !isEdit,
                      decoration: const InputDecoration(labelText: 'Full Name'),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: emailController,
                      enabled: !isEdit,
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      decoration: const InputDecoration(labelText: 'Email'),
                    ),
                    if (!isEdit) ...[
                      const SizedBox(height: 8),
                      TextField(
                        controller: passwordController,
                        obscureText: obscurePassword,
                        decoration: InputDecoration(
                          labelText: 'Initial Password',
                          helperText:
                              'Share this with the user; they can '
                              'change it via Forgot password.',
                          helperMaxLines: 2,
                          suffixIcon: IconButton(
                            icon: Icon(
                              obscurePassword
                                  ? Icons.visibility
                                  : Icons.visibility_off,
                            ),
                            onPressed: () => setDialogState(
                              () => obscurePassword = !obscurePassword,
                            ),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    DropdownButtonFormField<AppRole>(
                      value: role,
                      decoration: const InputDecoration(labelText: 'Role'),
                      items: AppRole.values
                          .map(
                            (value) => DropdownMenuItem(
                              value: value,
                              child: Text(value.label),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value == null) return;
                        setDialogState(() {
                          role = value;
                          if (role == AppRole.admin) {
                            permissions = Permission.values.toSet();
                          }
                        });
                      },
                    ),
                    const SizedBox(height: 8),
                    const Text('Permissions'),
                    for (final permission in Permission.values)
                      CheckboxListTile(
                        title: Text(permission.label),
                        value: permissions.contains(permission),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        // Read is always granted, and admins hold everything,
                        // so neither has anything to toggle.
                        onChanged:
                            role == AppRole.admin ||
                                permission == Permission.read
                            ? null
                            : (checked) => setDialogState(() {
                                permissions = {...permissions};
                                if (checked == true) {
                                  permissions.add(permission);
                                } else {
                                  permissions.remove(permission);
                                }
                              }),
                      ),
                    if (role == AppRole.admin) ...[
                      const SizedBox(height: 8),
                      const Text(
                        'Admins always have Read, Edit and Delete, and can '
                        'manage other users.',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ],
                    if (formError != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        formError!,
                        style: const TextStyle(color: Colors.red, fontSize: 12),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: adminProvider.isSaving
                      ? null
                      : () async {
                          if (!isEdit) {
                            if (nameController.text.trim().isEmpty ||
                                emailController.text.trim().isEmpty ||
                                passwordController.text.isEmpty) {
                              setDialogState(
                                () => formError =
                                    'Fill in name, email and password.',
                              );
                              return;
                            }
                          }

                          final ok = isEdit
                              ? await adminProvider.updateAccess(
                                  existing.id,
                                  role,
                                  permissions,
                                )
                              : await adminProvider.createUser(
                                  email: emailController.text,
                                  password: passwordController.text,
                                  fullname: nameController.text,
                                  role: role,
                                  permissions: permissions,
                                );

                          if (!ok) {
                            setDialogState(
                              () => formError = adminProvider.errorMessage,
                            );
                            return;
                          }

                          // An admin editing their own row can change what
                          // they are allowed to do, so re-read the session.
                          if (isEdit && existing.id == authProvider.user?.uid) {
                            await authProvider.refreshUserData();
                          }
                          if (dialogContext.mounted) {
                            Navigator.pop(dialogContext);
                          }
                          await adminProvider.loadUsers();
                        },
                  child: Text(isEdit ? 'Save' : 'Create'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _confirmRemove(AppUser user) async {
    final adminProvider = Provider.of<UserAdminProvider>(
      context,
      listen: false,
    );
    final confirmed = await confirmAction(
      context,
      title: 'Remove User',
      message:
          'Remove ${user.fullname.isEmpty ? user.email : user.fullname} from '
          'the app? Their sign-in account stays in Firebase Authentication and '
          'must be deleted there separately.',
      confirmLabel: 'Remove',
    );
    if (!confirmed) return;
    await adminProvider.removeUser(user.id);
    await adminProvider.loadUsers();
  }

  @override
  Widget build(BuildContext context) {
    final authProvider = Provider.of<AuthProvider>(context);
    final adminProvider = Provider.of<UserAdminProvider>(context);

    // Guards the screen itself, not just the menu entry that opens it, so a
    // demoted admin loses it as soon as their session refreshes.
    if (!authProvider.isAdmin) {
      return Scaffold(
        appBar: AppBar(title: const Text('Settings')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Only admins can manage users.',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Reload users',
            onPressed: adminProvider.isLoading ? null : adminProvider.loadUsers,
          ),
        ],
      ),
      body: adminProvider.isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (adminProvider.errorMessage != null)
                  Container(
                    width: double.infinity,
                    color: Colors.red.shade50,
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      adminProvider.errorMessage!,
                      style: const TextStyle(color: Colors.red),
                    ),
                  ),
                Expanded(
                  child: adminProvider.users.isEmpty
                      ? const Center(child: Text('No users yet.'))
                      : ListView.separated(
                          padding: const EdgeInsets.all(16),
                          itemCount: adminProvider.users.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, index) {
                            final user = adminProvider.users[index];
                            final isSelf = user.id == authProvider.user?.uid;
                            return Card(
                              child: ListTile(
                                leading: CircleAvatar(
                                  child: Icon(
                                    user.isAdmin ? Icons.shield : Icons.person,
                                  ),
                                ),
                                title: Text(
                                  user.fullname.isEmpty
                                      ? user.email
                                      : user.fullname,
                                ),
                                subtitle: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (user.fullname.isNotEmpty)
                                      Text(user.email),
                                    const SizedBox(height: 4),
                                    Wrap(
                                      spacing: 6,
                                      children: [
                                        _Tag(
                                          label: user.role.label,
                                          highlighted: user.isAdmin,
                                        ),
                                        _Tag(label: user.accessLabel),
                                        if (isSelf) const _Tag(label: 'You'),
                                      ],
                                    ),
                                  ],
                                ),
                                isThreeLine: true,
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      icon: const Icon(Icons.edit),
                                      tooltip: 'Edit access',
                                      onPressed: () =>
                                          _showUserDialog(existing: user),
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.delete),
                                      tooltip: isSelf
                                          ? 'You cannot remove your own account'
                                          : 'Remove user',
                                      // Removing your own profile document
                                      // would leave you signed in with no
                                      // role and no way back.
                                      onPressed: isSelf
                                          ? null
                                          : () => _confirmRemove(user),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showUserDialog(),
        icon: const Icon(Icons.person_add),
        label: const Text('Create User'),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  final String label;
  final bool highlighted;
  const _Tag({required this.label, this.highlighted = false});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: highlighted
            ? scheme.primaryContainer
            : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          color: highlighted
              ? scheme.onPrimaryContainer
              : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
