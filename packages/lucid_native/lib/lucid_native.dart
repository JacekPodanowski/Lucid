/// Lucid's native Android helpers. The Dart side lives in the app
/// (`lib/features/transcription/transcription_platform.dart`); this package
/// only ships the Kotlin plugin, so it is registered in every Flutter engine,
/// including the WorkManager background engine.
library;

/// Name of the method channel the plugin answers on.
const String lucidNativeChannel = 'lucid/transcription';
