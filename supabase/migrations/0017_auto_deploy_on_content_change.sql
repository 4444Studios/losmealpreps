-- Auto-deploy: when content that public pages read at build time changes,
-- ask GitHub to rebuild the static site (repository_dispatch → deploy.yml).
--
-- Why: /meals/[slug] pages are generated at build time, but the homepage menu
-- loads meals at runtime. A new meal showed up on the menu immediately while its
-- detail page 404'd until the next build — and GitHub silently disables the
-- scheduled (cron) rebuild after 60 days without commits.
--
-- Credentials live in admin_secrets (0009), which is admin-only under RLS:
--   github_owner          e.g. 4444Studios
--   github_repo           e.g. losmealpreps
--   github_dispatch_token fine-grained PAT, this repo only, "Contents: read & write"
-- If any are blank the trigger is a no-op, so local `supabase db reset` is safe.
--
-- pg_net is asynchronous: the HTTP call is queued and never blocks or fails the
-- admin's write. Statement-level triggers send one request per save, not per row,
-- and deploy.yml's concurrency group collapses bursts into one pending build.

create extension if not exists pg_net with schema extensions;

create or replace function public.request_site_rebuild()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_owner text;
  v_repo  text;
  v_token text;
begin
  select value into v_owner from admin_secrets where key = 'github_owner';
  select value into v_repo  from admin_secrets where key = 'github_repo';
  select value into v_token from admin_secrets where key = 'github_dispatch_token';

  if coalesce(v_owner, '') = '' or coalesce(v_repo, '') = '' or coalesce(v_token, '') = '' then
    return null;
  end if;

  perform net.http_post(
    url     := format('https://api.github.com/repos/%s/%s/dispatches', v_owner, v_repo),
    headers := jsonb_build_object(
      'Authorization',        'Bearer ' || v_token,
      'Accept',               'application/vnd.github+json',
      'X-GitHub-Api-Version', '2022-11-28',
      'User-Agent',           'supabase-auto-deploy'
    ),
    body    := jsonb_build_object(
      'event_type',     'content-changed',
      'client_payload', jsonb_build_object('table', TG_TABLE_NAME, 'op', TG_OP)
    )
  );

  return null;
end;
$$;

revoke all on function public.request_site_rebuild() from public, anon, authenticated;

-- Tables read by build-time queries in src/lib/queries/{meals,ingredients,settings}.ts.
-- Keep this list in sync if a new build-time query reads another table.
create trigger rebuild_on_meals_change
  after insert or update or delete on public.meals
  for each statement execute function public.request_site_rebuild();

create trigger rebuild_on_ingredients_change
  after insert or update or delete on public.ingredients
  for each statement execute function public.request_site_rebuild();

create trigger rebuild_on_ingredient_variants_change
  after insert or update or delete on public.ingredient_variants
  for each statement execute function public.request_site_rebuild();

create trigger rebuild_on_custom_meal_config_change
  after insert or update or delete on public.custom_meal_config
  for each statement execute function public.request_site_rebuild();

create trigger rebuild_on_site_settings_change
  after insert or update or delete on public.site_settings
  for each statement execute function public.request_site_rebuild();
