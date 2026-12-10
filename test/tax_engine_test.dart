// Port of the non-fixture parts of de_backend tests/tax_engine.test.js: rule
// validation, input validation, resolveRule, checkUnitPrice and the 04 §7
// property test (10,000 random carts). Rules are inlined (no file access), so
// this also runs in the browser.
import 'dart:math';

import 'package:dq_pos_core/tax_engine.dart';
import 'package:test/test.dart';

const _rules = <String, Map<String, Object?>>{
  'GST_0': {'code': 'GST_0', 'type': 'fixed', 'ratePercent': 0},
  'GST_5': {'code': 'GST_5', 'type': 'fixed', 'ratePercent': 5},
  'GST_12': {'code': 'GST_12', 'type': 'fixed', 'ratePercent': 12},
  'GST_18': {'code': 'GST_18', 'type': 'fixed', 'ratePercent': 18},
  'GST_28': {'code': 'GST_28', 'type': 'fixed', 'ratePercent': 28},
  'EXEMPT': {'code': 'EXEMPT', 'type': 'exempt'},
  'APPAREL_SLAB_2500': {
    'code': 'APPAREL_SLAB_2500',
    'type': 'slab_by_unit_value',
    'slabs': [
      {'upToPaise': 250000, 'ratePercent': 5},
      {'upToPaise': null, 'ratePercent': 18},
    ],
  },
  'TEST_GST_28_CESS_12': {'code': 'TEST_GST_28_CESS_12', 'type': 'fixed', 'ratePercent': 28, 'cessPercent': 12},
  'TEST_GST_0_25': {'code': 'TEST_GST_0_25', 'type': 'fixed', 'ratePercent': 0.25},
  'TEST_SLAB_3': {
    'code': 'TEST_SLAB_3',
    'type': 'slab_by_unit_value',
    'slabs': [
      {'upToPaise': 100000, 'ratePercent': 5},
      {'upToPaise': 500000, 'ratePercent': 12},
      {'upToPaise': null, 'ratePercent': 18},
    ],
  },
};

Map<String, Object?> regularLine([Map<String, Object?> over = const {}]) => {
  'key': 'A',
  'qty': 1,
  'unitPricePaise': 99900,
  'mrpPaise': 99900,
  'rule': _rules['GST_18'],
  ...over,
};

Map<String, Object?> regularBill([Map<String, Object?> over = const {}]) => {
  'scheme': 'regular',
  'storeStateCode': '29',
  'buyerStateCode': null,
  'roundOff': 'none',
  'lines': [regularLine()],
  ...over,
};

Matcher throwsCode(String code) => throwsA(isA<TaxEngineError>().having((e) => e.code, 'code', code));

