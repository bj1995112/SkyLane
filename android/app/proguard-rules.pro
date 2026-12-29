# SkyLane R8 keep rules.
# libbox (sing-ffi/gomobile style bindings): Go native code calls back
# into Java/Kotlin by name through JNI, and our Kotlin code implements
# libbox interfaces. Renaming/removing any of these breaks the kernel
# at runtime, so keep the whole binding surface.
# The bindings live in io.nekohasekai.libbox (see the Kotlin
# imports); a bare `libbox.**` rule matches nothing and R8 could
# rename/strip the JNI callback surface in release builds.
-keep class io.nekohasekai.libbox.** { *; }
-keep interface io.nekohasekai.libbox.** { *; }
-keep class go.** { *; }
# Our own classes: VpnService/BootReceiver are referenced from the
# manifest, KernelChannel/MainActivity from Flutter, and the kernel
# package implements libbox callbacks invoked from native code.
-keep class com.skylane.app.** { *; }
# Flutter embedding + plugins are invoked via JNI/reflection.
-keep class io.flutter.** { *; }
-keep class * extends io.flutter.embedding.engine.plugins.FlutterPlugin { *; }
# ML Kit barcode scanning (mobile_scanner bundled model) uses JNI and
# reflection; its consumer rules cover part of this, keep the rest.
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.** { *; }
-keep class androidx.camera.** { *; }
# Play Core (transitive via Flutter/ML Kit): splitcompat/splitinstall/
# tasks classes are referenced but not packaged in this sideloaded APK;
# R8 reports them as Missing classes. We don't use Play split delivery,
# so dontwarn + keep any present entry points.
-dontwarn com.google.android.play.core.splitcompat.**
-dontwarn com.google.android.play.core.splitinstall.**
-dontwarn com.google.android.play.core.tasks.**
-dontwarn com.google.android.play.core.**
-keep class com.google.android.play.core.** { *; }
# Kotlin coroutines / metadata needed by reflection-based dispatch.
-keepattributes Signature, InnerClasses, EnclosingMethod, *Annotation*
-dontwarn org.jetbrains.kotlin.**
