// A minimal Flutter todo screen on Synq.
//
// pubspec.yaml of your app:
//   dependencies:
//     synq: ^0.1.0
//     sqflite: ^2.4.0
//     path: ^1.9.0
//     connectivity_plus: ^6.0.0   # optional, for syncing as soon as the network returns
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:synq/synq.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final synq = await Synq.open(
    databaseFactory: databaseFactory,
    path: p.join(await getDatabasesPath(), 'synq.db'),
    transport: HttpSyncTransport(
      baseUrl: 'https://api.example.com/api/synq',
      headers: () async => {'Authorization': 'Bearer ${await loadToken()}'},
    ),
  );

  synq.startAutoSync();
  Connectivity().onConnectivityChanged.listen((results) {
    if (!results.contains(ConnectivityResult.none)) synq.notifyOnline();
  });

  runApp(MaterialApp(home: TodoScreen(synq: synq)));
}

Future<String> loadToken() async => 'your-sanctum-token';

class TodoScreen extends StatelessWidget {
  const TodoScreen({super.key, required this.synq});

  final Synq synq;

  SyncCollection get todos => synq.collection('todos');

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Todos'),
        actions: [
          StreamBuilder<SyncStatus>(
            stream: synq.statusStream,
            initialData: synq.status,
            builder: (context, snap) {
              final status = snap.data!;
              final icon = switch (status.state) {
                SyncState.syncing => Icons.sync,
                SyncState.error => Icons.cloud_off,
                SyncState.idle => status.pendingChanges > 0 ? Icons.cloud_upload : Icons.cloud_done,
              };
              return IconButton(icon: Icon(icon), onPressed: synq.notifyOnline);
            },
          ),
        ],
      ),
      body: StreamBuilder<List<Map<String, Object?>>>(
        stream: todos.watchAll(orderBy: "json_extract(data, '\$.title')"),
        builder: (context, snap) {
          final items = snap.data ?? const [];
          return ListView(
            children: [
              for (final todo in items)
                Dismissible(
                  key: ValueKey(todo['id']),
                  onDismissed: (_) => todos.delete(todo['id'] as String),
                  child: CheckboxListTile(
                    title: Text(todo['title'] as String? ?? ''),
                    value: todo['done'] == true,
                    onChanged: (v) => todos.update(todo['id'] as String, {'done': v}),
                  ),
                ),
            ],
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        child: const Icon(Icons.add),
        onPressed: () => todos.insert({'title': 'New todo', 'done': false}),
      ),
    );
  }
}
