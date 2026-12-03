import 'package:arrow_survey/providers/auth_provider.dart';
import 'package:arrow_survey/providers/workorder_provider.dart';
import 'package:arrow_survey/screens/settings_screen.dart';
import 'package:arrow_survey/screens/signin_screen.dart';
import 'package:arrow_survey/screens/survey_list_screen.dart';
import 'package:arrow_survey/services/firebase_service.dart';
import 'package:arrow_survey/widgets/confirm_dialog.dart';
import 'package:arrow_survey/widgets/refresh_button.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

class WorkorderScreen extends StatefulWidget {
  static const routeName = '/main/workorder';
  const WorkorderScreen({super.key});

  @override
  State<WorkorderScreen> createState() => _WorkorderScreenState();
}

class _WorkorderScreenState extends State<WorkorderScreen> {
  bool _isRefreshing = false;

  @override
  void initState() {
    super.initState();
    final provider = Provider.of<WorkorderProvider>(context, listen: false);
    provider.loadWorkorders();
  }

  /// Re-reads the list from the server, picking up work orders other devices
  /// added. Creator names are re-read too, so a newly added user's name shows.
  Future<void> _refresh() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);
    FirebaseService().refreshUserNames();
    try {
      final fromServer = await Provider.of<WorkorderProvider>(
        context,
        listen: false,
      ).loadWorkorders();
      if (!fromServer && mounted) showSavedCopyNotice(context);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not refresh: $e')));
      }
    } finally {
      if (mounted) setState(() => _isRefreshing = false);
    }
  }

  /// Renaming is admin-only, enforced here and in the Firestore rules.
  Future<void> _renameWorkorder(
    WorkorderProvider provider,
    Workorder workorder,
  ) async {
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) =>
          _RenameWorkorderDialog(initialName: workorder.workOrderName),
    );

    // Unchanged or cancelled, so there is nothing to write.
    if (name == null || name == workorder.workOrderName) return;
    await provider.renameWorkorder(workorder.id, name);
  }

  @override
  Widget build(BuildContext context) {
    final authProvider = Provider.of<AuthProvider>(context);
    final workorderProvider = Provider.of<WorkorderProvider>(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Arrow Survey'),
        actions: [
          RefreshButton(isRefreshing: _isRefreshing, onPressed: _refresh),
          if (authProvider.userData != null)
            Builder(
              builder: (context) {
                // Email accounts have no photo, and documents created by the old
                // anonymous flow stored an empty string, so treat both as absent.
                final photo = authProvider.userData!['photo'] as String?;
                final hasPhoto = photo != null && photo.isNotEmpty;
                return Padding(
                  padding: const EdgeInsets.only(right: 12.0),
                  child: CircleAvatar(
                    backgroundImage: hasPhoto ? NetworkImage(photo) : null,
                    child: hasPhoto ? null : const Icon(Icons.person),
                  ),
                );
              },
            ),
          PopupMenuButton<String>(
            onSelected: (value) async {
              if (value == 'settings') {
                Navigator.pushNamed(context, SettingsScreen.routeName);
                return;
              }
              if (value == 'signout') {
                await authProvider.signOut();
                if (!context.mounted) return;
                // Sign-in uses pushReplacement, so this screen is the only
                // route on the stack. popUntil(isFirst) would match it
                // immediately and pop nothing; push the sign-in route and
                // clear the stack instead so Back cannot return here.
                Navigator.pushNamedAndRemoveUntil(
                  context,
                  SignInScreen.routeName,
                  (route) => false,
                );
              }
            },
            itemBuilder: (context) => [
              if (authProvider.isAdmin)
                const PopupMenuItem(value: 'settings', child: Text('Settings')),
              const PopupMenuItem(value: 'signout', child: Text('Sign Out')),
            ],
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          children: [
            const Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Work Orders',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Expanded(
              child: workorderProvider.isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : workorderProvider.workorders.isEmpty
                  ? const Center(child: Text('No work orders yet.'))
                  : ListView.separated(
                      itemCount: workorderProvider.workorders.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 12),
                      itemBuilder: (context, index) {
                        final workorder = workorderProvider.workorders[index];
                        return Card(
                          child: ListTile(
                            onTap: () => Navigator.pushNamed(
                              context,
                              SurveyListScreen.routeName,
                              arguments: workorder,
                            ),
                            title: Text(workorder.workOrderName),
                            subtitle: Row(
                              children: [
                                Icon(
                                  Icons.person_outline,
                                  size: 14,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    workorder.createdUser,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (authProvider.isAdmin)
                                  IconButton(
                                    icon: const Icon(Icons.edit),
                                    tooltip: 'Rename work order',
                                    onPressed: () => _renameWorkorder(
                                      workorderProvider,
                                      workorder,
                                    ),
                                  ),
                                if (authProvider.canDelete)
                                  IconButton(
                                    icon: const Icon(Icons.delete),
                                    onPressed: () async {
                                      final confirmed = await confirmAction(
                                        context,
                                        title: 'Delete Work Order',
                                        message:
                                            'Delete "${workorder.workOrderName}"? '
                                            'This cannot be undone. Surveys '
                                            'recorded under it are not deleted, '
                                            'but they will no longer be '
                                            'reachable from this list.',
                                      );
                                      if (!confirmed) return;
                                      await workorderProvider.deleteWorkorder(
                                        workorder.id,
                                      );
                                    },
                                  ),
                                const Icon(Icons.chevron_right),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      floatingActionButton: !authProvider.canEdit
          ? null
          : FloatingActionButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => const _CreateWorkorderDialog(),
              ),
              child: const Icon(Icons.add),
            ),
    );
  }
}

/// Name entry for a new work order, which it saves itself.
///
/// The write waits on the server, which can take seconds on a slow network.
/// Submit is disabled for that time, and the document id is fixed when the
/// dialog opens, so neither a second tap nor a retry after an error can add a
/// duplicate work order.
class _CreateWorkorderDialog extends StatefulWidget {
  const _CreateWorkorderDialog();

  @override
  State<_CreateWorkorderDialog> createState() => _CreateWorkorderDialogState();
}

class _CreateWorkorderDialogState extends State<_CreateWorkorderDialog> {
  final TextEditingController _controller = TextEditingController();
  final String _id = DateTime.now().millisecondsSinceEpoch.toString();
  bool _isSaving = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSaving) return;
    final name = _controller.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Name cannot be empty.');
      return;
    }

    setState(() {
      _isSaving = true;
      _error = null;
    });
    final authProvider = Provider.of<AuthProvider>(context, listen: false);
    try {
      await Provider.of<WorkorderProvider>(context, listen: false).addWorkorder(
        _id,
        name,
        authProvider.user?.uid ?? '',
        authProvider.userData?['fullname']?.toString() ?? '',
      );
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          _isSaving = false;
          _error = 'Could not create the work order: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Create Work Order'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        enabled: !_isSaving,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(
          labelText: 'Workorder Name',
          errorText: _error,
        ),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _isSaving ? null : _submit,
          child: _isSaving
              ? const SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Submit'),
        ),
      ],
    );
  }
}

/// Name editor for a work order.
///
/// This is a widget rather than an inline builder so the [TextEditingController]
/// can be disposed in its own [State.dispose]. Disposing it right after
/// `showDialog` returns is too early: that future completes when the route is
/// popped, while the dialog stays mounted through the closing animation, so
/// the still-live TextField would read a disposed controller and throw.
class _RenameWorkorderDialog extends StatefulWidget {
  final String initialName;
  const _RenameWorkorderDialog({required this.initialName});

  @override
  State<_RenameWorkorderDialog> createState() => _RenameWorkorderDialogState();
}

class _RenameWorkorderDialogState extends State<_RenameWorkorderDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialName,
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _controller.text.trim();
    if (value.isEmpty) {
      setState(() => _error = 'Name cannot be empty.');
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Rename Work Order'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(
          labelText: 'Workorder Name',
          errorText: _error,
        ),
        onChanged: (_) {
          // Clear the complaint as soon as they start fixing it.
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(onPressed: _submit, child: const Text('Save')),
      ],
    );
  }
}
