import 'package:dq_pos_core/invoice_number.dart';
import 'package:test/test.dart';

void main() {
  group('financialYear / istBusinessDay (port of de_backend utils/time.js)', () {
    final fy = <(String, String)>[
      ('2026-03-31T18:29:59.999Z', '2526'), // 31 Mar 2026 23:59:59.999 IST
      ('2026-03-31T18:30:00.000Z', '2627'), // 1 Apr 2026 00:00 IST
      ('2026-12-07T10:00:00Z', '2627'),
      ('2027-03-31T18:29:59Z', '2627'),
      ('1999-04-01T00:00:00Z', '9900'),
      ('2099-12-31T00:00:00Z', '9900'),
    ];
    for (final (iso, code) in fy) {
      test('financialYear($iso) = $code', () => expect(financialYear(DateTime.parse(iso)), code));
    }

    final days = <(String, String)>[
      ('2026-12-07T18:29:59.999Z', '2026-12-07'),
      ('2026-12-07T18:30:00.000Z', '2026-12-08'), // IST midnight
      ('2026-12-31T20:00:00Z', '2027-01-01'),
      ('2024-02-28T19:00:00Z', '2024-02-29'),
    ];
    for (final (iso, day) in days) {
      test('istBusinessDay($iso) = $day', () => expect(istBusinessDay(DateTime.parse(iso)), day));
    }

    test('a local DateTime is treated as the instant it is', () {
      final instant = DateTime.parse('2026-03-31T18:30:00Z');
      expect(financialYear(instant.toLocal()), '2627');
    });
  });

  group('document numbers (05 §2.1, 02)', () {
    test('C1I/2627/000123 (15 characters)', () {
      final n = formatDocumentNumber('C1', DocType.invoice, '2627', 123);
      expect(n, 'C1I/2627/000123');
      expect(n.length, 15);
    });

    test('every doc type and the scan-and-go prefix', () {
      expect(formatDocumentNumber(scanAndGoPrefix, DocType.invoice, '2627', 1), 'WI/2627/000001');
      expect(formatDocumentNumber('C2', DocType.billOfSupply, '2627', 42), 'C2B/2627/000042');
      expect(formatDocumentNumber('C12', DocType.creditNote, '2627', 999999), 'C12R/2627/999999');
    });

    test('the longest number fits the 16-character limit', () {
      expect(
        formatDocumentNumber('ZZ9', DocType.invoice, '9900', maxSeriesSeq).length,
        lessThanOrEqualTo(maxDocumentNumberLength),
      );
    });

    test('doc type wire values match the engine and DocumentSeries', () {
      expect(DocType.fromWire('INV'), DocType.invoice);
      expect(DocType.fromWire('BOS'), DocType.billOfSupply);
      expect(DocType.fromWire('CN'), DocType.creditNote);
      expect(() => DocType.fromWire('X'), throwsArgumentError);
    });

    final badParts = <String, void Function()>{
      'lower-case prefix': () => formatDocumentNumber('c1', DocType.invoice, '2627', 1),
      'prefix starting with a digit': () => formatDocumentNumber('1C', DocType.invoice, '2627', 1),
      'prefix too long': () => formatDocumentNumber('C123', DocType.invoice, '2627', 1),
      'empty prefix': () => formatDocumentNumber('', DocType.invoice, '2627', 1),
      'bad fy': () => formatDocumentNumber('C1', DocType.invoice, '2628', 1),
      'fy not digits': () => formatDocumentNumber('C1', DocType.invoice, '26-7', 1),
      'seq 0': () => formatDocumentNumber('C1', DocType.invoice, '2627', 0),
      'seq too big': () => formatDocumentNumber('C1', DocType.invoice, '2627', 1000000),
    };
    badParts.forEach((name, f) => test('rejects $name', () => expect(f, throwsArgumentError)));

    test('parse round-trips and splits prefix from letter', () {
      final n = DocumentNumber.parse('C1I/2627/000123');
      expect([n.prefix, n.docType, n.fy, n.seq], ['C1', DocType.invoice, '2627', 123]);
      expect(n.format(), 'C1I/2627/000123');
      expect(DocumentNumber.parse('WI/2627/000001').prefix, 'W');
      // A prefix may itself end in I, B or R: the letter is the last character before '/'.
      final r = DocumentNumber.parse('BRR/2627/000007');
      expect([r.prefix, r.docType], ['BR', DocType.creditNote]);
      expect(n, DocumentNumber(prefix: 'C1', docType: DocType.invoice, fy: '2627', seq: 123));
    });

    for (final text in [
      '',
      'C1I/2627/123',
      'C1X/2627/000123',
      'c1I/2627/000123',
      'C1I/2628/000123',
      'C1I/2627/000000',
      'C1234I/2627/000001',
      'C1I-2627-000123',
    ]) {
      test('tryParse rejects "$text"', () {
        expect(DocumentNumber.tryParse(text), isNull);
        expect(() => DocumentNumber.parse(text), throwsFormatException);
      });
    }
  });
}
