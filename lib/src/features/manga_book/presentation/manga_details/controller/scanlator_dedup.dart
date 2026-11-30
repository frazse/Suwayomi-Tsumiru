// Copyright (c) 2022 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import '../../../../../utils/extensions/custom_extensions.dart';
import '../../../domain/chapter/chapter_model.dart';

/// Group key for chapters with no scanlator; displayed via l10n as "Unknown".
const String kUnknownScanlatorGroup = '';

String scanlatorGroupOf(ChapterDto c) =>
    c.scanlator.isNotBlank ? c.scanlator! : kUnknownScanlatorGroup;

/// Filters by scanlator without assuming that equal chapter numbers identify
/// alternate releases. Every row from a preferred group survives, including
/// specials and series whose numbering restarts. [keepChapterId] keeps an open
/// reader chapter visible even when its group is not preferred.
List<ChapterDto> filterPreferredScanlators(
  List<ChapterDto> chapters,
  List<String> preferred, {
  int? keepChapterId,
}) {
  if (preferred.isEmpty) return chapters;
  return [
    for (final chapter in chapters)
      if (chapter.id == keepChapterId ||
          preferred.contains(scanlatorGroupOf(chapter)))
        chapter,
  ];
}

String _normalizedChapterName(String name) =>
    name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

bool _hasValidChapterNumber(ChapterDto chapter) =>
    chapter.chapterNumber >= 0 && chapter.chapterNumber.isFinite;

int _compareSourceOrder(ChapterDto a, ChapterDto b) {
  final bySourceOrder = a.sourceOrder.compareTo(b.sourceOrder);
  return bySourceOrder != 0 ? bySourceOrder : a.id.compareTo(b.id);
}

ChapterDto _earliestInGroup(List<ChapterDto> rows) =>
    rows.reduce((a, b) => _compareSourceOrder(a, b) <= 0 ? a : b);

bool _canConfidentlyMatch(ChapterDto previous, ChapterDto chapter) {
  if (!_hasValidChapterNumber(previous) || !_hasValidChapterNumber(chapter)) {
    return false;
  }
  return previous.chapterNumber == chapter.chapterNumber &&
      _normalizedChapterName(previous.name) ==
          _normalizedChapterName(chapter.name) &&
      scanlatorGroupOf(previous) != scanlatorGroupOf(chapter);
}

/// Groups alternate releases of the same chapter across distinct scanlators
/// for read/delete propagation and reconciliation.
///
/// For any valid chapter number where each scanlator group appears at most once
/// (the standard multi-group upload case), all releases of that number are
/// matched even when group titles differ or source orders are non-adjacent.
/// When a single group owns multiple rows with the same chapter number (e.g.
/// split parts or per-volume restarts), falls back to adjacent same-name
/// matching so distinct chapters from one group never mark each other read.
List<List<ChapterDto>> _duplicateReleaseGroups(List<ChapterDto> chapters) {
  final byNumber = <double, List<ChapterDto>>{};
  final unnumbered = <ChapterDto>[];
  for (final chapter in chapters) {
    if (_hasValidChapterNumber(chapter)) {
      byNumber.putIfAbsent(chapter.chapterNumber, () => []).add(chapter);
    } else {
      unnumbered.add(chapter);
    }
  }

  final releaseGroups = <List<ChapterDto>>[];
  for (final rows in byNumber.values) {
    final seenGroups = <String>{};
    var hasMultiRowGroup = false;
    for (final row in rows) {
      if (!seenGroups.add(scanlatorGroupOf(row))) {
        hasMultiRowGroup = true;
        break;
      }
    }
    if (!hasMultiRowGroup) {
      final ordered = [...rows]..sort(_compareSourceOrder);
      releaseGroups.add(ordered);
    } else {
      final sourceOrdered = [...rows]..sort(_compareSourceOrder);
      final localGroups = <List<ChapterDto>>[];
      for (final chapter in sourceOrdered) {
        if (localGroups.isEmpty) {
          localGroups.add([chapter]);
          continue;
        }
        final current = localGroups.last;
        final groupAlreadyPresent = current.any(
          (candidate) =>
              scanlatorGroupOf(candidate) == scanlatorGroupOf(chapter),
        );
        if (!groupAlreadyPresent &&
            _canConfidentlyMatch(current.last, chapter)) {
          current.add(chapter);
        } else {
          localGroups.add([chapter]);
        }
      }
      releaseGroups.addAll(localGroups);
    }
  }
  for (final chapter in unnumbered) {
    releaseGroups.add([chapter]);
  }
  return releaseGroups;
}

