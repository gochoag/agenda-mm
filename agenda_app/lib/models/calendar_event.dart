class CalendarEvent {
  final int id;
  final int userId;
  final String? username;
  final String detail;
  final String eventDate;
  final String status;
  final String? clientId;
  final bool pendingSync;
  final String? createdAt;

  CalendarEvent({
    required this.id,
    required this.userId,
    this.username,
    required this.detail,
    required this.eventDate,
    required this.status,
    this.clientId,
    this.pendingSync = false,
    this.createdAt,
  });

  bool get isCompleted => status == 'completado';

  CalendarEvent copyWith({
    int? id,
    int? userId,
    String? username,
    String? detail,
    String? eventDate,
    String? status,
    String? clientId,
    bool? pendingSync,
    String? createdAt,
  }) {
    return CalendarEvent(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      username: username ?? this.username,
      detail: detail ?? this.detail,
      eventDate: eventDate ?? this.eventDate,
      status: status ?? this.status,
      clientId: clientId ?? this.clientId,
      pendingSync: pendingSync ?? this.pendingSync,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  factory CalendarEvent.fromJson(Map<String, dynamic> json) {
    return CalendarEvent(
      id: json['id'] as int,
      userId: json['user_id'] as int,
      username: json['username'] as String?,
      detail: json['detail'] as String? ?? '',
      eventDate: json['event_date'] as String? ?? '',
      status: json['status'] as String? ?? 'pendiente',
      clientId: json['client_id'] as String?,
      pendingSync: json['pending_sync'] as bool? ?? false,
      createdAt: json['created_at'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'user_id': userId,
      'username': username,
      'detail': detail,
      'event_date': eventDate,
      'status': status,
      'client_id': clientId,
      'pending_sync': pendingSync,
      'created_at': createdAt,
    };
  }
}
