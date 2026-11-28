import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform;

/// Firebase configuration for project `chess-19a30` (values come from google-services.json).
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
    apiKey: 'AIzaSyCF3z3RrWE55YGMEJHCa3PkCk9UJqMn-xs',
    appId: '1:937119390492:android:0fbaddd1583de290ee78d9',
    messagingSenderId: '937119390492',
    projectId: 'chess-19a30',
    databaseURL: 'https://chess-19a30-default-rtdb.asia-southeast1.firebasedatabase.app',
    storageBucket: 'chess-19a30.firebasestorage.app',
  );
}
