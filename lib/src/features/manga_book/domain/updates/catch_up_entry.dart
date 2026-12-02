// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import '../../../../utils/extensions/custom_extensions.dart';
import '../../../browse_center/domain/content_rating.dart';
import '../../../library/domain/category/category_model.dart';
import '../../../library/domain/library_search_query.dart';
import '../manga/manga_model.dart';

enum CatchUpSortMode {
  fewestNew('Fewest new'),
  mostNew('Most new'),
  recentlyRead('Recently read');

  const CatchUpSortMode(this.label);

  final String label;

  CatchUpSortMode get next => switch (this) {
    CatchUpSortMode.fewestNew => CatchUpSortMode.mostNew,
    CatchUpSortMode.mostNew => CatchUpSortMode.recentlyRead,
    CatchUpSortMode.recentlyRead => CatchUpSortMode.fewestNew,
  };

  static CatchUpSortMode fromStorage(String? raw) {
    if (raw == null || raw.isEmpty) return CatchUpSortMode.fewestNew;
    for (final mode in values) {
      if (mode.name == raw) return mode;
    }
    return CatchUpSortMode.fewestNew;
  }
}

const _defaultExcludedCategoryTokens = {
  'isfa',
  'nsfw',
  'hentai',
  'adult',
  '18+',
  'smut',
  'ecchi',
  'lewd',
  'erotica',
  'porn',
  'pornographic',
};

/// Returns true if a category name looks like a dedicated adult/NSFW bucket
/// (e.g. "ISFA", "NSFW", "18+", "Hentai").
bool isAdultCategoryName(String name) {
  final normalized = name.trim().toLowerCase();
  if (normalized.isEmpty) return false;
  if (_defaultExcludedCategoryTokens.contains(normalized)) return true;
  final words = normalized.split(RegExp(r'[^a-z0-9+]+'));
  return words.any((w) => _defaultExcludedCategoryTokens.contains(w));
}

/// Effective category IDs for [manga], falling back to [defaultCategoryId]
/// when the manga has no explicit category assigned.
Set<int> effectiveMangaCategoryIds(
  MangaDto manga, {
  int? defaultCategoryId = 0,
}) {
  final ids = <int>{
    for (final node in manga.categories.nodes) node.id,
  };
  if (ids.isEmpty && defaultCategoryId != null) {
    ids.add(defaultCategoryId);
  }
  return ids;
}

/// Returns true if [manga] should be included in Catch-up given
/// [excludedCategoryIds]. When a manga belongs to multiple categories, it is
/// included as long as at least one of its categories is not excluded (or if it
/// has no categories and [defaultCategoryId] is not excluded).
bool mangaMatchesCatchUpCategories(
  MangaDto manga, {
  Set<int> excludedCategoryIds = const {},
  int? defaultCategoryId = 0,
}) {
  if (excludedCategoryIds.isEmpty) return true;
  final ids = effectiveMangaCategoryIds(
    manga,
    defaultCategoryId: defaultCategoryId,
  );
  if (ids.isEmpty) return true;
  return ids.any((id) => !excludedCategoryIds.contains(id));
}

/// Identifies categories that should be excluded by default in Catch-up:
/// hidden categories, categories whose name matches adult/NSFW markers
/// (including "ISFA"), or non-empty categories where every series is adult.
bool isDefaultExcludedCatchUpCategory(
  CategoryDto category, {
  List<MangaDto> libraryMangas = const [],
  int? defaultCategoryId = 0,
}) {
  if (category.isHidden) return true;
  if (isAdultCategoryName(category.name)) return true;
  if (libraryMangas.isEmpty) return false;
  var countInCategory = 0;
  for (final manga in libraryMangas) {
    final ids = effectiveMangaCategoryIds(
      manga,
      defaultCategoryId: defaultCategoryId,
    );
    if (!ids.contains(category.id)) continue;
    countInCategory++;
    if (!isAdultManga(manga.source?.contentWarning, manga.genre)) {
      return false;
    }
  }
  return countInCategory > 0;
}

