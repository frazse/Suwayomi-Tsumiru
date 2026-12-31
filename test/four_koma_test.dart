import 'package:flutter_test/flutter_test.dart';
import 'package:tsumiru/src/constants/enum.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/controller/reader_settings_model.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/guided/panel_detector.dart';

void main() {
  test(
    "4-koma genre and category defaults respect explicit series choices",
    () {
      for (final tag in [
        "4-Koma",
        "4koma",
        "Yon-koma",
        "4 Koma Manga",
        "四コマ",
      ]) {
        expect(
          suggestedPanelDirection(genres: [tag], categories: []),
          GuidedPanelDirection.fourKoma,
        );
        expect(
          suggestedPanelDirection(genres: [], categories: [tag]),
          GuidedPanelDirection.fourKoma,
        );
      }
      expect(
        suggestedPanelDirection(genres: ["Comedy"], categories: ["14-koma"]),
        isNull,
      );
      expect(
        ReaderSettings.guidedPanelDirection.resolve(
          GuidedPanelDirection.leftToRight,
          GuidedPanelDirection.fourKoma,
        ),
        GuidedPanelDirection.leftToRight,
      );
    },
  );
  test(
    '4-koma reads the taller right opener and its strip before the left',
    () {
      final panels = [
        for (var row = 0; row < 4; row++)
          for (final x in [0.52, 0.05])
            PanelRect(
              left: row == 0 ? x - 0.03 : x,
              top: row == 0 && x > 0.5 ? 0 : 0.08 + row * 0.22,
              right: x + 0.4,
              bottom: 0.29 + row * 0.22,
            ),
      ];
      expect(fourKomaOrder(panels), [
        for (final i in [0, 2, 4, 6, 1, 3, 5, 7]) panels[i],
      ]);
      expect(fourKomaOrder(panels), fourKomaOrder(panels.reversed.toList()));
      expect(fourKomaOrder([PanelRect.full]), [PanelRect.full]);
    },
  );
}
