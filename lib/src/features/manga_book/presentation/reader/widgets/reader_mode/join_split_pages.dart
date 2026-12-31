import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:hooks_riverpod/legacy.dart';
import 'package:image/image.dart' as img;

import '../../../../../../global_providers/global_providers.dart';
import '../../../../../../widgets/server_image.dart';
import 'paged_spread_mapping.dart';

String joinKey(int id) => 'reader.joinSplitPages.$id';

final joinSplitPagesProvider = StateProvider.autoDispose.family<bool, int>(
  (ref, id) =>
      ref.watch(sharedPreferencesProvider).getBool(joinKey(id)) ?? false,
);

typedef JoinKey = ({int chapterId, int raw});

SpreadMapping joinMapping(
  SpreadMapping mapping,
  int chapterId,
  Map<JoinKey, String> files,
) {
  if (files.isEmpty) return mapping;
  final entries = <SpreadEntry>[];
  for (var i = 0; i < mapping.length; i++) {
    final entry = mapping.entries[i];
    final path = files[(chapterId: chapterId, raw: entry.primaryRaw)];
    if (path != null && i + 1 < mapping.length) {
      entries.add(SpreadEntry(entry.first, mapping.entries[++i].first, path));
    } else {
      entries.add(entry);
    }
  }
  return SpreadMapping(entries);
}

bool fitsSplitPage(int width, int height, int nextWidth, int nextHeight) =>
    width == nextWidth &&
    width > 0 &&
    height >= width &&
    nextHeight > 0 &&
    nextHeight < width * 0.75 &&
    (height + nextHeight) / width >= 1.25 &&
    (height + nextHeight) / width <= 1.85 &&
    width * (height + nextHeight) <= 16000000;

String? joinPageFiles((String, String, String) paths) {
  if (File(paths.$3).existsSync()) return paths.$3;
  final topBytes = File(paths.$1).readAsBytesSync();
  final topInfo = img.findDecoderForData(topBytes)?.startDecode(topBytes);
  if (topInfo == null || topInfo.height < topInfo.width) return null;
  final bottomBytes = File(paths.$2).readAsBytesSync();
  final bottomInfo = img
      .findDecoderForData(bottomBytes)
      ?.startDecode(bottomBytes);
  if (bottomInfo == null ||
      !fitsSplitPage(
        topInfo.width,
        topInfo.height,
        bottomInfo.width,
        bottomInfo.height,
      )) {
    return null;
  }
  final top = img.decodeImage(topBytes);
  final bottom = img.decodeImage(bottomBytes);
  if (top == null || bottom == null) return null;
  final page = img.Image(width: top.width, height: top.height + bottom.height);
  img.compositeImage(page, top);
  img.compositeImage(page, bottom, dstY: top.height);
  final staging = File(
    '${paths.$3}.${DateTime.now().microsecondsSinceEpoch}.tmp',
  );
  staging.writeAsBytesSync(img.encodePng(page, level: 1));
  staging.renameSync(paths.$3);
  return paths.$3;
}

/// Only inspect nearby pairs. Temporary composites belong to this reader session.
Map<JoinKey, String> useJoinedPages(
  WidgetRef ref,
  bool enabled,
  int chapterId,
  int raw,
  List<String> pages,
) {
  final files = useState<Map<JoinKey, String>>(const {});
  final checked = useMemoized(() => <JoinKey>{}, [enabled]);
  useEffect(() {
    files.value = const {};
    return null;
  }, [enabled]);
  final directory = useMemoized(
    () => enabled && !kIsWeb
        ? Directory.systemTemp.createTemp('reader-join-')
        : null,
    [enabled],
  );
  useEffect(() {
    if (directory == null) return null;
    return () {
      unawaited(
        directory.then((dir) async {
          try {
            await dir.delete(recursive: true);
          } on FileSystemException {
            // The OS may have purged temporary files already.
          }
        }, onError: (Object _) {}),
      );
    };
  }, [directory]);
  useEffect(() {
    if (directory == null) return null;
    var cancelled = false;
    Future<void> check() async {
      for (final i in [raw, raw - 1, raw + 1, raw + 2]) {
        if (cancelled || !ref.context.mounted) return;
        final key = (chapterId: chapterId, raw: i);
        if (i < 0 || i + 1 >= pages.length || checked.contains(key)) continue;
        try {
          final top = await serverPageFilePath(ref, pages[i]);
          if (cancelled || !ref.context.mounted || top.isEmpty) return;
          final bottom = await serverPageFilePath(ref, pages[i + 1]);
          if (cancelled || bottom.isEmpty) return;
          final dir = await directory;
          final path = await compute(joinPageFiles, (
            top,
            bottom,
            '${dir.path}/${chapterId}_$i.png',
          ));
          if (cancelled) return;
          checked.add(key);
          if (path != null) {
            files.value = {...files.value, key: path};
            if (i == raw) return;
          }
        } catch (_) {
          // A missing file or unsupported codec leaves both original pages readable.
        }
      }
    }

    unawaited(check());
    return () => cancelled = true;
  }, [directory, chapterId, raw, pages.length]);
  return directory == null ? const {} : files.value;
}
