import 'package:flutter/material.dart';
import '../../themes/app_colors.dart';
import '../../utils/responsive_utils.dart';
import '../floating_capsule_bottom_bar.dart';

/// Static lightweight placeholder grid shown while the first file listing loads.
///
/// Uses the same responsive grid geometry as the real gallery so the layout
/// does not jump when files arrive. No per-tile spinners or continuous
/// animations keep this cheap to build and paint.
class GalleryGridSkeleton extends StatelessWidget {
  const GalleryGridSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final bottomPadding = MediaQuery.of(context).padding.bottom +
        FloatingCapsuleBottomBar.bottomFootprintFor(context) +
        24;
    return Semantics(
      label: 'Loading files',
      liveRegion: true,
      child: ExcludeSemantics(
        child: GridView.builder(
          padding: EdgeInsets.fromLTRB(8, 8, 8, bottomPadding),
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: ResponsiveGridDelegate.responsive(
            context,
            compact: 3,
            medium: 4,
            expanded: 6,
            crossAxisSpacing: 4,
            mainAxisSpacing: 4,
            childAspectRatio: 1,
          ),
          itemCount: 24,
          itemBuilder: (context, index) => DecoratedBox(
            decoration: BoxDecoration(
              color: context.surfaceColor,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: context.borderColor.withValues(alpha: 0.55),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
