// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../../constants/db_keys.dart';
import '../../../../../global_providers/global_providers.dart';

/// Page upscaling & restoration preset for reader manga pages.
enum PageUpscalerMode {
  off(
    label: 'Off',
    shortLabel: 'Off',
    description: 'Original rendering with no upscaling or sharpening.',
    shaderMode: 0.0,
    strength: 0.0,
  ),
  sharp(
    label: 'Sharp (CAS)',
    shortLabel: 'Sharp',
    description:
        'Bicubic + contrast-adaptive sharpening. Crisper text & edges while preserving halftones.',
    shaderMode: 1.0,
    strength: 0.85,
  ),
  lineArt(
    label: 'Line Art (Anime4K)',
    shortLabel: 'Line Art',
    description:
        'Edge-directed 2D line restoration + CAS. Tightens soft, low-res scans in Guided Mode.',
    shaderMode: 2.0,
    strength: 0.85,
  ),
  ai2x(
    label: 'AI Denoise 2x',
    shortLabel: 'AI 2x',
    description:
        'On-device neural 2x super-resolution. Cleans JPEG noise and reconstructs line art on low-res scans.',
    shaderMode: 0.0,
    strength: 0.0,
    isNeural: true,
  );

  const PageUpscalerMode({
    required this.label,
    required this.shortLabel,
    required this.description,
    required this.shaderMode,
    required this.strength,
    this.isNeural = false,
  });

  final String label;
  final String shortLabel;
  final String description;
  final double shaderMode;
  final double strength;
  final bool isNeural;

  bool get isShader => !isNeural && this != PageUpscalerMode.off;

  bool get isSupportedOnCurrentPlatform =>
      !isNeural || (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  static List<PageUpscalerMode> get availableValues => [
    for (final mode in values)
      if (mode.isSupportedOnCurrentPlatform) mode,
  ];

  PageUpscalerMode get next {
    final available = availableValues;
    final idx = available.indexOf(this);
    if (idx < 0) return PageUpscalerMode.off;
    return available[(idx + 1) % available.length];
  }

  static PageUpscalerMode fromStorage(String? raw) {
    if (raw == null || raw.isEmpty) return PageUpscalerMode.off;
    for (final mode in values) {
      if (mode.name == raw) {
        return mode.isSupportedOnCurrentPlatform ? mode : PageUpscalerMode.off;
      }
    }
    return PageUpscalerMode.off;
  }
}

/// Persists the selected page upscaler preset.
class PageUpscalerModeNotifier extends Notifier<PageUpscalerMode> {
  @override
  PageUpscalerMode build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final raw =
        prefs.getString(DBKeys.pageUpscalerMode.name) ??
        (DBKeys.pageUpscalerMode.initial as String);
    return PageUpscalerMode.fromStorage(raw);
  }

  Future<void> update(PageUpscalerMode mode) async {
    final effective = mode.isSupportedOnCurrentPlatform
        ? mode
        : PageUpscalerMode.off;
    state = effective;
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setString(DBKeys.pageUpscalerMode.name, effective.name);
  }

  Future<PageUpscalerMode> cycle() async {
    final next = state.next;
    await update(next);
    return next;
  }
}

final pageUpscalerModeProvider =
    NotifierProvider<PageUpscalerModeNotifier, PageUpscalerMode>(
      PageUpscalerModeNotifier.new,
    );
