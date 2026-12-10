/// Document numbers (05 §2.1, 02 DocumentSeries) and the IST date helpers
/// they need.
///
/// Format: `<prefix><docLetter>/<fy>/<seq 6 digits>`, e.g. `C1I/2627/000123`
/// (≤ 16 characters, POS-INV-002). The prefix is the device's series prefix
/// (`C1`) or `W` for scan-and-go; the letter is `I` invoice, `B` bill of
/// supply, `R` credit note; `fy` is the Indian financial year in IST
/// (`2627` = 1 Apr 2026 – 31 Mar 2027). The backend `seriesService.allocate`
/// and an offline PWA (13) must format numbers the same way: through here.
library;

/// India Standard Time is UTC+05:30 all year (no daylight saving).
const Duration istOffset = Duration(hours: 5, minutes: 30);

/// The longest number the GST rules allow (rule 46(b): up to 16 characters).
const int maxDocumentNumberLength = 16;

/// The largest sequence number a series can hold (6 digits).
const int maxSeriesSeq = 999999;

/// Device series prefixes: a capital letter, then up to two capitals or
/// digits (02: `seriesPrefix` match `^[A-Z][A-Z0-9]{0,2}$`).
final RegExp seriesPrefixPattern = RegExp(r'^[A-Z][A-Z0-9]{0,2}$');

/// The series prefix scan-and-go invoices use (POS-INV-004).
const String scanAndGoPrefix = 'W';

/// Document types with a series, as stored (`INV`, `BOS`, `CN`).
enum DocType {
  invoice('INV', 'I'),
  billOfSupply('BOS', 'B'),
  creditNote('CN', 'R');

  const DocType(this.wire, this.letter);

  /// The stored value (`DocumentSeries.docType`, the engine's `docType`).
  final String wire;

  /// The letter in the number.
  final String letter;

  static DocType fromWire(String value) => values.firstWhere(
    (t) => t.wire == value,
    orElse: () => throw ArgumentError.value(value, 'docType', 'must be INV, BOS or CN'),
  );

  static DocType fromLetter(String letter) => values.firstWhere(
    (t) => t.letter == letter,
    orElse: () => throw ArgumentError.value(letter, 'letter', 'must be I, B or R'),
  );
}

/// The IST wall-clock date of an instant.
({int year, int month, int day}) istParts(DateTime instant) {
  final shifted = instant.toUtc().add(istOffset);
  return (year: shifted.year, month: shifted.month, day: shifted.day);
}

String _pad2(int n) => n.toString().padLeft(2, '0');

/// The IST business day of an instant, as `YYYY-MM-DD`.
String istBusinessDay(DateTime instant) {
  final p = istParts(instant);
  return '${p.year.toString().padLeft(4, '0')}-${_pad2(p.month)}-${_pad2(p.day)}';
}

/// The Indian financial year (1 April – 31 March, IST) of an instant, as the
/// 4-character code used in numbers: FY 2026-27 → `"2627"`.
String financialYear(DateTime instant) {
  final p = istParts(instant);
  final start = p.month >= 4 ? p.year : p.year - 1;
  return '${_pad2(start % 100)}${_pad2((start + 1) % 100)}';
}

/// True when [fy] is a valid financial-year code such as `2627`.
bool isFinancialYearCode(String fy) {
  if (!RegExp(r'^\d{4}$').hasMatch(fy)) return false;
  final a = int.parse(fy.substring(0, 2));
  final b = int.parse(fy.substring(2));
  return b == (a + 1) % 100;
}

/// True when [prefix] is a valid series prefix.
bool isSeriesPrefix(String prefix) => seriesPrefixPattern.hasMatch(prefix);

/// A parsed document number.
class DocumentNumber {
  DocumentNumber({required this.prefix, required this.docType, required this.fy, required this.seq}) {
    if (!isSeriesPrefix(prefix)) {
      throw ArgumentError.value(prefix, 'prefix', 'must match ${seriesPrefixPattern.pattern}');
    }
    if (!isFinancialYearCode(fy)) {
      throw ArgumentError.value(fy, 'fy', 'must be a financial-year code such as 2627');
    }
    if (seq < 1 || seq > maxSeriesSeq) {
      throw RangeError.range(seq, 1, maxSeriesSeq, 'seq');
    }
  }

  /// Parses a number such as `C1I/2627/000123`. Throws [FormatException].
  factory DocumentNumber.parse(String text) {
    final n = tryParse(text);
    if (n == null) throw FormatException('not a document number', text);
    return n;
  }

  static final RegExp _pattern = RegExp(r'^([A-Z][A-Z0-9]{0,2})([IBR])/(\d{4})/(\d{6})$');

  /// Parses a number, or returns null if [text] is not one. The prefix and
  /// the letter are told apart because the letter is always the character
  /// before the first `/`.
  static DocumentNumber? tryParse(String text) {
    final m = _pattern.firstMatch(text);
    if (m == null) return null;
    final fy = m.group(3)!;
    final seq = int.parse(m.group(4)!);
    if (!isFinancialYearCode(fy) || seq < 1) return null;
    return DocumentNumber(prefix: m.group(1)!, docType: DocType.fromLetter(m.group(2)!), fy: fy, seq: seq);
  }

  final String prefix;
  final DocType docType;
  final String fy;
  final int seq;

  /// The printed number, e.g. `C1I/2627/000123`.
  String format() => '$prefix${docType.letter}/$fy/${seq.toString().padLeft(6, '0')}';

  @override
  String toString() => format();

  @override
  bool operator ==(Object other) =>
      other is DocumentNumber &&
      other.prefix == prefix &&
      other.docType == docType &&
      other.fy == fy &&
      other.seq == seq;

  @override
  int get hashCode => Object.hash(prefix, docType, fy, seq);
}

/// Formats a document number: `formatDocumentNumber('C1', DocType.invoice,
/// '2627', 123)` → `C1I/2627/000123`. Throws [ArgumentError] for a bad part.
String formatDocumentNumber(String prefix, DocType docType, String fy, int seq) =>
    DocumentNumber(prefix: prefix, docType: docType, fy: fy, seq: seq).format();
