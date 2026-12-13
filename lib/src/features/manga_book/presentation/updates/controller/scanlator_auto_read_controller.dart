// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../../constants/db_keys.dart';
import '../../../../../global_providers/global_providers.dart';
import '../../../../../utils/logger/logger.dart';
import '../../../../library/presentation/library/controller/library_manga_list.dart';
import '../../../data/manga_book/manga_book_repository.dart';
import '../../../data/updates/updates_repository.dart';
import '../../../domain/chapter/chapter_model.dart';
import '../../../domain/chapter_batch/chapter_batch_model.dart';
import '../../../domain/manga/manga_model.dart';
import '../../../domain/updates/auto_read_log_entry.dart';
import '../../../domain/updates/updates_filter.dart';
import '../../manga_details/controller/manga_details_controller.dart';
import '../../manga_details/controller/scanlator_dedup.dart';
import 'catch_up_controller.dart';

const _maxLogEntries = 250;
const _maxUndoneIds = 500;
const _maxRecentUpdatePages = 10;

class ScanlatorAutoReadState {
  const ScanlatorAutoReadState({
    this.entries = const [],
    this.undoneChapterIds = const {},
    this.isScanning = false,
    this.scannedCount = 0,
    this.totalToScan = 0,
  });

  final List<AutoReadLogEntry> entries;
  final Set<int> undoneChapterIds;
  final bool isScanning;
  final int scannedCount;
  final int totalToScan;

  int get activeCount => entries.where((e) => !e.undone).length;

  ScanlatorAutoReadState copyWith({
    List<AutoReadLogEntry>? entries,
    Set<int>? undoneChapterIds,
    bool? isScanning,
    int? scannedCount,
    int? totalToScan,
  }) => ScanlatorAutoReadState(
    entries: entries ?? this.entries,
    undoneChapterIds: undoneChapterIds ?? this.undoneChapterIds,
    isScanning: isScanning ?? this.isScanning,
    scannedCount: scannedCount ?? this.scannedCount,
    totalToScan: totalToScan ?? this.totalToScan,
  );
}

class ScanlatorAutoReadRevisionNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final scanlatorAutoReadRevisionProvider =
    NotifierProvider<ScanlatorAutoReadRevisionNotifier, int>(
      ScanlatorAutoReadRevisionNotifier.new,
    );

class ScanlatorAutoReadNotifier extends Notifier<ScanlatorAutoReadState> {
  final Set<int> _inFlightMangaIds = <int>{};
  bool _updatePassRunning = false;

