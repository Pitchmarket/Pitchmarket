-- Running supabase-practice-1.sql (twice) on an installed database keeps
-- existing practice games. Commits (the upgrade file has its own
-- transaction), so it deletes its rows at the end.

insert into auth.users (id, email) values
  ('c9000000-0000-0000-0000-000000000009', 'practice-upgrade@example.com');
insert into public.practice_games (user_id) values ('c9000000-0000-0000-0000-000000000009');

\ir ../../supabase-practice-1.sql
\ir ../../supabase-practice-1.sql

do $$ begin
  assert (select count(*) from public.practice_games where user_id = 'c9000000-0000-0000-0000-000000000009') = 1,
    'game kept';
  assert public.practice_limit('pro') = 5, 'functions in place';
end $$;

delete from auth.users where id = 'c9000000-0000-0000-0000-000000000009';
