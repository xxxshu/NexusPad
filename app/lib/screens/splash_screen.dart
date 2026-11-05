import 'dart:math' as math;

import 'package:flutter/material.dart';

const _splashDuration = Duration(milliseconds: 1900);
const _reducedMotionDuration = Duration(milliseconds: 450);

class NexusPadSplash extends StatefulWidget {
  const NexusPadSplash({required this.child, super.key});

  final Widget child;

  @override
  State<NexusPadSplash> createState() => _NexusPadSplashState();
}

class _NexusPadSplashState extends State<NexusPadSplash>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _showSplash = true;
  bool _started = false;
  bool _reduceMotion = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() => _showSplash = false);
        }
      });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    _controller.duration = _reduceMotion
        ? _reducedMotionDuration
        : _splashDuration;
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(excluding: _showSplash, child: widget.child),
        if (_showSplash)
          Positioned.fill(
            key: const ValueKey<String>('nexuspad-splash'),
            child: AbsorbPointer(
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, _) {
                  final timeline = _controller.value;
                  final lookBack = _reduceMotion ? 0.0 : _lookBackAt(timeline);
                  final blink = _reduceMotion ? 0.0 : _blinkAt(timeline);
                  final opacity = _fadeAt(timeline);

                  return Opacity(
                    opacity: opacity,
                    child: ColoredBox(
                      color: const Color(0xFFEEF4FD),
                      child: Center(
                        child: SizedBox.square(
                          dimension: math.min(
                            MediaQuery.sizeOf(context).shortestSide * 0.46,
                            190,
                          ),
                          child: CustomPaint(
                            painter: _NexusPadLogoPainter(
                              lookBack: lookBack,
                              blink: blink,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }

  double _lookBackAt(double t) {
    if (t < 0.12) return 0;
    if (t < 0.28) {
      return Curves.easeOutCubic.transform((t - 0.12) / 0.16);
    }
    if (t < 0.62) return 1;
    if (t < 0.84) {
      return 1 - Curves.easeInOutCubic.transform((t - 0.62) / 0.22);
    }
    return 0;
  }

  double _blinkAt(double t) {
    if (t < 0.39 || t >= 0.57) return 0;
    if (t < 0.47) {
      return Curves.easeInCubic.transform((t - 0.39) / 0.08);
    }
    if (t < 0.50) return 1;
    return 1 - Curves.easeOutCubic.transform((t - 0.50) / 0.07);
  }

  double _fadeAt(double t) {
    final fadeStart = _reduceMotion ? 0.55 : 0.86;
    if (t <= fadeStart) return 1;
    return 1 - Curves.easeInOut.transform((t - fadeStart) / (1 - fadeStart));
  }
}

class _NexusPadLogoPainter extends CustomPainter {
  const _NexusPadLogoPainter({required this.lookBack, required this.blink});

  final double lookBack;
  final double blink;

  static const _navy = Color(0xFF003472);
  static const _yellow = Color(0xFFFFEA7C);
  static const _ink = Color(0xFF0D1117);

  @override
  void paint(Canvas canvas, Size size) {
    const viewWidth = 236.0;
    const viewHeight = 216.0;
    final scale = math.min(size.width / viewWidth, size.height / viewHeight);
    canvas.translate(
      (size.width - viewWidth * scale) / 2,
      (size.height - viewHeight * scale) / 2,
    );
    canvas.scale(scale);
    canvas.translate(20, 10);

    _withRotation(canvas, 14, const Offset(150, 50), () {
      canvas.drawPath(_backBlock(), Paint()..color = _navy);
    });
    _withRotation(canvas, -22, const Offset(150, 156), () {
      canvas.drawPath(_accentBlock(), Paint()..color = _yellow);
    });
    _withRotation(canvas, -9, const Offset(73, 94), () {
      final eye = _eyeShape();
      canvas.drawPath(_mainBlock(), Paint()..color = _ink);
      canvas.drawPath(eye, Paint()..color = Colors.white);

      canvas.save();
      canvas.clipPath(eye);
      canvas.translate(-16 * lookBack, 2 * lookBack);
      canvas.drawPath(_pupil(), Paint()..color = _ink);
      canvas.drawOval(
        Rect.fromCenter(center: const Offset(90, 69), width: 24, height: 22),
        Paint()..color = Colors.white,
      );
      canvas.restore();

      canvas.drawPath(_upperLid(), Paint()..color = _ink);
      if (blink > 0) {
        canvas.save();
        canvas.clipPath(eye);
        final lidPaint = Paint()..color = _ink;
        canvas.drawRect(Rect.fromLTRB(20, 52, 132, 54 + 35 * blink), lidPaint);
        canvas.drawRect(
          Rect.fromLTRB(20, 119 - 35 * blink, 132, 121),
          lidPaint,
        );
        canvas.restore();
      }
    });
  }

  void _withRotation(
    Canvas canvas,
    double degrees,
    Offset center,
    VoidCallback draw,
  ) {
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(degrees * math.pi / 180);
    canvas.translate(-center.dx, -center.dy);
    draw();
    canvas.restore();
  }

  Path _backBlock() => Path()
    ..moveTo(114, 28)
    ..cubicTo(137, 19, 171, 21, 190, 33)
    ..cubicTo(193, 48, 191, 70, 186, 78)
    ..cubicTo(162, 85, 132, 83, 115, 73)
    ..cubicTo(112, 59, 112, 45, 114, 28)
    ..close();

  Path _accentBlock() => Path()
    ..moveTo(121, 138)
    ..cubicTo(141, 128, 169, 130, 179, 142)
    ..cubicTo(181, 155, 179, 171, 174, 179)
    ..cubicTo(154, 187, 126, 185, 119, 174)
    ..cubicTo(117, 162, 118, 150, 121, 138)
    ..close();

  Path _mainBlock() => Path()
    ..moveTo(9, 50)
    ..cubicTo(48, 39, 97, 37, 141, 50)
    ..cubicTo(144, 74, 143, 107, 139, 134)
    ..cubicTo(97, 141, 46, 140, 9, 131)
    ..cubicTo(6, 109, 7, 81, 9, 50)
    ..close();

  Path _eyeShape() => Path()
    ..moveTo(24, 92)
    ..cubicTo(48, 60, 100, 54, 126, 79)
    ..cubicTo(106, 115, 48, 118, 24, 92)
    ..close();

  Path _pupil() => Path()
    ..moveTo(68, 84)
    ..cubicTo(84, 60, 112, 57, 126, 79)
    ..cubicTo(114, 105, 86, 109, 68, 84)
    ..close();

  Path _upperLid() => Path()
    ..moveTo(24, 92)
    ..cubicTo(50, 62, 100, 55, 126, 79)
    ..cubicTo(100, 68, 50, 66, 24, 92)
    ..close();

  @override
  bool shouldRepaint(covariant _NexusPadLogoPainter oldDelegate) {
    return oldDelegate.lookBack != lookBack || oldDelegate.blink != blink;
  }
}