Set<int> computeDefaultExcludedCatchUpCategoryIds(
  List<CategoryDto> categories, {
  List<MangaDto> libraryMangas = const [],
  int? defaultCategoryId = 0,
}) {
  return {
    for (final category in categories)
      if (isDefaultExcludedCatchUpCategory(
        category,
        libraryMangas: libraryMangas,
        defaultCategoryId: defaultCategoryId,
      ))
        category.id,
  };
}

/// Only recently paused chapters on nearly-caught-up series remain pinned in
/// Tier 1 so abandoned chapters from long ago or large backlogs stay in
/// Continue reading.
const kCatchUpInProgressMaxAge = Duration(days: 7);
const kCatchUpInProgressMaxUnread = 3;

class CatchUpEntry {
  const CatchUpEntry({
    required this.manga,
    required this.newSinceLastRead,
    required this.oldUnread,
    required this.lastReadAt,
    required this.latestFetchedAt,
    this.isInProgress = false,
    this.isRecentInProgress = false,
    this.inProgressPage,
  });

  final MangaDto manga;
  final int newSinceLastRead;
  final int oldUnread;
  final DateTime? lastReadAt;
  final DateTime? latestFetchedAt;
  final bool isInProgress;
  final bool isRecentInProgress;
  final int? inProgressPage;

  bool get wasCaughtUpBeforeNewReleases =>
      newSinceLastRead > 0 && oldUnread == 0;

  bool get isCaughtUpOrInProgress =>
      isRecentInProgress || wasCaughtUpBeforeNewReleases;
}

typedef CatchUpSectionsResult = ({
  List<CatchUpEntry> caughtUpNewReleases,
  List<CatchUpEntry> continueReading,
});

/// Returns true if [mangaId] is currently present in either Catch-up tier.
bool catchUpContainsManga(CatchUpSectionsResult sections, int mangaId) =>
    sections.caughtUpNewReleases.any((e) => e.manga.id == mangaId) ||
    sections.continueReading.any((e) => e.manga.id == mangaId);

/// Resolves which [CatchUpEntry] should hold focus after the Catch-up list
/// updates.
///
/// - If [previousFocusedMangaId] is null or [nextEntries] is empty, returns `null`.
/// - If [previousFocusedMangaId] still exists in [nextEntries], keeps focus on
///   that series (with its refreshed [CatchUpEntry]).
/// - If [previousFocusedMangaId] disappeared from Catch-up, advances forward
///   from its prior slot in [previousOrderedIds] to the next surviving entry
///   (or walks backward to the nearest preceding surviving entry when it was at
///   the end of the list).
CatchUpEntry? resolveCatchUpFocusTarget({
  required List<int> previousOrderedIds,
  required int? previousFocusedMangaId,
  required List<CatchUpEntry> nextEntries,
}) {
  if (previousFocusedMangaId == null || nextEntries.isEmpty) return null;
  final nextById = <int, CatchUpEntry>{
    for (final entry in nextEntries) entry.manga.id: entry,
  };
  final retained = nextById[previousFocusedMangaId];
  if (retained != null) return retained;

  final oldIndex = previousOrderedIds.indexOf(previousFocusedMangaId);
  if (oldIndex >= 0) {
    for (var i = oldIndex + 1; i < previousOrderedIds.length; i++) {
      final candidate = nextById[previousOrderedIds[i]];
      if (candidate != null) return candidate;
    }
    for (var i = oldIndex - 1; i >= 0; i--) {
      final candidate = nextById[previousOrderedIds[i]];
      if (candidate != null) return candidate;
    }
  }
  return nextEntries.first;
}

