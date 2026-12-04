-- ===== Roadcase · Central de mensagens =====
-- Cada pessoa vê só as suas mensagens. Guardam-se 30 dias.
create table if not exists public.notifications (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references auth.users(id) on delete cascade,
  agency_id  uuid references public.agencies(id) on delete cascade,
  band_id    uuid,
  kind       text not null check (kind in ('show','tour','file','platform')),
  title      text not null,
  body       text not null default '',
  url        text,
  ref        text,
  created_at timestamptz not null default now(),
  read_at    timestamptz
);
create index if not exists notif_user_idx on public.notifications(user_id, created_at desc);
create index if not exists notif_ref_idx on public.notifications(user_id, ref) where read_at is null;
alter table public.notifications enable row level security;
revoke all on public.notifications from anon, authenticated;
grant select on public.notifications to authenticated;
drop policy if exists notif_select on public.notifications;
create policy notif_select on public.notifications for select to authenticated using (user_id = auth.uid());

-- Quem deve receber: membros da agência que veem o artista e a secção pedida (sem o autor)
create or replace function public._inbox_recipients(a uuid, b uuid, sec text)
returns setof uuid language sql stable security definer set search_path = public as $$
  select m.user_id from public.members m
  where m.agency_id = a and m.user_id is distinct from auth.uid()
    and (m.role in ('admin','editor') or (
      (m.band_ids is null or b = any(m.band_ids)) and sec = any(
        coalesce((select array(select jsonb_array_elements_text(bd.access -> m.profile))
                  from public.bands bd where bd.id = b and jsonb_typeof(bd.access -> m.profile) = 'array'),
                 public.default_access(m.profile)))))
$$;

-- Escreve a mensagem; se a mesma coisa foi alterada há pouco e ainda não foi lida, atualiza em vez de repetir
create or replace function public._inbox_add(a uuid, b uuid, sec text, k text, t text, bd text, u text, r text)
returns void language plpgsql security definer set search_path = public as $$
declare x uuid;
begin
  if exists(select 1 from public.test_accounts where agency_id = a and status = 'active') then return; end if;
  for x in select * from public._inbox_recipients(a, b, sec) loop
    update public.notifications set title = t, body = bd, url = u, created_at = now()
      where user_id = x and ref = r and read_at is null and created_at > now() - interval '15 minutes';
    if not found then
      insert into public.notifications(user_id, agency_id, band_id, kind, title, body, url, ref)
      values (x, a, b, k, t, bd, u, r);
    end if;
  end loop;
end $$;

create or replace function public._notif_show() returns trigger
language plpgsql security definer set search_path = public as $$
declare s public.shows; bn text; tn text; d text; w text; ttl text;
begin
  s := case when tg_op = 'DELETE' then old else new end;
  if tg_op = 'UPDATE' and (to_jsonb(new) - 'updated_at') = (to_jsonb(old) - 'updated_at') then return null; end if;
  if tg_op = 'DELETE' and not exists(select 1 from public.tours where id = s.tour_id) then return null; end if;
  select name into bn from public.bands where id = s.band_id;
  select name into tn from public.tours where id = s.tour_id;
  d := coalesce(to_char(s.date, 'DD/MM/YYYY'), 'sem data');
  w := coalesce(nullif(s.data ->> 'event', ''), 'Data');
  ttl := case tg_op when 'INSERT' then 'Nova data' when 'DELETE' then 'Data removida' else 'Data atualizada' end;
  perform public._inbox_add(s.agency_id, s.band_id, 'hor', 'show', ttl,
    coalesce(bn, 'Artista') || ' · ' || coalesce(tn, '') || ' · ' || w || ' · ' || d,
    case when tg_op = 'DELETE' then '#t-' || s.band_id || '--' || s.tour_id
         else '#s-' || s.band_id || '--' || s.tour_id || '--' || s.id end,
    'show:' || s.id);
  return null;
end $$;
drop trigger if exists zz_notif_show on public.shows;
create trigger zz_notif_show after insert or update or delete on public.shows
  for each row execute function public._notif_show();

create or replace function public._notif_tour() returns trigger
language plpgsql security definer set search_path = public as $$
declare t public.tours; bn text;
begin
  t := case when tg_op = 'DELETE' then old else new end;
  if tg_op = 'UPDATE' and (to_jsonb(new) - 'updated_at') = (to_jsonb(old) - 'updated_at') then return null; end if;
  if tg_op = 'DELETE' and not exists(select 1 from public.bands where id = t.band_id) then return null; end if;
  select name into bn from public.bands where id = t.band_id;
  perform public._inbox_add(t.agency_id, t.band_id, 'hor', 'tour',
    case tg_op when 'INSERT' then 'Nova tour' when 'DELETE' then 'Tour removida' else 'Tour atualizada' end,
    coalesce(bn, 'Artista') || ' · ' || t.name,
    case when tg_op = 'DELETE' then '#b-' || t.band_id else '#t-' || t.band_id || '--' || t.id end,
    'tour:' || t.id);
  return null;
end $$;
drop trigger if exists zz_notif_tour on public.tours;
create trigger zz_notif_tour after insert or update or delete on public.tours
  for each row execute function public._notif_tour();

-- Ficheiros novos: o cliente avisa depois de carregar
create or replace function public.inbox_files(p_band uuid, p_count int default 1)
returns void language plpgsql security definer set search_path = public as $$
declare b public.bands; n int := greatest(1, least(coalesce(p_count, 1), 99));
begin
  select * into b from public.bands where id = p_band;
  if not found or not public.can_edit(b.agency_id) then raise exception 'Sem permissão'; end if;
  perform public._inbox_add(b.agency_id, b.id, 'doc', 'file',
    case when n = 1 then 'Novo ficheiro' else n || ' novos ficheiros' end, b.name, '#b-' || b.id, 'file:' || b.id);
end $$;

-- Marcar como lidas (null = todas)
create or replace function public.inbox_mark_read(p_ids uuid[] default null)
returns void language sql security definer set search_path = public as $$
  update public.notifications set read_at = now()
  where user_id = auth.uid() and read_at is null and (p_ids is null or id = any(p_ids))
$$;

-- Aviso do dono a toda a gente com conta
create or replace function public.platform_broadcast(p_title text, p_body text)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not exists(select 1 from public.platform_admins where user_id = auth.uid()) then raise exception 'Sem permissão'; end if;
  if length(trim(coalesce(p_title, ''))) = 0 then raise exception 'Escreve um título'; end if;
  insert into public.notifications(user_id, kind, title, body)
  select distinct m.user_id, 'platform', left(trim(p_title), 80), left(coalesce(p_body, ''), 400)
  from public.members m where m.user_id is distinct from auth.uid();
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.purge_notifications() returns void
language sql security definer set search_path = public as $$
  delete from public.notifications where created_at < now() - interval '30 days'
$$;

revoke all on function public._inbox_recipients(uuid,uuid,text), public._inbox_add(uuid,uuid,text,text,text,text,text,text),
  public._notif_show(), public._notif_tour(), public.purge_notifications() from public, anon, authenticated;
revoke all on function public.inbox_files(uuid,int), public.inbox_mark_read(uuid[]), public.platform_broadcast(text,text) from public, anon;
grant execute on function public.inbox_files(uuid,int), public.inbox_mark_read(uuid[]), public.platform_broadcast(text,text) to authenticated;

do $$ begin
  if exists(select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('roadcase-purge-notifications', '17 3 * * *', 'select public.purge_notifications()');
  end if;
end $$;
