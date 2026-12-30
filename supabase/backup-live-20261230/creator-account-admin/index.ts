import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  try {
    const authorization = req.headers.get("Authorization");
    if (!authorization?.startsWith("Bearer ")) return json({ error: "Unauthorized" }, 401);

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!supabaseUrl || !anonKey || !serviceKey) {
      return json({ error: "Server configuration is incomplete" }, 500);
    }

    const token = authorization.slice("Bearer ".length);
    const authClient = createClient(supabaseUrl, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: authData, error: authError } = await authClient.auth.getUser(token);
    if (authError || !authData.user) return json({ error: "Unauthorized" }, 401);

    const admin = createClient(supabaseUrl, serviceKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const body = await req.json();
    const action = body?.action;

    // Activity metadata is recorded for the signed-in account. IP and approximate location
    // are derived from trusted reverse-proxy headers; the client never submits an IP address.
    if (action === "track_visit") {
      const header = (name: string) => req.headers.get(name)?.trim() ?? "";
      const forwarded = header("x-forwarded-for").split(",")[0]?.trim() ?? "";
      const rawIp = header("cf-connecting-ip") || header("x-real-ip") || forwarded;
      const ip = rawIp.length <= 64 && /^[0-9a-fA-F:.]+$/.test(rawIp) ? rawIp : null;
      const clean = (value: unknown, max = 250) =>
        typeof value === "string" ? value.trim().slice(0, max) || null : null;
      const now = new Date().toISOString();
      const { data: previous, error: previousError } = await admin
        .from("kinokino_user_activity")
        .select("visit_count")
        .eq("user_id", authData.user.id)
        .maybeSingle();
      if (previousError) return json({ error: previousError.message }, 400);
      const { error: activityError } = await admin.from("kinokino_user_activity").upsert({
        user_id: authData.user.id,
        last_seen_at: now,
        visit_count: Number(previous?.visit_count ?? 0) + 1,
        last_ip: ip,
        country_code: clean(header("cf-ipcountry"), 8),
        country: clean(header("cf-ipcountry"), 80),
        region: clean(header("cf-region"), 120),
        city: clean(header("cf-ipcity"), 120),
        timezone: clean(header("cf-timezone"), 80),
        user_agent: clean(header("user-agent"), 500),
        platform: clean(body.platform, 80),
        app_version: clean(body.app_version, 40),
        is_anonymous: authData.user.is_anonymous === true,
        updated_at: now,
      }, { onConflict: "user_id" });
      if (activityError) return json({ error: activityError.message }, 400);
      return json({ success: true, recorded: true });
    }

    const { data: creator, error: roleError } = await admin
      .from("kinokino_creator_roles")
      .select("user_id")
      .eq("user_id", authData.user.id)
      .eq("role", "creator")
      .maybeSingle();
    if (roleError || !creator) return json({ error: "Creator access required" }, 403);

    if (action === "overview") {
      const now = Date.now();
      const daysAgo = (days: number) => new Date(now - days * 86400000).toISOString();
      let totalUsers = 0, confirmedUsers = 0, bannedUsers = 0;
      let active7 = 0, active30 = 0, new7 = 0, new30 = 0, guestUsers = 0;
      for (let page = 1; page <= 20; page++) {
        const { data, error } = await admin.auth.admin.listUsers({ page, perPage: 1000 });
        if (error) return json({ error: error.message }, 400);
        const users = data.users ?? [];
        totalUsers += users.length;
        guestUsers += users.filter((u) => u.is_anonymous === true).length;
        confirmedUsers += users.filter((u) => !!u.email_confirmed_at).length;
        bannedUsers += users.filter((u) => !!u.banned_until && new Date(u.banned_until).getTime() > now).length;
        active7 += users.filter((u) => !!u.last_sign_in_at && u.last_sign_in_at >= daysAgo(7)).length;
        active30 += users.filter((u) => !!u.last_sign_in_at && u.last_sign_in_at >= daysAgo(30)).length;
        new7 += users.filter((u) => u.created_at >= daysAgo(7)).length;
        new30 += users.filter((u) => u.created_at >= daysAgo(30)).length;
        if (users.length < 1000) break;
      }
      const count = async (table: string) => {
        const { count, error } = await admin.from(table).select("id", { count: "exact", head: true });
        if (error) throw error;
        return count ?? 0;
      };
      const [watchEvents, favorites, ratings, activityCount] = await Promise.all([
        count("watch_history"), count("favorites"), count("ratings"),
        admin.from("kinokino_user_activity").select("user_id", { count: "exact", head: true }),
      ]);
      if (activityCount.error) return json({ error: activityCount.error.message }, 400);
      return json({ total_users: totalUsers, guest_users: guestUsers,
        users_with_activity: activityCount.count ?? 0, confirmed_users: confirmedUsers,
        unconfirmed_users: totalUsers - confirmedUsers, banned_users: bannedUsers,
        active_7_days: active7, active_30_days: active30, new_7_days: new7,
        new_30_days: new30, watch_events: watchEvents, favorites, ratings,
        generated_at: new Date().toISOString() });
    }

    if (action === "user_detail") {
      const userId = String(body?.user_id ?? "");
      if (!userId || userId.length > 64) return json({ error: "Invalid user id" }, 400);
      const { data: userData, error: userError } = await admin.auth.admin.getUserById(userId);
      if (userError || !userData.user) return json({ error: userError?.message ?? "User not found" }, 404);
      const user = userData.user;
      const [profile, history, favorites, ratings, activity] = await Promise.all([
        admin.from("profiles").select("display_name,created_at,updated_at").eq("id", userId).maybeSingle(),
        admin.from("watch_history").select("id,media_id,media_type,media,watched_at,progress_seconds").eq("user_id", userId).order("watched_at", { ascending: false }).limit(100),
        admin.from("favorites").select("id,media_id,media_type,media,created_at").eq("user_id", userId).order("created_at", { ascending: false }).limit(100),
        admin.from("ratings").select("id,media_id,media_type,rating,updated_at").eq("user_id", userId).order("updated_at", { ascending: false }).limit(100),
        admin.from("kinokino_user_activity").select("last_seen_at,visit_count,last_ip,country_code,country,region,city,timezone,user_agent,platform,app_version,is_anonymous").eq("user_id", userId).maybeSingle(),
      ]);
      for (const result of [profile, history, favorites, ratings, activity]) {
        if (result.error) return json({ error: result.error.message }, 400);
      }
      return json({ user: { id: user.id, email: user.email ?? "", display_name: profile.data?.display_name ?? user.user_metadata?.display_name ?? "",
        created_at: user.created_at, last_sign_in_at: user.last_sign_in_at, email_confirmed_at: user.email_confirmed_at,
        banned_until: user.banned_until, phone: user.phone ?? "", is_anonymous: user.is_anonymous === true },
        activity: activity.data ?? null,
        watch_history: history.data ?? [], favorites: favorites.data ?? [], ratings: ratings.data ?? [] });
    }

    if (action === "list") {
      const page = Math.max(1, Math.min(1000, Number(body.page) || 1));
      const { data, error } = await admin.auth.admin.listUsers({ page, perPage: 100 });
      if (error) return json({ error: error.message }, 400);

      const { data: roles, error: rolesError } = await admin
        .from("kinokino_creator_roles")
        .select("user_id")
        .in("user_id", data.users.map((user) => user.id));
      if (rolesError) return json({ error: rolesError.message }, 400);
      const creatorIds = new Set((roles ?? []).map((role) => role.user_id));
      const userIds = data.users.map((user) => user.id);
      const activityResult = userIds.length
        ? await admin.from("kinokino_user_activity").select("user_id,last_seen_at,visit_count,last_ip,country_code,region,city,platform,app_version,is_anonymous").in("user_id", userIds)
        : { data: [], error: null };
      if (activityResult.error) return json({ error: activityResult.error.message }, 400);
      const activityByUser = new Map((activityResult.data ?? []).map((row) => [row.user_id, row]));
      const users = data.users.map((user) => ({
        id: user.id,
        email: user.email ?? "",
        display_name: user.user_metadata?.display_name ?? "",
        created_at: user.created_at,
        last_sign_in_at: user.last_sign_in_at,
        banned_until: user.banned_until,
        email_confirmed_at: user.email_confirmed_at,
        is_anonymous: user.is_anonymous === true,
        activity: activityByUser.get(user.id) ?? null,
        is_creator: creatorIds.has(user.id),
      }));
      return json({ users, page });
    }

    if (action === "watch_history") {
      const limit = Math.max(1, Math.min(500, Number(body.limit) || 200));
      const { data: rows, error: historyError } = await admin
        .from("watch_history")
        .select("id,user_id,media_id,media_type,media,watched_at,progress_seconds")
        .order("watched_at", { ascending: false })
        .limit(limit);
      if (historyError) return json({ error: historyError.message }, 400);

      const userIds = [...new Set((rows ?? []).map((row) => row.user_id))];
      const profilesResult = userIds.length
        ? await admin.from("profiles").select("id,display_name").in("id", userIds)
        : { data: [], error: null };
      if (profilesResult.error) return json({ error: profilesResult.error.message }, 400);
      const names = new Map((profilesResult.data ?? []).map((profile) => [profile.id, profile.display_name ?? ""]));
      const usersResult = await admin.auth.admin.listUsers({ page: 1, perPage: 1000 });
      if (usersResult.error) return json({ error: usersResult.error.message }, 400);
      const emails = new Map(usersResult.data.users.map((user) => [user.id, user.email ?? ""]));
      const history = (rows ?? []).map((row) => ({
        ...row,
        display_name: names.get(row.user_id) ?? "",
        email: emails.get(row.user_id) ?? "",
      }));
      return json({ history });
    }

    const targetId = String(body?.user_id ?? "");
    if (!targetId || targetId.length > 64) return json({ error: "Invalid user id" }, 400);
    if (targetId === authData.user.id) return json({ error: "You cannot change your own account here" }, 400);

    const { data: targetRole, error: targetRoleError } = await admin
      .from("kinokino_creator_roles")
      .select("role")
      .eq("user_id", targetId)
      .maybeSingle();
    if (targetRoleError) return json({ error: targetRoleError.message }, 400);
    if (targetRole?.role === "creator") {
      return json({ error: "Creator accounts are protected from account actions" }, 403);
    }

    if (action === "delete") {
      const { data: targetUserData, error: targetUserError } = await admin.auth.admin.getUserById(targetId);
      if (targetUserError || !targetUserData.user) return json({ error: "Account not found" }, 404);
      if (!targetUserData.user.email) {
        return json({ error: "Guest accounts cannot be deleted from this list" }, 400);
      }
      // Remove user-owned rows explicitly before deleting the Auth identity.
      // This avoids relying on the FK delete action configured on each table.
      for (const table of ["watch_history", "favorites", "ratings", "kinokino_user_activity", "profiles"]) {
        const { error: rowDeleteError } = await admin.from(table).delete().eq(
          table === "profiles" ? "id" : "user_id",
          targetId,
        );
        if (rowDeleteError) return json({ error: `Could not clean ${table}: ${rowDeleteError.message}` }, 400);
      }
      const { error: deleteError } = await admin.auth.admin.deleteUser(targetId);
      if (deleteError) return json({ error: deleteError.message }, 400);
      return json({ success: true, action: "delete", user_id: targetId });
    }

    if (action === "ban" || action === "unban") {
      const { error } = await admin.auth.admin.updateUserById(targetId, {
        ban_duration: action === "ban" ? "876000h" : "none",
      });
      if (error) return json({ error: error.message }, 400);
      return json({ success: true, action });
    }

    return json({ error: "Unsupported action" }, 400);
  } catch (error) {
    return json({ error: error instanceof Error ? error.message : "Unexpected error" }, 500);
  }
});
