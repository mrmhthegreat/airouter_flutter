import 'dart:async';
import 'dart:io';

import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:just_audio/just_audio.dart';

import 'settings_page.dart';
import 'usage_sheet.dart';

/// Chat screen: streaming answers, failover banner, usage and settings.
class ChatPage extends StatefulWidget {
  /// Creates the chat page.
  const ChatPage({super.key, required this.airouter});

  /// The shared `airouter_flutter` client.
  final Airouter airouter;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final List<_ChatEntry> _entries = <_ChatEntry>[];
  StreamSubscription<AirouterEvent>? _eventsSub;
  AudioPlayer? _player;
  String? _banner;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // The failover layer is fully observable — this subscription is what
    // powers the banner below the app bar.
    _eventsSub = widget.airouter.events.listen((event) {
      switch (event) {
        case FailoverEvent():
          _showBanner(
            '${event.fromProviderId} failed '
            '(${event.reason}) — switching to ${event.toProviderId}',
          );
        case ProviderFailedEvent():
          if (event.cooldown != null) {
            _showBanner(
              '${event.providerId} cooling down for '
              '${event.cooldown!.inSeconds}s',
            );
          }
        case ProviderRecoveredEvent():
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('${event.providerId} recovered'),
                duration: const Duration(seconds: 2),
              ),
            );
          }
        case RequestCompletedEvent() || QueueJobEvent():
          break;
      }
    });
  }

  @override
  void dispose() {
    _eventsSub?.cancel();
    _player?.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _showBanner(String message) {
    if (!mounted) return;
    setState(() => _banner = message);
    Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _banner = null);
    });
  }

  Future<void> _send() async {
    final prompt = _input.text.trim();
    if (prompt.isEmpty || _busy) return;
    _input.clear();
    setState(() {
      _entries.add(_ChatEntry.user(prompt));
      _entries.add(_ChatEntry.assistant());
      _busy = true;
    });
    _scrollDown();

    try {
      // Failover that happens before the first token is invisible here:
      // the stream simply starts answering from a healthy provider.
      await for (final event
          in widget.airouter.chatStream(messages: _conversation())) {
        if (!mounted) return;
        if (event is AiDeltaEvent) {
          setState(() => _entries.last.text += event.text);
          _scrollDown();
        } else if (event is AiDoneEvent) {
          setState(() {
            final usage = event.usage;
            _entries.last.meta = [
              '${event.providerId} · ${event.model}',
              if (usage != null && !usage.isEmpty)
                '${usage.totalTokens} tokens',
              '${event.attempts} attempt(s)',
            ].join('  |  ');
          });
        }
      }
    } on AirouterException catch (error) {
      if (!mounted) return;
      setState(() {
        _entries.last
          ..text = 'Request failed: ${error.message}'
          ..isError = true;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// What was said so far, without failed answers and the empty bubble that
  /// waits for the next one.
  List<AiMessage> _conversation() => <AiMessage>[
        for (final entry in _entries)
          if (!entry.isError && entry.text.isNotEmpty)
            entry.role == _Role.user
                ? AiMessage.user(entry.text)
                : AiMessage.assistant(entry.text),
      ];

  Future<void> _speak(_ChatEntry entry) async {
    try {
      final speech = await widget.airouter.speak(text: entry.text);
      final file = File(
        '${Directory.systemTemp.path}/airouter_'
        '${DateTime.now().millisecondsSinceEpoch}.${speech.format.name}',
      );
      await file.writeAsBytes(speech.audio);
      await _player?.dispose();
      _player = AudioPlayer();
      await _player!.setFilePath(file.path);
      await _player!.play();
    } on AirouterException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Speech failed: ${error.message}')),
        );
      }
    }
  }

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('airouter chat'),
        actions: <Widget>[
          IconButton(
            icon: const Icon(Icons.bar_chart),
            tooltip: 'Usage report',
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              builder: (_) => UsageSheet(airouter: widget.airouter),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Provider settings',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => SettingsPage(airouter: widget.airouter),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: <Widget>[
          if (_banner != null)
            Material(
              color: Theme.of(context).colorScheme.errorContainer,
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.swap_horiz),
                title: Text(_banner!),
              ),
            ),
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.all(12),
              itemCount: _entries.length,
              itemBuilder: (context, index) => _bubble(_entries[index]),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _input,
                      enabled: !_busy,
                      onSubmitted: (_) => _send(),
                      decoration: const InputDecoration(
                        hintText: 'Ask anything — it fails over if it must',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _busy ? null : _send,
                    icon: _busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.send),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bubble(_ChatEntry entry) {
    final isUser = entry.role == _Role.user;
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.78,
        ),
        decoration: BoxDecoration(
          color: entry.isError
              ? scheme.errorContainer
              : isUser
                  ? scheme.primaryContainer
                  : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              entry.text.isEmpty && !isUser && _busy ? '…' : entry.text,
            ),
            if (entry.meta != null) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                entry.meta!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
              ),
            ],
            if (!isUser && entry.text.isNotEmpty && !entry.isError)
              TextButton.icon(
                onPressed: () => _speak(entry),
                icon: const Icon(Icons.volume_up, size: 18),
                label: const Text('Speak'),
              ),
          ],
        ),
      ),
    );
  }
}

enum _Role { user, assistant }

class _ChatEntry {
  _ChatEntry.user(this.text)
      : role = _Role.user,
        meta = null,
        isError = false;

  _ChatEntry.assistant()
      : role = _Role.assistant,
        text = '',
        meta = null,
        isError = false;

  final _Role role;
  String text;
  String? meta;
  bool isError;
}
