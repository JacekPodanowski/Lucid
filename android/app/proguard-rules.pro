# Flutter rules are compiled into the base Flutter Gradle script.

# Own Kotlin code: method channels, the lucid_native plugin (decoder, battery, progress
# notification) and the WorkManager entry points that run in a background Flutter engine.
-keep class com.lucid.lucid.** { *; }
-keep class com.lucid.lucid_native.** { *; }
-keep class dev.fluttercommunity.workmanager.** { *; }

# sherpa_onnx / ONNX Runtime are loaded through JNI/FFI.
-keep class com.k2fsa.sherpa.onnx.** { *; }
-keep class ai.onnxruntime.** { *; }

# flutter_local_notifications was removed (it crashed in release because R8 stripped the
# Gson type info). If a notification plugin using Gson comes back, add:
#   -keepattributes Signature
#   -keep class com.google.gson.reflect.TypeToken { *; }
#   -keep class * extends com.google.gson.reflect.TypeToken

# commons-compress (tar.bz2 model unpacking in lucid_native) names optional codecs that are not bundled.
-dontwarn org.apache.commons.compress.**
-dontwarn com.github.luben.zstd.**
-dontwarn org.tukaani.xz.**
-dontwarn org.brotli.dec.**
-dontwarn org.objectweb.asm.**
-dontwarn javax.annotation.**
-keep class org.apache.commons.compress.archivers.tar.** { *; }
-keep class org.apache.commons.compress.compressors.bzip2.** { *; }
