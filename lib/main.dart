import 'dart:async';
import 'dart:convert';
import 'package:badges/badges.dart' as badges;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();
}

/// Bildirim veri modeli
class NotificationItem {
  final String id;
  final String title;
  final String body;
  final DateTime receivedAt;
  final bool read;
  final DateTime? readAt;

  NotificationItem({
    required this.id,
    required this.title,
    required this.body,
    required this.receivedAt,
    this.read = false,
    this.readAt,
  });

  NotificationItem copyWith({bool? read, DateTime? readAt}) {
    return NotificationItem(
      id: id,
      title: title,
      body: body,
      receivedAt: receivedAt,
      read: read ?? this.read,
      readAt: readAt ?? this.readAt,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'title': title,
        'body': body,
        'receivedAt': receivedAt.toIso8601String(),
        'read': read,
        'readAt': readAt?.toIso8601String(),
      };

  factory NotificationItem.fromMap(Map<String, dynamic> map) {
    return NotificationItem(
      id: map['id'],
      title: map['title'],
      body: map['body'],
      receivedAt: DateTime.parse(map['receivedAt']),
      read: map['read'] ?? false,
      readAt: map['readAt'] != null ? DateTime.parse(map['readAt']) : null,
    );
  }
}

/// Bildirim deposu (yerel kayıt + 24s temizleme)
class NotificationStore extends ChangeNotifier {
  static const _prefsKey = 'notifications_v1';
  List<NotificationItem> _items = [];
  Timer? _cleanupTimer;

  List<NotificationItem> get items => _items;
  int get unreadCount => _items.where((e) => !e.read).length;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    if (raw != null) {
      final list = (jsonDecode(raw) as List)
          .map((e) => NotificationItem.fromMap(e))
          .toList();
      _items = list;
    }
    _startCleanupTimer();
  }

  Future<void> add(NotificationItem item) async {
    _items.insert(0, item);
    await _save();
    notifyListeners();
  }

  Future<void> markRead(String id) async {
    final index = _items.indexWhere((e) => e.id == id);
    if (index != -1) {
      _items[index] = _items[index].copyWith(read: true, readAt: DateTime.now());
      await _save();
      notifyListeners();
    }
  }

  Future<void> delete(String id) async {
    _items.removeWhere((e) => e.id == id);
    await _save();
    notifyListeners();
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    final list = _items.map((e) => e.toMap()).toList();
    prefs.setString(_prefsKey, jsonEncode(list));
  }

  void _startCleanupTimer() {
    _cleanupTimer = Timer.periodic(const Duration(hours: 1), (_) async {
      final now = DateTime.now();
      _items.removeWhere((e) =>
          e.read && e.readAt != null && now.difference(e.readAt!).inHours >= 24);
      await _save();
      notifyListeners();
    });
  }
}

/// Firebase ve local notification yönetimi
class PushService {
  static final PushService _instance = PushService._internal();
  factory PushService() => _instance;
  PushService._internal();

  final FirebaseMessaging _messaging = FirebaseMessaging.instance;
  final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();

  static const AndroidNotificationChannel _channel = AndroidNotificationChannel(
    'high_importance_channel',
    'Genel Bildirimler',
    description: 'Önemli bildirimler için kanal',
    importance: Importance.high,
  );

  Future<void> init(NotificationStore store) async {
    await _messaging.requestPermission();
    await _messaging.subscribeToTopic("all");

    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosInit = DarwinInitializationSettings();
    const initSettings =
        InitializationSettings(android: androidInit, iOS: iosInit);

    await _local.initialize(initSettings);
    await _local
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(_channel);

    // 🔥 Foreground mesajlar
    FirebaseMessaging.onMessage.listen((message) async {
      await _handleMessage(message, store);
    });

    // 🔥 Arka plandan bildirime tıklanarak gelen mesajlar
    FirebaseMessaging.onMessageOpenedApp.listen((message) async {
      await _handleMessage(message, store);
    });

    // 🔥 Uygulama kapalıyken bildirime tıklanıp açıldığında
    final initialMessage = await _messaging.getInitialMessage();
    if (initialMessage != null) {
      await _handleMessage(initialMessage, store);
    }

    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
  }

