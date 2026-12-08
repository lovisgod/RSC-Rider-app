import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:rsc_rider/core/constants/api_endpoints.dart';
import 'package:rsc_rider/core/network/dio_client.dart';
import 'package:rsc_rider/core/utils/logger.dart';
import 'package:rsc_rider/features/delivery/data/datasources/sse_decoder.dart';
import 'package:rsc_rider/features/delivery/data/models/rider_location_fix_model.dart';
import 'package:rsc_rider/features/delivery/domain/entities/rider_location_fix_entity.dart';
import 'package:rsc_rider/features/delivery/domain/repositories/rider_location_repository.dart';

class RiderLocationRepositoryImpl implements RiderLocationRepository {
  const RiderLocationRepositoryImpl(this._client);

  final DioClient _client;

  @override
  Stream<RiderLocationFixEntity> streamLocation(
    String orderId, {
    void Function(bool isReconnecting)? onConnectionStatusChanged,
  }) {
    late final StreamController<RiderLocationFixEntity> controller;
    final cancelToken = CancelToken();
    final cancelSignal = Completer<void>();
    var stopped = false;
    var attempt = 0;

    Future<void> run() async {
      while (!stopped) {
        try {
          appLogger.i(
            '[RiderLocationStream] Connecting (attempt ${attempt + 1}) '
            'for order $orderId',
          );
          final response = await _client.dio.get<ResponseBody>(
            ApiEndpoints.riderLocationStream,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.stream,
              // A long-lived SSE feed can go quiet between heartbeats; the
              // client-wide 30s receiveTimeout would otherwise tear it down
              // and force a reconnect. Duration.zero disables it here only.
              receiveTimeout: Duration.zero,
              headers: const {'Accept': 'text/event-stream'},
            ),
          );
          appLogger.i('[RiderLocationStream] Connected for order $orderId');
          attempt = 0;
          onConnectionStatusChanged?.call(false);

          final decoder = SseDecoder();
          await for (final bytes in response.data!.stream) {
            if (stopped) break;
            final text = utf8.decode(bytes, allowMalformed: true);
            for (final payload in decoder.addChunk(text)) {
              dynamic decoded;
              try {
                decoded = jsonDecode(payload);
              } on FormatException {
                // The backend sends plain-text error messages (e.g. "Order
                // not found") as a bare `data:` line rather than JSON — call
                // that out distinctly so it isn't mistaken for a client-side
                // parsing bug when read back in the logs.
                appLogger.w(
                  '[RiderLocationStream] Backend sent a non-JSON event '
                  '(likely a rejection) for order $orderId: $payload',
                );
                continue;
              }
              final fixJson = _unwrapFixPayload(decoded);
              if (fixJson['latitude'] == null || fixJson['longitude'] == null) {
                // Envelope with no coordinates yet (e.g. `{"data":{}}`) —
                // the backend's heartbeat while NavNaija has no fix for this
                // rider yet. Not an error; just nothing to show.
                appLogger.d(
                  '[RiderLocationStream] Heartbeat with no fix: $payload',
                );
                continue;
              }
              try {
                final fix = RiderLocationFixModel.fromJson(fixJson).toEntity();
                // The feed is rider-scoped, not order-scoped — it can carry
                // fixes for other master orders (e.g. a batched delivery),
                // so only forward the one this caller asked about.
                if (fix.masterOrderId != orderId) continue;
                appLogger.d(
                  '[RiderLocationStream] Fix: ${fix.latitude}, '
                  '${fix.longitude} @ ${fix.recordedAt}',
                );
                if (!stopped) controller.add(fix);
              } catch (e) {
                appLogger.w(
                  '[RiderLocationStream] Failed to parse event: $payload',
                  error: e,
                );
              }
            }
          }
          if (!stopped) {
            appLogger.w(
              '[RiderLocationStream] Closed by server for order $orderId '
              '— reconnecting.',
            );
          }
        } on DioException catch (e) {
          if (e.type == DioExceptionType.cancel) {
            stopped = true;
            break;
          }
          if (e.response?.statusCode == 401) {
            appLogger.w(
              '[RiderLocationStream] Unauthorized — stopping (session '
              'expiry is handled globally).',
            );
            stopped = true;
            break;
          }
          appLogger.w(
            '[RiderLocationStream] Connection error '
            '(status ${e.response?.statusCode}): ${e.response?.data}',
          );
        } catch (e) {
          appLogger.w(
            '[RiderLocationStream] Unexpected stream error.',
            error: e,
          );
        }

        if (stopped) break;
        attempt++;
        onConnectionStatusChanged?.call(true);
        final delay = _backoffDelay(attempt);
        appLogger.i(
          '[RiderLocationStream] Reconnecting in ${delay.inSeconds}s '
          '(attempt ${attempt + 1}) for order $orderId',
        );
        await Future.any<void>([
          Future<void>.delayed(delay),
          cancelSignal.future,
        ]);
      }
      appLogger.i('[RiderLocationStream] Stopped for order $orderId');
      await controller.close();
    }

    controller = StreamController<RiderLocationFixEntity>(
      onListen: () => unawaited(run()),
      onCancel: () {
        stopped = true;
        cancelToken.cancel('Rider location stream cancelled.');
        if (!cancelSignal.isCompleted) cancelSignal.complete();
      },
    );
    return controller.stream;
  }

  // 2s, 4s, 8s, 16s, capped at 30s from the 5th attempt onward.
  Duration _backoffDelay(int attempt) {
    const delaysSeconds = [2, 4, 8, 16, 30];
    final maxIndex = delaysSeconds.length - 1;
    final rawIndex = attempt - 1;
    final index = rawIndex < 0
        ? 0
        : (rawIndex > maxIndex ? maxIndex : rawIndex);
    return Duration(seconds: delaysSeconds[index]);
  }

  // The backend sometimes wraps the fix in a `{"data": {...}}` envelope
  // (notably the empty `{"data":{}}` heartbeat sent while NavNaija has no
  // fix yet) and sometimes doesn't — unwrap it if present so callers always
  // see a flat map.
  Map<String, dynamic> _unwrapFixPayload(dynamic decoded) {
    if (decoded is! Map<String, dynamic>) return const {};
    final inner = decoded['data'];
    return inner is Map<String, dynamic> ? inner : decoded;
  }
}
