-- Running supabase-emails-1.sql (twice) on an installed database: the
-- emails setting is added once and an admin's edit to it survives a second
-- run; an existing player gets no prefs. Commits (the upgrade file has its
-- own transaction), so it puts things back at the end.

delete from public.site_settings where key = 'emails';
-- An install from before the send log's columns were required.
alter table public.email_log alter column user_id drop not null, alter column kind drop not null;
insert into auth.users (id, email) values ('c3000000-0000-0000-0000-000000000003', 'emails-upgrade@example.com');

\ir ../../supabase-emails-1.sql

do $$ begin
  assert (select value from public.site_settings where key = 'emails')
         = '{"enabled": false, "daily_limit": 100, "reserve": 20, "news": ""}'::jsonb, 'emails setting added, off';
  update public.site_settings set value = jsonb_set(value, '{enabled}', 'true') where key = 'emails';
end $$;

\ir ../../supabase-emails-1.sql

do $$ begin
  assert (select count(*) from public.site_settings where key = 'emails') = 1, 'emails setting once';
  assert (select (value ->> 'enabled')::boolean from public.site_settings where key = 'emails'), 'edit survives';
  assert not exists (select 1 from public.email_prefs where user_id = 'c3000000-0000-0000-0000-000000000003'),
    'existing player has no prefs';
  assert exists (select 1 from information_schema.columns where table_schema = 'public'
                 and table_name = 'profiles' and column_name = 'last_seen_at'), 'last_seen_at column';
  assert (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'email_log'
          and column_name in ('user_id', 'kind') and is_nullable = 'NO') = 2, 'email_log user_id and kind required';
end $$;

update public.site_settings set value = '{"enabled": false, "daily_limit": 100, "reserve": 20, "news": ""}'::jsonb
where key = 'emails';
delete from auth.users where id = 'c3000000-0000-0000-0000-000000000003';
