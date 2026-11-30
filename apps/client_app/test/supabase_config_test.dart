import 'package:client_app/config/supabase_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SupabaseConfig Environment Resolution', () {
    test('defaults to development when THQ_ENV is empty and using dev URL', () {
      final env = SupabaseConfig.resolveEnvironment(
        rawEnv: '',
        rawUrl: 'https://yguzrxcdvyimjrfvtcvp.supabase.co',
      );
      expect(env, equals('development'));
    });

    test('defaults to production when THQ_ENV is empty and using non-dev URL', () {
      final env = SupabaseConfig.resolveEnvironment(
        rawEnv: '',
        rawUrl: 'https://prod-ref-abcdef.supabase.co',
      );
      expect(env, equals('production'));
    });

    test('respects explicit THQ_ENV regardless of URL', () {
      expect(
        SupabaseConfig.resolveEnvironment(
          rawEnv: 'staging',
          rawUrl: 'https://yguzrxcdvyimjrfvtcvp.supabase.co',
        ),
        equals('staging'),
      );

      expect(
        SupabaseConfig.resolveEnvironment(
          rawEnv: 'production',
          rawUrl: 'https://custom-domain.com',
        ),
        equals('production'),
      );

      expect(
        SupabaseConfig.resolveEnvironment(
          rawEnv: 'test',
          rawUrl: 'http://localhost:54321',
        ),
        equals('test'),
      );
    });
  });

  group('SupabaseConfig Fail-Fast Validation', () {
    const devUrl = 'https://yguzrxcdvyimjrfvtcvp.supabase.co';
    const devKey = 'sb_publishable_NPqpotKR9BOujU4KgeDu-A_JI6sZIlJ';
    const prodUrl = 'https://flexi-erp-prod.supabase.co';
    const prodKey = 'sb_publishable_PROD_CUSTOM_KEY_1234567890';

    test('throws StateError when production points to development instance', () {
      expect(
        () => SupabaseConfig.validateValues(
          env: 'production',
          url: devUrl,
          publishableKey: prodKey,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('Misconfigured production environment'),
          ),
        ),
      );
    });

    test('throws StateError when production uses default development publishable key', () {
      expect(
        () => SupabaseConfig.validateValues(
          env: 'production',
          url: prodUrl,
          publishableKey: devKey,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('cannot use the development publishable key'),
          ),
        ),
      );
    });

    test('allows valid production configuration', () {
      expect(
        () => SupabaseConfig.validateValues(
          env: 'production',
          url: prodUrl,
          publishableKey: prodKey,
        ),
        returnsNormally,
      );
    });

    test('allows development environment with development credentials', () {
      expect(
        () => SupabaseConfig.validateValues(
          env: 'development',
          url: devUrl,
          publishableKey: devKey,
        ),
        returnsNormally,
      );
    });

    test('allows test environment with local development credentials', () {
      expect(
        () => SupabaseConfig.validateValues(
          env: 'test',
          url: 'http://localhost:54321',
          publishableKey: devKey,
        ),
        returnsNormally,
      );
    });

    test('rejects insecure non-localhost HTTP URL', () {
      expect(
        () => SupabaseConfig.validateValues(
          env: 'development',
          url: 'http://insecure-remote.supabase.co',
          publishableKey: devKey,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('Must be a valid HTTPS URL'),
          ),
        ),
      );
    });
  });

  group('SupabaseConfig Active Runtime Instance', () {
    test('resolves active environment safely without throwing', () {
      expect(SupabaseConfig.environment, isNotEmpty);
      expect(SupabaseConfig.isProduction, isFalse);
      expect(SupabaseConfig.isDevelopment, isTrue);
      expect(SupabaseConfig.url, isNotEmpty);
      expect(SupabaseConfig.publishableKey, isNotEmpty);
      expect(() => SupabaseConfig.validate(), returnsNormally);
    });
  });
}
