import 'dart:convert';

import 'package:arrow_survey/models/app_user.dart';
import 'package:arrow_survey/models/survey_fields.dart';
import 'package:arrow_survey/providers/auth_provider.dart';
import 'package:arrow_survey/providers/workorder_provider.dart';
import 'package:arrow_survey/screens/survey_detail_screen.dart';
import 'package:arrow_survey/screens/survey_form_screen.dart';
import 'package:arrow_survey/services/firebase_service.dart';
import 'package:arrow_survey/widgets/confirm_dialog.dart';
import 'package:arrow_survey/widgets/refresh_button.dart';
import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

class Survey {
  final String id;
  final String order;
  final String occupierName;
  final String createdUser;
  final String workOrderId;
  final String imageUrl;

  /// Full Firestore document. The named fields above cover the list UI; CSV
  /// export needs the remaining ones (occupier type, remarks, location, ...).
  final Map<String, dynamic> data;

  Survey({
    required this.id,
    required this.order,
    required this.occupierName,
    required this.createdUser,
    required this.workOrderId,
    required this.imageUrl,
    required this.data,
  });
}

class SurveyListScreen extends StatefulWidget {
  static const routeName = '/main/survey';
  const SurveyListScreen({super.key});

  @override
  State<SurveyListScreen> createState() => _SurveyListScreenState();
}

