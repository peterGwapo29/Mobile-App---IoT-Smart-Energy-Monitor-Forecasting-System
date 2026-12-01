import 'dart:async';

import 'package:firebase_database/firebase_database.dart';

import '../models/room_model.dart';

/// Manages household rooms under `/households/{houseId}/rooms/{roomId}`.
class RoomService {
  RoomService({required this.firebaseEnabled}) {
    if (!firebaseEnabled) {
      _demoRooms['house_demo'] = <String, RoomModel>{
        'room_living': const RoomModel(
          roomId: 'room_living',
          name: 'Living Room',
          createdAt: 1764580000000,
        ),
        'room_kitchen': const RoomModel(
          roomId: 'room_kitchen',
          name: 'Kitchen',
          createdAt: 1764580500000,
        ),
      };
    }
  }

  final bool firebaseEnabled;
  FirebaseDatabase get _db => FirebaseDatabase.instance;

  final Map<String, Map<String, RoomModel>> _demoRooms =
      <String, Map<String, RoomModel>>{};
  final StreamController<void> _demoUpdates =
      StreamController<void>.broadcast();

  String _safeHouseId(String houseId) {
    final safe = houseId.replaceAll(RegExp(r'[.#$\[\]/]'), '_').trim();
    return safe.isEmpty ? 'house_demo' : safe;
  }

  String _slugRoomId(String name) {
    final slug = name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final suffix = DateTime.now().millisecondsSinceEpoch;
    return 'room_${slug.isEmpty ? 'custom' : slug}_$suffix';
  }

  Stream<List<RoomModel>> watchRooms(String houseId) {
    final safeHouseId = _safeHouseId(houseId);
    if (!firebaseEnabled) {
      List<RoomModel> current() {
        final list =
            (_demoRooms[safeHouseId]?.values ??
                    const Iterable<RoomModel>.empty())
                .toList()
              ..sort((a, b) => a.name.compareTo(b.name));
        return list;
      }

      return _startWith(_demoUpdates.stream.map((_) => current()), current);
    }

    return _db
        .ref('households/$safeHouseId/rooms')
        .onValue
        .map((event) {
          final raw = event.snapshot.value;
          if (raw is! Map) return <RoomModel>[];
          final list = <RoomModel>[];
          for (final entry in raw.entries) {
            if (entry.value is Map) {
              list.add(
                RoomModel.fromMap(
                  entry.key.toString(),
                  (entry.value as Map).cast<dynamic, dynamic>(),
                ),
              );
            }
          }
          list.sort((a, b) => a.name.compareTo(b.name));
          return list;
        })
        .handleError((_) => <RoomModel>[]);
  }

  Future<RoomModel> createRoom({
    required String houseId,
    required String name,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Room name cannot be empty.');
    }
    final safeHouseId = _safeHouseId(houseId);
    final room = RoomModel(
      roomId: _slugRoomId(trimmed),
      name: trimmed,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );

    if (!firebaseEnabled) {
      _demoRooms.putIfAbsent(
        safeHouseId,
        () => <String, RoomModel>{},
      )[room.roomId] = room;
      _demoUpdates.add(null);
      return room;
    }

    await _db
        .ref('households/$safeHouseId/rooms/${room.roomId}')
        .set(room.toMap());
    return room;
  }

  Future<void> upsertRoom({
    required String houseId,
    required RoomModel room,
  }) async {
    final trimmed = room.name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Room name cannot be empty.');
    }
    final safeHouseId = _safeHouseId(houseId);
    final normalized = RoomModel(
      roomId: room.roomId,
      name: trimmed,
      createdAt: room.createdAt,
    );

    if (!firebaseEnabled) {
      _demoRooms.putIfAbsent(
        safeHouseId,
        () => <String, RoomModel>{},
      )[normalized.roomId] = normalized;
      _demoUpdates.add(null);
      return;
    }

    await _db
        .ref('households/$safeHouseId/rooms/${normalized.roomId}')
        .set(normalized.toMap());
  }

  Future<void> renameRoom({
    required String houseId,
    required String roomId,
    required String newName,
  }) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Room name cannot be empty.');
    }
    final safeHouseId = _safeHouseId(houseId);

    if (!firebaseEnabled) {
      final existing = _demoRooms[safeHouseId]?[roomId];
      if (existing != null) {
        _demoRooms[safeHouseId]![roomId] = RoomModel(
          roomId: existing.roomId,
          name: trimmed,
          createdAt: existing.createdAt,
        );
        _demoUpdates.add(null);
      }
      return;
    }

    await _db.ref('households/$safeHouseId/rooms/$roomId/name').set(trimmed);
  }

  Future<void> deleteRoom({
    required String houseId,
    required String roomId,
  }) async {
    final safeHouseId = _safeHouseId(houseId);
    if (!firebaseEnabled) {
      _demoRooms[safeHouseId]?.remove(roomId);
      _demoUpdates.add(null);
      return;
    }

    await _db.ref('households/$safeHouseId/rooms/$roomId').remove();
  }

  Stream<T> _startWith<T>(Stream<T> source, T Function() initial) {
    late StreamController<T> out;
    StreamSubscription<T>? sub;
    out = StreamController<T>(
      onListen: () {
        sub = source.listen(out.add, onError: out.addError, onDone: out.close);
        out.add(initial());
      },
      onCancel: () => sub?.cancel(),
    );
    return out.stream;
  }

  void dispose() {
    _demoUpdates.close();
  }
}