/// Returns library manga that need an exact server-side chapter count because
/// they have >1 unread chapter and at least one chapter fetched after `lastReadAt`.
List<MangaDto> multiUnreadNewReleaseCandidates(
  List<MangaDto> mangas, {
  Set<int> excludedCategoryIds = const {},
  int? defaultCategoryId = 0,
  Map<int, DateTime> baselineLastReadAt = const {},
}) {
  final result = <MangaDto>[];
  for (final manga in mangas) {
    if (manga.user.unreadCount <= 1) continue;
    if (!manga.hasStartedReading) continue;
    if (!mangaMatchesCatchUpCategories(
      manga,
      excludedCategoryIds: excludedCategoryIds,
      defaultCategoryId: defaultCategoryId,
    )) {
      continue;
    }
    final rawLastReadAt =
        manga.user.lastReadChapter?.user.lastReadAt.parseTimestamp;
    final baseline = baselineLastReadAt[manga.id];
    final lastReadAt =
        (baseline != null &&
            (rawLastReadAt == null || baseline.isBefore(rawLastReadAt)))
        ? baseline
        : rawLastReadAt;
    final latestFetchedAt = manga.latestFetchedChapter?.fetchedAt.parseTimestamp;
    if (lastReadAt == null || latestFetchedAt == null) continue;
    if (latestFetchedAt.isAfter(lastReadAt)) {
      result.add(manga);
    }
  }
  return result;
}

/// Splits started, unread library manga into:
/// 1. `caughtUpNewReleases`: series where the user either recently paused
///    mid-chapter (`!lastRead.user.isRead && lastPageRead > 0` within
///    [inProgressMaxAge] and with `<= inProgressMaxUnread` unread chapters),
///    or had read all available chapters before new chapter(s) dropped
///    (`newSinceLastRead > 0` and `oldUnread == 0`). Sorted by [sortMode].
/// 2. `continueReading`: started series that still had older unread chapters
///    before any new releases (`oldUnread > 0` or no new releases, including
///    older abandoned or high-backlog in-progress series). Sorted by fewest
///    unread chapters first (`1 unread` -> `100 unread`).
CatchUpSectionsResult buildCatchUpSections({
  required List<MangaDto> libraryMangas,
  Map<int, int> newChaptersSinceLastRead = const {},
  CatchUpSortMode sortMode = CatchUpSortMode.fewestNew,
  Set<int> excludedCategoryIds = const {},
  int? defaultCategoryId = 0,
  String? query,
  Map<int, String> trackerNames = const {},
  DateTime? now,
  Duration inProgressMaxAge = kCatchUpInProgressMaxAge,
  int inProgressMaxUnread = kCatchUpInProgressMaxUnread,
  Map<int, DateTime> baselineLastReadAt = const {},
}) {
  final clock = now ?? DateTime.now();
  final inProgressCutoff = clock.subtract(inProgressMaxAge);

  final trimmedQuery = query?.trim();
  final parsedQuery = trimmedQuery != null && trimmedQuery.isNotEmpty
      ? LibrarySearchQuery.parse(trimmedQuery)
      : null;

  final caughtUp = <CatchUpEntry>[];
  final continueReading = <CatchUpEntry>[];

  for (final manga in libraryMangas) {
    final unread = manga.user.unreadCount;
    if (unread <= 0) continue;
    if (!manga.hasStartedReading) continue;
    if (!mangaMatchesCatchUpCategories(
      manga,
      excludedCategoryIds: excludedCategoryIds,
      defaultCategoryId: defaultCategoryId,
    )) {
      continue;
    }
    if (parsedQuery != null &&
        !parsedQuery.matches(manga.filterFields(trackerNames))) {
      continue;
    }

    final lastRead = manga.user.lastReadChapter;
    final lastReadAt = lastRead?.user.lastReadAt.parseTimestamp;
    final baseline = baselineLastReadAt[manga.id];
    final effectiveLastReadAt =
        (baseline != null &&
            (lastReadAt == null || baseline.isBefore(lastReadAt)))
        ? baseline
        : lastReadAt;
    final latestFetchedAt = manga.latestFetchedChapter?.fetchedAt.parseTimestamp;
    final isInProgress =
        lastRead != null &&
        !lastRead.user.isRead &&
        lastRead.user.lastPageRead > 0;
    final isRecentInProgress =
        isInProgress &&
        unread <= inProgressMaxUnread &&
        lastReadAt != null &&
        !lastReadAt.isBefore(inProgressCutoff);
    final inProgressPage = isInProgress ? lastRead.user.lastPageRead + 1 : null;

    final int newSinceLastRead;
    if (newChaptersSinceLastRead.containsKey(manga.id)) {
      newSinceLastRead = newChaptersSinceLastRead[manga.id]!.clamp(0, unread);
    } else if (unread == 1 &&
        !isInProgress &&
        effectiveLastReadAt != null &&
        latestFetchedAt != null &&
        latestFetchedAt.isAfter(effectiveLastReadAt)) {
      newSinceLastRead = 1;
    } else {
      newSinceLastRead = 0;
    }

    final oldUnread = (unread - newSinceLastRead).clamp(0, unread);
    final entry = CatchUpEntry(
      manga: manga,
      newSinceLastRead: newSinceLastRead,
      oldUnread: oldUnread,
      lastReadAt: lastReadAt,
      latestFetchedAt: latestFetchedAt,
      isInProgress: isInProgress,
      isRecentInProgress: isRecentInProgress,
      inProgressPage: inProgressPage,
    );

    if (entry.isCaughtUpOrInProgress) {
      caughtUp.add(entry);
    } else {
      continueReading.add(entry);
    }
  }

  caughtUp.sort((a, b) => _compareCaughtUp(a, b, sortMode));
  continueReading.sort(_compareContinueReading);

  return (caughtUpNewReleases: caughtUp, continueReading: continueReading);
}

