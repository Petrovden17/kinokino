import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AuthService {
  SupabaseClient get _client => Supabase.instance.client;

  Future<void> signIn({required String email, required String password}) async {
    await _client.auth.signInWithPassword(email: email.trim(), password: password);
  }

  Future<void> signInAsGuest() async {
    final response = await _client.auth.signInAnonymously(
      data: {'display_name': 'Гость'},
    );
    final user = response.user;
    if (user != null) await ensureProfile(user.id, 'Гость');
  }

  Future<void> setAnalyticsConsent(bool allowed) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('kinokino_analytics_consent', allowed);
  }

  Future<bool> analyticsConsent() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool('kinokino_analytics_consent') ?? false;
  }

  Future<void> recordVisit({required String platform}) async {
    if (!await analyticsConsent() || _client.auth.currentUser == null) return;
    final response = await _client.functions.invoke(
      'creator-account-admin',
      body: {
        'action': 'track_visit',
        'consent': true,
        'platform': platform,
        'app_version': '1.0.0+9',
      },
    );
    if (response.status < 200 || response.status >= 300) {
      throw Exception('Не удалось сохранить сведения о посещении');
    }
  }

  Future<bool> signUp({
    required String email,
    required String password,
    required String displayName,
  }) async {
    final response = await _client.auth.signUp(
      email: email.trim(),
      password: password,
      data: {'display_name': displayName.trim()},
    );
    if (response.session != null && response.user != null) {
      await ensureProfile(response.user!.id, displayName.trim());
      return true;
    }
    return false;
  }

  Future<void> ensureProfile(String userId, [String? displayName]) async {
    await _client.from('profiles').upsert({
      'id': userId,
      if (displayName != null && displayName.isNotEmpty) 'display_name': displayName,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<void> resetPassword(String email) async {
    await _client.auth.resetPasswordForEmail(email.trim());
  }

  Future<void> signOut() => _client.auth.signOut();
}
