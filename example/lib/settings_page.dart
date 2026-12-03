import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:material_ui/material_ui.dart';

/// Provider settings: status chips, default models and encrypted API keys.
class SettingsPage extends StatefulWidget {
  /// Creates the settings page.
  const SettingsPage({super.key, required this.airouter});

  /// The shared `airouter_flutter` client.
  final Airouter airouter;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final Map<String, TextEditingController> _keyInput =
      <String, TextEditingController>{};

  @override
  void dispose() {
    for (final controller in _keyInput.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final statuses = widget.airouter.providerStatus();
    return Scaffold(
      appBar: AppBar(title: const Text('Providers')),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: <Widget>[
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text(
              'API keys are stored with flutter_secure_storage and sealed '
              'with AES-256-GCM — they never leave the device.',
            ),
          ),
          for (final status in statuses) _card(status),
        ],
      ),
    );
  }

  Widget _card(ProviderStatus status) {
    final scheme = Theme.of(context).colorScheme;
    final controller = _keyInput.putIfAbsent(
      status.id,
      TextEditingController.new,
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    status.id,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                _statusChip(status, scheme),
              ],
            ),
            const SizedBox(height: 4),
            Text('${status.kind.name} · ${status.defaultModel}'),
            if (status.cooldownRemaining != null)
              Text(
                'cooling down '
                '(${status.cooldownRemaining!.inSeconds}s left, '
                '${status.consecutiveFailures} consecutive failures)',
                style: TextStyle(color: scheme.error),
              ),
            if (status.kind != ProviderKind.ollama) ...<Widget>[
              const SizedBox(height: 8),
              FutureBuilder<String?>(
                future: widget.airouter.readApiKey(providerId: status.id),
                builder: (context, snapshot) {
                  final hasKey = snapshot.data != null;
                  return Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: controller,
                          obscureText: true,
                          decoration: InputDecoration(
                            isDense: true,
                            border: const OutlineInputBorder(),
                            hintText: hasKey
                                ? 'stored ✓ — type to replace'
                                : 'API key',
                            prefixIcon: hasKey
                                ? const Icon(Icons.key)
                                : const Icon(Icons.key_off),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        tooltip: 'Save key',
                        onPressed: controller.text.trim().isEmpty
                            ? null
                            : () async {
                                await widget.airouter.saveApiKey(
                                  providerId: status.id,
                                  apiKey: controller.text.trim(),
                                );
                                controller.clear();
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text('${status.id} key stored'),
                                    ),
                                  );
                                  setState(() {});
                                }
                              },
                        icon: const Icon(Icons.save),
                      ),
                      if (hasKey)
                        IconButton(
                          tooltip: 'Delete key',
                          onPressed: () async {
                            await widget.airouter.deleteApiKey(
                              providerId: status.id,
                            );
                            if (context.mounted) setState(() {});
                          },
                          icon: const Icon(Icons.delete_outline),
                        ),
                    ],
                  );
                },
              ),
            ] else
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('Local server — no API key required'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _statusChip(ProviderStatus status, ColorScheme scheme) {
    final available = status.available;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: available ? scheme.primaryContainer : scheme.errorContainer,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        available ? 'ready' : 'cooling',
        style: TextStyle(fontSize: 12, color: scheme.onSurface),
      ),
    );
  }
}
