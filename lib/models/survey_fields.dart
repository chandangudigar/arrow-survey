/// Helpers for the survey fields that more than one screen reads: the
/// measurement sets and the auto-numbered Survey Id.
library;

/// Dimension keys in the order the form asks for them, with their labels.
const measurementDimensions = <(String, String)>[
  ('width', 'Width'),
  ('length', 'Length'),
  ('height', 'Height'),
];

const measurementUnits = ['meters', 'feet'];
const defaultMeasurementUnit = 'meters';

/// Key holding the unit a dimension was entered in, e.g. `width_unit`.
String unitKey(String key) => '${key}_unit';

/// One set of readings: `width`, `width_unit`, `length`, ... as strings.
typedef MeasurementSet = Map<String, String>;

MeasurementSet _setFrom(Map source) => {
  for (final (key, _) in measurementDimensions) ...{
    key: source[key]?.toString().trim() ?? '',
    // Records without a stored unit came from the web form, which only took
    // meters.
    unitKey(key): source[unitKey(key)] == 'feet' ? 'feet' : 'meters',
  },
};

bool isEmptyMeasurement(MeasurementSet set) =>
    measurementDimensions.every((d) => (set[d.$1] ?? '').isEmpty);

/// The measurement sets stored on a survey.
///
/// New records keep a `measurements` list. Older records, and everything the
/// web app writes, only have the top-level width/length/height fields, which
/// are read as a single set. Sets with no values are dropped.
List<MeasurementSet> readMeasurements(Map<String, dynamic> data) {
  final stored = data['measurements'];
  final sets = stored is List
      ? [
          for (final item in stored)
            if (item is Map) _setFrom(item),
        ]
      : [_setFrom(data)];
  return sets.where((set) => !isEmptyMeasurement(set)).toList();
}

/// "12 m", or empty when the dimension has no value.
String formatDimension(MeasurementSet set, String key) {
  final value = set[key] ?? '';
  if (value.isEmpty) return '';
  return '$value ${set[unitKey(key)] == 'feet' ? 'ft' : 'm'}';
}

/// "W 12 m × L 10 m × H 3 m", skipping dimensions with no value.
String formatMeasurement(MeasurementSet set) => [
  for (final (key, label) in measurementDimensions)
    if ((set[key] ?? '').isNotEmpty) '${label[0]} ${formatDimension(set, key)}',
].join(' × ');

/// The number at the end of a Survey Id: 41 for "41", "ARW-41" or
/// "OLD/41". Null when the id does not end in digits.
int? surveyNumber(String surveyId) {
  final match = RegExp(r'(\d+)$').firstMatch(surveyId.trim());
  return match == null ? null : int.tryParse(match.group(1)!);
}

/// The Survey Id the next survey in a work order gets: [prefix] followed by
/// one more than the highest number already used in the work order, starting
/// at 1.
///
/// Every existing id counts, with or without the prefix, so adding a prefix
/// to a work order whose surveys were numbered 1 to 41 continues at
/// "[prefix]42" rather than starting again. Ids that do not end in a number
/// are ignored.
String nextSurveyId(String prefix, Iterable<String> existingIds) {
  var highest = 0;
  for (final id in existingIds) {
    final number = surveyNumber(id);
    if (number != null && number > highest) highest = number;
  }
  return '$prefix${highest + 1}';
}

/// A work order's default Survey Id prefix: the first letter of each word in
/// its name, so "N WARD GHATKOPAR EAST LAXMIBAUG NALA" gives "NWGELN". Digits
/// are skipped, since a prefix ending in a digit would run into the number.
String initialsPrefix(String workOrderName) => [
  for (final word in workOrderName.split(RegExp(r'[^A-Za-z0-9]+')))
    if (word.isNotEmpty && RegExp(r'[A-Za-z]').hasMatch(word[0]))
      word[0].toUpperCase(),
].join();
