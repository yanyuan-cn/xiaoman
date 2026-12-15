import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 开屏动画：墨绿底 + 一枚慢慢亮起的方孔钱 + 「小满」。
///
/// 简约三段：钱先出现并轻轻放大，标题淡入上移，最后一条金线拉开。
/// 结束后由外面的 gate 把这一层拿掉，下面的首页已经加载好。
class XmSplash extends StatefulWidget {
  const XmSplash({super.key, required this.onDone});

  final VoidCallback onDone;

  @override
  State<XmSplash> createState() => _XmSplashState();
}

class _XmSplashState extends State<XmSplash>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  late final Animation<double> _coin = CurvedAnimation(
    parent: _c,
    curve: const Interval(0.0, 0.5, curve: Curves.easeOutCubic),
  );

  late final Animation<double> _title = CurvedAnimation(
    parent: _c,
    curve: const Interval(0.22, 0.68, curve: Curves.easeOutCubic),
  );

  late final Animation<double> _line = CurvedAnimation(
    parent: _c,
    curve: const Interval(0.45, 0.85, curve: Curves.easeOutCubic),
  );

  late final Animation<double> _fadeOut = CurvedAnimation(
    parent: _c,
    curve: const Interval(0.86, 1.0, curve: Curves.easeIn),
  );

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((AnimationStatus s) {
      if (s == AnimationStatus.completed) widget.onDone();
    });
    _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Color bg = Xm.isDark ? Xm.brandD : Xm.brandD;
    return FadeTransition(
      opacity: Tween<double>(begin: 1, end: 0).animate(_fadeOut),
      child: Material(
        color: bg,
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment(-0.5, -1),
              end: Alignment(0.5, 1),
              colors: <Color>[
                Color(0xFF2C6247),
                Color(0xFF1F4C37),
                Color(0xFF16382A),
              ],
              stops: <double>[0, 0.55, 1],
            ),
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                // 方孔钱
                AnimatedBuilder(
                  animation: _coin,
                  builder: (BuildContext _, Widget? __) {
                    final double t = _coin.value;
                    return Opacity(
                      opacity: t.clamp(0.0, 1.0),
                      child: Transform.scale(
                        scale: 0.72 + 0.28 * t,
                        child: SizedBox(
                          width: 96,
                          height: 96,
                          child: CustomPaint(
                            painter: _CoinPainter(
                              color: const Color(0xFFE9CD9B)
                                  .withValues(alpha: 0.92),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 22),
                AnimatedBuilder(
                  animation: _title,
                  builder: (BuildContext _, Widget? __) {
                    final double t = _title.value;
                    return Opacity(
                      opacity: t.clamp(0.0, 1.0),
                      child: Transform.translate(
                        offset: Offset(0, 10 * (1 - t)),
                        child: const Text(
                          '小满',
                          style: TextStyle(
                            color: Color(0xFFF3F7F2),
                            fontSize: 30,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 12,
                          ),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 14),
                AnimatedBuilder(
                  animation: _line,
                  builder: (BuildContext _, Widget? __) {
                    final double t = _line.value;
                    return Column(
                      children: <Widget>[
                        Container(
                          width: 52 * t,
                          height: 1.2,
                          color: const Color(0xFFD9B87E)
                              .withValues(alpha: 0.7),
                        ),
                        const SizedBox(height: 12),
                        Opacity(
                          opacity: t.clamp(0.0, 1.0),
                          child: const Text(
                            '把日子过得刚刚好',
                            style: TextStyle(
                              color: Color(0xB3FFFFFF),
                              fontSize: 12,
                              letterSpacing: 3.5,
                              fontWeight: FontWeight.w300,
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 外圆内方的一枚钱。
class _CoinPainter extends CustomPainter {
  const _CoinPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset c = size.center(Offset.zero);
    final double r = size.shortestSide / 2;
    final Path outer = Path()
      ..addOval(Rect.fromCircle(center: c, radius: r));
    final double half = r * 0.34;
    final Path hole = Path()
      ..addRRect(RRect.fromRectAndRadius(
        Rect.fromCenter(center: c, width: half * 2, height: half * 2),
        Radius.circular(r * 0.08),
      ));
    final Path coin = Path.combine(PathOperation.difference, outer, hole);

    // 柔光
    final Paint glow = Paint()
      ..color = color.withValues(alpha: 0.16)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18);
    canvas.drawPath(coin, glow);

    final Paint fill = Paint()..color = color;
    canvas.drawPath(coin, fill);

    // 外圈细线，让边缘更利落
    final Paint ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.0, r * 0.035)
      ..color = color.withValues(alpha: 0.85);
    canvas.drawCircle(c, r * 0.86, ring);
  }

  @override
  bool shouldRepaint(covariant _CoinPainter oldDelegate) =>
      oldDelegate.color != color;
}
