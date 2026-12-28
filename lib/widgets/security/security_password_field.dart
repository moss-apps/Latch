import 'package:flutter/material.dart';

import '../../themes/app_colors.dart';

/// Password input with an independent visibility toggle.
class SecurityPasswordField extends StatefulWidget {
  const SecurityPasswordField({
    super.key,
    required this.controller,
    required this.label,
    this.hintText,
    this.enabled = true,
    this.autofocus = false,
    this.focusNode,
    this.textInputAction = TextInputAction.next,
    this.onChanged,
    this.onSubmitted,
    this.errorText,
    this.autofillHints,
    this.toggleKey,
  });

  final TextEditingController controller;
  final String label;
  final String? hintText;
  final bool enabled;
  final bool autofocus;
  final FocusNode? focusNode;
  final TextInputAction textInputAction;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final String? errorText;
  final Iterable<String>? autofillHints;
  final Key? toggleKey;

  @override
  State<SecurityPasswordField> createState() => _SecurityPasswordFieldState();
}

class _SecurityPasswordFieldState extends State<SecurityPasswordField> {
  bool _obscure = true;

  @override
  Widget build(BuildContext context) {
    final errorColor =
        context.isDarkMode ? AppColors.darkError : AppColors.error;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: context.borderColor),
    );
    final focusedBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: context.accentColor, width: 1.8),
    );
    final errorBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: errorColor, width: 1.4),
    );
    final focusedErrorBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: errorColor, width: 1.8),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExcludeSemantics(
          child: Text(
            widget.label,
            style: TextStyle(
              fontFamily: 'GoogleSansFlex',
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: context.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Semantics(
          label: widget.label,
          child: TextField(
            controller: widget.controller,
            focusNode: widget.focusNode,
            enabled: widget.enabled,
            autofocus: widget.autofocus,
            obscureText: _obscure,
            enableSuggestions: false,
            autocorrect: false,
            keyboardType: TextInputType.visiblePassword,
            textInputAction: widget.textInputAction,
            autofillHints: widget.autofillHints,
            onChanged: widget.onChanged,
            onSubmitted: widget.enabled ? widget.onSubmitted : null,
            style: TextStyle(
              fontFamily: 'GoogleSansFlex',
              fontSize: 16,
              color: context.textPrimary,
            ),
            decoration: InputDecoration(
              hintText: widget.hintText,
              hintStyle: TextStyle(
                fontFamily: 'GoogleSansFlex',
                fontSize: 16,
                color: context.textTertiary,
              ),
              filled: true,
              fillColor: context.backgroundSecondary,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 16,
              ),
              border: border,
              enabledBorder: border,
              disabledBorder: border,
              focusedBorder: focusedBorder,
              errorBorder: errorBorder,
              focusedErrorBorder: focusedErrorBorder,
              errorText: widget.errorText,
              errorStyle: TextStyle(
                fontFamily: 'GoogleSansFlex',
                fontSize: 12.5,
                color: errorColor,
              ),
              suffixIcon: IconButton(
                key: widget.toggleKey,
                tooltip: _obscure ? 'Show password' : 'Hide password',
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 22,
                  color: context.textSecondary,
                ),
                onPressed: widget.enabled
                    ? () => setState(() => _obscure = !_obscure)
                    : null,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
