// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import '../crop/border_crop.dart';

/// Normalized bounding rectangle ([0.0, 1.0]) of a detected panel on a page.
class PanelRect {
  const PanelRect({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  static const PanelRect full = PanelRect(
    left: 0.0,
    top: 0.0,
    right: 1.0,
    bottom: 1.0,
  );

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => (right - left).clamp(0.0, 1.0);
  double get height => (bottom - top).clamp(0.0, 1.0);
  double get centerX => (left + right) * 0.5;
  double get centerY => (top + bottom) * 0.5;
  double get area => width * height;

  bool get isFullPage =>
      left <= 0.03 && top <= 0.03 && right >= 0.97 && bottom >= 0.97;

  bool containsNormalized(double x, double y) =>
      x >= left && x <= right && y >= top && y <= bottom;

  Map<String, double> toMap() => {
    'left': left,
    'top': top,
    'right': right,
    'bottom': bottom,
  };

  @override
  bool operator ==(Object other) =>
      other is PanelRect &&
      (other.left - left).abs() < 1e-4 &&
      (other.top - top).abs() < 1e-4 &&
      (other.right - right).abs() < 1e-4 &&
      (other.bottom - bottom).abs() < 1e-4;

  @override
  int get hashCode => Object.hash(
    (left * 1000).round(),
    (top * 1000).round(),
    (right * 1000).round(),
    (bottom * 1000).round(),
  );

  @override
  String toString() =>
      'PanelRect(${left.toStringAsFixed(3)}, ${top.toStringAsFixed(3)}, '
      '${right.toStringAsFixed(3)}, ${bottom.toStringAsFixed(3)})';
}

const int _kMaxGridDimension = 600;
const int _kDefaultColorThreshold = 28;
const double _kStrictGutterMaxInk = 0.025;
const double _kRelaxedGutterMaxInk = 0.075;
const double _kMinPanelWidthFraction = 0.13;
const double _kMinPanelHeightFraction = 0.085;
const double _kMinPanelAreaFraction = 0.03;
const double _kPanelPaddingFraction = 0.012;

/// Detects manga panels in [rgba] (width × height × 4) and orders them in
/// reading order: Top-to-Bottom across tiers, and Right-to-Left (when
/// [rightToLeft] is true) or Left-to-Right (when [rightToLeft] is false)
/// within each tier.
///
/// When [cropBorders] is true, the returned [PanelRect] coordinates are
/// normalized to the border-cropped content rectangle so they align with
/// `ServerImage(cropBorders: true)`.
List<PanelRect> detectMangaPanels(
  Uint8List rgba,
  int width,
  int height, {
  bool rightToLeft = true,
  bool cropBorders = false,
  int threshold = _kDefaultColorThreshold,
}) {
  if (width <= 0 || height <= 0 || rgba.length < width * height * 4) {
    return const [PanelRect.full];
  }

  final contentRect = findContentRect(rgba, width, height, threshold: 20);
  final baseLeft = cropBorders && contentRect != null ? contentRect.left : 0;
  final baseTop = cropBorders && contentRect != null ? contentRect.top : 0;
  final baseWidth = cropBorders && contentRect != null
      ? contentRect.width
      : width;
  final baseHeight = cropBorders && contentRect != null
      ? contentRect.height
      : height;

  if (baseWidth < 32 || baseHeight < 32) {
    return const [PanelRect.full];
  }

  final bg = _estimateGutterColor(
    rgba,
    width,
    height,
    baseLeft,
    baseTop,
    baseWidth,
    baseHeight,
  );

  final scale = math.min(
    1.0,
    _kMaxGridDimension / math.max(baseWidth, baseHeight),
  );
  final gridW = math.max(32, (baseWidth * scale).round());
  final gridH = math.max(32, (baseHeight * scale).round());

  // Build a binary ink mask on the analysis grid (1 = non-gutter ink, 0 = gutter).
  // Use majority/center-weighted cell sampling so narrow 8-10px white gutters
  // on high-res pages are not erased by max-pooling across cell boundaries.
  final grid = Uint8List(gridW * gridH);
  for (var gy = 0; gy < gridH; gy++) {
    final srcY0 = baseTop + (gy * baseHeight) ~/ gridH;
    final srcY1 = math.min(
      baseTop + baseHeight,
      math.max(srcY0 + 1, baseTop + ((gy + 1) * baseHeight) ~/ gridH),
    );
    final midY = (srcY0 + srcY1) >> 1;
    for (var gx = 0; gx < gridW; gx++) {
      final srcX0 = baseLeft + (gx * baseWidth) ~/ gridW;
      final srcX1 = math.min(
        baseLeft + baseWidth,
        math.max(srcX0 + 1, baseLeft + ((gx + 1) * baseWidth) ~/ gridW),
      );
      final midX = (srcX0 + srcX1) >> 1;
      final midIdx = (midY * width + midX) * 4;
      final midInk =
          (rgba[midIdx] - bg.r).abs() > threshold ||
          (rgba[midIdx + 1] - bg.g).abs() > threshold ||
          (rgba[midIdx + 2] - bg.b).abs() > threshold;
      if (midInk) {
        grid[gy * gridW + gx] = 1;
        continue;
      }
      var inkHits = 0;
      var totalSamples = 0;
      final cellW = srcX1 - srcX0;
      final cellH = srcY1 - srcY0;
      final stepY = cellH <= 4 ? 1 : 2;
      final stepX = cellW <= 4 ? 1 : 2;
      for (var sy = srcY0; sy < srcY1; sy += stepY) {
        for (var sx = srcX0; sx < srcX1; sx += stepX) {
          totalSamples++;
          final i = (sy * width + sx) * 4;
          if ((rgba[i] - bg.r).abs() > threshold ||
              (rgba[i + 1] - bg.g).abs() > threshold ||
              (rgba[i + 2] - bg.b).abs() > threshold) {
            inkHits++;
          }
        }
      }
      if (totalSamples > 0 && inkHits * 2 >= totalSamples) {
        grid[gy * gridW + gx] = 1;
      }
    }
  }

  final minPanelW = math.max(6, (gridW * _kMinPanelWidthFraction).round());
  final minPanelH = math.max(6, (gridH * _kMinPanelHeightFraction).round());
  final maxGutterH = math.max(10, (gridH * 0.045).round());
  final maxGutterW = math.max(10, (gridW * 0.055).round());

  final root = _trimGridBox(
    grid,
    gridW,
    gridH,
    _GridBox(0, 0, gridW, gridH),
  );
  if (root == null || root.width < minPanelW || root.height < minPanelH) {
    return const [PanelRect.full];
  }

  final rawBoxes = <_GridBox>[];
  _recursiveSplit(
    grid: grid,
    gridW: gridW,
    gridH: gridH,
    box: root,
    minPanelW: minPanelW,
    minPanelH: minPanelH,
    maxGutterW: maxGutterW,
    maxGutterH: maxGutterH,
    rightToLeft: rightToLeft,
    out: rawBoxes,
    depth: 0,
  );

  final totalGridArea = (gridW * gridH).toDouble();
  final padX = _kPanelPaddingFraction;
  final padY = _kPanelPaddingFraction;

  final panels = <PanelRect>[];
  for (final b in rawBoxes) {
    final trimmed = _trimGridBox(grid, gridW, gridH, b) ?? b;
    if ((trimmed.width * trimmed.height) / totalGridArea <
        _kMinPanelAreaFraction) {
      continue;
    }
    if (trimmed.width < minPanelW * 0.75 || trimmed.height < minPanelH * 0.75) {
      continue;
    }
    final left = (trimmed.x0 / gridW - padX).clamp(0.0, 1.0);
    final top = (trimmed.y0 / gridH - padY).clamp(0.0, 1.0);
    final right = (trimmed.x1 / gridW + padX).clamp(0.0, 1.0);
    final bottom = (trimmed.y1 / gridH + padY).clamp(0.0, 1.0);
    if (right - left >= _kMinPanelWidthFraction * 0.75 &&
        bottom - top >= _kMinPanelHeightFraction * 0.75) {
      panels.add(
        PanelRect(left: left, top: top, right: right, bottom: bottom),
      );
    }
  }

  if (panels.isEmpty) {
    return const [PanelRect.full];
  }
  return panels;
}

class _GridBox {
  const _GridBox(this.x0, this.y0, this.x1, this.y1);
  final int x0;
  final int y0;
  final int x1;
  final int y1;

  int get width => x1 - x0;
  int get height => y1 - y0;
}

({int r, int g, int b}) _estimateGutterColor(
  Uint8List rgba,
  int width,
  int height,
  int baseLeft,
  int baseTop,
  int baseWidth,
  int baseHeight,
) {
  // Sample perimeter pixels of the page; manga gutters almost always match the outer page paper (white or black).
  var whiteCount = 0;
  var blackCount = 0;
  var sumR = 0;
  var sumG = 0;
  var sumB = 0;
  var total = 0;

  void samplePixel(int x, int y) {
    final cx = x.clamp(0, width - 1);
    final cy = y.clamp(0, height - 1);
    final i = (cy * width + cx) * 4;
    final r = rgba[i];
    final g = rgba[i + 1];
    final b = rgba[i + 2];
    final lum = (r * 77 + g * 150 + b * 29) >> 8;
    if (lum >= 210) whiteCount++;
    if (lum <= 45) blackCount++;
    sumR += r;
    sumG += g;
    sumB += b;
    total++;
  }

  final stepX = math.max(1, baseWidth ~/ 32);
  final stepY = math.max(1, baseHeight ~/ 32);
  for (var x = baseLeft; x < baseLeft + baseWidth; x += stepX) {
    samplePixel(x, baseTop);
    samplePixel(x, baseTop + baseHeight - 1);
  }
  for (var y = baseTop; y < baseTop + baseHeight; y += stepY) {
    samplePixel(baseLeft, y);
    samplePixel(baseLeft + baseWidth - 1, y);
  }

  if (total == 0) return (r: 255, g: 255, b: 255);
  if (whiteCount >= total * 0.35) return (r: 255, g: 255, b: 255);
  if (blackCount >= total * 0.45) return (r: 0, g: 0, b: 0);
  // Default to white if the page is full-bleed art with standard white interior gutters.
  final avgLum =
      ((sumR ~/ total) * 77 + (sumG ~/ total) * 150 + (sumB ~/ total) * 29) >>
      8;
  return avgLum < 60
      ? (r: 0, g: 0, b: 0)
      : (r: 255, g: 255, b: 255);
}

_GridBox? _trimGridBox(Uint8List grid, int gridW, int gridH, _GridBox box) {
  var x0 = box.x0;
  var y0 = box.y0;
  var x1 = box.x1;
  var y1 = box.y1;

  bool rowIsEmpty(int y) {
    var ink = 0;
    final maxAllowed = math.max(1, ((x1 - x0) * 0.015).floor());
    for (var x = x0; x < x1; x++) {
      if (grid[y * gridW + x] != 0 && ++ink > maxAllowed) return false;
    }
    return true;
  }

  bool colIsEmpty(int x) {
    var ink = 0;
    final maxAllowed = math.max(1, ((y1 - y0) * 0.015).floor());
    for (var y = y0; y < y1; y++) {
      if (grid[y * gridW + x] != 0 && ++ink > maxAllowed) return false;
    }
    return true;
  }

  while (y0 < y1 && rowIsEmpty(y0)) {
    y0++;
  }
  while (y1 > y0 && rowIsEmpty(y1 - 1)) {
    y1--;
  }
  while (x0 < x1 && colIsEmpty(x0)) {
    x0++;
  }
  while (x1 > x0 && colIsEmpty(x1 - 1)) {
    x1--;
  }

  if (x1 <= x0 || y1 <= y0) return null;
  return _GridBox(x0, y0, x1, y1);
}

void _recursiveSplit({
  required Uint8List grid,
  required int gridW,
  required int gridH,
  required _GridBox box,
  required int minPanelW,
  required int minPanelH,
  required int maxGutterW,
  required int maxGutterH,
  required bool rightToLeft,
  required List<_GridBox> out,
  required int depth,
}) {
  final trimmed = _trimGridBox(grid, gridW, gridH, box);
  if (trimmed == null) return;
  if (depth >= 8 ||
      (trimmed.width < minPanelW * 2 && trimmed.height < minPanelH * 2)) {
    out.add(trimmed);
    return;
  }

  void recurseAll(Iterable<_GridBox> children) {
    for (final sub in children) {
      _recursiveSplit(
        grid: grid,
        gridW: gridW,
        gridH: gridH,
        box: sub,
        minPanelW: minPanelW,
        minPanelH: minPanelH,
        maxGutterW: maxGutterW,
        maxGutterH: maxGutterH,
        rightToLeft: rightToLeft,
        out: out,
        depth: depth + 1,
      );
    }
  }

  void recurseMasked(Iterable<({Uint8List grid, _GridBox box})> children) {
    for (final child in children) {
      _recursiveSplit(
        grid: child.grid,
        gridW: gridW,
        gridH: gridH,
        box: child.box,
        minPanelW: minPanelW,
        minPanelH: minPanelH,
        maxGutterW: maxGutterW,
        maxGutterH: maxGutterH,
        rightToLeft: rightToLeft,
        out: out,
        depth: depth + 1,
      );
    }
  }

  // 1. Try strict horizontal gutter cuts first (tier rows top-to-bottom).
  final strictH = _findHorizontalSplits(
    grid: grid,
    gridW: gridW,
    box: trimmed,
    minPanelH: minPanelH,
    maxInkFraction: _kStrictGutterMaxInk,
  );
  if (strictH.length > 1) {
    recurseAll(strictH);
    return;
  }

  // 2. Try strict vertical gutter cuts (columns ordered right-to-left or left-to-right).
  final strictV = _findVerticalSplits(
    grid: grid,
    gridW: gridW,
    box: trimmed,
    minPanelW: minPanelW,
    maxInkFraction: _kStrictGutterMaxInk,
  );
  if (strictV.length > 1) {
    recurseAll(rightToLeft ? strictV.reversed : strictV);
    return;
  }

  // 3. Try relaxed valley horizontal cuts.
  final relaxedH = _findHorizontalSplits(
    grid: grid,
    gridW: gridW,
    box: trimmed,
    minPanelH: minPanelH,
    maxInkFraction: _kRelaxedGutterMaxInk,
    requireSurroundingDensity: true,
  );
  if (relaxedH.length > 1) {
    recurseAll(relaxedH);
    return;
  }

  // 4. Try border-framed horizontal gutter cuts where speech bubbles or character art bridge part of the gutter.
  final bridgedH = _findBridgedHorizontalSplits(
    grid: grid,
    gridW: gridW,
    box: trimmed,
    minPanelW: minPanelW,
    minPanelH: minPanelH,
    maxGutterW: maxGutterW,
    maxGutterH: maxGutterH,
  );
  if (bridgedH.length > 1) {
    recurseAll(bridgedH);
    return;
  }

  // 5. Try relaxed valley vertical cuts.
  final relaxedV = _findVerticalSplits(
    grid: grid,
    gridW: gridW,
    box: trimmed,
    minPanelW: minPanelW,
    maxInkFraction: _kRelaxedGutterMaxInk,
    requireSurroundingDensity: true,
  );
  if (relaxedV.length > 1) {
    recurseAll(rightToLeft ? relaxedV.reversed : relaxedV);
    return;
  }

  // 6. Try border-framed vertical gutter cuts where a speech bubble bridges part of a vertical separator.
  final bridgedV = _findBridgedVerticalSplits(
    grid: grid,
    gridW: gridW,
    box: trimmed,
    minPanelW: minPanelW,
    minPanelH: minPanelH,
    maxGutterW: maxGutterW,
  );
  if (bridgedV.length > 1) {
    recurseAll(rightToLeft ? bridgedV.reversed : bridgedV);
    return;
  }

  // 7. Try slanted (diagonal) horizontal gutter cuts, masking each child grid along the diagonal.
  final slantedH = _findSlantedHorizontalSplit(
    grid: grid,
    gridW: gridW,
    box: trimmed,
    minPanelW: minPanelW,
    minPanelH: minPanelH,
    maxGutterH: maxGutterH,
  );
  if (slantedH != null) {
    recurseMasked(slantedH);
    return;
  }

  // 8. Try slanted (diagonal) vertical gutter cuts, masking each child grid along the diagonal.
  final slantedV = _findSlantedVerticalSplit(
    grid: grid,
    gridW: gridW,
    box: trimmed,
    minPanelW: minPanelW,
    minPanelH: minPanelH,
    maxGutterW: maxGutterW,
  );
  if (slantedV != null) {
    recurseMasked(rightToLeft ? slantedV.reversed : slantedV);
    return;
  }

  // 8.5. Try flush (zero-gutter) vertical panel border cuts:
  // (a) T-junction where stacked panels on one side end sharply against a
  // straight vertical border on an adjacent tall panel;
  // (b) L-corner where a framed panel on one side abuts a borderless/open-edged
  // panel on the other with zero white gutter.
  final flushV =
      _findFlushVerticalBorderSplit(
        grid: grid,
        gridW: gridW,
        box: trimmed,
        minPanelW: minPanelW,
        minPanelH: minPanelH,
        maxGutterH: maxGutterH,
      ) ??
      _findFlushFramedVerticalSplit(
        grid: grid,
        gridW: gridW,
        box: trimmed,
        minPanelW: minPanelW,
        minPanelH: minPanelH,
      );
  if (flushV != null) {
    recurseAll(rightToLeft ? flushV.reversed : flushV);
    return;
  }

  // 9. Check if this leaf panel contains a smaller cut-in / inset panel overlaid on its left or right side.
  final withInsets = _findInsetSubPanels(
    grid: grid,
    gridW: gridW,
    gridH: gridH,
    box: trimmed,
    minPanelW: minPanelW,
    minPanelH: minPanelH,
    rightToLeft: rightToLeft,
  );
  out.addAll(withInsets);
}

List<_GridBox> _findHorizontalSplits({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int minPanelH,
  required double maxInkFraction,
  bool requireSurroundingDensity = false,
}) {
  if (box.height < minPanelH * 2 + 2) return [box];
  final width = box.width;
  final rowInk = List<double>.filled(box.height, 1.0);
  for (var y = box.y0; y < box.y1; y++) {
    var count = 0;
    final rowOffset = y * gridW;
    for (var x = box.x0; x < box.x1; x++) {
      count += grid[rowOffset + x];
    }
    rowInk[y - box.y0] = count / width;
  }

  final cuts = <({int start, int end})>[];
  var inGutter = false;
  var gutterStart = 0;
  for (var i = minPanelH; i <= box.height - minPanelH; i++) {
    final isGutter = i < box.height - minPanelH && rowInk[i] <= maxInkFraction;
    if (isGutter && !inGutter) {
      inGutter = true;
      gutterStart = i;
    } else if (!isGutter && inGutter) {
      inGutter = false;
      cuts.add((start: gutterStart, end: i));
    }
  }

  if (cuts.isEmpty) return [box];

  final segments = <_GridBox>[];
  var curY0 = box.y0;
  for (final cut in cuts) {
    final segY1 = box.y0 + cut.start;
    final nextY0 = box.y0 + cut.end;
    if (segY1 - curY0 < minPanelH || box.y1 - nextY0 < minPanelH) {
      continue;
    }
    if (!_hasHorizontalPanelBorderNearCut(
      grid: grid,
      gridW: gridW,
      box: box,
      cutY0: segY1,
      cutY1: nextY0,
    )) {
      continue;
    }
    if (_isHorizontallyEnclosedBySideBorders(
      grid: grid,
      gridW: gridW,
      box: box,
      cutY0: segY1,
      cutY1: nextY0,
      blockIfEitherEdgeClosed: true,
    )) {
      continue;
    }
    if (requireSurroundingDensity) {
      final aboveDensity = _averageSlice(
        rowInk,
        math.max(0, cut.start - minPanelH),
        cut.start,
      );
      final belowDensity = _averageSlice(
        rowInk,
        cut.end,
        math.min(box.height, cut.end + minPanelH),
      );
      if (aboveDensity < 0.16 || belowDensity < 0.16) {
        continue;
      }
    }
    segments.add(_GridBox(box.x0, curY0, box.x1, segY1));
    curY0 = nextY0;
  }
  if (segments.isEmpty) return [box];
  segments.add(_GridBox(box.x0, curY0, box.x1, box.y1));
  return segments;
}

List<_GridBox> _findVerticalSplits({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int minPanelW,
  required double maxInkFraction,
  bool requireSurroundingDensity = false,
}) {
  if (box.width < minPanelW * 2 + 2) return [box];
  final height = box.height;
  final colInk = List<double>.filled(box.width, 1.0);
  for (var x = box.x0; x < box.x1; x++) {
    var count = 0;
    for (var y = box.y0; y < box.y1; y++) {
      count += grid[y * gridW + x];
    }
    colInk[x - box.x0] = count / height;
  }

  final cuts = <({int start, int end})>[];
  var inGutter = false;
  var gutterStart = 0;
  for (var i = minPanelW; i <= box.width - minPanelW; i++) {
    final isGutter = i < box.width - minPanelW && colInk[i] <= maxInkFraction;
    if (isGutter && !inGutter) {
      inGutter = true;
      gutterStart = i;
    } else if (!isGutter && inGutter) {
      inGutter = false;
      cuts.add((start: gutterStart, end: i));
    }
  }

  if (cuts.isEmpty) return [box];

  final segments = <_GridBox>[];
  var curX0 = box.x0;
  for (final cut in cuts) {
    final segX1 = box.x0 + cut.start;
    final nextX0 = box.x0 + cut.end;
    if (segX1 - curX0 < minPanelW || box.x1 - nextX0 < minPanelW) {
      continue;
    }
    if (!_hasVerticalPanelBorderNearCut(
      grid: grid,
      gridW: gridW,
      box: box,
      cutX0: segX1,
      cutX1: nextX0,
    )) {
      continue;
    }
    if (_isVerticalCutBlockedByHorizontalBorder(
      grid: grid,
      gridW: gridW,
      box: box,
      cutX0: segX1,
      cutX1: nextX0,
      blockIfEitherEdgeClosed: true,
    )) {
      continue;
    }
    if (requireSurroundingDensity) {
      final leftDensity = _averageSlice(
        colInk,
        math.max(0, cut.start - minPanelW),
        cut.start,
      );
      final rightDensity = _averageSlice(
        colInk,
        cut.end,
        math.min(box.width, cut.end + minPanelW),
      );
      if (leftDensity < 0.16 || rightDensity < 0.16) {
        continue;
      }
    }
    segments.add(_GridBox(curX0, box.y0, segX1, box.y1));
    curX0 = nextX0;
  }
  if (segments.isEmpty) return [box];
  segments.add(_GridBox(curX0, box.y0, box.x1, box.y1));
  return segments;
}

/// Verifies that a horizontal white gap `[cutY0, cutY1)` is adjacent to a
/// straight horizontal panel border line immediately above `cutY0` or
/// immediately below `cutY1` (preventing false splits across open white sky
/// beneath a floating speech bubble or caption).
bool _hasHorizontalPanelBorderNearCut({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int cutY0,
  required int cutY1,
  bool requireBothSides = false,
}) {
  final w = box.width;
  if (w < 12) return false;

  bool hasHorizontalLineAt(int yStart, int yEnd) {
    final y0 = yStart.clamp(box.y0, box.y1 - 1);
    final y1 = yEnd.clamp(y0 + 1, box.y1);
    for (var y = y0; y < y1; y++) {
      final r0 = y * gridW;
      final r1 = math.min(box.y1 - 1, y + 1) * gridW;
      var inkCols = 0;
      var maxRun = 0;
      var curRun = 0;
      var gapAllowance = 0;
      for (var x = box.x0; x < box.x1; x++) {
        final hasInk = grid[r0 + x] != 0 || grid[r1 + x] != 0;
        if (hasInk) {
          inkCols++;
          curRun++;
          gapAllowance = 1;
          if (curRun > maxRun) maxRun = curRun;
        } else if (gapAllowance > 0) {
          gapAllowance = 0;
        } else {
          curRun = 0;
        }
      }
      if (inkCols >= w * 0.42 && maxRun >= w * 0.28) {
        return true;
      }
    }
    return false;
  }

  final hasTop = hasHorizontalLineAt(cutY0 - 4, cutY0);
  final hasBot = hasHorizontalLineAt(cutY1, cutY1 + 4);
  return requireBothSides ? (hasTop && hasBot) : (hasTop || hasBot);
}

/// Verifies that a vertical white gap `[cutX0, cutX1)` is adjacent to a
/// straight vertical panel border line immediately to the left of `cutX0` or
/// immediately to the right of `cutX1`.
bool _hasVerticalPanelBorderNearCut({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int cutX0,
  required int cutX1,
  bool requireBothSides = false,
}) {
  final h = box.height;
  if (h < 12) return false;

  bool hasVerticalLineAt(int xStart, int xEnd) {
    final x0 = xStart.clamp(box.x0, box.x1 - 1);
    final x1 = xEnd.clamp(x0 + 1, box.x1);
    for (var x = x0; x < x1; x++) {
      final nx = math.min(box.x1 - 1, x + 1);
      var inkRows = 0;
      var maxRun = 0;
      var curRun = 0;
      var gapAllowance = 0;
      for (var y = box.y0; y < box.y1; y++) {
        final rowOffset = y * gridW;
        final hasInk = grid[rowOffset + x] != 0 || grid[rowOffset + nx] != 0;
        if (hasInk) {
          inkRows++;
          curRun++;
          gapAllowance = 1;
          if (curRun > maxRun) maxRun = curRun;
        } else if (gapAllowance > 0) {
          gapAllowance = 0;
        } else {
          curRun = 0;
        }
      }
      if (inkRows >= h * 0.45 && maxRun >= h * 0.30) {
        return true;
      }
    }
    return false;
  }

  final hasLeft = hasVerticalLineAt(cutX0 - 4, cutX0);
  final hasRight = hasVerticalLineAt(cutX1, cutX1 + 4);
  return requireBothSides ? (hasLeft && hasRight) : (hasLeft || hasRight);
}

/// Returns true if a candidate horizontal cut `[cutY0, cutY1)` is crossed by a
/// vertical panel border at the left and/or right edge of [box].
///
/// For unbridged horizontal cuts ([blockIfEitherEdgeClosed] = true), a real
/// horizontal gutter must be open at both the left and right of the page/column;
/// if either vertical border runs continuously across `[cutY0, cutY1)`, the
/// white space is open background (e.g., sky beneath a speech bubble) inside a
/// single panel.
bool _isHorizontallyEnclosedBySideBorders({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int cutY0,
  required int cutY1,
  required bool blockIfEitherEdgeClosed,
}) {
  final gapH = cutY1 - cutY0;
  if (gapH <= 0) return true;
  final edgeW = math.max(4, (box.width * 0.04).round());
  final leftEnd = math.min(box.x1, box.x0 + edgeW);
  final rightStart = math.max(box.x0, box.x1 - edgeW);
  var leftBlocked = 0;
  var rightBlocked = 0;
  for (var y = cutY0; y < cutY1; y++) {
    final rowOffset = y * gridW;
    for (var x = box.x0; x < leftEnd; x++) {
      if (grid[rowOffset + x] != 0) {
        leftBlocked++;
        break;
      }
    }
    for (var x = rightStart; x < box.x1; x++) {
      if (grid[rowOffset + x] != 0) {
        rightBlocked++;
        break;
      }
    }
  }
  final isLeftClosed = leftBlocked * 2 > gapH;
  final isRightClosed = rightBlocked * 2 > gapH;
  return blockIfEitherEdgeClosed
      ? (isLeftClosed || isRightClosed)
      : (isLeftClosed && isRightClosed);
}

/// Returns true if a candidate vertical cut `[cutX0, cutX1)` is crossed by a
/// horizontal panel border at the top and/or bottom edge of [box].
///
/// For unbridged vertical cuts ([blockIfEitherEdgeClosed] = true), a real
/// vertical gutter must be open at both the top and bottom of the tier; if
/// either horizontal border runs continuously across `[cutX0, cutX1)`, the
/// white space is background inside a single panel.
bool _isVerticalCutBlockedByHorizontalBorder({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int cutX0,
  required int cutX1,
  required bool blockIfEitherEdgeClosed,
}) {
  final gapW = cutX1 - cutX0;
  if (gapW <= 0) return true;
  final edgeH = math.max(4, (box.height * 0.045).round());
  final topEnd = math.min(box.y1, box.y0 + edgeH);
  final botStart = math.max(box.y0, box.y1 - edgeH);
  var topBlocked = 0;
  var botBlocked = 0;
  for (var x = cutX0; x < cutX1; x++) {
    for (var y = box.y0; y < topEnd; y++) {
      if (grid[y * gridW + x] != 0) {
        topBlocked++;
        break;
      }
    }
    for (var y = botStart; y < box.y1; y++) {
      if (grid[y * gridW + x] != 0) {
        botBlocked++;
        break;
      }
    }
  }
  final isTopClosed = topBlocked * 2 > gapW;
  final isBotClosed = botBlocked * 2 > gapW;
  return blockIfEitherEdgeClosed
      ? (isTopClosed || isBotClosed)
      : (isTopClosed && isBotClosed);
}

typedef _FramedHorizontalBand = ({
  int topY,
  int botY,
  double score,
  Uint8List framedMask,
});

/// Finds merged horizontal gutter bands `[topY, botY)` bounded immediately
/// above and below by collinear horizontal panel frame lines.
List<_FramedHorizontalBand> _findFramedHorizontalGutterBands({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int minPanelH,
  required int maxGutterH,
  double minFramedRatio = 0.24,
  double minRunRatio = 0.145,
}) {
  if (box.height < minPanelH * 2 + 4 || box.width < 16) return const [];
  final w = box.width;
  final upEdges = Int32List(w);
  final downEdges = Int32List(w);
  final minZeroRatio = math.min(0.25, minFramedRatio);
  final minValidRatio = math.min(0.22, minFramedRatio * 0.9);

  final candidates = <_FramedHorizontalBand>[];

  for (var y = box.y0 + minPanelH; y < box.y1 - minPanelH; y++) {
    final rowOffset = y * gridW;
    var zeroCols = 0;
    for (var x = box.x0; x < box.x1; x++) {
      if (grid[rowOffset + x] == 0) zeroCols++;
    }
    if (zeroCols < w * minZeroRatio) continue;

    final topCounts = <int, int>{};
    final botCounts = <int, int>{};
    var validCols = 0;

    final minUpY = math.max(box.y0, y - maxGutterH);
    final maxDownY = math.min(box.y1 - 1, y + maxGutterH);

    for (var i = 0; i < w; i++) {
      final x = box.x0 + i;
      if (grid[rowOffset + x] != 0) {
        upEdges[i] = -1;
        downEdges[i] = -1;
        continue;
      }
      var upY = -1;
      for (var ry = y - 1; ry >= minUpY; ry--) {
        if (grid[ry * gridW + x] != 0) {
          upY = ry;
          break;
        }
      }
      var downY = -1;
      for (var ry = y + 1; ry <= maxDownY; ry++) {
        if (grid[ry * gridW + x] != 0) {
          downY = ry;
          break;
        }
      }
      if (upY >= 0 && downY >= 0 && (downY - upY - 1) <= maxGutterH) {
        upEdges[i] = upY;
        downEdges[i] = downY;
        topCounts[upY] = (topCounts[upY] ?? 0) + 1;
        botCounts[downY] = (botCounts[downY] ?? 0) + 1;
        validCols++;
      } else {
        upEdges[i] = -1;
        downEdges[i] = -1;
      }
    }

    if (validCols < w * minValidRatio ||
        topCounts.isEmpty ||
        botCounts.isEmpty) {
      continue;
    }

    int bestTop = -1;
    int bestTopHits = 0;
    for (final k in topCounts.keys) {
      final hits =
          (topCounts[k - 1] ?? 0) +
          (topCounts[k] ?? 0) * 2 +
          (topCounts[k + 1] ?? 0);
      if (hits > bestTopHits) {
        bestTopHits = hits;
        bestTop = k;
      }
    }

    int bestBot = -1;
    int bestBotHits = 0;
    for (final k in botCounts.keys) {
      final hits =
          (botCounts[k - 1] ?? 0) +
          (botCounts[k] ?? 0) * 2 +
          (botCounts[k + 1] ?? 0);
      if (hits > bestBotHits) {
        bestBotHits = hits;
        bestBot = k;
      }
    }

    final gapH = bestBot - bestTop - 1;
    if (gapH < 1 || gapH > maxGutterH) continue;
    if (bestTop + 1 - box.y0 < minPanelH || box.y1 - bestBot < minPanelH) {
      continue;
    }
    if (_isHorizontallyEnclosedBySideBorders(
      grid: grid,
      gridW: gridW,
      box: box,
      cutY0: bestTop + 1,
      cutY1: bestBot,
      blockIfEitherEdgeClosed: false,
    )) {
      continue;
    }

    var framedCols = 0;
    var maxFramedRun = 0;
    var curRun = 0;
    var gapAllowance = 0;
    final framedMask = Uint8List(w);

    for (var i = 0; i < w; i++) {
      final u = upEdges[i];
      final d = downEdges[i];
      final isFramed =
          u >= 0 &&
          d >= 0 &&
          (u - bestTop).abs() <= 1 &&
          (d - bestBot).abs() <= 1;
      if (isFramed) {
        framedMask[i] = 1;
        framedCols++;
        curRun++;
        gapAllowance = 1;
        if (curRun > maxFramedRun) maxFramedRun = curRun;
      } else if (gapAllowance > 0 && grid[rowOffset + box.x0 + i] == 0) {
        gapAllowance = 0;
      } else {
        curRun = 0;
        gapAllowance = 0;
      }
    }

    final framedRatio = framedCols / w;
    final runRatio = maxFramedRun / w;
    if ((framedRatio >= minFramedRatio && runRatio >= minRunRatio) ||
        (framedRatio >= 0.35 && runRatio >= 0.10)) {
      candidates.add((
        topY: bestTop + 1,
        botY: bestBot,
        score: framedRatio + runRatio * 0.5,
        framedMask: framedMask,
      ));
    }
  }

  if (candidates.isEmpty) return const [];

  // Merge overlapping candidate gutter bands, keeping the highest-scoring band in each cluster.
  final merged = <_FramedHorizontalBand>[];
  for (final c in candidates) {
    if (merged.isEmpty) {
      merged.add(c);
      continue;
    }
    final prev = merged.last;
    if (c.topY <= prev.botY + 4) {
      if (c.score > prev.score) {
        merged[merged.length - 1] = c;
      }
    } else {
      merged.add(c);
    }
  }
  return merged;
}

/// Detects horizontal gutters that are partially bridged by speech bubbles or
/// character pop-outs by locating horizontal bands `[topBorder + 1, botBorder)`
/// where a large share of columns are pure gutter background bounded immediately
/// above and below by collinear horizontal panel frame lines.
List<_GridBox> _findBridgedHorizontalSplits({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int minPanelW,
  required int minPanelH,
  required int maxGutterW,
  required int maxGutterH,
}) {
  final merged = _findFramedHorizontalGutterBands(
    grid: grid,
    gridW: gridW,
    box: box,
    minPanelH: minPanelH,
    maxGutterH: maxGutterH,
  );
  if (merged.isEmpty) return [box];

  final segments = <_GridBox>[];
  var curY0 = box.y0;
  for (var idx = 0; idx < merged.length; idx++) {
    final cut = merged[idx];
    final segY1 = cut.topY;
    final nextY0 = cut.botY;
    if (segY1 - curY0 < minPanelH || box.y1 - nextY0 < minPanelH) {
      continue;
    }
    final nextLimitY =
        (idx + 1 < merged.length) ? merged[idx + 1].topY : box.y1;
    if (_isHorizontalCutCrossedByVerticalGutter(
      grid: grid,
      gridW: gridW,
      box: box,
      cutY0: segY1,
      cutY1: nextY0,
      framedMask: cut.framedMask,
      minPanelW: minPanelW,
      minPanelH: minPanelH,
      maxGutterW: maxGutterW,
      tierY0: curY0,
      tierY1: nextLimitY,
    )) {
      continue;
    }
    segments.add(_GridBox(box.x0, curY0, box.x1, segY1));
    curY0 = nextY0;
  }
  if (segments.isEmpty) return [box];
  segments.add(_GridBox(box.x0, curY0, box.x1, box.y1));
  return segments;
}

bool _isHorizontalCutCrossedByVerticalGutter({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int cutY0,
  required int cutY1,
  required Uint8List framedMask,
  required int minPanelW,
  required int minPanelH,
  required int maxGutterW,
  required int tierY0,
  required int tierY1,
}) {
  if (box.width < minPanelW * 2 + 4) return false;
  final w = box.width;
  final spanH = math.max(minPanelH, (minPanelH * 1.35).round());
  final winY0 = math.max(box.y0, cutY0 - spanH);
  final winY1 = math.min(box.y1, cutY1 + spanH);
  if (winY1 - winY0 < minPanelH * 2) return false;
  final winBox = _GridBox(box.x0, winY0, box.x1, winY1);

  // Returns true when the horizontal gutter is framed on only one side of a
  // crossing vertical divider at [cutX] (i.e. a T-junction between a tall
  // panel on one side and stacked panels on the other, regardless of whether
  // the vertical divider sits left or right of box.width / 2).
  bool isOneSidedAt(int cutX) {
    final leftSideW = cutX - box.x0;
    final rightSideW = box.x1 - cutX;
    if (leftSideW < minPanelW || rightSideW < minPanelW) return false;
    var leftFramed = 0;
    var leftMaxRun = 0;
    var leftCurRun = 0;
    var leftGap = 0;
    var rightFramed = 0;
    var rightMaxRun = 0;
    var rightCurRun = 0;
    var rightGap = 0;
    for (var i = 0; i < w; i++) {
      final gx = box.x0 + i;
      final isFramed = framedMask[i] != 0;
      if (gx < cutX - 2) {
        if (isFramed) {
          leftFramed++;
          leftCurRun++;
          leftGap = 1;
          if (leftCurRun > leftMaxRun) leftMaxRun = leftCurRun;
        } else if (leftGap > 0) {
          leftGap = 0;
        } else {
          leftCurRun = 0;
        }
      } else if (gx > cutX + 2) {
        if (isFramed) {
          rightFramed++;
          rightCurRun++;
          rightGap = 1;
          if (rightCurRun > rightMaxRun) rightMaxRun = rightCurRun;
        } else if (rightGap > 0) {
          rightGap = 0;
        } else {
          rightCurRun = 0;
        }
      }
    }
    final minLeft = math.min(w * 0.10, leftSideW * 0.45);
    final minRight = math.min(w * 0.10, rightSideW * 0.45);
    final minLeftRun = math.max(6.0, math.min(w * 0.045, leftSideW * 0.18));
    final minRightRun = math.max(6.0, math.min(w * 0.045, rightSideW * 0.18));
    return leftFramed < minLeft ||
        rightFramed < minRight ||
        leftMaxRun < minLeftRun ||
        rightMaxRun < minRightRun;
  }

  final strictV = _findVerticalSplits(
    grid: grid,
    gridW: gridW,
    box: winBox,
    minPanelW: minPanelW,
    maxInkFraction: _kStrictGutterMaxInk,
  );
  for (var i = 0; i + 1 < strictV.length; i++) {
    if (isOneSidedAt((strictV[i].x1 + strictV[i + 1].x0) >> 1)) {
      return true;
    }
  }

  final bridgedV = _findBridgedVerticalSplits(
    grid: grid,
    gridW: gridW,
    box: winBox,
    minPanelW: minPanelW,
    minPanelH: minPanelH,
    maxGutterW: maxGutterW,
  );
  for (var i = 0; i + 1 < bridgedV.length; i++) {
    if (isOneSidedAt((bridgedV[i].x1 + bridgedV[i + 1].x0) >> 1)) {
      return true;
    }
  }

  final slantedLine = _findSlantedVerticalSplitLine(
    grid: grid,
    gridW: gridW,
    box: winBox,
    minPanelW: minPanelW,
    minPanelH: minPanelH,
    maxGutterW: maxGutterW,
  );
  if (slantedLine != null) {
    final cutMidY = (cutY0 + cutY1) >> 1;
    final denom = math.max(1, winBox.height - 1);
    final cutX =
        slantedLine.xTop +
        ((slantedLine.xBot - slantedLine.xTop) * (cutMidY - winBox.y0) / denom)
            .round();
    if (isOneSidedAt(cutX)) {
      return true;
    }
  }

  final tierBox = _GridBox(box.x0, tierY0, box.x1, tierY1);
  if (_findFlushVerticalSeamForHorizontalCut(
        grid: grid,
        gridW: gridW,
        box: tierBox,
        cutY0: cutY0,
        cutY1: cutY1,
        framedMask: framedMask,
        minPanelW: minPanelW,
        minPanelH: minPanelH,
      ) !=
      null) {
    return true;
  }
  return false;
}

/// Checks whether a one-sided horizontal gutter `[cutY0, cutY1)` terminates
/// sharply against a flush (zero-gutter) straight vertical panel border `cutX`
/// separating stacked panels on one side from a taller panel on the other.
({int cutX, bool stackedOnLeft, double score})?
_findFlushVerticalSeamForHorizontalCut({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int cutY0,
  required int cutY1,
  required Uint8List framedMask,
  required int minPanelW,
  required int minPanelH,
}) {
  final w = box.width;
  final gapH = cutY1 - cutY0;
  if (w < minPanelW * 2 + 4 || gapH < 2) return null;

  final framedPrefix = Int32List(w + 1);
  for (var i = 0; i < w; i++) {
    framedPrefix[i + 1] = framedPrefix[i] + (framedMask[i] != 0 ? 1 : 0);
  }
  final totalFramed = framedPrefix[w];
  final edgeW = math.max(4, (w * 0.04).round());

  ({int cutX, bool stackedOnLeft, double score})? best;

  for (final stackedOnLeft in [true, false]) {
    // 1. Verify the outer edge on the stacked side is OPEN across [cutY0, cutY1).
    var outerBlocked = 0;
    final outerX0 = stackedOnLeft ? box.x0 : math.max(box.x0, box.x1 - edgeW);
    final outerX1 = stackedOnLeft ? math.min(box.x1, box.x0 + edgeW) : box.x1;
    for (var y = cutY0; y < cutY1; y++) {
      final rowOff = y * gridW;
      for (var x = outerX0; x < outerX1; x++) {
        if (grid[rowOff + x] != 0) {
          outerBlocked++;
          break;
        }
      }
    }
    if (outerBlocked * 2 > gapH) continue;

    // 2. Find the step-function boundary `seamI` where the one-sided framed
    // horizontal gutter ends cleanly.
    var seamI = -1;
    var bestAgreement = -1;
    for (var i = minPanelW; i <= w - minPanelW; i++) {
      final leftFramed = framedPrefix[i];
      final rightFramed = totalFramed - leftFramed;
      final stackedW = stackedOnLeft ? i : (w - i);
      final tallW = stackedOnLeft ? (w - i) : i;
      final stackedFramed = stackedOnLeft ? leftFramed : rightFramed;
      final tallFramed = stackedOnLeft ? rightFramed : leftFramed;
      if (stackedFramed < stackedW * 0.72 || tallFramed > tallW * 0.10) {
        continue;
      }
      final agreement = stackedFramed + (tallW - tallFramed);
      if (agreement > bestAgreement) {
        bestAgreement = agreement;
        seamI = i;
      }
    }
    if (seamI < 0) continue;

    // Confirm the tall side has no significant contiguous framed horizontal run.
    final tallStartI = stackedOnLeft ? seamI : 0;
    final tallEndI = stackedOnLeft ? w : seamI;
    final tallW = tallEndI - tallStartI;
    var tallMaxRun = 0;
    var curRun = 0;
    var runGap = 0;
    for (var i = tallStartI; i < tallEndI; i++) {
      if (framedMask[i] != 0) {
        curRun++;
        runGap = 1;
        if (curRun > tallMaxRun) tallMaxRun = curRun;
      } else if (runGap > 0) {
        runGap = 0;
      } else {
        curRun = 0;
      }
    }
    if (tallMaxRun >= math.max(6, (tallW * 0.18).round())) continue;

    final seamX = box.x0 + seamI;

    // 3. Verify the tall side is genuinely bridged by ink across [cutY0, cutY1).
    final tallX0 = stackedOnLeft ? seamX : box.x0;
    final tallX1 = stackedOnLeft ? box.x1 : seamX;
    var tallGutterInk = 0;
    final tallGutterTotal = (tallX1 - tallX0) * gapH;
    for (var y = cutY0; y < cutY1; y++) {
      final rowOff = y * gridW;
      for (var x = tallX0; x < tallX1; x++) {
        if (grid[rowOff + x] != 0) tallGutterInk++;
      }
    }
    if (tallGutterTotal == 0 || tallGutterInk < tallGutterTotal * 0.15) {
      continue;
    }

    // 4. Trim outer top/bottom white margins on the stacked side so we measure
    // vertical border solidity across each stacked panel's true height.
    final stackX0 = stackedOnLeft ? box.x0 : seamX;
    final stackX1 = stackedOnLeft ? seamX : box.x1;
    final stackW = stackX1 - stackX0;
    final emptyRowThresh = math.max(1, (stackW * 0.015).floor());

    bool stackRowEmpty(int y) {
      var ink = 0;
      final rowOff = y * gridW;
      for (var x = stackX0; x < stackX1; x++) {
        if (grid[rowOff + x] != 0 && ++ink > emptyRowThresh) return false;
      }
      return true;
    }

    var upperY0 = box.y0;
    while (upperY0 < cutY0 && stackRowEmpty(upperY0)) {
      upperY0++;
    }
    var lowerY1 = box.y1;
    while (lowerY1 > cutY1 && stackRowEmpty(lowerY1 - 1)) {
      lowerY1--;
    }
    if (cutY0 - upperY0 < minPanelH || lowerY1 - cutY1 < minPanelH) {
      continue;
    }

    // 5. Search near `seamX` for the exact flush vertical panel border column.
    final minCandX = math.max(box.x0 + minPanelW, seamX - 3);
    final maxCandX = math.min(box.x1 - minPanelW, seamX + 4);

    for (var candX = minCandX; candX <= maxCandX; candX++) {
      // 5a. Clean white horizontal gutter reaching right up to `candX` on the stacked side.
      final whiteX0 = stackedOnLeft
          ? math.max(box.x0, candX - 4)
          : math.min(box.x1 - 1, candX + 1);
      final whiteX1 = stackedOnLeft
          ? candX
          : math.min(box.x1, candX + 5);
      if (whiteX1 <= whiteX0) continue;
      var gutterWhite = 0;
      var gutterTotal = 0;
      for (var y = cutY0; y < cutY1; y++) {
        final rowOff = y * gridW;
        for (var x = whiteX0; x < whiteX1; x++) {
          gutterTotal++;
          if (grid[rowOff + x] == 0) gutterWhite++;
        }
      }
      if (gutterTotal == 0 || gutterWhite < gutterTotal * 0.75) continue;

      // 5b. Tall-panel border/art seals the horizontal gutter right at `candX`.
      final sealX0 = stackedOnLeft
          ? candX
          : math.max(box.x0, candX - 2);
      final sealX1 = stackedOnLeft
          ? math.min(box.x1 - 1, candX + 2)
          : candX;
      var maxSealInk = 0;
      for (var sx = sealX0; sx <= sealX1; sx++) {
        var colHits = 0;
        for (var y = cutY0; y < cutY1; y++) {
          if (grid[y * gridW + sx] != 0) colHits++;
        }
        if (colHits > maxSealInk) maxSealInk = colHits;
      }
      if (maxSealInk < gapH * 0.60) continue;

      // 5c. Straight solid vertical border line at `candX` along at least one
      // full stacked panel half with interior contrast on the stacked side.
      double borderHalfScore(int y0, int y1) {
        final spanH = y1 - y0;
        if (spanH < minPanelH) return 0.0;
        var borderHits = 0;
        for (var y = y0; y < y1; y++) {
          if (grid[y * gridW + candX] != 0) borderHits++;
        }
        final cov = borderHits / spanH;
        if (cov < 0.85) return 0.0;

        final stripX0 = stackedOnLeft
            ? math.max(box.x0, candX - 7)
            : math.min(box.x1 - 1, candX + 3);
        final stripX1 = stackedOnLeft
            ? math.max(stripX0 + 1, candX - 2)
            : math.min(box.x1, candX + 8);
        final stripW = stripX1 - stripX0;
        if (stripW <= 0) return 0.0;

        var lightRows = 0;
        for (var y = y0; y < y1; y++) {
          final rowOff = y * gridW;
          var white = 0;
          for (var x = stripX0; x < stripX1; x++) {
            if (grid[rowOff + x] == 0) white++;
          }
          if (white * 2 >= stripW) lightRows++;
        }
        final contrast = lightRows / spanH;
        if (contrast < 0.35) return 0.0;
        return cov + contrast * 0.5;
      }

      final borderScore = math.max(
        borderHalfScore(upperY0, cutY0),
        borderHalfScore(cutY1, lowerY1),
      );
      if (borderScore <= 0.0) continue;

      // Prefer the sharpest vertical border line closest to the white gutter edge.
      final distPenalty = (candX - seamX).abs() * 0.02;
      final candidateScore =
          borderScore + (gutterWhite / gutterTotal) * 0.25 - distPenalty;
      if (best == null || candidateScore > best.score) {
        best = (
          cutX: candX,
          stackedOnLeft: stackedOnLeft,
          score: candidateScore,
        );
      }
    }
  }

  return best;
}

/// Splits [box] vertically along a flush (zero-gutter) straight panel border
/// when one side contains vertically stacked panels separated by a clean
/// horizontal gutter terminating sharply at the tall panel's vertical border.
///
/// Returns `[leftBox, rightBox]` ordered left-to-right, or null if not found.
List<_GridBox>? _findFlushVerticalBorderSplit({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int minPanelW,
  required int minPanelH,
  required int maxGutterH,
}) {
  if (box.width < minPanelW * 2 + 4 || box.height < minPanelH * 2 + 4) {
    return null;
  }
  final minFramedRatio = math.min(0.24, (minPanelW * 0.78) / box.width);
  final minRunRatio = math.min(0.145, (minPanelW * 0.65) / box.width);
  final bands = _findFramedHorizontalGutterBands(
    grid: grid,
    gridW: gridW,
    box: box,
    minPanelH: minPanelH,
    maxGutterH: maxGutterH,
    minFramedRatio: minFramedRatio,
    minRunRatio: minRunRatio,
  );
  if (bands.isEmpty) return null;

  ({int cutX, bool stackedOnLeft, double score})? best;
  for (final band in bands) {
    final seam = _findFlushVerticalSeamForHorizontalCut(
      grid: grid,
      gridW: gridW,
      box: box,
      cutY0: band.topY,
      cutY1: band.botY,
      framedMask: band.framedMask,
      minPanelW: minPanelW,
      minPanelH: minPanelH,
    );
    if (seam != null && (best == null || seam.score > best.score)) {
      best = seam;
    }
  }
  if (best == null) return null;

  final splitX = best.stackedOnLeft ? best.cutX : (best.cutX + 1);
  if (splitX - box.x0 < minPanelW || box.x1 - splitX < minPanelW) {
    return null;
  }
  return [
    _GridBox(box.x0, box.y0, splitX, box.y1),
    _GridBox(splitX, box.y0, box.x1, box.y1),
  ];
}

/// Splits [box] vertically along a flush (zero-gutter) straight vertical panel
/// border separating a framed panel on one side from a borderless/open-edged
/// adjacent panel on the other (an L-corner where a crisp horizontal top or
/// bottom border spans one side of the vertical divider and terminates at it).
///
/// Returns `[leftBox, rightBox]` ordered left-to-right, or null if not found.
List<_GridBox>? _findFlushFramedVerticalSplit({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int minPanelW,
  required int minPanelH,
}) {
  if (box.width < minPanelW * 2 + 4 || box.height < minPanelH) {
    return null;
  }
  final h = box.height;

  // 1. Find thin full-height interior vertical border clusters [x0, x1].
  final qualifyingCols = <({int x, double cov})>[];
  for (var x = box.x0 + minPanelW; x < box.x1 - minPanelW; x++) {
    var inkRows = 0;
    var maxRun = 0;
    var curRun = 0;
    var gapAllowance = 0;
    for (var y = box.y0; y < box.y1; y++) {
      if (grid[y * gridW + x] != 0) {
        inkRows++;
        curRun++;
        gapAllowance = 1;
        if (curRun > maxRun) maxRun = curRun;
      } else if (gapAllowance > 0) {
        gapAllowance = 0;
      } else {
        curRun = 0;
      }
    }
    final cov = inkRows / h;
    if (cov >= 0.92 && maxRun >= h * 0.85) {
      qualifyingCols.add((x: x, cov: cov));
    }
  }
  if (qualifyingCols.isEmpty) return null;

  final clusters = <({int x0, int x1, double cov})>[];
  for (final c in qualifyingCols) {
    if (clusters.isNotEmpty && c.x <= clusters.last.x1 + 1) {
      final prev = clusters.last;
      clusters[clusters.length - 1] = (
        x0: prev.x0,
        x1: c.x,
        cov: math.max(prev.cov, c.cov),
      );
    } else {
      clusters.add((x0: c.x, x1: c.x, cov: c.cov));
    }
  }

  ({int splitX, double score})? best;

  for (final cluster in clusters) {
    // Reject thick dark blocks or pillars; a shared panel border is thin (<= 5px).
    if (cluster.x1 - cluster.x0 + 1 > 5) continue;

    // 2. Verify thin-line white contrast immediately outside [x0, x1].
    var leftWhite = 0;
    var rightWhite = 0;
    for (var y = box.y0; y < box.y1; y++) {
      final rowOff = y * gridW;
      if ((cluster.x0 - 1 >= box.x0 && grid[rowOff + cluster.x0 - 1] == 0) ||
          (cluster.x0 - 2 >= box.x0 && grid[rowOff + cluster.x0 - 2] == 0)) {
        leftWhite++;
      }
      if ((cluster.x1 + 1 < box.x1 && grid[rowOff + cluster.x1 + 1] == 0) ||
          (cluster.x1 + 2 < box.x1 && grid[rowOff + cluster.x1 + 2] == 0)) {
        rightWhite++;
      }
    }
    final lw = leftWhite / h;
    final rw = rightWhite / h;
    if (math.max(lw, rw) < 0.60 || math.min(lw, rw) < 0.30) continue;

    for (final framedOnRight in [true, false]) {
      final framedX0 = framedOnRight ? cluster.x0 : box.x0;
      final framedX1 = framedOnRight ? box.x1 : (cluster.x1 + 1);
      final otherX0 = framedOnRight ? box.x0 : (cluster.x1 + 1);
      final otherX1 = framedOnRight ? cluster.x0 : box.x1;
      final framedW = framedX1 - framedX0;
      final otherW = otherX1 - otherX0;
      if (framedW < minPanelW || otherW < minPanelW) continue;

      // 3. Verify outer vertical frame (or full-bleed page edge) on the framed side.
      final bleedsOuterEdge = framedOnRight
          ? (framedX1 >= gridW - 2)
          : (framedX0 <= 2);
      var hasOuterVertBorder = bleedsOuterEdge;
      if (!hasOuterVertBorder) {
        final outerXStart = framedOnRight
            ? math.max(framedX0, framedX1 - 3)
            : framedX0;
        final outerXEnd = framedOnRight
            ? framedX1
            : math.min(framedX1, framedX0 + 3);
        var outerHits = 0;
        for (var y = box.y0; y < box.y1; y++) {
          final rowOff = y * gridW;
          for (var x = outerXStart; x < outerXEnd; x++) {
            if (grid[rowOff + x] != 0) {
              outerHits++;
              break;
            }
          }
        }
        hasOuterVertBorder = outerHits >= h * 0.85;
      }
      if (!hasOuterVertBorder) continue;

      // 4. Locate a crisp horizontal top or bottom panel border spanning the
      // framed side and terminating sharply at the vertical divider.
      for (final atTop in [true, false]) {
        final inwardDir = atTop ? 1 : -1;
        for (var offset = 0; offset <= 5; offset++) {
          final by = atTop ? (box.y0 + offset) : (box.y1 - 1 - offset);
          if (by < box.y0 || by >= box.y1) continue;
          final rowOff = by * gridW;

          // 4a. Framed side has a solid continuous horizontal border at `by`.
          var framedInk = 0;
          var framedMaxRun = 0;
          var curRun = 0;
          var gapAllowance = 0;
          for (var x = framedX0; x < framedX1; x++) {
            if (grid[rowOff + x] != 0) {
              framedInk++;
              curRun++;
              gapAllowance = 1;
              if (curRun > framedMaxRun) framedMaxRun = curRun;
            } else if (gapAllowance > 0) {
              gapAllowance = 0;
            } else {
              curRun = 0;
            }
          }
          if (framedInk < framedW * 0.88 || framedMaxRun < framedW * 0.82) {
            continue;
          }

          // 4b. Framed side is NOT solid black immediately inward from `by`.
          final inX0 = math.min(framedX1 - 1, framedX0 + 2);
          final inX1 = math.max(inX0 + 1, framedX1 - 2);
          final inW = inX1 - inX0;
          var hasLightInterior = false;
          for (var d = 2; d <= 5; d++) {
            final iy = by + inwardDir * d;
            if (iy < box.y0 || iy >= box.y1) continue;
            final iOff = iy * gridW;
            var ink = 0;
            for (var x = inX0; x < inX1; x++) {
              ink += grid[iOff + x];
            }
            if (ink <= inW * 0.55) {
              hasLightInterior = true;
              break;
            }
          }
          if (!hasLightInterior) continue;

          // 4c. Adjacent side has NO matching horizontal border in [by - 2, by + 2].
          var otherHasBorder = false;
          var otherInkAtBy = 0.0;
          for (var dy = -2; dy <= 2; dy++) {
            final ry = by + dy;
            if (ry < box.y0 || ry >= box.y1) continue;
            final rOff = ry * gridW;
            var oInk = 0;
            var oMaxRun = 0;
            var oCurRun = 0;
            var oGap = 0;
            for (var x = otherX0; x < otherX1; x++) {
              if (grid[rOff + x] != 0) {
                oInk++;
                oCurRun++;
                oGap = 1;
                if (oCurRun > oMaxRun) oMaxRun = oCurRun;
              } else if (oGap > 0) {
                oGap = 0;
              } else {
                oCurRun = 0;
              }
            }
            final oFrac = oInk / otherW;
            if (dy == 0) otherInkAtBy = oFrac;
            if (oFrac >= 0.50 || oMaxRun >= otherW * 0.35) {
              otherHasBorder = true;
              break;
            }
          }
          if (otherHasBorder) continue;

          // 4d. The thin horizontal border at `by` must terminate at the
          // vertical divider rather than continuing cleanly across it (rejects
          // interior vertical lines like window mullions inside a framed panel).
          final cornerSpan = math.min(16, otherW);
          var continuingBorderCols = 0;
          final iy2 = by + inwardDir * 2;
          final iy3 = by + inwardDir * 3;
          for (var d = 1; d <= cornerSpan; d++) {
            final cx = framedOnRight ? (cluster.x0 - d) : (cluster.x1 + d);
            if (cx < box.x0 || cx >= box.x1) break;
            if (grid[rowOff + cx] == 0) continue;
            final whiteInward =
                (iy2 >= box.y0 && iy2 < box.y1 && grid[iy2 * gridW + cx] == 0) ||
                (iy3 >= box.y0 && iy3 < box.y1 && grid[iy3 * gridW + cx] == 0);
            if (whiteInward) continuingBorderCols++;
          }
          if (continuingBorderCols >= (cornerSpan * 0.60).round()) continue;

          // 5. Verify both resulting panels contain real artwork/content.
          var framedTotalInk = 0;
          var otherTotalInk = 0;
          for (var y = box.y0; y < box.y1; y++) {
            final yOff = y * gridW;
            for (var x = framedX0; x < framedX1; x++) {
              framedTotalInk += grid[yOff + x];
            }
            for (var x = otherX0; x < otherX1; x++) {
              otherTotalInk += grid[yOff + x];
            }
          }
          if (framedTotalInk < framedW * h * 0.04 ||
              otherTotalInk < otherW * h * 0.04) {
            continue;
          }

          final splitX = framedOnRight ? cluster.x0 : (cluster.x1 + 1);
          final score =
              cluster.cov +
              (lw + rw) * 0.5 +
              (framedInk / framedW) -
              otherInkAtBy;
          if (best == null || score > best.score) {
            best = (splitX: splitX, score: score);
          }
          break;
        }
      }
    }
  }

  if (best == null) return null;
  return [
    _GridBox(box.x0, box.y0, best.splitX, box.y1),
    _GridBox(best.splitX, box.y0, box.x1, box.y1),
  ];
}

/// Detects vertical gutters inside a tier that are partially bridged by a
/// speech bubble or character pop-out, using collinear left/right panel borders.
List<_GridBox> _findBridgedVerticalSplits({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int minPanelW,
  required int minPanelH,
  required int maxGutterW,
}) {
  if (box.width < minPanelW * 2 + 4 || box.height < 16) return [box];
  final h = box.height;
  final leftEdges = Int32List(h);
  final rightEdges = Int32List(h);

  final candidates =
      <
        ({
          int leftX,
          int rightX,
          int bestRunStartI,
          int bestRunEndI,
          Uint8List framedMask,
          double score,
        })
      >[];

  for (var x = box.x0 + minPanelW; x < box.x1 - minPanelW; x++) {
    var zeroRows = 0;
    for (var y = box.y0; y < box.y1; y++) {
      if (grid[y * gridW + x] == 0) zeroRows++;
    }
    if (zeroRows < h * 0.42) continue;

    final leftCounts = <int, int>{};
    final rightCounts = <int, int>{};
    var validRows = 0;

    final minLeftX = math.max(box.x0, x - maxGutterW);
    final maxRightX = math.min(box.x1 - 1, x + maxGutterW);

    for (var i = 0; i < h; i++) {
      final y = box.y0 + i;
      final rowOffset = y * gridW;
      if (grid[rowOffset + x] != 0) {
        leftEdges[i] = -1;
        rightEdges[i] = -1;
        continue;
      }
      var leftX = -1;
      for (var rx = x - 1; rx >= minLeftX; rx--) {
        if (grid[rowOffset + rx] != 0) {
          leftX = rx;
          break;
        }
      }
      var rightX = -1;
      for (var rx = x + 1; rx <= maxRightX; rx++) {
        if (grid[rowOffset + rx] != 0) {
          rightX = rx;
          break;
        }
      }
      if (leftX >= 0 && rightX >= 0 && (rightX - leftX - 1) <= maxGutterW) {
        leftEdges[i] = leftX;
        rightEdges[i] = rightX;
        leftCounts[leftX] = (leftCounts[leftX] ?? 0) + 1;
        rightCounts[rightX] = (rightCounts[rightX] ?? 0) + 1;
        validRows++;
      } else {
        leftEdges[i] = -1;
        rightEdges[i] = -1;
      }
    }

    if (validRows < h * 0.36 || leftCounts.isEmpty || rightCounts.isEmpty) {
      continue;
    }

    int bestLeft = -1;
    int bestLeftHits = 0;
    for (final k in leftCounts.keys) {
      final hits =
          (leftCounts[k - 1] ?? 0) +
          (leftCounts[k] ?? 0) * 2 +
          (leftCounts[k + 1] ?? 0);
      if (hits > bestLeftHits) {
        bestLeftHits = hits;
        bestLeft = k;
      }
    }

    int bestRight = -1;
    int bestRightHits = 0;
    for (final k in rightCounts.keys) {
      final hits =
          (rightCounts[k - 1] ?? 0) +
          (rightCounts[k] ?? 0) * 2 +
          (rightCounts[k + 1] ?? 0);
      if (hits > bestRightHits) {
        bestRightHits = hits;
        bestRight = k;
      }
    }

    final gapW = bestRight - bestLeft - 1;
    if (gapW < 2 || gapW > maxGutterW) continue;
    if (bestLeft + 1 - box.x0 < minPanelW || box.x1 - bestRight < minPanelW) {
      continue;
    }
    if (_isVerticalCutBlockedByHorizontalBorder(
      grid: grid,
      gridW: gridW,
      box: box,
      cutX0: bestLeft + 1,
      cutX1: bestRight,
      blockIfEitherEdgeClosed: false,
    )) {
      continue;
    }

    var framedRows = 0;
    var maxFramedRun = 0;
    var bestRunStartI = 0;
    var bestRunEndI = 0;
    var curRun = 0;
    var curRunStartI = 0;
    var gapAllowance = 0;
    final framedMask = Uint8List(h);

    for (var i = 0; i < h; i++) {
      final l = leftEdges[i];
      final r = rightEdges[i];
      final isFramed =
          l >= 0 &&
          r >= 0 &&
          (l - bestLeft).abs() <= 1 &&
          (r - bestRight).abs() <= 1;
      if (isFramed) {
        framedMask[i] = 1;
        framedRows++;
        if (curRun == 0) curRunStartI = i;
        curRun++;
        gapAllowance = 1;
        if (curRun > maxFramedRun) {
          maxFramedRun = curRun;
          bestRunStartI = curRunStartI;
          bestRunEndI = i;
        }
      } else if (gapAllowance > 0 && grid[(box.y0 + i) * gridW + x] == 0) {
        gapAllowance = 0;
      } else {
        curRun = 0;
        gapAllowance = 0;
      }
    }

    final framedRatio = framedRows / h;
    final runRatio = maxFramedRun / h;
    if (framedRatio >= 0.45 && runRatio >= 0.34) {
      candidates.add((
        leftX: bestLeft + 1,
        rightX: bestRight,
        bestRunStartI: bestRunStartI,
        bestRunEndI: bestRunEndI,
        framedMask: framedMask,
        score: framedRatio + runRatio * 0.5,
      ));
    }
  }

  if (candidates.isEmpty) return [box];

  final merged =
      <
        ({
          int leftX,
          int rightX,
          int bestRunStartI,
          int bestRunEndI,
          Uint8List framedMask,
          double score,
        })
      >[];
  for (final c in candidates) {
    if (merged.isEmpty) {
      merged.add(c);
      continue;
    }
    final prev = merged.last;
    if (c.leftX <= prev.rightX + 4) {
      if (c.score > prev.score) {
        merged[merged.length - 1] = c;
      }
    } else {
      merged.add(c);
    }
  }

  final segments = <_GridBox>[];
  var curX0 = box.x0;
  for (final cut in merged) {
    final segX1 = cut.leftX;
    final nextX0 = cut.rightX;
    if (segX1 - curX0 < minPanelW || box.x1 - nextX0 < minPanelW) {
      continue;
    }
    if (_isVerticalCutCappedByHorizontalTBar(
      grid: grid,
      gridW: gridW,
      box: box,
      cutX0: segX1,
      cutX1: nextX0,
      bestRunStartI: cut.bestRunStartI,
      bestRunEndI: cut.bestRunEndI,
      framedMask: cut.framedMask,
      minPanelW: minPanelW,
      minPanelH: minPanelH,
    )) {
      continue;
    }
    segments.add(_GridBox(curX0, box.y0, segX1, box.y1));
    curX0 = nextX0;
  }
  if (segments.isEmpty) return [box];
  segments.add(_GridBox(curX0, box.y0, box.x1, box.y1));
  return segments;
}

/// Returns true when a bridged vertical cut terminates early at an interior
/// horizontal T-junction (a horizontal gutter framed above and below spanning
/// across both sides of `[cutX0, cutX1)`), preventing lower/upper sub-panel
/// vertical gutters from slicing through an adjacent full-width panel.
bool _isVerticalCutCappedByHorizontalTBar({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int cutX0,
  required int cutX1,
  required int bestRunStartI,
  required int bestRunEndI,
  required Uint8List framedMask,
  required int minPanelW,
  required int minPanelH,
}) {
  final h = box.height;
  final leftSpan = math.min(cutX0 - box.x0, math.max(minPanelW, 30));
  final rightSpan = math.min(box.x1 - cutX1, math.max(minPanelW, 30));
  if (leftSpan < 12 || rightSpan < 12) return false;
  final lx0 = cutX0 - leftSpan;
  final rx1 = cutX1 + rightSpan;

  bool hasTBarNear(int anchorY, bool searchAbove) {
    final yStart = searchAbove
        ? math.max(box.y0 + 2, anchorY - 12)
        : math.min(box.y1 - 3, anchorY + 1);
    final yEnd = searchAbove
        ? math.max(box.y0 + 2, anchorY - 1)
        : math.min(box.y1 - 3, anchorY + 12);
    for (var gy = yStart; gy <= yEnd; gy++) {
      final rowOff = gy * gridW;
      var leftWhite = 0;
      for (var x = lx0; x < cutX0; x++) {
        if (grid[rowOff + x] == 0) leftWhite++;
      }
      if (leftWhite < leftSpan * 0.78) continue;
      var rightWhite = 0;
      for (var x = cutX1; x < rx1; x++) {
        if (grid[rowOff + x] == 0) rightWhite++;
      }
      if (rightWhite < rightSpan * 0.78) continue;

      bool hasBorderInBand(int bStart, int bEnd) {
        final c0 = bStart.clamp(box.y0, box.y1 - 1);
        final c1 = bEnd.clamp(c0, box.y1 - 1);
        for (var by = c0; by <= c1; by++) {
          final bOff = by * gridW;
          var lInk = 0;
          for (var x = lx0; x < cutX0; x++) {
            if (grid[bOff + x] != 0) lInk++;
          }
          if (lInk < leftSpan * 0.72) continue;
          var rInk = 0;
          for (var x = cutX1; x < rx1; x++) {
            if (grid[bOff + x] != 0) rInk++;
          }
          if (rInk >= rightSpan * 0.72) return true;
        }
        return false;
      }

      if (hasBorderInBand(gy - 12, gy - 1) &&
          hasBorderInBand(gy + 1, gy + 12)) {
        return true;
      }
    }
    return false;
  }

  if (bestRunStartI >= minPanelH) {
    var aboveFramed = 0;
    for (var i = 0; i < bestRunStartI; i++) {
      aboveFramed += framedMask[i];
    }
    if (aboveFramed < bestRunStartI * 0.15 &&
        hasTBarNear(box.y0 + bestRunStartI, true)) {
      return true;
    }
  }
  final belowH = h - 1 - bestRunEndI;
  if (belowH >= minPanelH) {
    var belowFramed = 0;
    for (var i = bestRunEndI + 1; i < h; i++) {
      belowFramed += framedMask[i];
    }
    if (belowFramed < belowH * 0.15 &&
        hasTBarNear(box.y0 + bestRunEndI, false)) {
      return true;
    }
  }
  return false;
}

double _averageSlice(List<double> values, int start, int end) {
  if (end <= start) return 0;
  var sum = 0.0;
  for (var i = start; i < end; i++) {
    sum += values[i];
  }
  return sum / (end - start);
}

/// Detects an inset / cut-in sub-panel overlaid on the left or right side of a
/// large leaf panel [box] (for example, a smaller reaction panel carved into
/// the lower-left of a large half-page panel).
List<_GridBox> _findInsetSubPanels({
  required Uint8List grid,
  required int gridW,
  required int gridH,
  required _GridBox box,
  required int minPanelW,
  required int minPanelH,
  required bool rightToLeft,
}) {
  if (box.width < (gridW * 0.55).round() ||
      box.height < (minPanelH * 2.4).round()) {
    return [box];
  }

  final minInsetW = (minPanelW * 1.15).round();

  for (final isLeft in [true, false]) {
    var parentEdgeX = isLeft ? box.x0 : box.x1;
    final maxSearch = (gridW * 0.16).round();
    if (isLeft) {
      for (var x = 0; x < math.min(box.x1 - 2, maxSearch); x++) {
        var inkRows = 0;
        for (var y = box.y0; y < box.y1; y++) {
          if (grid[y * gridW + x] != 0) inkRows++;
        }
        if (inkRows >= box.height * 0.48) {
          parentEdgeX = x;
          break;
        }
      }
    } else {
      for (var x = gridW - 1; x >= math.max(box.x0 + 2, gridW - maxSearch); x--) {
        var inkRows = 0;
        for (var y = box.y0; y < box.y1; y++) {
          if (grid[y * gridW + x] != 0) inkRows++;
        }
        if (inkRows >= box.height * 0.48) {
          parentEdgeX = x + 1;
          break;
        }
      }
    }

    final marginW = isLeft ? parentEdgeX : (gridW - parentEdgeX);
    final shelves = <({
      int y0,
      int y1,
      int outerX,
      int innerX,
      int width,
      bool bleedsMargin,
    })>[];

    for (var y = box.y0; y < box.y1; y++) {
      final r0 = y * gridW;

      bool hasInkAt(int x) => grid[r0 + x] != 0;

      var bleedsMargin = false;
      if (marginW >= 6) {
        var marginInk = 0;
        final mStart = isLeft ? 0 : parentEdgeX;
        final mEnd = isLeft ? parentEdgeX : gridW;
        for (var x = mStart; x < mEnd; x++) {
          if (hasInkAt(x)) marginInk++;
        }
        if (marginInk >= (marginW * 0.80).floor()) {
          bleedsMargin = true;
        }
      }

      final outerX = bleedsMargin
          ? (isLeft ? 0 : gridW)
          : parentEdgeX;
      var innerX = parentEdgeX;
      var gapAllowance = 1;

      if (isLeft) {
        for (var x = parentEdgeX; x < box.x1; x++) {
          if (hasInkAt(x)) {
            innerX = x + 1;
            gapAllowance = 1;
          } else if (gapAllowance > 0) {
            gapAllowance = 0;
          } else {
            break;
          }
        }
      } else {
        for (var x = parentEdgeX - 1; x >= box.x0; x--) {
          if (hasInkAt(x)) {
            innerX = x;
            gapAllowance = 1;
          } else if (gapAllowance > 0) {
            gapAllowance = 0;
          } else {
            break;
          }
        }
      }

      final runW = (innerX - outerX).abs();
      final maxAllowedW =
          ((isLeft ? (box.x1 - outerX) : (outerX - box.x0)) * 0.65).round();
      if (runW >= minInsetW && runW <= maxAllowedW) {
        if (shelves.isNotEmpty && y - shelves.last.y1 <= 2) {
          final prev = shelves.last;
          final keepNew =
              runW > prev.width || (bleedsMargin && !prev.bleedsMargin);
          shelves[shelves.length - 1] = (
            y0: prev.y0,
            y1: y,
            outerX: keepNew ? outerX : prev.outerX,
            innerX: keepNew ? innerX : prev.innerX,
            width: keepNew ? runW : prev.width,
            bleedsMargin: prev.bleedsMargin || bleedsMargin,
          );
        } else {
          shelves.add((
            y0: y,
            y1: y,
            outerX: outerX,
            innerX: innerX,
            width: runW,
            bleedsMargin: bleedsMargin,
          ));
        }
      }
    }

    if (shelves.length < 2) continue;

    for (var i = 0; i < shelves.length; i++) {
      final top = shelves[i];
      for (var j = i + 1; j < shelves.length; j++) {
        final bot = shelves[j];
        final insetH = bot.y1 - top.y0;
        if (insetH < minPanelH || insetH > (box.height * 0.65).round()) {
          continue;
        }
        if (top.y1 - top.y0 > 8 || bot.y1 - bot.y0 > 8) {
          continue;
        }
        if (top.y1 + 6 >= bot.y0) {
          continue;
        }
        final strictlyInsideTop = top.y0 >= box.y0 + (minPanelH ~/ 2);
        final strictlyInsideBot = bot.y1 <= box.y1 - (minPanelH ~/ 2);
        if (!strictlyInsideTop && !strictlyInsideBot) {
          continue;
        }
        if ((top.width - bot.width).abs() > (gridW * 0.16).round()) {
          continue;
        }

        // Verify that the parent panel's vertical border is broken/interrupted
        // between top and bot, and/or both horizontal borders bleed across
        // the outer page margin.
        final bStart = isLeft
            ? parentEdgeX
            : math.max(box.x0, parentEdgeX - 4);
        final bEnd = isLeft
            ? math.min(box.x1, parentEdgeX + 4)
            : parentEdgeX;

        var outsideRows = 0;
        var outsideBorderInk = 0;
        for (var y = box.y0; y < box.y1; y++) {
          if (y >= top.y0 - 2 && y <= bot.y1 + 2) continue;
          outsideRows++;
          final rowOffset = y * gridW;
          for (var x = bStart; x < bEnd; x++) {
            if (grid[rowOffset + x] != 0) {
              outsideBorderInk++;
              break;
            }
          }
        }

        var insideRows = 0;
        var insideBorderInk = 0;
        for (var y = top.y1 + 2; y < bot.y0 - 2; y++) {
          insideRows++;
          final rowOffset = y * gridW;
          for (var x = bStart; x < bEnd; x++) {
            if (grid[rowOffset + x] != 0) {
              insideBorderInk++;
              break;
            }
          }
        }

        final parentBorderSolidOutside =
            outsideRows >= minPanelH && outsideBorderInk >= outsideRows * 0.75;
        final parentBorderBrokenInside =
            insideRows >= 6 && insideBorderInk <= insideRows * 0.42;
        final bothBleedMargin = top.bleedsMargin && bot.bleedsMargin;

        if (!bothBleedMargin &&
            !(parentBorderSolidOutside && parentBorderBrokenInside)) {
          continue;
        }
        if (bothBleedMargin && !parentBorderBrokenInside) {
          continue;
        }

        final insetX0 = isLeft
            ? math.min(top.outerX, bot.outerX)
            : math.min(top.innerX, bot.innerX);
        final insetX1 = isLeft
            ? math.max(top.innerX, bot.innerX)
            : math.max(top.outerX, bot.outerX);
        final sharedX0 = isLeft
            ? math.max(top.outerX, bot.outerX)
            : math.max(top.innerX, bot.innerX);
        final sharedX1 = isLeft
            ? math.min(top.innerX, bot.innerX)
            : math.min(top.outerX, bot.outerX);
        if (sharedX1 - sharedX0 < 10) {
          continue;
        }

        // Verify a clean white interior clearing immediately beneath top.y1.
        final clearX0 = (sharedX0 + 3).clamp(0, gridW - 2);
        final clearX1 = (sharedX1 - 3).clamp(clearX0 + 1, gridW);
        final clearY0 = top.y1 + 1;
        final clearY1 = math.min(bot.y0, top.y1 + 5);
        var clearWhite = 0;
        var clearTotal = 0;
        for (var y = clearY0; y < clearY1; y++) {
          final rowOffset = y * gridW;
          for (var x = clearX0; x < clearX1; x++) {
            clearTotal++;
            if (grid[rowOffset + x] == 0) clearWhite++;
          }
        }
        if (clearTotal == 0 || clearWhite < clearTotal * 0.65) {
          continue;
        }

        // Verify overall interior of the inset box has plausible manga panel ink density.
        var interiorInk = 0;
        var interiorTotal = 0;
        for (var y = top.y1 + 1; y < bot.y0; y++) {
          final rowOffset = y * gridW;
          for (var x = insetX0 + 2; x < insetX1 - 2; x++) {
            interiorTotal++;
            if (grid[rowOffset + x] != 0) interiorInk++;
          }
        }
        if (interiorTotal == 0) continue;
        final density = interiorInk / interiorTotal;
        if (density < 0.05 || density > 0.65) continue;

        final insetBox = _GridBox(
          insetX0,
          top.y0,
          insetX1,
          math.min(gridH, bot.y1 + 1),
        );
        final insetCenterY = (insetBox.y0 + insetBox.y1) * 0.5;
        final boxCenterY = (box.y0 + box.y1) * 0.5;
        final isDownstream =
            insetCenterY >= boxCenterY || (rightToLeft ? isLeft : !isLeft);
        return isDownstream ? [box, insetBox] : [insetBox, box];
      }
    }
  }

  // Fallback: detect a fully 4-sided bordered rectangular inset panel floating
  // inside a larger (often open/borderless) leaf panel.
  final bordered = _findBorderedInsetPanel(
    grid: grid,
    gridW: gridW,
    gridH: gridH,
    box: box,
    minPanelW: minPanelW,
    minPanelH: minPanelH,
    rightToLeft: rightToLeft,
  );
  if (bordered != null) {
    return bordered;
  }

  // Fallback: detect top-corner framed panels recessed inside the page margin
  // above a lower full-bleed panel whose foreground artwork bridges between them.
  final cornerPanels = _findMarginRecessedCornerPanels(
    grid: grid,
    gridW: gridW,
    gridH: gridH,
    box: box,
    minPanelW: minPanelW,
    minPanelH: minPanelH,
    rightToLeft: rightToLeft,
  );
  if (cornerPanels != null) {
    return cornerPanels;
  }

  return [box];
}

/// Detects top-left and/or top-right framed panels that sit recessed inside
/// the outer white page margin above a full-bleed lower panel (for example,
/// when a foreground character stands from bottom to top between two upper
/// corner panels, preventing any full-width horizontal or vertical cut).
List<_GridBox>? _findMarginRecessedCornerPanels({
  required Uint8List grid,
  required int gridW,
  required int gridH,
  required _GridBox box,
  required int minPanelW,
  required int minPanelH,
  required bool rightToLeft,
}) {
  final minMarginW = math.max(10, (gridW * 0.04).round());
  final maxMarginW = (gridW * 0.15).round();
  if (maxMarginW <= minMarginW) return null;

  final totalGridArea = gridW * gridH;
  final minCornerArea = (totalGridArea * _kMinPanelAreaFraction).round();
  final maxCornerArea = (box.width * box.height * 0.55).round();
  final maxTopLen = (box.width * 0.58).round();

  _GridBox? leftCorner;
  _GridBox? rightCorner;

  for (final isLeft in [true, false]) {
    if (isLeft && box.x0 > 4) continue;
    if (!isLeft && box.x1 < gridW - 4) continue;

    // 1. Histogram the inward distance to the first ink pixel in the upper
    // portion of [box] to locate a recessed vertical outer panel border.
    final distCounts = Int32List(maxMarginW + 2);
    final upperEndY = math.min(box.y1, box.y0 + (box.height * 0.65).round());
    for (var y = box.y0; y < upperEndY; y++) {
      final rowOff = y * gridW;
      var firstDist = -1;
      for (var d = 0; d <= maxMarginW; d++) {
        final x = isLeft ? d : (gridW - 1 - d);
        if (grid[rowOff + x] != 0) {
          firstDist = d;
          break;
        }
      }
      if (firstDist >= minMarginW && firstDist <= maxMarginW) {
        distCounts[firstDist]++;
      }
    }

    var bestDist = -1;
    var bestDistHits = 0;
    for (var d = minMarginW; d <= maxMarginW; d++) {
      final hits = distCounts[d - 1] + distCounts[d] + distCounts[d + 1];
      if (hits > bestDistHits ||
          (hits == bestDistHits &&
              bestDist >= 0 &&
              distCounts[d] > distCounts[bestDist])) {
        bestDistHits = hits;
        bestDist = d;
      }
    }
    if (bestDist < minMarginW || bestDistHits < (minPanelH * 0.85).round()) {
      continue;
    }

    final borderX = isLeft ? bestDist : (gridW - 1 - bestDist);
    final marginEnd = math.max(0, bestDist - 2);

    int marginInkCount(int y) {
      final rowOff = y * gridW;
      var ink = 0;
      if (isLeft) {
        for (var x = 0; x < marginEnd; x++) {
          if (grid[rowOff + x] != 0) ink++;
        }
      } else {
        final startX = math.min(gridW, gridW - marginEnd);
        for (var x = startX; x < gridW; x++) {
          if (grid[rowOff + x] != 0) ink++;
        }
      }
      return ink;
    }

    bool hasVertBorderAt(int y) {
      final rowOff = y * gridW;
      final x0 = math.max(0, borderX - 1);
      final x1 = math.min(gridW - 1, borderX + 1);
      for (var x = x0; x <= x1; x++) {
        if (grid[rowOff + x] != 0) return true;
      }
      return false;
    }

    // 2. Find a crisp horizontal top border anchored at [borderX] near box.y0,
    // with clean white gutter immediately above it and white outer margin.
    final maxTopY = math.min(
      box.y1 - minPanelH,
      box.y0 + (minPanelH * 0.65).round(),
    );
    var topY = -1;
    var topRunLen = 0;

    for (var y = box.y0; y <= maxTopY; y++) {
      if (marginInkCount(y) > 1 || !hasVertBorderAt(y)) continue;
      final rowOff = y * gridW;
      final nextRowOff = math.min(gridH - 1, y + 1) * gridW;
      var run = 0;
      var gapAllowance = 1;
      for (var d = 0; d <= maxTopLen + 4; d++) {
        final x = isLeft ? (borderX + d) : (borderX - d);
        if (x < box.x0 || x >= box.x1) break;
        if (grid[rowOff + x] != 0 || grid[nextRowOff + x] != 0) {
          run = d + 1;
          gapAllowance = 1;
        } else if (gapAllowance > 0) {
          gapAllowance = 0;
        } else {
          break;
        }
      }
      if (run < minPanelW || run > maxTopLen) continue;

      // Verify clean white exterior strip above [y] so solid dark art is ignored.
      if (y > 3) {
        final aboveY0 = math.max(0, y - 4);
        var white = 0;
        var total = 0;
        for (var ay = aboveY0; ay < y; ay++) {
          final aOff = ay * gridW;
          for (var d = 2; d < run - 2; d++) {
            final x = isLeft ? (borderX + d) : (borderX - d);
            total++;
            if (grid[aOff + x] == 0) white++;
          }
        }
        if (total > 0 && white < total * 0.78) continue;
      }

      if (topY < 0) {
        topY = y;
        topRunLen = run;
      } else if (y - topY <= 3 && run > topRunLen) {
        topRunLen = run;
      } else if (y - topY > 3) {
        break;
      }
    }
    if (topY < 0 || topRunLen < minPanelW || topRunLen > maxTopLen) continue;

    // 3. Locate [yBleed]: where the clean outer white margin ends and the
    // lower full-bleed panel begins bleeding to the page edge.
    final bleedMarginThresh = math.max(3, (bestDist * 0.25).round());
    var yBleed = -1;
    for (var y = topY + minPanelH; y < box.y1 - 2; y++) {
      var hits = 0;
      for (var k = 0; k < 3; k++) {
        if (marginInkCount(y + k) >= bleedMarginThresh) hits++;
      }
      if (hits >= 2) {
        yBleed = y;
        break;
      }
    }
    if (yBleed < 0 || yBleed > box.y1 - (minPanelH * 0.65).round()) continue;

    // Verify recessed outer margin is clean and vertical outer border is solid
    // across [topY, yBleed).
    final recessedH = yBleed - topY;
    var cleanMarginRows = 0;
    var vertBorderRows = 0;
    for (var y = topY; y < yBleed; y++) {
      if (marginInkCount(y) <= 1) cleanMarginRows++;
      if (hasVertBorderAt(y)) vertBorderRows++;
    }
    if (cleanMarginRows < recessedH * 0.85 ||
        vertBorderRows < recessedH * 0.85) {
      continue;
    }

    // Verify genuine edge bleed-off below [yBleed].
    final belowH = box.y1 - yBleed;
    var edgeBleedRows = 0;
    for (var y = yBleed; y < box.y1; y++) {
      final rowOff = y * gridW;
      var hasEdgeInk = false;
      if (isLeft) {
        for (var x = 0; x < 6 && x < gridW; x++) {
          if (grid[rowOff + x] != 0) {
            hasEdgeInk = true;
            break;
          }
        }
      } else {
        for (var x = math.max(0, gridW - 6); x < gridW; x++) {
          if (grid[rowOff + x] != 0) {
            hasEdgeInk = true;
            break;
          }
        }
      }
      if (hasEdgeInk) edgeBleedRows++;
    }
    if (edgeBleedRows <
        math.max((minPanelH * 0.55).round(), (belowH * 0.30).round())) {
      continue;
    }

    // 4. Find a crisp horizontal or gently slanted bottom panel border anchored
    // at (borderX, botOuterY) near or just past [yBleed].
    final searchY0 = math.max(topY + minPanelH, yBleed - 8);
    final searchY1 = math.min(
      box.y1 - 1,
      yBleed + (minPanelH * 0.90).round(),
    );
    final minBotRun = math.max(
      (minPanelW * 0.78).round(),
      (topRunLen * 0.48).round(),
    );

    // Precompute prefix count of solid outer vertical border rows from topY.
    final vertSpanLen = searchY1 - topY + 1;
    final vertPrefix = Int32List(vertSpanLen + 1);
    for (var i = 0; i < vertSpanLen; i++) {
      vertPrefix[i + 1] = vertPrefix[i] + (hasVertBorderAt(topY + i) ? 1 : 0);
    }

    ({int botOuterY, int botInnerY, double score})? bestBot;
    for (var botY = searchY0; botY <= searchY1; botY++) {
      final vH = botY - topY + 1;
      if (vertPrefix[vH] < vH * 0.88) continue;

      for (var dyPer100 = -20; dyPer100 <= 20; dyPer100 += 2) {
        var run = 0;
        var gapAllowance = 1;
        for (var d = 0; d < topRunLen; d++) {
          final x = isLeft ? (borderX + d) : (borderX - d);
          if (x < box.x0 || x >= box.x1) break;
          final cy = botY + (d * dyPer100 / 100).round();
          if (cy < topY + minPanelH ~/ 2 || cy >= box.y1) break;
          final hit =
              grid[cy * gridW + x] != 0 ||
              (cy > 0 && grid[(cy - 1) * gridW + x] != 0) ||
              (cy + 1 < gridH && grid[(cy + 1) * gridW + x] != 0);
          if (hit) {
            run = d + 1;
            gapAllowance = 1;
          } else if (gapAllowance > 0) {
            gapAllowance = 0;
          } else {
            break;
          }
        }
        if (run < minBotRun) continue;

        // Verify clean contrast (white interior above or white gutter below)
        // so interior dark shading cannot masquerade as a panel border.
        var aboveClean = 0;
        var belowClean = 0;
        var samples = 0;
        for (var d = 4; d < run - 4; d++) {
          final x = isLeft ? (borderX + d) : (borderX - d);
          final cy = botY + (d * dyPer100 / 100).round();
          samples++;
          var wAbove = 0;
          for (var off = 3; off <= 5; off++) {
            final ay = cy - off;
            if (ay >= 0 && grid[ay * gridW + x] == 0) wAbove++;
          }
          if (wAbove >= 2) aboveClean++;
          var wBelow = 0;
          for (var off = 3; off <= 5; off++) {
            final by = cy + off;
            if (by < gridH && grid[by * gridW + x] == 0) wBelow++;
          }
          if (wBelow >= 2) belowClean++;
        }
        if (samples < 8) continue;
        final contrast = math.max(aboveClean, belowClean) / samples;
        if (contrast < 0.60) continue;

        final botInnerY = (botY + ((run - 1) * dyPer100 / 100).round()).clamp(
          topY + minPanelH ~/ 2,
          box.y1 - 1,
        );
        final score =
            (run / topRunLen) +
            contrast * 0.8 -
            (botY - yBleed).abs() / (minPanelH * 4.0);
        if (bestBot == null || score > bestBot.score) {
          bestBot = (botOuterY: botY, botInnerY: botInnerY, score: score);
        }
      }
    }

    if (bestBot == null) continue;

    final cx0 = isLeft ? borderX : (borderX - topRunLen + 1).clamp(box.x0, box.x1 - 1);
    final cx1 = isLeft ? (borderX + topRunLen).clamp(box.x0 + 1, box.x1) : (borderX + 1);
    final cy0 = topY;
    final cy1 = math.min(box.y1, math.max(bestBot.botOuterY, bestBot.botInnerY) + 1);
    final cw = cx1 - cx0;
    final ch = cy1 - cy0;
    if (cw < minPanelW ||
        ch < minPanelH ||
        ch > (box.height * 0.78).round()) {
      continue;
    }
    final area = cw * ch;
    if (area < minCornerArea || area > maxCornerArea) continue;

    var interiorInk = 0;
    var interiorTotal = 0;
    for (var y = cy0 + 3; y < cy1 - 3; y++) {
      final rowOff = y * gridW;
      for (var x = cx0 + 3; x < cx1 - 3; x++) {
        interiorTotal++;
        if (grid[rowOff + x] != 0) interiorInk++;
      }
    }
    if (interiorTotal == 0) continue;
    final density = interiorInk / interiorTotal;
    if (density < 0.05 || density > 0.80) continue;

    final cornerBox = _GridBox(cx0, cy0, cx1, cy1);
    if (isLeft) {
      leftCorner = cornerBox;
    } else {
      rightCorner = cornerBox;
    }
  }

  if (leftCorner != null && rightCorner != null) {
    return rightToLeft
        ? [rightCorner, box, leftCorner]
        : [leftCorner, box, rightCorner];
  }
  if (rightCorner != null) {
    return rightToLeft ? [rightCorner, box] : [box, rightCorner];
  }
  if (leftCorner != null) {
    return rightToLeft ? [box, leftCorner] : [leftCorner, box];
  }
  return null;
}

/// Detects a fully 4-sided bordered rectangular panel floating inside a larger
/// leaf panel [box] (for example, a smartphone/closeup box in the upper-right
/// of an open-background reaction panel), separated from surrounding artwork by
/// an exterior white gutter halo.
List<_GridBox>? _findBorderedInsetPanel({
  required Uint8List grid,
  required int gridW,
  required int gridH,
  required _GridBox box,
  required int minPanelW,
  required int minPanelH,
  required bool rightToLeft,
}) {
  final maxInsetW = (box.width * 0.72).round();
  final maxInsetH = (box.height * 0.85).round();
  if (maxInsetW < minPanelW || maxInsetH < minPanelH) return null;

  final totalGridArea = gridW * gridH;
  final minInsetArea = (totalGridArea * _kMinPanelAreaFraction).round();
  final maxInsetArea = (box.width * box.height * 0.55).round();

  // 1. Collect thin horizontal ink border segments inside [box].
  final hSegs = <({int y0, int y1, int x0, int x1})>[];
  for (var y = box.y0; y < box.y1; y++) {
    final rowOffset = y * gridW;
    var x = box.x0;
    while (x < box.x1) {
      if (grid[rowOffset + x] == 0) {
        x++;
        continue;
      }
      final start = x;
      var end = x + 1;
      var gapAllowance = 1;
      while (end < box.x1) {
        if (grid[rowOffset + end] != 0) {
          end++;
          gapAllowance = 1;
        } else if (gapAllowance > 0 &&
            end + 1 < box.x1 &&
            grid[rowOffset + end + 1] != 0) {
          end++;
          gapAllowance = 0;
        } else {
          break;
        }
      }
      final len = end - start;
      if (len >= minPanelW && len <= maxInsetW) {
        var merged = false;
        for (var k = hSegs.length - 1; k >= 0; k--) {
          final prev = hSegs[k];
          if (y - prev.y1 > 2) break;
          if ((start - prev.x0).abs() <= 3 && (end - prev.x1).abs() <= 3) {
            hSegs[k] = (
              y0: prev.y0,
              y1: y,
              x0: math.min(prev.x0, start),
              x1: math.max(prev.x1, end),
            );
            merged = true;
            break;
          }
        }
        if (!merged) {
          hSegs.add((y0: y, y1: y, x0: start, x1: end));
        }
      }
      x = end + 1;
    }
  }

  final thinHSegs = hSegs.where((s) => s.y1 - s.y0 <= 8).toList();
  if (thinHSegs.length < 2) return null;

  _GridBox? bestInset;
  var bestScore = -1.0;

  double exteriorWhiteFraction({
    required int x0,
    required int y0,
    required int x1,
    required int y1,
  }) {
    final cx0 = x0.clamp(0, gridW);
    final cx1 = x1.clamp(0, gridW);
    final cy0 = y0.clamp(0, gridH);
    final cy1 = y1.clamp(0, gridH);
    if (cx1 <= cx0 || cy1 <= cy0) return 1.0;
    var white = 0;
    var total = 0;
    for (var y = cy0; y < cy1; y++) {
      final rowOffset = y * gridW;
      for (var x = cx0; x < cx1; x++) {
        total++;
        if (grid[rowOffset + x] == 0) white++;
      }
    }
    return total == 0 ? 1.0 : white / total;
  }

  // 2. Match top/bottom horizontal borders and verify left/right vertical borders + exterior white gutter.
  for (var i = 0; i < thinHSegs.length; i++) {
    final top = thinHSegs[i];
    for (var j = i + 1; j < thinHSegs.length; j++) {
      final bot = thinHSegs[j];
      if ((top.x0 - bot.x0).abs() > 4 || (top.x1 - bot.x1).abs() > 4) {
        continue;
      }
      final rx0 = math.min(top.x0, bot.x0);
      final rx1 = math.max(top.x1, bot.x1);
      final ry0 = top.y0;
      final ry1 = bot.y1 + 1;
      final rw = rx1 - rx0;
      final rh = ry1 - ry0;
      if (rw < minPanelW ||
          rw > maxInsetW ||
          rh < minPanelH ||
          rh > maxInsetH) {
        continue;
      }
      final area = rw * rh;
      if (area < minInsetArea || area > maxInsetArea) continue;
      if (top.y1 + 6 >= bot.y0) continue;

      // Verify solid straight left & right vertical frame lines.
      double bestVerticalCoverage(int targetX) {
        var best = 0;
        final sx0 = math.max(box.x0, targetX - 2);
        final sx1 = math.min(box.x1 - 1, targetX + 2);
        for (var x = sx0; x <= sx1; x++) {
          var hits = 0;
          for (var y = ry0; y < ry1; y++) {
            final rowOffset = y * gridW;
            if (grid[rowOffset + x] != 0 ||
                (x + 1 < gridW && grid[rowOffset + x + 1] != 0)) {
              hits++;
            }
          }
          if (hits > best) best = hits;
        }
        return best / rh;
      }

      final leftBorderCov = bestVerticalCoverage(rx0);
      final rightBorderCov = bestVerticalCoverage(rx1 - 1);
      if (leftBorderCov < 0.85 || rightBorderCov < 0.85) continue;

      // Verify exterior white gutter halo around the rectangle so drawn
      // interior objects (windows, doors, frames) embedded in artwork are ignored.
      final topWhite = exteriorWhiteFraction(
        x0: rx0 + 2,
        y0: ry0 - 4,
        x1: rx1 - 2,
        y1: ry0 - 1,
      );
      final botWhite = exteriorWhiteFraction(
        x0: rx0 + 2,
        y0: ry1 + 1,
        x1: rx1 - 2,
        y1: ry1 + 4,
      );
      final leftWhite = exteriorWhiteFraction(
        x0: rx0 - 4,
        y0: ry0 + 2,
        x1: rx0 - 1,
        y1: ry1 - 2,
      );
      final rightWhite = exteriorWhiteFraction(
        x0: rx1 + 1,
        y0: ry0 + 2,
        x1: rx1 + 4,
        y1: ry1 - 2,
      );

      final sides = [topWhite, botWhite, leftWhite, rightWhite];
      final cleanSides = sides.where((v) => v >= 0.78).length;
      final avgWhite = (topWhite + botWhite + leftWhite + rightWhite) * 0.25;
      if (cleanSides < 3 || avgWhite < 0.68) continue;

      // Verify interior has real manga artwork (neither blank nor solid black).
      var interiorInk = 0;
      var interiorTotal = 0;
      for (var y = top.y1 + 2; y < bot.y0 - 1; y++) {
        final rowOffset = y * gridW;
        for (var x = rx0 + 3; x < rx1 - 3; x++) {
          interiorTotal++;
          if (grid[rowOffset + x] != 0) interiorInk++;
        }
      }
      if (interiorTotal == 0) continue;
      final density = interiorInk / interiorTotal;
      if (density < 0.05 || density > 0.75) continue;

      final score = avgWhite + (leftBorderCov + rightBorderCov) * 0.5;
      if (score > bestScore) {
        bestScore = score;
        bestInset = _GridBox(rx0, ry0, rx1, ry1);
      }
    }
  }

  if (bestInset == null) return null;

  // Trim the remaining parent panel excluding the inset box so the main panel
  // tightly frames its own artwork when possible.
  final mainBox =
      _trimGridBoxExcluding(
        grid: grid,
        gridW: gridW,
        box: box,
        exclude: _GridBox(
          math.max(0, bestInset.x0 - 2),
          math.max(0, bestInset.y0 - 2),
          math.min(gridW, bestInset.x1 + 2),
          math.min(gridH, bestInset.y1 + 2),
        ),
      ) ??
      box;
  if (mainBox.width < minPanelW || mainBox.height < minPanelH) {
    return null;
  }

  // A true inset panel overlaps vertically with the remaining artwork of its
  // parent panel (rather than floating alone in empty open sky above it).
  final verticalOverlap =
      math.min(bestInset.y1, mainBox.y1) - math.max(bestInset.y0, mainBox.y0);
  if (verticalOverlap < (bestInset.height * 0.40).round()) {
    return null;
  }

  final insetCenterX = (bestInset.x0 + bestInset.x1) * 0.5;
  final insetCenterY = (bestInset.y0 + bestInset.y1) * 0.5;
  final boxCenterX = (box.x0 + box.x1) * 0.5;
  final boxCenterY = (box.y0 + box.y1) * 0.5;
  final isUpstreamSide = rightToLeft
      ? insetCenterX >= boxCenterX
      : insetCenterX <= boxCenterX;
  final insetComesFirst =
      (isUpstreamSide && insetCenterY <= boxCenterY + box.height * 0.15) ||
      bestInset.y1 <= mainBox.y0 + minPanelH;
  return insetComesFirst ? [bestInset, mainBox] : [mainBox, bestInset];
}

_GridBox? _trimGridBoxExcluding({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required _GridBox exclude,
}) {
  var x0 = box.x0;
  var y0 = box.y0;
  var x1 = box.x1;
  var y1 = box.y1;

  bool isInkOutside(int x, int y) {
    if (x >= exclude.x0 && x < exclude.x1 && y >= exclude.y0 && y < exclude.y1) {
      return false;
    }
    return grid[y * gridW + x] != 0;
  }

  bool rowIsEmpty(int y) {
    var ink = 0;
    final maxAllowed = math.max(1, ((x1 - x0) * 0.015).floor());
    for (var x = x0; x < x1; x++) {
      if (isInkOutside(x, y) && ++ink > maxAllowed) return false;
    }
    return true;
  }

  bool colIsEmpty(int x) {
    var ink = 0;
    final maxAllowed = math.max(1, ((y1 - y0) * 0.015).floor());
    for (var y = y0; y < y1; y++) {
      if (isInkOutside(x, y) && ++ink > maxAllowed) return false;
    }
    return true;
  }

  while (y0 < y1 && rowIsEmpty(y0)) {
    y0++;
  }
  while (y1 > y0 && rowIsEmpty(y1 - 1)) {
    y1--;
  }
  while (x0 < x1 && colIsEmpty(x0)) {
    x0++;
  }
  while (x1 > x0 && colIsEmpty(x1 - 1)) {
    x1--;
  }

  if (x1 <= x0 || y1 <= y0) return null;
  return _GridBox(x0, y0, x1, y1);
}

/// Detects a slanted (diagonal) vertical gutter running from top to bottom of
/// [box], framed on both left and right by collinear diagonal panel borders.
///
/// Returns masked child `(grid, box)` pairs ordered left-to-right so recursive
/// sub-splits (for example, horizontal panels stacked on one side of a tilted
/// vertical gutter) are unaffected by pixels across the diagonal boundary.
List<({Uint8List grid, _GridBox box})>? _findSlantedVerticalSplit({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int minPanelW,
  required int minPanelH,
  required int maxGutterW,
}) {
  final best = _findSlantedVerticalSplitLine(
    grid: grid,
    gridW: gridW,
    box: box,
    minPanelW: minPanelW,
    minPanelH: minPanelH,
    maxGutterW: maxGutterW,
  );
  if (best == null) return null;

  final h = box.height;
  final denom = math.max(1, h - 1);
  final leftGrid = Uint8List.fromList(grid);
  final rightGrid = Uint8List.fromList(grid);
  final dx = best.xBot - best.xTop;
  for (var i = 0; i < h; i++) {
    final y = box.y0 + i;
    final rowOff = y * gridW;
    final cx = best.xTop + (dx * i / denom).round();
    final leftEnd = (cx - best.bestDL + 1).clamp(box.x0, box.x1);
    final rightStart = (cx + best.bestDR).clamp(box.x0, box.x1);
    if (leftEnd < box.x1) {
      leftGrid.fillRange(rowOff + leftEnd, rowOff + box.x1, 0);
    }
    if (rightStart > box.x0) {
      rightGrid.fillRange(rowOff + box.x0, rowOff + rightStart, 0);
    }
  }

  final leftMaxX = math
      .max(best.xTop - best.bestDL + 1, best.xBot - best.bestDL + 1)
      .clamp(box.x0 + 1, box.x1);
  final rightMinX = math
      .min(best.xTop + best.bestDR, best.xBot + best.bestDR)
      .clamp(box.x0, box.x1 - 1);

  return [
    (grid: leftGrid, box: _GridBox(box.x0, box.y0, leftMaxX, box.y1)),
    (grid: rightGrid, box: _GridBox(rightMinX, box.y0, box.x1, box.y1)),
  ];
}

({int xTop, int xBot, int bestDL, int bestDR})? _findSlantedVerticalSplitLine({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int minPanelW,
  required int minPanelH,
  required int maxGutterW,
}) {
  final w = box.width;
  final h = box.height;
  if (w < minPanelW * 2 + 4 || h < minPanelH) return null;

  final denom = math.max(1, h - 1);
  final minSideW = (minPanelW * 0.65).round();
  final xMin = box.x0 + minSideW;
  final xMax = box.x1 - 1 - minSideW;
  if (xMax <= xMin) return null;

  final maxShift = math.min((w * 0.45).round(), (h * 0.70).round());
  if (maxShift < 3) return null;

  // Stage 1: precompute narrow-bounded-white masks on 16 evenly spaced sample
  // rows so open white sky and solid ink are rejected in O(1) per sample.
  const sampleCount = 16;
  final sampleI = Int32List(sampleCount);
  final sampleBoundedWhite = Uint8List(sampleCount * w);
  final sampleWhite = Uint8List(sampleCount * w);
  for (var k = 0; k < sampleCount; k++) {
    final i = ((k + 0.5) * h / sampleCount).floor().clamp(0, h - 1);
    sampleI[k] = i;
    final rowOff = (box.y0 + i) * gridW;
    final maskOff = k * w;
    var x = 0;
    while (x < w) {
      if (grid[rowOff + box.x0 + x] != 0) {
        x++;
        continue;
      }
      final start = x;
      while (x < w && grid[rowOff + box.x0 + x] == 0) {
        sampleWhite[maskOff + x] = 1;
        x++;
      }
      final runLen = x - start;
      // Bounded on both left and right inside [box] with narrow gutter width.
      // For a 2px-wide gutter, require >= 2px-thick solid ink borders on both
      // sides so 1px hatching/screentone stripes are rejected immediately.
      final isWideGutter = runLen >= 3 && runLen <= maxGutterW;
      final isThickBorderedNarrowGutter =
          runLen == 2 &&
          start >= 2 &&
          x + 1 < w &&
          grid[rowOff + box.x0 + start - 2] != 0 &&
          grid[rowOff + box.x0 + x + 1] != 0;
      if (start > 0 && x < w && (isWideGutter || isThickBorderedNarrowGutter)) {
        sampleBoundedWhite.fillRange(maskOff + start, maskOff + x, 1);
      }
    }
  }

  final coarseHits = <({int xTop, int dx})>[];
  for (var xTop = xMin; xTop <= xMax; xTop += 2) {
    for (var dx = -maxShift; dx <= maxShift; dx += 3) {
      if (dx.abs() < 3) continue;
      final xBot = xTop + dx;
      if (xBot < xMin || xBot > xMax) continue;
      final xMid = (xTop + xBot) * 0.5;
      if (xMid - box.x0 < minPanelW || box.x1 - xMid < minPanelW) continue;

      var whiteMisses = 0;
      var boundedMisses = 0;
      for (var k = 0; k < sampleCount; k++) {
        final lx = (xTop + (dx * sampleI[k] / denom).round()) - box.x0;
        final maskOff = k * w;
        final isWhite =
            sampleWhite[maskOff + lx] != 0 ||
            (lx > 0 && sampleWhite[maskOff + lx - 1] != 0) ||
            (lx + 1 < w && sampleWhite[maskOff + lx + 1] != 0);
        if (!isWhite) {
          if (++whiteMisses > 4) break;
          if (++boundedMisses > 7) break;
          continue;
        }
        final isBounded =
            sampleBoundedWhite[maskOff + lx] != 0 ||
            (lx > 0 && sampleBoundedWhite[maskOff + lx - 1] != 0) ||
            (lx + 1 < w && sampleBoundedWhite[maskOff + lx + 1] != 0);
        if (!isBounded && ++boundedMisses > 7) break;
      }
      if (whiteMisses <= 4 && boundedMisses <= 7) {
        coarseHits.add((xTop: xTop, dx: dx));
      }
    }
  }

  if (coarseHits.isEmpty) return null;

  // Stage 2: 1px refinement with full-height border alignment & end-openness checks.
  final visited = <int>{};
  final dL = Int32List(h);
  final dR = Int32List(h);
  final dLCounts = Int32List(maxGutterW + 3);
  final dRCounts = Int32List(maxGutterW + 3);
  final edgeH = math.max(4, (h * 0.045).round());
  final topEnd = math.min(box.y1, box.y0 + edgeH);
  final botStart = math.max(box.y0, box.y1 - edgeH);

  ({int xTop, int xBot, int bestDL, int bestDR, double score})? best;

  for (final hit in coarseHits) {
    final tMin = math.max(xMin, hit.xTop - 1);
    final tMax = math.min(xMax, hit.xTop + 1);
    final dMin = math.max(-maxShift, hit.dx - 2);
    final dMax = math.min(maxShift, hit.dx + 2);
    for (var xTop = tMin; xTop <= tMax; xTop++) {
      for (var dx = dMin; dx <= dMax; dx++) {
        if (dx.abs() < 3) continue;
        final xBot = xTop + dx;
        if (xBot < xMin || xBot > xMax) continue;
        final xMid = (xTop + xBot) * 0.5;
        if (xMid - box.x0 < minPanelW || box.x1 - xMid < minPanelW) continue;
        final key = xTop * 8192 + (dx + 4096);
        if (!visited.add(key)) continue;

        dLCounts.fillRange(0, dLCounts.length, 0);
        dRCounts.fillRange(0, dRCounts.length, 0);
        var white2Rows = 0;
        var white3Rows = 0;
        var validRows = 0;

        for (var i = 0; i < h; i++) {
          final y = box.y0 + i;
          final rowOff = y * gridW;
          final cx = xTop + (dx * i / denom).round();
          if (grid[rowOff + cx] != 0 || cx <= box.x0 || cx + 1 >= box.x1) {
            dL[i] = -1;
            dR[i] = -1;
            continue;
          }
          final leftWhite = grid[rowOff + cx - 1] == 0;
          final rightWhite = grid[rowOff + cx + 1] == 0;
          if (!leftWhite && !rightWhite) {
            dL[i] = -1;
            dR[i] = -1;
            continue;
          }
          white2Rows++;
          if (leftWhite && rightWhite) white3Rows++;
          final minLeftX = math.max(box.x0, cx - maxGutterW);
          final maxRightX = math.min(box.x1 - 1, cx + maxGutterW);
          var leftX = -1;
          for (var rx = cx - 1; rx >= minLeftX; rx--) {
            if (grid[rowOff + rx] != 0) {
              leftX = rx;
              break;
            }
          }
          var rightX = -1;
          for (var rx = cx + 1; rx <= maxRightX; rx++) {
            if (grid[rowOff + rx] != 0) {
              rightX = rx;
              break;
            }
          }
          if (leftX >= 0 &&
              rightX >= 0 &&
              (rightX - leftX - 1) <= maxGutterW) {
            final dl = cx - leftX;
            final dr = rightX - cx;
            dL[i] = dl;
            dR[i] = dr;
            dLCounts[dl]++;
            dRCounts[dr]++;
            validRows++;
          } else {
            dL[i] = -1;
            dR[i] = -1;
          }
        }

        if (white2Rows < h * 0.72 || validRows < h * 0.58) {
          continue;
        }

        var bestDL = -1;
        var bestDLHits = 0;
        for (var k = 1; k <= maxGutterW; k++) {
          final hits = dLCounts[k - 1] + dLCounts[k] + dLCounts[k + 1];
          if (hits > bestDLHits ||
              (hits == bestDLHits &&
                  bestDL >= 0 &&
                  dLCounts[k] > dLCounts[bestDL])) {
            bestDLHits = hits;
            bestDL = k;
          }
        }

        var bestDR = -1;
        var bestDRHits = 0;
        for (var k = 1; k <= maxGutterW; k++) {
          final hits = dRCounts[k - 1] + dRCounts[k] + dRCounts[k + 1];
          if (hits > bestDRHits ||
              (hits == bestDRHits &&
                  bestDR >= 0 &&
                  dRCounts[k] > dRCounts[bestDR])) {
            bestDRHits = hits;
            bestDR = k;
          }
        }

        final gapW = bestDL + bestDR - 1;
        if (bestDL < 1 || bestDR < 1 || gapW < 2 || gapW > maxGutterW) continue;
        // Standard (>= 3px) gutters require a 3px-wide white core so periodic
        // diagonal hatching lines cannot pass. Narrow (2px) gutters require
        // higher continuity plus >= 2px-thick solid borders on both sides.
        final isWideCore = white3Rows >= h * 0.72;
        if (!isWideCore && (gapW > 4 || white2Rows < h * 0.88)) continue;

        // Reject lines enclosed at both top and bottom by horizontal panel
        // borders by tracing each lane along the slanted gutter trajectory.
        final topLaneCount = bestDL + bestDR - 1;
        var topBlocked = 0;
        for (var off = -bestDL + 1; off < bestDR; off++) {
          for (var i = 0; i < edgeH && box.y0 + i < topEnd; i++) {
            final x = (xTop + (dx * i / denom).round() + off).clamp(
              box.x0,
              box.x1 - 1,
            );
            if (grid[(box.y0 + i) * gridW + x] != 0) {
              topBlocked++;
              break;
            }
          }
        }
        var botBlocked = 0;
        final botStartI = math.max(0, botStart - box.y0);
        for (var off = -bestDL + 1; off < bestDR; off++) {
          for (var i = botStartI; i < h; i++) {
            final x = (xTop + (dx * i / denom).round() + off).clamp(
              box.x0,
              box.x1 - 1,
            );
            if (grid[(box.y0 + i) * gridW + x] != 0) {
              botBlocked++;
              break;
            }
          }
        }
        final isTopClosed = topBlocked * 2 > topLaneCount;
        final isBotClosed = botBlocked * 2 > topLaneCount;
        if (isTopClosed && isBotClosed) continue;

        var framedRows = 0;
        var thickBorderRows = 0;
        var maxFramedRun = 0;
        var curRun = 0;
        var gapAllowance = 0;
        for (var i = 0; i < h; i++) {
          final dl = dL[i];
          final dr = dR[i];
          final isFramed =
              dl >= 0 &&
              dr >= 0 &&
              (dl - bestDL).abs() <= 1 &&
              (dr - bestDR).abs() <= 1;
          if (isFramed) {
            framedRows++;
            if (!isWideCore) {
              final rowOff = (box.y0 + i) * gridW;
              final cx = xTop + (dx * i / denom).round();
              final leftX = cx - dl;
              final rightX = cx + dr;
              if (leftX > box.x0 &&
                  rightX + 1 < box.x1 &&
                  grid[rowOff + leftX - 1] != 0 &&
                  grid[rowOff + rightX + 1] != 0) {
                thickBorderRows++;
              }
            }
            curRun++;
            gapAllowance = 1;
            if (curRun > maxFramedRun) maxFramedRun = curRun;
          } else if (gapAllowance > 0 &&
              grid[(box.y0 + i) * gridW + (xTop + (dx * i / denom).round())] ==
                  0) {
            gapAllowance = 0;
          } else {
            curRun = 0;
            gapAllowance = 0;
          }
        }

        final framedRatio = framedRows / h;
        final whiteRatio = (isWideCore ? white3Rows : white2Rows) / h;
        final runRatio = maxFramedRun / h;
        final passes = isWideCore
            ? (framedRatio >= 0.65 &&
                runRatio >= 0.38 &&
                (whiteRatio >= 0.85 || framedRatio >= 0.74))
            : (framedRatio >= 0.78 &&
                whiteRatio >= 0.88 &&
                runRatio >= 0.34 &&
                thickBorderRows >= h * 0.35);
        if (passes) {
          final score = framedRatio + whiteRatio * 0.5 + runRatio * 0.3;
          if (best == null || score > best.score) {
            best = (
              xTop: xTop,
              xBot: xBot,
              bestDL: bestDL,
              bestDR: bestDR,
              score: score,
            );
          }
        }
      }
    }
  }

  if (best == null) return null;
  return (
    xTop: best.xTop,
    xBot: best.xBot,
    bestDL: best.bestDL,
    bestDR: best.bestDR,
  );
}

/// Detects a slanted (diagonal) horizontal gutter running from left to right
/// of [box], framed above and below by collinear diagonal panel borders.
///
/// Returns masked child `(grid, box)` pairs ordered top-to-bottom.
List<({Uint8List grid, _GridBox box})>? _findSlantedHorizontalSplit({
  required Uint8List grid,
  required int gridW,
  required _GridBox box,
  required int minPanelW,
  required int minPanelH,
  required int maxGutterH,
}) {
  final w = box.width;
  final h = box.height;
  if (h < minPanelH * 2 + 4 || w < minPanelW) return null;

  final denom = math.max(1, w - 1);
  final minSideH = (minPanelH * 0.65).round();
  final yMin = box.y0 + minSideH;
  final yMax = box.y1 - 1 - minSideH;
  if (yMax <= yMin) return null;

  final maxShift = math.min((h * 0.45).round(), (w * 0.70).round());
  if (maxShift < 3) return null;

  // Stage 1: precompute narrow-bounded-white masks on 16 evenly spaced sample
  // columns so open white sky and solid ink are rejected in O(1) per sample.
  const sampleCount = 16;
  final sampleI = Int32List(sampleCount);
  final sampleBoundedWhite = Uint8List(sampleCount * h);
  final sampleWhite = Uint8List(sampleCount * h);
  for (var k = 0; k < sampleCount; k++) {
    final i = ((k + 0.5) * w / sampleCount).floor().clamp(0, w - 1);
    sampleI[k] = i;
    final x = box.x0 + i;
    final maskOff = k * h;
    var y = 0;
    while (y < h) {
      if (grid[(box.y0 + y) * gridW + x] != 0) {
        y++;
        continue;
      }
      final start = y;
      while (y < h && grid[(box.y0 + y) * gridW + x] == 0) {
        sampleWhite[maskOff + y] = 1;
        y++;
      }
      final runLen = y - start;
      final isWideGutter = runLen >= 3 && runLen <= maxGutterH;
      final isThickBorderedNarrowGutter =
          runLen == 2 &&
          start >= 2 &&
          y + 1 < h &&
          grid[(box.y0 + start - 2) * gridW + x] != 0 &&
          grid[(box.y0 + y + 1) * gridW + x] != 0;
      if (start > 0 && y < h && (isWideGutter || isThickBorderedNarrowGutter)) {
        sampleBoundedWhite.fillRange(maskOff + start, maskOff + y, 1);
      }
    }
  }

  final coarseHits = <({int yLeft, int dy})>[];
  for (var yLeft = yMin; yLeft <= yMax; yLeft += 2) {
    for (var dy = -maxShift; dy <= maxShift; dy += 3) {
      if (dy.abs() < 3) continue;
      final yRight = yLeft + dy;
      if (yRight < yMin || yRight > yMax) continue;
      final yMid = (yLeft + yRight) * 0.5;
      if (yMid - box.y0 < minPanelH || box.y1 - yMid < minPanelH) continue;

      var whiteMisses = 0;
      var boundedMisses = 0;
      for (var k = 0; k < sampleCount; k++) {
        final ly = (yLeft + (dy * sampleI[k] / denom).round()) - box.y0;
        final maskOff = k * h;
        final isWhite =
            sampleWhite[maskOff + ly] != 0 ||
            (ly > 0 && sampleWhite[maskOff + ly - 1] != 0) ||
            (ly + 1 < h && sampleWhite[maskOff + ly + 1] != 0);
        if (!isWhite) {
          if (++whiteMisses > 4) break;
          if (++boundedMisses > 7) break;
          continue;
        }
        final isBounded =
            sampleBoundedWhite[maskOff + ly] != 0 ||
            (ly > 0 && sampleBoundedWhite[maskOff + ly - 1] != 0) ||
            (ly + 1 < h && sampleBoundedWhite[maskOff + ly + 1] != 0);
        if (!isBounded && ++boundedMisses > 7) break;
      }
      if (whiteMisses <= 4 && boundedMisses <= 7) {
        coarseHits.add((yLeft: yLeft, dy: dy));
      }
    }
  }

  if (coarseHits.isEmpty) return null;

  // Stage 2: 1px refinement with full-width border alignment & end-openness checks.
  final visited = <int>{};
  final dU = Int32List(w);
  final dD = Int32List(w);
  final dUCounts = Int32List(maxGutterH + 3);
  final dDCounts = Int32List(maxGutterH + 3);
  final edgeW = math.max(4, (w * 0.045).round());
  final leftEnd = math.min(box.x1, box.x0 + edgeW);
  final rightStart = math.max(box.x0, box.x1 - edgeW);

  ({int yLeft, int yRight, int bestDU, int bestDD, double score})? best;

  for (final hit in coarseHits) {
    final lMin = math.max(yMin, hit.yLeft - 1);
    final lMax = math.min(yMax, hit.yLeft + 1);
    final dMin = math.max(-maxShift, hit.dy - 2);
    final dMax = math.min(maxShift, hit.dy + 2);
    for (var yLeft = lMin; yLeft <= lMax; yLeft++) {
      for (var dy = dMin; dy <= dMax; dy++) {
        if (dy.abs() < 3) continue;
        final yRight = yLeft + dy;
        if (yRight < yMin || yRight > yMax) continue;
        final yMid = (yLeft + yRight) * 0.5;
        if (yMid - box.y0 < minPanelH || box.y1 - yMid < minPanelH) continue;
        final key = yLeft * 8192 + (dy + 4096);
        if (!visited.add(key)) continue;

        dUCounts.fillRange(0, dUCounts.length, 0);
        dDCounts.fillRange(0, dDCounts.length, 0);
        var white2Cols = 0;
        var white3Cols = 0;
        var validCols = 0;

        for (var i = 0; i < w; i++) {
          final x = box.x0 + i;
          final cy = yLeft + (dy * i / denom).round();
          if (grid[cy * gridW + x] != 0 || cy <= box.y0 || cy + 1 >= box.y1) {
            dU[i] = -1;
            dD[i] = -1;
            continue;
          }
          final upWhite = grid[(cy - 1) * gridW + x] == 0;
          final downWhite = grid[(cy + 1) * gridW + x] == 0;
          if (!upWhite && !downWhite) {
            dU[i] = -1;
            dD[i] = -1;
            continue;
          }
          white2Cols++;
          if (upWhite && downWhite) white3Cols++;
          final minUpY = math.max(box.y0, cy - maxGutterH);
          final maxDownY = math.min(box.y1 - 1, cy + maxGutterH);
          var upY = -1;
          for (var ry = cy - 1; ry >= minUpY; ry--) {
            if (grid[ry * gridW + x] != 0) {
              upY = ry;
              break;
            }
          }
          var downY = -1;
          for (var ry = cy + 1; ry <= maxDownY; ry++) {
            if (grid[ry * gridW + x] != 0) {
              downY = ry;
              break;
            }
          }
          if (upY >= 0 && downY >= 0 && (downY - upY - 1) <= maxGutterH) {
            final du = cy - upY;
            final dd = downY - cy;
            dU[i] = du;
            dD[i] = dd;
            dUCounts[du]++;
            dDCounts[dd]++;
            validCols++;
          } else {
            dU[i] = -1;
            dD[i] = -1;
          }
        }

        if (white2Cols < w * 0.72 || validCols < w * 0.58) {
          continue;
        }

        var bestDU = -1;
        var bestDUHits = 0;
        for (var k = 1; k <= maxGutterH; k++) {
          final hits = dUCounts[k - 1] + dUCounts[k] + dUCounts[k + 1];
          if (hits > bestDUHits ||
              (hits == bestDUHits &&
                  bestDU >= 0 &&
                  dUCounts[k] > dUCounts[bestDU])) {
            bestDUHits = hits;
            bestDU = k;
          }
        }

        var bestDD = -1;
        var bestDDHits = 0;
        for (var k = 1; k <= maxGutterH; k++) {
          final hits = dDCounts[k - 1] + dDCounts[k] + dDCounts[k + 1];
          if (hits > bestDDHits ||
              (hits == bestDDHits &&
                  bestDD >= 0 &&
                  dDCounts[k] > dDCounts[bestDD])) {
            bestDDHits = hits;
            bestDD = k;
          }
        }

        final gapH = bestDU + bestDD - 1;
        if (bestDU < 1 || bestDD < 1 || gapH < 2 || gapH > maxGutterH) continue;
        // Standard (>= 3px) gutters require a 3px-tall white core so periodic
        // diagonal hatching lines cannot pass. Narrow (2px) gutters require
        // higher continuity plus >= 2px-thick solid borders on both sides.
        final isWideCore = white3Cols >= w * 0.72;
        if (!isWideCore && (gapH > 4 || white2Cols < w * 0.88)) continue;

        // Reject lines enclosed at both left and right by vertical panel
        // borders by tracing each lane along the slanted gutter trajectory.
        final laneCount = bestDU + bestDD - 1;
        var leftBlocked = 0;
        for (var off = -bestDU + 1; off < bestDD; off++) {
          for (var i = 0; i < edgeW && box.x0 + i < leftEnd; i++) {
            final y = (yLeft + (dy * i / denom).round() + off).clamp(
              box.y0,
              box.y1 - 1,
            );
            if (grid[y * gridW + (box.x0 + i)] != 0) {
              leftBlocked++;
              break;
            }
          }
        }
        var rightBlocked = 0;
        final rightStartI = math.max(0, rightStart - box.x0);
        for (var off = -bestDU + 1; off < bestDD; off++) {
          for (var i = rightStartI; i < w; i++) {
            final y = (yLeft + (dy * i / denom).round() + off).clamp(
              box.y0,
              box.y1 - 1,
            );
            if (grid[y * gridW + (box.x0 + i)] != 0) {
              rightBlocked++;
              break;
            }
          }
        }
        final isLeftClosed = leftBlocked * 2 > laneCount;
        final isRightClosed = rightBlocked * 2 > laneCount;
        if (isLeftClosed && isRightClosed) continue;

        var framedCols = 0;
        var thickBorderCols = 0;
        var maxFramedRun = 0;
        var curRun = 0;
        var gapAllowance = 0;
        for (var i = 0; i < w; i++) {
          final du = dU[i];
          final dd = dD[i];
          final isFramed =
              du >= 0 &&
              dd >= 0 &&
              (du - bestDU).abs() <= 1 &&
              (dd - bestDD).abs() <= 1;
          if (isFramed) {
            framedCols++;
            if (!isWideCore) {
              final x = box.x0 + i;
              final cy = yLeft + (dy * i / denom).round();
              final upY = cy - du;
              final downY = cy + dd;
              if (upY > box.y0 &&
                  downY + 1 < box.y1 &&
                  grid[(upY - 1) * gridW + x] != 0 &&
                  grid[(downY + 1) * gridW + x] != 0) {
                thickBorderCols++;
              }
            }
            curRun++;
            gapAllowance = 1;
            if (curRun > maxFramedRun) maxFramedRun = curRun;
          } else if (gapAllowance > 0 &&
              grid[(yLeft + (dy * i / denom).round()) * gridW + (box.x0 + i)] ==
                  0) {
            gapAllowance = 0;
          } else {
            curRun = 0;
            gapAllowance = 0;
          }
        }

        final framedRatio = framedCols / w;
        final whiteRatio = (isWideCore ? white3Cols : white2Cols) / w;
        final runRatio = maxFramedRun / w;
        final passes = isWideCore
            ? (framedRatio >= 0.65 &&
                runRatio >= 0.38 &&
                (whiteRatio >= 0.85 || framedRatio >= 0.74))
            : (framedRatio >= 0.78 &&
                whiteRatio >= 0.88 &&
                runRatio >= 0.34 &&
                thickBorderCols >= w * 0.35);
        if (passes) {
          final score = framedRatio + whiteRatio * 0.5 + runRatio * 0.3;
          if (best == null || score > best.score) {
            best = (
              yLeft: yLeft,
              yRight: yRight,
              bestDU: bestDU,
              bestDD: bestDD,
              score: score,
            );
          }
        }
      }
    }
  }

  if (best == null) return null;

  final topGrid = Uint8List.fromList(grid);
  final botGrid = Uint8List.fromList(grid);
  final dy = best.yRight - best.yLeft;
  for (var i = 0; i < w; i++) {
    final x = box.x0 + i;
    final cy = best.yLeft + (dy * i / denom).round();
    final topEnd = (cy - best.bestDU + 1).clamp(box.y0, box.y1);
    final botStart = (cy + best.bestDD).clamp(box.y0, box.y1);
    for (var y = topEnd; y < box.y1; y++) {
      topGrid[y * gridW + x] = 0;
    }
    for (var y = box.y0; y < botStart; y++) {
      botGrid[y * gridW + x] = 0;
    }
  }

  final topMaxY = math
      .max(best.yLeft - best.bestDU + 1, best.yRight - best.bestDU + 1)
      .clamp(box.y0 + 1, box.y1);
  final botMinY = math
      .min(best.yLeft + best.bestDD, best.yRight + best.bestDD)
      .clamp(box.y0, box.y1 - 1);

  return [
    (grid: topGrid, box: _GridBox(box.x0, box.y0, box.x1, topMaxY)),
    (grid: botGrid, box: _GridBox(box.x0, botMinY, box.x1, box.y1)),
  ];
}


/// Read vertical strips from right to left. Use the gap between panel
/// centers so uneven borders and offset title panels still group together.
List<PanelRect> fourKomaOrder(List<PanelRect> panels) {
  if (panels.length < 2) return panels;
  final byX = [...panels]..sort((a, b) => b.centerX.compareTo(a.centerX));
  final result = <PanelRect>[];
  final column = <PanelRect>[];
  for (final panel in byX) {
    if (column.isNotEmpty && column.last.centerX - panel.centerX > 0.2) {
      column.sort((a, b) => a.top.compareTo(b.top));
      result.addAll(column);
      column.clear();
    }
    column.add(panel);
  }
  column.sort((a, b) => a.top.compareTo(b.top));
  return result..addAll(column);
}