int _compareNullableDesc(DateTime? a, DateTime? b) {
  if (a == null && b == null) return 0;
  if (a == null) return 1;
  if (b == null) return -1;
  return b.compareTo(a);
}

int _compareEntryTieBreak(CatchUpEntry a, CatchUpEntry b) {
  final lastReadCmp = _compareNullableDesc(a.lastReadAt, b.lastReadAt);
  if (lastReadCmp != 0) return lastReadCmp;
  final fetchedCmp = _compareNullableDesc(a.latestFetchedAt, b.latestFetchedAt);
  if (fetchedCmp != 0) return fetchedCmp;
  final titleCmp = a.manga.title.toLowerCase().compareTo(
    b.manga.title.toLowerCase(),
  );
  if (titleCmp != 0) return titleCmp;
  return a.manga.id.compareTo(b.manga.id);
}

int _compareCaughtUp(CatchUpEntry a, CatchUpEntry b, CatchUpSortMode mode) {
  switch (mode) {
    case CatchUpSortMode.fewestNew:
      if (a.isRecentInProgress != b.isRecentInProgress) {
        return a.isRecentInProgress ? -1 : 1;
      }
      if (a.isRecentInProgress && b.isRecentInProgress) {
        final unreadCmp = a.manga.user.unreadCount.compareTo(
          b.manga.user.unreadCount,
        );
        if (unreadCmp != 0) return unreadCmp;
        return _compareEntryTieBreak(a, b);
      }
      final newCmp = a.newSinceLastRead.compareTo(b.newSinceLastRead);
      if (newCmp != 0) return newCmp;
      return _compareEntryTieBreak(a, b);
    case CatchUpSortMode.mostNew:
      if (a.isRecentInProgress != b.isRecentInProgress) {
        return a.isRecentInProgress ? -1 : 1;
      }
      if (a.isRecentInProgress && b.isRecentInProgress) {
        final newCmp = b.newSinceLastRead.compareTo(a.newSinceLastRead);
        if (newCmp != 0) return newCmp;
        return _compareEntryTieBreak(a, b);
      }
      final newCmp = b.newSinceLastRead.compareTo(a.newSinceLastRead);
      if (newCmp != 0) return newCmp;
      return _compareEntryTieBreak(a, b);
    case CatchUpSortMode.recentlyRead:
      final lastReadCmp = _compareNullableDesc(a.lastReadAt, b.lastReadAt);
      if (lastReadCmp != 0) return lastReadCmp;
      if (a.isRecentInProgress != b.isRecentInProgress) {
        return a.isRecentInProgress ? -1 : 1;
      }
      final newCmp = a.newSinceLastRead.compareTo(b.newSinceLastRead);
      if (newCmp != 0) return newCmp;
      return _compareEntryTieBreak(a, b);
  }
}

int _compareContinueReading(CatchUpEntry a, CatchUpEntry b) {
  final unreadCmp = a.manga.user.unreadCount.compareTo(
    b.manga.user.unreadCount,
  );
  if (unreadCmp != 0) return unreadCmp;
  return _compareEntryTieBreak(a, b);
}
