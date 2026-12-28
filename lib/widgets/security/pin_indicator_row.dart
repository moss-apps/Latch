import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../themes/app_colors.dart';

/// Six animated PIN indicators with a gentle shake on error.
class PinIndicatorRow extends StatefulWidget {
  const PinIndicatorRow({
    super.key,
    required this.filledCount,
    this.length = 6,
    this.errorMessage,
  });

  final int filledCount;
  final int length;
  final String? errorMessage;

  @override
  State<PinIndicatorRow> createState() => _PinIndicatorRowState();
}

class _PinIndicatorRowState extends State<PinIndicatorRow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shakeController;

  @override
  void initState() {
    super.initState();
    _shakeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
    if (widget.errorMessage != null && widget.errorMessage!.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _shakeController.forward(from: 0);
      });
    }
  }

  @override
  void didUpdateWidget(covariant PinIndicatorRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.errorMessage != null &&
        widget.errorMessage!.isNotEmpty &&
        widget.errorMessage != oldWidget.errorMessage) {
      _shakeController.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _shakeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = context.accentColor;
    final errorColor =
        context.isDarkMode ? AppColors.darkError : AppColors.error;
    final hasError =
        widget.errorMessage != null && widget.errorMessage!.isNotEmpty;

    return AnimatedBuilder(
      animation: _shakeController,
      builder: (context, child) {
        final t = _shakeController.value;
        final offset = math.sin(t * math.pi * 6) * 6 * (1 - t);
        return Transform.translate(offset: Offset(offset, 0), child: child);
      },
      child: Semantics(
        container: true,
        excludeSemantics: true,
        label: '${widget.filledCount} of ${widget.length} digits entered',
        child: Row(
          children: List.generate(widget.length, (index) {
            final filled = index < widget.filledCount;
            return Expanded(
              child: Padding(
                padding: EdgeInsets.only(
                  left: index == 0 ? 0 : 4,
                  right: index == widget.length - 1 ? 0 : 4,
                ),
                child: AnimatedContainer(
                  key: ValueKey('pin_indicator_$index'),
                  duration: const Duration(milliseconds: 160),
                  curve: Curves.easeOut,
                  height: 52,
                  decoration: BoxDecoration(
                    color: filled
                        ? accent.withValues(alpha: 0.12)
                        : context.backgroundSecondary,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: hasError
                          ? errorColor.withValues(alpha: 0.65)
                          : filled
                              ? accent.withValues(alpha: 0.55)
                              : context.borderColor,
                      width: 1.4,
                    ),
                  ),
                  child: Center(
                    child: AnimatedScale(
                      scale: filled ? 1 : 0,
                      duration: const Duration(milliseconds: 160),
                      curve: Curves.easeOutBack,
                      child: Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          }),
        ),
      ),
    );
  }
}
