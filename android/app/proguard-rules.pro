# Flutter
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.embedding.**

# Native PBKDF2 JNI entry points.
-keepclasseswithmembernames class com.mossapps.locker.MainActivity {
    native <methods>;
}

# pointycastle (crypto)
-keep class org.bouncycastle.** { *; }
-dontwarn org.bouncycastle.**

# Autofill service
-keep class com.mossapps.locker.AutofillService { *; }
-keep class com.mossapps.locker.AutofillSelectionActivity { *; }