Map<int, List<int>> _releaseIdsByChapterId(List<ChapterDto> chapters) {
  final idsByChapter = <int, List<int>>{};
  for (final releases in _duplicateReleaseGroups(chapters)) {
    final ids = [for (final release in releases) release.id];
    for (final release in releases) {
      idsByChapter[release.id] = ids;
    }
  }
  return idsByChapter;
}

List<ChapterDto> _pickReaderGroupReleases(
  List<ChapterDto> releases, {
  required String scanlatorGroup,
  required List<String> preferred,
  required Map<String, int> groupCoverage,
  required bool offline,
  int? keepChapterId,
}) {
  final byGroup = <String, List<ChapterDto>>{};
  for (final chapter in releases) {
    byGroup.putIfAbsent(scanlatorGroupOf(chapter), () => []).add(chapter);
  }

  // Keep the open reader chapter's group so the active chapter stays pinned
  // and no other group's copy of the same chapter number repeats beside it.
  if (keepChapterId != null) {
    for (final entry in byGroup.entries) {
      if (entry.value.any((c) => c.id == keepChapterId)) {
        return entry.value;
      }
    }
  }

  var candidates = byGroup;
  if (offline) {
    final downloadedByGroup = <String, List<ChapterDto>>{};
    for (final entry in byGroup.entries) {
      final downloaded = entry.value.where((c) => c.user.isDownloaded).toList();
      if (downloaded.isNotEmpty) {
        downloadedByGroup[entry.key] = downloaded;
      }
    }
    if (downloadedByGroup.isNotEmpty) {
      candidates = downloadedByGroup;
    }
  }

  // 1. Ranked preferred groups take strict priority when configured.
  for (final group in preferred) {
    final match = candidates[group];
    if (match != null) return match;
  }

  // 2. Otherwise stay sticky with the opening / session scanlator group.
  final sessionMatch = candidates[scanlatorGroup];
  if (sessionMatch != null) return sessionMatch;

  // 3. Fallback for uncovered chapters: prefer the group with highest coverage
  // across the manga so consecutive fallback chapters stay on one group rather
  // than alternating randomly; break ties deterministically by sourceOrder/id.
  final bestEntry = candidates.entries.reduce((a, b) {
    final covA = groupCoverage[a.key] ?? 0;
    final covB = groupCoverage[b.key] ?? 0;
    if (covA != covB) return covA > covB ? a : b;
    return _compareSourceOrder(
              _earliestInGroup(a.value),
              _earliestInGroup(b.value),
            ) <=
            0
        ? a
        : b;
  });
  return bestEntry.value;
}

/// Builds the deduplicated reader path so the reader honours [preferred] groups
/// in ranked order, falls back smoothly to another group for chapters no
/// preferred group covers, and never repeats the same chapter number from a
/// different scanlation group (even when chapter titles differ or source orders
/// are non-adjacent).
///
/// Multi-part or volume-restarting chapters belonging to the winning group all
/// survive, while alternate groups' releases for that number are excluded.
List<ChapterDto> applyReaderSessionScanlator(
  List<ChapterDto> chapters, {
  required String scanlatorGroup,
  List<String> preferred = const [],
  bool offline = false,
  int? keepChapterId,
}) {
  if (chapters.isEmpty) return chapters;

  final byNumber = <double, List<ChapterDto>>{};
  final unnumbered = <ChapterDto>[];
  final groupCoverage = <String, int>{};
  var hasAnyPreferred = false;

  for (final chapter in chapters) {
    final group = scanlatorGroupOf(chapter);
    groupCoverage[group] = (groupCoverage[group] ?? 0) + 1;
    if (preferred.isNotEmpty && preferred.contains(group)) {
      hasAnyPreferred = true;
    }
    if (_hasValidChapterNumber(chapter)) {
      byNumber.putIfAbsent(chapter.chapterNumber, () => []).add(chapter);
    } else {
      unnumbered.add(chapter);
    }
  }

  final selectedIds = <int>{};
  for (final releases in byNumber.values) {
    final picked = _pickReaderGroupReleases(
      releases,
      scanlatorGroup: scanlatorGroup,
      preferred: preferred,
      groupCoverage: groupCoverage,
      offline: offline,
      keepChapterId: keepChapterId,
    );
    for (final chapter in picked) {
      selectedIds.add(chapter.id);
    }
  }

  for (final chapter in unnumbered) {
    if (chapter.id == keepChapterId ||
        !hasAnyPreferred ||
        preferred.contains(scanlatorGroupOf(chapter))) {
      selectedIds.add(chapter.id);
    }
  }

  return [
    for (final chapter in chapters)
      if (selectedIds.contains(chapter.id)) chapter,
  ];
}

