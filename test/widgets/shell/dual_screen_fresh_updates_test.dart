// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/graphql/__generated__/fragment.graphql.dart';
import 'package:tsumiru/src/features/manga_book/domain/manga/manga_model.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/guided/dual_screen_controller.dart';
import 'package:tsumiru/src/graphql/__generated__/schema.graphql.dart';
import 'package:tsumiru/src/widgets/shell/navigation_shell_screen.dart';

MangaDto _manga(
  int id, {
  required int unreadCount,
  int? latestChapterId,
  int? fetchedAtSeconds,
  int? firstUnreadId,
  int? lastReadChapterId,
  bool lastReadIsRead = false,
}) => Fragment$MangaDto(
  id: id,
  title: 'Series $id',
  chapters: Fragment$MangaDto$chapters(totalCount: 20),
  genre: const [],
  initialized: true,
  meta: const [],
  sourceId: '1',
  status: Enum$MangaStatus.ONGOING,
  categories: Fragment$MangaDto$categories(nodes: const []),
  trackRecords: Fragment$MangaDto$trackRecords(nodes: const []),
  updateStrategy: Enum$UpdateStrategy.ALWAYS_UPDATE,
  url: '/manga/$id',
  latestFetchedChapter: latestChapterId != null && fetchedAtSeconds != null
      ? Fragment$MangaDto$latestFetchedChapter(
          id: latestChapterId,
          fetchedAt: '$fetchedAtSeconds',
        )
      : null,
  user: Fragment$MangaDto$user(
    bookmarkCount: 0,
    downloadCount: 0,
    inLibrary: true,
    inLibraryAt: '0',
    unreadCount: unreadCount,
    firstUnreadChapter: firstUnreadId != null
        ? Fragment$MangaDto$user$firstUnreadChapter(id: firstUnreadId)
        : null,
    lastReadChapter: lastReadChapterId != null
        ? Fragment$MangaDto$user$lastReadChapter(
            id: lastReadChapterId,
            user: Fragment$MangaDto$user$lastReadChapter$user(
              isRead: lastReadIsRead,
              lastPageRead: 0,
              lastReadAt: lastReadIsRead ? '1700000000' : '0',
            ),
          )
        : null,
  ),
);

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1760000000 * 1000);
  int ago(Duration d) => now.subtract(d).millisecondsSinceEpoch ~/ 1000;

  test('orders newest unread updates first and replaces read ones with next latest', () {
    final mangas = [
      // Caught up (unreadCount == 0) -> must be excluded even though newest
      _manga(
        1,
        unreadCount: 0,
        latestChapterId: 101,
        fetchedAtSeconds: ago(const Duration(minutes: 5)),
      ),
      // Latest chapter already read via lastReadChapter -> must be excluded
      _manga(
        2,
        unreadCount: 3,
        latestChapterId: 201,
        fetchedAtSeconds: ago(const Duration(minutes: 10)),
        lastReadChapterId: 201,
        lastReadIsRead: true,
      ),
      // Latest chapter already read via readingHistory -> must be excluded
      _manga(
        3,
        unreadCount: 2,
        latestChapterId: 301,
        fetchedAtSeconds: ago(const Duration(minutes: 15)),
      ),
      // Active unread updates (should take slots 1, 2, 3)
      _manga(
        4,
        unreadCount: 1,
        latestChapterId: 401,
        fetchedAtSeconds: ago(const Duration(minutes: 30)),
      ),
      _manga(
        5,
        unreadCount: 4,
        latestChapterId: 505,
        firstUnreadId: 502,
        fetchedAtSeconds: ago(const Duration(hours: 3)),
      ),
      _manga(
        6,
        unreadCount: 2,
        latestChapterId: 602,
        fetchedAtSeconds: ago(const Duration(days: 1)),
      ),
      // 4th eligible -> slides in only when one of 4/5/6 is read
      _manga(
        7,
        unreadCount: 1,
        latestChapterId: 701,
        fetchedAtSeconds: ago(const Duration(days: 3)),
      ),
    ];

    final initial = buildDualScreenFreshUpdates(
      libraryMangas: mangas,
      readChapterIds: const {301},
      now: now,
    );

    expect(initial.map((e) => e.mangaId), [4, 5, 6]);
    // 1 unread -> jumps directly to latest chapter
    expect(initial[0].chapterId, 401);
    expect(initial[0].updatedLabel, '30m ago');
    // Multi-unread with firstUnreadChapter -> jumps directly to first unread
    expect(initial[1].chapterId, 502);
    expect(initial[1].updatedLabel, '3h ago');
    // Multi-unread without firstUnreadChapter -> opens manga details (null chapterId)
    expect(initial[2].chapterId, isNull);
    expect(initial[2].updatedLabel, 'Yesterday');

    // Reading chapter 401 removes Series 4 and promotes Series 7 into slot 3
    final afterReading4 = buildDualScreenFreshUpdates(
      libraryMangas: mangas,
      readChapterIds: const {301, 401},
      now: now,
    );
    expect(afterReading4.map((e) => e.mangaId), [5, 6, 7]);
    expect(afterReading4[2].updatedLabel, '3d ago');
  });

  test('DownloadBatchTracker tracks overall batch progress and resets when empty', () {
    final tracker = DownloadBatchTracker();

    // 4 chapters queued, first chapter at 50% -> 0.5 / 4 = 0.125
    final step1 = tracker.update(
      currentIds: const {10, 11, 12, 13},
      currentChapterProgress: 0.5,
    );
    expect(step1.completed, 0);
    expect(step1.total, 4);
    expect(step1.overallProgress, closeTo(0.125, 0.001));

    // Chapter 10 finishes, chapter 11 is at 60% -> (1 + 0.6) / 4 = 0.40
    final step2 = tracker.update(
      currentIds: const {11, 12, 13},
      currentChapterProgress: 0.6,
    );
    expect(step2.completed, 1);
    expect(step2.total, 4);
    expect(step2.overallProgress, closeTo(0.40, 0.001));

    // New chapter 14 added mid-batch while 11 finished -> 2 done, 3 left = 5 total
    final step3 = tracker.update(
      currentIds: const {12, 13, 14},
      currentChapterProgress: 0.5,
    );
    expect(step3.completed, 2);
    expect(step3.total, 5);
    expect(step3.overallProgress, closeTo(0.50, 0.001));

    // Queue empties -> resets cleanly
    final done = tracker.update(
      currentIds: const {},
      currentChapterProgress: 0.0,
    );
    expect(done.completed, 0);
    expect(done.total, 0);
    expect(done.overallProgress, 0.0);
  });
}
