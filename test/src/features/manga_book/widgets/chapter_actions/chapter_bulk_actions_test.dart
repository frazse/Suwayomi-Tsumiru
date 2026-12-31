// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:graphql/client.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tsumiru/src/features/account/data/account_providers.dart';
import 'package:tsumiru/src/features/account/domain/account_access.dart';
import 'package:tsumiru/src/features/auth/data/auth_credentials_store.dart';
import 'package:tsumiru/src/features/manga_book/data/downloads/downloads_repository.dart';
import 'package:tsumiru/src/features/manga_book/data/manga_book/manga_book_repository.dart';
import 'package:tsumiru/src/features/manga_book/domain/chapter_batch/chapter_batch_model.dart';
import 'package:tsumiru/src/features/manga_book/widgets/chapter_actions/chapter_bulk_actions.dart';
import 'package:tsumiru/src/features/offline/data/chapter_download_engine.dart';
import 'package:tsumiru/src/features/offline/data/offline_background_downloads.dart';
import 'package:tsumiru/src/features/offline/data/offline_database.dart';
import 'package:tsumiru/src/features/offline/data/offline_download_coordinator.dart';
import 'package:tsumiru/src/features/offline/data/offline_download_providers.dart';
import 'package:tsumiru/src/features/offline/data/offline_dto_mappers.dart';
import 'package:tsumiru/src/features/offline/data/offline_paths.dart';
import 'package:tsumiru/src/features/offline/data/offline_repository.dart';
import 'package:tsumiru/src/global_providers/global_providers.dart';
import 'package:tsumiru/src/l10n/generated/app_localizations.dart';

import '../../../../../helpers/fake_page_store.dart';
import '../../../../../helpers/legacy_account_access.dart';
import '../../../../../helpers/offline_test_db.dart';

GraphQLClient _dummyClient() =>
    GraphQLClient(link: HttpLink('http://localhost:0'), cache: GraphQLCache());

class _SpyDownloadsRepository extends DownloadsRepository {
  _SpyDownloadsRepository({this.gate})
    : super(
        _dummyClient(),
        _dummyClient(),
        permissions: legacyAccountPermissions,
      );

  final Completer<void>? gate;
  final batches = <List<int>>[];

  @override
  Future<void> addChaptersBatchToDownloadQueue(List<int> chapterIds) async {
    batches.add(List<int>.from(chapterIds));
    if (gate != null) await gate!.future;
  }
}

class _UnreachableBook extends MangaBookRepository {
  _UnreachableBook()
    : super(
        GraphQLClient(
          link: HttpLink('http://localhost:0'),
          cache: GraphQLCache(),
        ),
      );

  final puts = <({int id, ChapterChange patch})>[];

  @override
  Future<void> putChapter({
    required int chapterId,
    required ChapterChange patch,
  }) async {
    puts.add((id: chapterId, patch: patch));
    throw Exception('server unreachable');
  }
}

class _Session extends AuthCredentialsStore {
  @override
  Future<AuthCredentialsState> build() async =>
      const AuthCredentialsState.empty();
}

