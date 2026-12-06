import 'package:flutter_test/flutter_test.dart';
import 'package:my_subs/subscription.dart';

void main() {
  final sub = Subscription(
    id: '1',
    name: 'Video',
    category: Category.video,
    amountYen: 990,
    intervalMonths: 1,
    firstBillingDate: DateTime(2026, 1, 31),
    notifyDaysBefore: 1,
    memo: 'm',
  );

  test('round-trips through JSON', () {
    final back = Subscription.fromJson(sub.toJson());
    expect(back.toJson(), sub.toJson());
    expect(back.firstBillingDate, DateTime(2026, 1, 31));
  });

  test('round-trips updatedAt in UTC', () {
    final s = sub.copyWith(updatedAt: DateTime.utc(2026, 12, 6, 1, 2, 3));
    final back = Subscription.fromJson(s.toJson()).updatedAt;
    expect(back, DateTime.utc(2026, 12, 6, 1, 2, 3));
    expect(back.isUtc, isTrue);
  });

  test('reads legacy json without updatedAt as 1970', () {
    final m = sub.toJson()..remove('updatedAt');
    expect(Subscription.fromJson(m).updatedAt, DateTime.utc(1970));
  });

  test('normalizes an offset updatedAt to UTC', () {
    final m = sub.toJson()..['updatedAt'] = '2026-12-06T09:00:00+09:00';
    expect(Subscription.fromJson(m).updatedAt, DateTime.utc(2026, 12, 6));
  });

  test('rejects non-string updatedAt', () {
    final m = sub.toJson()..['updatedAt'] = 5;
    expect(() => Subscription.fromJson(m), throwsA(isA<TypeError>()));
  });

  test('copyWith without arguments keeps updatedAt', () {
    expect(sub.copyWith().updatedAt, sub.updatedAt);
  });

  test('keeps null notifyDaysBefore', () {
    final s = Subscription.fromJson({
      ...sub.toJson(),
      'notifyDaysBefore': null,
    });
    expect(s.notifyDaysBefore, isNull);
  });

  test('defaults missing memo to empty', () {
    final json = sub.toJson()..remove('memo');
    expect(Subscription.fromJson(json).memo, '');
  });

  test('stores the date without time', () {
    expect(sub.toJson()['firstBillingDate'], '2026-01-31');
  });

  test('throws on unknown category', () {
    expect(
      () => Subscription.fromJson({...sub.toJson(), 'category': 'x'}),
      throwsArgumentError,
    );
  });

  test('rejects values outside the allowed choices', () {
    for (final bad in [
      {'intervalMonths': 0},
      {'intervalMonths': 2},
      {'amountYen': 0},
      {'notifyDaysBefore': 2},
    ]) {
      expect(
        () => Subscription.fromJson({...sub.toJson(), ...bad}),
        throwsFormatException,
        reason: '$bad',
      );
    }
  });

  test('labels', () {
    expect(intervalLabel(1), '毎月');
    expect(intervalLabel(3), '3か月ごと');
    expect(intervalLabel(6), '半年ごと');
    expect(intervalLabel(12), '毎年');
    expect(notifyLabel(null), 'なし');
    expect(notifyLabel(0), '当日');
    expect(notifyLabel(3), '3日前');
    expect(Category.news.label, 'ニュース・書籍');
  });

  test('constructor normalizes updatedAt to UTC', () {
    final s = Subscription(
      id: '1',
      name: 'n',
      category: Category.video,
      amountYen: 1,
      intervalMonths: 1,
      firstBillingDate: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1, 9),
    );
    expect(s.updatedAt.isUtc, isTrue);
  });

  test('accepts every allowed interval', () {
    for (final months in [1, 3, 6, 12]) {
      final m = sub.toJson()..['intervalMonths'] = months;
      expect(Subscription.fromJson(m).intervalMonths, months);
    }
  });
}
