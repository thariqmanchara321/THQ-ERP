class KioskConfig {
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

  static String get environment {
    final trimmed = _rawEnv.trim();
    if (trimmed.isNotEmpty) return trimmed.toLowerCase();
    return _rawUrl.contains(_defaultDevRef) ? 'development' : 'production';
  }

  static String get supabaseUrl {
    if (environment == 'production' && _rawUrl.contains(_defaultDevRef)) {
      throw StateError('Production kiosk build cannot point to dev Supabase.');
    }
    return _rawUrl;
  }

  static String get publishableKey {
    if (environment == 'production' &&
        _rawPublishableKey == _defaultDevPublishableKey) {
      throw StateError('Production kiosk build requires production API key.');
    }
    return _rawPublishableKey;
  }

  static String get kioskActivateEndpoint =>
      '$supabaseUrl/functions/v1/kiosk-activate';
  static String get kioskSyncEndpoint => '$supabaseUrl/functions/v1/kiosk-sync';
}
