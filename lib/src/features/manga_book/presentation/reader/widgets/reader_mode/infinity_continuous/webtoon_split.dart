// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../../../../../../../widgets/server_image.dart';
import '../../../crop/border_crop.dart';
import '../../../guided/dual_screen_controller.dart';
import '../../../guided/panel_detector_isolate.dart';

typedef _SplitPage = ({String path, ContentRect? crop});

void useWebtoonSplit({
  required BuildContext context,
  required WidgetRef ref,
  required bool enabled,
  required ItemPositionsListener positions,
  required ScrollOffsetController scrollController,
  required bool cropBorders,
  required int backgroundColor,
  required String? Function(int index) pageAt,
  required double? Function(String url) measuredExtent,
  required VoidCallback onDragStart,
}) {
  final service = DualScreenService.instance;
  final supported =
      enabled && !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  final displayed = useListenable(service.activePresentation).value;
  final readPage = useRef(pageAt)..value = pageAt;
  final readExtent = useRef(measuredExtent)..value = measuredExtent;
  final startDrag = useRef(onDragStart)..value = onDragStart;

  useEffect(() {
    if (!supported) return null;
    service.enterReaderMode(webtoonSplit: true);
    unawaited(service.activate());
    Drag? drag;
    final callbacks = DualScreenCallbacks(
      onWebtoonGesture: (phase, value) {
        if (phase == 'start') {
          drag?.cancel();
          ScrollPosition position;
          try {
            position = scrollController.position;
          } catch (_) {
            return;
          }
          if (!position.hasContentDimensions) return;
          startDrag.value();
          drag = position.drag(DragStartDetails(), () => drag = null);
        } else if (phase == 'update') {
          drag?.update(
            DragUpdateDetails(
              delta: Offset(0, value),
              primaryDelta: value,
              globalPosition: Offset.zero,
            ),
          );
        } else if (phase == 'end') {
          drag?.end(
            DragEndDetails(
              velocity: Velocity(pixelsPerSecond: Offset(0, value)),
              primaryVelocity: value,
            ),
          );
        } else if (phase == 'cancel') {
          drag?.cancel();
        }
      },
    );
    service.attachCallbacks(callbacks);
    return () {
      drag?.cancel();
      service.detachCallbacks(callbacks);
      service.exitReaderMode(webtoonSplit: true);
    };
  }, [supported, scrollController]);

  useEffect(
    () {
      if (!supported || !displayed) return null;
      final files = <String, _SplitPage?>{};
      final pending = <String>{};
      var wanted = <String>{};
      var disposed = false;
      var scheduled = false;
      double? lastFraction;
      List<_SplitPage> lastPages = [];

      void publish() {
        if (disposed || !context.mounted) return;
        final items = positions.itemPositions.value.toList()
          ..sort((a, b) => a.index.compareTo(b.index));
        if (items.isEmpty) return;
        ScrollPosition position;
        try {
          position = scrollController.position;
        } catch (_) {
          return;
        }
        if (!position.hasViewportDimension) return;
        final height = position.viewportDimension;
        if (height <= 0) return;

        var index = items.last.index + 1;
        var fraction = 0.0;
        for (final item in items) {
          final url = readPage.value(item.index);
          if (url == null || item.itemTrailingEdge <= 1) continue;
          final itemHeight =
              (item.itemTrailingEdge - item.itemLeadingEdge) * height;
          final extent = readExtent.value(url) ?? itemHeight;
          final hidden = (1 - item.itemLeadingEdge) * height;
          if (extent <= 0 || hidden >= extent) continue;
          index = item.index;
          fraction = (hidden / extent).clamp(0.0, 1.0);
          break;
        }

        // Keep several upcoming images warm across the seam, including chapter changes.
        final urls = <String>[
          for (var i = index; i < index + 8; i++) ?readPage.value(i),
        ];
        wanted = urls.toSet();
        files.removeWhere((url, _) => !wanted.contains(url));
        for (final url in urls) {
          if (files.containsKey(url) || !pending.add(url)) continue;
          unawaited(() async {
            _SplitPage? page;
            try {
              final path = await serverPageFilePath(ref, url);
              final crop = cropBorders
                  ? await detectCropRectFromFile(path)
                  : null;
              if (path.isNotEmpty) page = (path: path, crop: crop);
            } catch (_) {
              // The primary reader still owns image errors and retries.
            } finally {
              pending.remove(url);
            }
            if (disposed || !wanted.contains(url)) return;
            files[url] = page;
            publish();
          }());
        }

        final pages = <_SplitPage>[];
        for (final url in urls) {
          final page = files[url];
          if (page == null) break;
          pages.add(page);
        }
        if (fraction == lastFraction && listEquals(pages, lastPages)) return;
        lastFraction = fraction;
        lastPages = pages;
        unawaited(
          service.updateWebtoonSplit(
            fraction: fraction,
            pages: pages,
            backgroundColor: backgroundColor,
          ),
        );
      }

      void schedulePublish() {
        if (scheduled || disposed) return;
        scheduled = true;
        // Item positions are reported during layout. Send only the final sample.
        scheduleMicrotask(() {
          scheduled = false;
          publish();
        });
      }

      positions.itemPositions.addListener(schedulePublish);
      WidgetsBinding.instance.addPostFrameCallback((_) => schedulePublish());
      return () {
        disposed = true;
        positions.itemPositions.removeListener(schedulePublish);
      };
    },
    [
      supported,
      displayed,
      positions,
      scrollController,
      cropBorders,
      backgroundColor,
    ],
  );
}
