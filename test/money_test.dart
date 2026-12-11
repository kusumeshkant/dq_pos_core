// Port of de_backend tests/money.test.js, plus formatInr.
import 'dart:math';

import 'package:dq_pos_core/money.dart';
import 'package:test/test.dart';

void main() {
  group('toPaise', () {
    final ok = <(Object, int)>[
      ('999', 99900),
      ('999.5', 99950),
      ('0.29', 29),
      ('0.01', 1),
      ('.5', 50),
      ('12.', 1200),
      ('1.005', 101),
      ('1.004', 100),
      ('-12.34', -1234),
      (' 7.10 ', 710),
      ('-0', 0),
      (0.29, 29),
      (1.1, 110),
      (2379.15, 237915),
      (999, 99900),
      (-0.5, -50),
    ];
    for (final (input, paise) in ok) {
      test('$input → $paise', () => expect(toPaise(input), paise));
    }
    test('-0 gives 0, not -0', () => expect(toPaise('-0').isNegative, isFalse));

    final bad = <Object?>[
      'abc',
      '',
      '.',
      '1.2.3',
      double.nan,
      double.infinity,
      null,
      <String, int>{},
      '99999999999999999999',
    ];
    for (final input in bad) {
      test('rejects $input', () => expect(() => toPaise(input), throwsA(isA<MoneyError>())));
    }
  });

  group('fromPaise / formatPaise', () {
    test('fromPaise', () {
      expect(fromPaise(95143), 951.43);
      expect(() => fromPaise(1.5), throwsA(isA<MoneyError>()));
    });
    for (final (paise, text) in [(95143, '951.43'), (5, '0.05'), (0, '0.00'), (-49, '-0.49'), (-12345, '-123.45')]) {
      test('$paise → $text', () => expect(formatPaise(paise), text));
    }
  });

  group('formatInr (Indian grouping)', () {
    final cases = <(int, String)>[
      (0, '₹0.00'),
      (5, '₹0.05'),
      (99900, '₹999.00'),
      (100000, '₹1,000.00'),
      (12345600, '₹1,23,456.00'),
      (1234567890, '₹1,23,45,678.90'),
      (10000000000, '₹10,00,00,000.00'),
      (-4900, '-₹49.00'),
      (-12345678, '-₹1,23,456.78'),
    ];
    for (final (paise, text) in cases) {
      test('$paise → $text', () => expect(formatInr(paise), text));
    }
    test('without the symbol', () => expect(formatInr(12345600, symbol: false), '1,23,456.00'));
    test('rejects non-integers', () => expect(() => formatInr(1.5), throwsA(isA<MoneyError>())));
  });

  group('divRoundHalfUp', () {
    final cases = <(int, int, int)>[
      (99900 * 100, 105, 95143), // T1 taxable
      (5, 2, 3), (4, 2, 2), (7, 2, 4), (1, 3, 0), (2, 3, 1),
      (-5, 2, -3), (5, -2, -3), (-5, -2, 3), (0, 7, 0),
    ];
    for (final (n, d, q) in cases) {
      test('$n / $d → $q', () => expect(divRoundHalfUp(n, d), q));
    }
    test('BigInt arguments and huge products', () {
      expect(divRoundHalfUp(BigInt.from(10).pow(18) + BigInt.one, BigInt.from(10).pow(9)), 1000000000);
    });
    test('rejects zero divisor, non-integers, and results beyond 2^53', () {
      expect(
        () => divRoundHalfUp(1, 0),
        throwsA(isA<MoneyError>().having((e) => e.message, 'message', 'division by zero')),
      );
      expect(() => divRoundHalfUp(1.5, 2), throwsA(isA<MoneyError>()));
      expect(() => divRoundHalfUp(BigInt.from(10).pow(20), 1), throwsA(isA<MoneyError>()));
    });
  });

  group('allocateProportionally', () {
    test('04 T5: 10000 over 100000/50000/100 → 6662/3331/7', () {
      expect(allocateProportionally(10000, [100000, 50000, 100]), [6662, 3331, 7]);
    });
    test('ties go to the earlier index', () {
      expect(allocateProportionally(1, [1, 1, 1]), [1, 0, 0]);
      expect(allocateProportionally(2, [1, 1, 1]), [1, 1, 0]);
    });
    test('zero weights get zero; all-zero weights with zero total', () {
      expect(allocateProportionally(100, [0, 50, 0, 50]), [0, 50, 0, 50]);
      expect(allocateProportionally(0, [0, 0]), [0, 0]);
      expect(allocateProportionally(0, []), <int>[]);
    });
    test('exact for values whose product exceeds 2^53', () {
      final shares = allocateProportionally(9000000000000000, [3000000000000000, 3000000000000000, 3000000000000001]);
      expect(shares.fold<int>(0, (a, b) => a + b), 9000000000000000);
    });
    test('random allocations always sum to the total and never go negative', () {
      final r = Random(7);
      for (var i = 0; i < 2000; i++) {
        final weights = List<int>.generate(1 + r.nextInt(10), (_) => r.nextInt(1000001));
        final sum = weights.fold<int>(0, (a, b) => a + b);
        final total = sum == 0 ? 0 : r.nextInt(sum + 1);
        final shares = allocateProportionally(total, weights);
        expect(shares.fold<int>(0, (a, b) => a + b), total);
        for (var k = 0; k < shares.length; k++) {
          expect(shares[k], greaterThanOrEqualTo(0));
          if (sum > 0) expect((shares[k] - total * weights[k] / sum).abs(), lessThan(1));
        }
      }
    });
    final bad = <(String, Object?, List<Object?>)>[
      ('negative total', -1, [1]),
      ('fractional total', 1.5, [1]),
      ('negative weight', 1, [1, -1]),
      ('non-integer weight', 1, ['x']),
      ('non-zero over no weights', 1, []),
      ('non-zero over zero weights', 1, [0, 0]),
    ];
    for (final (name, total, weights) in bad) {
      test('rejects $name', () => expect(() => allocateProportionally(total, weights), throwsA(isA<MoneyError>())));
    }
  });

  group('roundToRupee', () {
    for (final (p, r) in [
      (123449, 123400),
      (123450, 123500),
      (123400, 123400),
      (49, 0),
      (50, 100),
      (0, 0),
      (-149, -100),
      (-150, -200),
    ]) {
      test('$p → $r', () => expect(roundToRupee(p), r));
    }
  });

  group('percentToBasisPoints', () {
    for (final (p, bp) in <(num, int)>[
      (5, 500),
      (18, 1800),
      (0.25, 25),
      (12.5, 1250),
      (33.33, 3333),
      (0, 0),
      (0.29, 29),
    ]) {
      test('$p → $bp', () => expect(percentToBasisPoints(p), bp));
    }
    for (final p in <Object?>[-1, 0.125, double.nan, '5', double.infinity, null]) {
      test('rejects $p', () => expect(() => percentToBasisPoints(p), throwsA(isA<MoneyError>())));
    }
  });

  group('assertInt / assertNonNegInt / asSafeInt', () {
    test('pass-through and errors', () {
      expect(assertInt(-3), -3);
      expect(assertNonNegInt(0), 0);
      expect(() => assertInt(9007199254740992), throwsA(isA<MoneyError>()));
      expect(
        () => assertNonNegInt(-1, 'x'),
        throwsA(isA<MoneyError>().having((e) => e.message, 'message', 'x must not be negative, got -1')),
      );
    });
    test('whole doubles count as integers, as in JS', () {
      expect(asSafeInt(5.0), 5);
      expect(asSafeInt(5.5), isNull);
      expect(asSafeInt('5'), isNull);
      expect(isSafeInt(maxSafeInt), isTrue);
      expect(isSafeInt(-maxSafeInt), isTrue);
    });
    test('MoneyError has a code', () => expect(MoneyError('m').code, 'INVALID_AMOUNT'));
  });
}
