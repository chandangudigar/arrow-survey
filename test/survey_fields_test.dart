import 'package:arrow_survey/models/survey_fields.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('nextSurveyId', () {
    test('starts at 1 with no surveys', () {
      expect(nextSurveyId('ARW-', []), 'ARW-1');
    });

    test('takes one more than the highest number, not the count', () {
      expect(nextSurveyId('ARW-', ['ARW-1', 'ARW-7', 'ARW-3']), 'ARW-8');
    });

    test('compares numerically, so 10 beats 9', () {
      expect(nextSurveyId('ARW-', ['ARW-9', 'ARW-10']), 'ARW-11');
    });

    test('continues from plain numbers when a prefix is added later', () {
      // A work order numbered 1..41 before it had a prefix.
      final existing = [for (var i = 1; i <= 41; i++) '$i'];
      expect(nextSurveyId('ARW-', existing), 'ARW-42');
    });

    test('counts every id ending in a number, whatever its prefix', () {
      expect(nextSurveyId('ARW-', ['41', 'ARW-42', 'OLD-12']), 'ARW-43');
    });

    test('ignores ids that do not end in a number', () {
      expect(
        nextSurveyId('ARW-', ['ARW-', 'ARW-2a', 'old one', 'ARW-2']),
        'ARW-3',
      );
    });

    test('numbers plainly when the work order has no prefix', () {
      expect(nextSurveyId('', ['1', '2']), '3');
    });
  });

  group('readMeasurements', () {
    test('reads the stored list of sets', () {
      final sets = readMeasurements({
        'measurements': [
          {'width': '12', 'width_unit': 'feet', 'length': '10', 'height': ''},
          {'width': '3', 'length': '4', 'height': '5', 'height_unit': 'feet'},
        ],
      });
      expect(sets, hasLength(2));
      expect(formatMeasurement(sets[0]), 'W 12 ft × L 10 m');
      expect(formatMeasurement(sets[1]), 'W 3 m × L 4 m × H 5 ft');
    });

    test('reads older single-field records as one set', () {
      final sets = readMeasurements({'width': '6', 'length': '8'});
      expect(sets, hasLength(1));
      expect(formatDimension(sets.single, 'width'), '6 m');
    });

    test('drops empty sets', () {
      expect(
        readMeasurements({
          'measurements': [{}],
        }),
        isEmpty,
      );
      expect(readMeasurements({}), isEmpty);
    });
  });

  group('initialsPrefix', () {
    test('takes the first letter of each word', () {
      expect(initialsPrefix('N WARD GHATKOPAR EAST LAXMIBAUG NALA'), 'NWGELN');
    });

    test('splits on punctuation and skips digits', () {
      expect(initialsPrefix('TATA COMPOUND ANDHERI K/W MUMBAI.'), 'TCAKWM');
      expect(initialsPrefix('ward 2 road'), 'WR');
    });
  });
}
