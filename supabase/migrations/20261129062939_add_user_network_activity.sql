create table if not exists public.kinokino_user_activity (
  user_id uuid primary key references auth.users(id) on delete cascade,
  last_seen_at timestamptz not null default now(),
  visit_count bigint not null default 0 check (visit_count >= 0),
  last_ip inet,
  country_code text,
  country text,
  region text,
  city text,
  timezone text,
  user_agent text,
  platform text,
  app_version text,
  is_anonymous boolean not null default false,
  analytics_consent_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.kinokino_user_activity enable row level security;
revoke all on table public.kinokino_user_activity from anon, authenticated;
grant all on table public.kinokino_user_activity to service_role;
create index if not exists kinokino_user_activity_last_seen_idx
  on public.kinokino_user_activity (last_seen_at desc);
create index if not exists kinokino_user_activity_country_idx
  on public.kinokino_user_activity (country_code, city);
