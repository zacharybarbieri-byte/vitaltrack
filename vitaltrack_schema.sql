-- ============================================================
--  VitalTrack — Supabase Schema
--  Paste into: Supabase Dashboard → SQL Editor → New Query
-- ============================================================

-- Enable UUID generation
create extension if not exists "pgcrypto";


-- ============================================================
--  PROFILES
--  One row per authenticated user. Auto-created on signup
--  via the trigger below.
-- ============================================================
create table public.profiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  display_name  text,
  avatar_url    text,
  -- Customizable daily goals (nullable = use app defaults)
  goal_steps        int       default 10000,
  goal_calories     int       default 2000,
  goal_protein_g    int       default 150,
  goal_carbs_g      int       default 275,
  goal_sugars_g     int       default 50,
  goal_fat_g        int       default 78,
  goal_sleep_hours  numeric   default 8,
  created_at    timestamptz default now()
);

-- Auto-create a profile row whenever a new user signs up
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer as $$
begin
  insert into public.profiles (id)
  values (new.id);
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute procedure public.handle_new_user();


-- ============================================================
--  STEPS
--  One row per user per calendar day.
-- ============================================================
create table public.steps (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references public.profiles(id) on delete cascade,
  logged_date date not null,
  step_count  int  not null check (step_count >= 0),
  source      text default 'manual',   -- 'manual' | 'apple_health' | 'google_fit'
  created_at  timestamptz default now(),
  updated_at  timestamptz default now(),
  unique (user_id, logged_date)         -- one entry per day per user
);


-- ============================================================
--  SLEEP
--  One row per night logged.
-- ============================================================
create table public.sleep_logs (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references public.profiles(id) on delete cascade,
  logged_date  date not null,
  bedtime      time not null,
  wake_time    time not null,
  duration_hours numeric generated always as (
    round(
      case
        when (extract(hour from wake_time) * 60 + extract(minute from wake_time))
             >= (extract(hour from bedtime) * 60 + extract(minute from bedtime))
        then (
          (extract(hour from wake_time) * 60 + extract(minute from wake_time))
          - (extract(hour from bedtime) * 60 + extract(minute from bedtime))
        ) / 60.0
        else (
          1440
          - (extract(hour from bedtime) * 60 + extract(minute from bedtime))
          + (extract(hour from wake_time) * 60 + extract(minute from wake_time))
        ) / 60.0
      end
    , 2)
  ) stored,
  quality      text check (quality in ('excellent', 'good', 'fair', 'poor')),
  notes        text,
  created_at   timestamptz default now()
);


-- ============================================================
--  FOOD LOGS
--  One row per food item entered.
-- ============================================================
create table public.food_logs (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references public.profiles(id) on delete cascade,
  logged_date   date not null,
  meal          text not null check (meal in ('breakfast', 'lunch', 'dinner', 'snack')),
  food_name     text not null,
  calories      int  default 0 check (calories >= 0),
  protein_g     int  default 0 check (protein_g >= 0),
  carbs_g       int  default 0 check (carbs_g >= 0),
  added_sugars_g int default 0 check (added_sugars_g >= 0),
  fat_g         int  default 0 check (fat_g >= 0),
  created_at    timestamptz default now()
);


-- ============================================================
--  WORKOUTS
--  One row per workout session. Exercises stored separately.
-- ============================================================
create table public.workouts (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references public.profiles(id) on delete cascade,
  logged_date  date not null,
  workout_type text not null check (workout_type in (
    'Strength', 'Running', 'Cycling', 'HIIT',
    'Yoga', 'Swimming', 'Walking', 'Other'
  )),
  duration_min int  not null check (duration_min > 0),
  notes        text,
  created_at   timestamptz default now()
);

-- ── Exercises (child of workouts) ──────────────────────────
create table public.workout_exercises (
  id           uuid primary key default gen_random_uuid(),
  workout_id   uuid not null references public.workouts(id) on delete cascade,
  user_id      uuid not null references public.profiles(id) on delete cascade,
  exercise_name text not null,
  -- Strength fields
  sets         int,
  reps         int,
  weight       numeric,
  weight_unit  text check (weight_unit in ('lbs', 'kg', 'bodyweight')),
  -- Cardio fields
  distance     numeric,
  distance_unit text check (distance_unit in ('mi', 'km', 'm')),
  cardio_time_min int,
  -- Shared
  notes        text,
  sort_order   int  default 0,
  created_at   timestamptz default now()
);


