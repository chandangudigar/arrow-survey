import 'package:arrow_survey/models/app_user.dart';
import 'package:arrow_survey/models/survey_fields.dart';
import 'package:arrow_survey/providers/auth_provider.dart';
import 'package:arrow_survey/screens/survey_form_screen.dart';
import 'package:arrow_survey/screens/survey_list_screen.dart';
import 'package:arrow_survey/services/firebase_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

/// View of one survey record, split across Details / Documents / Map.
class SurveyDetailScreen extends StatefulWidget {
  static const routeName = '/main/survey/detail';
  const SurveyDetailScreen({super.key});

  @override
  State<SurveyDetailScreen> createState() => _SurveyDetailScreenState();
}

class _SurveyDetailScreenState extends State<SurveyDetailScreen> {
  final FirebaseService _service = FirebaseService();

  Survey? _survey;
  bool _isReloading = false;
  bool _isInitialized = false;

  /// Set once an edit has been saved, so popping back tells the list to
  /// reload rather than showing stale rows.
  bool _wasEdited = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_isInitialized) return;
    _isInitialized = true;
    final arg = ModalRoute.of(context)?.settings.arguments;
    if (arg is Survey) _survey = arg;
  }

  Future<void> _edit() async {
    final survey = _survey;
    if (survey == null) return;

    final saved = await Navigator.pushNamed(
      context,
      SurveyFormScreen.routeName,
      arguments: SurveyFormArgs(survey: survey),
    );
    if (saved != true) return;

    _wasEdited = true;
    await _reload();
  }

  /// Re-reads the record so the tabs show what was just saved.
  Future<void> _reload() async {
    final survey = _survey;
    if (survey == null) return;

    setState(() => _isReloading = true);
    final names = _service.loadUserNames();
    try {
      // The cache already holds the edit just saved, so the first copy shows
      // it at once; the server's follows.
      await for (final doc in _service.getSurvey(survey.id)) {
        final data = doc.data();
        if (data == null) continue;
        final namesByUid = await names;
        if (!mounted) return;
        setState(() {
          _survey = Survey(
            id: doc.id,
            order: data['order']?.toString() ?? '',
            occupierName: data['occupier_name']?.toString() ?? '',
            createdUser: resolveCreatorName(data['created_user'], namesByUid),
            workOrderId: data['work_order']?.toString() ?? '',
            imageUrl: data['image_url']?.toString() ?? '',
            data: data,
          );
        });
      }
    } finally {
      if (mounted) setState(() => _isReloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final survey = _survey;
    if (survey == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Survey')),
        body: const Center(child: Text('No survey selected.')),
      );
    }

    final canEdit = Provider.of<AuthProvider>(context).canEdit;

    return PopScope(
      // Back must carry the edited flag, the same as the Save path does.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _wasEdited);
      },
      child: DefaultTabController(
        length: 3,
        child: Scaffold(
          appBar: AppBar(
            title: Text(
              survey.occupierName.isEmpty
                  ? 'Survey ${survey.order}'
                  : survey.occupierName,
            ),
            actions: [
              if (_isReloading)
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
              else if (canEdit)
                IconButton(
                  icon: const Icon(Icons.edit),
                  tooltip: 'Edit survey',
                  onPressed: _edit,
                ),
            ],
            bottom: const TabBar(
              tabs: [
                Tab(text: 'Details', icon: Icon(Icons.list_alt)),
                Tab(text: 'Documents', icon: Icon(Icons.photo_library)),
                Tab(text: 'Map', icon: Icon(Icons.map)),
              ],
            ),
          ),
          body: TabBarView(
            children: [
              _DetailsTab(survey: survey),
              _DocumentsTab(survey: survey),
              _MapTab(survey: survey),
            ],
          ),
        ),
      ),
    );
  }
}

class _DetailsTab extends StatelessWidget {
  final Survey survey;
  const _DetailsTab({required this.survey});

  /// Field keys paired with their labels, in the order the web form asks for
  /// them. Keys the Flutter form does not write yet (elec_bill_number, ...)
  /// are included so records created on the web still show everything.
  static const _fields = <(String, String)>[
    ('order', 'Survey Id'),
    ('work_name', 'Work Order'),
    ('occupier_name', 'Occupier Name'),
    ('occupier_type', 'Occupier Type'),
    ('residential_type', 'Residential Type'),
    ('floor_type', 'Floor Type'),
    ('strong_type', 'Strong Type'),
    // Stands in for the measurement rows; see build.
    ('measurements', 'Measurement'),
    ('elec_meter_number', 'Electricity Meter Number'),
    ('elec_bill_number', 'Electricity Bill Number'),
    ('location', 'Location'),
    ('remarks', 'Remarks'),
    ('other_details', 'Other Details'),
  ];

  static final _coordinatePattern = RegExp(
    r'^\s*lat\s*:',
    caseSensitive: false,
  );

