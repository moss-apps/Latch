import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../themes/app_colors.dart';

/// Dedicated numeric keypad shared by PIN setup and unlock screens.
class PinKeypad extends StatelessWidget {
  const PinKeypad({
    super.key,
    required this.onDigit,
    required this.onBackspace,
    this.enabled = true,
    this.hapticsEnabled = true,
  });

  final ValueChanged<String> onDigit;
  final VoidCallback onBackspace;
  final bool enabled;
  final bool hapticsEnabled;

  @override
  Widget build(BuildContext context) {
    const rows = <List<String?>>[
      ['1', '2', '3'],
      ['4', '5', '6'],
      ['7', '8', '9'],
      [null, '0', 'backspace'],
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var rowIndex = 0; rowIndex < rows.length; rowIndex++) ...[
          if (rowIndex > 0) const SizedBox(height: 6),
          Row(
            children: [
              for (var colIndex = 0; colIndex < 3; colIndex++) ...[
                if (colIndex > 0) const SizedBox(width: 8),
                Expanded(
                  child: _buildKey(context, rows[rowIndex][colIndex]),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildKey(BuildContext context, String? value) {
    if (value == null) {
      return const SizedBox(height: 56);
    }
    final isBackspace = value == 'backspace';
    void handleTap() {
      if (!enabled) return;
      if (hapticsEnabled) {
        if (isBackspace) {
          HapticFeedback.lightImpact();
        } else {
          HapticFeedback.selectionClick();
        }
      }
      if (isBackspace) {
        onBackspace();
      } else {
        onDigit(value);
      }
    }

    return Semantics(
      button: true,
      enabled: enabled,
      label: isBackspace ? 'Delete last digit' : value,
      onTap: enabled ? handleTap : null,
      child: ExcludeSemantics(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey(
              isBackspace ? 'pin_keypad_backspace' : 'pin_keypad_$value',
            ),
            borderRadius: BorderRadius.circular(16),
            onTap: enabled ? handleTap : null,
            child: SizedBox(
              height: 56,
              child: Center(
                child: isBackspace
                    ? Icon(
                        Icons.backspace_outlined,
                        size: 24,
                        color: enabled
                            ? context.textSecondary
                            : context.textTertiary,
                      )
                    : Text(
                        value,
                        style: TextStyle(
                          fontFamily: 'GoogleSansFlex',
                          fontSize: 24,
                          fontWeight: FontWeight.w500,
                          color: enabled
                              ? context.textPrimary
                              : context.textTertiary,
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
