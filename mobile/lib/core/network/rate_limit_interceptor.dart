import 'dart:math';
import 'package:dio/dio.dart';

/// Shared Dio interceptor that enforces HTTP 429 cooldowns locally,
/// prevents infinite retry loops, preserves user state, and applies
/// exponential backoff with jitter for transient 502/503/504 GET failures.
class RateLimitInterceptor extends Interceptor {
  static final Map<String, DateTime> _cooldownUntil = {};
  static final Random _rng = Random();

  static void clearCooldowns() => _cooldownUntil.clear();

  static int remainingCooldownSeconds(String path) {
    final until = _cooldownUntil[path];
    if (until == null) return 0;
    final diff = until.difference(DateTime.now()).inSeconds;
    if (diff <= 0) {
      _cooldownUntil.remove(path);
      return 0;
    }
    return diff;
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final remaining = remainingCooldownSeconds(options.path);
    if (remaining > 0) {
      handler.reject(
        DioException(
          requestOptions: options,
          type: DioExceptionType.badResponse,
          response: Response(
            requestOptions: options,
            statusCode: 429,
            data: {
              'success': false,
              'error': 'RATE_LIMIT_EXCEEDED',
              'message': 'Too many requests. Please wait ${remaining}s and try again.',
              'retry_after': remaining,
            },
          ),
          message: 'Too many requests. Please wait ${remaining}s and try again.',
        ),
      );
      return;
    }
    handler.next(options);
  }

  @override
  Future<void> onError(DioException err, ErrorInterceptorHandler handler) async {
    final status = err.response?.statusCode;
    if (status == 429) {
      int retryAfter = 30;
      final headerVal = err.response?.headers.value('retry-after');
      if (headerVal != null) {
        retryAfter = int.tryParse(headerVal) ?? retryAfter;
      } else if (err.response?.data is Map && (err.response!.data as Map)['retry_after'] != null) {
        retryAfter = int.tryParse((err.response!.data as Map)['retry_after'].toString()) ?? retryAfter;
      }
      final clamped = retryAfter.clamp(1, 600);
      _cooldownUntil[err.requestOptions.path] = DateTime.now().add(Duration(seconds: clamped));

      final friendlyMsg = 'Too many requests. Please wait ${clamped}s and try again.';
      handler.next(
        DioException(
          requestOptions: err.requestOptions,
          response: err.response,
          type: err.type,
          error: friendlyMsg,
          message: friendlyMsg,
        ),
      );
      return;
    }

    // Exponential backoff with jitter for idempotent GET on transient 502/503/504
    final isTransient = status == 502 || status == 503 || status == 504;
    final retryCount = (err.requestOptions.extra['rl_retries'] as int?) ?? 0;
    if (isTransient && err.requestOptions.method.toUpperCase() == 'GET' && retryCount < 2) {
      final baseMs = 400 * pow(2, retryCount).toInt();
      final jitterMs = _rng.nextInt(250);
      await Future.delayed(Duration(milliseconds: baseMs + jitterMs));
      try {
        final opts = err.requestOptions;
        opts.extra['rl_retries'] = retryCount + 1;
        final dio = Dio(BaseOptions(
          connectTimeout: opts.connectTimeout,
          receiveTimeout: opts.receiveTimeout,
        ));
        final resp = await dio.fetch(opts);
        handler.resolve(resp);
        return;
      } catch (_) {}
    }

    handler.next(err);
  }
}
