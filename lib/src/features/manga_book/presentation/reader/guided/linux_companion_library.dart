// Copyright (c) 2026 Contributors to the Suwayomi project
// SPDX-License-Identifier: MPL-2.0

part of 'linux_companion.dart';

class _Library extends StatelessWidget {
  const _Library({
    required this.data,
    required this.fresh,
    required this.onShelfChanged,
  });
  final _Payload data;
  final bool fresh;
  final ValueChanged<bool> onShelfChanged;

  @override
  Widget build(BuildContext context) {
    final spotlight = _map(data['spotlight']);
    final download = _map(data['downloadSummary']);
    final catchUp = _map(data['catchUpContext']);
    final mangaId = spotlight['mangaId'];
    final items = _rows(data[fresh ? 'freshUpdates' : 'recentItems']).toList();
    final surface = _color(
      data['surfaceColor'],
      Theme.of(context).colorScheme.surfaceContainer,
    );

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: data['isUpdating'] == true
                        ? null
                        : () => _send('onTriggerLibraryUpdate'),
                    child: Text(
                      data['isUpdating'] == true
                          ? _label(data['updateProgressLabel'])
                          : 'Update library',
                    ),
                  ),
                  TextButton(
                    onPressed: () => _send('onOpenRandomManga'),
                    child: const Text('Random'),
                  ),
                  TextButton(
                    onPressed: () => _send('onOpenDownloads'),
                    child: const Text('Downloads'),
                  ),
                ],
              ),
              if (spotlight.isNotEmpty)
                Card(
                  color: surface,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 12,
                      children: [
                        _Cover(
                          path: _label(spotlight['coverPath']),
                          width: 84,
                          height: 118,
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 4,
                            children: [
                              Text(
                                _label(spotlight['title']),
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                              Text(_label(spotlight['subtitle'])),
                              _MetadataLabels(
                                labels:
                                    (spotlight['genres'] as List?)
                                        ?.whereType<String>() ??
                                    const [],
                              ),
                              if (_label(spotlight['description']).isNotEmpty)
                                Text(
                                  _label(spotlight['description']),
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              Wrap(
                                children: [
                                  if (_label(
                                        spotlight['resumeLabel'],
                                      ).isNotEmpty ||
                                      spotlight['resumeChapterId'] is int)
                                    FilledButton(
                                      onPressed: () {
                                        final chapterId =
                                            spotlight['resumeChapterId'];
                                        if (chapterId is int) {
                                          _openChapter(mangaId, chapterId);
                                        } else {
                                          _send('onOpenManga', {
                                            'mangaId': mangaId,
                                          });
                                        }
                                      },
                                      child: _CompanionActionLabel(
                                        label:
                                            spotlight['resumeLabel']
                                                as String? ??
                                            'Resume',
                                        prompt:
                                            data['showGamepadPrompts'] ==
                                                    true &&
                                                spotlight['isHighlighted'] ==
                                                    true
                                            ? 'SELECT'
                                            : null,
                                      ),
                                    ),
                                  TextButton(
                                    onPressed: () => _send('onOpenManga', {
                                      'mangaId': mangaId,
                                    }),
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
              if (catchUp.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  'Up-next chapters',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (spotlight.isEmpty)
                  const Text(
                    'Highlight a Catch-up series on the top screen to inspect its unread chapters.',
                  )
                else ...[
                  _MetadataLabels(
                    labels: [
                      for (final key in [
                        'summaryLabel',
                        'statusLabel',
                        'lastReadLabel',
                        'latestDropLabel',
                        'authorLabel',
                      ])
                        _label(catchUp[key]),
                      ...?(catchUp['categoryNames'] as List?)
                          ?.whereType<String>(),
                      ...?(catchUp['allGenres'] as List?)?.whereType<String>(),
                    ],
                  ),
                  if (_label(catchUp['fullDescription']).isNotEmpty)
                    Text(_label(catchUp['fullDescription'])),
                  if (catchUp['chaptersLoading'] == true)
                    const LinearProgressIndicator()
                  else
                    for (final chapter in _rows(catchUp['chapters']))
                      ListTile(
                        title: Text(_label(chapter['name'])),
                        subtitle: Text(_label(chapter['releaseDate'])),
                        trailing:
                            (catchUp['newChapterIds'] as List?)?.contains(
                                  chapter['id'],
                                ) ==
                                true
                            ? const Text('New')
                            : null,
                        onTap: () => _openChapter(mangaId, chapter['id']),
                      ),
                ],
              ] else ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(
                          value: false,
                          label: Text('Continue reading'),
                        ),
                        ButtonSegment(
                          value: true,
                          label: Text('Fresh updates'),
                        ),
                      ],
                      selected: {fresh},
                      onSelectionChanged: (value) =>
                          onShelfChanged(value.single),
                    ),
                  ),
                ),
                if (items.isEmpty)
                  Text(
                    fresh
                        ? 'All caught up. No unread updates.'
                        : 'Start a chapter to add it to Continue reading.',
                  )
                else
                  SizedBox(
                    height: 172,
                    child: ListView.separated(
                      key: ValueKey(fresh),
                      scrollDirection: Axis.horizontal,
                      itemCount: items.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, index) {
                        final item = items[index];
                        final progress = _number(item['progressFraction']);
                        return SizedBox(
                          width: 116,
                          child: Card(
                            color: surface,
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: () => item['chapterId'] is int
                                  ? _openChapter(
                                      item['mangaId'],
                                      item['chapterId'],
                                    )
                                  : _send('onOpenManga', {
                                      'mangaId': item['mangaId'],
                                    }),
                              child: Padding(
                                padding: const EdgeInsets.all(6),
                                child: Column(
                                  spacing: 3,
                                  children: [
                                    Expanded(
                                      child: _Cover(
                                        path: _label(item['coverPath']),
                                        width: double.infinity,
                                      ),
                                    ),
                                    Text(
                                      _label(item['mangaTitle']),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      [
                                            if (fresh)
                                              _label(item['updatedLabel'])
                                            else ...[
                                              _label(item['chapterName']),
                                              _label(item['progressLabel']),
                                            ],
                                          ]
                                          .where((part) => part.isNotEmpty)
                                          .join(' • '),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.labelSmall,
                                    ),
                                    if (progress > 0)
                                      LinearProgressIndicator(
                                        value: progress.clamp(0, 1),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ],
          ),
        ),
        if (download.isNotEmpty)
          Material(
            color: surface,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                spacing: 12,
                children: [
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(
                          [
                            _label(download['currentMangaTitle']),
                            _label(download['currentChapterName']),
                          ].where((part) => part.isNotEmpty).join(' • '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        LinearProgressIndicator(
                          value: _number(
                            download['chapterProgress'],
                          ).clamp(0, 1),
                        ),
                        LinearProgressIndicator(
                          minHeight: 2,
                          value: _number(
                            download['overallProgress'],
                          ).clamp(0, 1),
                        ),
                        Text(
                          "${download['completedCount'] ?? 0} / ${download['totalCount'] ?? 0}",
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () => _send('onToggleDownloads'),
                    child: Text(
                      download['isRunning'] == true
                          ? 'Pause downloads'
                          : 'Resume downloads',
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _CompanionActionLabel extends StatelessWidget {
  const _CompanionActionLabel({required this.label, this.prompt});
  final String label;
  final String? prompt;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 6,
    children: [
      Text(label),
      if (prompt case final key?)
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(
              color:
                  DefaultTextStyle.of(context).style.color ??
                  Theme.of(context).colorScheme.onSurface,
            ),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            child: Text(key, style: const TextStyle(fontSize: 9)),
          ),
        ),
    ],
  );
}

class _MetadataLabels extends StatelessWidget {
  const _MetadataLabels({required this.labels});
  final Iterable<String> labels;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 5,
    runSpacing: 4,
    children: [
      for (final label in labels.where((label) => label.isNotEmpty))
        Chip(
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          label: Text(label),
        ),
    ],
  );
}

class _Cover extends StatelessWidget {
  const _Cover({required this.path, this.width = 40, this.height = 56});
  final String path;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: height,
    child: path.isEmpty
        ? const Icon(Icons.book_outlined)
        : Image(
            image: AvifAwareFileImage(File(path)),
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const Icon(Icons.book_outlined),
          ),
  );
}
