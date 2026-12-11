import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Thin wrapper around flutter_local_notifications (version pinned in pubspec.yaml).
///
/// There is no server in this project (no Cloud Functions / FCM), so notifications are raised by the app itself:
/// * live: [TournamentWatcher] listens to the tournaments you joined and calls [show] the moment a tournament or
///   your next game starts (works while the app is open or still running in the background);
/// * planned: [schedule] registers a reminder with the phone's alarm service for the tournament's start time, which
///   fires even when the app is closed.
class NotificationService {
  static final NotificationService instance = NotificationService._();
  NotificationService._();

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  bool get ready => _ready;

  /// Called with the payload of a tapped notification, e.g. `t:ABC123` or `g:-Nxyz`.
  void Function(String payload)? onTap;

  static const AndroidNotificationDetails _android = AndroidNotificationDetails(
    'tournaments',
    'Tournaments',
    channelDescription: 'Tournament and match start alerts',
    importance: Importance.high,
    priority: Priority.high,
  );
  static const NotificationDetails _details = NotificationDetails(android: _android);

  Future<void> init() async {
    if (_ready) return;
    try {
      tzdata.initializeTimeZones();
      await _plugin.initialize(
        const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
        onDidReceiveNotificationResponse: (r) {
          final p = r.payload;
          if (p != null && p.isNotEmpty) onTap?.call(p);
        },
      );
      await _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission();
      _ready = true;
    } catch (e) {
      debugPrint('Notifications unavailable: $e');
    }
  }

  /// Payload of the notification that cold-started the app, if any.
  Future<String?> launchPayload() async {
    try {
      final d = await _plugin.getNotificationAppLaunchDetails();
      if (d != null && d.didNotificationLaunchApp) return d.notificationResponse?.payload;
    } catch (_) {}
    return null;
  }

  /// Stable positive 31-bit id for a string key (the plugin needs int ids).
  static int idFor(String key, [int salt = 0]) => ((key.hashCode & 0x3fffffff) + salt) & 0x3fffffff;

  Future<void> show({required int id, required String title, required String body, String? payload}) async {
    if (!_ready) return;
    try {
      await _plugin.show(id, title, body, _details, payload: payload);
    } catch (e) {
      debugPrint('Notification failed: $e');
    }
  }

  Future<void> schedule({required int id, required String title, required String body, required DateTime when, String? payload}) async {
    if (!_ready || !when.isAfter(DateTime.now().add(const Duration(seconds: 5)))) return;
    try {
      await _plugin.zonedSchedule(
        id,
        title,
        body,
        tz.TZDateTime.from(when, tz.UTC),
        _details,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
        payload: payload,
      );
    } catch (e) {
      debugPrint('Could not schedule notification: $e');
    }
  }

  Future<void> cancel(int id) async {
    if (!_ready) return;
    try {
      await _plugin.cancel(id);
    } catch (_) {}
  }
}
