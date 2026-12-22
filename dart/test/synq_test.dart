import 'dart:async';
import 'dart:io';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:synq/synq.dart';
import 'package:test/test.dart';

import 'fake_server.dart';

void main() {
  sqfliteFfiInit();

  late FakeServer server;
  late Directory dir;
  final opened = <Synq>[];

  Future<(Synq, FakeTransport)> device({int pullLimit = 200}) async {
    final transport = FakeTransport(server);
    final synq = await Synq.open(
      databaseFactory: databaseFactoryFfiNoIsolate,
      transport: transport,
      path: '${dir.path}/device${opened.length}.db',
      pullLimit: pullLimit,
    );
    opened.add(synq);
    return (synq, transport);
  }

  setUp(() async {
    server = FakeServer();
    dir = await Directory.systemTemp.createTemp('synq_test');
  });

  tearDown(() async {
    for (final s in opened) {
      await s.close();
    }
    opened.clear();
    await dir.delete(recursive: true);
  });

  test('writes work offline and are queued', () async {
    final (phone, net) = await device();
    net.offline = true;

    final todo = await phone.collection('todos').insert({'title': 'Buy rice', 'done': false});

    expect(todo['id'], isA<String>());
    expect(await phone.collection('todos').get(todo['id'] as String), todo);
    await expectLater(phone.sync(), throwsA(isA<SyncException>()));
    expect(phone.status.pendingChanges, 1);
    expect(phone.status.state, SyncState.error);
  });

  test('a change on one device reaches another', () async {
    final (a, _) = await device();
    final (b, _) = await device();

    final todo = await a.collection('todos').insert({'title': 'Buy rice'});
    await a.sync();
    await b.sync();

    expect(a.status.pendingChanges, 0);
    expect(await b.collection('todos').get(todo['id'] as String), todo);
  });

  test('several offline edits to one record are sent as one change', () async {
    final (phone, _) = await device();
    final todos = phone.collection('todos');

    final todo = await todos.insert({'title': 'A', 'done': false});
    final id = todo['id'] as String;
    await todos.update(id, {'title': 'B'});
    await todos.update(id, {'done': true});
    expect(phone.status.pendingChanges, 1);

    await phone.sync();
    expect(server.pushCalls, 1);
    expect(server.versionOf('todos', id), 1);
    expect(server.dataOf('todos', id), {'title': 'B', 'done': true});
  });

  test('edits to different fields on two devices are both kept', () async {
    final (a, _) = await device();
    final (b, _) = await device();

    final id = (await a.collection('todos').insert({'title': 'Old', 'done': false}))['id'] as String;
    await a.sync();
    await b.sync();

    await a.collection('todos').update(id, {'title': 'New'});
    await b.collection('todos').update(id, {'done': true});
    await a.sync();
    await b.sync();
    await a.sync();

    final expected = {'id': id, 'title': 'New', 'done': true};
    expect(await a.collection('todos').get(id), expected);
    expect(await b.collection('todos').get(id), expected);
  });

  test('deletes reach other devices', () async {
    final (a, _) = await device();
    final (b, _) = await device();

    final id = (await a.collection('todos').insert({'title': 'X'}))['id'] as String;
    await a.sync();
    await b.sync();

    await b.collection('todos').delete(id);
    expect(await b.collection('todos').get(id), isNull);
    await b.sync();
    await a.sync();

    expect(await a.collection('todos').get(id), isNull);
    expect(await a.collection('todos').getAll(), isEmpty);
  });

  test('a record created and deleted offline is never sent', () async {
    final (phone, _) = await device();
    final todos = phone.collection('todos');

    final id = (await todos.insert({'title': 'Oops'}))['id'] as String;
    await todos.delete(id);
    expect(phone.status.pendingChanges, 0);

    await phone.sync();
    expect(server.pushCalls, 0);
  });

  test('a lost push response is retried without a duplicate or false conflict', () async {
    final (phone, net) = await device();
    final todos = phone.collection('todos');
    final id = (await todos.insert({'title': 'Once'}))['id'] as String;

    net.dropNextPushResponse = true;
    await expectLater(phone.sync(), throwsA(isA<SyncException>()));
    expect(phone.status.pendingChanges, 1);

    await phone.sync();
    expect(phone.status.pendingChanges, 0);
    expect(server.versionOf('todos', id), 1);

    await todos.update(id, {'title': 'Twice'});
    await phone.sync();
    expect(server.dataOf('todos', id), {'title': 'Twice'});
    expect(server.versionOf('todos', id), 2);
  });

  test('an edit made while a push is in flight is sent on top of it', () async {
    final (phone, net) = await device();
    final todos = phone.collection('todos');
    final id = (await todos.insert({'title': 'A', 'done': false}))['id'] as String;

    net.holdPush = Completer();
    final firstSync = phone.sync();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await todos.update(id, {'done': true});
    net.holdPush!.complete();
    net.holdPush = null;
    await firstSync;
    await phone.sync();

    expect(server.dataOf('todos', id), {'title': 'A', 'done': true});
    expect(await todos.get(id), {'id': id, 'title': 'A', 'done': true});
  });

  test('a pull does not overwrite edits that are not pushed yet', () async {
    final (phone, net) = await device();
    final todos = phone.collection('todos');
    final id = (await todos.insert({'title': 'A', 'note': ''}))['id'] as String;
    await phone.sync();

    server.edit('todos', id, {'note': 'from admin'});
    await todos.update(id, {'title': 'B'});

    // Pull only, as if the push had failed.
    net.offline = true;
    await expectLater(phone.sync(), throwsA(isA<SyncException>()));
    net.offline = false;
    await phone.sync();

    expect(await todos.get(id), {'id': id, 'title': 'B', 'note': 'from admin'});
    expect(server.dataOf('todos', id), {'title': 'B', 'note': 'from admin'});
  });

  test('server changes arrive in pages', () async {
    final (a, _) = await device();
    final (b, _) = await device(pullLimit: 2);

    for (var i = 0; i < 5; i++) {
      await a.collection('todos').insert({'title': 'T$i'});
    }
    await a.sync();
    await b.sync();

    expect(await b.collection('todos').getAll(), hasLength(5));
  });

  test('filters and ordering run on the JSON data', () async {
    final (phone, _) = await device();
    final todos = phone.collection('todos');
    await todos.insert({'title': 'b', 'done': false});
    await todos.insert({'title': 'a', 'done': false});
    await todos.insert({'title': 'c', 'done': true});

    final open = await todos.getAll(
      where: "json_extract(data, '\$.done') = ?",
      whereArgs: [0],
      orderBy: "json_extract(data, '\$.title')",
    );
    expect(open.map((t) => t['title']), ['a', 'b']);
  });

  test('watchAll emits on local and remote changes', () async {
    final (a, _) = await device();
    final (b, _) = await device();

    final seen = <int>[];
    final sub = b.collection('todos').watchAll().listen((rows) => seen.add(rows.length));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    await b.collection('todos').insert({'title': 'local'});
    await a.collection('todos').insert({'title': 'remote'});
    await a.sync();
    await b.sync();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await sub.cancel();

    expect(seen.first, 0);
    expect(seen.last, 2);
  });

  test('a rejected new record is removed and reported', () async {
    final (phone, _) = await device();
    server.forbidden.add('secrets');
    final rejected = <RejectedChange>[];
    phone.rejectedChanges.listen(rejected.add);

    final id = (await phone.collection('secrets').insert({'x': 1}))['id'] as String;
    await phone.sync();

    expect(rejected.single.reason, 'forbidden');
    expect(await phone.collection('secrets').get(id), isNull);
    expect(phone.status.pendingChanges, 0);
  });

  test('put needs an id and update ignores missing records', () async {
    final (phone, _) = await device();
    final todos = phone.collection('todos');

    expect(() => todos.put({'title': 'x'}), throwsArgumentError);
    expect(await todos.update('missing', {'title': 'x'}), isNull);
    expect(phone.status.pendingChanges, 0);
  });
}
