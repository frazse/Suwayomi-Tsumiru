// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tsumiru/src/features/library/presentation/library/controller/library_manga_list.dart';
import 'package:tsumiru/src/features/manga_book/data/manga_book/manga_book_repository.dart';
import 'package:tsumiru/src/features/manga_book/data/updates/updates_repository.dart';
import 'package:tsumiru/src/features/manga_book/domain/chapter/chapter_model.dart';
import 'package:tsumiru/src/features/manga_book/domain/chapter/graphql/__generated__/fragment.graphql.dart';
import 'package:tsumiru/src/features/manga_book/domain/chapter_batch/chapter_batch_model.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/graphql/__generated__/fragment.graphql.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/manga_model.dart';
import 'package:tsumiru/src/features/manga_book/domain/updates/updates_filter.dart';
import 'package:tsumiru/src/features/manga_book/presentation/updates/controller/catch_up_controller.dart';
import 'package:tsumiru/src/features/manga_book/presentation/updates/controller/scanlator_auto_read_controller.dart';
import 'package:tsumiru/src/features/manga_book/presentation/updates/widgets/auto_read_tab.dart';
import 'package:tsumiru/src/global_providers/global_providers.dart';
import 'package:tsumiru/src/graphql/__generated__/schema.graphql.dart';
import 'package:tsumiru/src/l10n/generated/app_localizations.dart';

class _FakeMangaBookRepository implements MangaBookRepository {
  final List<ChapterBatch> bulkCalls = [];
  Map<int, List<ChapterDto>> storedChaptersByManga = {};

  @override
  Future<void> modifyBulkChapters(ChapterBatch batch) async {
    bulkCalls.add(batch);
  }

  @override
  Future<List<ChapterDto>?> getStoredChapterList(int mangaId) async =>
      storedChaptersByManga[mangaId];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeUpdatesRepository implements UpdatesRepository {
  UpdatesPage? nextUnreadPage;

  @override
  Future<UpdatesPage?> getRecentChaptersPage({
    int pageNo = 0,
    UpdatesFilter filter = kNoUpdatesFilter,
  }) async => pageNo == 0
      ? nextUnreadPage
      : (nodes: const <ChapterWithMangaDto>[], hasNextPage: false);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

ChapterDto _ch({
  required int id,
  required int mangaId,
  required double number,
  required String scanlator,
  bool isRead = false,
  int sourceOrder = 0,
}) => ChapterDto(
  id: id,
  mangaId: mangaId,
  name: 'Chapter $number',
  chapterNumber: number,
  sourceOrder: sourceOrder,
  pageCount: 10,
  fetchedAt: '1000',
  uploadDate: '1000',
  url: '',
  scanlator: scanlator,
  meta: const [],
  user: Fragment$ChapterDto$user(
    isRead: isRead,
    isBookmarked: false,
    isDownloaded: false,
    lastPageRead: 0,
    lastReadAt: '0',
  ),
);

MangaDto _manga(int id, String title) => Fragment$MangaDto(
  id: id,
  title: title,
  chapters: Fragment$MangaDto$chapters(totalCount: 2),
  genre: const [],
  initialized: true,
  meta: const [],
  sourceId: '1',
  status: Enum$MangaStatus.ONGOING,
  categories: Fragment$MangaDto$categories(nodes: const []),
  trackRecords: Fragment$MangaDto$trackRecords(nodes: const []),
  updateStrategy: Enum$UpdateStrategy.ALWAYS_UPDATE,
  url: '/manga/$id',
  user: Fragment$MangaDto$user(
    bookmarkCount: 0,
    downloadCount: 0,
    inLibrary: true,
    inLibraryAt: '0',
    unreadCount: 1,
  ),
);

ChapterWithMangaDto _updateRow({
  required int id,
  required MangaDto manga,
  required double number,
  required String scanlator,
  String fetchedAt = '2000',
}) => ChapterWithMangaDto(
  id: id,
  mangaId: manga.id,
  name: 'Chapter $number',
  chapterNumber: number,
  sourceOrder: id,
  pageCount: 10,
  fetchedAt: fetchedAt,
  uploadDate: fetchedAt,
  url: '',
  scanlator: scanlator,
  meta: const [],
  user: Fragment$ChapterWithMangaDto$user(
    isRead: false,
    isBookmarked: false,
    isDownloaded: false,
    lastPageRead: 0,
    lastReadAt: '0',
  ),
  manga: Fragment$MangaBaseDto(
    id: manga.id,
    title: manga.title,
    url: manga.url,
    sourceId: manga.sourceId,
    genre: manga.genre,
    initialized: manga.initialized,
    status: manga.status,
    updateStrategy: manga.updateStrategy,
    meta: const [],
    user: Fragment$MangaBaseDto$user(
      inLibrary: true,
      inLibraryAt: '0',
      unreadCount: 1,
    ),
  ),
);

void main() {
  test('reconcileChaptersForManga logs matches and undo prevents re-marking', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repo = _FakeMangaBookRepository();
    final updatesRepo = _FakeUpdatesRepository();

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        mangaBookRepositoryProvider.overrideWithValue(repo),
        updatesRepositoryProvider.overrideWithValue(updatesRepo),
        libraryMangaListProvider.overrideWithValue(
          AsyncData([_manga(10, 'Test Manga')]),
        ),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(scanlatorAutoReadProvider.notifier);
    final chapters = [
      _ch(id: 101, mangaId: 10, number: 50, scanlator: 'Scan A', isRead: true),
      _ch(id: 102, mangaId: 10, number: 50, scanlator: 'Scan B', isRead: false),
    ];

    final marked = await notifier.reconcileChaptersForManga(
      mangaId: 10,
      chapters: chapters,
    );
    expect(marked, [102]);
    expect(repo.bulkCalls.length, 1);
    expect(repo.bulkCalls.single.ids, [102]);
    expect(repo.bulkCalls.single.patch.isRead, isTrue);

    var state = container.read(scanlatorAutoReadProvider);
    expect(state.entries.length, 1);
    expect(state.activeCount, 1);
    expect(state.entries.single.mangaTitle, 'Test Manga');
    expect(state.entries.single.matchedSummary, 'Ch. 50 · Scan A');
    expect(state.entries.single.matchKind.name, 'exactNumber');

    // Undo marks unread and blocks future auto-reconciliation for chapter 102.
    final ok = await notifier.undoEntry(state.entries.single);
    expect(ok, isTrue);
    expect(repo.bulkCalls.last.ids, [102]);
    expect(repo.bulkCalls.last.patch.isRead, isFalse);

    state = container.read(scanlatorAutoReadProvider);
    expect(state.activeCount, 0);
    expect(state.entries.single.undone, isTrue);
    expect(state.undoneChapterIds, contains(102));

    // Running reconcile again must skip undone chapter 102.
    final secondPass = await notifier.reconcileChaptersForManga(
      mangaId: 10,
      chapters: chapters,
    );
    expect(secondPass, isEmpty);
    expect(repo.bulkCalls.length, 2);
  });

  test('reconcileAfterLibraryUpdate scans touched manga and bumps revision', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repo = _FakeMangaBookRepository();
    final updatesRepo = _FakeUpdatesRepository();
    final manga = _manga(20, 'Split Series');

    updatesRepo.nextUnreadPage = (
      nodes: [
        _updateRow(id: 202, manga: manga, number: 2.1, scanlator: 'Scan B'),
      ],
      hasNextPage: false,
    );
    repo.storedChaptersByManga[20] = [
      _ch(id: 201, mangaId: 20, number: 2, scanlator: 'Scan A', isRead: true),
      _ch(id: 202, mangaId: 20, number: 2.1, scanlator: 'Scan B', isRead: false),
    ];

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        mangaBookRepositoryProvider.overrideWithValue(repo),
        updatesRepositoryProvider.overrideWithValue(updatesRepo),
        libraryMangaListProvider.overrideWithValue(AsyncData([manga])),
      ],
    );
    addTearDown(container.dispose);

