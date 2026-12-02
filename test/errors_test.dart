import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  group('classifyFailure', () {
    test('auth and bad request are provider-fatal', () {
      expect(
        classifyFailure(const ProviderAuthException('x')),
        FailureKind.providerFatal,
      );
      expect(
        classifyFailure(const BadRequestException('x')),
        FailureKind.providerFatal,
      );
    });

    test('rate limits and server errors are transient', () {
      expect(
        classifyFailure(const RateLimitedException('x')),
        FailureKind.transient,
      );
      expect(
        classifyFailure(const ProviderServerException('x')),
        FailureKind.transient,
      );
      expect(
        classifyFailure(const AirouterNetworkException('x')),
        FailureKind.transient,
      );
      expect(
        classifyFailure(const AirouterTimeoutException('x')),
        FailureKind.transient,
      );
    });

    test('offline, unsupported and parsing errors are request-fatal', () {
      expect(
        classifyFailure(const OfflineException('x')),
        FailureKind.fatalRequest,
      );
      expect(
        classifyFailure(
          const UnsupportedCapabilityException('x'),
        ),
        FailureKind.fatalRequest,
      );
      expect(
        classifyFailure(
          const JsonParsingException('x', raw: 'not json'),
        ),
        FailureKind.fatalRequest,
      );
      expect(
        classifyFailure(
          const NoProviderAvailableException('x'),
        ),
        FailureKind.fatalRequest,
      );
    });

    test('unknown subclasses fall back to transient', () {
      expect(
        classifyFailure(const AirouterException('mystery')),
        FailureKind.transient,
      );
    });
  });

  group('FailoverPolicy', () {
    test('cooldownForTier clamps to the last tier', () {
      const policy = FailoverPolicy();
      expect(policy.cooldownForTier(0), const Duration(seconds: 5));
      expect(policy.cooldownForTier(1), const Duration(seconds: 30));
      expect(policy.cooldownForTier(2), const Duration(minutes: 2));
      expect(policy.cooldownForTier(99), const Duration(minutes: 2));
    });

    test('empty tiers yield a zero cooldown', () {
      const policy = FailoverPolicy(cooldownTiers: []);
      expect(policy.cooldownForTier(3), Duration.zero);
    });
  });

  group('throwTransportError', () {
    test('401 becomes ProviderAuthException with the server message', () {
      final response = jsonResponse(
        <String, dynamic>{
          'error': <String, dynamic>{'message': 'bad key'},
        },
        status: 401,
      );
      expect(
        () => throwTransportError(response, providerId: 'openai'),
        throwsA(
          isA<ProviderAuthException>()
              .having((e) => e.statusCode, 'status', 401)
              .having((e) => e.message, 'message', 'bad key')
              .having((e) => e.providerId, 'provider', 'openai'),
        ),
      );
    });

    test('429 parses Retry-After into a duration', () {
      final response = jsonResponse(
        <String, dynamic>{
          'error': <String, dynamic>{'message': 'quota'},
        },
        status: 429,
        headers: <String, String>{'retry-after': '7'},
      );
      expect(
        () => throwTransportError(response, providerId: 'openai'),
        throwsA(
          isA<RateLimitedException>().having(
              (e) => e.retryAfter, 'retryAfter', const Duration(seconds: 7)),
        ),
      );
    });

    test('5xx becomes ProviderServerException', () {
      final response = emptyResponse(status: 503);
      expect(
        () => throwTransportError(response, providerId: 'openai'),
        throwsA(
          isA<ProviderServerException>()
              .having((e) => e.statusCode, 'status', 503),
        ),
      );
    });

    test('other statuses become BadRequestException with the body kept', () {
      final response = jsonResponse(
        <String, dynamic>{'message': 'unsupported parameter'},
        status: 400,
      );
      expect(
        () => throwTransportError(response, providerId: 'openai'),
        throwsA(
          isA<BadRequestException>()
              .having((e) => e.statusCode, 'status', 400)
              .having((e) => e.responseBody, 'body', contains('unsupported')),
        ),
      );
    });

    test('extractApiErrorMessage understands provider shapes', () {
      expect(
        extractApiErrorMessage(
          <String, dynamic>{
            'error': <String, dynamic>{'message': 'a'},
          },
        ),
        'a',
      );
      expect(
        extractApiErrorMessage(<String, dynamic>{'message': 'b'}),
        'b',
      );
      expect(extractApiErrorMessage(<String, dynamic>{'error': 'c'}), 'c');
      expect(extractApiErrorMessage(null), isNull);
      expect(extractApiErrorMessage(<String, dynamic>{}), isNull);
    });
  });

  group('exceptions', () {
    test('AllProvidersFailedException carries the failure chain', () {
      const error = AllProvidersFailedException(
        'boom',
        failures: <AirouterException>[
          RateLimitedException('first'),
          ProviderServerException('second'),
        ],
      );
      expect(error.failures, hasLength(2));
      expect(error.toString(), contains('AllProvidersFailedException'));
    });

    test('toString includes the provider id when present', () {
      const error = AirouterTimeoutException('timed out', providerId: 'groq');
      expect(error.toString(), contains('groq'));
    });
  });
}
