// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../../constants/db_keys.dart';
import '../../../../../global_providers/global_providers.dart';
import '../../../../../utils/theme/brand.dart';

/// Top-screen visual highlight style for the active panel in Guided Mode.
enum GuidedIndicatorStyle {
  off(label: 'Off'),
  border(label: 'Border'),
  dim(label: 'Dim'),
  borderAndDim(label: 'Border + Dim');

  const GuidedIndicatorStyle({required this.label});

  final String label;

  bool get showsBorder => this == border || this == borderAndDim;
  bool get dimsOutside => this == dim || this == borderAndDim;

  static GuidedIndicatorStyle fromStorage(String? raw) {
    if (raw == null || raw.isEmpty) return GuidedIndicatorStyle.border;
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return GuidedIndicatorStyle.border;
  }
}

/// Stroke thickness preset for the top-screen Guided Mode panel border.
enum GuidedBorderThickness {
  thin(label: 'Thin', width: 1.5),
  medium(label: 'Medium', width: 2.5),
  thick(label: 'Thick', width: 4.0);

  const GuidedBorderThickness({required this.label, required this.width});

  final String label;
  final double width;

  static GuidedBorderThickness fromStorage(String? raw) {
    if (raw == null || raw.isEmpty) return GuidedBorderThickness.medium;
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return GuidedBorderThickness.medium;
  }
}

/// Accent color choice for the top-screen Guided Mode panel border.
enum GuidedIndicatorColor {
  theme(label: 'Theme', color: null),
  white(label: 'White', color: OnImage.text),
  cyan(label: 'Cyan', color: PanelColors.cyan),
  amber(label: 'Amber', color: PanelColors.amber),
  red(label: 'Red', color: PanelColors.red);

  const GuidedIndicatorColor({required this.label, required this.color});

  final String label;
  final Color? color;

  Color resolve(ColorScheme cs) => color ?? cs.primary;

  static GuidedIndicatorColor fromStorage(String? raw) {
    if (raw == null || raw.isEmpty) return GuidedIndicatorColor.theme;
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return GuidedIndicatorColor.theme;
  }
}

/// Customizable top-screen framing and indicator settings for Guided Mode.
@immutable
class GuidedDisplaySettings {
  const GuidedDisplaySettings({
    this.panelZoomPercent = 95,
    this.indicatorStyle = GuidedIndicatorStyle.border,
    this.dimOpacityPercent = 45,
    this.borderThickness = GuidedBorderThickness.medium,
    this.indicatorColor = GuidedIndicatorColor.theme,
  });

  static const int minZoomPercent = 50;
  static const int maxZoomPercent = 100;
  static const int minDimOpacityPercent = 10;
  static const int maxDimOpacityPercent = 85;

  /// Percentage (50–100) of the viewport's limiting axis filled by the active
  /// panel. Lower values zoom further out to reveal more surrounding context.
  final int panelZoomPercent;

  /// Top-screen indicator mode (`off`, `border`, `dim`, `borderAndDim`).
  final GuidedIndicatorStyle indicatorStyle;

  /// Outside dimming opacity percentage (10–85) when dimming is enabled.
  final int dimOpacityPercent;

  /// Border stroke thickness when a border is shown.
  final GuidedBorderThickness borderThickness;

  /// Border color preset when a border is shown.
  final GuidedIndicatorColor indicatorColor;

  double get panelFillFactor =>
      panelZoomPercent.clamp(minZoomPercent, maxZoomPercent) / 100.0;

  double get dimOpacity =>
      dimOpacityPercent.clamp(minDimOpacityPercent, maxDimOpacityPercent) /
      100.0;

