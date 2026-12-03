Firebase setup (newflutter_app)
---------------------------------

This folder contains placeholder Firebase configuration files. Do NOT commit real credentials to source control.

Files added as placeholders:

- `android/app/google-services.json` — Android Firebase config. Replace with the file you download from the Firebase Console for the Android app with package name `com.example.newflutter_app`.
- `ios/Runner/GoogleService-Info.plist` — iOS Firebase config. Replace with the file you download from the Firebase Console for the iOS app with bundle id `com.example.newflutter_app`.

How to obtain real config files

1. Open https://console.firebase.google.com and create or select your Firebase project.
2. Add an Android app using package name `com.example.newflutter_app`. Download the generated `google-services.json` and copy it to `android/app/`.
3. Add an iOS app using bundle id `com.example.newflutter_app`. Download the generated `GoogleService-Info.plist` and copy it to `ios/Runner/`.

Optional — use the FlutterFire CLI (recommended):

1. Install FlutterFire CLI:

```bash
dart pub global activate flutterfire_cli
```

2. From the project root run:

```bash
flutterfire configure
```

This will generate `lib/firebase_options.dart` and update initialization code so you can call:

```dart
await Firebase.initializeApp(
  options: DefaultFirebaseOptions.currentPlatform,
);
```

Security / Git

- Add the real `google-services.json` and `GoogleService-Info.plist` to `.gitignore` (this repo already ignores them in `newflutter_app/.gitignore`).
