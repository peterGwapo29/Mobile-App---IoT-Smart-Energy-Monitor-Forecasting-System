/// Household room from `/households/{houseId}/rooms/{roomId}`.
class RoomModel {
  const RoomModel({
    required this.roomId,
    required this.name,
    this.createdAt = 0,
  });

  final String roomId;
  final String name;
  final int createdAt;

  factory RoomModel.fromMap(String roomId, Map<dynamic, dynamic> map) {
    return RoomModel(
      roomId: roomId,
      name: (map['name'] ?? roomId).toString(),
      createdAt: ((map['createdAt'] ?? 0) as num).toInt(),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
        'name': name,
        'createdAt': createdAt,
      };
}