-- ============================================================
--  GRATITUDE JOURNAL
-- ============================================================
create table public.journal_entries (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references public.profiles(id) on delete cascade,
  logged_date  date not null,
  mood         int  check (mood between 1 and 5),
  body         text not null,
  created_at   timestamptz default now()
);


-- ============================================================
--  MEDICATIONS & SUPPLEMENTS
-- ============================================================
create table public.medications (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references public.profiles(id) on delete cascade,
  name         text not null,
  dose         text,
  scheduled_time time,
  med_type     text default 'medication' check (med_type in ('medication', 'supplement', 'vitamin')),
  is_active    boolean default true,
  created_at   timestamptz default now()
);

-- One check-off row per medication per day
create table public.medication_logs (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references public.profiles(id) on delete cascade,
  medication_id uuid not null references public.medications(id) on delete cascade,
  logged_date   date not null,
  taken         boolean default false,
  taken_at      timestamptz,
  created_at    timestamptz default now(),
  unique (medication_id, logged_date)
);


-- ============================================================
--  UPDATED_AT TRIGGER (reusable)
--  Apply to any table that needs auto-updated timestamps.
-- ============================================================
create or replace function public.set_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create trigger steps_updated_at
  before update on public.steps
  for each row execute procedure public.set_updated_at();


-- ============================================================
--  ROW-LEVEL SECURITY (RLS)
--  Users can only read and write their own rows.
-- ============================================================

alter table public.profiles          enable row level security;
alter table public.steps             enable row level security;
alter table public.sleep_logs        enable row level security;
alter table public.food_logs         enable row level security;
alter table public.workouts          enable row level security;
alter table public.workout_exercises enable row level security;
alter table public.journal_entries   enable row level security;
alter table public.medications       enable row level security;
alter table public.medication_logs   enable row level security;

-- Helper: current authenticated user id
-- (Used in policies below for readability)

-- profiles
create policy "Users manage own profile"
  on public.profiles for all
  using (auth.uid() = id)
  with check (auth.uid() = id);

-- steps
create policy "Users manage own steps"
  on public.steps for all
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

-- sleep_logs
create policy "Users manage own sleep"
  on public.sleep_logs for all
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

-- food_logs
create policy "Users manage own food"
  on public.food_logs for all
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

-- workouts
create policy "Users manage own workouts"
  on public.workouts for all
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

-- workout_exercises
create policy "Users manage own exercises"
  on public.workout_exercises for all
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

-- journal_entries
create policy "Users manage own journal"
  on public.journal_entries for all
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

-- medications
create policy "Users manage own medications"
  on public.medications for all
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

-- medication_logs
create policy "Users manage own med logs"
  on public.medication_logs for all
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);


-- ============================================================
--  INDEXES
--  Optimize the most common query patterns (by user + date).
-- ============================================================
create index on public.steps             (user_id, logged_date desc);
create index on public.sleep_logs        (user_id, logged_date desc);
create index on public.food_logs         (user_id, logged_date desc);
create index on public.workouts          (user_id, logged_date desc);
create index on public.workout_exercises (workout_id);
create index on public.journal_entries   (user_id, logged_date desc);
create index on public.medications       (user_id, is_active);
create index on public.medication_logs   (user_id, logged_date desc);
create index on public.medication_logs   (medication_id, logged_date);


-- ============================================================
--  CONVENIENCE VIEWS
-- ============================================================

-- Daily macro totals per user
create or replace view public.daily_macros as
select
  user_id,
  logged_date,
  sum(calories)       as total_calories,
  sum(protein_g)      as total_protein_g,
  sum(carbs_g)        as total_carbs_g,
  sum(added_sugars_g) as total_added_sugars_g,
  sum(fat_g)          as total_fat_g
from public.food_logs
group by user_id, logged_date;

-- Weekly workout summary per user
create or replace view public.weekly_workouts as
select
  user_id,
  date_trunc('week', logged_date::timestamptz) as week_start,
  count(*)                as session_count,
  sum(duration_min)       as total_minutes,
  array_agg(distinct workout_type) as types
from public.workouts
group by user_id, week_start;

-- Medication adherence rate (last 30 days)
create or replace view public.medication_adherence as
select
  ml.user_id,
  m.name,
  m.med_type,
  count(*)                                          as days_scheduled,
  count(*) filter (where ml.taken = true)           as days_taken,
  round(
    count(*) filter (where ml.taken = true)::numeric
    / nullif(count(*), 0) * 100, 1
  )                                                 as adherence_pct
from public.medication_logs ml
join public.medications m on m.id = ml.medication_id
where ml.logged_date >= current_date - interval '30 days'
group by ml.user_id, m.id, m.name, m.med_type;