/// IDs of releases matched as alternate scanlations of [chapterId], including itself.
List<int> duplicateChapterIds(List<ChapterDto> allChapters, int chapterId) =>
    _releaseIdsByChapterId(allChapters)[chapterId] ?? [chapterId];

/// Expands read/delete mutations across alternate-release groups.
/// Identity when the raw chapter list is unavailable.
List<int> expandIdsForDuplicates(
  List<ChapterDto>? allChapters,
  List<int> chapterIds,
) {
  if (allChapters == null) return chapterIds;
  final idsByChapter = _releaseIdsByChapterId(allChapters);
  final expanded = <int>{};
  for (final id in chapterIds) {
    expanded.addAll(idsByChapter[id] ?? [id]);
  }
  return expanded.toList();
}

/// Unread releases in a release group that already contains a read release.
List<int> reconcileIdsForReadNumbers(List<ChapterDto> allChapters) => [
  for (final match in reconcileMatchesForReadNumbers(allChapters))
    match.targetChapter.id,
];

enum ScanlatorMatchKind {
  /// Exact same chapter number across distinct groups (e.g. 50 == 50, 11.5 == 11.5).
  exactNumber,

  /// Full integer chapter N read by another group -> unread split parts (e.g. 2.1, 2.2).
  fullToSplit,

  /// All split parts of integer N read by one group -> unread full N from another group.
  splitToFull,
}

class ScanlatorReadMatch {
  const ScanlatorReadMatch({
    required this.targetChapter,
    required this.matchedByChapters,
    required this.kind,
  });

  final ChapterDto targetChapter;
  final List<ChapterDto> matchedByChapters;
  final ScanlatorMatchKind kind;
}

final RegExp _extraOrSideTitlePattern = RegExp(
  r'\b(extras?|bonus|omake|side(?:\s*(?:story|chapter))?|specials?|interludes?|afterwords?|epilogues?|prologues?|notices?|hiatus|announcements?)\b',
  caseSensitive: false,
);

bool _isWholeChapterNumber(double value) =>
    value >= 0 && value.isFinite && (value - value.roundToDouble()).abs() < 1e-4;

bool _isHalfChapterNumber(double value) {
  if (value < 0 || !value.isFinite) return false;
  final frac = value - value.floorToDouble();
  return (frac - 0.5).abs() < 1e-4;
}

bool _isHighFractionChapter(double value) {
  if (value < 0 || !value.isFinite) return false;
  final frac = value - value.floorToDouble();
  return frac >= 0.5 - 1e-4;
}

bool _hasNonExtraSplitNumberAndTitle(ChapterDto chapter) {
  if (!_hasValidChapterNumber(chapter)) return false;
  if (_isWholeChapterNumber(chapter.chapterNumber)) return false;
  if (_isHalfChapterNumber(chapter.chapterNumber)) return false;
  if (_extraOrSideTitlePattern.hasMatch(chapter.name)) return false;
  return true;
}

