// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tsumiru/src/features/manga_book/presentation/reader/guided/panel_detector.dart';

Uint8List _createWhitePage(int width, int height) {
  final rgba = Uint8List(width * height * 4);
  rgba.fillRange(0, rgba.length, 255);
  return rgba;
}

/// Paints a dark ink panel rectangle onto a white manga page RGBA buffer.
void _drawPanelBox(
  Uint8List rgba,
  int pageWidth, {
  required int left,
  required int top,
  required int right,
  required int bottom,
}) {
  for (var y = top; y < bottom; y++) {
    for (var x = left; x < right; x++) {
      final isBorder =
          x < left + 4 || x >= right - 4 || y < top + 4 || y >= bottom - 4;
      final isInteriorInk = ((x + y) % 5 == 0) || ((x * 3 + y) % 7 == 0);
      final v = (isBorder || isInteriorInk) ? 20 : 250;
      final idx = (y * pageWidth + x) * 4;
      rgba[idx] = v;
      rgba[idx + 1] = v;
      rgba[idx + 2] = v;
      rgba[idx + 3] = 255;
    }
  }
}

void main() {
  group('detectMangaPanels', () {
    test(
      'orders panels right-to-left within each tier and top-to-bottom across tiers',
      () {
        const w = 400;
        const h = 600;
        final rgba = _createWhitePage(w, h);

        // Top-Right panel (Panel 1 in RTL)
        _drawPanelBox(rgba, w, left: 215, top: 30, right: 375, bottom: 275);
        // Top-Left panel (Panel 2 in RTL)
        _drawPanelBox(rgba, w, left: 25, top: 30, right: 185, bottom: 275);
        // Bottom-Right panel (Panel 3 in RTL)
        _drawPanelBox(rgba, w, left: 200, top: 315, right: 375, bottom: 565);
        // Bottom-Left panel (Panel 4 in RTL)
        _drawPanelBox(rgba, w, left: 25, top: 315, right: 165, bottom: 565);

        final rtlPanels = detectMangaPanels(rgba, w, h, rightToLeft: true);
        expect(rtlPanels.length, 4);

        // Panel 0: Top-Right (centerX > 0.5, centerY < 0.5)
        expect(rtlPanels[0].centerX, greaterThan(0.5));
        expect(rtlPanels[0].centerY, lessThan(0.5));

        // Panel 1: Top-Left (centerX < 0.5, centerY < 0.5)
        expect(rtlPanels[1].centerX, lessThan(0.5));
        expect(rtlPanels[1].centerY, lessThan(0.5));

        // Panel 2: Bottom-Right (centerX > 0.5, centerY > 0.5)
        expect(rtlPanels[2].centerX, greaterThan(0.5));
        expect(rtlPanels[2].centerY, greaterThan(0.5));

        // Panel 3: Bottom-Left (centerX < 0.5, centerY > 0.5)
        expect(rtlPanels[3].centerX, lessThan(0.5));
        expect(rtlPanels[3].centerY, greaterThan(0.5));

        // Verify Left-to-Right ordering reverses horizontal panel order per tier.
        final ltrPanels = detectMangaPanels(rgba, w, h, rightToLeft: false);
        expect(ltrPanels.length, 4);
        expect(ltrPanels[0].centerX, lessThan(0.5));
        expect(ltrPanels[0].centerY, lessThan(0.5));
        expect(ltrPanels[1].centerX, greaterThan(0.5));
        expect(ltrPanels[1].centerY, lessThan(0.5));
      },
    );

    test('falls back to single full-page panel on solid splash art', () {
      const w = 300;
      const h = 450;
      final splash = _createWhitePage(w, h);
      _drawPanelBox(splash, w, left: 10, top: 10, right: 290, bottom: 440);

      final panels = detectMangaPanels(splash, w, h, rightToLeft: true);
      expect(panels.length, 1);
    });

    test('detects speech-bubble-bridged horizontal and vertical gutters', () {
      const w = 400;
      const h = 600;
      final rgba = _createWhitePage(w, h);

      // Top panel (y: 25..285)
      _drawPanelBox(rgba, w, left: 25, top: 25, right: 375, bottom: 285);
      // Bottom panel (y: 300..575)
      _drawPanelBox(rgba, w, left: 25, top: 300, right: 375, bottom: 575);
      // Speech bubble / character pop-out bridging the gutter on the right 28% (x: 270..375, y: 265..325)
      _drawPanelBox(rgba, w, left: 270, top: 265, right: 375, bottom: 325);

      final panels = detectMangaPanels(rgba, w, h, rightToLeft: true);
      expect(panels.length, 2);
      expect(panels[0].centerY, lessThan(0.5));
      expect(panels[1].centerY, greaterThan(0.5));
    });

    test(
      'does not split a single open-sky panel beneath a floating speech bubble',
      () {
        const w = 400;
        const h = 600;
        final rgba = _createWhitePage(w, h);

        // Floating speech bubble in the upper-right over open white sky (no full-width horizontal border below it).
        _drawPanelBox(rgba, w, left: 260, top: 40, right: 370, bottom: 220);

        // Lower half illustration with left/right/bottom panel borders and interior art, but open top sky.
        _drawPanelBox(rgba, w, left: 25, top: 290, right: 375, bottom: 575);
        // Erase the top border of the lower illustration so it represents open sky above a character/carriage.
        for (var y = 290; y < 296; y++) {
          for (var x = 29; x < 371; x++) {
            final idx = (y * w + x) * 4;
            rgba[idx] = 255;
            rgba[idx + 1] = 255;
            rgba[idx + 2] = 255;
          }
        }

        final panels = detectMangaPanels(rgba, w, h, rightToLeft: true);
        expect(panels.length, 1);
      },
    );

    test(
      'detects narrow full-width middle panel above two side-by-side bottom panels',
      () {
        const w = 400;
        const h = 600;
        final rgba = _createWhitePage(w, h);

        // Panel 1: Tall top panel (y: 15..335)
        _drawPanelBox(rgba, w, left: 25, top: 15, right: 375, bottom: 335);
        // Panel 2: Narrow full-width middle strip (~9.5% of page height, y: 345..402)
        _drawPanelBox(rgba, w, left: 25, top: 345, right: 375, bottom: 402);
        // Panel 3: Bottom-Right panel (x: 245..375, y: 412..580)
        _drawPanelBox(rgba, w, left: 245, top: 412, right: 375, bottom: 580);
        // Panel 4: Bottom-Left panel (x: 25..235, y: 412..580)
        _drawPanelBox(rgba, w, left: 25, top: 412, right: 235, bottom: 580);

        final panels = detectMangaPanels(rgba, w, h, rightToLeft: true);
        expect(panels.length, 4);
        // Panel 1: top full-width
        expect(panels[0].width, greaterThan(0.8));
        expect(panels[0].centerY, lessThan(0.35));
        // Panel 2: middle full-width strip
        expect(panels[1].width, greaterThan(0.8));
        expect(panels[1].centerY, greaterThan(0.55));
        expect(panels[1].centerY, lessThan(0.70));
        // Panel 3: bottom-right
        expect(panels[2].centerX, greaterThan(0.55));
        expect(panels[2].centerY, greaterThan(0.75));
        // Panel 4: bottom-left
        expect(panels[3].centerX, lessThan(0.45));
        expect(panels[3].centerY, greaterThan(0.75));
      },
    );

    test(
      'detects horizontal gutter bridged in multiple places by speech bubbles',
      () {
        const w = 400;
        const h = 600;
        final rgba = _createWhitePage(w, h);

        // Top narrow panel (y: 30..140)
        _drawPanelBox(rgba, w, left: 25, top: 30, right: 375, bottom: 140);
        // Middle tall panel (y: 148..430)
        _drawPanelBox(rgba, w, left: 25, top: 148, right: 375, bottom: 430);
        // Bottom-Right panel (x: 185..375, y: 440..575)
        _drawPanelBox(rgba, w, left: 185, top: 440, right: 375, bottom: 575);
        // Bottom-Left panel (x: 25..175, y: 440..575)
        _drawPanelBox(rgba, w, left: 25, top: 440, right: 175, bottom: 575);

        // Three speech bubbles bridging the top-to-middle horizontal gutter (y: 140..148)
        // leaving 4 collinear horizontal border runs each ~14% of width (~56% total framed width).
        _drawPanelBox(rgba, w, left: 75, top: 125, right: 125, bottom: 165);
        _drawPanelBox(rgba, w, left: 175, top: 125, right: 225, bottom: 165);
        _drawPanelBox(rgba, w, left: 275, top: 125, right: 325, bottom: 165);

        final panels = detectMangaPanels(rgba, w, h, rightToLeft: true);
        expect(panels.length, 4);
        // Panel 1: top narrow panel
        expect(panels[0].centerY, lessThan(0.20));
        expect(panels[0].width, greaterThan(0.8));
        // Panel 2: middle tall panel
        expect(panels[1].centerY, greaterThan(0.35));
        expect(panels[1].centerY, lessThan(0.60));
      },
    );

    test(
      'detects small cut-in inset panel inside the lower-left of a larger panel',
      () {
        const w = 400;
        const h = 600;
        final rgba = _createWhitePage(w, h);

        // Top panel (y: 25..235)
        _drawPanelBox(rgba, w, left: 32, top: 25, right: 368, bottom: 235);
        // Bottom large panel (Panel 2, x: 32..368, y: 245..585)
        _drawPanelBox(rgba, w, left: 32, top: 245, right: 368, bottom: 585);

        // Carve out a small inset panel on the lower-left of the large bottom panel
        // bleeding out to the left margin (x: 0..170, y: 450..555):
        for (var y = 450; y < 555; y++) {
          for (var x = 0; x < 176; x++) {
            final isTopOrBotBorder = x < 170 && (y < 454 || y >= 551);
            final isLowerArt =
                x >= 20 &&
                x < 165 &&
                y >= 485 &&
                y < 545 &&
                (x % 3 == 0 && y % 3 == 0);
            final v = (isTopOrBotBorder || isLowerArt) ? 20 : 255;
            final idx = (y * w + x) * 4;
            rgba[idx] = v;
            rgba[idx + 1] = v;
            rgba[idx + 2] = v;
            rgba[idx + 3] = 255;
          }
        }

        final panels = detectMangaPanels(rgba, w, h, rightToLeft: true);
        expect(panels.length, 3);
        // Panel 1: top panel
        expect(panels[0].centerY, lessThan(0.35));
        // Panel 2: large bottom panel
        expect(panels[1].width, greaterThan(0.75));
        expect(panels[1].centerY, greaterThan(0.55));
        // Panel 3: small inset panel inside the lower-left of Panel 2
        expect(panels[2].left, lessThan(0.05));
        expect(panels[2].right, lessThan(0.50));
        expect(panels[2].top, greaterThan(0.70));
        expect(panels[2].bottom, lessThan(0.96));
      },
    );

    test(
      'detects floating 4-sided bordered inset panel inside an open tier',
      () {
        const w = 400;
        const h = 600;
        final rgba = _createWhitePage(w, h);

        // Top panel (y: 25..185)
        _drawPanelBox(rgba, w, left: 30, top: 25, right: 370, bottom: 185);

        // Middle open-background tier (y: 200..410):
        // Artwork on the left and extending underneath the floating inset panel
        for (var y = 210; y < 410; y++) {
          for (var x = 25; x < 315; x++) {
            final inLeftArt = x < 245 && y < 405;
            final inUnderInsetArt = x >= 245 && y >= 360 && y < 405;
            final isBaseline = y >= 407;
            final isInk =
                isBaseline ||
                ((inLeftArt || inUnderInsetArt) && ((x + y) % 5 == 0));
            if (isInk) {
              final idx = (y * w + x) * 4;
              rgba[idx] = 20;
              rgba[idx + 1] = 20;
              rgba[idx + 2] = 20;
              rgba[idx + 3] = 255;
            }
          }
        }
        // Floating 4-sided bordered inset panel in the upper-right of the tier
        _drawPanelBox(rgba, w, left: 265, top: 200, right: 370, bottom: 345);

        // Bottom panel (y: 430..580)
        _drawPanelBox(rgba, w, left: 30, top: 430, right: 370, bottom: 580);

        final panels = detectMangaPanels(rgba, w, h, rightToLeft: true);
        expect(panels.length, 4);
        // Panel 1: top panel
        expect(panels[0].centerY, lessThan(0.32));
        // Panel 2: upper-right floating inset panel (read first in RTL)
        expect(panels[1].centerX, greaterThan(0.65));
        expect(panels[1].bottom, lessThan(0.62));
        // Panel 3: remaining open-background panel trimmed to exclude the inset
        expect(panels[2].centerX, lessThan(0.55));
        expect(panels[2].bottom, greaterThan(0.65));
        // Panel 4: bottom panel
        expect(panels[3].centerY, greaterThan(0.75));
      },
    );

    test('splits slanted vertical gutter and nested left-column panels', () {
      const w = 400;
      const h = 600;
      final rgba = _createWhitePage(w, h);

      // Panel 1: full-width top panel (y: 25..205)
      _drawPanelBox(rgba, w, left: 28, top: 25, right: 372, bottom: 205);

      // Bottom tier (y: 215..570) divided by a slanted vertical gutter tilting
      // from x=165 at y=215 to x=195 at y=570, with a horizontal gutter on the
      // left side at y=388..398 splitting the left column into 2 panels.
      for (var y = 215; y < 570; y++) {
        final t = (y - 215) / (570 - 215);
        final gutterCenter = (165 + 30 * t).round();
        final leftMaxX = gutterCenter - 4;
        final rightMinX = gutterCenter + 4;
        for (var x = 28; x < 372; x++) {
          // Leave slanted vertical gutter white
          if (x >= leftMaxX && x < rightMinX) continue;
          // Leave horizontal gutter on the left column white
          if (x < leftMaxX && y >= 388 && y < 398) continue;

          bool isBorder;
          if (x < leftMaxX) {
            final inTopLeft = y < 388;
            isBorder =
                x < 32 ||
                x >= leftMaxX - 3 ||
                (inTopLeft
                    ? (y < 219 || y >= 385)
                    : (y < 401 || y >= 566));
          } else {
            isBorder =
                x < rightMinX + 3 ||
                x >= 368 ||
                y < 219 ||
                y >= 566;
          }
          final isInk =
              isBorder || ((x + y) % 5 == 0) || ((x * 3 + y) % 7 == 0);
          final v = isInk ? 20 : 250;
          final idx = (y * w + x) * 4;
          rgba[idx] = v;
          rgba[idx + 1] = v;
          rgba[idx + 2] = v;
          rgba[idx + 3] = 255;
        }
      }

      final panels = detectMangaPanels(rgba, w, h, rightToLeft: true);
      expect(panels.length, 4);
      // Panel 1: top panel
      expect(panels[0].centerY, lessThan(0.30));
      // Panel 2: tall right panel (read first in RTL)
      expect(panels[1].centerX, greaterThan(0.60));
      expect(panels[1].height, greaterThan(0.50));
      // Panel 3: top-left panel
      expect(panels[2].centerX, lessThan(0.40));
      expect(panels[2].centerY, lessThan(0.55));
      // Panel 4: bottom-left panel
      expect(panels[3].centerX, lessThan(0.40));
      expect(panels[3].centerY, greaterThan(0.70));
    });

    test('splits slanted horizontal gutter', () {
      const w = 400;
      const h = 600;
      final rgba = _createWhitePage(w, h);

      // Two panels separated by a diagonal horizontal gutter tilting from
      // y=260 at x=28 to y=340 at x=372.
      for (var x = 28; x < 372; x++) {
        final t = (x - 28) / (372 - 28);
        final gutterCenter = (260 + 80 * t).round();
        final topMaxY = gutterCenter - 4;
        final botMinY = gutterCenter + 4;
        for (var y = 30; y < 570; y++) {
          if (y >= topMaxY && y < botMinY) continue;
          final isTop = y < topMaxY;
          final isBorder =
              x < 32 ||
              x >= 368 ||
              (isTop
                  ? (y < 34 || y >= topMaxY - 3)
                  : (y < botMinY + 3 || y >= 566));
          final isInk =
              isBorder || ((x + y) % 5 == 0) || ((x * 3 + y) % 7 == 0);
          final v = isInk ? 20 : 250;
          final idx = (y * w + x) * 4;
          rgba[idx] = v;
          rgba[idx + 1] = v;
          rgba[idx + 2] = v;
          rgba[idx + 3] = 255;
        }
      }

      final panels = detectMangaPanels(rgba, w, h, rightToLeft: true);
      expect(panels.length, 2);
      expect(panels[0].centerY, lessThan(0.40));
      expect(panels[1].centerY, greaterThan(0.60));
    });

    test(
      'detects narrow 2px slanted vertical gutter without slicing tall right panel',
      () {
        const w = 422;
        const h = 600;
        final rgba = _createWhitePage(w, h);

        // Top tier (y: 20..420) split by a narrow 2px-wide slanted vertical gutter
        // tilting from x=144 at y=20 to x=184 at y=420, flanked by solid 3px
        // borders, with a horizontal gutter on the left column at y=180..190.
        for (var y = 20; y < 420; y++) {
          final t = (y - 20) / (420 - 20);
          final leftMaxX = (143 + 40 * t).round();
          final rightMinX = leftMaxX + 2;
          for (var x = 30; x < 392; x++) {
            // Narrow 2px slanted vertical gutter
            if (x >= leftMaxX && x < rightMinX) continue;
            // Horizontal gutter on the left column only
            if (x < leftMaxX && y >= 180 && y < 190) continue;

            bool isBorder;
            if (x < leftMaxX) {
              final inTopLeft = y < 180;
              isBorder =
                  x < 33 ||
                  x >= leftMaxX - 3 ||
                  (inTopLeft
                      ? (y < 23 || y >= 177)
                      : (y < 193 || y >= 417));
            } else {
              isBorder =
                  x < rightMinX + 3 ||
                  x >= 389 ||
                  y < 23 ||
                  y >= 417;
            }
            final isInk =
                isBorder || ((x + y) % 5 == 0) || ((x * 3 + y) % 7 == 0);
            final v = isInk ? 20 : 250;
            final idx = (y * w + x) * 4;
            rgba[idx] = v;
            rgba[idx + 1] = v;
            rgba[idx + 2] = v;
            rgba[idx + 3] = 255;
          }
        }

        // Bottom full-width panel (y: 430..570)
        _drawPanelBox(rgba, w, left: 30, top: 430, right: 392, bottom: 570);

        final panels = detectMangaPanels(rgba, w, h, rightToLeft: true);
        expect(panels.length, 4);
        // Panel 1: full tall right panel (must NOT be split at y=180)
        expect(panels[0].centerX, greaterThan(0.60));
        expect(panels[0].height, greaterThan(0.60));
        // Panel 2: top-left panel
        expect(panels[1].centerX, lessThan(0.40));
        expect(panels[1].centerY, lessThan(0.30));
        // Panel 3: middle-left panel
        expect(panels[2].centerX, lessThan(0.40));
        expect(panels[2].centerY, greaterThan(0.40));
        expect(panels[2].centerY, lessThan(0.70));
        // Panel 4: bottom full-width panel
        expect(panels[3].width, greaterThan(0.80));
        expect(panels[3].centerY, greaterThan(0.75));
      },
    );

    test(
      'detects narrow vertical panel (~14.5% width) in a 3-panel bottom tier',
      () {
        const w = 422;
        const h = 600;
        final rgba = _createWhitePage(w, h);

        // Top full-width panel (y: 30..360)
        _drawPanelBox(rgba, w, left: 30, top: 30, right: 392, bottom: 360);
        // Bottom tier (y: 375..565) with 3 side-by-side panels:
        // Far-right panel (Panel 2 in RTL, x: 264..392)
        _drawPanelBox(rgba, w, left: 264, top: 375, right: 392, bottom: 565);
        // Narrow middle-right panel (~14.7% page width, Panel 3 in RTL, x: 198..260)
        _drawPanelBox(rgba, w, left: 198, top: 375, right: 260, bottom: 565);
        // Left panel (Panel 4 in RTL, x: 30..192)
        _drawPanelBox(rgba, w, left: 30, top: 375, right: 192, bottom: 565);

        final panels = detectMangaPanels(rgba, w, h, rightToLeft: true);
        expect(panels.length, 4);
        // Panel 1: top full-width
        expect(panels[0].centerY, lessThan(0.40));
        // Panel 2: bottom-right
        expect(panels[1].centerX, greaterThan(0.70));
        expect(panels[1].centerY, greaterThan(0.70));
        // Panel 3: narrow middle-right vertical panel
        expect(panels[2].centerX, greaterThan(0.48));
        expect(panels[2].centerX, lessThan(0.62));
        expect(panels[2].centerY, greaterThan(0.70));
        // Panel 4: bottom-left
        expect(panels[3].centerX, lessThan(0.35));
        expect(panels[3].centerY, greaterThan(0.70));
      },
    );

    test(
      'keeps tall right panel intact across asymmetric slanted vertical gutter when left horizontal gutter passes page midpoint',
      () {
        const w = 422;
        const h = 600;
        final rgba = _createWhitePage(w, h);

        // Draw top tier (x: 35..387, y: 35..244) with a slanted vertical gutter
        // from x=237 (top) to x=251 (bottom) (~60% left, ~40% right).
        void paintPixel(int x, int y, int v) {
          if (x < 0 || x >= w || y < 0 || y >= h) return;
          final idx = (y * w + x) * 4;
          rgba[idx] = v;
          rgba[idx + 1] = v;
          rgba[idx + 2] = v;
          rgba[idx + 3] = 255;
        }

        // Fill top tier interior & outer borders, then carve gutters cleanly.
        _drawPanelBox(rgba, w, left: 35, top: 35, right: 387, bottom: 244);

        // Carve slanted vertical gutter (width 5px) with crisp 3px borders on both sides.
        for (var y = 35; y < 244; y++) {
          final cx = 239 + ((249 - 239) * (y - 35) / (244 - 35)).round();
          for (var dx = -5; dx <= -3; dx++) {
            paintPixel(cx + dx, y, 20);
          }
          for (var dx = -2; dx <= 2; dx++) {
            paintPixel(cx + dx, y, 255);
          }
          for (var dx = 3; dx <= 5; dx++) {
            paintPixel(cx + dx, y, 20);
          }
        }

        // Carve horizontal gutter ONLY on the left of the slanted divider (y: 143..149).
        for (var y = 140; y <= 151; y++) {
          final cx = 239 + ((249 - 239) * (y - 35) / (244 - 35)).round();
          final leftStop = cx - 2;
          for (var x = 35; x < leftStop; x++) {
            if (y < 143 || y >= 149) {
              paintPixel(x, y, 20);
            } else {
              paintPixel(x, y, 255);
            }
          }
        }

        // Carve vertical gutter between the two lower-left panels (x: 128..134, y: 149..244).
        for (var y = 149; y < 244; y++) {
          for (var x = 125; x <= 136; x++) {
            if (x < 128 || x >= 134) {
              paintPixel(x, y, 20);
            } else {
              paintPixel(x, y, 255);
            }
          }
        }

        // Bottom full-width panel (y: 256..565)
        _drawPanelBox(rgba, w, left: 35, top: 256, right: 387, bottom: 565);

        final panels = detectMangaPanels(rgba, w, h, rightToLeft: true);
        expect(panels.length, 5, reason: 'panels=$panels');

        // Panel 1 (RTL): ONE tall undivided right panel spanning full top tier height.
        expect(panels[0].left, greaterThan(0.50));
        expect(panels[0].top, lessThan(0.08));
        expect(panels[0].bottom, greaterThan(0.39));

        // Panel 2: top-left
        expect(panels[1].centerX, lessThan(0.50));
        expect(panels[1].centerY, lessThan(0.25));

        // Panel 3: mid-center-left
        expect(panels[2].centerX, greaterThan(0.32));
        expect(panels[2].centerX, lessThan(0.60));
        expect(panels[2].centerY, greaterThan(0.25));
        expect(panels[2].centerY, lessThan(0.45));

        // Panel 4: mid-far-left
        expect(panels[3].centerX, lessThan(0.32));
        expect(panels[3].centerY, greaterThan(0.25));
        expect(panels[3].centerY, lessThan(0.45));

        // Panel 5: bottom tier
        expect(panels[4].centerY, greaterThan(0.60));
      },
    );

    test(
      'detects margin-recessed top-corner framed panels flanking a full-bleed foreground character',
      () {
        const w = 422;
        const h = 600;
        final rgba = _createWhitePage(w, h);

        void paintPixel(int x, int y, int v) {
          if (x < 0 || x >= w || y < 0 || y >= h) return;
          final idx = (y * w + x) * 4;
          rgba[idx] = v;
          rgba[idx + 1] = v;
          rgba[idx + 2] = v;
          rgba[idx + 3] = 255;
        }

        void paintArtRect(int left, int top, int right, int bottom) {
          for (var y = top; y < bottom; y++) {
            for (var x = left; x < right; x++) {
              final isArt = ((x + y) % 5 == 0) || ((x * 3 + y) % 7 == 0);
              paintPixel(x, y, isArt ? 20 : 250);
            }
          }
        }

        // Top full-width panel (y: 35..242)
        _drawPanelBox(rgba, w, left: 35, top: 35, right: 387, bottom: 242);

        // Lower full-bleed panel (y: 250..600) with continuous borderless artwork:
        // 1. Full-bleed lower/right background art (bleeds to x=0, x=w, y=h)
        paintArtRect(0, 495, w, h);
        paintArtRect(220, 388, w, h);
        // 2. Central foreground character standing seamlessly from y=250 to y=600 (x: 136..226)
        paintArtRect(136, 250, 226, h);

        // 3. Top-Right margin-recessed corner panel (x: 228..387, y: 256..378)
        //    with slanted bottom border from (228, 366) to (387, 378) and white gutter below.
        for (var x = 228; x < 387; x++) {
          final botY = 366 + ((378 - 366) * (x - 228) / (387 - 228)).round();
          for (var y = 256; y <= botY + 8; y++) {
            if (y > botY) {
              paintPixel(x, y, 255);
            } else {
              final isBorder =
                  y < 260 || y >= botY - 2 || x < 231 || x >= 384;
              final isArt = ((x + y) % 5 == 0) || ((x * 3 + y) % 7 == 0);
              paintPixel(x, y, (isBorder || isArt) ? 20 : 250);
            }
          }
        }

        // 4. Top-Left margin-recessed corner panel (x: 35..130, y: 256..487)
        //    with slanted bottom border from (35, 478) to (130, 487) and white gutter below.
        for (var x = 35; x < 130; x++) {
          final botY = 478 + ((487 - 478) * (x - 35) / (130 - 35)).round();
          for (var y = 256; y <= botY + 8; y++) {
            if (y > botY) {
              paintPixel(x, y, 255);
            } else {
              final isBorder =
                  y < 260 || y >= botY - 2 || x < 38 || x >= 127;
              final isArt = ((x + y) % 5 == 0) || ((x * 3 + y) % 7 == 0);
              paintPixel(x, y, (isBorder || isArt) ? 20 : 250);
            }
          }
        }

        final panels = detectMangaPanels(rgba, w, h, rightToLeft: true);
        expect(panels.length, 4, reason: 'panels=$panels');

        // Panel 1: top full-width
        expect(panels[0].centerY, lessThan(0.35));

        // Panel 2 (RTL): Top-Right margin-recessed corner panel
        expect(panels[1].left, greaterThan(0.50));
        expect(panels[1].right, lessThan(0.95));
        expect(panels[1].bottom, lessThan(0.70));

        // Panel 3 (RTL): Main full-bleed center/background lower panel
        expect(panels[2].left, lessThan(0.05));
        expect(panels[2].right, greaterThan(0.95));
        expect(panels[2].bottom, greaterThan(0.95));

        // Panel 4 (RTL): Top-Left margin-recessed corner panel
        expect(panels[3].left, greaterThan(0.05));
        expect(panels[3].right, lessThan(0.40));
        expect(panels[3].bottom, lessThan(0.88));
      },
    );

    test(
      'splits tall full-bleed right panel abutting flush against two stacked left panels',
      () {
        const w = 422;
        const h = 600;
        final rgba = _createWhitePage(w, h);

        void paintPixel(int x, int y, int v) {
          if (x < 0 || x >= w || y < 0 || y >= h) return;
          final idx = (y * w + x) * 4;
          rgba[idx] = v;
          rgba[idx + 1] = v;
          rgba[idx + 2] = v;
          rgba[idx + 3] = 255;
        }

        // Top full-width panel (y: 35..209)
        _drawPanelBox(rgba, w, left: 35, top: 35, right: 387, bottom: 209);

        // Tall right full-bleed panel (x: 182..422, y: 216..600) abutting
        // directly at x=181..182 with zero white vertical gutter.
        for (var y = 216; y < h; y++) {
          for (var x = 182; x < w; x++) {
            final isBorder = x <= 183;
            final isArt = ((x + y) % 3 == 0) || ((x * 2 + y) % 5 == 0);
            paintPixel(x, y, (isBorder || isArt) ? 20 : 250);
          }
        }

        // Upper-left stacked panel (x: 35..182, y: 216..404) with flush right border at x=181
        _drawPanelBox(rgba, w, left: 35, top: 216, right: 182, bottom: 404);

        // Lower-left smaller stacked panel (x: 35..182, y: 412..562) above a white bottom margin
        _drawPanelBox(rgba, w, left: 35, top: 412, right: 182, bottom: 562);

        final panels = detectMangaPanels(rgba, w, h, rightToLeft: true);
        expect(panels.length, 4, reason: 'panels=$panels');

        // Panel 1: top full-width tier
        expect(panels[0].centerY, lessThan(0.25));

        // Panel 2 (RTL): tall full-bleed right panel spanning y=0.35..1.00
        expect(panels[1].left, greaterThan(0.40));
        expect(panels[1].right, greaterThan(0.95));
        expect(panels[1].top, lessThan(0.38));
        expect(panels[1].bottom, greaterThan(0.95));

        // Panel 3 (RTL): upper-left stacked panel
        expect(panels[2].right, lessThan(0.47));
        expect(panels[2].top, lessThan(0.38));
        expect(panels[2].bottom, lessThan(0.71));

        // Panel 4 (RTL): lower-left smaller stacked panel above white bottom margin
        expect(panels[3].right, lessThan(0.47));
        expect(panels[3].top, greaterThan(0.65));
        expect(panels[3].bottom, lessThan(0.97));
      },
    );

    test(
      'splits flush framed panel abutting borderless adjacent panel with zero gutter',
      () {
        const w = 392;
        const h = 600;
        final rgba = _createWhitePage(w, h);

        void paintPixel(int x, int y, int v) {
          if (x < 0 || x >= w || y < 0 || y >= h) return;
          final idx = (y * w + x) * 4;
          rgba[idx] = v;
          rgba[idx + 1] = v;
          rgba[idx + 2] = v;
          rgba[idx + 3] = 255;
        }

        // Top full-width panel (y: 12..180)
        _drawPanelBox(rgba, w, left: 20, top: 12, right: 378, bottom: 180);

        // Middle tier: two panels separated by a standard vertical gutter (y: 192..392)
        _drawPanelBox(rgba, w, left: 20, top: 192, right: 196, bottom: 392);
        _drawPanelBox(rgba, w, left: 208, top: 192, right: 378, bottom: 392);

        // Bottom tier (y: 404..600):
        // Left panel (x: 0..265) is full-bleed / borderless at top, left, bottom
        // with open sky on its right side and artwork on its left/bottom.
        for (var y = 404; y < h; y++) {
          for (var x = 0; x < 266; x++) {
            final inSubject = x < 175 || y > 510;
            final isArt =
                inSubject && (((x + y) % 5 == 0) || ((x * 2 + y) % 7 == 0));
            paintPixel(x, y, isArt ? 20 : 250);
          }
        }

        // Right panel (x: 266..378, y: 404..600) is a framed open-bottom panel
        // with crisp top, left, and right borders abutting directly at x=266..267
        // (zero white vertical gutter between left and right panels).
        for (var y = 404; y < h; y++) {
          for (var x = 266; x <= 378; x++) {
            final isTopBorder = y <= 405;
            final isVertBorder = x <= 267 || x >= 377;
            final inInteriorArt = x >= 278 && x <= 366 && y >= 430;
            final isArt =
                inInteriorArt &&
                (((x + y) % 5 == 0) || ((x * 3 + y) % 7 == 0));
            paintPixel(x, y, (isTopBorder || isVertBorder || isArt) ? 20 : 250);
          }
        }

        final panels = detectMangaPanels(rgba, w, h, rightToLeft: true);
        expect(panels.length, 5, reason: 'panels=$panels');

        // Panel 1: top full-width
        expect(panels[0].centerY, lessThan(0.30));

        // Panels 2 & 3 (RTL): middle-right then middle-left
        expect(panels[1].centerX, greaterThan(0.55));
        expect(panels[2].centerX, lessThan(0.45));

        // Panel 4 (RTL): bottom-right framed panel
        expect(panels[3].left, greaterThan(0.64));
        expect(panels[3].right, greaterThan(0.94));
        expect(panels[3].top, greaterThan(0.64));
        expect(panels[3].bottom, greaterThan(0.95));

        // Panel 5 (RTL): bottom-left borderless panel
        expect(panels[4].left, lessThan(0.05));
        expect(panels[4].right, lessThan(0.72));
        expect(panels[4].top, greaterThan(0.64));
        expect(panels[4].bottom, greaterThan(0.95));
      },
    );
  });
}
