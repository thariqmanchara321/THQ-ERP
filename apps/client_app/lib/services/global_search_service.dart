import 'package:supabase_flutter/supabase_flutter.dart';

class GlobalSearchResult {
  final String entityType;
  final String entityId;
  final String publicId;
  final String title;
  final String subtitle;
  final String moduleKey;
  final String? locationId;
  final String? docDate;
  final Map<String, dynamic> metadata;

  const GlobalSearchResult({
    required this.entityType,
    required this.entityId,
    required this.publicId,
    required this.title,
    required this.subtitle,
    required this.moduleKey,
    required this.locationId,
    this.docDate,
    this.metadata = const {},
  });

  factory GlobalSearchResult.fromMap(Map<String, dynamic> map) =>
      GlobalSearchResult(
        entityType: map['entity_type']?.toString() ?? '',
        entityId: map['entity_id']?.toString() ?? '',
        publicId:
            map['public_id']?.toString() ??
            map['entity_ref']?.toString() ??
            '',
        title: map['title']?.toString() ?? '',
        subtitle: map['subtitle']?.toString() ?? '',
        moduleKey: map['module_key']?.toString() ?? '',
        locationId: map['location_id']?.toString(),
        docDate: map['doc_date']?.toString(),
        metadata: map['metadata'] is Map
            ? Map<String, dynamic>.from(map['metadata'] as Map)
            : const {},
      );
}

class UniversalAskResponse {
  final String intent;
  final String answer;
  final List<GlobalSearchResult> citations;
  final List<String> followUps;
  final List<Map<String, dynamic>> preparedCommands;
  final List<String> maskedFields;

  const UniversalAskResponse({
    required this.intent,
    required this.answer,
    required this.citations,
    required this.followUps,
    required this.preparedCommands,
    required this.maskedFields,
  });

  factory UniversalAskResponse.fromMap(Map<String, dynamic> map) =>
      UniversalAskResponse(
        intent: map['intent']?.toString() ?? 'general',
        answer: map['answer']?.toString() ?? '',
        citations: (map['citations'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => GlobalSearchResult.fromMap(Map<String, dynamic>.from(e)))
            .toList(growable: false),
        followUps: (map['follow_up_suggestions'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(growable: false),
        preparedCommands: (map['prepared_commands'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(growable: false),
        maskedFields: (map['masked_fields'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(growable: false),
      );
}

class GlobalSearchService {
  SupabaseClient get _supabase => Supabase.instance.client;

  Future<List<GlobalSearchResult>> search({
    required String tenantId,
    required String query,
    String? locationId,
    List<String>? entityTypes,
    int limit = 40,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    try {
      final result = await _supabase.rpc(
        'thq_universal_search_v860',
        params: {
          'p_tenant_id': tenantId,
          'p_query': q,
          'p_location_id': locationId,
          'p_entity_types': entityTypes,
          'p_limit': limit,
        },
      );
      if (result is Map && result['results'] is List) {
        return (result['results'] as List)
            .whereType<Map>()
            .map((r) => GlobalSearchResult.fromMap(Map<String, dynamic>.from(r)))
            .toList(growable: false);
      }
    } catch (_) {
      // Fallback to hardened global_search_v4 if v860 is unavailable
    }
    final legacy = await _supabase.rpc(
      'global_search_v4',
      params: {'p_tenant_id': tenantId, 'p_query': q, 'p_limit': limit},
    );
    return (legacy as List? ?? const [])
        .whereType<Map>()
        .map((row) => GlobalSearchResult.fromMap(Map<String, dynamic>.from(row)))
        .toList(growable: false);
  }

  Future<UniversalAskResponse> ask({
    required String tenantId,
    required String question,
    String? locationId,
    String? contextModule,
    List<Map<String, dynamic>> history = const [],
  }) async {
    final result = await _supabase.rpc(
      'thq_ask_assistant_v860',
      params: {
        'p_tenant_id': tenantId,
        'p_question': question.trim(),
        'p_location_id': locationId,
        'p_context_module': contextModule,
        'p_history': history,
      },
    );
    return UniversalAskResponse.fromMap(
      result is Map ? Map<String, dynamic>.from(result) : const {},
    );
  }

  Future<Map<String, dynamic>> prepareCommand({
    required String tenantId,
    required String commandText,
    String? locationId,
    Map<String, dynamic> context = const {},
  }) async {
    final result = await _supabase.rpc(
      'thq_command_prepare_v860',
      params: {
        'p_tenant_id': tenantId,
        'p_command_text': commandText.trim(),
        'p_location_id': locationId,
        'p_context': context,
      },
    );
    return result is Map
        ? Map<String, dynamic>.from(result)
        : <String, dynamic>{};
  }

  Future<List<Map<String, dynamic>>> recentHistory({
    required String tenantId,
    String? mode,
    int limit = 12,
  }) async {
    final result = await _supabase.rpc(
      'thq_search_history_list_v860',
      params: {'p_tenant_id': tenantId, 'p_mode': mode, 'p_limit': limit},
    );
    return ((result is Map ? result['history'] as List? : null) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
  }

  Future<List<Map<String, dynamic>>> savedQueries({
    required String tenantId,
  }) async {
    final result = await _supabase.rpc(
      'thq_search_saved_list_v860',
      params: {'p_tenant_id': tenantId},
    );
    return ((result is Map ? result['saved_queries'] as List? : null) ??
            const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
  }

  Future<void> saveQuery({
    required String tenantId,
    required String label,
    required String queryText,
    String mode = 'search',
  }) async {
    await _supabase.rpc(
      'thq_search_saved_save_v860',
      params: {
        'p_tenant_id': tenantId,
        'p_label': label,
        'p_query_text': queryText,
        'p_mode': mode,
      },
    );
  }

  Future<void> deleteSavedQuery({
    required String tenantId,
    required String savedId,
  }) async {
    await _supabase.rpc(
      'thq_search_saved_delete_v860',
      params: {'p_tenant_id': tenantId, 'p_saved_id': savedId},
    );
  }
}
