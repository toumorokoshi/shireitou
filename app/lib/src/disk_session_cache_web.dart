/// Web stub for [SessionDiskCache].
library;

import 'disk_session_cache.dart';

/// On web, returns a [NoopSessionDiskCache] (in-memory caching still applies).
SessionDiskCache createPlatformSessionDiskCache() =>
    const NoopSessionDiskCache();
