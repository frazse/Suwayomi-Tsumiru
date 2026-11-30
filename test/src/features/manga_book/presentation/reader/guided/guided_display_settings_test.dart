import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/guided/guided_display_settings_controls.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/guided/guided_reading_prefs.dart';
import 'package:tsumiru/src/global_providers/global_providers.dart';

void main() {
  test('GuidedDisplaySettingsNotifier persists and clamps values', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    // Defaults
    final initial = container.read(guidedDisplaySettingsProvider);
    expect(initial.panelZoomPercent, 95);
    expect(initial.panelFillFactor, closeTo(0.95, 1e-6));
    expect(initial.indicatorStyle, GuidedIndicatorStyle.border);
    expect(initial.dimOpacityPercent, 45);
    expect(initial.borderThickness, GuidedBorderThickness.medium);
    expect(initial.indicatorColor, GuidedIndicatorColor.theme);

    // Update + clamp
    final notifier = container.read(guidedDisplaySettingsProvider.notifier);
    await notifier.setPanelZoomPercent(30); // clamps to 50
    await notifier.setIndicatorStyle(GuidedIndicatorStyle.borderAndDim);
    await notifier.setDimOpacityPercent(120); // clamps to 85
    await notifier.setBorderThickness(GuidedBorderThickness.thick);
    await notifier.setIndicatorColor(GuidedIndicatorColor.amber);

    final updated = container.read(guidedDisplaySettingsProvider);
    expect(updated.panelZoomPercent, 50);
    expect(updated.panelFillFactor, closeTo(0.50, 1e-6));
    expect(updated.indicatorStyle, GuidedIndicatorStyle.borderAndDim);
    expect(updated.dimOpacityPercent, 85);
    expect(updated.dimOpacity, closeTo(0.85, 1e-6));
    expect(updated.borderThickness, GuidedBorderThickness.thick);
    expect(updated.indicatorColor, GuidedIndicatorColor.amber);

    // Re-read in fresh container to confirm persistence.
    final container2 = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container2.dispose);
    expect(container2.read(guidedDisplaySettingsProvider), updated);
  });

  testWidgets(
    'GuidedDisplaySettingsControls shows relevant sub-options per indicator style',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: GuidedDisplaySettingsControls(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Default style is Border -> shows thickness & color, hides dim opacity.
      expect(find.text('Panel zoom'), findsOneWidget);
      expect(find.text('Indicator border thickness'), findsOneWidget);
      expect(find.text('Indicator border color'), findsOneWidget);
      expect(find.text('Outside dim opacity'), findsNothing);

      // Switch to Dim -> hides border options, shows dim opacity.
      await tester.tap(find.text('Dim'));
      await tester.pumpAndSettle();
      expect(find.text('Indicator border thickness'), findsNothing);
      expect(find.text('Indicator border color'), findsNothing);
      expect(find.text('Outside dim opacity'), findsOneWidget);

      // Switch to Border + Dim -> shows both.
      await tester.tap(find.text('Border + Dim'));
      await tester.pumpAndSettle();
      expect(find.text('Indicator border thickness'), findsOneWidget);
      expect(find.text('Outside dim opacity'), findsOneWidget);

      // Switch to Off -> hides both.
      await tester.tap(find.text('Off'));
      await tester.pumpAndSettle();
      expect(find.text('Indicator border thickness'), findsNothing);
      expect(find.text('Outside dim opacity'), findsNothing);
    },
  );
}