  Future<void> _handleMessage(
      RemoteMessage message, NotificationStore store) async {
    final id = message.messageId ?? DateTime.now().microsecondsSinceEpoch.toString();
    final notif = message.notification;
    final dataTitle = message.data['title'];
    final dataBody = message.data['body'];

    final title = notif?.title ?? dataTitle ?? 'Bildirim';
    final body = notif?.body ?? dataBody ?? '';

    final item = NotificationItem(
      id: id,
      title: title,
      body: body,
      receivedAt: DateTime.now(),
    );

    await store.add(item);

    await _local.show(
      id.hashCode,
      title,
      body,
      NotificationDetails(
        android: AndroidNotificationDetails(
          _channel.id,
          _channel.name,
          channelDescription: _channel.description,
        ),
      ),
    );
  }
}

/// 🔥 Giriş noktası
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();

  final store = NotificationStore();
  await store.init();

  await PushService().init(store);

  runApp(ChangeNotifierProvider.value(value: store, child: const MyApp()));
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'WebView + Push',
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.indigo),
      home: const WebShell(),
    );
  }
}

class WebShell extends StatefulWidget {
  const WebShell({super.key});

  @override
  State<WebShell> createState() => _WebShellState();
}

class _WebShellState extends State<WebShell> {
  late final WebViewController _controller;
  bool _isLoading = true;
  static const String initialUrl = 'https://denizozbilgesigorta.com.tr';

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) => setState(() => _isLoading = true),
          onPageFinished: (_) => setState(() => _isLoading = false),
        ),
      )
      ..loadRequest(Uri.parse(initialUrl));
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<NotificationStore>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Deniz Özbilge Sigorta'),
        actions: [
          IconButton(
            icon: badges.Badge(
              showBadge: store.unreadCount > 0,
              badgeContent: Text(
                store.unreadCount.toString(),
                style: const TextStyle(color: Colors.white, fontSize: 10),
              ),
              child: const Icon(Icons.notifications),
            ),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const NotificationsPage()),
            ),
          ),
        ],
      ),
      body: Stack(
        children: [
          WebViewWidget(controller: _controller),
          if (_isLoading) const LinearProgressIndicator(minHeight: 2),
        ],
      ),
    );
  }
}

/// 📱 Bildirim listesi sayfası
class NotificationsPage extends StatelessWidget {
  const NotificationsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<NotificationStore>();
    return Scaffold(
      appBar: AppBar(title: const Text('Bildirimler')),
      body: store.items.isEmpty
          ? const Center(child: Text("Henüz bildirim yok."))
          : ListView.builder(
              itemCount: store.items.length,
              itemBuilder: (context, index) {
                final n = store.items[index];
                return ListTile(
                  title: Text(n.title),
                  subtitle: Text(n.body),
                  trailing: n.read
                      ? const Icon(Icons.done, color: Colors.grey)
                      : const Icon(Icons.new_releases, color: Colors.redAccent),
                  onTap: () async {
                    await store.markRead(n.id);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => NotificationDetailPage(item: n),
                      ),
                    );
                  },
                );
              },
            ),
    );
  }
}

/// 📩 Bildirim detay sayfası
class NotificationDetailPage extends StatelessWidget {
  final NotificationItem item;
  const NotificationDetailPage({super.key, required this.item});

  @override
  Widget build(BuildContext context) {
    final store = context.read<NotificationStore>();
    return Scaffold(
      appBar: AppBar(title: const Text('Bildirim Detayı')),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              item.title,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              item.body,
              style: const TextStyle(fontSize: 16),
            ),
            const Spacer(),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                ElevatedButton.icon(
                  icon: const Icon(Icons.delete),
                  label: const Text("Sil"),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.redAccent,
                  ),
                  onPressed: () async {
                    await store.delete(item.id);
                    Navigator.pop(context);
                  },
                ),
                ElevatedButton.icon(
                  icon: const Icon(Icons.arrow_back),
                  label: const Text("Geri"),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
