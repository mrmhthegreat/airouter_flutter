import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:material_ui/material_ui.dart';

import 'chat_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // One client, three providers, automatic failover between them.
  // Keys are NOT stored here — paste them at runtime in the Settings screen
  // (they land in the encrypted key vault, not in this file).
  final airouter = await createAirouter(
    config: AirouterConfig(
      providers: [
        ProviderSpec.openai(priority: 0),
        ProviderSpec.groq(priority: 1),
        ProviderSpec.ollama(priority: 10),
      ],
      enableOfflineQueue: true,
    ),
  );

  runApp(AirouterExampleApp(airouter: airouter));
}

/// Root widget of the example app.
class AirouterExampleApp extends StatelessWidget {
  /// Creates the app.
  const AirouterExampleApp({super.key, required this.airouter});

  /// The shared `airouter_flutter` client.
  final Airouter airouter;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'airouter_flutter demo',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
      ),
      home: ChatPage(airouter: airouter),
    );
  }
}
