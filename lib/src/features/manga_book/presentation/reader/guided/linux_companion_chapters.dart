// Copyright (c) 2026 Contributors to the Suwayomi project
// SPDX-License-Identifier: MPL-2.0

part of 'linux_companion.dart';

class _Chapters extends StatefulWidget {
  const _Chapters({required this.data});
  final _Payload data;

  @override
  State<_Chapters> createState() => _ChaptersState();
}

class _ChaptersState extends State<_Chapters> {
  final _selection = <int>{};

  @override
  void didUpdateWidget(covariant _Chapters oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.data['mangaId'] != oldWidget.data['mangaId']) {
      _selection.clear();
    } else {
      final visible = _rows(
        widget.data['chapters'],
      ).map((item) => item['id']).toSet();
      _selection.removeWhere((id) => !visible.contains(id));
    }
  }

  void _toggle(int id) => setState(() {
    if (!_selection.remove(id)) _selection.add(id);
  });

  List<PopupMenuEntry<String>> _actions(
    List<_Payload> chapters, {
    bool single = false,
  }) {
    final allBookmarked = chapters.every(
      (chapter) => chapter['isBookmarked'] == true,
    );
    final hasDownloaded = chapters.any(
      (chapter) => chapter['isDownloaded'] == true,
    );
    final onDevice = chapters.any((chapter) => chapter['isOnDevice'] == true);
    final canDownload = widget.data['canDownload'] == true;
    final offline = widget.data['offlineEnabled'] == true;
    return [
      if (single) const PopupMenuItem(value: 'select', child: Text('Select')),
      if (!single || chapters.single['isRead'] != true)
        const PopupMenuItem(value: 'markRead', child: Text('Mark read')),
      if (!single || chapters.single['isRead'] == true)
        const PopupMenuItem(value: 'markUnread', child: Text('Mark unread')),
      const PopupMenuItem(
        value: 'markPreviousRead',
        child: Text('Mark previous as read'),
      ),
      PopupMenuItem(
        value: allBookmarked ? 'unbookmark' : 'bookmark',
        child: Text(allBookmarked ? 'Remove bookmark' : 'Bookmark'),
      ),
      if (canDownload &&
          chapters.any((chapter) => chapter['isDownloaded'] != true))
        const PopupMenuItem(
          value: 'download',
          child: Text('Download to server'),
        ),
      if (canDownload &&
          offline &&
          chapters.any((chapter) => chapter['isOnDevice'] != true))
        const PopupMenuItem(value: 'keepOffline', child: Text('Keep offline')),
      if (offline && onDevice)
        const PopupMenuItem(
          value: 'removeOffline',
          child: Text('Remove from device'),
        ),
      if (hasDownloaded)
        const PopupMenuItem(value: 'delete', child: Text('Delete from server')),
    ];
  }

  Future<void> _act(String action, List<_Payload> chapters) async {
    if (action == 'select') {
      _toggle(chapters.single['id'] as int);
      return;
    }
    final mangaId = widget.data['mangaId'];
    final targets = switch (action) {
      'delete' => chapters.where((item) => item['isDownloaded'] == true),
      'removeOffline' => chapters.where((item) => item['isOnDevice'] == true),
      'download' => chapters.where((item) => item['isDownloaded'] != true),
      'keepOffline' => chapters.where((item) => item['isOnDevice'] != true),
      'markPreviousRead' => [chapters.last],
      _ => chapters,
    };
    final ids = targets.map((item) => item['id']).whereType<int>().toList();
    if (ids.isEmpty) return;
    if (action == 'delete') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Delete from server?'),
          content: Text(
            'Remove ${ids.length} downloaded chapter(s) from the server?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true || widget.data['mangaId'] != mangaId) {
        return;
      }
    }
    _send('onDetailsChapterAction', {
      'mangaId': mangaId,
      'action': action,
      'chapterIds': ids,
    });
    setState(_selection.clear);
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final mangaId = data['mangaId'];
    final chapters = _rows(
      data['chapters'],
    ).where((chapter) => chapter['id'] is int).toList();
    final selected = chapters
        .where((item) => _selection.contains(item['id']))
        .toList();
    return Column(
      children: [
        ListTile(
          title: Text(_label(data['mangaTitle'])),
          subtitle: data['totalCount'] is int
              ? Text(
                  "${data['totalCount']} chapters • ${data['unreadCount'] ?? 0} unread",
                )
              : null,
          trailing: data['resumeChapterId'] is int
              ? TextButton(
                  onPressed: () =>
                      _openChapter(mangaId, data['resumeChapterId']),
                  child: _CompanionActionLabel(
                    label: data['resumeLabel'] as String? ?? 'Resume',
                    prompt: data['showGamepadPrompts'] == true ? 'X' : null,
                  ),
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
        if (selected.isNotEmpty) ...[
          ListTile(
            title: Text('${selected.length} selected'),
            leading: IconButton(
              tooltip: 'Clear selection',
              onPressed: () => setState(_selection.clear),
              icon: const Icon(Icons.close),
            ),
            trailing: PopupMenuButton<String>(
              tooltip: 'Selected chapter actions',
              itemBuilder: (_) => _actions(selected),
              onSelected: (action) => _act(action, selected),
            ),
          ),
          Wrap(
            spacing: 4,
            children: [
              TextButton(
                onPressed: () => setState(() {
                  _selection.addAll(chapters.map((item) => item['id'] as int));
                }),
                child: const Text('Select all'),
              ),
              TextButton(
                onPressed: () => setState(() {
                  _selection
                    ..clear()
                    ..addAll(
                      chapters
                          .where((item) => item['isRead'] != true)
                          .map((item) => item['id'] as int),
                    );
                }),
                child: const Text('Select unread'),
              ),
              if (selected.length > 1)
                TextButton(
                  onPressed: () => setState(() {
                    final start = chapters.indexOf(selected.first);
                    final end = chapters.indexOf(selected.last);
                    _selection.addAll(
                      chapters
                          .getRange(start, end + 1)
                          .map((item) => item['id'] as int),
                    );
                  }),
                  child: const Text('Select range'),
                ),
              TextButton(
                onPressed: () => setState(() {
                  for (final item in chapters) {
                    final id = item['id'] as int;
                    if (!_selection.remove(id)) _selection.add(id);
                  }
                }),
                child: const Text('Invert selection'),
              ),
            ],
          ),
        ],
        if (chapters.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('No chapters match the current filter.'),
          ),
        Expanded(
          child: ListView.builder(
            itemCount: chapters.length,
            itemBuilder: (context, index) {
              final chapter = chapters[index];
              final id = chapter['id'] as int;
              final isRead = chapter['isRead'] == true;
              final page = _number(chapter['lastPageRead']).toInt();
              final count = _number(chapter['pageCount']).toInt();
              return ListTile(
                selected:
                    chapter['isCurrent'] == true || _selection.contains(id),
                leading: selected.isNotEmpty
                    ? Checkbox(
                        value: _selection.contains(id),
                        onChanged: (_) => _toggle(id),
                      )
                    : Icon(
                        isRead
                            ? Icons.check_circle_outline
                            : Icons.circle_outlined,
                      ),
                title: Text(_label(chapter['name'])),
                subtitle: Text(
                  [
                    _label(chapter['scanlator']),
                    _label(chapter['releaseDate']),
                    if (chapter['isBookmarked'] == true) 'Bookmarked',
                    if (chapter['isDownloaded'] == true) 'Downloaded',
                    if (chapter['isOnDevice'] == true) 'On device',
                    if (!isRead && page > 0 && count > 0) '$page / $count',
                  ].where((label) => label.isNotEmpty).join(' · '),
                ),
                onTap: selected.isEmpty
                    ? () => _openChapter(mangaId, id)
                    : () => _toggle(id),
                onLongPress: () => _toggle(id),
                trailing: PopupMenuButton<String>(
                  tooltip: 'Chapter actions',
                  onSelected: (action) => _act(action, [chapter]),
                  itemBuilder: (_) => _actions([chapter], single: true),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
