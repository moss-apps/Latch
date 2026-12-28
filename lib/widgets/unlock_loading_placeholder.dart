import 'package:flutter/material.dart';
import '../themes/app_colors.dart';
import 'adaptive_logo.dart';

/// Branded lightweight placeholder shown while unlock settings load.
///
/// Matches the unlock screen's logo/app name/card layout so the transition to
/// the real controls is seamless and never a blank spinner-only screen.
class UnlockLoadingPlaceholder extends StatelessWidget {
  const UnlockLoadingPlaceholder({
    super.key,
    this.label = 'Preparing unlock\u2026',
  });

  final String label;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.backgroundColor,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 88,
                      height: 88,
                      decoration: BoxDecoration(
                        color: context.surfaceColor,
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(color: context.borderColor),
                      ),
                      child: const Padding(
                        padding: EdgeInsets.all(20),
                        child: AdaptiveLogo(size: 48),
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    'Latch',
                    style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w700,
                      color: context.textPrimary,
                      fontFamily: 'GoogleSansFlex',
                      letterSpacing: -0.5,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 15,
                        color: context.textSecondary,
                        fontFamily: 'GoogleSansFlex',
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  const SizedBox(height: 32),
                  ExcludeSemantics(
                    child: Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: context.surfaceColor,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: context.borderColor),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _SkeletonBar(width: 44, height: 14),
                          const SizedBox(height: 8),
                          _SkeletonBar(width: 132, height: 10),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              for (var index = 0; index < 6; index++) ...[
                                if (index > 0) const SizedBox(width: 6),
                                Expanded(
                                  child: Container(
                                    height: 48,
                                    decoration: BoxDecoration(
                                      color: context.backgroundSecondary,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: context.dividerColor,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SkeletonBar extends StatelessWidget {
  const _SkeletonBar({required this.width, required this.height});

  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: context.textTertiary.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(4),
      ),
    );
  }
}
