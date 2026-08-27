package com.metatraderx.android_app

import io.flutter.embedding.android.FlutterFragmentActivity

// FlutterFragmentActivity, not FlutterActivity: the App Lock feature's
// local_auth biometric prompt needs a FragmentActivity to host
// androidx.biometric.BiometricPrompt.
class MainActivity : FlutterFragmentActivity()