class _SurveyListScreenState extends State<SurveyListScreen> {
  final FirebaseService _service = FirebaseService();
  List<Survey> surveys = [];
  bool isLoading = false;
  Workorder? currentWorkorder;
  bool _isInitialized = false;
  bool _isExporting = false;
  bool _isRefreshing = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_isInitialized) {
      _isInitialized = true;
      final arg = ModalRoute.of(context)?.settings.arguments;
      if (arg is Workorder) {
        currentWorkorder = arg;
        _loadSurveys();
      }
    }
  }

  /// Returns false when the server could not be reached and the list shown is
  /// the copy saved on the device, which may be out of date.
  Future<bool> _loadSurveys() async {
    if (currentWorkorder == null) return false;
    // A refresh keeps the current rows on screen instead of a spinner.
    setState(() {
      isLoading = surveys.isEmpty;
    });
    // Records written by the web app store `created_user` as a plain uid
    // string, which the old `['fullname']` read threw on. Started alongside
    // the survey query rather than before it.
    final names = _service.loadUserNames();
    var fromServer = false;
    try {
      // The cached copy (if any) arrives first, then the server's.
      await for (final query in _service.getSurveys(currentWorkorder!.id)) {
        fromServer = !query.metadata.isFromCache;
        final namesByUid = await names;
        if (!mounted) return fromServer;
        setState(() {
          surveys = query.docs
              .map(
                (doc) => Survey(
                  id: doc.id,
                  order: doc.data()['order']?.toString() ?? '',
                  occupierName: doc.data()['occupier_name']?.toString() ?? '',
                  createdUser: resolveCreatorName(
                    doc.data()['created_user'],
                    namesByUid,
                  ),
                  workOrderId: doc.data()['work_order']?.toString() ?? '',
                  imageUrl: doc.data()['image_url']?.toString() ?? '',
                  data: doc.data(),
                ),
              )
              .toList();
          isLoading = false;
        });
      }
    } finally {
      if (mounted) setState(() => isLoading = false);
    }
    return fromServer;
  }

  /// Re-reads the surveys from the server, picking up records other devices
  /// added. Creator names are re-read too, so a newly added user's name shows.
  Future<void> _refresh() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);
    _service.refreshUserNames();
    try {
      final fromServer = await _loadSurveys();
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

  Future<void> _deleteSurvey(Survey survey) async {
    final name = survey.occupierName.isEmpty
        ? 'Survey ${survey.order}'
        : survey.occupierName;
    final confirmed = await confirmAction(
      context,
      title: 'Delete Survey',
      message:
          'Delete "$name"? This cannot be undone, and any photo '
          'captured for it stays in storage.',
    );
    if (!confirmed) return;

    await _service.deleteSurvey(survey.id);
    await _loadSurveys();
  }

  /// Writes the loaded surveys to a CSV in the temp directory and hands it to
  /// the system share sheet, from which the user can save or send it.
  Future<void> _exportCsv() async {
    if (currentWorkorder == null) return;

    if (surveys.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('No surveys to export.')));
      return;
    }

    setState(() => _isExporting = true);
    try {
      String field(Survey s, String key) => s.data[key]?.toString() ?? '';

      // Floor is stored as the count above ground; export it the way the
      // form and detail screen show it.
      String floor(Survey s) {
        final value = field(s, 'floor_type');
        return value.isEmpty ? '' : 'G + $value';
      }

      // One group of Width/Length/Height columns per measurement set, as
      // many groups as the survey with the most sets needs. Units can differ
      // per value, so each carries its own.
      final measurements = {
        for (final s in surveys) s.id: readMeasurements(s.data),
      };
      final setCount = measurements.values.fold(
        1,
        (most, sets) => sets.length > most ? sets.length : most,
      );
      List<String> measurementCells(Survey s) => [
        for (var i = 0; i < setCount; i++)
          for (final (key, _) in measurementDimensions)
            i < measurements[s.id]!.length
                ? formatDimension(measurements[s.id]![i], key)
                : '',
      ];

      // In Survey Id order, so ARW-2 comes before ARW-10.
      final ordered = [...surveys]
        ..sort((a, b) {
          final x = surveyNumber(a.order);
          final y = surveyNumber(b.order);
          if (x != null && y != null) return x.compareTo(y);
          if (x != null) return -1;
          if (y != null) return 1;
          return a.order.compareTo(b.order);
        });

      final rows = <List<dynamic>>[
        [
          'Survey Id',
          'Occupier Name',
          'Occupier Type',
          'Residential Type',
          'Floor Type',
          'Strong Type',
          // "Width" etc. alone when there is only one set, as before.
          for (var i = 1; i <= setCount; i++)
            for (final (_, label) in measurementDimensions)
              setCount == 1 ? label : '$label $i',
          'Electricity Meter Number',
          'Remarks',
          'Location',
          'Latitude',
          'Longitude',
          'Created By',
          'Image URL',
        ],
        for (final s in ordered)
          [
            s.order,
            s.occupierName,
            field(s, 'occupier_type'),
            field(s, 'residential_type'),
            floor(s),
            field(s, 'strong_type'),
            ...measurementCells(s),
            field(s, 'elec_meter_number'),
            field(s, 'remarks'),
            field(s, 'location'),
            field(s, 'latitude'),
            field(s, 'longitude'),
            s.createdUser,
            s.imageUrl,
          ],
      ];

      // Quotes fields containing commas, quotes or newlines, which free-text
      // remarks routinely do. addBom makes Excel read it as UTF-8 rather than
      // mangling non-ASCII names; the default ',' delimiter is kept rather
      // than Csv.excel(), which would use ';'.
      final csvData = Csv(addBom: true).encode(rows);

      final safeName = currentWorkorder!.workOrderName.replaceAll(
        RegExp(r'[^A-Za-z0-9._-]'),
        '_',
      );
      final stamp = DateTime.now().toIso8601String().split('T').first;

      // Opens the system save dialog so the user picks the destination
      // (Downloads, Drive, ...). This goes through the Storage Access
      // Framework on Android, so no storage permission is needed and it
      // works under scoped storage on Android 10+.
      final savedUri = await FilePicker.saveFile(
        fileName: '${safeName}_$stamp.csv',
        bytes: Uint8List.fromList(utf8.encode(csvData)),
        mimeType: 'text/csv',
        dialogTitle: 'Save survey CSV',
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            savedUri == null
                ? 'Export cancelled.'
                : 'Saved ${surveys.length} surveys to ${safeName}_$stamp.csv',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Export failed: $e')));
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  /// Opens the capture form and reloads if it reported a saved record.
  Future<void> _openSurveyForm() async {
    if (currentWorkorder == null) return;
    final saved = await Navigator.pushNamed(
      context,
      SurveyFormScreen.routeName,
      arguments: SurveyFormArgs(workorder: currentWorkorder),
    );
    if (saved == true) await _loadSurveys();
  }

  @override
  Widget build(BuildContext context) {
    if (currentWorkorder == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Survey Details')),
        body: const Center(child: Text('No workorder selected.')),
      );
    }

    // Read-only accounts still get the list and the CSV export; only the
    // mutating controls are withheld.
    final authProvider = Provider.of<AuthProvider>(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(currentWorkorder!.workOrderName),
        actions: [
          RefreshButton(isRefreshing: _isRefreshing, onPressed: _refresh),
          if (_isExporting)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Center(
                child: SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else
            IconButton(
              icon: const Icon(Icons.download),
              tooltip: 'Export surveys as CSV',
              onPressed: surveys.isEmpty ? null : _exportCsv,
            ),
        ],
      ),
      body: isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: surveys.length,
              separatorBuilder: (_, __) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final survey = surveys[index];
                return Card(
                  child: ListTile(
                    onTap: () async {
                      final edited = await Navigator.pushNamed(
                        context,
                        SurveyDetailScreen.routeName,
                        arguments: survey,
                      );
                      if (edited == true) await _loadSurveys();
                    },
                    title: Text(survey.occupierName),
                    subtitle: Text('Survey Id: ${survey.order}'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (authProvider.canDelete)
                          IconButton(
                            icon: const Icon(Icons.delete),
                            onPressed: () => _deleteSurvey(survey),
                          ),
                        const Icon(Icons.chevron_right),
                      ],
                    ),
                  ),
                );
              },
            ),
      floatingActionButton: authProvider.canEdit
          ? FloatingActionButton(
              onPressed: _openSurveyForm,
              child: const Icon(Icons.add),
            )
          : null,
    );
  }
}