void main() {
  testWidgets(
    'bulk bookmark writes locally and stays queued when the server fails',
    (tester) async {
      await tester.runAsync(() async {
        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferences.setMockInitialValues({});
        final preferences = await SharedPreferences.getInstance();
        final db = testOfflineDatabase();
        for (final id in [1, 2]) {
          await db.upsertChapterMetadata(
            id: id,
            mangaId: 1,
            name: 'Chapter $id',
            chapterIndex: id,
            chapterNumber: id.toDouble(),
            isRead: false,
            lastPageRead: 0,
            isBookmarked: false,
            serverIsDownloaded: true,
            pageCount: 4,
            updatedAt: DateTime(2026),
          );
        }
        final book = _UnreachableBook();
        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            offlineActiveProvider.overrideWithValue(true),
            offlineDatabaseProvider.overrideWithValue(db),
            mangaBookRepositoryProvider.overrideWithValue(book),
            authCredentialsStoreProvider.overrideWith(_Session.new),
          ],
        );
        await container.read(authCredentialsStoreProvider.future);
        late WidgetRef ref;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Consumer(
                builder: (context, widgetRef, child) {
                  ref = widgetRef;
                  return const SizedBox();
                },
              ),
            ),
          ),
        );

        final chapters = [
          for (final id in [1, 2])
            offlineChapterToDto((await db.chapterById(id))!),
        ];
        await setChaptersBookmark(
          ref: ref,
          chapters: chapters,
          isBookmarked: true,
          refresh: (_) async {},
        );

        // The local catalogue is authoritative; the failed push leaves the
        // rows dirty for the next sync.
        for (final id in [1, 2]) {
          final row = (await db.chapterById(id))!;
          expect(row.isBookmarked, isTrue, reason: 'chapter $id local');
          expect(row.bookmarkDirty, isTrue, reason: 'chapter $id dirty');
        }
        expect([for (final p in book.puts) p.id], [1, 2]);
        expect(book.puts.every((p) => p.patch.isBookmarked == true), isTrue);

        await tester.pumpWidget(const SizedBox());
        container.dispose();
        await db.close();
      });
    },
  );

  test(
    'chaptersInReadingOrder orders newest-first selections from first chapter to latest',
    () async {
      final db = testOfflineDatabase();
      addTearDown(db.close);
      for (final i in [1, 2, 3, 4]) {
        await db.upsertChapterMetadata(
          id: i,
          mangaId: 1,
          name: 'Chapter $i',
          chapterIndex: i,
          chapterNumber: i.toDouble(),
          isRead: false,
          lastPageRead: 0,
          isBookmarked: false,
          serverIsDownloaded: false,
          pageCount: 10,
          updatedAt: DateTime(2026),
        );
      }
      // Simulate selecting all chapters from a newest-first list: 4, 3, 2, 1.
      final descending = [
        for (final id in [4, 3, 2, 1])
          offlineChapterToDto((await db.chapterById(id))!),
      ];
      final ordered = chaptersInReadingOrder(descending);
      expect([for (final c in ordered) c.id], [1, 2, 3, 4]);
    },
  );

  testWidgets(
    'keepChaptersOffline sends one batched server request in reading order and completes even if the page is left immediately',
    (tester) async {
      await tester.runAsync(() async {
        OfflineDownloadCoordinator.resetSharedStateForTest();
        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferences.setMockInitialValues({});
        final preferences = await SharedPreferences.getInstance();
        final db = testOfflineDatabase();
        final store = FakePageStore();

        for (final id in [1, 2, 3, 4]) {
          await db.upsertChapterMetadata(
            id: id,
            mangaId: 10,
            name: 'Chapter $id',
            chapterIndex: id,
            chapterNumber: id.toDouble(),
            isRead: false,
            lastPageRead: 0,
            isBookmarked: false,
            serverIsDownloaded: false,
            pageCount: 12,
            updatedAt: DateTime(2026),
          );
        }

        await db.upsertMangaMetadata(
          id: 10,
          title: 'Remote series',
          sourceId: '123',
          updatedAt: DateTime.now(),
        );
        final gate = Completer<void>();
        final spyDownloads = _SpyDownloadsRepository(gate: gate);
        var startCalls = 0;
        final coordinator = OfflineDownloadCoordinator(
          db: db,
          engine: ChapterDownloadEngine(
            fetchPage: (_) async => throw UnimplementedError(),
            writePage: store,
            refreshAuth: () async => false,
          ),
          store: store,
          resolvePages: (_) async => const [],
        );

        final container = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            offlineEnabledProvider.overrideWithValue(true),
            offlineActiveProvider.overrideWithValue(true),
            offlineDatabaseProvider.overrideWithValue(db),
            offlinePathsProvider.overrideWithValue(
              const OfflinePaths('/tmp/tsumiru-test'),
            ),
            offlinePageStoreProvider.overrideWithValue(store),
            offlineDownloadCoordinatorProvider.overrideWithValue(coordinator),
            downloadsRepositoryProvider.overrideWithValue(spyDownloads),
            authCredentialsStoreProvider.overrideWith(_Session.new),
            refreshAccountAccessProvider.overrideWithValue(
              () async => AccountAccess(
                capability: AccountCapability.unsupported,
              ),
            ),
            downloadStarterProvider.overrideWithValue(
              ({bool userInitiated = false}) async => startCalls++,
            ),
          ],
        );
        await container.read(authCredentialsStoreProvider.future);

        late BuildContext pageContext;
        late WidgetRef pageRef;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Consumer(
                builder: (context, widgetRef, _) {
                  pageContext = context;
                  pageRef = widgetRef;
                  return const SizedBox();
                },
              ),
            ),
          ),
        );

        // Select newest-first (4, 3, 2, 1) just like MangaDetailsScreen.
        final descending = [
          for (final id in [4, 3, 2, 1])
            offlineChapterToDto((await db.chapterById(id))!),
        ];

        final pending = keepChaptersOffline(
          context: pageContext,
          ref: pageRef,
          chapters: descending,
          refresh: (_) async {},
        );

        // Wait until the single batched server enqueue call starts, then
        // immediately unmount the manga page while queueing is still in flight.
        while (spyDownloads.batches.isEmpty) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: SizedBox()),
          ),
        );
        expect(pageContext.mounted, isFalse);

        // Release the network call and verify the background batch finishes cleanly.
        gate.complete();
        await pending;

        expect(
          spyDownloads.batches,
          [
            [1, 2, 3, 4],
          ],
          reason:
              'should enqueue all chapters in ONE batch in earliest-first order',
        );
        expect(startCalls, 1);
        for (final id in [1, 2, 3, 4]) {
          final row = (await db.chapterById(id))!;
          expect(row.pinned, isTrue, reason: 'chapter $id should be pinned');
          expect(
            row.deviceState,
            OfflineDeviceState.queued,
            reason: 'chapter $id should be queued locally',
          );
        }

        await tester.pumpWidget(const SizedBox());
        container.dispose();
        await db.close();
      });
    },
  );
}