/// Returns detailed matches for unread chapters that should inherit read state
/// from alternate scanlation groups, covering:
/// 1. Exact same chapter numbers across distinct groups (`50 == 50`, `11.5 == 11.5`).
/// 2. Full chapter `N` read in Group A -> unread non-`.5`/non-extra split
///    parts (`N.1`, `N.2`, ...) in Group B when Group B has no `N`.
/// 3. All split parts (`>= 2` parts such as `N.1`, `N.2`) read in Group A
///    -> unread full chapter `N` in Group B.
List<ScanlatorReadMatch> reconcileMatchesForReadNumbers(
  List<ChapterDto> allChapters,
) {
  final matchesById = <int, ScanlatorReadMatch>{};

  // 1. Exact-number matches across distinct scanlator groups.
  for (final releases in _duplicateReleaseGroups(allChapters)) {
    final readSources = [
      for (final chapter in releases)
        if (chapter.user.isRead) chapter,
    ];
    if (readSources.isEmpty) continue;
    for (final chapter in releases) {
      if (!chapter.user.isRead) {
        matchesById[chapter.id] = ScanlatorReadMatch(
          targetChapter: chapter,
          matchedByChapters: readSources,
          kind: ScanlatorMatchKind.exactNumber,
        );
      }
    }
  }

  // 2. Index whole chapters and split-part candidates by (baseInt, group).
  final wholeByBaseGroup = <int, Map<String, List<ChapterDto>>>{};
  final rawSplitCandidates = <int, Map<String, List<ChapterDto>>>{};

  for (final chapter in allChapters) {
    if (!_hasValidChapterNumber(chapter)) continue;
    final group = scanlatorGroupOf(chapter);
    if (_isWholeChapterNumber(chapter.chapterNumber)) {
      final base = chapter.chapterNumber.round();
      wholeByBaseGroup
          .putIfAbsent(base, () => {})
          .putIfAbsent(group, () => [])
          .add(chapter);
    } else if (_hasNonExtraSplitNumberAndTitle(chapter)) {
      final base = chapter.chapterNumber.floor();
      rawSplitCandidates
          .putIfAbsent(base, () => {})
          .putIfAbsent(group, () => [])
          .add(chapter);
    }
  }

  // Filter split candidates per (base, group):
  // - Groups that already have a whole chapter `N.0` are excluded (their `N.1`
  //   alongside `N.0` is likely an extra/supplement rather than a split of `N`).
  // - High fractions (>= .6) count as splits only if the group has >= 2 low
  //   fractions (< .5, e.g. .1 and .2), protecting bonus `.6`/`.9` uploads.
  final splitByBaseGroup = <int, Map<String, List<ChapterDto>>>{};
  for (final baseEntry in rawSplitCandidates.entries) {
    final base = baseEntry.key;
    final wholeGroups = wholeByBaseGroup[base];
    for (final groupEntry in baseEntry.value.entries) {
      final group = groupEntry.key;
      if (wholeGroups != null && wholeGroups.containsKey(group)) continue;
      final lowFractions = [
        for (final c in groupEntry.value)
          if (!_isHighFractionChapter(c.chapterNumber)) c,
      ];
      final validSplits = lowFractions.length >= 2
          ? groupEntry.value
          : lowFractions;
      if (validSplits.isEmpty) continue;
      validSplits.sort(_compareSourceOrder);
      splitByBaseGroup.putIfAbsent(base, () => {})[group] = validSplits;
    }
  }

  // 2a. Full N read in Group A -> unread split parts in Group B.
  for (final entry in splitByBaseGroup.entries) {
    final base = entry.key;
    final wholeGroups = wholeByBaseGroup[base];
    if (wholeGroups == null || wholeGroups.isEmpty) continue;

    // Collect unambiguous read whole chapters per group (single N.0 row, or all N.0 rows read).
    final readWholeByGroup = <String, ChapterDto>{};
    for (final wg in wholeGroups.entries) {
      final rows = wg.value;
      if (rows.every((c) => c.user.isRead)) {
        readWholeByGroup[wg.key] = _earliestInGroup(rows);
      }
    }
    if (readWholeByGroup.isEmpty) continue;

    for (final sg in entry.value.entries) {
      final splitGroup = sg.key;
      final matchedSources = [
        for (final r in readWholeByGroup.entries)
          if (r.key != splitGroup) r.value,
      ];
      if (matchedSources.isEmpty) continue;
      for (final target in sg.value) {
        if (!target.user.isRead && !matchesById.containsKey(target.id)) {
          matchesById[target.id] = ScanlatorReadMatch(
            targetChapter: target,
            matchedByChapters: matchedSources,
            kind: ScanlatorMatchKind.fullToSplit,
          );
        }
      }
    }
  }

  // 2b. All split parts (>= 2) read in Group A -> unread full N in Group B.
  for (final entry in wholeByBaseGroup.entries) {
    final base = entry.key;
    final splitGroups = splitByBaseGroup[base];
    if (splitGroups == null || splitGroups.isEmpty) continue;

    final completedSplitGroups = <String, List<ChapterDto>>{};
    for (final sg in splitGroups.entries) {
      final parts = sg.value;
      if (parts.length >= 2 && parts.every((c) => c.user.isRead)) {
        completedSplitGroups[sg.key] = parts;
      }
    }
    if (completedSplitGroups.isEmpty) continue;

    for (final wg in entry.value.entries) {
      final wholeGroup = wg.key;
      // Avoid multi-row same-group ambiguity (e.g. volume restarts).
      if (wg.value.length > 1) continue;
      final target = wg.value.single;
      if (target.user.isRead || matchesById.containsKey(target.id)) continue;

      final matchedParts = <ChapterDto>[
        for (final sg in completedSplitGroups.entries)
          if (sg.key != wholeGroup) ...sg.value,
      ];
      if (matchedParts.isEmpty) continue;
      matchesById[target.id] = ScanlatorReadMatch(
        targetChapter: target,
        matchedByChapters: matchedParts,
        kind: ScanlatorMatchKind.splitToFull,
      );
    }
  }

  final ordered = matchesById.values.toList()
    ..sort((a, b) => _compareSourceOrder(a.targetChapter, b.targetChapter));
  return ordered;
}
