import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../themes/app_colors.dart';
import 'security/pin_indicator_row.dart';
import 'security/pin_keypad.dart';

// Custom PIN input widget with numeric keypad.
class PinInputController {
  VoidCallback? _clear;

  void _attach({required VoidCallback clear}) {
    _clear = clear;
  }

  void _detach() {
    _clear = null;
  }

  void clear() {
    _clear?.call();
  }
}

class PinInputWidget extends StatefulWidget {
  final Function(String) onPinComplete;
  final VoidCallback? onPinChanged;
  final String? errorMessage;
  final PinInputController? controller;
  final bool enabled;
  final bool autofillEnabled;
  final bool isLoading;
  final String? loadingLabel;
  final bool showCard;
  final bool showHeader;
  final bool showKeypad;
  final bool focusOnTap;
  final bool hapticsEnabled;

  const PinInputWidget({
    super.key,
    required this.onPinComplete,
    this.onPinChanged,
    this.errorMessage,
    this.controller,
    this.enabled = true,
    this.autofillEnabled = false,
    this.isLoading = false,
    this.loadingLabel,
    this.showCard = true,
    this.showHeader = true,
    this.showKeypad = true,
    this.focusOnTap = true,
    this.hapticsEnabled = true,
  });

  @override
  State<PinInputWidget> createState() => _PinInputWidgetState();
}

class _PinInputWidgetState extends State<PinInputWidget> {
  String _lastPin = '';
  final int _pinLength = 6;
  final FocusNode _focusNode = FocusNode();
  final TextEditingController _textController = TextEditingController();

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(clear: clearPin);
  }

  @override
  void didUpdateWidget(covariant PinInputWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    oldWidget.controller?._detach();
    widget.controller?._attach(clear: clearPin);
  }

  @override
  void dispose() {
    widget.controller?._detach();
    _focusNode.dispose();
    _textController.dispose();
    super.dispose();
  }

  void _handlePinChanged(String value) {
    final nextPin =
        value.length > _pinLength ? value.substring(0, _pinLength) : value;
    if (nextPin == _lastPin) return;

    _lastPin = nextPin;
    widget.onPinChanged?.call();

    if (nextPin.length == _pinLength) {
      widget.onPinComplete(nextPin);
    }
  }

  void _handleDigit(String digit) {
    if (!widget.enabled || widget.isLoading) return;
    if (_textController.text.length >= _pinLength) return;
    final next = _textController.text + digit;
    _textController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _handlePinChanged(next);
  }

  void _handleBackspace() {
    if (!widget.enabled || widget.isLoading) return;
    final current = _textController.text;
    if (current.isEmpty) return;
    final next = current.substring(0, current.length - 1);
    _textController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _handlePinChanged(next);
  }

  void _clearPin() {
    _lastPin = '';
    _textController.clear();
    if (widget.focusOnTap) {
      FocusScope.of(context).requestFocus(_focusNode);
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showHeader) ...[
          Text(
            'PIN',
            style: TextStyle(
              fontFamily: 'GoogleSansFlex',
              color: context.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Enter your 6-digit PIN',
            style: TextStyle(
              fontFamily: 'GoogleSansFlex',
              color: context.textTertiary,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 16),
        ],
        if (widget.isLoading)
          SizedBox(
            height: 48,
            width: double.infinity,
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.4,
                      color: context.accentColor,
                    ),
                  ),
                  if (widget.loadingLabel != null) ...[
                    const SizedBox(width: 12),
                    Text(
                      widget.loadingLabel!,
                      style: TextStyle(
                        fontFamily: 'GoogleSansFlex',
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: context.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          )
        else
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _textController,
            builder: (context, value, _) {
              return PinIndicatorRow(
                filledCount: value.text.length,
                length: _pinLength,
                errorMessage: widget.errorMessage,
              );
            },
          ),
        if (widget.showKeypad && !widget.isLoading) ...[
          const SizedBox(height: 16),
          PinKeypad(
            enabled: widget.enabled && !widget.isLoading,
            hapticsEnabled: widget.hapticsEnabled,
            onDigit: _handleDigit,
            onBackspace: _handleBackspace,
          ),
        ],
        ExcludeSemantics(
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 0,
              height: 0,
              child: TextField(
                controller: _textController,
                focusNode: _focusNode,
                enabled: widget.enabled,
                keyboardType: TextInputType.number,
                obscureText: true,
                maxLength: _pinLength,
                autofillHints: widget.autofillEnabled
                    ? const [AutofillHints.password]
                    : null,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(_pinLength),
                ],
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  disabledBorder: InputBorder.none,
                  errorBorder: InputBorder.none,
                  focusedErrorBorder: InputBorder.none,
                  filled: false,
                  isCollapsed: true,
                  contentPadding: EdgeInsets.zero,
                  counterText: '',
                ),
                onChanged: _handlePinChanged,
              ),
            ),
          ),
        ),
      ],
    );

    final body = widget.showCard
        ? Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: context.surfaceColor,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.borderColor),
            ),
            child: content,
          )
        : content;

    if (!widget.focusOnTap) return body;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.enabled
          ? () => FocusScope.of(context).requestFocus(_focusNode)
          : null,
      child: body,
    );
  }

  // Method to expose clear function
  void clearPin() {
    _clearPin();
  }
}