  static bool _looksLikeCoordinates(String value) =>
      _coordinatePattern.hasMatch(value);

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];

    for (final (key, label) in _fields) {
      if (key == 'measurements') {
        final sets = readMeasurements(survey.data);
        for (final (index, set) in sets.indexed) {
          rows.add(
            _DetailRow(
              label: sets.length == 1 ? label : '$label ${index + 1}',
              value: formatMeasurement(set),
            ),
          );
        }
        continue;
      }

      final value = survey.data[key];
      final text = value?.toString() ?? '';
      // Skip fields this record never had, rather than padding the screen
      // with a column of dashes.
      if (text.isEmpty) continue;

      // Records captured before this screen existed stored the coordinate
      // pair as the location string. Coordinates belong on the Map tab, so
      // suppress those rather than surfacing them here.
      if (key == 'location' && _looksLikeCoordinates(text)) continue;

      // Floor is stored as the count above ground; show it the way the web
      // form presents it.
      final display = switch (key) {
        'floor_type' => 'G + $text',
        _ => text,
      };
      rows.add(_DetailRow(label: label, value: display));
    }

    if (survey.createdUser.isNotEmpty) {
      rows.add(_DetailRow(label: 'Created By', value: survey.createdUser));
    }

    if (rows.isEmpty) {
      return const Center(child: Text('This record has no details.'));
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(children: rows),
          ),
        ),
      ],
    );
  }
}

class _DetailRow extends StatelessWidget {
  final String label;
  final String value;
  const _DetailRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 130,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(child: Text(value, style: const TextStyle(fontSize: 15))),
        ],
      ),
    );
  }
}

class _DocumentsTab extends StatelessWidget {
  final Survey survey;
  const _DocumentsTab({required this.survey});

  @override
  Widget build(BuildContext context) {
    if (survey.imageUrl.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'No image was captured for this survey.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          clipBehavior: Clip.antiAlias,
          child: GestureDetector(
            onTap: () => _openFullScreen(context),
            child: Image.network(
              survey.imageUrl,
              fit: BoxFit.cover,
              loadingBuilder: (context, child, progress) {
                if (progress == null) return child;
                return const SizedBox(
                  height: 240,
                  child: Center(child: CircularProgressIndicator()),
                );
              },
              // A stored URL can outlive the file it points at, so a broken
              // image must not take the whole tab down.
              errorBuilder: (context, error, stackTrace) => const SizedBox(
                height: 240,
                child: Center(child: Text('Could not load the image.')),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        const Center(
          child: Text(
            'Tap the image to view it full screen.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ),
      ],
    );
  }

  void _openFullScreen(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
          ),
          body: Center(
            child: InteractiveViewer(
              maxScale: 5,
              child: Image.network(survey.imageUrl),
            ),
          ),
        ),
      ),
    );
  }
}

class _MapTab extends StatelessWidget {
  final Survey survey;
  const _MapTab({required this.survey});

  /// Coordinates are stored as numbers by the Flutter form but can arrive as
  /// strings from older records, so parse defensively.
  double? _coord(String key) {
    final value = survey.data[key];
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '');
  }

  @override
  Widget build(BuildContext context) {
    final latitude = _coord('latitude');
    final longitude = _coord('longitude');

    if (latitude == null || longitude == null) {
      final location = survey.data['location']?.toString() ?? '';
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.location_off, size: 48, color: Colors.grey),
              const SizedBox(height: 12),
              const Text(
                'No GPS coordinates were saved for this survey.',
                textAlign: TextAlign.center,
              ),
              if (location.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  location,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.grey),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final point = LatLng(latitude, longitude);

    return Stack(
      children: [
        FlutterMap(
          options: MapOptions(
            initialCenter: point,
            // Close enough to make out individual buildings.
            initialZoom: 17,
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              // OSM's tile policy requires a real identifier per app.
              userAgentPackageName: 'com.arrow.arrowsurvey',
            ),
            MarkerLayer(
              markers: [
                Marker(
                  point: point,
                  width: 44,
                  height: 44,
                  // Anchor the tip of the pin on the coordinate rather than
                  // the centre of the icon box.
                  alignment: Alignment.topCenter,
                  child: GestureDetector(
                    onTap: () => _openInMapsApp(context, latitude, longitude),
                    child: const Icon(
                      Icons.location_pin,
                      size: 44,
                      color: Colors.red,
                    ),
                  ),
                ),
              ],
            ),
            // Attribution is a condition of using OSM tiles.
            RichAttributionWidget(
              attributions: [
                TextSourceAttribution(
                  'OpenStreetMap contributors',
                  onTap: () => launchUrl(
                    Uri.parse('https://openstreetmap.org/copyright'),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
              ],
            ),
          ],
        ),
        Positioned(
          left: 16,
          right: 16,
          bottom: 24,
          child: Card(
            child: ListTile(
              leading: const Icon(Icons.directions),
              title: const Text('Open in Maps'),
              subtitle: Text(
                '${latitude.toStringAsFixed(6)}, '
                '${longitude.toStringAsFixed(6)}',
              ),
              onTap: () => _openInMapsApp(context, latitude, longitude),
            ),
          ),
        ),
      ],
    );
  }

  /// Hands the coordinates to whatever map app the device has.
  Future<void> _openInMapsApp(
    BuildContext context,
    double latitude,
    double longitude,
  ) async {
    final label = Uri.encodeComponent(
      survey.occupierName.isEmpty
          ? 'Survey ${survey.order}'
          : survey.occupierName,
    );

    // geo: is the Android intent that lets the user pick among installed map
    // apps; the https URL is the fallback for iOS and for devices with no
    // handler for the geo scheme.
    final candidates = <Uri>[
      Uri.parse('geo:$latitude,$longitude?q=$latitude,$longitude($label)'),
      Uri.parse(
        'https://www.google.com/maps/search/?api=1&query=$latitude,$longitude',
      ),
    ];

    for (final uri in candidates) {
      try {
        if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
      } catch (_) {
        // Try the next candidate rather than surfacing a scheme error.
      }
    }

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No map app is available on this device.'),
        ),
      );
    }
  }
}
