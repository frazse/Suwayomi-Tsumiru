// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../../../constants/db_keys.dart';
import '../../../../../../global_providers/global_providers.dart';
import '../../../../../manga_book/presentation/reader/guided/panel_server_client.dart';

/// Persists the optional self-hosted Magi v2 panel detection server URL.
/// Empty string disables remote detection and uses the built-in local detector.
class PanelServerUrlNotifier extends Notifier<String> {
  @override
  String build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final raw =
        prefs.getString(DBKeys.panelServerUrl.name) ??
        (DBKeys.panelServerUrl.initial as String);
    return normalizePanelServerUrl(raw);
  }

  Future<void> update(String? value) async {
    final normalized = normalizePanelServerUrl(value);
    state = normalized;
    PanelServerClient.instance.clearMemoryCache();
    final prefs = ref.read(sharedPreferencesProvider);
    if (normalized.isEmpty) {
      await prefs.remove(DBKeys.panelServerUrl.name);
    } else {
      await prefs.setString(DBKeys.panelServerUrl.name, normalized);
    }
  }
}

final panelServerUrlProvider =
    NotifierProvider<PanelServerUrlNotifier, String>(
      PanelServerUrlNotifier.new,
    );
