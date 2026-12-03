import 'package:arrow_survey/screens/settings_screen.dart';
import 'package:arrow_survey/screens/survey_detail_screen.dart';
import 'package:arrow_survey/screens/survey_form_screen.dart';
import 'package:arrow_survey/screens/signin_screen.dart';
import 'package:arrow_survey/screens/survey_list_screen.dart';
import 'package:arrow_survey/screens/workorder_screen.dart';
import 'package:arrow_survey/providers/auth_provider.dart';
import 'package:arrow_survey/providers/user_admin_provider.dart';
import 'package:arrow_survey/providers/workorder_provider.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:flutter/foundation.dart';
import 'package:provider/provider.dart';
import 'firebase_options.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  var firebaseOk = true;
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  } catch (e) {
    print('Firebase initialization failed: $e');
    firebaseOk = false;
    // keep running the app so we can surface a helpful message instead of crashing
  }

  if (firebaseOk) {
    // Keep everything read on disk and never evict it, so lists load from the
    // device while the server copy is fetched. Must run before any read.
    FirebaseFirestore.instance.settings = const Settings(
      persistenceEnabled: true,
      cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
    );

    try {
      // Debug builds use the debug provider, which prints a token that must be
      // registered under App Check > Apps > Manage debug tokens for each device
      // or emulator. Release builds attest with the real platform providers.
      await FirebaseAppCheck.instance.activate(
        providerAndroid: kDebugMode
            ? const AndroidDebugProvider()
            
            : const AndroidPlayIntegrityProvider(),
        providerApple: kDebugMode
            ? const AppleDebugProvider()
            : const AppleAppAttestWithDeviceCheckFallbackProvider(),
      );
    } catch (e) {
      // App Check is an optional hardening layer; never block startup over it.
      print('App Check activation failed: $e');
    }
  }

  runApp(ArrowSurveyApp(firebaseInitialized: firebaseOk));
}

class ArrowSurveyApp extends StatelessWidget {
  final bool firebaseInitialized;
  const ArrowSurveyApp({super.key, required this.firebaseInitialized});

  @override
  Widget build(BuildContext context) {
    if (!firebaseInitialized) {
      return MaterialApp(
        title: 'Arrow Survey',
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
          useMaterial3: true,
        ),
        home: Scaffold(
          appBar: AppBar(title: const Text('Configuration Required')),
          body: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: const [
                Text('Firebase is not configured for this app.', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                SizedBox(height: 8),
                Text('Make sure google-services.json is present and correctly configured.')
              ],
            ),
          ),
        ),
      );
    }

    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AuthProvider()),
        ChangeNotifierProvider(create: (_) => WorkorderProvider()),
        ChangeNotifierProvider(create: (_) => UserAdminProvider()),
      ],
      child: MaterialApp(
        title: 'Arrow Survey',
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
          useMaterial3: true,
        ),
        home: const RootScreen(firebaseInitialized: true),
        routes: {
          SignInScreen.routeName: (_) => const SignInScreen(),
          WorkorderScreen.routeName: (_) => const WorkorderScreen(),
          SurveyListScreen.routeName: (_) => const SurveyListScreen(),
          SettingsScreen.routeName: (_) => const SettingsScreen(),
          SurveyDetailScreen.routeName: (_) => const SurveyDetailScreen(),
          SurveyFormScreen.routeName: (_) => const SurveyFormScreen(),
        },
      ),
    );
  }
}

class RootScreen extends StatelessWidget {
  final bool firebaseInitialized;
  const RootScreen({super.key, required this.firebaseInitialized});

  @override
  Widget build(BuildContext context) {
    final authProvider = Provider.of<AuthProvider>(context);
    if (authProvider.isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return authProvider.isSignedIn ? const WorkorderScreen() : const SignInScreen();
  }
}