// Copyright (c) 2026 Contributors to the Suwayomi project
// SPDX-License-Identifier: MPL-2.0

part of 'linux_companion.dart';

class _CatchUp extends StatelessWidget {
  const _CatchUp({
    required this.data,
    required this.spotlight,
    required this.catchUp,
    required this.surface,
  });

  final _Payload data;
  final _Payload spotlight;
  final _Payload catchUp;
  final Color surface;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = _color(data['accentColor'], theme.colorScheme.primary);
    final text = _color(data['textColor'], theme.colorScheme.onSurface);
    final mangaId = spotlight['mangaId'];
    final chapters = _rows(catchUp['chapters']).toList();
    final newChapters = (catchUp['newChapterIds'] as List?)?.toSet() ?? {};
    final resume = spotlight['resumeChapterId'];
    final summary = _label(catchUp['summaryLabel']);
    final highlighted = spotlight['isHighlighted'] == true;
    final loading = catchUp['chaptersLoading'] == true;

    return Padding(
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  spacing: 4,
                  children: [
                    Expanded(
                      child: Text(
                        [
                          highlighted ? 'CATCH-UP SPOTLIGHT' : 'CATCH-UP',
                          if (summary.isNotEmpty) summary,
                        ].join('  •  '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: accent,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: data['isUpdating'] == true
                          ? null
                          : () => _send('onTriggerLibraryUpdate'),
                      child: Text(
                        data['isUpdating'] == true
                            ? _label(data['updateProgressLabel'])
                            : 'Update',
                      ),
                    ),
                  ],
                ),
                Expanded(
                  child: Card(
                    color: surface,
                    margin: EdgeInsets.zero,
                    clipBehavior: Clip.antiAlias,
                    child: spotlight.isEmpty
                        ? const Center(
                            child: Text(
                              'All caught up for your selected categories.',
                            ),
                          )
                        : Padding(
                            padding: const EdgeInsets.all(10),
                            child: LayoutBuilder(
                              builder: (context, constraints) => Row(
                                spacing: 10,
                                children: [
                                  _Cover(
                                    path: _label(spotlight['coverPath']),
                                    width: math.min(
                                      constraints.maxWidth * .28,
                                      constraints.maxHeight * .70,
                                    ),
                                    height: constraints.maxHeight,
                                  ),
                                  Expanded(
                                    child: ListView(
                                      key: ValueKey(mangaId),
                                      primary: false,
                                      children: [
                                        Text(
                                          _label(spotlight['title']),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.titleMedium,
                                        ),
                                        if (_label(
                                          spotlight['subtitle'],
                                        ).isNotEmpty)
                                          Text(
                                            _label(spotlight['subtitle']),
                                            style: theme.textTheme.labelMedium
                                                ?.copyWith(color: accent),
                                          ),
                                        _CatchUpTags(
                                          labels: [
                                            ...?(spotlight['genres'] as List?)
                                                ?.whereType<String>(),
                                          ],
                                        ),
                                        if (_label(
                                          spotlight['description'],
                                        ).isNotEmpty)
                                          Text(
                                            _label(spotlight['description']),
                                            maxLines: 3,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodySmall,
                                          ),
                                        Wrap(
                                          spacing: 4,
                                          children: [
                                            if (resume is int ||
                                                _label(
                                                  spotlight['resumeLabel'],
                                                ).isNotEmpty)
                                              FilledButton(
                                                onPressed: () => resume is int
                                                    ? _openChapter(
                                                        mangaId,
                                                        resume,
                                                      )
                                                    : _send('onOpenManga', {
                                                        'mangaId': mangaId,
                                                      }),
                                                child: _CompanionActionLabel(
                                                  label:
                                                      spotlight['resumeLabel']
                                                          as String? ??
                                                      'Resume',
                                                  prompt:
                                                      data['showGamepadPrompts'] ==
                                                              true &&
                                                          highlighted
                                                      ? 'SELECT'
                                                      : null,
                                                ),
                                              ),
                                            TextButton(
                                              onPressed: () => _send(
                                                'onOpenManga',
                                                {'mangaId': mangaId},
                                              ),
                                              child: const Text('Details'),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 5,
              children: [
                Text(
                  chapters.isEmpty
                      ? 'UP-NEXT CHAPTERS'
                      : 'UP-NEXT CHAPTERS (${chapters.length})',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Expanded(
                  child: ListView(
                    key: PageStorageKey(('catch-up-chapters', mangaId)),
                    primary: false,
                    children: [
                      if (spotlight.isEmpty)
                        const Text(
                          'Highlight a Catch-up series on the top screen to inspect its unread chapters.',
                        )
                      else ...[
                        _CatchUpTags(
                          labels: [
                            _label(catchUp['statusLabel']),
                            _label(catchUp['lastReadLabel']),
                            _label(catchUp['latestDropLabel']),
                            ...?(catchUp['categoryNames'] as List?)
                                ?.whereType<String>(),
                            ..._label(catchUp['authorLabel']).split('•'),
                          ],
                        ),
                        if (chapters.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                              loading
                                  ? 'Loading unread chapters…'
                                  : 'No unread chapters for this series.',
                            ),
                          )
                        else
                          for (final chapter in chapters)
                            _CatchUpChapter(
                              chapter: chapter,
                              isNew: newChapters.contains(chapter['id']),
                              accent: accent,
                              surface: surface,
                              mutedText: text.withValues(alpha: .7),
                              onTap: () => _openChapter(mangaId, chapter['id']),
                            ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CatchUpTags extends StatelessWidget {
  const _CatchUpTags({required this.labels});
  final List<String> labels;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final label
            in labels
                .map((label) => label.trim())
                .where((label) => label.isNotEmpty))
          DecoratedBox(
            decoration: BoxDecoration(
              color: theme.colorScheme.onSurface.withValues(alpha: .10),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              child: Text(label, style: theme.textTheme.labelSmall),
            ),
          ),
      ],
    );
  }
}

class _CatchUpChapter extends StatelessWidget {
  const _CatchUpChapter({
    required this.chapter,
    required this.isNew,
    required this.accent,
    required this.surface,
    required this.mutedText,
    required this.onTap,
  });

  final _Payload chapter;
  final bool isNew;
  final Color accent;
  final Color surface;
  final Color mutedText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final current = chapter['isCurrent'] == true;
    final lastPage = _number(chapter['lastPageRead']).toInt();
    final pageCount = _number(chapter['pageCount']).toInt();
    final metadata = [
      if (current) 'Up next',
      _label(chapter['releaseDate']),
      if (lastPage > 0)
        'p.${lastPage + 1}${pageCount > 0 ? '/$pageCount' : ''}',
      _label(chapter['scanlator']),
      if (chapter['isDownloaded'] == true) 'DL',
      if (chapter['isBookmarked'] == true) '★',
    ].where((part) => part.trim().isNotEmpty).join('  •  ');
    return Card(
      margin: const EdgeInsets.only(top: 5),
      color: current
          ? Color.alphaBlend(accent.withValues(alpha: .18), surface)
          : surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: current ? accent : mutedText.withValues(alpha: .18),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Row(
            spacing: 8,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      spacing: 5,
                      children: [
                        Flexible(
                          child: Text(
                            _label(chapter['name']),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall,
                          ),
                        ),
                        if (isNew)
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: accent,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 2,
                              ),
                              child: Text(
                                'NEW',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onPrimary,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (metadata.isNotEmpty)
                      Text(
                        metadata,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: current ? accent : mutedText,
                        ),
                      ),
                  ],
                ),
              ),
              Icon(Icons.play_arrow, size: 16, color: accent),
            ],
          ),
        ),
      ),
    );
  }
}
