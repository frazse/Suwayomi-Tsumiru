// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.
//
// I7 gate + C2/C3 contract for the 3-tab reader settings sheet: tab switches
// and per-tab scrolling never crash (no shared scroll controller), the modal
// barrier stays real on every tab, and every dismiss path restores chrome.

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tsumiru/src/constants/app_theme.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/graphql/__generated__/fragment.graphql.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/manga_model.dart';
import 'package:tsumiru/src/features/manga_book/presentation/manga_details/controller/manga_details_controller.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/widgets/chrome/reader_settings_dialog.dart';
import 'package:tsumiru/src/global_providers/global_providers.dart';
import 'package:tsumiru/src/graphql/__generated__/schema.graphql.dart';
import 'package:tsumiru/src/l10n/generated/app_localizations.dart';
import 'package:tsumiru/src/utils/platform/platform_runtime.dart';
import 'package:tsumiru/src/utils/theme/app_theme_builder.dart';
import 'package:tsumiru/src/widgets/compact_switch.dart';

class _FakeMangaWithId extends MangaWithId {
  _FakeMangaWithId(this.manga);
  final MangaDto? manga;

  @override
  Future<MangaDto?> build({required int mangaId}) async => manga;
}

MangaDto _manga() => Fragment$MangaDto(
  id: 1,
  title: 'Test Manga',
  chapters: Fragment$MangaDto$chapters(totalCount: 0),
  genre: const [],
  initialized: true,
  meta: const [],
  sourceId: '1',
  status: Enum$MangaStatus.ONGOING,
  categories: Fragment$MangaDto$categories(nodes: const []),
  trackRecords: Fragment$MangaDto$trackRecords(nodes: const []),
  updateStrategy: Enum$UpdateStrategy.ALWAYS_UPDATE,
  url: '/manga/1',
  user: Fragment$MangaDto$user(
    bookmarkCount: 0,
    downloadCount: 0,
    inLibrary: true,
    inLibraryAt: '0',
    unreadCount: 0,
  ),
);

/// Mimics ReaderWrapper's gear tap: owns the visibility/padding
/// notifiers and opens the sheet through the real helper.
class _SheetHost extends ConsumerWidget {
  const _SheetHost({required this.visibility, required this.padding});

  final ValueNotifier<bool> visibility;
  final ValueNotifier<double> padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      body: Center(
        child: ElevatedButton(
          onPressed: () => showReaderSettingsSheet(
            context: context,
            ref: ref,
            mangaId: 1,
            visibility: visibility,
            readerPadding: padding,
          ),
          child: const Text('open'),
        ),
      ),
    );
  }
}

void main() {
  late ValueNotifier<bool> visibility;

  Future<void> pumpHost(WidgetTester tester, {ThemeData? theme}) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    visibility = ValueNotifier(true);
    addTearDown(visibility.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          mangaWithIdProvider(
            mangaId: 1,
          ).overrideWith(() => _FakeMangaWithId(_manga())),
        ],
        child: MaterialApp(
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: _SheetHost(visibility: visibility, padding: ValueNotifier(0.0)),
        ),
      ),
    );
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderSettingsDialog), findsOneWidget);
  }

  testWidgets('C3: barrier tap dismisses and restores chrome', (tester) async {
    await pumpHost(tester);
    await openSheet(tester);

    await tester.tap(find.text('Custom filter'));
    await tester.pumpAndSettle();
    expect(visibility.value, false);

    await tester.tapAt(const Offset(400, 40));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderSettingsDialog), findsNothing);
    expect(visibility.value, true);
  });

  testWidgets('Guided tab shows guided settings with live preview', (
    tester,
  ) async {
    await pumpHost(tester);
    await openSheet(tester);

    await tester.tap(find.text('Guided'));
    await tester.pumpAndSettle();

    expect(visibility.value, false);
    expect(find.text('Panel zoom'), findsOneWidget);
    expect(find.text('Top screen panel indicator'), findsOneWidget);

    await tester.tapAt(const Offset(400, 40));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderSettingsDialog), findsNothing);
    expect(visibility.value, true);
  });

  testWidgets('Android Dual screen tab exposes the Long strip split switch', (
    tester,
  ) async {
    debugAndroidOverride = true;
    addTearDown(() => debugAndroidOverride = null);
    await pumpHost(tester);
    await openSheet(tester);
    await tester.ensureVisible(find.text('Dual screen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dual screen'));
    await tester.pumpAndSettle();

    final splitLabel = find.text('Split long strips across displays');
    final tile = find.ancestor(
      of: splitLabel,
      matching: find.byType(CompactSwitchListTile),
    );
    expect(tester.widget<CompactSwitchListTile>(tile).value, true);
    await tester.tap(splitLabel);
    await tester.pumpAndSettle();
    expect(tester.widget<CompactSwitchListTile>(tile).value, false);
  });

  testWidgets('opens in E-ink (flat) theme and displays content', (
    tester,
  ) async {
    await pumpHost(
      tester,
      theme: buildAppTheme(
        theme: AppTheme.custom,
        brightness: Brightness.light,
        customSeed: Colors.blue,
        amoled: false,
        eink: true,
      ),
    );
    await openSheet(tester);
    expect(find.text('Custom filter'), findsOneWidget);
  });
}
