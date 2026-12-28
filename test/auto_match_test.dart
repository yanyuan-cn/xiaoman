import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoman/core/auto_match.dart';
import 'package:xiaoman/data/models.dart';

Account _acc(int id, String name, {String? note}) => Account(
      id: id,
      name: name,
      type: '储蓄卡',
      initialBalance: 0,
      note: note,
    );

void main() {
  final List<Account> accounts = <Account>[
    _acc(1, '支付宝', note: '私房钱'),
    _acc(2, '微信'),
    _acc(3, '招商银行', note: '6264 · 工资卡'),
    _acc(4, '工商银行'),
    _acc(5, '余额宝'),
  ];

  test('卡号后四位优先匹配', () {
    expect(
      matchAccountIdForAuto(
        accounts,
        paymentMethod: '招商银行储蓄卡(6264)',
        source: '支付宝',
      ),
      3,
    );
  });

  test('银行名匹配', () {
    expect(
      matchAccountIdForAuto(accounts, paymentMethod: '工商银行储蓄卡'),
      4,
    );
  });

  test('余额宝优先于支付宝', () {
    expect(
      matchAccountIdForAuto(
        accounts,
        paymentMethod: '余额宝',
        source: '支付宝',
      ),
      5,
    );
  });

  test('花呗没有独立账户时退回支付宝', () {
    expect(
      matchAccountIdForAuto(
        accounts,
        paymentMethod: '花呗',
        source: '支付宝',
      ),
      1,
    );
  });

  test('微信零钱退回微信', () {
    expect(
      matchAccountIdForAuto(
        accounts,
        paymentMethod: '零钱',
        source: '微信',
      ),
      2,
    );
  });

  test('来源兜底', () {
    expect(matchAccountIdForAuto(accounts, source: '支付宝'), 1);
    expect(matchAccountIdForAuto(accounts, source: '微信'), 2);
  });

  test('支付宝小荷包括号备注匹配账户', () {
    expect(
      matchAccountIdForAuto(
        accounts,
        paymentMethod: '支付宝小荷包(😘私房钱)',
        source: '支付宝',
      ),
      1,
    );
  });

  test('匹配不到时返回 null', () {
    expect(matchAccountIdForAuto(accounts), isNull);
    expect(matchAccountIdForAuto(const <Account>[], paymentMethod: '招商银行'), isNull);
  });
}
