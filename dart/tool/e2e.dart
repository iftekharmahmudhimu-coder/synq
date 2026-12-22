// End-to-end check against a running Laravel app with the Synq package.
// Usage: dart run tool/e2e.dart http://127.0.0.1:8765/api/synq
// The app must authenticate requests by the X-User header (test only).
import 'dart:io';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:synq/synq.dart';

Future<Synq> device(String baseUrl, String path, int user) => Synq.open(
      databaseFactory: databaseFactoryFfiNoIsolate,
      path: path,
      transport: HttpSyncTransport(baseUrl: baseUrl, headers: () async => {'X-User': '$user'}),
    );

void check(bool ok, String what) {
  stdout.writeln('${ok ? 'PASS' : 'FAIL'}  $what');
  if (!ok) exitCode = 1;
}

Future<void> main(List<String> args) async {
  sqfliteFfiInit();
  final baseUrl = args.isEmpty ? 'http://127.0.0.1:8765/api/synq' : args.first;
  final dir = await Directory.systemTemp.createTemp('synq_e2e');

  final phone = await device(baseUrl, '${dir.path}/phone.db', 1);
  final tablet = await device(baseUrl, '${dir.path}/tablet.db', 1);
  final stranger = await device(baseUrl, '${dir.path}/stranger.db', 2);

  final todo = await phone.collection('todos').insert({'title': 'Buy rice', 'done': false, 'note': ''});
  final id = todo['id'] as String;
  await phone.sync();
  check(phone.status.pendingChanges == 0, 'phone pushed its new todo');

  await tablet.sync();
  check((await tablet.collection('todos').get(id))?['title'] == 'Buy rice', 'tablet pulled it');

  await phone.collection('todos').update(id, {'title': 'Buy rice and dal'});
  await tablet.collection('todos').update(id, {'done': true});
  await phone.sync();
  await tablet.sync();
  await phone.sync();
  final p = await phone.collection('todos').get(id);
  final t = await tablet.collection('todos').get(id);
  check(p?['title'] == 'Buy rice and dal' && p?['done'] == true, 'phone has both offline edits merged: $p');
  check(t?['title'] == 'Buy rice and dal' && t?['done'] == true, 'tablet has both offline edits merged: $t');

  await stranger.sync();
  check((await stranger.collection('todos').getAll()).isEmpty, "another user does not receive the todo");

  await tablet.collection('todos').delete(id);
  await tablet.sync();
  await phone.sync();
  check(await phone.collection('todos').get(id) == null, 'delete reached the phone');

  for (final s in [phone, tablet, stranger]) {
    await s.close();
  }
  await dir.delete(recursive: true);
}
