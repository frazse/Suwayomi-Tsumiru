// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'guided_reading_prefs.dart';

/// Shared controls for customizing top-screen Guided Mode zoom-out and panel
/// indicator appearance. Used in both the in-reader Guided tab (with live
/// preview) and the global Reader Settings screen.
class GuidedDisplaySettingsControls extends ConsumerWidget {
  const GuidedDisplaySettingsControls({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(guidedDisplaySettingsProvider);
    final notifier = ref.read(guidedDisplaySettingsProvider.notifier);
    final cs = Theme.of(context).colorScheme;
    final labelStyle = Theme.of(
      context,
    ).textTheme.labelLarge?.copyWith(color: cs.primary);
    final helperStyle = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant);

    int snapToFive(double value) => (value / 5).round() * 5;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          title: const Text('Panel zoom'),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Lower values zoom out to show more surrounding page around the panel',
                style: helperStyle,
              ),
              Row(
                children: [
                  Expanded(
                    child: Slider(
                      value: settings.panelZoomPercent.toDouble(),
                      min: GuidedDisplaySettings.minZoomPercent.toDouble(),
                      max: GuidedDisplaySettings.maxZoomPercent.toDouble(),
                      divisions:
                          (GuidedDisplaySettings.maxZoomPercent -
                              GuidedDisplaySettings.minZoomPercent) ~/
                          5,
                      label: '${settings.panelZoomPercent}%',
                      onChanged: (v) => unawaited(
                        notifier.setPanelZoomPercent(
                          snapToFive(v),
                          persist: false,
                        ),
                      ),
                      onChangeEnd: (v) => unawaited(
                        notifier.setPanelZoomPercent(
                          snapToFive(v),
                          persist: true,
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 44,
                    child: Text(
                      '${settings.panelZoomPercent}%',
                      textAlign: TextAlign.end,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Text('Top screen panel indicator', style: labelStyle),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final style in GuidedIndicatorStyle.values)
                FilterChip(
                  selected: settings.indicatorStyle == style,
                  showCheckmark: false,
                  label: Text(style.label),
                  onSelected: (_) => unawaited(notifier.setIndicatorStyle(style)),
                ),
            ],
          ),
        ),
        if (settings.indicatorStyle.showsBorder) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
            child: Text('Indicator border thickness', style: labelStyle),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final thickness in GuidedBorderThickness.values)
                  FilterChip(
                    selected: settings.borderThickness == thickness,
                    showCheckmark: false,
                    label: Text(thickness.label),
                    onSelected: (_) =>
                        unawaited(notifier.setBorderThickness(thickness)),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
            child: Text('Indicator border color', style: labelStyle),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final preset in GuidedIndicatorColor.values)
                  FilterChip(
                    selected: settings.indicatorColor == preset,
                    showCheckmark: false,
                    avatar: Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: preset.resolve(cs),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: cs.outline.withValues(alpha: 0.6),
                          width: 1,
                        ),
                      ),
                    ),
                    label: Text(preset.label),
                    onSelected: (_) =>
                        unawaited(notifier.setIndicatorColor(preset)),
                  ),
              ],
            ),
          ),
        ],
        if (settings.indicatorStyle.dimsOutside)
          ListTile(
            title: const Text('Outside dim opacity'),
            subtitle: Row(
              children: [
                Expanded(
                  child: Slider(
                    value: settings.dimOpacityPercent.toDouble(),
                    min: GuidedDisplaySettings.minDimOpacityPercent.toDouble(),
                    max: GuidedDisplaySettings.maxDimOpacityPercent.toDouble(),
                    divisions:
                        (GuidedDisplaySettings.maxDimOpacityPercent -
                            GuidedDisplaySettings.minDimOpacityPercent) ~/
                        5,
                    label: '${settings.dimOpacityPercent}%',
                    onChanged: (v) => unawaited(
                      notifier.setDimOpacityPercent(
                        snapToFive(v),
                        persist: false,
                      ),
                    ),
                    onChangeEnd: (v) => unawaited(
                      notifier.setDimOpacityPercent(
                        snapToFive(v),
                        persist: true,
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: 44,
                  child: Text(
                    '${settings.dimOpacityPercent}%',
                    textAlign: TextAlign.end,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