  GuidedDisplaySettings copyWith({
    int? panelZoomPercent,
    GuidedIndicatorStyle? indicatorStyle,
    int? dimOpacityPercent,
    GuidedBorderThickness? borderThickness,
    GuidedIndicatorColor? indicatorColor,
  }) {
    return GuidedDisplaySettings(
      panelZoomPercent: panelZoomPercent ?? this.panelZoomPercent,
      indicatorStyle: indicatorStyle ?? this.indicatorStyle,
      dimOpacityPercent: dimOpacityPercent ?? this.dimOpacityPercent,
      borderThickness: borderThickness ?? this.borderThickness,
      indicatorColor: indicatorColor ?? this.indicatorColor,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GuidedDisplaySettings &&
          panelZoomPercent == other.panelZoomPercent &&
          indicatorStyle == other.indicatorStyle &&
          dimOpacityPercent == other.dimOpacityPercent &&
          borderThickness == other.borderThickness &&
          indicatorColor == other.indicatorColor;

  @override
  int get hashCode => Object.hash(
    panelZoomPercent,
    indicatorStyle,
    dimOpacityPercent,
    borderThickness,
    indicatorColor,
  );
}

class GuidedDisplaySettingsNotifier extends Notifier<GuidedDisplaySettings> {
  @override
  GuidedDisplaySettings build() {
    try {
      final prefs = ref.watch(sharedPreferencesProvider);
      final zoom =
          (prefs.getInt(DBKeys.guidedPanelZoomPercent.name) ??
                  (DBKeys.guidedPanelZoomPercent.initial as int))
              .clamp(
                GuidedDisplaySettings.minZoomPercent,
                GuidedDisplaySettings.maxZoomPercent,
              );
      final style = GuidedIndicatorStyle.fromStorage(
        prefs.getString(DBKeys.guidedIndicatorStyle.name) ??
            (DBKeys.guidedIndicatorStyle.initial as String),
      );
      final dimOpacity =
          (prefs.getInt(DBKeys.guidedIndicatorDimOpacity.name) ??
                  (DBKeys.guidedIndicatorDimOpacity.initial as int))
              .clamp(
                GuidedDisplaySettings.minDimOpacityPercent,
                GuidedDisplaySettings.maxDimOpacityPercent,
              );
      final thickness = GuidedBorderThickness.fromStorage(
        prefs.getString(DBKeys.guidedIndicatorBorderThickness.name) ??
            (DBKeys.guidedIndicatorBorderThickness.initial as String),
      );
      final color = GuidedIndicatorColor.fromStorage(
        prefs.getString(DBKeys.guidedIndicatorColor.name) ??
            (DBKeys.guidedIndicatorColor.initial as String),
      );
      return GuidedDisplaySettings(
        panelZoomPercent: zoom,
        indicatorStyle: style,
        dimOpacityPercent: dimOpacity,
        borderThickness: thickness,
        indicatorColor: color,
      );
    } catch (_) {
      return const GuidedDisplaySettings();
    }
  }

  Future<void> setPanelZoomPercent(int percent, {bool persist = true}) async {
    final clamped = percent.clamp(
      GuidedDisplaySettings.minZoomPercent,
      GuidedDisplaySettings.maxZoomPercent,
    );
    state = state.copyWith(panelZoomPercent: clamped);
    if (!persist) return;
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      await prefs.setInt(DBKeys.guidedPanelZoomPercent.name, clamped);
    } catch (_) {}
  }

  Future<void> setIndicatorStyle(GuidedIndicatorStyle style) async {
    state = state.copyWith(indicatorStyle: style);
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      await prefs.setString(DBKeys.guidedIndicatorStyle.name, style.name);
    } catch (_) {}
  }

  Future<void> setDimOpacityPercent(int percent, {bool persist = true}) async {
    final clamped = percent.clamp(
      GuidedDisplaySettings.minDimOpacityPercent,
      GuidedDisplaySettings.maxDimOpacityPercent,
    );
    state = state.copyWith(dimOpacityPercent: clamped);
    if (!persist) return;
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      await prefs.setInt(DBKeys.guidedIndicatorDimOpacity.name, clamped);
    } catch (_) {}
  }

  Future<void> setBorderThickness(GuidedBorderThickness thickness) async {
    state = state.copyWith(borderThickness: thickness);
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      await prefs.setString(
        DBKeys.guidedIndicatorBorderThickness.name,
        thickness.name,
      );
    } catch (_) {}
  }

  Future<void> setIndicatorColor(GuidedIndicatorColor color) async {
    state = state.copyWith(indicatorColor: color);
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      await prefs.setString(DBKeys.guidedIndicatorColor.name, color.name);
    } catch (_) {}
  }
}

final guidedDisplaySettingsProvider =
    NotifierProvider<GuidedDisplaySettingsNotifier, GuidedDisplaySettings>(
      GuidedDisplaySettingsNotifier.new,
    );
