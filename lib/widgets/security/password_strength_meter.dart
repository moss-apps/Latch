import 'package:flutter/material.dart';

import '../../services/auth_service.dart';
import '../../themes/app_colors.dart';

/// Live password strength bar with a human-readable label.
class PasswordStrengthMeter extends StatelessWidget {
  const PasswordStrengthMeter({super.key, required this.password});

  final String password;

  @override
  Widget build(BuildContext context) {
    final strength = AuthService.validatePasswordStrength(password);
    final muted =
        context.isDarkMode ? AppColors.darkWarning : AppColors.warning;
    final errorColor =
        context.isDarkMode ? AppColors.darkError : AppColors.error;
    final successColor =
        context.isDarkMode ? AppColors.darkSuccess : AppColors.success;

    int filled;
    Color color;
    String label;

    if (password.isEmpty) {
      filled = 0;
      color = context.textTertiary;
      label = 'Password strength';
    } else {
      switch (strength) {
        case PasswordStrength.tooShort:
          filled = 1;
          color = errorColor;
          label = 'Too short';
        case PasswordStrength.weak:
          filled = 2;
          color = muted;
          label = 'Weak — add length or a mix of letters, numbers, symbols';
        case PasswordStrength.acceptable:
          filled = 4;
          color = successColor;
          label = 'Strong password';
      }
    }

    final semanticLabel =
        password.isEmpty ? 'Password strength' : 'Password strength: $label';
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: semanticLabel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: List.generate(4, (index) {
              return Expanded(
                child: Padding(
                  padding: EdgeInsets.only(
                      left: index == 0 ? 0 : 3, right: index == 3 ? 0 : 3),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    height: 6,
                    decoration: BoxDecoration(
                      color: index < filled ? color : context.borderColor,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 8),
          AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 180),
            style: TextStyle(
              fontFamily: 'GoogleSansFlex',
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: password.isEmpty ? context.textTertiary : color,
            ),
            child: Text(label),
          ),
        ],
      ),
    );
  }
}

/// Requirement checklist row for the password policy.
class PasswordRequirementRow extends StatelessWidget {
  const PasswordRequirementRow({
    super.key,
    required this.met,
    this.label = 'At least 8 characters',
  });

  final bool met;
  final String label;

  @override
  Widget build(BuildContext context) {
    final successColor =
        context.isDarkMode ? AppColors.darkSuccess : AppColors.success;
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: '$label, ${met ? 'met' : 'not met'}',
      child: Row(
        children: [
          Icon(
            met ? Icons.check_circle : Icons.radio_button_unchecked,
            size: 18,
            color: met ? successColor : context.textTertiary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontFamily: 'GoogleSansFlex',
                fontSize: 13.5,
                color: met ? context.textPrimary : context.textSecondary,
                fontWeight: met ? FontWeight.w500 : FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
