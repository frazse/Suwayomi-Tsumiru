// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import '../../domain/chapter/chapter_model.dart';
import '../../presentation/manga_details/controller/scanlator_dedup.dart';

class AutoReadLogEntry {
  const AutoReadLogEntry({
    required this.chapterId,
    required this.mangaId,
    required this.mangaTitle,
    this.mangaThumbnailUrl,
    required this.chapterName,
    required this.chapterNumber,
    this.chapterScanlator,
    required this.matchedSummary,
    required this.matchKind,
    required this.markedAtMs,
    this.undone = false,
  });

  final int chapterId;
  final int mangaId;
  final String mangaTitle;
  final String? mangaThumbnailUrl;
  final String chapterName;
  final double chapterNumber;
  final String? chapterScanlator;
  final String matchedSummary;
  final ScanlatorMatchKind matchKind;
  final int markedAtMs;
  final bool undone;

  AutoReadLogEntry copyWith({
    bool? undone,
    String? mangaTitle,
    String? mangaThumbnailUrl,
    String? matchedSummary,
    int? markedAtMs,
  }) => AutoReadLogEntry(
    chapterId: chapterId,
    mangaId: mangaId,
    mangaTitle: mangaTitle ?? this.mangaTitle,
    mangaThumbnailUrl: mangaThumbnailUrl ?? this.mangaThumbnailUrl,
    chapterName: chapterName,
    chapterNumber: chapterNumber,
    chapterScanlator: chapterScanlator,
    matchedSummary: matchedSummary ?? this.matchedSummary,
    matchKind: matchKind,
    markedAtMs: markedAtMs ?? this.markedAtMs,
    undone: undone ?? this.undone,
  );

  Map<String, dynamic> toJson() => {
    'chapterId': chapterId,
    'mangaId': mangaId,
    'mangaTitle': mangaTitle,
    if (mangaThumbnailUrl != null) 'mangaThumbnailUrl': mangaThumbnailUrl,
    'chapterName': chapterName,
    'chapterNumber': chapterNumber,
    if (chapterScanlator != null) 'chapterScanlator': chapterScanlator,
    'matchedSummary': matchedSummary,
    'matchKind': matchKind.name,
    'markedAtMs': markedAtMs,
    'undone': undone,
  };

  static AutoReadLogEntry? fromJson(Map<String, dynamic> json) {
    final chapterId = (json['chapterId'] as num?)?.toInt();
    final mangaId = (json['mangaId'] as num?)?.toInt();
    final mangaTitle = json['mangaTitle'] as String?;
    final chapterName = json['chapterName'] as String?;
    final chapterNumber = (json['chapterNumber'] as num?)?.toDouble();
    final matchedSummary = json['matchedSummary'] as String?;
    final markedAtMs = (json['markedAtMs'] as num?)?.toInt();
    if (chapterId == null ||
        mangaId == null ||
        mangaTitle == null ||
        chapterName == null ||
        chapterNumber == null ||
        matchedSummary == null ||
        markedAtMs == null) {
      return null;
    }
    final kindName = json['matchKind'] as String?;
    final kind = ScanlatorMatchKind.values.firstWhere(
      (k) => k.name == kindName,
      orElse: () => ScanlatorMatchKind.exactNumber,
    );
    return AutoReadLogEntry(
      chapterId: chapterId,
      mangaId: mangaId,
      mangaTitle: mangaTitle,
      mangaThumbnailUrl: json['mangaThumbnailUrl'] as String?,
      chapterName: chapterName,
      chapterNumber: chapterNumber,
      chapterScanlator: json['chapterScanlator'] as String?,
      matchedSummary: matchedSummary,
      matchKind: kind,
      markedAtMs: markedAtMs,
      undone: json['undone'] as bool? ?? false,
    );
  }
}

String formatScanlatorMatchSummary(ScanlatorReadMatch match) {
  final byGroup = <String, List<String>>{};
  for (final source in match.matchedByChapters) {
    final group = source.scanlator?.trim().isNotEmpty == true
        ? source.scanlator!.trim()
        : 'Unknown group';
    final numLabel = source.chapterNumber >= 0 && source.chapterNumber.isFinite
        ? source.formattedChapterNumber
        : source.name;
    final list = byGroup.putIfAbsent(group, () => []);
    if (!list.contains(numLabel)) list.add(numLabel);
  }
  final parts = <String>[
    for (final entry in byGroup.entries)
      'Ch. ${entry.value.join(', ')} · ${entry.key}',
  ];
  return parts.join('; ');
}
