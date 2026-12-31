// Copyright (c) 2026 Contributors to the Suwayomi project
// SPDX-License-Identifier: MPL-2.0

part of 'linux_companion.dart';

class _PageSize extends StatefulWidget {
  const _PageSize({super.key, required this.path, required this.builder});
  final String path;
  final Widget Function(Size size) builder;

  @override
  State<_PageSize> createState() => _PageSizeState();
}

class _PageSizeState extends State<_PageSize> {
  late Future<Size> _size = tallPageIntrinsicSize(widget.path).then((info) => info?.size ?? Size.zero);

  @override
  void didUpdateWidget(covariant _PageSize oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) {
      _size = tallPageIntrinsicSize(widget.path).then((info) => info?.size ?? Size.zero);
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
                    cropBorders: false,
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

class _PagedOverview extends StatefulWidget {
  const _PagedOverview({
    required this.data,
    required this.accent,
    required this.dimmed,
    required this.blackout,
    required this.onDisplayChanged,
  });
  final _Payload data;
  final Color accent;
  final bool dimmed;
  final bool blackout;
  final void Function({required bool dimmed, required bool blackout})
  onDisplayChanged;

  @override
  State<_PagedOverview> createState() => _PagedOverviewState();
}

class _PagedOverviewState extends State<_PagedOverview> {
  double _drag = 0;
  String? _feedback;
  Timer? _feedbackTimer;

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    super.dispose();
  }

  void _cycleDisplay() {
    final message = switch ((widget.blackout, widget.dimmed)) {
      (true, _) => 'Bottom screen: Bright',
      (false, true) => 'Screen off • Tap anywhere to wake',
      (false, false) => 'Bottom screen: Dim • Tap moon again to turn off',
    };
    widget.onDisplayChanged(
      dimmed: !widget.blackout,
      blackout: !widget.blackout && widget.dimmed,
    );
    setState(() => _feedback = message);
    _feedbackTimer?.cancel();
    _feedbackTimer = Timer(const Duration(milliseconds: 1800), () {
      setState(() => _feedback = null);
    });
  }

  void _navigate(bool next) =>
      _send('onNavigate', {'direction': next ? 'next' : 'previous'});

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final path = _label(data['imagePath']);
    final guided = data['guidedEnabled'] == true;
    final panels = guided
        ? _rows(data['panels']).map(_readRect).toList()
        : <Rect>[];
    final selected = _number(data['panelIndex']).toInt();
    final active = panels.isEmpty ? 0 : selected.clamp(0, panels.length - 1);
    final crop = data['cropRect'];
    final count = _number(data['pageCount']).toInt();
    final source = _label(data['panelSource']);

    return LayoutBuilder(
      builder: (context, constraints) {
        final midpoint = constraints.maxWidth / 2;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (event) {
            if (widget.blackout) {
              _cycleDisplay();
            } else {
              _navigate(event.localPosition.dx >= midpoint);
            }
          },
          onHorizontalDragStart: widget.blackout ? null : (_) => _drag = 0,
          onHorizontalDragUpdate: widget.blackout
              ? null
              : (event) => _drag += event.delta.dx,
          onHorizontalDragEnd: widget.blackout
              ? null
              : (_) {
                  if (_drag.abs() > 18) _navigate(_drag < 0);
                },
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (widget.blackout)
                const ColoredBox(color: OnImage.shadow)
              else ...[
                if (path.isNotEmpty)
                  _PageSize(
                    path: path,
                    builder: (size) {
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
                      final rects = [
                        for (final panel in panels)
                          Rect.fromLTRB(
                            panel.left * width,
                            panel.top * height,
                            panel.right * width,
                            panel.bottom * height,
                          ),
                      ];
                      return Center(
                        child: SizedBox(
                          width: width,
                          height: height,
                          child: GestureDetector(
                            onTapUp: (event) {
                              final point = event.localPosition;
                              var target = -1;
                              var smallestArea = double.infinity;
                              if (rects.length > 1) {
                                for (var i = 0; i < rects.length; i++) {
                                  final rect = rects[i];
                                  final area = rect.width * rect.height;
                                  if (rect.contains(point) &&
                                      area < smallestArea) {
                                    smallestArea = area;
                                    target = i;
                                  }
                                }
                              }
                              if (target >= 0 && target != selected) {
                                _send('onPanelTapped', {'panelIndex': target});
                              } else {
                                _navigate(point.dx >= width / 2);
                              }
                            },
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                _ReaderImage(
                                  path: path,
                                  bounds: bounds,
                                  sourceSize: size,
                                  scale: scale,
                                ),
                                if (rects.isNotEmpty)
                                  CustomPaint(
                                    painter: _PanelOverlay(
                                      rects,
                                      active,
                                      widget.accent,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                const Positioned(top: 8, right: 8, child: _ReaderStatus()),
                if (widget.dimmed)
                  const IgnorePointer(
                    child: ColoredBox(color: PanelColors.labelSurface),
                  ),
                if (count > 0)
                  Positioned(
                    bottom: 10,
                    left: 8,
                    right: 8,
                    child: Center(
                      child: _ReaderPill(
                        child: Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 6,
                          children: [
                            Text(
                              '${_number(data['pageIndex']).toInt() + 1} / $count',
                            ),
                            if (panels.isNotEmpty) ...[
                              Text('• Panel ${active + 1} / ${panels.length}'),
                              if (source.isNotEmpty) Text(source),
                            ],
                            TextButton(
                              onPressed: () => _send('onToggleGuided'),
                              child: Text(guided ? 'Guided ON' : 'Guided OFF'),
                            ),
                            IconButton(
                              tooltip: widget.dimmed
                                  ? 'Black out bottom screen'
                                  : 'Dim bottom screen',
                              onPressed: _cycleDisplay,
                              icon: Icon(
                                Icons.dark_mode,
                                color: widget.dimmed ? PanelColors.dimmed : null,
                                size: 18,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
              if (_feedback case final message?)
                Positioned(
                  bottom: 66,
                  left: 8,
                  right: 8,
                  child: IgnorePointer(
                    child: Center(child: _ReaderPill(child: Text(message))),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _PanelOverlay extends CustomPainter {
  const _PanelOverlay(this.rects, this.active, this.accent);
  final List<Rect> rects;
  final int active;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final selected = rects[active];
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRect(selected),
      Paint()..color = PanelColors.panelShade,
    );
    final border = Paint()..style = PaintingStyle.stroke;
    for (var i = 0; i < rects.length; i++) {
      final rect = rects[i];
      final outline = RRect.fromRectAndRadius(rect, const Radius.circular(4));
      if (i == active) {
        canvas.drawRRect(
          outline,
          border
            ..color = accent.withValues(alpha: .37)
            ..strokeWidth = 5,
        );
      }
      canvas.drawRRect(
        outline,
        border
          ..color = i == active ? accent : accent.withValues(alpha: .43)
          ..strokeWidth = i == active ? 2.5 : 1.5,
      );
      if (rects.length > 1 && rect.width >= 18 && rect.height >= 18) {
        final position = Offset(rect.right - 12, rect.top + 12);
        canvas.drawCircle(
          position,
          9,
          Paint()..color = i == active ? accent : PanelColors.inactive,
        );
        final number = TextPainter(
          text: TextSpan(
            text: '${i + 1}',
            style: const TextStyle(
              color: OnImage.text,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        number.paint(
          canvas,
          position - Offset(number.width, number.height) / 2,
        );
        number.dispose();
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PanelOverlay oldDelegate) =>
      oldDelegate.active != active ||
      oldDelegate.accent != accent ||
      oldDelegate.rects != rects;
}

class _ReaderPill extends StatelessWidget {
  const _ReaderPill({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: PanelColors.statusSurface,
      borderRadius: BorderRadius.circular(24),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: DefaultTextStyle.merge(
        style: const TextStyle(color: OnImage.text, fontSize: 12),
        child: child,
      ),
    ),
  );
}

class _ReaderStatus extends StatefulWidget {
  const _ReaderStatus();

  @override
  State<_ReaderStatus> createState() => _ReaderStatusState();
}

class _ReaderStatusState extends State<_ReaderStatus> {
  Timer? _timer;
  int? _level;
  bool _charging = false;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _refresh());
  }

  Future<void> _refresh() async {
    int? level;
    var charging = false;
    try {
      final battery = Battery();
      final reported = await battery.batteryLevel;
      if (reported >= 0 && reported <= 100) level = reported;
      final state = await battery.batteryState;
      charging = state == BatteryState.charging || state == BatteryState.full;
    } catch (_) {
      // Some desktops do not provide battery information.
    }
    if (!mounted) return;
    setState(() {
      _level = level;
      _charging = charging;
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final now = TimeOfDay.now().format(context);
    return IgnorePointer(
      child: _ReaderPill(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 5,
          children: [
            Text(now),
            if (_level case final level?) ...[
              Text('• $level%'),
              Icon(
                _charging ? Icons.battery_charging_full : Icons.battery_full,
                size: 14,
                color: OnImage.text,
              ),
            ],
          ],
        ),
      ),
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
