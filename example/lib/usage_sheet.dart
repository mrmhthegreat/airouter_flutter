import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:material_ui/material_ui.dart';

/// Usage report: tokens, requests, failure rate and latency per provider.
class UsageSheet extends StatelessWidget {
  /// Creates the usage sheet.
  const UsageSheet({super.key, required this.airouter});

  /// The shared `airouter_flutter` client.
  final Airouter airouter;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<UsageSummary>(
      future: airouter.usageSummary(),
      builder: (context, snapshot) {
        final summary = snapshot.data;
        if (summary == null) {
          return const SizedBox(
            height: 200,
            child: Center(child: CircularProgressIndicator()),
          );
        }
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            Text('Usage', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(
              '${summary.totalRequests} requests · '
              '${summary.successfulRequests} ok · '
              '${summary.failedRequests} failed · '
              '${summary.totalTokens} tokens · '
              'avg ${summary.avgLatency.inMilliseconds} ms',
            ),
            const Divider(height: 24),
            for (final entry in summary.byProvider.entries)
              ListTile(
                dense: true,
                leading: const Icon(Icons.dns),
                title: Text(entry.key),
                subtitle: Text(
                  '${entry.value.requests} requests · '
                  '${entry.value.totalTokens} tokens · '
                  '${(entry.value.failureRate * 100).toStringAsFixed(0)}% '
                  'failed',
                ),
                trailing: Text(
                  '${entry.value.avgLatency.inMilliseconds} ms',
                ),
              ),
            if (summary.byProvider.isEmpty)
              const Text('No usage recorded yet — send a message first.'),
          ],
        );
      },
    );
  }
}
