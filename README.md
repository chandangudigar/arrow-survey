# Arrow Survey

Flutter app for recording field surveys under work orders, backed by Firebase
(Auth, Firestore, Storage, App Check).

- `lib/` — app source
- `firestore.rules` — Firestore security rules enforcing the admin/user roles
- `firebase.json`, `.firebaserc` — Firebase CLI config (project `arrow-survey`)

`lib/firebase_options.dart` and the native Firebase config files are not in
git. Generate them with `flutterfire configure --project=arrow-survey` before
the first build.

## Run the app

```bash
flutter pub get
flutter run
```

## Deploy the security rules

```bash
firebase deploy --only firestore:rules
```
