/// Environment and Supabase infrastructure configuration.
///
/// Provides centralized access to Supabase credentials, backend URLs,
/// and runtime environment classification with strict fail-fast validation
/// to prevent production builds from inadvertently connecting to development
/// databases or using development credentials.
class SupabaseConfig {
  static const String _defaultDevRef = 'yguzrxcdvyimjrfvtcvp';
  static const String _defaultDevUrl =
      'https://yguzrxcdvyimjrfvtcvp.supabase.co';
  static const String _defaultDevPublishableKey =
      'sb_publishable_NPqpotKR9BOujU4KgeDu-A_JI6sZIlJ';

  static const String _rawUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: _defaultDevUrl,
  );

  static const String _rawPublishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
    defaultValue: _defaultDevPublishableKey,
  );

  static const String _rawEnv = String.fromEnvironment(
    'THQ_ENV',
    defaultValue: '',
  );

  /// Resolves the effective runtime environment string based on raw inputs.
  static String resolveEnvironment({
    required String rawEnv,
    required String rawUrl,
  }) {
    final trimmed = rawEnv.trim();
    if (trimmed.isNotEmpty) {
      return trimmed.toLowerCase();
    }
    return rawUrl.contains(_defaultDevRef) ? 'development' : 'production';
  }

  /// Resolved runtime environment ('production', 'development', 'staging', 'test').
  ///
  /// If THQ_ENV is not explicitly defined:
  /// - Defaults to 'development' when connected to the development Supabase project.
  /// - Defaults to 'production' when connected to an external or custom Supabase instance.
  static String get environment => resolveEnvironment(
        rawEnv: _rawEnv,
        rawUrl: _rawUrl,
      );

  /// Active Supabase project URL.
  ///
  /// Throws [StateError] if production environment is configured to connect
  /// to the development Supabase database.
  static String get url {
    validate();
    return _rawUrl;
  }

  /// Active Supabase publishable API key.
  ///
  /// Throws [StateError] if production environment is configured with the
  /// default development publishable key.
  static String get publishableKey {
    validate();
    return _rawPublishableKey;
  }

  static bool get isProduction => environment == 'production';
  static bool get isDevelopment => environment == 'development';
  static bool get isStaging => environment == 'staging';
  static bool get isTest => environment == 'test';

  /// Performs fail-fast assertion on arbitrary values.
  ///
  /// Validates that:
  /// 1. Production builds NEVER point to the development database project.
  /// 2. Production builds NEVER reuse the default development publishable key.
  /// 3. Supabase URL is well-formed with a secure HTTPS scheme (or localhost for local testing).
  static void validateValues({
    required String env,
    required String url,
    required String publishableKey,
  }) {
    if (env == 'production') {
      if (url.contains(_defaultDevRef)) {
        throw StateError(
          'FATAL: Misconfigured production environment! '
          'Production environment cannot connect to development Supabase instance ($url). '
          'Provide production credentials via --dart-define=SUPABASE_URL=... and '
          '--dart-define=SUPABASE_PUBLISHABLE_KEY=...',
        );
      }
      if (publishableKey == _defaultDevPublishableKey) {
        throw StateError(
          'FATAL: Misconfigured production environment! '
          'Production environment cannot use the development publishable key. '
          'Provide a production publishable key via --dart-define=SUPABASE_PUBLISHABLE_KEY=...',
        );
      }
    }

    final parsedUri = Uri.tryParse(url);
    if (parsedUri == null ||
        (!parsedUri.isScheme('https') &&
            !(parsedUri.isScheme('http') &&
                (parsedUri.host == 'localhost' ||
                    parsedUri.host == '127.0.0.1')))) {
      throw StateError(
        'FATAL: Invalid SUPABASE_URL: "$url". Must be a valid HTTPS URL (or http://localhost for local tests).',
      );
    }
  }

  /// Performs fail-fast assertion on the active compile-time configuration.
  static void validate() {
    validateValues(
      env: environment,
      url: _rawUrl,
      publishableKey: _rawPublishableKey,
    );
  }
}
