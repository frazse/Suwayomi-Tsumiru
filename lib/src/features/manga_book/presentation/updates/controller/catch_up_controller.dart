// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../../constants/db_keys.dart';
import '../../../../../global_providers/global_providers.dart';
import '../../../../library/data/default_category.dart';
import '../../../../library/domain/category/category_model.dart';
import '../../../../library/presentation/category/controller/edit_category_controller.dart';
import '../../../../library/presentation/library/controller/library_manga_list.dart';
import '../../../data/updates/updates_repository.dart';
import '../../../domain/updates/catch_up_entry.dart';

class CatchUpSortModeNotifier extends Notifier<CatchUpSortMode> {
  @override
  CatchUpSortMode build() {
    try {
      final prefs = ref.watch(sharedPreferencesProvider);
      final raw =
          prefs.getString(DBKeys.catchUpSortMode.name) ??
          (DBKeys.catchUpSortMode.initial as String);
      return CatchUpSortMode.fromStorage(raw);
    } catch (_) {
      return CatchUpSortMode.fewestNew;
    }
  }

  Future<void> update(CatchUpSortMode mode) async {
    state = mode;
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      await prefs.setString(DBKeys.catchUpSortMode.name, mode.name);
    } catch (_) {}
  }

  Future<void> cycle() => update(state.next);
}

final catchUpSortModeProvider =
    NotifierProvider<CatchUpSortModeNotifier, CatchUpSortMode>(
      CatchUpSortModeNotifier.new,
    );

class CatchUpExcludedCategoriesNotifier extends Notifier<Set<int>> {
  @override
  Set<int> build() {
    bool defaultsApplied = false;
    var saved = const <int>{};
    try {
      final prefs = ref.watch(sharedPreferencesProvider);
      defaultsApplied =
          prefs.getBool(DBKeys.catchUpCategoryDefaultsApplied.name) ?? false;
      final raw =
          prefs.getStringList(DBKeys.catchUpExcludedCategories.name) ??
          const <String>[];
      saved = {
        for (final entry in raw) ?int.tryParse(entry),
      };
    } catch (_) {
      return const {};
    }

    if (defaultsApplied) return saved;

    final categories = ref.watch(categoryControllerProvider).value;
    if (categories == null) return saved;

    final libraryAsync = ref.watch(libraryMangaListProvider);
    final mangas = libraryAsync.value;
    final defaultId = ref.watch(settledDefaultCategoryIdProvider) ?? 0;
    final defaults = computeDefaultExcludedCatchUpCategoryIds(
      categories,
      libraryMangas: mangas ?? const [],
      defaultCategoryId: defaultId,
    );
    if (mangas != null) {
      unawaited(_persist(defaults, applied: true));
    }
    return defaults;
  }

  Future<void> _persist(Set<int> ids, {required bool applied}) async {
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      await prefs.setStringList(
        DBKeys.catchUpExcludedCategories.name,
        [for (final id in ids) id.toString()],
      );
      await prefs.setBool(DBKeys.catchUpCategoryDefaultsApplied.name, applied);
    } catch (_) {}
  }

  Future<void> setExcluded(Set<int> ids) async {
    state = Set<int>.unmodifiable(ids);
    await _persist(state, applied: true);
  }

  Future<void> toggleCategory(int categoryId) async {
    final next = Set<int>.from(state);
    if (!next.add(categoryId)) {
      next.remove(categoryId);
    }
    await setExcluded(next);
  }

  Future<void> includeAll() => setExcluded(const {});

  Future<void> resetToSafeDefaults() async {
    final categories =
        ref.read(categoryControllerProvider).value ?? const <CategoryDto>[];
    final mangas = ref.read(libraryMangaListProvider).value ?? const [];
    final defaultId = ref.read(settledDefaultCategoryIdProvider) ?? 0;
    final defaults = computeDefaultExcludedCatchUpCategoryIds(
      categories,
      libraryMangas: mangas,
      defaultCategoryId: defaultId,
    );
    await setExcluded(defaults);
  }
}

final catchUpExcludedCategoriesProvider =
    NotifierProvider<CatchUpExcludedCategoriesNotifier, Set<int>>(
      CatchUpExcludedCategoriesNotifier.new,
    );

