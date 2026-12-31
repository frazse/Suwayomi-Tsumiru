// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tsumiru/src/constants/db_keys.dart';
import 'package:tsumiru/src/features/hotkeys/presentation/gamepad_navigation.dart';
import 'package:tsumiru/src/features/hotkeys/presentation/global_shortcut_host.dart';
import 'package:tsumiru/src/features/library/data/default_category.dart';
import 'package:tsumiru/src/features/library/domain/category/category_model.dart';
import 'package:tsumiru/src/features/library/domain/category/graphql/__generated__/fragment.graphql.dart';
import 'package:tsumiru/src/features/library/presentation/category/controller/edit_category_controller.dart';
import 'package:tsumiru/src/features/library/presentation/library/controller/library_manga_list.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/graphql/__generated__/fragment.graphql.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/manga_model.dart';
import 'package:tsumiru/src/features/manga_book/domain/updates/catch_up_entry.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/guided/dual_screen_controller.dart';
import 'package:tsumiru/src/features/manga_book/presentation/updates/controller/catch_up_controller.dart';
import 'package:tsumiru/src/features/manga_book/presentation/updates/widgets/catch_up_tab.dart';
import 'package:tsumiru/src/global_providers/global_providers.dart';
import 'package:tsumiru/src/graphql/__generated__/schema.graphql.dart';
import 'package:tsumiru/src/l10n/generated/app_localizations.dart';
import 'package:tsumiru/src/widgets/manga_cover/grid/manga_cover_grid_tile.dart';
import 'package:tsumiru/src/widgets/touch_tab_pager.dart';

CategoryDto _category(
  int id,
  String name, {
  bool hidden = false,
  int mangaCount = 1,
}) => Fragment$CategoryDto(
  defaultCategory: false,
  id: id,
  includeInDownload: Enum$IncludeOrExclude.UNSET,
  includeInUpdate: Enum$IncludeOrExclude.UNSET,
  name: name,
  order: id,
  mangas: Fragment$CategoryDto$mangas(totalCount: mangaCount),
  meta: hidden
      ? [
          Fragment$CategoryDto$meta(
            key: kCategoryHiddenMetaKey,
            value: 'true',
          ),
        ]
      : const [],
);

MangaDto _manga(
  int id, {
  String? title,
  required int totalCount,
  required int unreadCount,
  int? lastReadAtSec,
  int? latestFetchedAtSec,
  bool lastReadIsRead = true,
  int lastPageRead = 0,
  List<int> categoryIds = const [],
  Enum$ContentWarning? contentWarning,
  List<String> genre = const [],
}) => Fragment$MangaDto(
  id: id,
  title: title ?? 'Series $id',
  chapters: Fragment$MangaDto$chapters(totalCount: totalCount),
  genre: genre,
  initialized: true,
  meta: const [],
  sourceId: '1',
  source: contentWarning == null
      ? null
      : Fragment$MangaDto$source(
          id: '1',
          name: 'Src',
          lang: 'en',
          contentWarning: contentWarning,
          displayName: 'Src',
          iconUrl: '',
          $extension: Fragment$MangaDto$source$extension(isObsolete: false),
        ),
  status: Enum$MangaStatus.ONGOING,
  categories: Fragment$MangaDto$categories(
    nodes: [for (final cid in categoryIds) Fragment$MangaDto$categories$nodes(id: cid)],
  ),
  trackRecords: Fragment$MangaDto$trackRecords(nodes: const []),
  updateStrategy: Enum$UpdateStrategy.ALWAYS_UPDATE,
  url: '/manga/$id',
  latestFetchedChapter: latestFetchedAtSec != null
      ? Fragment$MangaDto$latestFetchedChapter(
          id: id * 100 + 99,
          fetchedAt: '$latestFetchedAtSec',
        )
      : null,
  user: Fragment$MangaDto$user(
    bookmarkCount: 0,
    downloadCount: 0,
    inLibrary: true,
    inLibraryAt: '0',
    unreadCount: unreadCount,
    firstUnreadChapter: unreadCount > 0
        ? Fragment$MangaDto$user$firstUnreadChapter(id: id * 100 + 1)
        : null,
    lastReadChapter: lastReadAtSec != null || lastPageRead > 0
        ? Fragment$MangaDto$user$lastReadChapter(
            id: id * 100,
            user: Fragment$MangaDto$user$lastReadChapter$user(
              isRead: lastReadIsRead,
              lastPageRead: lastPageRead,
              lastReadAt: '${lastReadAtSec ?? 0}',
            ),
          )
        : null,
  ),
);

