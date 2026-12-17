// lib/widgets/glass_nav_bar.dart

import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

/// Нижняя панель в стиле Liquid Glass (iOS 26):
///  • стекло: размытие + повышенная насыщенность фона
///  • блик сверху и светлый контур по краю (specular rim)
///  • «капля» выбранной вкладки: при переключении растягивается
///    и перетекает на новое место, как жидкость
///
/// Иконки и нажатия остаются вашими: передайте их в [items].
/// Каждый элемент занимает одну равную ячейку.
class GlassNavBar extends StatefulWidget {
  final int selectedIndex;
  final bool isDark;
  final List<Widget> items;
  final double height;

  const GlassNavBar({
    super.key,
    required this.selectedIndex,
    required this.isDark,
    required this.items,
    this.height = 64,
  });

  @override
  State<GlassNavBar> createState() => _GlassNavBarState();
}

class _GlassNavBarState extends State<GlassNavBar>
    with SingleTickerProviderStateMixin {
  // ---- Настройки внешнего вида (меняйте под себя) ----
  static const double _radius = 30;      // скругление панели
  static const double _pillWidth = 56;   // ширина капли в покое
  static const double _pillHeight = 48;  // высота капли в покое
  static const double _blurSigma = 28;   // сила размытия
  static const Duration _moveDuration = Duration(milliseconds: 520);

  // Насыщенность фона x1.7 (даёт «живые» цвета за стеклом)
  static const List<double> _saturation = [
    1.5509, -0.5005, -0.0504, 0, 0,
    -0.1491, 1.1995, -0.0504, 0, 0,
    -0.1491, -0.5005, 1.6496, 0, 0,
    0, 0, 0, 1, 0,
  ];

  late final AnimationController _move = AnimationController(
    vsync: this,
    duration: _moveDuration,
    value: 1.0, // в покое
  );

  // Края капли в «единицах ячеек» (не зависят от ширины экрана)
  late double _fromL = widget.selectedIndex.toDouble();
  late double _fromR = widget.selectedIndex.toDouble();
  late int _to = widget.selectedIndex;

  @override
  void didUpdateWidget(covariant GlassNavBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex) {
      // Начинаем с текущего положения капли (даже если прошлая анимация не закончилась)
      final cur = _edges(_move.value);
      _fromL = cur[0];
      _fromR = cur[1];
      _to = widget.selectedIndex;
      _move.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _move.dispose();
    super.dispose();
  }

  double _lerp(double a, double b, double t) => a + (b - a) * t;

  /// Левый и правый край капли (в ячейках) в момент t.
  /// Передний край бежит быстро, задний отстаёт, и капля растягивается.
  List<double> _edges(double t) {
    final target = _to.toDouble();
    final movingRight = target > (_fromL + _fromR) / 2;

    final lead = Curves.easeOutCubic.transform(t);
    final trail =
        Curves.easeInOutCubic.transform(((t - 0.14) / 0.86).clamp(0.0, 1.0));

    final l = _lerp(_fromL, target, movingRight ? trail : lead);
    final r = _lerp(_fromR, target, movingRight ? lead : trail);
    return [l, r];
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // 1. Стекло (статичное, не перестраивается во время анимации капли)
          Positioned.fill(child: _buildGlass()),

          // 2. Капля выбранной вкладки
          Positioned.fill(
            child: IgnorePointer(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final slot = constraints.maxWidth / widget.items.length;
                  return AnimatedBuilder(
                    animation: _move,
                    builder: (context, _) {
                      final e = _edges(_move.value);
                      final stretch = (e[1] - e[0]).clamp(0.0, 3.0);

                      final left = e[0] * slot + slot / 2 - _pillWidth / 2;
                      final right = e[1] * slot + slot / 2 + _pillWidth / 2;
                      // При растяжении капля чуть сплющивается по высоте
                      final h = _pillHeight - math.min(stretch * 2.4, 7.0);

                      return Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Positioned(
                            left: left,
                            width: right - left,
                            top: (widget.height - h) / 2,
                            height: h,
                            child: _buildPill(h),
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
            ),
          ),

          // 3. Иконки (ваши виджеты), каждая в своей ячейке
          Positioned.fill(
            child: Row(
              children: [
                for (final w in widget.items) Expanded(child: w),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------
  // Стеклянная панель
  // ---------------------------------------------------------------
  Widget _buildGlass() {
    final dark = widget.isDark;

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(_radius),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(dark ? 0.35 : 0.14),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(_radius),
        child: BackdropFilter(
          // inner применяется первым (насыщенность), затем размытие
          filter: ui.ImageFilter.compose(
            outer: ui.ImageFilter.blur(sigmaX: _blurSigma, sigmaY: _blurSigma),
            inner: const ColorFilter.matrix(_saturation),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Базовая тонировка
              ColoredBox(
                color: dark
                    ? const Color.fromRGBO(0, 0, 0, 0.30)
                    : const Color.fromRGBO(255, 255, 255, 0.45),
              ),
              // Светлее сверху, темнее снизу (объём стекла)
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: dark
                        ? const [
                            Color.fromRGBO(255, 255, 255, 0.16),
                            Color.fromRGBO(255, 255, 255, 0.04),
                          ]
                        : const [
                            Color.fromRGBO(255, 255, 255, 0.55),
                            Color.fromRGBO(255, 255, 255, 0.12),
                          ],
                  ),
                ),
              ),
              // Верхний блик
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: 26,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.white.withOpacity(dark ? 0.22 : 0.45),
                        Colors.white.withOpacity(0.0),
                      ],
                    ),
                  ),
                ),
              ),
              // Светящийся контур по краю
              CustomPaint(
                painter: _RimPainter(radius: _radius, isDark: dark),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------
  // Капля выбранной вкладки
  // ---------------------------------------------------------------
  Widget _buildPill(double height) {
    final dark = widget.isDark;
    final r = height / 2;

    return CustomPaint(
      foregroundPainter: _RimPainter(radius: r, isDark: dark, strength: 0.9),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(r),
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: dark
                ? const [
                    Color.fromRGBO(255, 255, 255, 0.30),
                    Color.fromRGBO(255, 255, 255, 0.10),
                  ]
                : const [
                    Color.fromRGBO(0, 0, 0, 0.10),
                    Color.fromRGBO(0, 0, 0, 0.04),
                  ],
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(dark ? 0.25 : 0.10),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
      ),
    );
  }
}

/// Тонкий контур с бликом: ярко светится в левом верхнем углу
/// и слабее в правом нижнем, как свет, скользящий по краю стекла.
class _RimPainter extends CustomPainter {
  final double radius;
  final bool isDark;
  final double strength;

  const _RimPainter({
    required this.radius,
    required this.isDark,
    this.strength = 1.0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect =
        RRect.fromRectAndRadius(rect, Radius.circular(radius)).deflate(0.6);

    final colors = isDark
        ? [
            Colors.white.withOpacity(0.85 * strength),
            Colors.white.withOpacity(0.06),
            Colors.white.withOpacity(0.02),
            Colors.white.withOpacity(0.38 * strength),
          ]
        : [
            Colors.white.withOpacity(0.95 * strength),
            Colors.white.withOpacity(0.20),
            Colors.black.withOpacity(0.02),
            Colors.black.withOpacity(0.10 * strength),
          ];

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: colors,
        stops: const [0.0, 0.35, 0.65, 1.0],
      ).createShader(rect);

    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant _RimPainter old) =>
      old.radius != radius || old.isDark != isDark || old.strength != strength;
}