-- Running supabase-stats-1.sql twice on an installed database keeps visits.
insert into public.site_visits (day, country) values ((now() at time zone 'Europe/London')::date, 'GB');
\ir ../../supabase-stats-1.sql
\ir ../../supabase-stats-1.sql
do $$ begin
  assert (select count(*) from public.site_visits where country = 'GB') = 1, 'visits kept';
end $$;
delete from public.site_visits;
