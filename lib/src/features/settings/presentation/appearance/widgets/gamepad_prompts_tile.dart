// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../../utils/motion/reduce_motion.dart';
import '../../../../../widgets/popup_widgets/radio_list_popup.dart';
import '../../../../hotkeys/presentation/gamepad_button_badge.dart';

class GamepadPromptsTile extends ConsumerWidget {
  const GamepadPromptsTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(gamepadPromptModeProvider);
    return ListTile(
      title: const Text('Controller button prompts'),
      subtitle: Text('${mode.label} • ${mode.description}'),
      onTap: () => showDialog<void>(
        context: context,
        builder: (context) => RadioListPopup<GamepadPromptMode>(
          title: 'Controller button prompts',
          optionList: GamepadPromptMode.values,
          value: mode,
          getOptionTitle: (value) => value.label,
          getOptionSubtitle: (value) => value.description,
          onChange: (value) {
            unawaited(
              ref.read(gamepadPromptModeProvider.notifier).update(value),
            );
            if (context.mounted) Navigator.pop(context);
          },
        ),
        animationStyle: context.motionStyle,
      ),
    );
  }
}