void main() {
  group('rule validation', () {
    Map<String, Object?> slabRule(List<Map<String, Object?>> slabs) => {
      'code': 'X',
      'type': 'slab_by_unit_value',
      'slabs': slabs,
    };

    final invalid = <String, Map<String, Object?>>{
      'unknown type': {'code': 'X', 'type': 'weird'},
      'fixed without rate': {'code': 'X', 'type': 'fixed'},
      'negative rate': {'code': 'X', 'type': 'fixed', 'ratePercent': -1},
      'three-decimal rate': {'code': 'X', 'type': 'fixed', 'ratePercent': 0.125},
      'slab rule without slabs': slabRule([]),
      'no open-ended slab': slabRule([
        {'upToPaise': 100, 'ratePercent': 5},
        {'upToPaise': 200, 'ratePercent': 18},
      ]),
      'open-ended lower slab': slabRule([
        {'upToPaise': null, 'ratePercent': 5},
        {'upToPaise': 200, 'ratePercent': 18},
      ]),
      'limits fall as rates rise': slabRule([
        {'upToPaise': 500, 'ratePercent': 5},
        {'upToPaise': 100, 'ratePercent': 12},
        {'upToPaise': null, 'ratePercent': 18},
      ]),
      'fractional slab limit': slabRule([
        {'upToPaise': 100.5, 'ratePercent': 5},
        {'upToPaise': null, 'ratePercent': 18},
      ]),
      'rate given as text': {'code': 'X', 'type': 'fixed', 'ratePercent': '18'},
    };
    invalid.forEach((name, rule) {
      test('$name → TAX_RULE_INVALID', () {
        expect(
          () => computeBillJson(
            regularBill({
              'lines': [
                regularLine({'rule': rule}),
              ],
            }),
          ),
          throwsCode(TaxErrorCode.taxRuleInvalid),
        );
      });
    });

    test('slabs given out of order are sorted by rate', () {
      final rule = slabRule([
        {'upToPaise': null, 'ratePercent': 18},
        {'upToPaise': 250000, 'ratePercent': 5},
      ]);
      final out = computeBillJson(
        regularBill({
          'lines': [
            regularLine({'rule': rule}),
          ],
        }),
      );
      expect(((out['lines'] as List).single as Map)['ratePercent'], 5);
    });

    test('nil rule → 0% and the cess on the rule is ignored', () {
      final l = computeBill(
        BillInput.fromJson(
          regularBill({
            'lines': [
              regularLine({
                'rule': {'code': 'N', 'type': 'nil', 'cessPercent': 12},
              }),
            ],
          }),
        ),
      ).lines.single;
      expect([l.ratePercent, l.cessPercent, l.taxPaise, l.taxablePaise], [0, 0, 0, 99900]);
    });

    test('rule without a code still works (ruleCode null)', () {
      final l = computeBill(
        BillInput.fromJson(
          regularBill({
            'lines': [
              regularLine({
                'rule': {'type': 'fixed', 'ratePercent': 5},
              }),
            ],
          }),
        ),
      ).lines.single;
      expect(l.ruleCode, isNull);
    });

    test('typed TaxRule objects work like JSON rules', () {
      const rule = TaxRule(code: 'GST_5', type: TaxRuleType.fixed, ratePercent: 5);
      final out = computeBill(
        const BillInput(
          scheme: TaxScheme.regular,
          storeStateCode: '29',
          lines: [BillLine(key: 'A', qty: 1, unitPricePaise: 10500, mrpPaise: 10500, rule: rule)],
        ),
      );
      expect(out.lines.single.taxablePaise, 10000);
      expect(out.lines.single.ruleCode, 'GST_5');
    });

    test('TaxRule.fromJson / toJson round trip', () {
      final rule = TaxRule.fromJson({..._rules['APPAREL_SLAB_2500']!, 'effectiveFrom': '2025-09-21T18:30:00.000Z'});
      expect(TaxRule.fromJson(rule.toJson()).toJson(), rule.toJson());
      expect(rule.effectiveFrom, DateTime.utc(2025, 9, 21, 18, 30));
    });
  });

  group('input validation', () {
    final invalid = <String, Map<String, Object?>>{
      'bad scheme': regularBill({'scheme': 'sez'}),
      'no scheme': regularBill({'scheme': null}),
      'no store state': regularBill({'storeStateCode': ''}),
      'store state missing': regularBill({'storeStateCode': null}),
      'bad buyer state': regularBill({'buyerStateCode': 27}),
      'empty buyer state': regularBill({'buyerStateCode': ''}),
      'bad round-off': regularBill({'roundOff': 'up'}),
      'no lines': regularBill({'lines': <Object?>[]}),
      'lines not a list': regularBill({'lines': 'A'}),
      'line without key': regularBill({
        'lines': [
          regularLine({'key': ''}),
        ],
      }),
      'duplicate keys': regularBill({
        'lines': [regularLine(), regularLine()],
      }),
      'negative price': regularBill({
        'lines': [
          regularLine({'unitPricePaise': -1}),
        ],
      }),
      'fractional qty': regularBill({
        'lines': [
          regularLine({'qty': 1.5}),
        ],
      }),
      'negative mrp': regularBill({
        'lines': [
          regularLine({'mrpPaise': -5}),
        ],
      }),
      'negative line discount': regularBill({
        'lines': [
          regularLine({'lineDiscountPaise': -5}),
        ],
      }),
      'amount overflow': regularBill({
        'lines': [
          regularLine({'qty': 1099511627776, 'unitPricePaise': 1048576, 'mrpPaise': null}),
        ],
      }),
      'bad percent': regularBill({
        'billDiscount': {'percent': 'ten'},
      }),
      'negative amount': regularBill({
        'billDiscount': {'amountPaise': -1},
      }),
      'three-decimal percent': regularBill({
        'billDiscount': {'percent': 10.125},
      }),
      'offer without lines': regularBill({
        'offers': [
          {'code': 'O', 'lineKeys': <String>[], 'discountPaise': 1},
        ],
      }),
      'offer null': regularBill({
        'offers': [null],
      }),
      'offer duplicate key': regularBill({
        'offers': [
          {
            'code': 'O',
            'lineKeys': ['A', 'A'],
            'discountPaise': 1,
          },
        ],
      }),
      'offer unknown line': regularBill({
        'offers': [
          {
            'code': 'O',
            'lineKeys': ['Z'],
            'discountPaise': 1,
          },
        ],
      }),
      'offer bad amount': regularBill({
        'offers': [
          {
            'lineKeys': ['A'],
            'discountPaise': 1.5,
          },
        ],
      }),
    };
    invalid.forEach((name, input) {
      test('$name → INVALID_INPUT', () => expect(() => computeBillJson(input), throwsCode(TaxErrorCode.invalidInput)));
    });

    test('typed input is validated the same way', () {
      expect(
        () => computeBill(
          const BillInput(
            scheme: TaxScheme.regular,
            storeStateCode: '29',
            lines: [BillLine(key: 'A', qty: 0, unitPricePaise: 100)],
          ),
        ),
        throwsCode(TaxErrorCode.invalidInput),
      );
      expect(
        () => computeBill(
          const BillInput(
            scheme: TaxScheme.regular,
            storeStateCode: '29',
            lines: [
              BillLine(
                key: 'A',
                qty: 1,
                unitPricePaise: 100,
                rule: TaxRule(code: 'GST_18', type: TaxRuleType.fixed, ratePercent: 18),
              ),
            ],
            offers: [
              BillOffer(lineKeys: ['A'], discountPaise: -1),
            ],
          ),
        ),
        throwsCode(TaxErrorCode.invalidInput),
      );
    });

    test('errors carry the offending line key', () {
      expect(
        () => computeBillJson(
          regularBill({
            'lines': [
              regularLine({'key': 'SKU-9', 'unitPricePaise': 100001, 'mrpPaise': 100000}),
            ],
          }),
        ),
        throwsA(
          isA<TaxEngineError>().having((e) => e.code, 'code', TaxErrorCode.priceAboveMrp).having(
            (e) => e.details,
            'details',
            {'key': 'SKU-9'},
          ),
        ),
      );
    });

    test('the composition inter-state check comes after input validation, as in JS', () {
      expect(
        () => computeBillJson(
          regularBill({
            'scheme': 'composition',
            'buyerStateCode': '27',
            'lines': [
              regularLine({'qty': 0}),
            ],
          }),
        ),
        throwsCode(TaxErrorCode.invalidInput),
      );
    });

    test('defaults: roundOff none, buyer null, no discounts', () {
      final out = computeBillJson({
        'scheme': 'regular',
        'storeStateCode': '29',
        'lines': [regularLine()],
      });
      final totals = out['totals'] as Map;
      expect([totals['roundOffPaise'], totals['discountPaise'], totals['grandTotalPaise']], [0, 0, 99900]);
      expect(out['placeOfSupplyStateCode'], '29');
      expect(out['interState'], false);
    });

    test('empty billDiscount object means no discount', () {
      final out = computeBillJson(regularBill({'billDiscount': <String, Object?>{}}));
      expect((out['totals'] as Map)['billDiscountPaise'], 0);
    });

    test('a non-regular bill ignores the rule (none needed)', () {
      final out = computeBillJson(
        regularBill({
          'scheme': 'unregistered',
          'lines': [
            regularLine({'rule': null}),
          ],
        }),
      );
      expect(out['docType'], 'BOS');
      expect(out['heading'], isNull);
    });
  });

  group('resolveRule', () {
    TaxRule r(String code, String from, String? to, String v) => TaxRule(
      code: code,
      type: TaxRuleType.fixed,
      ratePercent: v == 'old'
          ? 5
          : v == 'new'
          ? 18
          : v == 'newest'
          ? 28
          : 12,
      effectiveFrom: DateTime.parse(from),
      effectiveTo: to == null ? null : DateTime.parse(to),
    );
    final rules = <TaxRule?>[
      r('APPAREL', '2017-06-30T18:30:00Z', '2025-09-21T18:30:00Z', 'old'),
      r('APPAREL', '2025-09-21T18:30:00Z', null, 'new'),
      r('OTHER', '2017-06-30T18:30:00Z', null, 'other'),
      null,
    ];

    test('picks by half-open window', () {
      expect(resolveRule(rules, 'APPAREL', DateTime.parse('2025-09-21T18:29:59.999Z'))!.ratePercent, 5);
      expect(resolveRule(rules, 'APPAREL', DateTime.parse('2025-09-21T18:30:00Z'))!.ratePercent, 18);
      expect(resolveRule(rules, 'APPAREL', DateTime.parse('2026-12-07T10:00:00Z'))!.ratePercent, 18);
    });

    test('latest effectiveFrom wins when windows overlap', () {
      final overlapping = [...rules, r('APPAREL', '2026-01-01T00:00:00Z', null, 'newest')];
      expect(resolveRule(overlapping, 'APPAREL', DateTime.parse('2026-12-07T10:00:00Z'))!.ratePercent, 28);
    });

    test('null before the first rule, for an unknown code, or with no rules', () {
      expect(resolveRule(rules, 'APPAREL', DateTime.parse('2017-01-01T00:00:00Z')), isNull);
      expect(resolveRule(rules, 'NOPE', DateTime.parse('2026-01-01T00:00:00Z')), isNull);
      expect(resolveRule(null, 'APPAREL', DateTime.parse('2026-01-01T00:00:00Z')), isNull);
    });

    test('a rule without effectiveFrom is never picked', () {
      expect(resolveRule([const TaxRule(code: 'X', type: 'fixed', ratePercent: 5)], 'X', DateTime.now()), isNull);
    });
  });

  group('checkUnitPrice (product upload / edit)', () {
    final apparel = TaxRule.fromJson(_rules['APPAREL_SLAB_2500']!);
    final cases = <(int, num, List<String>)>[
      (99900, 5, []),
      (262000, 5, ['NEAR_SLAB_BOUNDARY']),
      (262501, 18, ['DEAD_BAND']),
      (295000, 18, ['DEAD_BAND']),
      (295001, 18, []),
    ];
    for (final (price, rate, warnings) in cases) {
      test('$price → $rate% $warnings', () {
        expect(checkUnitPrice(apparel, price).toJson(), {'ratePercent': rate, 'warnings': warnings});
      });
    }

    test('fixed rule and bad input', () {
      expect(checkUnitPrice(TaxRule.fromJson(_rules['GST_18']!), 100).toJson(), {
        'ratePercent': 18,
        'warnings': <String>[],
      });
      expect(() => checkUnitPrice(apparel, -1), throwsCode(TaxErrorCode.invalidInput));
      expect(() => checkUnitPrice(null, 100), throwsCode(TaxErrorCode.productTaxMissing));
    });
  });

  group('property test: 10,000 random carts (04 §7)', () {
    test('Σ lineTotal + roundOff = grand; taxable + tax = lineTotal; split adds up; never above MRP', () {
      final rand = Random(20261207);
      int between(int lo, int hi) => lo + rand.nextInt(hi - lo + 1);
      T pick<T>(List<T> xs) => xs[rand.nextInt(xs.length)];
      final ruleCodes = _rules.keys.toList();
      final failures = <String>[];

      for (var n = 0; n < 10000; n++) {
        final lines = <BillLine>[];
        for (var k = 0, count = between(1, 8); k < count; k++) {
          final unit = pick([between(0, 1000), between(0, 600000), between(240000, 320000), between(0, 50000000)]);
          final qty = between(1, 12);
          lines.add(
            BillLine(
              key: 'K$k',
              qty: qty,
              unitPricePaise: unit,
              mrpPaise: unit + between(0, 1000),
              lineDiscountPaise: rand.nextDouble() < 0.3 ? between(0, unit * qty) : 0,
              rule: TaxRule.fromJson(_rules[pick(ruleCodes)]!),
            ),
          );
        }
        int valueOf(BillLine l) => l.qty * l.unitPricePaise - l.lineDiscountPaise;
        final pool = lines.fold<int>(0, (a, l) => a + valueOf(l));
        final offers = <BillOffer>[];
        if (lines.length > 1 && rand.nextDouble() < 0.3) {
          final two = valueOf(lines[0]) + valueOf(lines[1]);
          offers.add(BillOffer(code: 'O', lineKeys: const ['K0', 'K1'], discountPaise: between(0, two)));
        }
        final afterOffers = pool - (offers.isEmpty ? 0 : offers.single.discountPaise);
        final billDiscount = pick<BillDiscount?>([
          null,
          BillDiscount(percent: between(0, 10000) / 100),
          BillDiscount(amountPaise: between(0, afterOffers)),
        ]);
        final scheme = pick([
          TaxScheme.regular,
          TaxScheme.regular,
          TaxScheme.regular,
          TaxScheme.composition,
          TaxScheme.unregistered,
        ]);
        var buyer = pick<String?>([null, null, '29', '27']);
        if (scheme == TaxScheme.composition && buyer == '27') buyer = null;

        final out = computeBill(
          BillInput(
            scheme: scheme,
            storeStateCode: '29',
            buyerStateCode: buyer,
            roundOff: pick(RoundOffMode.values),
            lines: lines,
            offers: offers,
            billDiscount: billDiscount,
          ),
        );

        void bad(String why) => failures.add('cart $n: $why');
        final t = out.totals;
        final sumLines = out.lines.fold<int>(0, (a, l) => a + l.lineTotalPaise);
        if (sumLines + t.roundOffPaise != t.grandTotalPaise) bad('grand total');
        if (t.roundOffPaise.abs() > 50) bad('round-off range');
        if (t.grossPaise - t.discountPaise != sumLines) bad('discounts');
        for (final l in out.lines) {
          if (l.taxablePaise + l.taxPaise != l.lineTotalPaise) bad('${l.key} taxable + tax');
          if (l.cgstPaise + l.sgstPaise + l.igstPaise + l.cessPaise != l.taxPaise) bad('${l.key} split');
          if (l.lineTotalPaise > l.mrpPaise! * l.qty) bad('${l.key} above MRP');
          if (l.taxablePaise < 0 || l.taxPaise < 0) bad('${l.key} negative');
          if (out.interState ? l.cgstPaise + l.sgstPaise != 0 : l.igstPaise != 0) bad('${l.key} wrong tax heads');
        }
        final summaryTaxable = out.taxSummary.fold<int>(0, (a, g) => a + g.taxablePaise);
        if (out.docType == 'INV' ? summaryTaxable != t.taxablePaise : t.taxPaise != 0) bad('summary');
      }
      expect(failures, isEmpty);
    });
  });
}
