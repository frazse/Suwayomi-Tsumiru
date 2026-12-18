// Copyright (c) 2026 Contributors to the Suwayomi project
// SPDX-License-Identifier: MPL-2.0

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../../utils/avif/avif_file_image_io.dart';
import '../widgets/reader_mode/infinity_continuous/tall_page_image.dart';

const _channel = MethodChannel('tsumiru/dual_screen');
typedef _Payload = Map<Object?, Object?>;

_Payload _map(Object? value) => value is Map ? _Payload.from(value) : {};
Iterable<_Payload> _rows(Object? value) =>
    value is List ? value.whereType<Map>().map(_map) : const [];
String _label(Object? value) => value is String ? value : '';
double _number(Object? value) => value is num ? value.toDouble() : 0;
Color _color(Object? value, Color fallback) =>
    value is int ? Color(value) : fallback;

void _send(String method, [Map<String, Object?>? arguments]) {
  unawaited(_channel.invokeMethod<void>(method, arguments));
}

void _openChapter(Object? mangaId, Object? chapterId) {
  if (mangaId is int && chapterId is int) {
    _send('onOpenChapter', {'mangaId': mangaId, 'chapterId': chapterId});
  }
}

class LinuxDualScreenCompanion extends StatefulWidget {
  const LinuxDualScreenCompanion({super.key});

  @override
  State<LinuxDualScreenCompanion> createState() =>
      _LinuxDualScreenCompanionState();
}

class _LinuxDualScreenCompanionState extends State<LinuxDualScreenCompanion> {
  final _states = <String, _Payload>{};
  var _mode = 'library';

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler((call) async {
      if (!mounted) return;
      final data = _map(call.arguments);
      setState(() {
        if (call.method == 'setMode') {
          _mode = _label(data['mode']);
        } else {
          _states[call.method] = data;
        }
      });
    });
    _send('ready');
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data =
        _states[switch (_mode) {
          'reader' => 'updateState',
          'webtoonSplit' => 'updateWebtoonSplit',
          'details' => 'updateDetailsState',
          _ => 'updateLibraryState',
        }] ??
        {};
    final background = _color(data['backgroundColor'], Colors.black);
    final accent = _color(data['accentColor'], Colors.indigoAccent);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: accent,
          brightness: ThemeData.estimateBrightnessForColor(background),
        ),
      ),
      home: Scaffold(
        backgroundColor: background,
        body: switch (_mode) {
          'reader' => _PagedOverview(data: data, accent: accent),
          'webtoonSplit' => _LongStrip(data: data),
          'details' => _Chapters(data: data),
          _ => _Library(data: data),
        },
      ),
    );
  }
}

class _PageSize extends StatefulWidget {
  const _PageSize({super.key, required this.path, required this.builder});
  final String path;
  final Widget Function(Size size) builder;

  @override
  State<_PageSize> createState() => _PageSizeState();
}

class _PageSizeState extends State<_PageSize> {
  late Future<Size> _size = tallPageIntrinsicSize(widget.path);

  @override
  void didUpdateWidget(covariant _PageSize oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) {
      _size = tallPageIntrinsicSize(widget.path);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Size>(
    future: _size,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return const Center(child: Icon(Icons.broken_image_outlined));
      }
      final size = snapshot.data;
      if (size == null) return const SizedBox.shrink();
      return widget.builder(size);
    },
  );
}

Rect _cropBounds(Size size, Rect? crop) {
  final full = Offset.zero & size;
  if (crop == null || !full.overlaps(crop)) return full;
  return full.intersect(crop);
}

class _ReaderImage extends StatelessWidget {
  const _ReaderImage({
    required this.path,
    required this.bounds,
    required this.sourceSize,
    required this.scale,
    this.visibleSourceRows,
  });
  final String path;
  final Rect bounds;
  final Size sourceSize;
  final double scale;
  final ({double start, double end})? visibleSourceRows;

  @override
  Widget build(BuildContext context) {
    final width = sourceSize.width * scale;
    final image = Image(
      image: AvifAwareFileImage(File(path)),
      fit: BoxFit.fill,
      errorBuilder: (_, _, _) =>
          const Center(child: Icon(Icons.broken_image_outlined)),
    );
    return SizedBox(
      width: bounds.width * scale,
      height: bounds.height * scale,
      child: Stack(
        clipBehavior: Clip.hardEdge,
        children: [
          Positioned(
            left: -bounds.left * scale,
            top: -bounds.top * scale,
            width: width,
            height: sourceSize.height * scale,
            child: visibleSourceRows != null
                ? TallPageImage(
                    cacheKey: path,
                    filePath: () async => path,
                    limit: 4096,
                    cutToScreens: true,
                    visibleSourceRows: visibleSourceRows,
                    crossAxisExtent: width,
                    horizontal: false,
                    naturalSize: false,
                    placeholder: const SizedBox.shrink(),
                    onSize: (_) {},
                    fallback: image,
                  )
                : image,
          ),
        ],
      ),
    );
  }
}

Rect _readRect(_Payload data) => Rect.fromLTRB(
  _number(data['left']),
  _number(data['top']),
  _number(data['right']),
  _number(data['bottom']),
);