  @override
  ScanlatorAutoReadState build() {
    try {
      final prefs = ref.watch(sharedPreferencesProvider);
      final rawLog = prefs.getString(DBKeys.scanlatorAutoReadLog.name);
      final entries = <AutoReadLogEntry>[];
      if (rawLog != null && rawLog.isNotEmpty) {
        final decoded = jsonDecode(rawLog);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              final entry = AutoReadLogEntry.fromJson(
                Map<String, dynamic>.from(item),
              );
              if (entry != null) entries.add(entry);
            }
          }
        }
      }
      final undoneRaw =
          prefs.getStringList(DBKeys.scanlatorAutoReadUndoneIds.name) ??
          const <String>[];
      final undoneIds = {for (final raw in undoneRaw) ?int.tryParse(raw)};
      return ScanlatorAutoReadState(
        entries: List.unmodifiable(entries),
        undoneChapterIds: Set.unmodifiable(undoneIds),
      );
    } catch (_) {
      return const ScanlatorAutoReadState();
    }
  }

  Future<void> _persistLog(List<AutoReadLogEntry> entries) async {
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      final capped = entries.take(_maxLogEntries).toList(growable: false);
      await prefs.setString(
        DBKeys.scanlatorAutoReadLog.name,
        jsonEncode([for (final e in capped) e.toJson()]),
      );
    } catch (_) {}
  }

  Future<void> _persistUndoneIds(Set<int> ids) async {
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      final list = ids.toList();
      final capped = list.length > _maxUndoneIds
          ? list.sublist(list.length - _maxUndoneIds)
          : list;
      await prefs.setStringList(DBKeys.scanlatorAutoReadUndoneIds.name, [
        for (final id in capped) id.toString(),
      ]);
    } catch (_) {}
  }

  /// Reconciles unread alternate-scanlator duplicates (including split parts)
  /// within [chapters] for [mangaId], skipping chapters previously undone by
  /// the user. Returns the IDs marked read on the server.
  Future<List<int>> reconcileChaptersForManga({
    required int mangaId,
    required List<ChapterDto> chapters,
    String? mangaTitle,
    String? mangaThumbnailUrl,
    bool refreshSummaryProviders = true,
    bool invalidateChapterList = true,
  }) async {
    if (chapters.isEmpty) return const [];
    if (!_inFlightMangaIds.add(mangaId)) return const [];
    try {
      final undone = state.undoneChapterIds;
      final matches = [
        for (final m in reconcileMatchesForReadNumbers(chapters))
          if (!undone.contains(m.targetChapter.id)) m,
      ];
      if (matches.isEmpty) return const [];

      final ids = [for (final m in matches) m.targetChapter.id];
      final repo = ref.read(mangaBookRepositoryProvider);
      await repo.modifyBulkChapters(
        ChapterBatch(
          ids: ids,
          patch: ChapterChange(isRead: true, lastPageRead: 0),
        ),
      );

      final resolvedManga =
          ref
              .read(libraryMangaListProvider)
              .value
              ?.firstWhereOrNull((m) => m.id == mangaId) ??
          ref.read(mangaWithIdProvider(mangaId: mangaId)).value;
      final effectiveTitle = (mangaTitle != null && mangaTitle.isNotEmpty)
          ? mangaTitle
          : (resolvedManga?.title ?? 'Manga #$mangaId');
      final effectiveThumb =
          (mangaThumbnailUrl != null && mangaThumbnailUrl.isNotEmpty)
          ? mangaThumbnailUrl
          : resolvedManga?.displayCoverUrl;

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final newEntries = <AutoReadLogEntry>[
        for (final match in matches)
          AutoReadLogEntry(
            chapterId: match.targetChapter.id,
            mangaId: mangaId,
            mangaTitle: effectiveTitle,
            mangaThumbnailUrl: effectiveThumb,
            chapterName: match.targetChapter.name,
            chapterNumber: match.targetChapter.chapterNumber,
            chapterScanlator: match.targetChapter.scanlator,
            matchedSummary: formatScanlatorMatchSummary(match),
            matchKind: match.kind,
            markedAtMs: nowMs,
          ),
      ];

      final merged = _mergeLogEntries(state.entries, newEntries);
      state = state.copyWith(entries: merged);
      unawaited(_persistLog(merged));

      if (invalidateChapterList) {
        ref.invalidate(mangaChapterListProvider(mangaId: mangaId));
      }

      if (refreshSummaryProviders) {
        ref.read(scanlatorAutoReadRevisionProvider.notifier).bump();
        ref.invalidate(libraryMangaListProvider);
        ref.invalidate(catchUpNewChapterCountsProvider);
      }

      return ids;
    } catch (e) {
      logger.w('Auto-read reconcile failed for manga $mangaId: $e');
      return const [];
    } finally {
      _inFlightMangaIds.remove(mangaId);
    }
  }

  /// Checks recent unread updates since the last watermark and auto-marks any
  /// duplicate or split scanlator chapters already read under another group.
  Future<int> reconcileAfterLibraryUpdate() async {
    if (_updatePassRunning) return 0;
    _updatePassRunning = true;
    var totalMarked = 0;
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      final updatesRepo = ref.read(updatesRepositoryProvider);
      final mangaRepo = ref.read(mangaBookRepositoryProvider);
      final watermark =
          prefs.getInt(DBKeys.scanlatorAutoReadWatermark.name) ?? 0;

      final pageBudget = watermark == 0 ? 1 : _maxRecentUpdatePages;
      final touchedMangas = <int, MangaBaseDto>{};
      var newestFetchedAt = watermark;
      var reachedWatermark = false;

      for (var pageNo = 0; pageNo < pageBudget; pageNo++) {
        final page = await updatesRepo.getRecentChaptersPage(
          pageNo: pageNo,
          filter: (
            downloaded: null,
            unread: true,
            started: null,
            bookmarked: null,
            categoriesInclude: kNoUpdatesFilter.categoriesInclude,
            categoriesExclude: kNoUpdatesFilter.categoriesExclude,
            mangaIdsInclude: null,
            mangaIdsExclude: null,
          ),
        );
        if (page == null) break;
        final nodes = page.nodes;
        if (nodes.isEmpty) {
          reachedWatermark = true;
          break;
        }
        for (final node in nodes) {
          final fetchedAt = int.tryParse(node.fetchedAt) ?? 0;
          newestFetchedAt = math.max(newestFetchedAt, fetchedAt);
          if (watermark > 0 && fetchedAt < watermark) {
            reachedWatermark = true;
            break;
          }
          touchedMangas.putIfAbsent(node.mangaId, () => node.manga);
        }
        if (reachedWatermark || !page.hasNextPage) break;
      }

      for (final entry in touchedMangas.entries) {
        final chapters = await mangaRepo.getStoredChapterList(entry.key);
        if (chapters == null || chapters.isEmpty) continue;
        final marked = await reconcileChaptersForManga(
          mangaId: entry.key,
          chapters: chapters,
          mangaTitle: entry.value.title,
          mangaThumbnailUrl: entry.value.thumbnailUrl,
          refreshSummaryProviders: false,
        );
        totalMarked += marked.length;
      }

      if (newestFetchedAt > watermark) {
        await prefs.setInt(
          DBKeys.scanlatorAutoReadWatermark.name,
          newestFetchedAt,
        );
      }

      if (totalMarked > 0) {
        ref.read(scanlatorAutoReadRevisionProvider.notifier).bump();
        ref.invalidate(libraryMangaListProvider);
        ref.invalidate(catchUpNewChapterCountsProvider);
      }
    } catch (e) {
      logger.w('Auto-read post-update pass failed: $e');
    } finally {
      _updatePassRunning = false;
    }
    return totalMarked;
  }

  /// Scans all library manga with both unread chapters and prior reading history
  /// so pre-existing duplicate scanlations can be cleaned up on demand.
  Future<int> scanLibraryDuplicates() async {
    if (state.isScanning) return 0;
    var totalMarked = 0;
    try {
      final mangas =
          ref.read(libraryMangaListProvider).value ??
          await ref.read(libraryMangaListProvider.future) ??
          const <MangaDto>[];
      final candidates = [
        for (final m in mangas)
          if (m.user.unreadCount > 0 &&
              (m.user.lastReadChapter != null || m.readChapterCount > 0))
            m,
      ];
      state = state.copyWith(
        isScanning: true,
        scannedCount: 0,
        totalToScan: candidates.length,
      );
      final mangaRepo = ref.read(mangaBookRepositoryProvider);
      for (var i = 0; i < candidates.length; i++) {
        final manga = candidates[i];
        try {
          final chapters = await mangaRepo.getStoredChapterList(manga.id);
          if (chapters != null && chapters.isNotEmpty) {
            final marked = await reconcileChaptersForManga(
              mangaId: manga.id,
              chapters: chapters,
              mangaTitle: manga.title,
              mangaThumbnailUrl: manga.displayCoverUrl,
              refreshSummaryProviders: false,
            );
            totalMarked += marked.length;
          }
        } catch (e) {
          if (kDebugMode) {
            debugPrint('Library duplicate scan skipped ${manga.id}: $e');
          }
        }
        state = state.copyWith(scannedCount: i + 1);
      }
      if (totalMarked > 0) {
        ref.read(scanlatorAutoReadRevisionProvider.notifier).bump();
        ref.invalidate(libraryMangaListProvider);
        ref.invalidate(catchUpNewChapterCountsProvider);
      }
    } catch (e) {
      logger.w('Auto-read library scan failed: $e');
    } finally {
      state = state.copyWith(
        isScanning: false,
        scannedCount: 0,
        totalToScan: 0,
      );
    }
    return totalMarked;
  }

  /// Reverts an auto-marked chapter back to unread and prevents automatic
  /// re-marking for that chapter in the future.
  Future<bool> undoEntry(AutoReadLogEntry entry) async {
    try {
      await ref
          .read(mangaBookRepositoryProvider)
          .modifyBulkChapters(
            ChapterBatch(
              ids: [entry.chapterId],
              patch: ChapterChange(isRead: false, lastPageRead: 0),
            ),
          );
      final nextEntries = [
        for (final existing in state.entries)
          if (existing.chapterId == entry.chapterId)
            existing.copyWith(undone: true)
          else
            existing,
      ];
      final nextUndone = {...state.undoneChapterIds, entry.chapterId};
      state = state.copyWith(
        entries: List.unmodifiable(nextEntries),
        undoneChapterIds: Set.unmodifiable(nextUndone),
      );
      await _persistLog(nextEntries);
      await _persistUndoneIds(nextUndone);

      ref.invalidate(mangaChapterListProvider(mangaId: entry.mangaId));
      ref.read(scanlatorAutoReadRevisionProvider.notifier).bump();
      ref.invalidate(libraryMangaListProvider);
      ref.invalidate(catchUpNewChapterCountsProvider);
      return true;
    } catch (e) {
      logger.w('Auto-read undo failed for chapter ${entry.chapterId}: $e');
      return false;
    }
  }

  /// Re-marks a previously undone entry read and removes its auto-read block.
  Future<bool> reapplyEntry(AutoReadLogEntry entry) async {
    try {
      await ref
          .read(mangaBookRepositoryProvider)
          .modifyBulkChapters(
            ChapterBatch(
              ids: [entry.chapterId],
              patch: ChapterChange(isRead: true, lastPageRead: 0),
            ),
          );
      final nextEntries = [
        for (final existing in state.entries)
          if (existing.chapterId == entry.chapterId)
            existing.copyWith(
              undone: false,
              markedAtMs: DateTime.now().millisecondsSinceEpoch,
            )
          else
            existing,
      ];
      final nextUndone = {...state.undoneChapterIds}..remove(entry.chapterId);
      state = state.copyWith(
        entries: List.unmodifiable(nextEntries),
        undoneChapterIds: Set.unmodifiable(nextUndone),
      );
      await _persistLog(nextEntries);
      await _persistUndoneIds(nextUndone);

      ref.invalidate(mangaChapterListProvider(mangaId: entry.mangaId));
      ref.read(scanlatorAutoReadRevisionProvider.notifier).bump();
      ref.invalidate(libraryMangaListProvider);
      ref.invalidate(catchUpNewChapterCountsProvider);
      return true;
    } catch (e) {
      logger.w('Auto-read reapply failed for chapter ${entry.chapterId}: $e');
      return false;
    }
  }

  Future<void> removeEntry(int chapterId) async {
    final nextEntries = [
      for (final e in state.entries)
        if (e.chapterId != chapterId) e,
    ];
    state = state.copyWith(entries: List.unmodifiable(nextEntries));
    await _persistLog(nextEntries);
  }

  Future<void> clearLog() async {
    state = state.copyWith(entries: const []);
    await _persistLog(const []);
  }

  static List<AutoReadLogEntry> _mergeLogEntries(
    List<AutoReadLogEntry> existing,
    List<AutoReadLogEntry> additions,
  ) {
    final replacedIds = {for (final a in additions) a.chapterId};
    final combined = <AutoReadLogEntry>[
      ...additions,
      for (final e in existing)
        if (!replacedIds.contains(e.chapterId)) e,
    ];
    return List.unmodifiable(combined.take(_maxLogEntries));
  }
}

final scanlatorAutoReadProvider =
    NotifierProvider<ScanlatorAutoReadNotifier, ScanlatorAutoReadState>(
      ScanlatorAutoReadNotifier.new,
    );
