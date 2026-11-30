// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:tsumiru/src/features/manga_book/presentation/manga_details/controller/scanlator_dedup.dart';

import 'chapter_test_helpers.dart';

void main() {
  group('filterPreferredScanlators', () {
    test('keeps every row from every selected group without folding', () {
      final rows = filterPreferredScanlators(
        [
          ch(id: 1, number: 1, scanlator: 'A'),
          ch(id: 2, number: 1, scanlator: 'B'),
          ch(id: 3, number: 1, scanlator: 'A'),
          ch(id: 4, number: 2, scanlator: 'C'),
        ],
        const ['A', 'B'],
      );
      expect(rows.map((c) => c.id), [1, 2, 3]);
    });

  });

  group('applyReaderSessionScanlator', () {
    test('follows the opening scanlator for confident alternate releases', () {
      final rows = applyReaderSessionScanlator(
        [
          ch(
            id: 1,
            number: 1,
            name: 'Chapter 1',
            scanlator: 'A',
            sourceOrder: 0,
          ),
          ch(
            id: 2,
            number: 1,
            name: 'Chapter 1',
            scanlator: 'B',
            sourceOrder: 1,
          ),
          ch(
            id: 3,
            number: 2,
            name: 'Chapter 2',
            scanlator: 'B',
            sourceOrder: 2,
          ),
          ch(
            id: 4,
            number: 2,
            name: 'Chapter 2',
            scanlator: 'A',
            sourceOrder: 3,
          ),
        ],
        scanlatorGroup: 'A',
        keepChapterId: 1,
      );
      expect(rows.map((c) => c.id), [1, 4]);
    });

    test(
      'deduplicates alternate releases with different titles and non-adjacent sourceOrder',
      () {
        final rows = applyReaderSessionScanlator(
          [
            ch(
              id: 1,
              number: 1,
              name: 'Ch. 1 - Awakening',
              scanlator: 'Pref',
              sourceOrder: 0,
            ),
            ch(
              id: 2,
              number: 2,
              name: 'Ch. 2 - Journey',
              scanlator: 'Pref',
              sourceOrder: 1,
            ),
            ch(
              id: 3,
              number: 4,
              name: 'Ch. 4 - Return',
              scanlator: 'Pref',
              sourceOrder: 2,
            ),
            ch(
              id: 11,
              number: 1,
              name: 'Chapter 1',
              scanlator: 'Other',
              sourceOrder: 10,
            ),
            ch(
              id: 12,
              number: 2,
              name: 'Chapter 2',
              scanlator: 'Other',
              sourceOrder: 11,
            ),
            ch(
              id: 13,
              number: 3,
              name: 'Chapter 3',
              scanlator: 'Other',
              sourceOrder: 12,
            ),
            ch(
              id: 14,
              number: 4,
              name: 'Chapter 4',
              scanlator: 'Other',
              sourceOrder: 13,
            ),
          ],
          scanlatorGroup: 'Pref',
          preferred: const ['Pref'],
          keepChapterId: 1,
        );
        // Preferred group used for 1, 2, 4; falls back to Other for uncovered 3;
        // never repeats chapters 1, 2, or 4 from Other.
        expect(rows.map((c) => c.id), [1, 2, 3, 13]);
      },
    );

    test(
      'returns to preferred group after opening a fallback chapter from another group',
      () {
        final rows = applyReaderSessionScanlator(
          [
            ch(id: 1, number: 1, name: 'Ch 1', scanlator: 'Pref', sourceOrder: 0),
            ch(id: 2, number: 1, name: 'Chapter 1', scanlator: 'Other', sourceOrder: 1),
            ch(id: 3, number: 2, name: 'Chapter 2', scanlator: 'Other', sourceOrder: 2),
            ch(id: 4, number: 3, name: 'Ch 3', scanlator: 'Pref', sourceOrder: 3),
            ch(id: 5, number: 3, name: 'Chapter 3', scanlator: 'Other', sourceOrder: 4),
          ],
          scanlatorGroup: 'Other',
          preferred: const ['Pref'],
          keepChapterId: 3,
        );
        // Even though session started on Other (id 3), preferred group Pref
        // still wins for ch 1 and ch 3 instead of staying stuck on Other.
        expect(rows.map((c) => c.id), [1, 3, 4]);
      },
    );

    test(
      'honours ranked preferred order and uses consistent highest-coverage fallback',
      () {
        final rows = applyReaderSessionScanlator(
          [
            // Ch 1: A, B, C -> A (rank 0)
            ch(id: 1, number: 1, name: '1A', scanlator: 'A', sourceOrder: 0),
            ch(id: 2, number: 1, name: '1B', scanlator: 'B', sourceOrder: 1),
            ch(id: 3, number: 1, name: '1C', scanlator: 'C', sourceOrder: 2),
            // Ch 2: B, C -> B (rank 1)
            ch(id: 4, number: 2, name: '2B', scanlator: 'B', sourceOrder: 3),
            ch(id: 5, number: 2, name: '2C', scanlator: 'C', sourceOrder: 4),
            // Ch 3 & Ch 4: uncovered by A and B; C has higher coverage (4) than D (2)
            ch(id: 6, number: 3, name: '3D', scanlator: 'D', sourceOrder: 5),
            ch(id: 7, number: 3, name: '3C', scanlator: 'C', sourceOrder: 6),
            ch(id: 8, number: 4, name: '4C', scanlator: 'C', sourceOrder: 7),
            ch(id: 9, number: 4, name: '4D', scanlator: 'D', sourceOrder: 8),
          ],
          scanlatorGroup: 'A',
          preferred: const ['A', 'B'],
          keepChapterId: 1,
        );
        expect(rows.map((c) => c.id), [1, 4, 7, 8]);
      },
    );

    test(
      'keeps split parts of preferred group while dropping split parts of non-preferred group',
      () {
        final rows = applyReaderSessionScanlator(
          [
            // Ch 1: Pref has 1 full chapter, Other split it into 2 parts
            ch(id: 1, number: 1, name: 'Ch 1', scanlator: 'Pref', sourceOrder: 0),
            ch(id: 2, number: 1, name: 'Ch 1 Pt 1', scanlator: 'Other', sourceOrder: 1),
            ch(id: 3, number: 1, name: 'Ch 1 Pt 2', scanlator: 'Other', sourceOrder: 2),
            // Ch 2: Pref itself has 2 parts, Other has 1
            ch(id: 4, number: 2, name: 'Ch 2 Pt 1', scanlator: 'Pref', sourceOrder: 3),
            ch(id: 5, number: 2, name: 'Ch 2 Pt 2', scanlator: 'Pref', sourceOrder: 4),
            ch(id: 6, number: 2, name: 'Ch 2', scanlator: 'Other', sourceOrder: 5),
          ],
          scanlatorGroup: 'Pref',
          preferred: const ['Pref'],
          keepChapterId: 1,
        );
        expect(rows.map((c) => c.id), [1, 4, 5]);
      },
    );

    test(
      'drops unnumbered extras from non-preferred groups while keeping preferred extras',
      () {
        final rows = applyReaderSessionScanlator(
          [
            ch(id: 1, number: 1, name: 'Ch 1', scanlator: 'Pref', sourceOrder: 0),
            ch(id: 2, number: -1, name: 'Afterword', scanlator: 'Pref', sourceOrder: 1),
            ch(id: 3, number: -1, name: 'Notice', scanlator: 'Other', sourceOrder: 2),
          ],
          scanlatorGroup: 'Pref',
          preferred: const ['Pref'],
          keepChapterId: 1,
        );
        expect(rows.map((c) => c.id), [1, 2]);
      },
    );
  });

  group('mutation release matching', () {
    test('uses the reader match for read/delete and reconciliation', () {
      final rows = [
        ch(id: 1, number: 1, scanlator: 'A', isRead: true),
        ch(id: 2, number: 1, scanlator: 'B'),
      ];
      expect(duplicateChapterIds(rows, 1), [1, 2]);
      expect(expandIdsForDuplicates(rows, [1]), [1, 2]);
      expect(reconcileIdsForReadNumbers(rows), [2]);
    });

    test(
      'matches alternate releases across groups even with different titles and non-adjacent sourceOrder',
      () {
        final rows = [
          ch(
            id: 1,
            number: 5,
            name: 'Ch. 5 - Title',
            scanlator: 'A',
            isRead: true,
            sourceOrder: 0,
          ),
          ch(
            id: 2,
            number: 6,
            name: 'Ch. 6',
            scanlator: 'A',
            sourceOrder: 1,
          ),
          ch(
            id: 3,
            number: 5,
            name: 'Chapter 5',
            scanlator: 'B',
            sourceOrder: 10,
          ),
        ];
        expect(duplicateChapterIds(rows, 1), [1, 3]);
        expect(expandIdsForDuplicates(rows, [1]), [1, 3]);
        expect(reconcileIdsForReadNumbers(rows), [3]);
      },
    );

    test(
      'does not mark a second same-number chapter from the same group as duplicate',
      () {
        final rows = [
          ch(
            id: 1,
            number: 1,
            name: 'Vol. 1 Ch. 1',
            scanlator: 'A',
            isRead: true,
            sourceOrder: 0,
          ),
          ch(
            id: 2,
            number: 1,
            name: 'Vol. 2 Ch. 1',
            scanlator: 'A',
            sourceOrder: 10,
          ),
        ];
        expect(duplicateChapterIds(rows, 1), [1]);
        expect(reconcileIdsForReadNumbers(rows), isEmpty);
      },
    );

    test('keeps .5 side chapters untouched unless identically numbered and read', () {
      final rows = [
        ch(id: 1, number: 11, scanlator: 'A', isRead: true),
        ch(id: 2, number: 11.5, name: 'Chapter 11.5', scanlator: 'B'),
        ch(id: 3, number: 43, scanlator: 'A', isRead: true),
        ch(id: 4, number: 43.5, name: 'Chapter 43.5', scanlator: 'B'),
        ch(id: 5, number: 15.5, scanlator: 'A', isRead: true),
        ch(id: 6, number: 15.5, scanlator: 'B'),
      ];
      final matches = reconcileMatchesForReadNumbers(rows);
      expect(matches.map((m) => m.targetChapter.id), [6]);
      expect(matches.single.kind, ScanlatorMatchKind.exactNumber);
    });

    test('marks split parts (2.1, 2.2) read when full chapter 2 was read from another group', () {
      final rows = [
        ch(id: 1, number: 2, name: 'Chapter 2', scanlator: 'A', isRead: true),
        ch(id: 2, number: 2.1, name: 'Chapter 2.1', scanlator: 'B'),
        ch(id: 3, number: 2.2, name: 'Chapter 2.2', scanlator: 'B'),
        // Same group A 2.3 alongside A 2.0 must NOT be marked read:
        ch(id: 4, number: 2.3, name: 'Chapter 2.3', scanlator: 'A'),
        // Extra / bonus / side title from B must NOT be marked read:
        ch(id: 5, number: 2.4, name: 'Chapter 2.4 Extra', scanlator: 'B'),
        // .5 from B must NOT be marked read:
        ch(id: 6, number: 2.5, name: 'Chapter 2.5', scanlator: 'B'),
      ];
      final matches = reconcileMatchesForReadNumbers(rows);
      expect(matches.map((m) => m.targetChapter.id), [2, 3]);
      for (final m in matches) {
        expect(m.kind, ScanlatorMatchKind.fullToSplit);
        expect(m.matchedByChapters.map((c) => c.id), [1]);
      }
    });

    test('marks single early split drop 2.1 read when full chapter 2 is already read', () {
      final rows = [
        ch(id: 1, number: 2, scanlator: 'A', isRead: true),
        ch(id: 2, number: 2.1, name: 'Chapter 2 pt 1', scanlator: 'B'),
      ];
      final matches = reconcileMatchesForReadNumbers(rows);
      expect(matches.map((m) => m.targetChapter.id), [2]);
      expect(matches.single.kind, ScanlatorMatchKind.fullToSplit);
    });

    test('marks full chapter 2 read only when all split parts (>= 2) in another group are read', () {
      // Only 2.1 read, 2.2 unread -> must NOT mark full 2 read.
      final incomplete = [
        ch(id: 1, number: 2.1, scanlator: 'A', isRead: true),
        ch(id: 2, number: 2.2, scanlator: 'A', isRead: false),
        ch(id: 3, number: 2, scanlator: 'B', isRead: false),
      ];
      expect(reconcileIdsForReadNumbers(incomplete), isEmpty);

      // Only a single 2.1 read (no 2.2 exists yet) -> must NOT mark full 2 read.
      final singleOnly = [
        ch(id: 1, number: 2.1, scanlator: 'A', isRead: true),
        ch(id: 3, number: 2, scanlator: 'B', isRead: false),
      ];
      expect(reconcileIdsForReadNumbers(singleOnly), isEmpty);

      // Both 2.1 and 2.2 read (with unread 2.5 extra) -> marks full 2 read, ignores 2.5.
      final complete = [
        ch(id: 1, number: 2.1, scanlator: 'A', isRead: true, sourceOrder: 0),
        ch(id: 2, number: 2.2, scanlator: 'A', isRead: true, sourceOrder: 1),
        ch(id: 3, number: 2.5, name: 'Ch 2.5', scanlator: 'A', isRead: false, sourceOrder: 2),
        ch(id: 4, number: 2, scanlator: 'B', isRead: false, sourceOrder: 3),
      ];
      final matches = reconcileMatchesForReadNumbers(complete);
      expect(matches.map((m) => m.targetChapter.id), [4]);
      expect(matches.single.kind, ScanlatorMatchKind.splitToFull);
      expect(matches.single.matchedByChapters.map((c) => c.id), [1, 2]);
    });

    test('protects standalone high-decimal (.6+) bonus chapters while allowing 6-part splits', () {
      final standaloneHigh = [
        ch(id: 1, number: 5, scanlator: 'A', isRead: true),
        ch(id: 2, number: 5.6, name: 'Chapter 5.6', scanlator: 'B'),
      ];
      expect(reconcileIdsForReadNumbers(standaloneHigh), isEmpty);

      final sixPartSplit = [
        ch(id: 1, number: 5, scanlator: 'A', isRead: true),
        ch(id: 2, number: 5.1, scanlator: 'B', sourceOrder: 1),
        ch(id: 3, number: 5.2, scanlator: 'B', sourceOrder: 2),
        ch(id: 4, number: 5.6, scanlator: 'B', sourceOrder: 3),
      ];
      expect(reconcileIdsForReadNumbers(sixPartSplit), [2, 3, 4]);
    });
  });
}
