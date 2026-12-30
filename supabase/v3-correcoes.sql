-- =====================================================================
--  ROADCASE · v3 — correções de acessos, mensagens, edição simultânea e cópias de segurança
--  Seguro de correr mais do que uma vez. Corre depois de schema.sql, inbox.sql e stage plots.
-- =====================================================================

-- ---------- 1. Central de mensagens respeita a formação ------------------
-- Antes: qualquer alteração a uma data escrevia uma mensagem a todas as pessoas do artista,
-- mesmo às que não estão na formação dessa data.
-- Agora:
--   · gestores (admin/editor) recebem sempre o registo automático das alterações às datas;
--   · músicos, técnicos e elenco só recebem quando o gestor escolhe "Notificar",
--     e só se estiverem na formação dessa data.

create or replace function public._inbox_add_to(r uuid[], a uuid, b uuid, k text, t text, bd text, u text, rf text)
returns void language plpgsql security definer set search_path = public as $$
declare x uuid;
begin
  if r is null then return; end if;
  if exists(select 1 from public.test_accounts where agency_id = a and status = 'active') then return; end if;
  foreach x in array r loop
    update public.notifications set title = t, body = bd, url = u, created_at = now()
      where user_id = x and ref = rf and read_at is null and created_at > now() - interval '15 minutes';
    if not found then
      insert into public.notifications(user_id, agency_id, band_id, kind, title, body, url, ref)
      values (x, a, b, k, t, bd, u, rf);
    end if;
  end loop;
end $$;

create or replace function public._inbox_add(a uuid, b uuid, sec text, k text, t text, bd text, u text, r text)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._inbox_add_to(array(select * from public._inbox_recipients(a, b, sec)), a, b, k, t, bd, u, r);
end $$;

create or replace function public._notif_show() returns trigger
language plpgsql security definer set search_path = public as $$
declare s public.shows; bn text; tn text; d text; w text; ttl text;
begin
  s := case when tg_op = 'DELETE' then old else new end;
  if tg_op = 'UPDATE' and (to_jsonb(new) - 'updated_at' - 'updated_by') = (to_jsonb(old) - 'updated_at' - 'updated_by') then return null; end if;
  if tg_op = 'DELETE' and not exists(select 1 from public.tours where id = s.tour_id) then return null; end if;
  select name into bn from public.bands where id = s.band_id;
  select name into tn from public.tours where id = s.tour_id;
  d := coalesce(to_char(s.date, 'DD/MM/YYYY'), 'sem data');
  w := coalesce(nullif(s.data ->> 'event', ''), 'Data');
  ttl := case tg_op when 'INSERT' then 'Nova data' when 'DELETE' then 'Data removida' else 'Data atualizada' end;
  perform public._inbox_add_to(
    array(select m.user_id from public.members m
          where m.agency_id = s.agency_id and m.role in ('admin','editor') and m.user_id is distinct from auth.uid()),
    s.agency_id, s.band_id, 'show', ttl,
    coalesce(bn, 'Artista') || ' · ' || coalesce(tn, '') || ' · ' || w || ' · ' || d,
    case when tg_op = 'DELETE' then '#t-' || s.band_id || '--' || s.tour_id
         else '#s-' || s.band_id || '--' || s.tour_id || '--' || s.id end,
    'show:' || s.id);
  return null;
end $$;

-- Pessoas da formação com conta na agência (músicos, técnicos, elenco), sem quem envia
create or replace function public._formation_viewers(f uuid)
returns setof uuid language sql stable security definer set search_path = public as $$
  select distinct m.user_id
  from public.formations fo
  join public.members m on m.agency_id = fo.agency_id and m.role = 'viewer'
  join auth.users u on u.id = m.user_id and u.email_confirmed_at is not null
  where fo.id = f and m.user_id is distinct from auth.uid()
    and (m.band_ids is null or fo.band_id = any(m.band_ids))
    and exists(select 1 from public.formation_members fm join public.people p on p.id = fm.person_id
               where fm.formation_id = fo.id and lower(trim(p.email)) = lower(u.email))