void main() {
  const baseSec = 1760000000;

  group('buildCatchUpSections', () {
    test(
      'splits caught-up new releases and continue reading with accurate sorting',
      () {
        final mangas = [
          // Excluded: unreadCount == 0
          _manga(
            1,
            totalCount: 20,
            unreadCount: 0,
            lastReadAtSec: baseSec - 10,
            latestFetchedAtSec: baseSec - 20,
          ),
          // Excluded: never started reading
          _manga(
            2,
            totalCount: 15,
            unreadCount: 15,
            latestFetchedAtSec: baseSec - 5,
          ),
          // Section 1: 1 unread, fetched after lastReadAt (in-memory fast path)
          _manga(
            3,
            totalCount: 21,
            unreadCount: 1,
            lastReadAtSec: baseSec - 200,
            latestFetchedAtSec: baseSec - 50,
          ),
          // Section 1: 5 unread, all 5 new since lastReadAt, most recently read
          _manga(
            4,
            totalCount: 30,
            unreadCount: 5,
            lastReadAtSec: baseSec - 20,
            latestFetchedAtSec: baseSec - 10,
          ),
          // Section 1: 2 unread, both new since lastReadAt
          _manga(
            5,
            totalCount: 12,
            unreadCount: 2,
            lastReadAtSec: baseSec - 500,
            latestFetchedAtSec: baseSec - 100,
          ),
          // Section 2: 10 unread total, 2 new + 8 old (skipped / unfinished)
          _manga(
            6,
            totalCount: 50,
            unreadCount: 10,
            lastReadAtSec: baseSec - 15,
            latestFetchedAtSec: baseSec - 5,
          ),
          // Section 2: 1 unread (older than lastReadAt, so skipped / old unread)
          _manga(
            7,
            totalCount: 10,
            unreadCount: 1,
            lastReadAtSec: baseSec - 30,
            latestFetchedAtSec: baseSec - 300,
          ),
          // Section 2: 100 unread, started
          _manga(
            8,
            totalCount: 120,
            unreadCount: 100,
            lastReadAtSec: baseSec - 5,
            latestFetchedAtSec: baseSec - 1000,
          ),
        ];

        final counts = {4: 5, 5: 2, 6: 2};

        final fewest = buildCatchUpSections(
          libraryMangas: mangas,
          newChaptersSinceLastRead: counts,
          sortMode: CatchUpSortMode.fewestNew,
        );
        expect(
          fewest.caughtUpNewReleases.map((e) => e.manga.id),
          [3, 5, 4], // 1 new, 2 new, 5 new
        );
        expect(
          fewest.caughtUpNewReleases.map((e) => e.newSinceLastRead),
          [1, 2, 5],
        );
        // Continue reading is always sorted least unread -> most unread
        expect(
          fewest.continueReading.map((e) => e.manga.id),
          [7, 6, 8], // 1 unread, 10 unread, 100 unread
        );
        expect(fewest.continueReading[1].newSinceLastRead, 2);

        final most = buildCatchUpSections(
          libraryMangas: mangas,
          newChaptersSinceLastRead: counts,
          sortMode: CatchUpSortMode.mostNew,
        );
        expect(
          most.caughtUpNewReleases.map((e) => e.manga.id),
          [4, 5, 3], // 5 new, 2 new, 1 new
        );

        final recent = buildCatchUpSections(
          libraryMangas: mangas,
          newChaptersSinceLastRead: counts,
          sortMode: CatchUpSortMode.recentlyRead,
        );
        expect(
          recent.caughtUpNewReleases.map((e) => e.manga.id),
          [4, 3, 5], // lastReadAt -20, -200, -500
        );
      },
    );

    test('multiUnreadNewReleaseCandidates filters to started >1 unread with new fetch', () {
      final mangas = [
        _manga(1, totalCount: 10, unreadCount: 1, lastReadAtSec: baseSec - 100, latestFetchedAtSec: baseSec - 10),
        _manga(2, totalCount: 10, unreadCount: 3, lastReadAtSec: baseSec - 100, latestFetchedAtSec: baseSec - 10),
        _manga(3, totalCount: 10, unreadCount: 3, lastReadAtSec: baseSec - 10, latestFetchedAtSec: baseSec - 100),
        _manga(4, totalCount: 10, unreadCount: 10, latestFetchedAtSec: baseSec - 10),
      ];
      expect(multiUnreadNewReleaseCandidates(mangas).map((m) => m.id), [2]);
    });

    test('supports title query filtering', () {
      final mangas = [
        _manga(1, title: 'Blue Box', totalCount: 10, unreadCount: 1, lastReadAtSec: baseSec - 100, latestFetchedAtSec: baseSec - 10),
        _manga(2, title: 'Dandadan', totalCount: 20, unreadCount: 5, lastReadAtSec: baseSec - 50, latestFetchedAtSec: baseSec - 200),
      ];
      final res = buildCatchUpSections(
        libraryMangas: mangas,
        query: 'blue',
      );
      expect(res.caughtUpNewReleases.map((e) => e.manga.id), [1]);
      expect(res.continueReading, isEmpty);
    });

    test('keeps recently in-progress series in Tier 1 while demoting old abandoned ones to Tier 2', () {
      final testNow = DateTime.fromMillisecondsSinceEpoch(baseSec * 1000);
      final oldSec = baseSec - const Duration(days: 14).inSeconds;
      final mangas = [
        // 1 new chapter started and stopped 5 seconds ago on page 5 (0-based 4)
        _manga(
          1,
          title: 'Paused Mid-Chapter',
          totalCount: 21,
          unreadCount: 1,
          lastReadAtSec: baseSec - 5,
          latestFetchedAtSec: baseSec - 200,
          lastReadIsRead: false,
          lastPageRead: 4,
        ),
        // 2 unread: started chapter paused 30 seconds ago on page 8 + 1 newer chapter dropped after
        _manga(
          2,
          title: 'Paused Plus New Drop',
          totalCount: 22,
          unreadCount: 2,
          lastReadAtSec: baseSec - 30,
          latestFetchedAtSec: baseSec - 10,
          lastReadIsRead: false,
          lastPageRead: 7,
        ),
        // Caught up + 1 new unread chapter (not started yet)
        _manga(
          3,
          title: 'Fresh Drop',
          totalCount: 15,
          unreadCount: 1,
          lastReadAtSec: baseSec - 400,
          latestFetchedAtSec: baseSec - 20,
        ),
        // Old abandoned in-progress chapter (14 days ago) -> Tier 2 Continue reading
        _manga(
          4,
          title: 'Old Abandoned In-Progress',
          totalCount: 15,
          unreadCount: 2,
          lastReadAtSec: oldSec,
          latestFetchedAtSec: oldSec - 500,
          lastReadIsRead: false,
          lastPageRead: 6,
        ),
        // High-backlog series paused recently (12 unread) -> Tier 2 Continue reading
        _manga(
          5,
          title: 'Recent High Backlog In-Progress',
          totalCount: 30,
          unreadCount: 12,
          lastReadAtSec: baseSec - 60,
          latestFetchedAtSec: baseSec - 500,
          lastReadIsRead: false,
          lastPageRead: 11,
        ),
      ];

      final res = buildCatchUpSections(
        libraryMangas: mangas,
        newChaptersSinceLastRead: const {2: 1},
        sortMode: CatchUpSortMode.fewestNew,
        now: testNow,
      );

      expect(res.caughtUpNewReleases.map((e) => e.manga.id), [1, 2, 3]);
      expect(res.caughtUpNewReleases[0].isRecentInProgress, isTrue);
      expect(res.caughtUpNewReleases[0].inProgressPage, 5);
      expect(res.caughtUpNewReleases[0].newSinceLastRead, 0);

      expect(res.caughtUpNewReleases[1].isRecentInProgress, isTrue);
      expect(res.caughtUpNewReleases[1].inProgressPage, 8);
      expect(res.caughtUpNewReleases[1].newSinceLastRead, 1);

      expect(res.caughtUpNewReleases[2].isRecentInProgress, isFalse);
      expect(res.continueReading.map((e) => e.manga.id), [4, 5]);
      expect(res.continueReading[0].isInProgress, isTrue);
      expect(res.continueReading[0].isRecentInProgress, isFalse);
      expect(res.continueReading[1].isInProgress, isTrue);
      expect(res.continueReading[1].isRecentInProgress, isFalse);

      final most = buildCatchUpSections(
        libraryMangas: mangas,
        newChaptersSinceLastRead: const {2: 1},
        sortMode: CatchUpSortMode.mostNew,
        now: testNow,
      );
      expect(most.caughtUpNewReleases.map((e) => e.manga.id), [2, 1, 3]);
    });

    test('keeps series in Tier 1 via baselineLastReadAt after reading 1 of 2 new chapters', () {
      final baselineTime = DateTime.fromMillisecondsSinceEpoch(
        (baseSec - 500) * 1000,
      );
      final afterFirstRead = _manga(
        9,
        title: 'Two Chapter Drop',
        totalCount: 12,
        unreadCount: 1,
        lastReadAtSec: baseSec - 5,
        latestFetchedAtSec: baseSec - 100,
      );

      final withoutBaseline = buildCatchUpSections(
        libraryMangas: [afterFirstRead],
      );
      expect(withoutBaseline.caughtUpNewReleases, isEmpty);
      expect(withoutBaseline.continueReading.map((e) => e.manga.id), [9]);

      final withBaseline = buildCatchUpSections(
        libraryMangas: [afterFirstRead],
        baselineLastReadAt: {9: baselineTime},
      );
      expect(withBaseline.caughtUpNewReleases.map((e) => e.manga.id), [9]);
      expect(withBaseline.caughtUpNewReleases.single.newSinceLastRead, 1);
      expect(withBaseline.continueReading, isEmpty);
    });
  });

  group('CatchUp category filtering', () {
    test('detects adult/NSFW category names and hidden/all-adult categories by default', () {
      expect(isAdultCategoryName('ISFA'), isTrue);
      expect(isAdultCategoryName('isfa'), isTrue);
      expect(isAdultCategoryName('NSFW Vault'), isTrue);
      expect(isAdultCategoryName('18+'), isTrue);
      expect(isAdultCategoryName('Action'), isFalse);
      expect(isAdultCategoryName('Default'), isFalse);

      final defaultCat = _category(0, 'Default');
      final isfaCat = _category(1, 'isfa');
      final hiddenCat = _category(2, 'Secret', hidden: true);
      final adultOnlyCat = _category(3, 'Late Night');
      final mixedSafeCat = _category(4, 'Favorites');

      final mangas = [
        _manga(
          1,
          totalCount: 10,
          unreadCount: 1,
          lastReadAtSec: baseSec - 100,
          latestFetchedAtSec: baseSec - 10,
        ),
        _manga(
          2,
          totalCount: 10,
          unreadCount: 1,
          lastReadAtSec: baseSec - 100,
          latestFetchedAtSec: baseSec - 10,
          categoryIds: [3],
          contentWarning: Enum$ContentWarning.NSFW,
        ),
        _manga(
          3,
          totalCount: 10,
          unreadCount: 1,
          lastReadAtSec: baseSec - 100,
          latestFetchedAtSec: baseSec - 10,
          categoryIds: [4],
          contentWarning: Enum$ContentWarning.SAFE,
        ),
      ];

      final excluded = computeDefaultExcludedCatchUpCategoryIds(
        [defaultCat, isfaCat, hiddenCat, adultOnlyCat, mixedSafeCat],
        libraryMangas: mangas,
        defaultCategoryId: 0,
      );
      expect(excluded, {1, 2, 3});
    });

    test('filters series by excluded categories including Default and multi-category series', () {
      final mangas = [
        // Uncategorized -> belongs to Default (0)
        _manga(
          1,
          totalCount: 10,
          unreadCount: 1,
          lastReadAtSec: baseSec - 100,
          latestFetchedAtSec: baseSec - 10,
        ),
        // Only in ISFA (2) -> excluded
        _manga(
          2,
          totalCount: 10,
          unreadCount: 3,
          lastReadAtSec: baseSec - 100,
          latestFetchedAtSec: baseSec - 10,
          categoryIds: [2],
        ),
        // In both Safe (1) and ISFA (2) -> kept because Safe is included
        _manga(
          3,
          totalCount: 10,
          unreadCount: 1,
          lastReadAtSec: baseSec - 100,
          latestFetchedAtSec: baseSec - 10,
          categoryIds: [1, 2],
        ),
      ];

      final candidates = multiUnreadNewReleaseCandidates(
        mangas,
        excludedCategoryIds: {2},
        defaultCategoryId: 0,
      );
      expect(candidates, isEmpty);

      final res = buildCatchUpSections(
        libraryMangas: mangas,
        excludedCategoryIds: {2},
        defaultCategoryId: 0,
      );
      expect(res.caughtUpNewReleases.map((e) => e.manga.id), [1, 3]);
      expect(res.continueReading, isEmpty);
    });
  });

  group('CatchUpTab widget', () {
    testWidgets('renders sections and swaps sort mode when tapping chips', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      DualScreenService.instance.reportFocusedManga(null);

      final mangas = [
        _manga(
          10,
          title: 'Alpha Single New',
          totalCount: 21,
          unreadCount: 1,
          lastReadAtSec: baseSec - 300,
          latestFetchedAtSec: baseSec - 50,
        ),
        _manga(
          11,
          title: 'Beta Five New',
          totalCount: 30,
          unreadCount: 5,
          lastReadAtSec: baseSec - 20,
          latestFetchedAtSec: baseSec - 10,
        ),
        _manga(
          12,
          title: 'Gamma Backlog',
          totalCount: 40,
          unreadCount: 12,
          lastReadAtSec: baseSec - 40,
          latestFetchedAtSec: baseSec - 500,
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            libraryMangaListProvider.overrideWith((ref) => mangas),
            catchUpNewChapterCountsProvider.overrideWith((ref) async => {11: 5}),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(body: CatchUpTab()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Caught up · New releases'), findsOneWidget);
      expect(find.text('Continue reading'), findsOneWidget);
      expect(find.text('Alpha Single New'), findsOneWidget);
      expect(find.text('Beta Five New'), findsOneWidget);
      expect(find.text('Gamma Backlog'), findsOneWidget);

      // Default is Fewest new: Alpha (+1) renders to the left of Beta (+5)
      final alphaBefore = tester.getTopLeft(find.text('Alpha Single New')).dx;
      final betaBefore = tester.getTopLeft(find.text('Beta Five New')).dx;
      expect(alphaBefore, lessThan(betaBefore));

      // Switch to Most new -> Beta (+5) moves before Alpha (+1)
      await tester.tap(find.text('Most new'));
      await tester.pumpAndSettle();

      final alphaAfter = tester.getTopLeft(find.text('Alpha Single New')).dx;
      final betaAfter = tester.getTopLeft(find.text('Beta Five New')).dx;
      expect(betaAfter, lessThan(alphaAfter));
      expect(
        prefs.getString(DBKeys.catchUpSortMode.name),
        CatchUpSortMode.mostNew.name,
      );
    });

    testWidgets('excludes ISFA category by default and allows selecting it in dialog', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      DualScreenService.instance.reportFocusedManga(null);

      final categories = [
        _category(0, 'Default'),
        _category(5, 'isfa'),
      ];
      final mangas = [
        _manga(
          20,
          title: 'Safe Series',
          totalCount: 10,
          unreadCount: 1,
          lastReadAtSec: baseSec - 200,
          latestFetchedAtSec: baseSec - 50,
        ),
        _manga(
          21,
          title: 'ISFA Secret Series',
          totalCount: 10,
          unreadCount: 1,
          lastReadAtSec: baseSec - 200,
          latestFetchedAtSec: baseSec - 50,
          categoryIds: [5],
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            defaultCategoryIdProvider.overrideWith((ref) async => 0),
            categoryControllerProvider.overrideWith(() => _FakeCategoryController(categories)),
            libraryMangaListProvider.overrideWith((ref) => mangas),
            catchUpNewChapterCountsProvider.overrideWith((ref) async => const {}),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(body: CatchUpTab()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Safe Series'), findsOneWidget);
      expect(find.text('ISFA Secret Series'), findsNothing);
      expect(find.text('Categories (1/2)'), findsOneWidget);

      await tester.tap(find.text('Categories (1/2)'));
      await tester.pumpAndSettle();

      expect(find.text('Catch-up categories'), findsOneWidget);
      await tester.tap(find.text('Select all'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();

      expect(find.text('ISFA Secret Series'), findsOneWidget);
      expect(find.text('Categories'), findsOneWidget);
    });

    testWidgets('shows recent In progress in Tier 1 and demotes old in-progress to Continue reading', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      DualScreenService.instance.reportFocusedManga(null);

      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final oldSec = nowSec - const Duration(days: 30).inSeconds;
      final mangas = [
        _manga(
          30,
          title: 'Mid-Chapter Series',
          totalCount: 21,
          unreadCount: 1,
          lastReadAtSec: nowSec - 300,
          latestFetchedAtSec: nowSec - 7200,
          lastReadIsRead: false,
          lastPageRead: 4,
        ),
        _manga(
          31,
          title: 'New Drop Series',
          totalCount: 25,
          unreadCount: 1,
          lastReadAtSec: oldSec,
          latestFetchedAtSec: nowSec - 1800,
        ),
        _manga(
          32,
          title: 'Old Abandoned Series',
          totalCount: 25,
          unreadCount: 2,
          lastReadAtSec: oldSec,
          latestFetchedAtSec: oldSec - 3600,
          lastReadIsRead: false,
          lastPageRead: 9,
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            libraryMangaListProvider.overrideWith((ref) => mangas),
            catchUpNewChapterCountsProvider.overrideWith((ref) async => const {}),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(body: CatchUpTab()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('In progress & New releases'), findsOneWidget);
      expect(find.text('Started chapters & new drops'), findsOneWidget);
      expect(find.text('In progress · p.5'), findsOneWidget);
      expect(find.text('Continue reading'), findsOneWidget);
      expect(find.text('2 unread · p.10'), findsOneWidget);
      expect(find.textContaining('+0 new'), findsNothing);
    });

    testWidgets(
      'advances focus and DualScreenService.focusedManga to next item when focused manga is caught up',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        DualScreenService.instance.reportFocusedManga(null);
        addTearDown(() => DualScreenService.instance.reportFocusedManga(null));
        addTearDown(() {
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic;
        });

        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;

        final m1 = _manga(
          101,
          title: 'First Catchup',
          totalCount: 10,
          unreadCount: 1,
          lastReadAtSec: baseSec - 300,
          latestFetchedAtSec: baseSec - 30,
        );
        final m2 = _manga(
          102,
          title: 'Second Catchup',
          totalCount: 12,
          unreadCount: 1,
          lastReadAtSec: baseSec - 400,
          latestFetchedAtSec: baseSec - 40,
        );
        final m3 = _manga(
          103,
          title: 'Third Catchup',
          totalCount: 15,
          unreadCount: 1,
          lastReadAtSec: baseSec - 500,
          latestFetchedAtSec: baseSec - 50,
        );

        // A series highlighted in Library also exists in Catch-up.
        DualScreenService.instance.reportFocusedManga(m2);
        DualScreenService.instance.setUpdatesCatchUpSelected(true);
        addTearDown(() {
          DualScreenService.instance.setUpdatesCatchUpSelected(false);
        });
        final libraryNotifier = ValueNotifier<List<MangaDto>>([m1, m2, m3]);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              libraryMangaListProvider.overrideWith(
                (ref) => _listenableValue(ref, libraryNotifier),
              ),
              catchUpNewChapterCountsProvider.overrideWith(
                (ref) async => const {},
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const Scaffold(body: CatchUpTab()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        FocusNode focusNodeForKey(String keyValue) {
          final tile = tester.widget<MangaCoverGridTile>(
            find.byKey(ValueKey(keyValue)),
          );
          return tile.focusNode!;
        }

        expect(focusNodeForKey('caught-101').hasPrimaryFocus, isTrue);
        expect(DualScreenService.instance.focusedManga.value?.id, 101);

        expect(DualScreenService.instance.catchUpFocusedManga.value?.id, 101);
        DualScreenService.instance.reportFocusedManga(m2);
        expect(DualScreenService.instance.catchUpFocusedManga.value?.id, 101);

        // Focus the middle card (Second Catchup) via its FocusNode (keyboard/gamepad focus).
        focusNodeForKey('caught-102').requestFocus();
        await tester.pumpAndSettle();

        expect(DualScreenService.instance.focusedManga.value?.id, 102);

        // Simulate finishing Second Catchup's unread chapter -> it disappears.
        libraryNotifier.value = [
          m1,
          _manga(
            102,
            title: 'Second Catchup',
            totalCount: 12,
            unreadCount: 0,
            lastReadAtSec: baseSec - 10,
            latestFetchedAtSec: baseSec - 40,
          ),
          m3,
        ];
        await tester.pumpAndSettle();

        expect(find.text('Second Catchup'), findsNothing);
        expect(DualScreenService.instance.focusedManga.value?.id, 103);
        expect(focusNodeForKey('caught-103').hasPrimaryFocus, isTrue);

        // Finish Third Catchup (now last on the list) -> focus falls back to First Catchup (101).
        libraryNotifier.value = [
          m1,
          _manga(
            102,
            title: 'Second Catchup',
            totalCount: 12,
            unreadCount: 0,
            lastReadAtSec: baseSec - 10,
            latestFetchedAtSec: baseSec - 40,
          ),
          _manga(
            103,
            title: 'Third Catchup',
            totalCount: 15,
            unreadCount: 0,
            lastReadAtSec: baseSec - 5,
            latestFetchedAtSec: baseSec - 50,
          ),
        ];
        await tester.pumpAndSettle();

        expect(DualScreenService.instance.focusedManga.value?.id, 101);
        expect(focusNodeForKey('caught-101').hasPrimaryFocus, isTrue);

        // Finish the last remaining item -> focusedManga clears cleanly.
        libraryNotifier.value = const [];
        await tester.pumpAndSettle();

        expect(DualScreenService.instance.focusedManga.value, isNull);
      },
    );

    testWidgets(
      'restores focus onto next item after returning from a pushed reader/details route',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        DualScreenService.instance.reportFocusedManga(null);
        addTearDown(() => DualScreenService.instance.reportFocusedManga(null));
        addTearDown(() {
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic;
        });

        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;

        final m1 = _manga(
          201,
          title: 'Series One',
          totalCount: 10,
          unreadCount: 1,
          lastReadAtSec: baseSec - 300,
          latestFetchedAtSec: baseSec - 30,
        );
        final m2 = _manga(
          202,
          title: 'Series Two',
          totalCount: 12,
          unreadCount: 1,
          lastReadAtSec: baseSec - 400,
          latestFetchedAtSec: baseSec - 40,
        );
        final m3 = _manga(
          203,
          title: 'Series Three',
          totalCount: 15,
          unreadCount: 1,
          lastReadAtSec: baseSec - 500,
          latestFetchedAtSec: baseSec - 50,
        );

        final libraryNotifier = ValueNotifier<List<MangaDto>>([m1, m2, m3]);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              libraryMangaListProvider.overrideWith(
                (ref) => _listenableValue(ref, libraryNotifier),
              ),
              catchUpNewChapterCountsProvider.overrideWith(
                (ref) async => const {},
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const Scaffold(body: CatchUpTab()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        FocusNode focusNodeForKey(String keyValue) => tester
            .widget<MangaCoverGridTile>(find.byKey(ValueKey(keyValue)))
            .focusNode!;

        focusNodeForKey('caught-202').requestFocus();
        await tester.pumpAndSettle();
        expect(DualScreenService.instance.focusedManga.value?.id, 202);

        // Push a simulated Reader/Details route on top of CatchUpTab.
        final navigator = Navigator.of(tester.element(find.byType(CatchUpTab)));
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Simulated Reader')),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Simulated Reader'), findsOneWidget);

        // Mark Series Two read while Reader/Details is on top.
        libraryNotifier.value = [
          m1,
          _manga(
            202,
            title: 'Series Two',
            totalCount: 12,
            unreadCount: 0,
            lastReadAtSec: baseSec - 10,
            latestFetchedAtSec: baseSec - 40,
          ),
          m3,
        ];
        await tester.pumpAndSettle();

        // Pop back to CatchUpTab -> Riverpod resumes CatchUpTab, Series Two is
        // gone, focus & DualScreenService.focusedManga advance to Series Three.
        navigator.pop();
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('caught-202')), findsNothing);
        expect(DualScreenService.instance.focusedManga.value?.id, 203);
        expect(focusNodeForKey('caught-203').hasPrimaryFocus, isTrue);
      },
    );

    testWidgets(
      'initial D-pad press and R1 tab switch focus the first entry instead of Fewest new filter bar',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        DualScreenService.instance.reportFocusedManga(null);
        addTearDown(() => DualScreenService.instance.reportFocusedManga(null));

        final m1 = _manga(
          301,
          title: 'First Catchup',
          totalCount: 10,
          unreadCount: 1,
          lastReadAtSec: baseSec - 300,
          latestFetchedAtSec: baseSec - 30,
        );
        final m2 = _manga(
          302,
          title: 'Second Catchup',
          totalCount: 12,
          unreadCount: 2,
          lastReadAtSec: baseSec - 400,
          latestFetchedAtSec: baseSec - 40,
        );

        final router = GoRouter(
          initialLocation: '/',
          routes: [
            ShellRoute(
              builder: (context, state, child) =>
                  GlobalShortcutHost(child: child),
              routes: [
                GoRoute(
                  path: '/',
                  builder: (context, state) => DefaultTabController(
                    length: 2,
                    child: HookConsumer(
                      builder: (context, ref, _) {
                        final tabController = DefaultTabController.of(context);
                        useGamepadScreenBinding(
                          ref,
                          onCycleSubTab: (delta) {
                            final next =
                                (tabController.index + delta) %
                                tabController.length;
                            tabController.animateTo(next);
                            return true;
                          },
                        );
                        return Scaffold(
                          appBar: AppBar(
                            bottom: const TabBar(
                              tabs: [
                                Tab(text: 'Updates'),
                                Tab(text: 'Catch-up'),
                              ],
                            ),
                          ),
                          body: TouchTabPager(
                            children: [
                              Center(
                                child: ElevatedButton(
                                  onPressed: () {},
                                  child: const Text('Updates Item'),
                                ),
                              ),
                              const CatchUpTab(),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              libraryMangaListProvider.overrideWith((ref) => [m2, m1]),
              catchUpNewChapterCountsProvider.overrideWith(
                (ref) async => const {},
              ),
            ],
            child: MaterialApp.router(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Switch to Catch-up via R1 from Updates -> must focus First Catchup (301), not "Fewest new".
        await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonRight1);
        await tester.pumpAndSettle();

        final firstTileNode = tester
            .widget<MangaCoverGridTile>(find.byKey(const ValueKey('caught-301')))
            .focusNode!;
        expect(firstTileNode.hasPrimaryFocus, isTrue);
        expect(DualScreenService.instance.focusedManga.value?.id, 301);

        // 2. D-pad Up from row 0 can still reach the sort chips when desired.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(firstTileNode.hasPrimaryFocus, isFalse);
        expect(
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<ChoiceChip>(),
          isNotNull,
        );

        // 3. After returning from touch/unfocused state while on Catch-up,
        // pressing D-pad Down must again focus First Catchup (not "Fewest new").
        await tester.tapAt(const Offset(5, 5));
        await tester.pump();
        FocusManager.instance.rootScope.requestFocus();
        FocusManager.instance.applyFocusChangesIfNeeded();
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(firstTileNode.hasPrimaryFocus, isTrue);
        expect(DualScreenService.instance.focusedManga.value?.id, 301);
      },
    );

    testWidgets(
      'under GamepadNavigationHost, returning from reader keeps focused item before async refresh and advances to exact next item',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        DualScreenService.instance.reportFocusedManga(null);
        addTearDown(() => DualScreenService.instance.reportFocusedManga(null));

        final initialMangas = [
          for (var i = 0; i < 8; i++)
            _manga(
              401 + i,
              title: 'Catchup Series ${401 + i}',
              totalCount: 10,
              unreadCount: 1,
              lastReadAtSec: baseSec - 300 - i * 10,
              latestFetchedAtSec: baseSec - 30 - i,
            ),
        ];
        final libraryNotifier = ValueNotifier<List<MangaDto>>(initialMangas);

        final router = GoRouter(
          initialLocation: '/',
          routes: [
            ShellRoute(
              builder: (context, state, child) =>
                  GlobalShortcutHost(child: child),
              routes: [
                // The app pushes the reader above the branch navigator. Its
                // child route stays current while the outer shell disables tickers.
                ShellRoute(
                  builder: (_, _, child) => child,
                  routes: [
                    GoRoute(
                      path: '/',
                      builder: (context, state) =>
                          const Scaffold(body: CatchUpTab()),
                    ),
                  ],
                ),
                GoRoute(
                  path: '/reader/:mangaId',
                  builder: (context, state) => Scaffold(
                    body: Focus(
                      focusNode: FocusNode(debugLabel: 'reader-scroll'),
                      autofocus: true,
                      child: const Center(child: Text('Simulated Reader')),
                    ),
                  ),
                ),
              ],
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              libraryMangaListProvider.overrideWith(
                (ref) => _listenableValue(ref, libraryNotifier),
              ),
              catchUpNewChapterCountsProvider.overrideWith(
                (ref) async => const {},
              ),
            ],
            child: MaterialApp.router(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();

        FocusNode focusNodeForKey(String keyValue) => tester
            .widget<MangaCoverGridTile>(find.byKey(ValueKey(keyValue)))
            .focusNode!;

        // Enable controller/traditional mode via D-pad press, then move focus to 405 (row 2).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        focusNodeForKey('caught-405').requestFocus();
        await tester.pumpAndSettle();
        expect(DualScreenService.instance.focusedManga.value?.id, 405);

        // Push simulated reader route with 'reader-scroll' node focused.
        router.push('/reader/405');
        await tester.pumpAndSettle();
        expect(find.text('Simulated Reader'), findsOneWidget);

        // Press B on gamepad to pop back BEFORE libraryMangaListProvider refreshes.
        await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
        await tester.pumpAndSettle();

        // Must still hold 405 (GamepadNavigationHost must NOT jump to 401!).
        expect(focusNodeForKey('caught-405').hasPrimaryFocus, isTrue);
        expect(DualScreenService.instance.focusedManga.value?.id, 405);

        // Delayed server refresh arrives after pop with 405 caught up.
        libraryNotifier.value = [
          for (final m in initialMangas)
            if (m.id == 405)
              _manga(
                405,
                title: 'Catchup Series 405',
                totalCount: 10,
                unreadCount: 0,
                lastReadAtSec: baseSec - 5,
                latestFetchedAtSec: baseSec - 34,
              )
            else
              m,
        ];
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('caught-405')), findsNothing);
        expect(focusNodeForKey('caught-406').hasPrimaryFocus, isTrue);
        expect(DualScreenService.instance.focusedManga.value?.id, 406);
      },
    );

    testWidgets(
      'reading 1 of 2 new chapters keeps manga in Tier 1 and keeps selector on that manga',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        DualScreenService.instance.reportFocusedManga(null);
        addTearDown(() => DualScreenService.instance.reportFocusedManga(null));

        final m501 = _manga(
          501,
          title: 'One New',
          totalCount: 10,
          unreadCount: 1,
          lastReadAtSec: baseSec - 300,
          latestFetchedAtSec: baseSec - 30,
        );
        final m502 = _manga(
          502,
          title: 'Two New Target',
          totalCount: 12,
          unreadCount: 2,
          lastReadAtSec: baseSec - 400,
          latestFetchedAtSec: baseSec - 40,
        );
        final m503 = _manga(
          503,
          title: 'Three New',
          totalCount: 15,
          unreadCount: 3,
          lastReadAtSec: baseSec - 500,
          latestFetchedAtSec: baseSec - 50,
        );
        final m599 = _manga(
          599,
          title: 'Backlog Continue',
          totalCount: 25,
          unreadCount: 8,
          lastReadAtSec: baseSec - 600,
          latestFetchedAtSec: baseSec - 900,
        );

        final libraryNotifier = ValueNotifier<List<MangaDto>>([
          m501,
          m502,
          m503,
          m599,
        ]);
        final countsNotifier = ValueNotifier<Map<int, int>>({502: 2, 503: 3});

        final router = GoRouter(
          initialLocation: '/',
          routes: [
            ShellRoute(
              builder: (context, state, child) =>
                  GlobalShortcutHost(child: child),
              routes: [
                GoRoute(
                  path: '/',
                  builder: (context, state) => const Scaffold(body: CatchUpTab()),
                ),
                GoRoute(
                  path: '/reader/:mangaId',
                  builder: (context, state) => Scaffold(
                    body: Focus(
                      focusNode: FocusNode(debugLabel: 'reader-scroll'),
                      autofocus: true,
                      child: const Center(child: Text('Simulated Reader')),
                    ),
                  ),
                ),
              ],
            ),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              libraryMangaListProvider.overrideWith(
                (ref) => _listenableValue(ref, libraryNotifier),
              ),
              catchUpNewChapterCountsProvider.overrideWith(
                (ref) => _listenableValue(ref, countsNotifier),
              ),
            ],
            child: MaterialApp.router(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();

        FocusNode focusNodeForKey(String keyValue) => tester
            .widget<MangaCoverGridTile>(find.byKey(ValueKey(keyValue)))
            .focusNode!;

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        focusNodeForKey('caught-502').requestFocus();
        await tester.pumpAndSettle();
        expect(DualScreenService.instance.focusedManga.value?.id, 502);

        router.push('/reader/502');
        await tester.pumpAndSettle();

        await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
        await tester.pumpAndSettle();

        // User read 1 of 2 chapters (now 1 unread left, lastReadAt > latestFetchedAt).
        libraryNotifier.value = [
          m501,
          _manga(
            502,
            title: 'Two New Target',
            totalCount: 12,
            unreadCount: 1,
            lastReadAtSec: baseSec - 5,
            latestFetchedAtSec: baseSec - 40,
          ),
          m503,
          m599,
        ];
        countsNotifier.value = {503: 3};
        await tester.pumpAndSettle();

        // 502 remains in Tier 1 (not demoted to Continue reading) and stays focused!
        expect(find.byKey(const ValueKey('caught-502')), findsOneWidget);
        expect(find.byKey(const ValueKey('cont-502')), findsNothing);
        expect(focusNodeForKey('caught-502').hasPrimaryFocus, isTrue);
        expect(DualScreenService.instance.focusedManga.value?.id, 502);
      },
    );

    testWidgets(
      'scrolls off-screen target into view when a focused item moves to an off-screen row',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        DualScreenService.instance.reportFocusedManga(null);
        addTearDown(() => DualScreenService.instance.reportFocusedManga(null));
        addTearDown(() {
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic;
        });
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;

        // 30 Continue reading items sorted by unread count -> 630 is at the bottom.
        final initialMangas = [
          for (var i = 0; i < 30; i++)
            _manga(
              601 + i,
              title: 'Continue ${601 + i}',
              totalCount: 100,
              unreadCount: 10 + i,
              lastReadAtSec: baseSec - 100 - i,
              latestFetchedAtSec: baseSec - 1000,
            ),
        ];
        final libraryNotifier = ValueNotifier<List<MangaDto>>(initialMangas);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              libraryMangaListProvider.overrideWith(
                (ref) => _listenableValue(ref, libraryNotifier),
              ),
              catchUpNewChapterCountsProvider.overrideWith(
                (ref) async => const {},
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const Scaffold(body: CatchUpTab()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Scroll to the bottom so 630 is visible and 601 is off-screen above.
        final scrollable = tester.state<ScrollableState>(
          find
              .descendant(
                of: find.byKey(const PageStorageKey('catch-up-scroll')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
        await tester.pumpAndSettle();

        FocusNode focusNodeForKey(String keyValue) => tester
            .widget<MangaCoverGridTile>(find.byKey(ValueKey(keyValue)))
            .focusNode!;

        expect(find.byKey(const ValueKey('cont-601')), findsNothing);
        focusNodeForKey('cont-630').requestFocus();
        await tester.pumpAndSettle();
        expect(DualScreenService.instance.focusedManga.value?.id, 630);

        // 630 drops from 39 unread -> 1 unread, jumping to index 0 (off-screen above).
        libraryNotifier.value = [
          for (final m in initialMangas)
            if (m.id == 630)
              _manga(
                630,
                title: 'Continue 630',
                totalCount: 100,
                unreadCount: 1,
                lastReadAtSec: baseSec - 5,
                latestFetchedAtSec: baseSec - 1000,
              )
            else
              m,
        ];
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('cont-630')), findsOneWidget);
        expect(focusNodeForKey('cont-630').hasPrimaryFocus, isTrue);
        expect(DualScreenService.instance.focusedManga.value?.id, 630);
      },
    );
  });

  group('resolveCatchUpFocusTarget', () {
    CatchUpEntry entry(int id) => CatchUpEntry(
      manga: _manga(id, totalCount: 10, unreadCount: 1),
      newSinceLastRead: 1,
      oldUnread: 0,
      lastReadAt: null,
      latestFetchedAt: null,
    );

    test('moves forward when focused item disappears and falls back backward at end', () {
      final e1 = entry(1);
      final e2 = entry(2);
      final e3 = entry(3);

      // Middle removed (2) -> advances to 3
      expect(
        resolveCatchUpFocusTarget(
          previousOrderedIds: [1, 2, 3],
          previousFocusedMangaId: 2,
          nextEntries: [e1, e3],
        )?.manga.id,
        3,
      );

      // Multiple removed (2 and 3) -> still picks 4 ahead of falling back to 1
      final e4 = entry(4);
      expect(
        resolveCatchUpFocusTarget(
          previousOrderedIds: [1, 2, 3, 4],
          previousFocusedMangaId: 2,
          nextEntries: [e1, e4],
        )?.manga.id,
        4,
      );

      // Last item removed (3) -> falls back to 2
      expect(
        resolveCatchUpFocusTarget(
          previousOrderedIds: [1, 2, 3],
          previousFocusedMangaId: 3,
          nextEntries: [e1, e2],
        )?.manga.id,
        2,
      );

      // Retained item stays on itself
      expect(
        resolveCatchUpFocusTarget(
          previousOrderedIds: [1, 2, 3],
          previousFocusedMangaId: 2,
          nextEntries: [e3, e2, e1],
        )?.manga.id,
        2,
      );

      // Empty list returns null
      expect(
        resolveCatchUpFocusTarget(
          previousOrderedIds: [1],
          previousFocusedMangaId: 1,
          nextEntries: const [],
        ),
        isNull,
      );
    });
  });
}

T _listenableValue<T>(Ref ref, ValueNotifier<T> notifier) {
  void listener() => ref.invalidateSelf();
  notifier.addListener(listener);
  ref.onDispose(() => notifier.removeListener(listener));
  return notifier.value;
}

class _FakeCategoryController extends CategoryController {
  _FakeCategoryController(this._categories);

  final List<CategoryDto> _categories;

  @override
  Future<List<CategoryDto>?> build() async => _categories;
}
