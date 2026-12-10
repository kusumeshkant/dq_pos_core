// Runs every case in fixtures/tax_cases.json (the shared JS/Dart contract,
// byte-identical to de_backend tests/fixtures/tax_cases.json) and compares the
// FULL engine output, as de_backend tests/tax_engine.test.js does.
//
// VM: one test per case, read from disk. The browser run of the same cases is
// fixtures_web_test.dart.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:dq_pos_core/tax_engine.dart';
import 'package:test/test.dart';

import 'support/fixture.dart';

void main() {
  final fixture = jsonDecode(File('fixtures/tax_cases.json').readAsStringSync()) as Fixture;
  final cases = casesOf(fixture);

  group('tax_cases.json fixture', () {
    test('is for this engine version and has the required cases', () {
      expect(fixture['engineVersion'], taxEngineVersion);
      expect(fixture['schemaVersion'], 1);
      final ids = [for (final c in cases) c['id']];
      for (final id in ['T1', 'T2', 'T3', 'T4', 'T4b', 'T4c', 'T4d', 'T5', 'T6', 'T7', 'T8', 'T9', 'T10']) {
        expect(ids, contains(id));
      }
      expect(ids.toSet(), hasLength(ids.length), reason: 'case ids are unique');
      expect(cases.length, greaterThanOrEqualTo(200)); // 04 §4, 17
    });

    test('every expectedError is an engine error code', () {
      for (final c in cases.where((c) => c['expectedError'] != null)) {
        expect(TaxErrorCode.all, contains(c['expectedError']), reason: '${c['id']}');
      }
    });

    for (final c in cases) {
      test('${c['id']}: ${c['title']}', () {
        final input = hydrate(fixture, c);
        if (c['expectedError'] != null) {
          expect(
            () => computeBillJson(input),
            throwsA(isA<TaxEngineError>().having((e) => e.code, 'code', c['expectedError'])),
          );
        } else {
          expect(computeBillJson(input), equals(c['expected']));
        }
      });
    }
  });

  group('spec 04 worked examples, spelled out', () {
    BillResult run(String id) {
      final c = cases.firstWhere((c) => c['id'] == id);
      return computeBill(BillInput.fromJson(hydrate(fixture, c)));
    }

    test('T1: ₹999 shirt → 5%, taxable 951.43, CGST 23.78, SGST 23.79', () {
      final l = run('T1').lines.single;
      expect([l.ratePercent, l.taxablePaise, l.cgstPaise, l.sgstPaise], [5, 95143, 2378, 2379]);
    });

    test('T3: discount moves the line to 5% and warns', () {
      final out = run('T3');
      final l = out.lines.single;
      expect([l.lineTotalPaise, l.ratePercent, l.taxablePaise, l.taxPaise], [237915, 5, 226586, 11329]);
      expect(out.warnings, ['SLAB_CHANGED_BY_DISCOUNT:8900000000035']);
    });

    test('T4b dead band → 18% with DEAD_BAND; T4c → 18% with no warning', () {
      expect(run('T4b').lines.single.ratePercent, 18);
      expect(run('T4b').warnings, ['DEAD_BAND:8900000000059']);
      expect(run('T4c').lines.single.ratePercent, 18);
      expect(run('T4c').warnings, isEmpty);
    });

    test('T4d BOGO: ₹1,500 per piece → 5% on both lines; bill = ₹3,000', () {
      final out = run('T4d');
      expect([for (final l in out.lines) l.ratePercent], [5, 5]);
      expect(out.totals.grandTotalPaise, 300000);
    });

    test('T5: bill-discount shares 6662 / 3331 / 7', () {
      expect([for (final l in run('T5').lines) l.billDiscountSharePaise], [6662, 3331, 7]);
    });

    test('T6: composition → BOS with the Rule 5(1)(g) heading and no tax', () {
      final out = run('T6');
      expect(out.docType, 'BOS');
      expect(out.heading, compositionHeading);
      expect(out.totals.taxPaise, 0);
      expect(out.taxSummary, isEmpty);
    });

    test('T8: round-off −49 → ₹1,234.00', () {
      final t = run('T8').totals;
      expect([t.roundOffPaise, t.grandTotalPaise], [-49, 123400]);
    });

    test('T9: price at MRP → grand total equals MRP', () {
      expect(run('T9').totals.grandTotalPaise, 99900);
    });
  });
}
