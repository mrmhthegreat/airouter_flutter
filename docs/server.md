# Your own server

The package can talk to an airouter server instead of, or next to, the AI
providers. There are two servers with the same HTTP API:
[airouter](https://github.com/mrmhthegreat/airouter) (one Go binary) and
[airouter-py](https://github.com/mrmhthegreat/airouter-py) (Python).

## When you need one

- **You ship the app to other people.** A provider key in an app can be
  extracted. On a server it stays yours; the app holds a tenant key (`air_...`)
  that can have a daily limit and can be replaced.
- **Answers should come from your own documents.** Reading PDFs, computing
  vectors and searching them does not belong on a phone.

For a personal app, or one where users bring their own keys, you need no server.

## Set up

On the server:

```bash
pip install "airouter-py[server]"
airouter bootstrap                       # models whose key is in the environment
airouter tenant add my-app -limit 2000   # prints the tenant key once
airouter serve -addr :8080               # put HTTPS in front of it
```

In the app:

```dart
final airouter = await createAirouter(
  config: AirouterConfig(
    providers: [
      ProviderSpec.airouterServer(serverUrl: 'https://ai.example.com'),
      ProviderSpec.ollama(priority: 10), // still answers when it is down
    ],
  ),
);
await airouter.saveApiKey(providerId: 'airouter', apiKey: 'air_...');
```

`generate`, `chat`, streaming, JSON mode, `speak` and `transcribe` work as with
any provider. The server chooses the model and fails over by itself; pass its
model ids in `models:` to name them.

Android refuses plain `http://` addresses by default. Use HTTPS, or for tests on
your own network allow cleartext traffic in the Android manifest.

## Answers from your documents

```dart
final docs = KnowledgeClient(
  serverUrl: 'https://ai.example.com',
  apiKey: tenantKey,
);

await docs.create(id: 'handbook', name: 'Handbook'); // once; harmless to repeat
final added = await docs.addFile(
  kb: 'handbook',
  filename: 'handbook.pdf',
  bytes: pdfBytes,
  labels: {'team': 'hr'},
);
if (!added.isOk) print(added.error);
if (added.note != null) print(added.note);

final answer = await docs.ask(kb: 'handbook', question: 'How much leave?');
```

| Member | Meaning |
| --- | --- |
| `answer.text` | the answer, with `[1]`-style references |
| `answer.citedSources` | the passages it refers to: file, page, heading, text |
| `answer.grounded` | `false`: nothing was found and no model was asked |
| `answer.verified` | with `verify: true`, whether the numbers are in the cited passages |
| `answer.degraded` | why the server searched by words only |

The server needs a chat model. Without an embedding model it finds passages by
their words; with one it also finds them by meaning.

Word by word:

```dart
await for (final event in docs.askStream(kb: 'handbook', question: q)) {
  switch (event) {
    case KnowledgeTextEvent():
      append(event.text);
    case KnowledgeDoneEvent():
      showSources(event.answer.citedSources);
  }
}
```

Errors are the same typed exceptions as everywhere in the package. The server's
own guide is
[RAG.md](https://github.com/mrmhthegreat/airouter/blob/main/docs/RAG.md).
