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

/// Filters the chapter list according to ranked [preferred] scanlation groups.
///
/// For each valid chapter number:
/// - If [keepChapterId] matches a row, that row's scanlator group is kept so an
///   active reader chapter stays pinned without repeating alternate groups.
/// - Otherwise, the highest-ranked group in [preferred] covering that chapter
///   number wins, hiding lower-ranked and non-preferred copies.
/// - If no preferred group covers that chapter number, falls back to the
///   non-preferred group with the highest chapter coverage across the series
///   (breaking ties deterministically by sourceOrder/id) so uncovered chapters
///   remain visible without repeating duplicate releases.
///
/// When a higher-ranked winning group covers chapter `N.0` and another group
/// only provides multi-part splits (`>= 2` non-extra parts such as `N.1`,
/// `N.2`), those redundant split parts are hidden (and vice versa if a winning
/// group covers `N` via `>= 2` split parts while another group has `N.0`).
///
/// Every row belonging to the winning group for that chapter number survives,
/// preserving volume restarts and multi-part chapters within the same group.
/// Unnumbered chapters (`chapterNumber < 0` or non-finite) remain visible
/// unless a preferred group already provides an unnumbered chapter with the
/// same normalized name.
List<ChapterDto> filterPreferredScanlators(
  List<ChapterDto> chapters,
  List<String> preferred, {
  int? keepChapterId,
}) {
  if (preferred.isEmpty || chapters.isEmpty) return chapters;

  final byNumber = <double, List<ChapterDto>>{};
  final unnumbered = <ChapterDto>[];
  final groupCoverage = <String, int>{};
  final preferredRank = <String, int>{
    for (var i = 0; i < preferred.length; i++) preferred[i]: i,
  };
  final preferredUnnumberedNames = <String>{};

  for (final chapter in chapters) {
    final group = scanlatorGroupOf(chapter);
    groupCoverage[group] = (groupCoverage[group] ?? 0) + 1;
    if (_hasValidChapterNumber(chapter)) {
      byNumber.putIfAbsent(chapter.chapterNumber, () => []).add(chapter);
    } else {
      unnumbered.add(chapter);
      if (preferredRank.containsKey(group)) {
        preferredUnnumberedNames.add(_normalizedChapterName(chapter.name));
      }
    }
  }

  final selectedIds = <int>{};
  for (final releases in byNumber.values) {
    final picked = _pickReaderGroupReleases(
      releases,
      scanlatorGroup: '',
      preferred: preferred,
      groupCoverage: groupCoverage,
      offline: false,
      keepChapterId: keepChapterId,
    );
    for (final chapter in picked) {
      selectedIds.add(chapter.id);
    }
  }

  bool outranks(String a, String b) {
    final rankA = preferredRank[a];
    final rankB = preferredRank[b];
    if (rankA != null && rankB != null) return rankA < rankB;
    if (rankA != null) return true;
    if (rankB != null) return false;
    return (groupCoverage[a] ?? 0) >= (groupCoverage[b] ?? 0);
  }

  final (:wholeByBaseGroup, :splitByBaseGroup) = _indexWholeAndSplitChapters(
    chapters,
  );
  for (final entry in splitByBaseGroup.entries) {
    final base = entry.key;
    final wholeGroups = wholeByBaseGroup[base];
    if (wholeGroups == null || wholeGroups.isEmpty) continue;

    final selectedWholeGroups = [
      for (final wg in wholeGroups.entries)
        if (wg.value.any((c) => selectedIds.contains(c.id))) wg,
    ];
    if (selectedWholeGroups.isEmpty) continue;

    for (final sg in entry.value.entries) {
      final splitGroup = sg.key;
      final parts = sg.value;
      if (parts.length < 2) continue;
      if (parts.any((c) => c.id == keepChapterId)) continue;

      final coveredByHigherWhole = selectedWholeGroups.any(
        (wg) =>
            wg.key != splitGroup &&
            outranks(wg.key, splitGroup) &&
            wg.value.any(
              (whole) =>
                  selectedIds.contains(whole.id) &&
                  parts.every((part) => _volumesCompatible(whole.name, part.name)),
            ),
      );
      if (coveredByHigherWhole) {
        for (final part in parts) {
          selectedIds.remove(part.id);
        }
      }
    }
  }

  for (final entry in wholeByBaseGroup.entries) {
    final base = entry.key;
    final splitGroups = splitByBaseGroup[base];
    if (splitGroups == null || splitGroups.isEmpty) continue;

    final selectedSplitGroups = [
      for (final sg in splitGroups.entries)
        if (sg.value.length >= 2 &&
            sg.value.every((c) => selectedIds.contains(c.id)))
          sg,
    ];
    if (selectedSplitGroups.isEmpty) continue;

    for (final wg in entry.value.entries) {
      final wholeGroup = wg.key;
      if (wg.value.length > 1) continue;
      final target = wg.value.single;
      if (target.id == keepChapterId || !selectedIds.contains(target.id)) {
        continue;
      }

      final coveredByHigherSplits = selectedSplitGroups.any(
        (sg) =>
            sg.key != wholeGroup &&
            outranks(sg.key, wholeGroup) &&
            sg.value.every((part) => _volumesCompatible(part.name, target.name)),
      );
      if (coveredByHigherSplits) {
        selectedIds.remove(target.id);
      }
    }
  }

  for (final chapter in unnumbered) {
    final group = scanlatorGroupOf(chapter);
    if (chapter.id == keepChapterId ||
        preferredRank.containsKey(group) ||
        !preferredUnnumberedNames.contains(_normalizedChapterName(chapter.name))) {
      selectedIds.add(chapter.id);
    }
  }

  return [
    for (final chapter in chapters)
      if (selectedIds.contains(chapter.id)) chapter,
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
    final seenNameByGroup = <String, String>{};
    var hasDistinctMultiRowGroup = false;
    for (final row in rows) {
      final group = scanlatorGroupOf(row);
      final normalized = _normalizedChapterName(row.name);
      final existingName = seenNameByGroup[group];
      if (existingName == null) {
        seenNameByGroup[group] = normalized;
      } else if (existingName != normalized) {
        hasDistinctMultiRowGroup = true;
        break;
      }
    }
    if (!hasDistinctMultiRowGroup) {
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
        final isSameGroupDuplicate = current.any(
          (candidate) =>
              scanlatorGroupOf(candidate) == scanlatorGroupOf(chapter) &&
              _normalizedChapterName(candidate.name) ==
                  _normalizedChapterName(chapter.name),
        );
        final groupAlreadyPresent = current.any(
          (candidate) =>
              scanlatorGroupOf(candidate) == scanlatorGroupOf(chapter),
        );
        if (isSameGroupDuplicate ||
            (!groupAlreadyPresent &&
                _canConfidentlyMatch(current.last, chapter))) {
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
  r"\b(extras?|bonus|omake|side(?:\s*(?:story|chapter))?|specials?|interludes?|afterwords?|postscripts?|epilogues?|prologues?|notices?|hiatus|announcements?|illustrations?|collaborations?|character\s+profiles?|q\s*&\s*a|interviews?|recaps?|previews?|teasers?|trailers?|author'?s?\s+notes?)\b",
  caseSensitive: false,
);

final RegExp _volumeNumberPattern = RegExp(
  r'\bvol(?:ume)?\.?\s*(\d+)\b',
  caseSensitive: false,
);

final RegExp _chapterPrefixPattern = RegExp(
  r'^(?:vol(?:ume)?\.?\s*\d+\s*[:\-\u2013\u2014]?\s*)?(?:ch(?:apter)?|ep(?:isode)?)\.?\s*\d+(?:\.\d+)?\s*[:\-\u2013\u2014]?\s*',
  caseSensitive: false,
);

final RegExp _partOnlySubtitlePattern = RegExp(
  r'^(?:part|pt\.?)\s*\d+$|^\(\d+\)$',
  caseSensitive: false,
);

int? _extractVolumeNumber(String name) {
  final match = _volumeNumberPattern.firstMatch(name);
  return match == null ? null : int.tryParse(match.group(1)!);
}

String _chapterSubtitle(String name) =>
    _normalizedChapterName(name.trim().replaceFirst(_chapterPrefixPattern, ''));

bool _isPartOnlySubtitle(String subtitle) =>
    subtitle.isNotEmpty && _partOnlySubtitlePattern.hasMatch(subtitle);

bool _setsEqual(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);

bool _volumesCompatible(String aName, String bName) {
  final volA = _extractVolumeNumber(aName);
  final volB = _extractVolumeNumber(bName);
  return volA == null || volB == null || volA == volB;
}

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

int? _splitTenth(double value) {
  if (value < 0 || !value.isFinite) return null;
  final scaled = (value - value.floorToDouble()) * 10.0;
  final rounded = scaled.round();
  if (rounded >= 1 && rounded <= 9 && (scaled - rounded).abs() < 1e-3) {
    return rounded;
  }
  return null;
}

({
  Map<int, Map<String, List<ChapterDto>>> wholeByBaseGroup,
  Map<int, Map<String, List<ChapterDto>>> splitByBaseGroup,
})
_indexWholeAndSplitChapters(List<ChapterDto> allChapters) {
  final wholeByBaseGroup = <int, Map<String, List<ChapterDto>>>{};
  final rawSplitCandidates = <int, Map<String, List<ChapterDto>>>{};

  for (final chapter in allChapters) {
    if (!_hasValidChapterNumber(chapter)) continue;
    if (_extraOrSideTitlePattern.hasMatch(chapter.name)) continue;
    final group = scanlatorGroupOf(chapter);
    if (_isWholeChapterNumber(chapter.chapterNumber)) {
      final base = chapter.chapterNumber.round();
      wholeByBaseGroup
          .putIfAbsent(base, () => {})
          .putIfAbsent(group, () => [])
          .add(chapter);
    } else {
      final base = chapter.chapterNumber.floor();
      rawSplitCandidates
          .putIfAbsent(base, () => {})
          .putIfAbsent(group, () => [])
          .add(chapter);
    }
  }

  // Filter split candidates per (base, group):
  // - `.5` counts as a split part only when it bridges `.1..0.4` and `.6+` in
  //   a 6+ part split (e.g. 1.1..1.9).
  // - High fractions (>= .6) count as splits only when the group has >= 2 low
  //   fractions including both `.3` and `.4`, protecting `.1, .2` + `.6` bonus
  //   uploads.
  // - Groups whose parts carry 2+ distinct story subtitles (e.g. daily comic
  //   collections numbered as `.1, .2, ...`) are excluded.
  final splitByBaseGroup = <int, Map<String, List<ChapterDto>>>{};
  for (final baseEntry in rawSplitCandidates.entries) {
    final base = baseEntry.key;
    for (final groupEntry in baseEntry.value.entries) {
      final group = groupEntry.key;
      final candidates = groupEntry.value;
      final tenths = <int>{
        for (final c in candidates) ?_splitTenth(c.chapterNumber),
      };
      final hasBridgedHalf =
          tenths.contains(1) &&
          tenths.contains(2) &&
          tenths.contains(3) &&
          tenths.contains(4) &&
          tenths.contains(6);
      final lowFractions = [
        for (final c in candidates)
          if (!_isHighFractionChapter(c.chapterNumber)) c,
      ];
      final allowHighFractions =
          lowFractions.length >= 2 &&
          tenths.contains(3) &&
          tenths.contains(4);

      final validSplits = <ChapterDto>[];
      for (final c in candidates) {
        if (_isHalfChapterNumber(c.chapterNumber)) {
          if (hasBridgedHalf) validSplits.add(c);
        } else if (_isHighFractionChapter(c.chapterNumber)) {
          if (allowHighFractions) validSplits.add(c);
        } else {
          validSplits.add(c);
        }
      }
      if (validSplits.isEmpty) continue;

      final distinctSubtitles = <String>{
        for (final c in validSplits)
          if (_chapterSubtitle(c.name) case final sub
              when sub.isNotEmpty && !_isPartOnlySubtitle(sub))
            sub,
      };
      if (distinctSubtitles.length >= 2) continue;

      validSplits.sort(_compareSourceOrder);
      splitByBaseGroup.putIfAbsent(base, () => {})[group] = validSplits;
    }
  }

  return (
    wholeByBaseGroup: wholeByBaseGroup,
    splitByBaseGroup: splitByBaseGroup,
  );
}

/// Returns detailed matches for unread chapters that should inherit read state
/// from alternate scanlation groups (or duplicate/split aggregator uploads),
/// covering:
/// 1. Exact same chapter numbers across releases (`50 == 50`, `11.5 == 11.5`),
///    including exact-name duplicates within the same group.
/// 2. Full chapter `N` read -> unread non-extra split parts (`N.1`, `N.2`, ...)
///    across groups, or within the same group when structured as true split parts.
/// 3. All split parts (`>= 2` parts such as `N.1`, `N.2`) read -> unread full `N`.
List<ScanlatorReadMatch> reconcileMatchesForReadNumbers(
  List<ChapterDto> allChapters,
) {
  final matchesById = <int, ScanlatorReadMatch>{};

  // 1. Exact-number matches across duplicate releases.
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

  // 2. Index non-extra whole chapters and split-part candidates by (baseInt, group).
  final (:wholeByBaseGroup, :splitByBaseGroup) = _indexWholeAndSplitChapters(
    allChapters,
  );

  // Count how many chapters per group pair a whole N.0 with >= 2 compatible
  // split parts starting from .1 and .2. When a group establishes this pattern
  // across >= 2 chapters in the series (e.g. aggregator mirroring both full
  // and split uploads), lone leftover fragments (e.g. N.1 without N.2 or N.2
  // without N.1) for other read whole chapters in that group are also splits.
  final sameGroupMultiSplitCounts = <String, int>{};
  for (final entry in splitByBaseGroup.entries) {
    final wholeGroups = wholeByBaseGroup[entry.key];
    if (wholeGroups == null || wholeGroups.isEmpty) continue;
    for (final sg in entry.value.entries) {
      final splitGroup = sg.key;
      final sameGroupWholeRows = wholeGroups[splitGroup];
      if (sameGroupWholeRows == null) continue;

      final targets = sg.value;
      final tenths = <int>{
        for (final c in targets) ?_splitTenth(c.chapterNumber),
      };
      if (targets.length < 2 ||
          !tenths.contains(1) ||
          !tenths.contains(2)) {
        continue;
      }

      final wholeHasVol = sameGroupWholeRows.any(
        (w) => _extractVolumeNumber(w.name) != null,
      );
      final splitHasVol = targets.any(
        (t) => _extractVolumeNumber(t.name) != null,
      );
      if (wholeHasVol != splitHasVol) continue;

      final wholeSubs = <String>{
        for (final w in sameGroupWholeRows)
          if (_chapterSubtitle(w.name) case final sub when sub.isNotEmpty) sub,
      };
      final targetSubs = <String>{
        for (final t in targets)
          if (_chapterSubtitle(t.name) case final sub
              when sub.isNotEmpty && !_isPartOnlySubtitle(sub))
            sub,
      };
      if (wholeSubs.isNotEmpty &&
          targetSubs.isNotEmpty &&
          !_setsEqual(wholeSubs, targetSubs)) {
        continue;
      }

      if (targets.any(
        (t) =>
            sameGroupWholeRows.any((w) => _volumesCompatible(w.name, t.name)),
      )) {
        sameGroupMultiSplitCounts[splitGroup] =
            (sameGroupMultiSplitCounts[splitGroup] ?? 0) + 1;
      }
    }
  }

  // 2a. Full N read -> unread split parts (cross-group preferred, or same-group
  // when clearly formatted as true split parts rather than supplementary extras).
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
      final targets = sg.value;
      final sameGroupWholeRows = wholeGroups[splitGroup];
      final tenths = <int>{
        for (final c in targets) ?_splitTenth(c.chapterNumber),
      };
      final hasMultiFromOne =
          targets.length >= 2 && tenths.contains(1) && tenths.contains(2);
      final seriesHasSameGroupMultiSplits =
          (sameGroupMultiSplitCounts[splitGroup] ?? 0) >= 2;

      if (sameGroupWholeRows != null) {
        final wholeHasVol = sameGroupWholeRows.any(
          (w) => _extractVolumeNumber(w.name) != null,
        );
        final splitHasVol = targets.any(
          (t) => _extractVolumeNumber(t.name) != null,
        );
        if (wholeHasVol != splitHasVol) continue;

        final wholeSubs = <String>{
          for (final w in sameGroupWholeRows)
            if (_chapterSubtitle(w.name) case final sub when sub.isNotEmpty)
              sub,
        };
        final targetSubs = <String>{
          for (final t in targets)
            if (_chapterSubtitle(t.name) case final sub
                when sub.isNotEmpty && !_isPartOnlySubtitle(sub))
              sub,
        };
        if (wholeSubs.isNotEmpty &&
            targetSubs.isNotEmpty &&
            !_setsEqual(wholeSubs, targetSubs)) {
          continue;
        }
      }

      final otherSources = [
        for (final r in readWholeByGroup.entries)
          if (r.key != splitGroup) r.value,
      ];
      final candidateSources = otherSources.isNotEmpty
          ? otherSources
          : (readWholeByGroup.containsKey(splitGroup)
                ? [readWholeByGroup[splitGroup]!]
                : const <ChapterDto>[]);
      if (candidateSources.isEmpty) continue;

      for (final target in targets) {
        if (target.user.isRead || matchesById.containsKey(target.id)) continue;
        if (sameGroupWholeRows != null) {
          final targetSub = _chapterSubtitle(target.name);
          final matchesWholeSubtitle =
              targetSub.isNotEmpty &&
              sameGroupWholeRows.any(
                (w) => _chapterSubtitle(w.name) == targetSub,
              );
          final allowSeriesSplitFragment =
              seriesHasSameGroupMultiSplits &&
              (targetSub.isEmpty ||
                  matchesWholeSubtitle ||
                  _isPartOnlySubtitle(targetSub));
          if (!hasMultiFromOne &&
              !matchesWholeSubtitle &&
              !_isPartOnlySubtitle(targetSub) &&
              !allowSeriesSplitFragment) {
            continue;
          }
        }
        final compatibleSources = [
          for (final s in candidateSources)
            if (_volumesCompatible(s.name, target.name)) s,
        ];
        if (compatibleSources.isEmpty) continue;
        matchesById[target.id] = ScanlatorReadMatch(
          targetChapter: target,
          matchedByChapters: compatibleSources,
          kind: ScanlatorMatchKind.fullToSplit,
        );
      }
    }
  }

  // 2b. All split parts (>= 2) read -> unread full N (cross-group preferred, or same-group).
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

      final otherParts = <ChapterDto>[
        for (final sg in completedSplitGroups.entries)
          if (sg.key != wholeGroup) ...sg.value,
      ];
      final candidateParts = otherParts.isNotEmpty
          ? otherParts
          : (completedSplitGroups[wholeGroup] ?? const <ChapterDto>[]);
      if (candidateParts.isEmpty) continue;

      final compatibleParts = [
        for (final part in candidateParts)
          if (_volumesCompatible(part.name, target.name)) part,
      ];
      if (compatibleParts.isEmpty) continue;

      matchesById[target.id] = ScanlatorReadMatch(
        targetChapter: target,
        matchedByChapters: compatibleParts,
        kind: ScanlatorMatchKind.splitToFull,
      );
    }
  }

  final ordered = matchesById.values.toList()
    ..sort((a, b) => _compareSourceOrder(a.targetChapter, b.targetChapter));
  return ordered;
}
