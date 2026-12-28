import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:locker/themes/app_theme.dart';
import 'package:locker/widgets/pin_input_widget.dart';
import 'package:locker/widgets/security/security_password_field.dart';

void main() {
  testWidgets('hidden PIN field does not paint a theme underline',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: PinInputWidget(
          onPinComplete: (_) {},
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(find.byType(TextField));
    final decoration = field.decoration!;
    expect(decoration.border, InputBorder.none);
    expect(decoration.enabledBorder, InputBorder.none);
    expect(decoration.focusedBorder, InputBorder.none);
    expect(decoration.disabledBorder, InputBorder.none);
    expect(decoration.errorBorder, InputBorder.none);
    expect(decoration.focusedErrorBorder, InputBorder.none);
  });

  testWidgets('password field keeps rounded borders in every state',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: SecurityPasswordField(
          controller: TextEditingController(),
          label: 'Password',
          errorText: 'Passwords do not match',
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(find.byType(TextField));
    final decoration = field.decoration!;
    expect(decoration.border, isA<OutlineInputBorder>());
    expect(decoration.enabledBorder, isA<OutlineInputBorder>());
    expect(decoration.disabledBorder, isA<OutlineInputBorder>());
    expect(decoration.focusedBorder, isA<OutlineInputBorder>());
    expect(decoration.errorBorder, isA<OutlineInputBorder>());
    expect(decoration.focusedErrorBorder, isA<OutlineInputBorder>());
  });
}
