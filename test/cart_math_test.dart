import 'package:dq_pos_core/dq_pos_core.dart';
import 'package:test/test.dart';

void main() {
  group('lineGrossPaise', () {
    test('qty × price', () => expect(lineGrossPaise(3, 33333), 99999));
    test('rejects bad input and amounts past 2^53', () {
      expect(() => lineGrossPaise(-1, 100), throwsA(isA<MoneyError>()));
      expect(() => lineGrossPaise(1, -100), throwsA(isA<MoneyError>()));
      expect(() => lineGrossPaise(1099511627776, 1048576), throwsA(isA<MoneyError>()));
    });
  });

  group('percentOfPaise', () {
    test('04 T3: 15% of ₹2,799 = ₹419.85', () => expect(percentOfPaise(279900, 15), 41985));
    test('half-up to a paisa', () {
      expect(percentOfPaise(5, 10), 1); // 0.5 → 1
      expect(percentOfPaise(4, 10), 0); // 0.4 → 0
      expect(percentOfPaise(10000, 12.5), 1250);
      expect(percentOfPaise(10000, 0), 0);
      expect(percentOfPaise(10000, 100), 10000);
    });
    test('rejects more than 100%, three decimals, negatives', () {
      expect(() => percentOfPaise(100, 100.01), throwsA(isA<MoneyError>()));
      expect(() => percentOfPaise(100, 0.125), throwsA(isA<MoneyError>()));
      expect(() => percentOfPaise(-1, 5), throwsA(isA<MoneyError>()));
    });

    test('equals the bill discount the engine applies', () {
      const rule = TaxRule(code: 'GST_5', type: TaxRuleType.fixed, ratePercent: 5);
      for (final pct in [0.01, 7.5, 15, 33.33, 99.99]) {
        final out = computeBill(
          BillInput(
            scheme: TaxScheme.regular,
            storeStateCode: '29',
            lines: const [
              BillLine(key: 'A', qty: 3, unitPricePaise: 33333, rule: rule),
              BillLine(key: 'B', qty: 1, unitPricePaise: 12345, rule: rule),
            ],
            billDiscount: BillDiscount(percent: pct),
          ),
        );
        expect(out.totals.billDiscountPaise, percentOfPaise(99999 + 12345, pct), reason: '$pct%');
      }
    });
  });

  group('allocateDiscount', () {
    test('04 T5 by key, in key order', () {
      final shares = allocateDiscount(10000, {'a': 100000, 'b': 50000, 'c': 100});
      expect(shares, {'a': 6662, 'b': 3331, 'c': 7});
      expect(shares.keys.toList(), ['a', 'b', 'c']);
    });
    test('equals the engine\'s offer split', () {
      const rule = TaxRule(code: 'GST_18', type: TaxRuleType.fixed, ratePercent: 18);
      final out = computeBill(
        const BillInput(
          scheme: TaxScheme.regular,
          storeStateCode: '29',
          lines: [
            BillLine(key: 'X', qty: 1, unitPricePaise: 299900, rule: rule),
            BillLine(key: 'Y', qty: 2, unitPricePaise: 149950, rule: rule),
            BillLine(key: 'Z', qty: 1, unitPricePaise: 1, rule: rule),
          ],
          offers: [
            BillOffer(lineKeys: ['X', 'Y', 'Z'], discountPaise: 199933),
          ],
        ),
      );
      expect(allocateDiscount(199933, {'X': 299900, 'Y': 299900, 'Z': 1}), {
        for (final l in out.lines) l.key: l.offerSharePaise,
      });
    });
    test('rejects a discount above the lines\' value', () {
      expect(() => allocateDiscount(101, {'a': 100}), throwsA(isA<MoneyError>()));
    });
    test('empty with zero discount', () => expect(allocateDiscount(0, {}), isEmpty));
  });

  group('changeDuePaise', () {
    test('change', () => expect(changeDuePaise(tenderedPaise: 200000, duePaise: 123400), 76600));
    test('exact', () => expect(changeDuePaise(tenderedPaise: 500, duePaise: 500), 0));
    test('short', () => expect(() => changeDuePaise(tenderedPaise: 100, duePaise: 101), throwsA(isA<MoneyError>())));
  });
}