class _PagedOverview extends StatelessWidget {
  const _PagedOverview({required this.data, required this.accent});
  final _Payload data;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final path = _label(data['imagePath']);
    final guided = data['guidedEnabled'] == true;
    final panels = _rows(data['panels']).map(_readRect).toList();
    final selected = data['panelIndex'];
    final crop = data['cropRect'];
    return Column(
      children: [
        Expanded(
          child: path.isEmpty
              ? const SizedBox.shrink()
              : _PageSize(
                  path: path,
                  builder: (size) => LayoutBuilder(
                    builder: (context, constraints) {
                      final bounds = _cropBounds(
                        size,
                        crop is Map ? _readRect(_map(crop)) : null,
                      );
                      final scale = math.min(
                        constraints.maxWidth / bounds.width,
                        constraints.maxHeight / bounds.height,
                      );
                      final width = bounds.width * scale;
                      final height = bounds.height * scale;
                      return Center(
                        child: SizedBox(
                          width: width,
                          height: height,
                          child: Stack(
                            children: [
                              _ReaderImage(
                                path: path,
                                bounds: bounds,
                                sourceSize: size,
                                scale: scale,
                              ),
                              if (guided)
                                for (var i = 0; i < panels.length; i++)
                                  Positioned.fromRect(
                                    rect: Rect.fromLTRB(
                                      panels[i].left * width,
                                      panels[i].top * height,
                                      panels[i].right * width,
                                      panels[i].bottom * height,
                                    ),
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () => _send('onPanelTapped', {
                                        'panelIndex': i,
                                      }),
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: i == selected
                                              ? Colors.transparent
                                              : Colors.black38,
                                          border: Border.all(
                                            color: i == selected
                                                ? accent
                                                : accent.withValues(alpha: .5),
                                            width: i == selected ? 3 : 1,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TextButton(
              onPressed: () => _send('onNavigate', {'direction': 'previous'}),
              child: const Text('Previous'),
            ),
            Text(
              '${_number(data['pageIndex']).toInt() + 1} / ${data['pageCount'] ?? 0}',
            ),
            TextButton(
              onPressed: () => _send('onToggleGuided'),
              child: Text(guided ? 'Guided ON' : 'Guided OFF'),
            ),
            TextButton(
              onPressed: () => _send('onNavigate', {'direction': 'next'}),
              child: const Text('Next'),
            ),
          ],
        ),
      ],
    );
  }
}

class _LongStrip extends StatelessWidget {
  const _LongStrip({required this.data});
  final _Payload data;

  void _gesture(String phase, [double value = 0]) =>
      _send('onWebtoonGesture', {'phase': phase, 'value': value});

  @override
  Widget build(BuildContext context) {
    final pages = _rows(data['pages']).toList();
    return Listener(
      onPointerSignal: (event) {
        if (event is PointerScrollEvent && event.scrollDelta.dy != 0) {
          _gesture('start');
          _gesture('update', -event.scrollDelta.dy);
          _gesture('end');
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragStart: (_) => _gesture('start'),
        onVerticalDragUpdate: (event) => _gesture('update', event.delta.dy),
        onVerticalDragEnd: (event) =>
            _gesture('end', event.velocity.pixelsPerSecond.dy),
        onVerticalDragCancel: () => _gesture('cancel'),
        child: SizedBox.expand(
          child: LayoutBuilder(
            builder: (context, constraints) => _StripPages(
              pages: pages,
              index: 0,
              width: constraints.maxWidth,
              remaining: constraints.maxHeight,
              fraction: _number(data['fraction']).clamp(0, 1),
            ),
          ),
        ),
      ),
    );
  }
}

class _StripPages extends StatelessWidget {
  const _StripPages({
    required this.pages,
    required this.index,
    required this.width,
    required this.remaining,
    required this.fraction,
  });
  final List<_Payload> pages;
  final int index;
  final double width;
  final double remaining;
  final double fraction;

  @override
  Widget build(BuildContext context) {
    if (index >= pages.length || remaining <= 0) return const SizedBox.shrink();
    final page = pages[index];
    final path = _label(page['path']);
    final crop = page['crop'];
    return _PageSize(
      key: ValueKey(path),
      path: path,
      builder: (size) {
        final bounds = _cropBounds(
          size,
          crop is List && crop.length == 4
              ? Rect.fromLTRB(
                  _number(crop[0]),
                  _number(crop[1]),
                  _number(crop[2]),
                  _number(crop[3]),
                )
              : null,
        );
        final scale = width / bounds.width;
        final pageHeight = bounds.height * scale;
        final hidden = pageHeight * fraction;
        final visible = math.min(remaining, pageHeight - hidden);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: width,
              height: visible,
              child: Stack(
                clipBehavior: Clip.hardEdge,
                children: [
                  Positioned(
                    top: -hidden,
                    child: _ReaderImage(
                      path: path,
                      bounds: bounds,
                      sourceSize: size,
                      scale: scale,
                      visibleSourceRows: (
                        start: bounds.top + hidden / scale,
                        end: bounds.top + (hidden + visible) / scale,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            _StripPages(
              pages: pages,
              index: index + 1,
              width: width,
              remaining: remaining - visible,
              fraction: 0,
            ),
          ],
        );
      },
    );
  }
}

class _Library extends StatelessWidget {
  const _Library({required this.data});
  final _Payload data;

  @override
  Widget build(BuildContext context) {
    final spotlight = _map(data['spotlight']);
    final download = _map(data['downloadSummary']);
    final mangaId = spotlight['mangaId'];
    return ListView(
      padding: const EdgeInsets.all(16),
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
            if (download.isNotEmpty)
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
        if (download.isNotEmpty) ...[
          Text(_label(download['currentMangaTitle'])),
          LinearProgressIndicator(
            value: _number(download['overallProgress']).clamp(0, 1),
          ),
        ],
        if (spotlight.isNotEmpty)
          Card(
            child: ListTile(
              leading: _Cover(path: _label(spotlight['coverPath'])),
              title: Text(_label(spotlight['title'])),
              subtitle: Text(_label(spotlight['subtitle'])),
              onTap: () => _send('onOpenManga', {'mangaId': mangaId}),
              trailing: spotlight['resumeChapterId'] is int
                  ? TextButton(
                      onPressed: () =>
                          _openChapter(mangaId, spotlight['resumeChapterId']),
                      child: const Text('Resume'),
                    )
                  : null,
            ),
          ),
        for (final (label, key) in const [
          ('Continue reading', 'recentItems'),
          ('Fresh updates', 'freshUpdates'),
        ])
          if (_rows(data[key]).isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(
                label,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            for (final item in _rows(data[key]))
              ListTile(
                leading: _Cover(path: _label(item['coverPath'])),
                title: Text(_label(item['mangaTitle'])),
                subtitle: Text(
                  _label(item['chapterName'] ?? item['updatedLabel']),
                ),
                onTap: () => _openChapter(item['mangaId'], item['chapterId']),
              ),
          ],
      ],
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.path});
  final String path;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 40,
    height: 56,
    child: path.isEmpty
        ? const Icon(Icons.book_outlined)
        : Image(
            image: AvifAwareFileImage(File(path)),
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const Icon(Icons.book_outlined),
          ),
  );
}

class _Chapters extends StatelessWidget {
  const _Chapters({required this.data});
  final _Payload data;

  @override
  Widget build(BuildContext context) {
    final mangaId = data['mangaId'];
    final chapters = _rows(data['chapters']).toList();
    return Column(
      children: [
        ListTile(
          title: Text(_label(data['mangaTitle'])),
          trailing: data['resumeChapterId'] is int
              ? TextButton(
                  onPressed: () =>
                      _openChapter(mangaId, data['resumeChapterId']),
                  child: Text(data['resumeLabel'] as String? ?? 'Resume'),
                )
              : null,
        ),
        Wrap(
          spacing: 8,
          children: [
            for (final (filter, label) in const [
              ('all', 'All'),
              ('unread', 'Unread'),
              ('downloaded', 'Downloaded'),
            ])
              ChoiceChip(
                label: Text(label),
                selected: data['filterMode'] == filter,
                onSelected: (selected) {
                  if (selected) {
                    _send('onDetailsFilterChanged', {'filterMode': filter});
                  }
                },
              ),
            TextButton(
              onPressed: () => _send('onDetailsToggleSort'),
              child: const Text('Reverse chapter order'),
            ),
          ],
        ),
        Expanded(
          child: ListView.builder(
            itemCount: chapters.length,
            itemBuilder: (context, index) {
              final chapter = chapters[index];
              final isRead = chapter['isRead'] == true;
              final bookmarked = chapter['isBookmarked'] == true;
              return ListTile(
                selected: chapter['isCurrent'] == true,
                leading: Icon(
                  isRead ? Icons.check_circle_outline : Icons.circle_outlined,
                ),
                title: Text(_label(chapter['name'])),
                subtitle: Text(
                  [chapter['scanlator'], chapter['releaseDate']]
                      .whereType<String>()
                      .where((label) => label.isNotEmpty)
                      .join(' · '),
                ),
                onTap: () => _openChapter(mangaId, chapter['id']),
                trailing: PopupMenuButton<String>(
                  onSelected: (action) => _send('onDetailsChapterAction', {
                    'mangaId': mangaId,
                    'action': action,
                    'chapterIds': [chapter['id']],
                  }),
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: isRead ? 'markUnread' : 'markRead',
                      child: Text(isRead ? 'Mark unread' : 'Mark read'),
                    ),
                    PopupMenuItem(
                      value: bookmarked ? 'unbookmark' : 'bookmark',
                      child: Text(bookmarked ? 'Remove bookmark' : 'Bookmark'),
                    ),
                    if (data['canDownload'] == true &&
                        chapter['isDownloaded'] != true)
                      const PopupMenuItem(
                        value: 'download',
                        child: Text('Download'),
                      ),
                    if (data['canDownload'] == true &&
                        data['offlineEnabled'] == true &&
                        chapter['isOnDevice'] != true)
                      const PopupMenuItem(
                        value: 'keepOffline',
                        child: Text('Keep offline'),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
