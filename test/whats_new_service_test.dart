import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:locker/services/whats_new_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _lastSeenKey = 'whats_new_last_seen_version';

List<WhatsNewSection> _sections() => const [
      WhatsNewSection(
        title: 'Test',
        items: [
          WhatsNewItem(
            icon: Icons.info_outlined,
            title: 'Highlight',
            description: 'Something changed',
          ),
        ],
      ),
    ];

void main() {
  group('WhatsNewService version gating', () {
    test('fresh install records current version and stays hidden', () async {
      SharedPreferences.setMockInitialValues({});
      final service = WhatsNewService.test(
        currentVersion: '0.20.0-beta.1',
        highlights: {'0.20.0-beta.1': _sections()},
      );

      expect(await service.shouldShow(), isFalse);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(_lastSeenKey), '0.20.0-beta.1');
    });

    test('same version never shows, even when highlights exist', () async {
      SharedPreferences.setMockInitialValues({
        _lastSeenKey: '0.20.0-beta.1',
      });
      final service = WhatsNewService.test(
        currentVersion: '0.20.0-beta.1',
        highlights: {'0.20.0-beta.1': _sections()},
      );

      expect(await service.shouldShow(), isFalse);
    });

    test('newer version shows once and records the transition', () async {
      SharedPreferences.setMockInitialValues({
        _lastSeenKey: '0.19.1-beta.2',
      });
      final service = WhatsNewService.test(
        currentVersion: '0.20.0-beta.1',
        highlights: {'0.20.0-beta.1': _sections()},
      );

      expect(await service.shouldShow(), isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(_lastSeenKey), '0.20.0-beta.1');
      expect(await service.shouldShow(), isFalse);
    });

    test('highlights arriving later do not trigger an already-applied version',
        () async {
      SharedPreferences.setMockInitialValues({
        _lastSeenKey: '1.2.2',
      });
      final highlights = <String, List<WhatsNewSection>>{};
      final service = WhatsNewService.test(
        currentVersion: '1.2.3',
        highlights: highlights,
      );

      expect(await service.shouldShow(), isFalse);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(_lastSeenKey), '1.2.3');

      highlights['1.2.3'] = _sections();
      expect(await service.shouldShow(), isFalse);
    });

    test('downgrade does not show and keeps the high-water mark', () async {
      SharedPreferences.setMockInitialValues({
        _lastSeenKey: '0.20.0-beta.1',
      });
      final service = WhatsNewService.test(
        currentVersion: '0.19.1-beta.2',
        highlights: {'0.19.1-beta.2': _sections()},
      );

      expect(await service.shouldShow(), isFalse);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(_lastSeenKey), '0.20.0-beta.1');
    });

    test('pre-release and release ordering is treated as an update', () async {
      SharedPreferences.setMockInitialValues({
        _lastSeenKey: '0.20.0-beta.1',
      });
      final service = WhatsNewService.test(
        currentVersion: '0.20.0',
        highlights: {'0.20.0': _sections()},
      );

      expect(await service.shouldShow(), isTrue);
    });
  });
}
