import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tsumiru/src/utils/desktop/gamescope_viewport.dart';

void main() {
  testWidgets('scales layout, device pixel ratio, and tap targets', (
    tester,
  ) async {
    var pressed = false;
    late MediaQueryData media;
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => GamescopeViewport(scale: 2, child: child!),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              media = MediaQuery.of(context);
              return Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 100,
                  height: 48,
                  child: TextButton(
                    onPressed: () => pressed = true,
                    child: const Text('Open chapter'),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    expect(media.size, const Size(400, 300));
    expect(media.devicePixelRatio, tester.view.devicePixelRatio * 2);
    await tester.tapAt(const Offset(170, 72));
    expect(pressed, isTrue);
  });
}