/// Tracks pre-session `lastReadAt` timestamps for series actively being
/// caught up so reading 1 of 2+ newly dropped chapters does not immediately
/// demote the series out of Tier 1 before all new chapters are read.
final catchUpBaselinesProvider = Provider<Map<int, DateTime>>((ref) => {});

final catchUpNewChapterCountsProvider = FutureProvider<Map<int, int>>((
  ref,
) async {
  final mangas = ref.watch(libraryMangaListProvider).value;
  if (mangas == null || mangas.isEmpty) return const {};
  final excludedCategoryIds = ref.watch(catchUpExcludedCategoriesProvider);
  final defaultCategoryId = ref.watch(settledDefaultCategoryIdProvider) ?? 0;
  final baselines = ref.read(catchUpBaselinesProvider);
  if (multiUnreadNewReleaseCandidates(
    mangas,
    excludedCategoryIds: excludedCategoryIds,
    defaultCategoryId: defaultCategoryId,
    baselineLastReadAt: baselines,
  ).isEmpty) {
    return const {};
  }
  try {
    return await ref
        .watch(updatesRepositoryProvider)
        .countNewUnreadChaptersSinceLastRead(
          mangas,
          excludedCategoryIds: excludedCategoryIds,
          defaultCategoryId: defaultCategoryId,
          baselineLastReadAt: baselines,
        );
  } catch (_) {
    // Fall back to local single-chapter detection when offline or transiently unreachable.
    return const {};
  }
});

class CatchUpViewData {
  const CatchUpViewData({
    required this.caughtUpNewReleases,
    required this.continueReading,
    required this.isCountingNew,
  });

  final List<CatchUpEntry> caughtUpNewReleases;
  final List<CatchUpEntry> continueReading;
  final bool isCountingNew;

  bool get isEmpty => caughtUpNewReleases.isEmpty && continueReading.isEmpty;

  bool containsManga(int mangaId) =>
      caughtUpNewReleases.any((e) => e.manga.id == mangaId) ||
      continueReading.any((e) => e.manga.id == mangaId);
}

final catchUpSectionsProvider = Provider<AsyncValue<CatchUpViewData>>((ref) {
  final libraryAsync = ref.watch(libraryMangaListProvider);
  final sortMode = ref.watch(catchUpSortModeProvider);
  final excludedCategoryIds = ref.watch(catchUpExcludedCategoriesProvider);
  final defaultCategoryId = ref.watch(settledDefaultCategoryIdProvider) ?? 0;
  final countsAsync = ref.watch(catchUpNewChapterCountsProvider);
  final counts = countsAsync.value ?? const <int, int>{};
  final baselines = ref.read(catchUpBaselinesProvider);

  return libraryAsync.whenData((mangas) {
    final list = mangas ?? const [];
    final sections = buildCatchUpSections(
      libraryMangas: list,
      newChaptersSinceLastRead: counts,
      sortMode: sortMode,
      excludedCategoryIds: excludedCategoryIds,
      defaultCategoryId: defaultCategoryId,
      baselineLastReadAt: baselines,
    );

    final activeMangaIds = <int>{};
    for (final m in list) {
      activeMangaIds.add(m.id);
      if (m.user.unreadCount <= 0 || !m.user.inLibrary) {
        baselines.remove(m.id);
      }
    }
    baselines.removeWhere((id, _) => !activeMangaIds.contains(id));

    for (final entry in sections.caughtUpNewReleases) {
      final canPinBaseline =
          entry.lastReadAt != null &&
          (entry.wasCaughtUpBeforeNewReleases ||
              (entry.isRecentInProgress &&
                  entry.oldUnread <= 1 &&
                  entry.newSinceLastRead > 0));
      if (canPinBaseline) {
        baselines.putIfAbsent(entry.manga.id, () => entry.lastReadAt!);
      }
    }

    return CatchUpViewData(
      caughtUpNewReleases: sections.caughtUpNewReleases,
      continueReading: sections.continueReading,
      isCountingNew: countsAsync.isLoading,
    );
  });
});
