# Flutter & Dart
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.embedding.**

# Firebase & Google Play Services
-keepattributes Signature
-keepattributes *Annotation*
-keep class com.google.firebase.** { *; }
-dontwarn com.google.firebase.**
-dontwarn com.google.android.gms.**

# Flutter Secure Storage / Tink
-keepclassmembers class * extends com.google.crypto.tink.shaded.protobuf.GeneratedMessageLite { *; }
-dontwarn com.google.crypto.tink.**

# Image Picker / File Picker / Geolocator
-dontwarn androidx.lifecycle.**
-dontwarn org.codehaus.mojo.animal_sniffer.IgnoreJRERequirement

# Razorpay payment SDK
-keep class com.razorpay.** { *; }
-dontwarn com.razorpay.**

# Mappls SDK (MapmyIndia)
-keep class com.mappls.sdk.** { *; }
-dontwarn com.mappls.sdk.**

# Location & background services
-dontwarn io.flutter.plugins.firebasemessaging.**
-dontwarn io.flutter.plugins.firebaseauth.**

# Preserve native methods and JNI
-keepclasseswithmembers class * {
    native <methods>;
}

# Preserve model/data classes used with Firebase/JSON serialization
-keepclassmembers class * {
    @com.google.gson.annotations.SerializedName *;
}
