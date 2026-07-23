import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'background_keepalive_service.dart';

final backgroundKeepAliveServiceProvider = Provider<BackgroundKeepAliveService>((ref) {
  return BackgroundKeepAliveService();
});
