import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform;

/// Firebase configuration for project `hackdavid-ca4c5` (values come from google-services.json).
///
/// These identifiers are NOT secrets: access is enforced by `firestore.rules` and `database.rules.json`.
/// Only Android is configured. To add iOS / web run `flutterfire configure` and replace this file.
class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) {
      throw UnsupportedError('Web is not configured. Run `flutterfire configure`.');
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      default:
        throw UnsupportedError('This platform is not configured. Run `flutterfire configure`.');
    }
  }

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: 'AIzaSyDgE0AsMAUAePHBoA1HqWOUOaDxtei4Yvc',
    appId: '1:110531646012:android:406bf75f40335e707b6939',
    messagingSenderId: '110531646012',
    projectId: 'hackdavid-ca4c5',
    databaseURL: 'https://hackdavid-ca4c5-default-rtdb.firebaseio.com',
    storageBucket: 'hackdavid-ca4c5.firebasestorage.app',
  );
}
