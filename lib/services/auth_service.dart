import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class AuthService {
  SupabaseClient get _client => Supabase.instance.client;

  Future<void> signIn({required String email, required String password}) async {
    final response = await _client.auth.signInWithPassword(
      email: email.trim(),
      password: password,
    );
    final user = response.user;
    if (user != null && user.isAnonymous != true) {
      await ensureProfile(
        user.id,
        user.userMetadata?['display_name'] as String? ??
            user.email?.split('@').first,
      );
    }
  }

  Future<void> signInAsGuest() async {
    final response = await _client.auth.signInAnonymously(
      data: {'display_name': 'Гость'},
    );
    final user = response.user;
    if (user != null) {
      await ensureProfile(user.id, 'Гость');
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
      emailRedirectTo: !kIsWeb && defaultTargetPlatform == TargetPlatform.android
          ? 'kinokino://auth-callback'
          : null,
    );
    final user = response.user;
    if (user != null && response.session != null) {
      await ensureProfile(user.id, displayName.trim());
      return true;
    }
    // When email confirmation is required there is no session yet.
    // The database auth.users trigger creates the profile immediately.
    return false;
  }

  Future<void> ensureProfile(String userId, [String? displayName]) async {
    final user = _client.auth.currentUser;
    final email = user?.id == userId && user?.isAnonymous != true
        ? user?.email
        : null;
    await _client.from('profiles').upsert({
      'id': userId,
      if (email != null && email.isNotEmpty) 'email': email,
      if (displayName != null && displayName.isNotEmpty)
        'display_name': displayName,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<void> resetPassword(String email) async {
    await _client.auth.resetPasswordForEmail(email.trim());
  }

  Future<void> signOut() => _client.auth.signOut();
}
