// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../../manga_book/presentation/reader/guided/panel_server_client.dart';
import 'panel_server_url_provider.dart';

/// Settings tile to configure and test the optional Magi v2 panel detection
/// sidecar server URL.
class PanelServerUrlTile extends ConsumerWidget {
  const PanelServerUrlTile({super.key, this.indent = false});

  final bool indent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final url = ref.watch(panelServerUrlProvider);
    final subtitle = url.isEmpty
        ? 'Off (using built-in on-device detector)'
        : url;

    return ListTile(
      contentPadding: indent
          ? const EdgeInsets.only(left: 32, right: 16)
          : null,
      title: const Text('Panel detection server'),
      subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: url.isNotEmpty
          ? const Icon(Icons.cloud_done_outlined, size: 20)
          : const Icon(Icons.chevron_right),
      onTap: () => _showDialog(context, ref, url),
    );
  }

  Future<void> _showDialog(
    BuildContext context,
    WidgetRef ref,
    String initialUrl,
  ) async {
    final result = await showDialog<String?>(
      context: context,
      builder: (_) => _PanelServerUrlDialog(initialUrl: initialUrl),
    );
    if (result != null) {
      await ref.read(panelServerUrlProvider.notifier).update(result);
    }
  }
}

class _PanelServerUrlDialog extends StatefulWidget {
  const _PanelServerUrlDialog({required this.initialUrl});

  final String initialUrl;

  @override
  State<_PanelServerUrlDialog> createState() => _PanelServerUrlDialogState();
}

class _PanelServerUrlDialogState extends State<_PanelServerUrlDialog> {
  late final TextEditingController _controller;
  bool _testing = false;
  PanelServerHealth? _health;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialUrl);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _testConnection() async {
    setState(() {
      _testing = true;
      _health = null;
    });
    final res = await PanelServerClient.instance.checkHealth(_controller.text);
    if (!mounted) return;
    setState(() {
      _testing = false;
      _health = res;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final health = _health;
    return AlertDialog(
      title: const Text('Panel detection server'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Optional self-hosted Magi v2 sidecar URL. Leave blank to use the built-in detector.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              autofocus: true,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Server URL',
                hintText: 'http://192.168.1.50:4568',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => Navigator.of(context).pop(_controller.text),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _testing ? null : _testConnection,
                  icon: _testing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.network_check, size: 18),
                  label: const Text('Test'),
                ),
                if (_controller.text.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () {
                      _controller.clear();
                      setState(() => _health = null);
                    },
                    child: const Text('Clear'),
                  ),
                ],
              ],
            ),
            if (health != null) ...[
              const SizedBox(height: 8),
              Text(
                health.ok
                    ? 'Connected: ${health.model ?? 'ok'} '
                          '(${health.device ?? 'cpu'}, '
                          '${health.loaded ? 'loaded' : 'lazy'}, '
                          '${health.cachedPages} cached, ${health.elapsedMs}ms)'
                    : 'Failed: ${health.error ?? 'unreachable'}',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: health.ok ? cs.primary : cs.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
