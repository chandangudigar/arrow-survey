import 'package:flutter/material.dart';

/// Tells the user a refresh could not reach the server, so the list on screen
/// is the copy saved on the phone and may be missing recent changes.
void showSavedCopyNotice(BuildContext context) {
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(
      content: Text(
        'No connection to the server. Showing the copy saved on this phone, '
        'which may be out of date.',
      ),
    ),
  );
}

/// App bar action that reloads a list from the server.
///
/// While a refresh runs it shows a small spinner in place of the icon, which
/// also stops a second tap from starting another load.
class RefreshButton extends StatelessWidget {
  final bool isRefreshing;
  final VoidCallback onPressed;

  const RefreshButton({
    super.key,
    required this.isRefreshing,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    if (isRefreshing) {
      // Same footprint as an IconButton, so the other actions do not shift.
      return const SizedBox(
        width: 48,
        height: 48,
        child: Center(
          child: SizedBox(
            height: 18,
            width: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    return IconButton(
      icon: const Icon(Icons.refresh),
      tooltip: 'Refresh',
      onPressed: onPressed,
    );
  }
}