    final markedCount = await container
        .read(scanlatorAutoReadProvider.notifier)
        .reconcileAfterLibraryUpdate();
    expect(markedCount, 1);
    expect(container.read(scanlatorAutoReadRevisionProvider), 1);
    final entries = container.read(scanlatorAutoReadProvider).entries;
    expect(entries.length, 1);
    expect(entries.single.chapterId, 202);
    expect(entries.single.matchedSummary, 'Ch. 2 · Scan A');
  });

  testWidgets('AutoReadTab displays logged entries and supports Undo', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repo = _FakeMangaBookRepository();
    final updatesRepo = _FakeUpdatesRepository();

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        mangaBookRepositoryProvider.overrideWithValue(repo),
        updatesRepositoryProvider.overrideWithValue(updatesRepo),
        libraryMangaListProvider.overrideWithValue(
          AsyncData([_manga(30, 'Logged Manga')]),
        ),
        catchUpNewChapterCountsProvider.overrideWithValue(const AsyncData({})),
      ],
    );
    addTearDown(container.dispose);

    await container
        .read(scanlatorAutoReadProvider.notifier)
        .reconcileChaptersForManga(
          mangaId: 30,
          chapters: [
            _ch(id: 301, mangaId: 30, number: 50, scanlator: 'Scan A', isRead: true),
            _ch(id: 302, mangaId: 30, number: 50, scanlator: 'Scan B', isRead: false),
          ],
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: AutoReadTab()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Logged Manga'), findsOneWidget);
    expect(find.text('Ch. 50 · Scan B'), findsOneWidget);
    expect(find.text('Matched: Ch. 50 · Scan A'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    // Relative time string should format as "Just now", never "Jan 21, 1970".
    expect(find.text('Just now'), findsOneWidget);
    expect(find.textContaining('1970'), findsNothing);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    expect(find.text('Undone'), findsOneWidget);
    expect(find.text('Re-apply'), findsOneWidget);
  });

  test('scanLibraryDuplicates scans manga with bulk-read chapters even when lastReadChapter is null', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repo = _FakeMangaBookRepository();
    final updatesRepo = _FakeUpdatesRepository();
    final manga = _manga(40, 'Bulk Read Series');

    repo.storedChaptersByManga[40] = [
      _ch(id: 401, mangaId: 40, number: 5, scanlator: 'Scan A', isRead: true),
      _ch(id: 402, mangaId: 40, number: 5, scanlator: 'Scan B', isRead: false),
    ];

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        mangaBookRepositoryProvider.overrideWithValue(repo),
        updatesRepositoryProvider.overrideWithValue(updatesRepo),
        libraryMangaListProvider.overrideWithValue(AsyncData([manga])),
      ],
    );
    addTearDown(container.dispose);

    final markedCount = await container
        .read(scanlatorAutoReadProvider.notifier)
        .scanLibraryDuplicates();
    expect(markedCount, 1);
    expect(repo.bulkCalls.single.ids, [402]);
  });
}