$$;

-- Chamado pela app quando o gestor carrega em "Notificar" (o mesmo pedido que o push)
create or replace function public.inbox_notify(p_messages jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare m jsonb; fo public.formations; n int := 0; r uuid[]; u text; tg text; i int := 0;
begin
  if auth.uid() is null then raise exception 'Sem sessão' using errcode = '42501'; end if;
  if jsonb_typeof(p_messages) is distinct from 'array' then return 0; end if;
  for m in select value from jsonb_array_elements(p_messages) loop
    i := i + 1; exit when i > 4;
    fo := null;
    if coalesce(m->>'formation_id','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then continue; end if;
    select * into fo from public.formations where id = (m->>'formation_id')::uuid;
    if fo.id is null or not public.can_edit(fo.agency_id) then continue; end if;
    u := m->>'url'; if u is null or u !~ '^#[A-Za-z0-9_-]{0,200}$' then u := null; end if;
    tg := left(regexp_replace(coalesce(m->>'tag', fo.id::text), '[^A-Za-z0-9_-]', '', 'g'), 80);
    r := array(select * from public._formation_viewers(fo.id));
    perform public._inbox_add_to(r, fo.agency_id, fo.band_id,
      case when tg like 'show%' then 'show' else 'tour' end,
      left(coalesce(nullif(trim(m->>'title'),''), 'Roadcase'), 80), left(coalesce(m->>'body',''), 200), u, 'nf:' || tg);
    n := n + coalesce(array_length(r, 1), 0);
  end loop;
  return n;
end $$;

-- "Visto": quem recebeu e quem já leu os avisos de uma data (só gestores)
create or replace function public.notify_receipts(p_show uuid)
returns table(name text, email text, sent_at timestamptz, read_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare s public.shows;
begin
  select * into s from public.shows where id = p_show;
  if not found or not public.can_edit(s.agency_id) then return; end if;
  return query
    select distinct on (n.user_id) coalesce(nullif(m.name,''), split_part(m.email,'@',1)), m.email, n.created_at, n.read_at
    from public.notifications n
    left join public.members m on m.user_id = n.user_id and m.agency_id = s.agency_id
    where n.agency_id = s.agency_id and n.ref like 'nf:show-' || p_show::text || '%'
    order by n.user_id, n.created_at desc;
end $$;

-- Apagar uma mensagem de aviso conta como vista (para o "Visto" continuar certo):
-- fica escondida da lista da pessoa em vez de desaparecer.
alter table public.notifications add column if not exists hidden boolean not null default false;
create or replace function public.inbox_delete(p_ids uuid[]) returns void
language sql security definer set search_path = public as $$
  update public.notifications set read_at = coalesce(read_at, now()), hidden = true
  where user_id = auth.uid() and id = any(p_ids) and ref like 'nf:%';
  delete from public.notifications where user_id = auth.uid() and id = any(p_ids) and (ref is null or ref not like 'nf:%');
$$;
drop policy if exists notif_select on public.notifications;
create policy notif_select on public.notifications for select to authenticated using (user_id = auth.uid() and not hidden);

revoke all on function public._inbox_add_to(uuid[],uuid,uuid,text,text,text,text,text), public._formation_viewers(uuid) from public, anon, authenticated;
revoke all on function public.inbox_notify(jsonb), public.notify_receipts(uuid), public.inbox_delete(uuid[]) from public, anon;
grant execute on function public.inbox_notify(jsonb), public.notify_receipts(uuid), public.inbox_delete(uuid[]) to authenticated;

-- Limpar as mensagens automáticas já enviadas a quem não está na formação da data
delete from public.notifications n
using public.members m
where n.kind = 'show' and n.ref like 'show:%' and m.user_id = n.user_id and m.agency_id = n.agency_id and m.role = 'viewer';

-- ---------- 2. Ficheiros respeitam a formação e a data -------------------
-- Riders gerais do artista e stage plots: quem vê o artista e a secção Documentos (como antes).
-- Riders de uma formação: só quem está nessa formação.
-- Ficheiros de uma data: só quem pode ver essa data.
-- Gestores: tudo.
create or replace function public.can_read_file(p text) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare x record; q text; mine uuid[];
begin
  select * into x from public._file_parts(p);
  if x.a is null then return false; end if;
  if not exists(select 1 from public.bands where id = x.b and agency_id = x.a) then return false; end if;
  if public.can_edit(x.a) then return true; end if;
  if not (public.can_see_band(x.a, x.b) and 'doc' = any(public.allowed_sections(x.a, x.b))) then return false; end if;
  q := '%' || to_jsonb(p)::text || '%';
  if exists(select 1 from public.bands where id = x.b and riders::text like q) then return true; end if;
  if exists(select 1 from public.stage_plots where band_id = x.b and data::text like q) then return true; end if;
  mine := public.my_formation_ids(x.b);
  if exists(select 1 from public.formations where band_id = x.b and riders::text like q) then
    return exists(select 1 from public.formations where band_id = x.b and riders::text like q and id = any(mine));
  end if;
  if exists(select 1 from public.shows where band_id = x.b and data::text like q) then
    return exists(select 1 from public.shows where band_id = x.b and data::text like q and formation_id = any(mine));
  end if;
  return true;
end $$;

-- ---------- 3. Pequenos buracos técnicos -----------------------------------
revoke execute on function public.show_view(public.shows, text[]) from public, anon, authenticated;
alter function public._file_parts(text) set search_path = public;

-- ---------- 4. Edição simultânea: quem mexeu por último numa data ----------
alter table public.shows add column if not exists updated_by uuid;
create or replace function public._show_by() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null then new.updated_by := auth.uid(); end if;
  return new;
end $$;
drop trigger if exists shows_by on public.shows;
create trigger shows_by before insert or update on public.shows for each row execute function public._show_by();
revoke all on function public._show_by() from public, anon, authenticated;

create or replace function public.show_version(p_show uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('u', s.updated_at, 'me', s.updated_by = auth.uid(),
         'by', coalesce(nullif(m.name,''), split_part(m.email,'@',1), 'outra pessoa'))
  from public.shows s
  left join public.members m on m.user_id = s.updated_by and m.agency_id = s.agency_id
  where s.id = p_show and public.can_edit(s.agency_id)
$$;
revoke all on function public.show_version(uuid) from public, anon;
grant execute on function public.show_version(uuid) to authenticated;

-- ---------- 5. Cópias de segurança diárias dentro da base de dados ----------
-- Uma fotografia por dia de todas as tabelas da app, guardada 14 dias, fora do alcance da app.
-- Protege contra apagar por engano. Não substitui uma cópia fora do Supabase (ficheiros não incluídos).
create schema if not exists private;
revoke all on schema private from public, anon, authenticated;
create table if not exists private.snapshots (
  id       bigserial primary key,
  taken_at timestamptz not null default now(),
  data     jsonb not null
);
create or replace function private.take_snapshot() returns void
language plpgsql security definer set search_path = public, private as $$
declare t text; out jsonb := '{}'::jsonb; part jsonb;
begin
  for t in select table_name from information_schema.tables
           where table_schema = 'public' and table_type = 'BASE TABLE'
             and table_name not in ('notifications','push_subscriptions') loop
    execute format('select coalesce(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) from public.%I x', t) into part;
    out := out || jsonb_build_object(t, part);
  end loop;
  insert into private.snapshots(data) values (out);
  delete from private.snapshots where taken_at < now() - interval '14 days';
end $$;
revoke all on function private.take_snapshot() from public, anon, authenticated;
do $$ begin
  if exists(select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'roadcase-snapshot';
    perform cron.schedule('roadcase-snapshot', '23 4 * * *', 'select private.take_snapshot()');
  end if;
end $$;
select private.take_snapshot();
