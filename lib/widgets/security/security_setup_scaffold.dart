import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../themes/app_colors.dart';
import 'security_components.dart';

/// Shared layout for security setup and change screens.
class SecuritySetupScaffold extends StatelessWidget {
  const SecuritySetupScaffold({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.children,
    this.footer,
    this.onBack,
    this.showBack = true,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final List<Widget> children;
  final Widget? footer;
  final VoidCallback? onBack;
  final bool showBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: context.backgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        automaticallyImplyLeading: false,
        leading: showBack
            ? IconButton(
                key: const ValueKey('security_back_button'),
                tooltip: 'Back',
                icon: Icon(Icons.arrow_back, color: context.textPrimary),
                onPressed: onBack ?? () => Navigator.of(context).maybePop(),
              )
            : null,
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final minHeight = constraints.maxHeight.isFinite
                ? math.max(0.0, constraints.maxHeight - 32)
                : 0.0;
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: minHeight),
                child: IntrinsicHeight(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 4),
                      Center(child: SecurityHeroIcon(icon: icon)),
                      const SizedBox(height: 22),
                      Semantics(
                        header: true,
                        child: Text(
                          title,
                          key: const ValueKey('security_setup_title'),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontFamily: 'GoogleSansFlex',
                            fontSize: 26,
                            fontWeight: FontWeight.w700,
                            color: context.textPrimary,
                            height: 1.2,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        subtitle,
                        key: const ValueKey('security_setup_subtitle'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontFamily: 'GoogleSansFlex',
                          fontSize: 15,
                          height: 1.4,
                          color: context.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 26),
                      ...children,
                      if (footer != null) ...[
                        const Spacer(),
                        const SizedBox(height: 24),
                        footer!,
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
