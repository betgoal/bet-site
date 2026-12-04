-- بِت: schema for free football predictions and points only
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default 'کاربر',
  points integer not null default 0 check (points >= 0),
  created_at timestamptz not null default now()
);
create table if not exists public.matches (
  id text primary key,
  competition_code text,
  home_team text not null,
  away_team text not null,
  kickoff timestamptz,
  status text not null default 'SCHEDULED',
  home_score integer,
  away_score integer,
  points_awarded boolean not null default false,
  updated_at timestamptz not null default now()
);
create table if not exists public.predictions (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  match_id text not null references public.matches(id) on delete cascade,
  prediction text not null check (prediction in ('HOME','DRAW','AWAY')),
  points_awarded integer not null default 0,
  created_at timestamptz not null default now(),
  unique(user_id, match_id)
);
alter table public.profiles enable row level security;
alter table public.matches enable row level security;
alter table public.predictions enable row level security;

create policy "profiles readable for leaderboard" on public.profiles
for select using (true);
create policy "user can update own display name" on public.profiles
for update using (auth.uid() = id) with check (auth.uid() = id);
create policy "matches readable" on public.matches
for select using (true);
create policy "users read own predictions" on public.predictions
for select using (auth.uid() = user_id);
-- No direct client insert/update policy for predictions: writes go through the Edge Function.

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles(id, display_name)
  values (new.id, coalesce(new.raw_user_meta_data->>'display_name','کاربر'))
  on conflict (id) do nothing;
  return new;
end; $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute procedure public.handle_new_user();

-- Award points once per correct prediction. Call only from trusted server-side code.
create or replace function public.award_match_points(p_match_id text, p_home integer, p_away integer)
returns void language plpgsql security definer set search_path = public as $$
declare outcome text;
begin
  outcome := case when p_home > p_away then 'HOME'
                  when p_home = p_away then 'DRAW' else 'AWAY' end;
  update public.matches set home_score=p_home, away_score=p_away,
    status='FINISHED', points_awarded=true, updated_at=now()
    where id=p_match_id and points_awarded=false;
  if not found then return; end if;
  with winners as (
    update public.predictions set points_awarded=3
    where match_id=p_match_id and prediction=outcome and points_awarded=0
    returning user_id
  )
  update public.profiles p set points=p.points+3
  from winners w where p.id=w.user_id;
end; $$;
revoke all on function public.award_match_points(text,integer,integer) from public, anon, authenticated;
