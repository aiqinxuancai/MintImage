import 'package:flutter/material.dart';

enum CheckerboardStyle { light, dark }

class CheckerboardBackground extends StatelessWidget {
  const CheckerboardBackground({
    super.key,
    this.style = CheckerboardStyle.light,
    this.tileSize = 12,
    this.child,
  }) : assert(tileSize > 0);

  final CheckerboardStyle style;
  final double tileSize;
  final Widget? child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.infinite,
    painter: _CheckerboardPainter(style, tileSize),
    child: child,
  );
}

class _CheckerboardPainter extends CustomPainter {
  _CheckerboardPainter(this.style, this.tileSize)
    : _base = Paint()
        ..color = style == CheckerboardStyle.light
            ? const Color(0xFFFFFFFF)
            : const Color(0xFF26282C),
      _alternate = Paint()
        ..isAntiAlias = false
        ..color = style == CheckerboardStyle.light
            ? const Color(0xFFEAECEF)
            : const Color(0xFF1B1D20);

  final CheckerboardStyle style;
  final double tileSize;
  final Paint _base;
  final Paint _alternate;
  final _tiles = Path();
  Rect _bounds = Rect.zero;

  @override
  void paint(Canvas canvas, Size size) {
    // Reuse the geometry until the canvas is resized.
    if (_bounds.right != size.width || _bounds.bottom != size.height) {
      _bounds = Offset.zero & size;
      _tiles.reset();
      var odd = false;
      for (double y = 0; y < size.height; y += tileSize) {
        for (double x = odd ? 0 : tileSize; x < size.width; x += 2 * tileSize) {
          _tiles.addRect(
            Rect.fromLTWH(x, y, tileSize, tileSize).intersect(_bounds),
          );
        }
        odd = !odd;
      }
    }
    canvas.drawRect(_bounds, _base);
    canvas.drawPath(_tiles, _alternate);
  }

  @override
  bool shouldRepaint(_CheckerboardPainter oldDelegate) =>
      style != oldDelegate.style || tileSize != oldDelegate.tileSize;
}
