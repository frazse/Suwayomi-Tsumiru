// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../../../../constants/enum.dart';
import '../../../../../../../global_providers/global_providers.dart';
import '../../../../../../../utils/extensions/custom_extensions.dart';
import '../../../../../../../utils/platform/platform_runtime.dart';
import '../../../../../../../widgets/compact_switch.dart';
import '../../../../../../settings/presentation/reader/widgets/reader_paged_prefs/panel_server_url_tile.dart';
import '../../../../../../settings/presentation/reader/widgets/reader_paged_prefs/reader_paged_prefs.dart';
import '../../../../../domain/manga/manga_model.dart';
import '../../../../manga_details/controller/manga_details_controller.dart';
import '../../../controller/reader_settings_model.dart';
import '../../../guided/guided_display_settings_controls.dart';
import '../../reader_mode/join_split_pages.dart';

class DualScreenTab extends ConsumerWidget {
  const DualScreenTab({super.key, required this.mangaId});

  final int mangaId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(readerSettingsModelProvider(mangaId));
    final model = ref.read(readerSettingsModelProvider(mangaId).notifier);

    // I7: own scroll view; never the sheet's controller.
    return ListView(
      primary: false,
      children: [
        if ((!kIsWeb && isAndroidRuntime) || isLinuxDualScreenRuntime) ...[
          CompactSwitchListTile(
            controlAffinity: ListTileControlAffinity.trailing,
            title: Text(context.l10n.dualScreenReader),
            subtitle: Text(context.l10n.dualScreenReaderSubtitle),
            value: settings.dualScreenReader,
            onChanged: model.setDualScreenReader,
          ),
          CompactSwitchListTile(
            controlAffinity: ListTileControlAffinity.trailing,
            title: Text(context.l10n.webtoonDualScreenSplit),
            subtitle: Text(context.l10n.webtoonDualScreenSplitSubtitle),
            value: ref.watch(webtoonDualScreenSplitProvider) ?? true,
            onChanged: settings.dualScreenReader
                ? ref.read(webtoonDualScreenSplitProvider.notifier).update
                : null,
          ),
          const Divider(height: 1),
          _SectionLabel(context.l10n.dualScreenPagedSettings),
        ],
        CompactSwitchListTile(
          controlAffinity: ListTileControlAffinity.trailing,
          title: Text(context.l10n.guidedReading),
          subtitle: Text(context.l10n.guidedReadingSubtitle),
          value: settings.guidedReading,
          onChanged: model.setGuidedReading,
        ),
        if (!kIsWeb)
          CompactSwitchListTile(
            title: const Text('Auto-join split pages for this manga'),
            subtitle: const Text('In guided reading, place a short image below a tall page of the same width.'),
            value: ref.watch(joinSplitPagesProvider(mangaId)),
            onChanged: (value) {
              ref.read(joinSplitPagesProvider(mangaId).notifier).state = value;
              ref.read(sharedPreferencesProvider).setBool(joinKey(mangaId), value);
            },
          ),
        _SectionLabel(context.l10n.guidedPanelDirection),
        _ChipRow(
          children: [
            for (final dir in GuidedPanelDirection.values)
              FilterChip(
                selected: settings.guidedPanelDirection == dir,
                showCheckmark: false,
                label: Text(dir.toLocale(context)),
                onSelected: (_) => model.setGuidedPanelDirection(dir),
              ),
            if (ref.watch(mangaWithIdProvider(mangaId: mangaId)).value?.guidedPanelDirection != null)
              ActionChip(
                label: Text(context.l10n.reset),
                onPressed: () => model.setGuidedPanelDirection(null),
              ),
          ],
        ),
        const Divider(height: 1),
        const GuidedDisplaySettingsControls(),
        const Divider(height: 1),
        const PanelServerUrlTile(),
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Text(
          text,
          style: context.theme.textTheme.labelLarge?.copyWith(
            color: context.theme.colorScheme.primary,
          ),
        ),
      ),
    );
  }
}

class _ChipRow extends StatelessWidget {
  const _ChipRow({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Wrap(spacing: 8, runSpacing: 4, children: children),
    );
  }
}
