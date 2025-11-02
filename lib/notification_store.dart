import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

class NotificationItem {
  final String id;
  final String title;
  final String body;
  final DateTime createdAt;
  DateTime? readAt; // okunduysa timestamp

  NotificationItem({
    required this.id,
    required this.title,
    required this.body,
    required this.createdAt,
    this.readAt,
  });

  bool get isRead => readAt != null;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'body': body,
        'createdAt': createdAt.toIso8601String(),
        'readAt': readAt?.toIso8601String(),
      };

  factory NotificationItem.fromJson(Map<String, dynamic> j) => NotificationItem(
        id: j['id'] as String,
        title: j['title'] as String,
        body: j['body'] as String,
        createdAt: DateTime.parse(j['createdAt'] as String),
        readAt: j['readAt'] == null ? null : DateTime.parse(j['readAt'] as String),
      );
}

class NotificationStore {
  static const _key = 'dos_notifications_v1';
  static final NotificationStore _instance = NotificationStore._internal();
  factory NotificationStore() => _instance;
  NotificationStore._internal();

  List<NotificationItem> _items = [];
  SharedPreferences? _prefs;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    final raw = _prefs!.getString(_key);
    if (raw != null) {
      final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
      _items = list.map(NotificationItem.fromJson).toList();
    }
    await cleanup(); // uygulama açılışında 24h temizlik
  }

  List<NotificationItem> get items => List.unmodifiable(_items);
  int get unreadCount => _items.where((e) => !e.isRead).length;

  Future<void> _persist() async {
    if (_prefs == null) return;
    final raw = jsonEncode(_items.map((e) => e.toJson()).toList());
    await _prefs!.setString(_key, raw);
  }

  Future<void> add(String title, String body) async {
    final n = NotificationItem(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      title: title,
      body: body,
      createdAt: DateTime.now(),
    );
    _items.insert(0, n);
    await _persist();
  }

  Future<void> markAsRead(String id) async {
    final i = _items.indexWhere((e) => e.id == id);
    if (i >= 0 && !_items[i].isRead) {
      _items[i].readAt = DateTime.now();
      await _persist();
    }
  }

  Future<void> markAllRead() async {
    final now = DateTime.now();
    for (final n in _items) {
      if (!n.isRead) n.readAt = now;
    }
    await _persist();
  }

  Future<void> delete(String id) async {
    _items.removeWhere((e) => e.id == id);
    await _persist();
  }

  /// Okunduktan sonra 24 saat geçenleri sil
  Future<void> cleanup() async {
    final now = DateTime.now();
    _items.removeWhere((e) => e.readAt != null && now.difference(e.readAt!).inHours >= 24);
    await _persist();
  }
}
