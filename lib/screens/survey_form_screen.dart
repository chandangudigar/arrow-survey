import 'dart:io';

import 'package:arrow_survey/models/survey_fields.dart';
import 'package:arrow_survey/providers/auth_provider.dart';
import 'package:arrow_survey/providers/workorder_provider.dart';
import 'package:arrow_survey/screens/survey_list_screen.dart';
import 'package:arrow_survey/services/firebase_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

/// Route arguments for [SurveyFormScreen].
///
/// Creating needs the [workorder] the record belongs to; editing needs the
/// [survey] and nothing else, since a record never moves between work orders.
class SurveyFormArgs {
  final Workorder? workorder;
  final Survey? survey;

  const SurveyFormArgs({this.workorder, this.survey});
}

/// Full-screen survey capture and editing, laid out like
/// [SurveyDetailScreen]: the same Details / Documents / Map split, but every
/// tab is editable.
///
/// Pops `true` once a record has been written, so the caller knows to reload.
class SurveyFormScreen extends StatefulWidget {
  static const routeName = '/main/survey/form';
  const SurveyFormScreen({super.key});

  @override
  State<SurveyFormScreen> createState() => _SurveyFormScreenState();
}

class _SurveyFormScreenState extends State<SurveyFormScreen>
    with SingleTickerProviderStateMixin {
  // Owned here rather than via DefaultTabController, because validation needs
  // to switch tabs from outside the widget subtree that would provide it.
  late final TabController _tabController = TabController(
    length: 3,
    vsync: this,
  );
  final FirebaseService _service = FirebaseService();
  final ImagePicker _picker = ImagePicker();
  final MapController _mapController = MapController();

  // Held on the screen's State rather than inside the tabs, so switching tabs
  // never discards half-entered input.
  final _orderController = TextEditingController();
  final _nameController = TextEditingController();
  final _floorController = TextEditingController();
  final _meterController = TextEditingController();
  final _remarksController = TextEditingController();
  final _locationController = TextEditingController();

  /// The measurement sets being entered, in the order they are shown. There
  /// is always at least one.
  final List<_MeasurementEntry> _measurements = [];

  /// True while the next Survey Id is being worked out for a new survey.
  bool _isAssigningId = false;

  String? _occupierType;
  String? _residentialType;
  String? _strongType;

  double? _latitude;
  double? _longitude;
  File? _imageFile;

  bool _isFetchingLocation = false;
  bool _isSaving = false;
  String? _locationError;
  String? _formError;

  Workorder? _workorder;
  Survey? _existing;

  /// URL of the image already on the record. Kept as-is unless the user
  /// picks a replacement, so editing a survey never drops its photo.
  String _existingImageUrl = '';
  bool _removeExistingImage = false;

  bool _isInitialized = false;

  /// Document id for a new survey, fixed when the form opens. A repeated save
  /// (double tap, or a retry after a failed upload) then rewrites the same
  /// record instead of adding a duplicate under a fresh timestamp.
  final String _newSurveyId = DateTime.now().millisecondsSinceEpoch.toString();

  bool get _isEdit => _existing != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_isInitialized) return;
    _isInitialized = true;

    final arg = ModalRoute.of(context)?.settings.arguments;
    if (arg is! SurveyFormArgs) return;

    _workorder = arg.workorder;
    _existing = arg.survey;
    if (_existing != null) _prefill(_existing!);
    if (_measurements.isEmpty) _measurements.add(_MeasurementEntry());
    if (!_isEdit && _workorder != null) _assignSurveyId();
  }

  /// Fills in the next Survey Id for this work order: its prefix followed by
  /// one more than the highest number already used. Returns the id, or null
  /// if the existing surveys could not be read.
  Future<String?> _assignSurveyId() async {
    setState(() => _isAssigningId = true);
    try {
      final existing = await _service.getSurveyIds(_workorder!.id);
      final id = nextSurveyId(_workorder!.surveyPrefix, existing);
      if (mounted) _orderController.text = id;
      return id;
    } catch (_) {
      return null;
    } finally {
      if (mounted) setState(() => _isAssigningId = false);
    }
  }

  /// Copies a stored record into the form controllers.
  void _prefill(Survey survey) {
    String field(String key) => survey.data[key]?.toString() ?? '';

    _orderController.text = field('order');
    _nameController.text = field('occupier_name');
    _floorController.text = field('floor_type');
    _meterController.text = field('elec_meter_number');
    _remarksController.text = field('remarks');
    _locationController.text = field('location');
    _existingImageUrl = survey.imageUrl;

    // Only adopt a stored value if it is still one of the offered options;
    // an unrecognised one would make the dropdown throw on build.
    _occupierType = _optionOrNull(field('occupier_type'), _occupierTypes);
    _residentialType = _optionOrNull(
      field('residential_type'),
      _residentialTypes,
    );
    _strongType = _optionOrNull(field('strong_type'), _strongTypes);

    _measurements.addAll(
      readMeasurements(survey.data).map(_MeasurementEntry.new),
    );

    _latitude = _coordinate(survey.data['latitude']);
    _longitude = _coordinate(survey.data['longitude']);
  }

  static String? _optionOrNull(String value, List<String> options) =>
      options.contains(value) ? value : null;

  /// Coordinates are stored as numbers by this form but can arrive as strings
  /// from older records, so parse defensively.
  static double? _coordinate(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '');
  }

  static const _occupierTypes = ['Owner', 'Tenant'];
  static const _residentialTypes = [
    'Commercial',
    'Semi Commercial',
    'Residential',
    'Religious',
  ];
  static const _strongTypes = ['Metal Sheet', 'Load Boring', 'RCC'];

  static const _unitLabels = {'meters': 'Meters', 'feet': 'Feet'};

  @override
  void dispose() {
    _orderController.dispose();
    _nameController.dispose();
    _floorController.dispose();
    _meterController.dispose();
    _remarksController.dispose();
    _locationController.dispose();
    for (final entry in _measurements) {
      entry.dispose();
    }
    _mapController.dispose();
    _tabController.dispose();
    super.dispose();
  }

  bool get _hasCoordinates => _latitude != null && _longitude != null;

  bool get _hasStoredImage =>
      !_removeExistingImage && _existingImageUrl.isNotEmpty;

  Future<void> _save() async {
    // The save button is swapped for a spinner, but only on the next frame;
    // a quick second tap can land before that.
    if (_isSaving) return;

    // Creating needs a parent work order; editing does not.
    if (!_isEdit && _workorder == null) return;

    if (_isAssigningId) return;

    // A new survey's id is assigned while saving, so only an edit can leave
    // it blank.
    if ((_isEdit && _orderController.text.trim().isEmpty) ||
        _nameController.text.trim().isEmpty ||
        _occupierType == null) {
      setState(
        () => _formError =
            'Survey Id, Occupier Name and Occupier Type are required.',
      );
      // The missing fields all live on the first tab, so make sure the user
      // is looking at it when the message appears.
      _tabController.animateTo(0);
      return;
    }

    for (final (index, entry) in _measurements.indexed) {
      for (final (key, label) in measurementDimensions) {
        final text = entry.controllers[key]!.text.trim();
        if (text.isEmpty) continue;
        final value = double.tryParse(text);
        if (value == null || value < 0) {
          setState(
            () => _formError =
                '$label in measurement ${index + 1} must be a number, '
                'e.g. 12 or 12.5.',
          );
          _tabController.animateTo(0);
          return;
        }
      }
    }

    setState(() {
      _isSaving = true;
      _formError = null;
    });

    try {
      final authProvider = Provider.of<AuthProvider>(context, listen: false);

      var imageUrl = _removeExistingImage ? '' : _existingImageUrl;
      if (_imageFile != null) {
        imageUrl = await _service.uploadSurveyImage(
          _imageFile!,
          '${DateTime.now().millisecondsSinceEpoch}.jpg',
        );
      }

      // Someone else may have saved a survey in this work order since the
      // form opened, so take the next free number now rather than reusing
      // the one shown. Offline this falls back to the device's copy.
      if (!_isEdit) {
        final id = await _assignSurveyId();
        if (id == null) {
          throw Exception('could not work out the next Survey Id');
        }
      }

      final measurements = [
        for (final entry in _measurements)
          if (!isEmptyMeasurement(entry.toSet())) entry.toSet(),
      ];
      final first = measurements.firstOrNull ?? _MeasurementEntry.emptySet;

      final data = <String, dynamic>{
        'order': _orderController.text.trim(),
        'occupier_name': _nameController.text.trim(),
        'occupier_type': _occupierType,
        'residential_type': _residentialType,
        'floor_type': _floorController.text.trim(),
        'strong_type': _strongType,
        // Every set, values kept as strings like the web form writes them.
        'measurements': measurements,
        // The first set is also kept in the single fields the web app and
        // older records use, so they still show a measurement.
        for (final (key, _) in measurementDimensions) ...{
          key: first[key],
          unitKey(key): first[unitKey(key)],
        },
        'elec_meter_number': _meterController.text.trim(),
        'remarks': _remarksController.text.trim(),
        // Kept as the display string the web app already reads.
        'location': _locationController.text.trim().isEmpty
            ? null
            : _locationController.text.trim(),
        // Numeric pair, present only for map-picked or GPS locations, so
        // records can be mapped or queried later.
        'latitude': _latitude,
        'longitude': _longitude,
        'image_url': imageUrl,
      };

      if (_isEdit) {
        // work_order and created_user are deliberately absent: an edit must
        // not reassign the record or rewrite who captured it.
        await _service.updateSurvey(_existing!.id, data);
      } else {
        await _service.createSurvey(_newSurveyId, {
          // Same shape work orders use: the uid identifies the account, the
          // name is denormalised so no lookup is needed to display it.
          'created_user': {
            'id': authProvider.user?.uid ?? '',
            'fullname': authProvider.userData?['fullname']?.toString() ?? '',
          },
          'work_order': _workorder!.id,
          ...data,
        });
      }

      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _isSaving = false;
          _formError = _isEdit
              ? 'Could not update the survey: $e'
              : 'Could not save the survey: $e';
        });
      }
    }
  }

  /// Records the coordinate pair. It is stored on the survey but never shown
  /// as a field -- the Map tab is where a coordinate is meant to be read.
  void _setCoordinates(double latitude, double longitude, {bool move = true}) {
    setState(() {
      _latitude = latitude;
      _longitude = longitude;
    });
    if (move) _mapController.move(LatLng(latitude, longitude), 17);
  }

  Future<void> _useCurrentLocation() async {
    setState(() => _isFetchingLocation = true);
    final position = await _getDeviceLocation();
    if (!mounted) return;
    setState(() => _isFetchingLocation = false);
    if (position != null) {
      _setCoordinates(position.latitude, position.longitude);
    }
  }

  /// Returns the device position, or null if location is unavailable. The
  /// reason is surfaced through [_locationError] so the UI can show it.
  Future<Position?> _getDeviceLocation() async {
    _locationError = null;

    if (!await Geolocator.isLocationServiceEnabled()) {
      _locationError = 'Location services are turned off on this device.';
      return null;
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }

    if (permission == LocationPermission.denied) {
      _locationError = 'Location permission denied.';
      return null;
    }
    if (permission == LocationPermission.deniedForever) {
      // Android will not prompt again; only Settings can undo this.
      _locationError =
          'Location permission permanently denied. Enable it in Settings.';
      return null;
    }

    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
    } catch (e) {
      // Times out indoors or with a weak GPS fix.
      _locationError = 'Could not get a location fix: $e';
      return null;
    }
  }

  Future<void> _captureImage(ImageSource source) async {
    final file = await _picker.pickImage(source: source);
    if (file != null && mounted) {
      setState(() {
        _imageFile = File(file.path);
        _removeExistingImage = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_isEdit && _workorder == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Create Survey')),
        body: const Center(child: Text('No workorder selected.')),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(_isEdit ? 'Edit Survey' : 'Create Survey'),
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(text: 'Details', icon: Icon(Icons.list_alt)),
            Tab(text: 'Documents', icon: Icon(Icons.photo_library)),
            Tab(text: 'Map', icon: Icon(Icons.map)),
          ],
        ),
        actions: [
          if (_isSaving)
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
              icon: const Icon(Icons.check),
              tooltip: _isEdit ? 'Save changes' : 'Save survey',
              onPressed: _save,
            ),
        ],
      ),
      body: Column(
        children: [
          if (_formError != null)
            Container(
              width: double.infinity,
              color: Colors.red.shade50,
              padding: const EdgeInsets.all(12),
              child: Text(
                _formError!,
                style: const TextStyle(color: Colors.red),
              ),
            ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildDetailsTab(),
                _buildDocumentsTab(),
                _buildMapTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDetailsTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      // The iPhone number pad has no Done key, so scrolling is how it gets
      // out of the way of the fields below.
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                TextField(
                  controller: _orderController,
                  // A new survey is numbered automatically from the work
                  // order's prefix; an existing one can still be corrected.
                  readOnly: !_isEdit,
                  decoration: InputDecoration(
                    labelText: 'Survey Id',
                    helperText: _isEdit ? null : 'Assigned automatically',
                    suffixIcon: _isAssigningId
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox(
                              height: 16,
                              width: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : null,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _nameController,
                  decoration: const InputDecoration(labelText: 'Occupier Name'),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: _occupierType,
                  decoration: const InputDecoration(labelText: 'Occupier Type'),
                  items: _occupierTypes
                      .map(
                        (value) =>
                            DropdownMenuItem(value: value, child: Text(value)),
                      )
                      .toList(),
                  onChanged: (value) => setState(() => _occupierType = value),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: _residentialType,
                  decoration: const InputDecoration(
                    labelText: 'Residential Type',
                  ),
                  items: _residentialTypes
                      .map(
                        (value) =>
                            DropdownMenuItem(value: value, child: Text(value)),
                      )
                      .toList(),
                  onChanged: (value) =>
                      setState(() => _residentialType = value),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _floorController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Floor Type',
                    // The web form shows the ground floor as a fixed prefix
                    // and stores only the count above it.
                    prefixText: 'G + ',
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: _strongType,
                  decoration: const InputDecoration(labelText: 'Strong Type'),
                  items: _strongTypes
                      .map(
                        (value) =>
                            DropdownMenuItem(value: value, child: Text(value)),
                      )
                      .toList(),
                  onChanged: (value) => setState(() => _strongType = value),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _meterController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Electricity Meter Number',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _remarksController,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Remarks',
                    alignLabelWithHint: true,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        _buildMeasurementsCard(),
      ],
    );
  }

  /// Every measurement set, each with its own width, length and height, and
  /// a button to add another.
  Widget _buildMeasurementsCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Measurements',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final (index, entry) in _measurements.indexed) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Measurement ${index + 1}',
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                  ),
                  if (_measurements.length > 1)
                    IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: 'Remove measurement ${index + 1}',
                      onPressed: () {
                        final removed = _measurements[index];
                        setState(() => _measurements.removeAt(index));
                        // Its fields are still mounted until this frame is
                        // rebuilt, so release the controllers afterwards.
                        WidgetsBinding.instance.addPostFrameCallback(
                          (_) => removed.dispose(),
                        );
                      },
                    ),
                ],
              ),
              for (final (key, label) in measurementDimensions) ...[
                _buildDimensionField(entry, key, label),
                const SizedBox(height: 8),
              ],
              if (index < _measurements.length - 1) const Divider(height: 24),
            ],
            const SizedBox(height: 8),
            OutlinedButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('Add measurement'),
              onPressed: () =>
                  setState(() => _measurements.add(_MeasurementEntry())),
            ),
          ],
        ),
      ),
    );
  }

  /// A numeric input with its unit picker beside it.
  Widget _buildDimensionField(
    _MeasurementEntry entry,
    String key,
    String label,
  ) {
    return Row(
      // Tied to the set, so removing an earlier set cannot hand this row's
      // unit picker state to the set that moves into its place.
      key: ValueKey('${identityHashCode(entry)}-$key'),
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: TextField(
            controller: entry.controllers[key],
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: label),
          ),
        ),
        const SizedBox(width: 12),
        SizedBox(
          width: 120,
          child: DropdownButtonFormField<String>(
            value: entry.units[key],
            decoration: const InputDecoration(labelText: 'Unit'),
            items: measurementUnits
                .map(
                  (unit) => DropdownMenuItem(
                    value: unit,
                    child: Text(_unitLabels[unit]!),
                  ),
                )
                .toList(),
            onChanged: (unit) {
              if (unit != null) setState(() => entry.units[key] = unit);
            },
          ),
        ),
      ],
    );
  }

  Widget _buildDocumentsTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_imageFile != null)
          Card(
            clipBehavior: Clip.antiAlias,
            child: Image.file(_imageFile!, fit: BoxFit.cover),
          )
        else if (_hasStoredImage)
          Card(
            clipBehavior: Clip.antiAlias,
            child: Image.network(
              _existingImageUrl,
              fit: BoxFit.cover,
              // A stored URL can outlive the file it points at, so a broken
              // image must not take the tab down mid-edit.
              errorBuilder: (context, error, stackTrace) => const SizedBox(
                height: 200,
                child: Center(child: Text('Could not load the saved image.')),
              ),
            ),
          )
        else
          const Card(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: Column(
                children: [
                  Icon(
                    Icons.photo_camera_outlined,
                    size: 48,
                    color: Colors.grey,
                  ),
                  SizedBox(height: 12),
                  Text('No image captured yet.'),
                ],
              ),
            ),
          ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                onPressed: () => _captureImage(ImageSource.camera),
                icon: const Icon(Icons.camera_alt),
                label: Text(
                  _imageFile == null && !_hasStoredImage ? 'Capture' : 'Retake',
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _captureImage(ImageSource.gallery),
                icon: const Icon(Icons.photo_library),
                label: const Text('Gallery'),
              ),
            ),
          ],
        ),
        if (_imageFile != null || _hasStoredImage) ...[
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () => setState(() {
              _imageFile = null;
              // Only the reference is dropped; the file itself stays in
              // Storage, since other records could point at it.
              _removeExistingImage = true;
            }),
            icon: const Icon(Icons.delete_outline),
            label: const Text('Remove image'),
          ),
        ],
      ],
    );
  }

  Widget _buildMapTab() {
    // Before a pin is placed the camera sits wide so the user can pan to the
    // right area; picking a location zooms straight in.
    final center = _hasCoordinates
        ? LatLng(_latitude!, _longitude!)
        : const LatLng(20.5937, 78.9629);

    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: center,
            initialZoom: _hasCoordinates ? 17 : 4,
            onTap: (_, point) =>
                _setCoordinates(point.latitude, point.longitude, move: false),
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              // OSM's tile policy requires a real identifier per app.
              userAgentPackageName: 'com.arrow.arrowsurvey',
            ),
            if (_hasCoordinates)
              MarkerLayer(
                markers: [
                  Marker(
                    point: LatLng(_latitude!, _longitude!),
                    width: 44,
                    height: 44,
                    // Anchor the tip of the pin on the coordinate rather than
                    // the centre of the icon box.
                    alignment: Alignment.topCenter,
                    child: const Icon(
                      Icons.location_pin,
                      size: 44,
                      color: Colors.red,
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
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: _locationController,
                    decoration: const InputDecoration(
                      labelText: 'Location',
                      hintText: 'Address or landmark',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _hasCoordinates
                        ? '${_latitude!.toStringAsFixed(6)}, '
                              '${_longitude!.toStringAsFixed(6)}'
                        : 'Tap the map to drop a pin, or use your current '
                              'location.',
                    style: const TextStyle(fontSize: 13),
                  ),
                  if (_locationError != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      _locationError!,
                      style: const TextStyle(color: Colors.red, fontSize: 12),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _isFetchingLocation
                              ? null
                              : _useCurrentLocation,
                          icon: _isFetchingLocation
                              ? const SizedBox(
                                  height: 16,
                                  width: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.my_location),
                          label: Text(
                            _isFetchingLocation
                                ? 'Locating...'
                                : 'Use current location',
                          ),
                        ),
                      ),
                      if (_hasCoordinates) ...[
                        const SizedBox(width: 8),
                        IconButton(
                          tooltip: 'Clear pin',
                          icon: const Icon(Icons.clear),
                          onPressed: () => setState(() {
                            _latitude = null;
                            _longitude = null;
                          }),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The inputs for one measurement set on the form.
class _MeasurementEntry {
  final Map<String, TextEditingController> controllers = {
    for (final (key, _) in measurementDimensions) key: TextEditingController(),
  };
  final Map<String, String> units = {
    for (final (key, _) in measurementDimensions) key: defaultMeasurementUnit,
  };

  _MeasurementEntry([MeasurementSet? set]) {
    if (set == null) return;
    for (final (key, _) in measurementDimensions) {
      controllers[key]!.text = set[key] ?? '';
      units[key] = set[unitKey(key)] ?? defaultMeasurementUnit;
    }
  }

  /// A set with no values, in meters.
  static final MeasurementSet emptySet = {
    for (final (key, _) in measurementDimensions) ...{
      key: '',
      unitKey(key): defaultMeasurementUnit,
    },
  };

  MeasurementSet toSet() => {
    for (final (key, _) in measurementDimensions) ...{
      key: controllers[key]!.text.trim(),
      unitKey(key): units[key]!,
    },
  };

  void dispose() {
    for (final controller in controllers.values) {
      controller.dispose();
    }
  }
}
