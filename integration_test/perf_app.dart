import 'package:flutter_driver/driver_extension.dart';
import 'package:lucid/main.dart' as app;

/// The real app with the Flutter Driver extension (T-51). Not shipped.
void main() {
  enableFlutterDriverExtension();
  app.main();
}
