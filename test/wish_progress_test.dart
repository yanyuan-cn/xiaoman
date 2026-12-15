import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoman/core/wish_progress.dart';

void main() {
  test('剩 19 天的进度条比剩 34 天的长', () {
    final double near = wishProgressFraction(19);
    final double far = wishProgressFraction(34);
    expect(near, greaterThan(far));
    expect(near, closeTo((60 - 19) / 60, 1e-9));
    expect(far, closeTo((60 - 34) / 60, 1e-9));
  });

  test('到期/过期是满格，60 天以外也有最小可见长度', () {
    expect(wishProgressFraction(0), 1);
    expect(wishProgressFraction(-5), 1);
    expect(wishProgressFraction(90), 0.04);
    expect(wishProgressFraction(null), 0);
  });
}
