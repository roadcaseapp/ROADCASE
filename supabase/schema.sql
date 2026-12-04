-- =====================================================================
--  ROADCASE — base de dados (Supabase / Postgres)
--  Cola este ficheiro inteiro no SQL Editor do Supabase e carrega em Run.
--  Pode ser corrido mais de uma vez sem estragar dados.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- Tabelas ----------------------------------------------------

create table if not exists public.agencies (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (length(trim(name)) > 0),
  created_by  uuid not null default auth.uid() references auth.users(id) on delete set null,
  created_at  timestamptz not null default now()
);

-- role:    admin  = gere tudo, incluindo membros
--          editor = cria e edita bandas, tours e datas
--          viewer = só consulta (músicos, técnicos)
-- profile: art = Artista/Músico · tec = Técnico · prod = Produção
-- band_ids: null = vê todas as bandas da agência; caso contrário só estas
create table if not exists public.members (
  agency_id  uuid not null references public.agencies(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  email      text,
  name       text,
  role       text not null default 'viewer' check (role in ('admin','editor','viewer')),
  profile    text not null default 'art'    check (profile in ('art','tec','prod')),
  band_ids   uuid[],
  created_at timestamptz not null default now(),
  primary key (agency_id, user_id)
);

create table if not exists public.invites (
  id         uuid primary key default gen_random_uuid(),
  agency_id  uuid not null references public.agencies(id) on delete cascade,
  email      text not null check (email = lower(trim(email)) and position('@' in email) > 1),
  name       text,
  role       text not null default 'viewer' check (role in ('admin','editor','viewer')),
  profile    text not null default 'art'    check (profile in ('art','tec','prod')),
  band_ids   uuid[],
  invited_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (agency_id, email)
);

create table if not exists public.bands (
  id         uuid primary key default gen_random_uuid(),
  agency_id  uuid not null references public.agencies(id) on delete cascade,
  name       text not null check (length(trim(name)) > 0),
  lineup     text,
  color      text,
  crew       jsonb not null default '[]'::jsonb,
  musicians  jsonb not null default '[]'::jsonb,
  riders     jsonb not null default '{}'::jsonb,
  access     jsonb not null default '{}'::jsonb,   -- {"art":["hor",...],"tec":[...],"prod":[...]}
  updated_at timestamptz not null default now()
);

-- Tipo: 'band' (banda/artista) ou 'show' (espetáculo: teatro, dança, circo…)
alter table public.bands add column if not exists kind text not null default 'band';
do $$ begin
  alter table public.bands add constraint bands_kind_chk check (kind in ('band','show'));
exception when duplicate_object then null; end $$;

create table if not exists public.tours (
  id         uuid primary key default gen_random_uuid(),
  band_id    uuid not null references public.bands(id) on delete cascade,
  agency_id  uuid not null references public.agencies(id) on delete cascade,
  name       text not null check (length(trim(name)) > 0),
  year       int,
  notes      text,
  updated_at timestamptz not null default now()
);

create table if not exists public.shows (
  id         uuid primary key default gen_random_uuid(),
  tour_id    uuid not null references public.tours(id) on delete cascade,
  band_id    uuid not null references public.bands(id) on delete cascade,
  agency_id  uuid not null references public.agencies(id) on delete cascade,
  date       date,
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

-- ---------- v2: pessoas, formações, necessidades técnicas, faturação ----------
-- Pessoas do artista (músicos, técnicos, elenco). A ligação à conta faz-se pelo email.
create table if not exists public.people (
  id         uuid primary key default gen_random_uuid(),
  band_id    uuid not null references public.bands(id) on delete cascade,
  agency_id  uuid not null references public.agencies(id) on delete cascade,
  kind       text not null default 'musician' check (kind in ('musician','tech','cast')),
  role       text,
  name       text,
  phone      text,
  email      text,
  sort       int not null default 0,
  created_at timestamptz not null default now()
);
-- Formações do artista (ex. Banda completa, Acústico, Showcase)
create table if not exists public.formations (
  id         uuid primary key default gen_random_uuid(),
  band_id    uuid not null references public.bands(id) on delete cascade,
  agency_id  uuid not null references public.agencies(id) on delete cascade,
  name       text not null check (length(trim(name)) > 0),
  sort       int not null default 0,
  riders     jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
create table if not exists public.formation_members (
  formation_id uuid not null references public.formations(id) on delete cascade,
  person_id    uuid not null references public.people(id) on delete cascade,
  agency_id    uuid not null references public.agencies(id) on delete cascade,
  primary key (formation_id, person_id)
);
-- Entidades de faturação do artista
create table if not exists public.billing_entities (
  id         uuid primary key default gen_random_uuid(),
  band_id    uuid not null references public.bands(id) on delete cascade,
  agency_id  uuid not null references public.agencies(id) on delete cascade,
  company    text,
  address    text,
  email      text,
  nif        text,
  code       text,
  sort       int not null default 0,
  key        text generated always as (
    coalesce(nullif(regexp_replace(coalesce(nif,''),'\D','','g'),''), lower(trim(coalesce(company,'')||'|'||coalesce(address,'')))) ) stored,
  created_at timestamptz not null default now()
);
alter table public.shows add column if not exists formation_id uuid references public.formations(id) on delete restrict;
alter table public.shows add column if not exists billing_entity_id uuid references public.billing_entities(id) on delete set null;
-- Necessidades técnicas configuradas por formação: {"<formation_id>":[{"k":"co2","l":"CO2","g":"SFX"}]}
alter table public.tours add column if not exists needs jsonb not null default '{}'::jsonb;
create index if not exists people_band_idx on public.people(band_id);
create index if not exists people_email_idx on public.people(lower(email));
create index if not exists formations_band_idx on public.formations(band_id);
create index if not exists fm_person_idx on public.formation_members(person_id);
create index if not exists billing_band_idx on public.billing_entities(band_id);
create index if not exists shows_formation_idx on public.shows(formation_id);

create index if not exists members_user_idx on public.members(user_id);
create index if not exists bands_agency_idx on public.bands(agency_id);
create index if not exists tours_band_idx   on public.tours(band_id);
create index if not exists shows_tour_idx   on public.shows(tour_id);
create index if not exists shows_date_idx   on public.shows(agency_id, date);
create index if not exists invites_email_idx on public.invites(email);

-- Mantém agency_id/band_id coerentes com o pai (impede "mudar" uma data de agência)
create or replace function public._fill_parent_ids() returns trigger
language plpgsql security definer set search_path = public as $$
declare f public.formations; e public.billing_entities;
begin
  if tg_table_name = 'tours' then
    select agency_id into new.agency_id from public.bands where id = new.band_id;
  elsif tg_table_name in ('people','formations','billing_entities') then
    select agency_id into new.agency_id from public.bands where id = new.band_id;
  elsif tg_table_name = 'shows' then
    select band_id, agency_id into new.band_id, new.agency_id from public.tours where id = new.tour_id;
    if new.data ? 'date' and (new.data->>'date') ~ '^\d{4}-\d{2}-\d{2}$' then
      new.date := (new.data->>'date')::date;
    end if;
    if new.formation_id is not null then
      select * into f from public.formations where id = new.formation_id;
      if not found or f.band_id <> new.band_id then
        raise exception 'A formação não pertence a este artista' using errcode = '23514';
      end if;
    end if;
    if new.billing_entity_id is not null then
      select * into e from public.billing_entities where id = new.billing_entity_id;
      if not found or e.band_id <> new.band_id then
        raise exception 'A entidade de faturação não pertence a este artista' using errcode = '23514';
      end if;
    end if;
  end if;
  if tg_table_name in ('tours','shows','formations') then new.updated_at := now(); end if;
  return new;
end $$;

drop trigger if exists people_fill on public.people;
create trigger people_fill before insert or update on public.people
  for each row execute function public._fill_parent_ids();
drop trigger if exists formations_fill on public.formations;
create trigger formations_fill before insert or update on public.formations
  for each row execute function public._fill_parent_ids();
drop trigger if exists billing_fill on public.billing_entities;
create trigger billing_fill before insert or update on public.billing_entities
  for each row execute function public._fill_parent_ids();

drop trigger if exists tours_fill on public.tours;
create trigger tours_fill before insert or update on public.tours
  for each row execute function public._fill_parent_ids();
drop trigger if exists shows_fill on public.shows;
create trigger shows_fill before insert or update on public.shows
  for each row execute function public._fill_parent_ids();

create or replace function public._touch() returns trigger language plpgsql as $$
begin new.updated_at := now(); return new; end $$;
drop trigger if exists bands_touch on public.bands;
create trigger bands_touch before update on public.bands for each row execute function public._touch();

-- ---------- Funções de permissão ----------------------------------------

create or replace function public.my_role(a uuid) returns text
language sql stable security definer set search_path = public as $$
  select role from public.members where agency_id = a and user_id = auth.uid()
$$;

create or replace function public.is_member(a uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.members where agency_id = a and user_id = auth.uid())
$$;

create or replace function public.can_edit(a uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role(a) in ('admin','editor'), false)
$$;

create or replace function public.is_admin(a uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role(a) = 'admin', false)
$$;

create or replace function public.can_see_band(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(
    select 1 from public.members m
    where m.agency_id = a and m.user_id = auth.uid()
      and (m.role in ('admin','editor') or m.band_ids is null or b = any(m.band_ids))
  )
$$;

-- Criar agência: quem cria fica admin
create or replace function public._agency_creator_admin() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.members(agency_id, user_id, email, role, profile)
  values (new.id, new.created_by, (select email from auth.users where id = new.created_by), 'admin', 'prod')
  on conflict do nothing;
  return new;
end $$;
drop trigger if exists agencies_creator on public.agencies;
create trigger agencies_creator after insert on public.agencies
  for each row execute function public._agency_creator_admin();

-- ---------- Segurança por linha (RLS) ------------------------------------

alter table public.agencies enable row level security;
alter table public.members  enable row level security;
alter table public.invites  enable row level security;
alter table public.bands    enable row level security;
alter table public.tours    enable row level security;
alter table public.shows    enable row level security;

drop policy if exists ag_sel on public.agencies;
create policy ag_sel on public.agencies for select to authenticated using (public.is_member(id));
-- Agências só se criam pela função create_agency (que verifica quem pode criar)
drop policy if exists ag_ins on public.agencies;
drop policy if exists ag_upd on public.agencies;
create policy ag_upd on public.agencies for update to authenticated using (public.is_admin(id)) with check (public.is_admin(id));
drop policy if exists ag_del on public.agencies;
create policy ag_del on public.agencies for delete to authenticated using (public.is_admin(id));

drop policy if exists mem_sel on public.members;
create policy mem_sel on public.members for select to authenticated using (public.is_member(agency_id));
drop policy if exists mem_ins on public.members;
create policy mem_ins on public.members for insert to authenticated with check (public.is_admin(agency_id));
drop policy if exists mem_upd on public.members;
create policy mem_upd on public.members for update to authenticated using (public.is_admin(agency_id)) with check (public.is_admin(agency_id));
drop policy if exists mem_del on public.members;
create policy mem_del on public.members for delete to authenticated using (public.is_admin(agency_id) or user_id = auth.uid());

drop policy if exists inv_sel on public.invites;
create policy inv_sel on public.invites for select to authenticated using (public.is_admin(agency_id));
drop policy if exists inv_all on public.invites;
create policy inv_all on public.invites for all to authenticated using (public.is_admin(agency_id)) with check (public.is_admin(agency_id));

drop policy if exists band_sel on public.bands;
create policy band_sel on public.bands for select to authenticated using (public.can_see_band(agency_id, id));
drop policy if exists band_ins on public.bands;
create policy band_ins on public.bands for insert to authenticated with check (public.can_edit(agency_id));
drop policy if exists band_upd on public.bands;
create policy band_upd on public.bands for update to authenticated using (public.can_edit(agency_id)) with check (public.can_edit(agency_id));
drop policy if exists band_del on public.bands;
create policy band_del on public.bands for delete to authenticated using (public.can_edit(agency_id));

drop policy if exists tour_sel on public.tours;
create policy tour_sel on public.tours for select to authenticated using (public.can_see_band(agency_id, band_id));
drop policy if exists tour_ins on public.tours;
create policy tour_ins on public.tours for insert to authenticated
  with check (exists(select 1 from public.bands b where b.id = band_id and public.can_edit(b.agency_id)));
drop policy if exists tour_upd on public.tours;
create policy tour_upd on public.tours for update to authenticated using (public.can_edit(agency_id))
  with check (exists(select 1 from public.bands b where b.id = band_id and public.can_edit(b.agency_id)));
drop policy if exists tour_del on public.tours;
create policy tour_del on public.tours for delete to authenticated using (public.can_edit(agency_id));

-- As datas completas só são lidas diretamente por admin/editor.
-- Quem consulta lê através das funções abaixo, que cortam o que o perfil não pode ver.
drop policy if exists show_sel on public.shows;
create policy show_sel on public.shows for select to authenticated using (public.can_edit(agency_id));
drop policy if exists show_ins on public.shows;
create policy show_ins on public.shows for insert to authenticated
  with check (exists(select 1 from public.tours t where t.id = tour_id and public.can_edit(t.agency_id)));
drop policy if exists show_upd on public.shows;
create policy show_upd on public.shows for update to authenticated using (public.can_edit(agency_id))
  with check (exists(select 1 from public.tours t where t.id = tour_id and public.can_edit(t.agency_id)));
drop policy if exists show_del on public.shows;
create policy show_del on public.shows for delete to authenticated using (public.can_edit(agency_id));

-- ---------- Leitura filtrada por perfil ----------------------------------

-- Secções: hor, log, tec, mus, doc, stage, vend, fat, not
create or replace function public.default_access(p text) returns text[]
language sql immutable as $$
  select case p
    when 'art' then array['hor','log','tec','mus','doc','fat','not']
    else array['hor','log','tec','mus','doc','stage','vend','fat','not'] end
$$;

create or replace function public.allowed_sections(a uuid, b uuid) returns text[]
language plpgsql stable security definer set search_path = public as $$
declare m public.members; acc jsonb;
begin
  select * into m from public.members where agency_id = a and user_id = auth.uid();
  if not found then return array[]::text[]; end if;
  if m.role in ('admin','editor') then
    return array['hor','log','tec','mus','doc','stage','vend','fat','not'];
  end if;
  select access -> m.profile into acc from public.bands where id = b;
  if acc is null or jsonb_typeof(acc) <> 'array' then return public.default_access(m.profile); end if;
  return array(select jsonb_array_elements_text(acc));
end $$;

create or replace function public.filter_show(d jsonb, allowed text[]) returns jsonb
language plpgsql immutable as $$
declare r jsonb := d;
begin
  if not ('hor'   = any(allowed)) then r := r - array['times','schedule','travel']; end if;
  if not ('log'   = any(allowed)) then r := r - array['places','parking']; end if;
  if not ('tec'   = any(allowed)) then r := r - 'contacts'; end if;
  if not ('mus'   = any(allowed)) then r := r - 'musicians'; end if;
  if not ('doc'   = any(allowed)) then r := r - 'docs'; end if;
  if not ('stage' = any(allowed)) then r := r - array['stage','checks','needs','tech']; end if;
  if not ('vend'  = any(allowed)) then r := r - 'vendors'; end if;
  if not ('fat'   = any(allowed)) then r := r - 'billing'; end if;
  if not ('not'   = any(allowed)) then r := r - 'notes'; end if;
  return r;
end $$;

-- Quem vê uma data: gestores (admin/editor) vêem todas; os restantes só as das formações
-- onde estão incluídos (a ligação pessoa → conta faz-se pelo email).
create or replace function public.my_formation_ids(b uuid) returns uuid[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(distinct fm.formation_id), array[]::uuid[])
  from public.formation_members fm
  join public.formations f on f.id = fm.formation_id
  join public.people p on p.id = fm.person_id
  join auth.users u on lower(trim(p.email)) = lower(u.email)
  where u.id = auth.uid() and u.email_confirmed_at is not null and f.band_id = b
$$;

create or replace function public.can_see_show_row(a uuid, b uuid, f uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.can_see_band(a, b)
     and (public.can_edit(a) or (f is not null and f = any(public.my_formation_ids(b))))
$$;

-- Vista de uma data para quem lê: secções filtradas + formação + entidade de faturação
create or replace function public.show_view(s public.shows, al text[]) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d jsonb; f public.formations; e public.billing_entities;
begin
  d := public.filter_show(s.data, al);
  select * into f from public.formations where id = s.formation_id;
  d := d || jsonb_build_object('formation_id', s.formation_id, 'lineup', coalesce(f.name, ''));
  if 'fat' = any(al) then
    d := d || jsonb_build_object('billing_entity_id', s.billing_entity_id);
    if s.billing_entity_id is not null then
      select * into e from public.billing_entities where id = s.billing_entity_id;
      if found then
        d := d || jsonb_build_object('billing', jsonb_build_object(
          'company', coalesce(e.company,''), 'address', coalesce(e.address,''),
          'email', coalesce(e.email,''), 'nif', coalesce(e.nif,''), 'code', coalesce(e.code,'')));
      end if;
    end if;
  end if;
  return d;
end $$;

-- Datas de uma tour, já filtradas
create or replace function public.tour_shows(p_tour uuid)
returns table(id uuid, tour_id uuid, band_id uuid, agency_id uuid, date date, data jsonb, sections text[])
language plpgsql stable security definer set search_path = public as $$
declare t public.tours; al text[]; fids uuid[]; ed boolean;
begin
  select * into t from public.tours where tours.id = p_tour;
  if not found or not public.can_see_band(t.agency_id, t.band_id) then return; end if;
  al := public.allowed_sections(t.agency_id, t.band_id);
  ed := public.can_edit(t.agency_id);
  fids := public.my_formation_ids(t.band_id);
  return query
    select s.id, s.tour_id, s.band_id, s.agency_id, s.date, public.show_view(s, al), al
    from public.shows s
    where s.tour_id = p_tour and (ed or s.formation_id = any(fids))
    order by s.date nulls last;
end $$;

-- Próximas datas de todas as agências da pessoa
drop function if exists public.upcoming_shows(int);
create function public.upcoming_shows(p_limit int default 5)
returns table(id uuid, tour_id uuid, band_id uuid, agency_id uuid, date date, data jsonb,
              band_name text, band_color text, tour_name text, agency_name text, band_kind text)
language sql stable security definer set search_path = public as $$
  select s.id, s.tour_id, s.band_id, s.agency_id, s.date,
         public.show_view(s, public.allowed_sections(s.agency_id, s.band_id)),
         b.name, b.color, t.name, a.name, b.kind
  from public.shows s
  join public.bands b on b.id = s.band_id
  join public.tours t on t.id = s.tour_id
  join public.agencies a on a.id = s.agency_id
  where s.date >= current_date and public.can_see_show_row(s.agency_id, s.band_id, s.formation_id)
  order by s.date, s.data->>'showTime'
  limit greatest(1, least(p_limit, 50))
$$;

-- Quem pode criar agências: contas novas (sem agência) ou quem já é admin de alguma.
-- Contas que entraram por convite como editor ou consulta não podem.
create or replace function public.can_create_agency() returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and (
    (not exists(select 1 from public.members where user_id = auth.uid())
     and not exists(select 1 from public.invites i join auth.users u on u.id = auth.uid() where i.email = lower(u.email)))
    or exists(select 1 from public.members where user_id = auth.uid() and role = 'admin'))
$$;
grant execute on function public.can_create_agency() to authenticated;

-- Criar uma agência (quem cria fica admin) e devolver o id
create or replace function public.create_agency(p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare nid uuid;
begin
  if auth.uid() is null then raise exception 'Sem sessão'; end if;
  if not public.can_create_agency() then
    raise exception 'Só contas de admin podem criar agências' using errcode = '42501';
  end if;
  if length(trim(coalesce(p_name,''))) = 0 then raise exception 'Falta o nome'; end if;
  insert into public.agencies(name, created_by) values (trim(p_name), auth.uid()) returning id into nid;
  return nid;
end $$;
grant execute on function public.create_agency(text) to authenticated;

-- Ao entrar, a pessoa aceita os convites feitos ao seu email
create or replace function public.claim_invites() returns int
language plpgsql security definer set search_path = public as $$
declare em text; n int := 0; i public.invites;
begin
  if auth.uid() is null then return 0; end if;
  select lower(email) into em from auth.users where id = auth.uid() and email_confirmed_at is not null;
  if em is null then return 0; end if;
  for i in select * from public.invites where email = em loop
    insert into public.members(agency_id, user_id, email, name, role, profile, band_ids)
    values (i.agency_id, auth.uid(), em, i.name, i.role, i.profile, i.band_ids)
    on conflict (agency_id, user_id) do update
      set role = excluded.role, profile = excluded.profile, band_ids = excluded.band_ids,
          name = coalesce(excluded.name, members.name), email = excluded.email;
    delete from public.invites where id = i.id;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Um admin não pode ficar sem admins
create or replace function public._keep_one_admin() returns trigger
language plpgsql security definer set search_path = public as $$
declare a uuid := coalesce(old.agency_id, new.agency_id);
begin
  if exists(select 1 from public.agencies where id = a) and
     not exists(select 1 from public.members where agency_id = a and role = 'admin') then
    raise exception 'A agência precisa de pelo menos um admin';
  end if;
  return null;
end $$;
drop trigger if exists members_keep_admin on public.members;
create constraint trigger members_keep_admin after update or delete on public.members
  deferrable initially deferred for each row execute function public._keep_one_admin();

grant usage on schema public to authenticated;
grant select, insert, update, delete on public.agencies, public.members, public.invites,
  public.bands, public.tours, public.shows to authenticated;
grant execute on function public.tour_shows(uuid), public.upcoming_shows(int), public.claim_invites(),
  public.allowed_sections(uuid,uuid), public.is_member(uuid), public.can_edit(uuid), public.is_admin(uuid),
  public.can_see_band(uuid,uuid), public.my_role(uuid) to authenticated;
revoke all on public.agencies, public.members, public.invites, public.bands, public.tours, public.shows from anon;

-- ---------- Checklists pessoais ------------------------------------------
-- Cada pessoa tem a sua checklist por data (só ela a vê) e uma lista padrão reutilizável.

create or replace function public.can_see_show(sid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.shows s where s.id = sid
                and public.can_see_show_row(s.agency_id, s.band_id, s.formation_id))
$$;
grant execute on function public.can_see_show(uuid) to authenticated;

create table if not exists public.checklists (
  user_id    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  show_id    uuid not null references public.shows(id) on delete cascade,
  items      jsonb not null default '[]'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (user_id, show_id)
);
create table if not exists public.checklist_templates (
  user_id    uuid primary key default auth.uid() references auth.users(id) on delete cascade,
  items      jsonb not null default '[]'::jsonb,
  updated_at timestamptz not null default now()
);
alter table public.checklists enable row level security;
alter table public.checklist_templates enable row level security;
drop policy if exists ck_own on public.checklists;
create policy ck_own on public.checklists for all to authenticated
  using (user_id = auth.uid() and public.can_see_show(show_id))
  with check (user_id = auth.uid() and public.can_see_show(show_id));
drop policy if exists ckt_own on public.checklist_templates;
create policy ckt_own on public.checklist_templates for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
grant select, insert, update, delete on public.checklists, public.checklist_templates to authenticated;
revoke all on public.checklists, public.checklist_templates from anon;

-- ---------- Apagar a própria conta ----------------------------------------
-- Agências onde a pessoa é o único membro são apagadas com ela.
-- Se for o único admin de uma agência com mais pessoas, tem de passar a função de admin antes.
alter table public.agencies alter column created_by drop not null;

create or replace function public.delete_my_account() returns void
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r record; em text;
begin
  if uid is null then raise exception 'Sem sessão'; end if;
  for r in
    select m.agency_id, a.name from public.members m join public.agencies a on a.id = m.agency_id
    where m.user_id = uid and m.role = 'admin'
      and not exists(select 1 from public.members o where o.agency_id = m.agency_id and o.role = 'admin' and o.user_id <> uid)
  loop
    if exists(select 1 from public.members o where o.agency_id = r.agency_id and o.user_id <> uid) then
      raise exception 'És o único admin de "%". Passa a função de admin a outra pessoa antes de apagar a conta.', r.name using errcode = 'P0001';
    end if;
    delete from public.agencies where id = r.agency_id;
  end loop;
  select lower(email) into em from auth.users where id = uid;
  delete from public.invites where email = em;
  delete from auth.users where id = uid;
end $$;
revoke all on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;

-- ---------- Ficheiros (riders, desenhos de luz) ---------------------------
-- Pasta = id da agência / id do artista. Ver regras abaixo.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values ('files', 'files', false, 52428800,
  array['application/pdf','image/png','image/jpeg','image/webp','image/gif','image/heic','image/heif','text/plain','text/csv',
        'application/msword','application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        'application/vnd.ms-excel','application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'application/vnd.ms-powerpoint','application/vnd.openxmlformats-officedocument.presentationml.presentation',
        'application/vnd.oasis.opendocument.text','application/vnd.oasis.opendocument.spreadsheet','application/vnd.oasis.opendocument.presentation',
        'audio/mpeg','audio/wav','audio/x-wav'])
  on conflict (id) do update set file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- Caminho de cada ficheiro: <id da agência>/<id do artista>/<ficheiro>.
-- Ler: gestores, ou quem tem acesso ao artista e permissão para ver a secção "Documentos".
-- Carregar/apagar: gestores, e só para um artista dessa agência.
create or replace function public._file_parts(p text, out a uuid, out b uuid)
language plpgsql immutable as $$
declare seg text[] := string_to_array(p, '/');
begin
  if array_length(seg, 1) = 3 and seg[1] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
     and seg[2] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' and seg[3] <> '' then
    a := seg[1]::uuid; b := seg[2]::uuid;
  end if;
end $$;
create or replace function public.can_read_file(p text) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare x record;
begin
  select * into x from public._file_parts(p);
  if x.a is null then return false; end if;
  if not exists(select 1 from public.bands where id = x.b and agency_id = x.a) then return false; end if;
  return public.can_edit(x.a) or (public.can_see_band(x.a, x.b) and 'doc' = any(public.allowed_sections(x.a, x.b)));
end $$;
create or replace function public.can_write_file(p text) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare x record;
begin
  select * into x from public._file_parts(p);
  if x.a is null then return false; end if;
  return public.can_edit(x.a) and exists(select 1 from public.bands where id = x.b and agency_id = x.a);
end $$;
revoke all on function public._file_parts(text), public.can_read_file(text), public.can_write_file(text) from public, anon;
grant execute on function public._file_parts(text), public.can_read_file(text), public.can_write_file(text) to authenticated;

drop policy if exists rc_files_read on storage.objects;
create policy rc_files_read on storage.objects for select to authenticated
  using (bucket_id = 'files' and public.can_read_file(name));
drop policy if exists rc_files_ins on storage.objects;
create policy rc_files_ins on storage.objects for insert to authenticated
  with check (bucket_id = 'files' and public.can_write_file(name));
drop policy if exists rc_files_upd on storage.objects;
create policy rc_files_upd on storage.objects for update to authenticated
  using (bucket_id = 'files' and public.can_write_file(name));
drop policy if exists rc_files_del on storage.objects;
create policy rc_files_del on storage.objects for delete to authenticated
  using (bucket_id = 'files' and public.can_write_file(name));


-- =====================================================================
--  v2 — Formações, convites automáticos, necessidades técnicas, faturação
-- =====================================================================

-- Convite automático de uma pessoa (email) ao artista ---------------------
-- Se o email já tem conta → fica ligada à agência/artista sem novo registo.
-- Se não tem → fica um convite pendente (um só por agência+email); ao registar-se, entra sozinha.
create or replace function public._invite_email(a uuid, b uuid, em text, nm text, kind text)
returns text language plpgsql security definer set search_path = public as $$
declare uid uuid; m public.members; i public.invites; prof text := case when kind = 'tech' then 'tec' else 'art' end;
begin
  em := lower(trim(coalesce(em, '')));
  if em = '' or position('@' in em) < 2 then return 'none'; end if;
  select id into uid from auth.users where lower(email) = em and email_confirmed_at is not null limit 1;
  if uid is not null then
    select * into m from public.members where agency_id = a and user_id = uid;
    if found then
      if m.role = 'viewer' and m.band_ids is not null and not (b = any(m.band_ids)) then
        update public.members set band_ids = array_append(band_ids, b) where agency_id = a and user_id = uid;
      end if;
    else
      insert into public.members(agency_id, user_id, email, name, role, profile, band_ids)
      values (a, uid, em, nullif(trim(coalesce(nm,'')),''), 'viewer', prof, array[b]);
    end if;
    return 'accepted';
  end if;
  select * into i from public.invites where agency_id = a and email = em;
  if found then
    if i.role = 'viewer' and i.band_ids is not null and not (b = any(i.band_ids)) then
      update public.invites set band_ids = array_append(band_ids, b) where id = i.id;
    end if;
  else
    insert into public.invites(agency_id, email, name, role, profile, band_ids)
    values (a, em, nullif(trim(coalesce(nm,'')),''), 'viewer', prof, array[b]);
  end if;
  return 'pending';
end $$;
revoke all on function public._invite_email(uuid,uuid,text,text,text) from public, anon, authenticated;

create or replace function public._person_invite() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or not public.can_edit(new.agency_id) then return new; end if;
  if coalesce(trim(new.email),'') = '' then return new; end if;
  if tg_op = 'UPDATE' and lower(trim(coalesce(old.email,''))) = lower(trim(new.email)) then return new; end if;
  perform public._invite_email(new.agency_id, new.band_id, new.email, new.name, new.kind);
  return new;
end $$;
drop trigger if exists people_invite on public.people;
create trigger people_invite after insert or update of email on public.people
  for each row execute function public._person_invite();

-- Estado dos convites das pessoas de um artista (só gestores)
create or replace function public.people_status(p_band uuid)
returns table(person_id uuid, status text)
language sql stable security definer set search_path = public as $$
  select p.id,
    case when coalesce(trim(p.email),'') = '' then 'none'
         when exists(select 1 from public.members m where m.agency_id = p.agency_id and lower(m.email) = lower(trim(p.email))) then 'accepted'
         when exists(select 1 from public.invites i where i.agency_id = p.agency_id and i.email = lower(trim(p.email))) then 'pending'
         else 'none' end
  from public.people p
  where p.band_id = p_band and public.can_edit(p.agency_id)
$$;

-- Reenviar = refazer o convite sem duplicar (renova a data do convite pendente)
create or replace function public.resend_invite(p_person uuid) returns text
language plpgsql security definer set search_path = public as $$
declare p public.people; r text;
begin
  select * into p from public.people where id = p_person;
  if not found or not public.can_edit(p.agency_id) then
    raise exception 'Sem permissão' using errcode = '42501';
  end if;
  r := public._invite_email(p.agency_id, p.band_id, p.email, p.name, p.kind);
  if r = 'pending' then
    update public.invites set created_at = now() where agency_id = p.agency_id and email = lower(trim(p.email));
  end if;
  return r;
end $$;

-- Cada artista tem sempre pelo menos uma formação -------------------------
create or replace function public._band_default_formation() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.formations(band_id, agency_id, name)
  values (new.id, new.agency_id,
          coalesce(nullif(trim(coalesce(new.lineup,'')),''), case when new.kind = 'show' then 'Companhia' else 'Banda completa' end));
  return new;
end $$;
drop trigger if exists bands_default_formation on public.bands;
create trigger bands_default_formation after insert on public.bands
  for each row execute function public._band_default_formation();

create or replace function public._keep_one_formation() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists(select 1 from public.bands where id = old.band_id)
     and not exists(select 1 from public.formations where band_id = old.band_id and id <> old.id) then
    raise exception 'O artista precisa de pelo menos uma formação' using errcode = 'P0001';
  end if;
  return old;
end $$;
drop trigger if exists formations_keep_one on public.formations;
create trigger formations_keep_one before delete on public.formations
  for each row execute function public._keep_one_formation();

create or replace function public._fm_fill() returns trigger
language plpgsql security definer set search_path = public as $$
declare f public.formations; p public.people;
begin
  select * into f from public.formations where id = new.formation_id;
  select * into p from public.people where id = new.person_id;
  if f.id is null or p.id is null or f.band_id <> p.band_id then
    raise exception 'A pessoa e a formação têm de ser do mesmo artista' using errcode = '23514';
  end if;
  new.agency_id := f.agency_id;
  return new;
end $$;
drop trigger if exists fm_fill on public.formation_members;
create trigger fm_fill before insert or update on public.formation_members
  for each row execute function public._fm_fill();

-- RLS das tabelas novas -----------------------------------------------------
alter table public.people            enable row level security;
alter table public.formations        enable row level security;
alter table public.formation_members enable row level security;
alter table public.billing_entities  enable row level security;

drop policy if exists ppl_sel on public.people;
create policy ppl_sel on public.people for select to authenticated using (public.can_edit(agency_id));
drop policy if exists ppl_ins on public.people;
create policy ppl_ins on public.people for insert to authenticated with check (public.can_edit(agency_id));
drop policy if exists ppl_upd on public.people;
create policy ppl_upd on public.people for update to authenticated using (public.can_edit(agency_id)) with check (public.can_edit(agency_id));
drop policy if exists ppl_del on public.people;
create policy ppl_del on public.people for delete to authenticated using (public.can_edit(agency_id));

-- Quem não é gestor só vê as formações onde está incluído
drop policy if exists frm_sel on public.formations;
create policy frm_sel on public.formations for select to authenticated
  using (public.can_edit(agency_id) or (public.can_see_band(agency_id, band_id) and id = any(public.my_formation_ids(band_id))));
drop policy if exists frm_ins on public.formations;
create policy frm_ins on public.formations for insert to authenticated with check (public.can_edit(agency_id));
drop policy if exists frm_upd on public.formations;
create policy frm_upd on public.formations for update to authenticated using (public.can_edit(agency_id)) with check (public.can_edit(agency_id));
drop policy if exists frm_del on public.formations;
create policy frm_del on public.formations for delete to authenticated using (public.can_edit(agency_id));

drop policy if exists fm_sel on public.formation_members;
create policy fm_sel on public.formation_members for select to authenticated using (public.can_edit(agency_id));
drop policy if exists fm_ins on public.formation_members;
create policy fm_ins on public.formation_members for insert to authenticated with check (public.can_edit(agency_id));
drop policy if exists fm_del on public.formation_members;
create policy fm_del on public.formation_members for delete to authenticated using (public.can_edit(agency_id));

drop policy if exists bil_sel on public.billing_entities;
create policy bil_sel on public.billing_entities for select to authenticated using (public.can_edit(agency_id));
drop policy if exists bil_ins on public.billing_entities;
create policy bil_ins on public.billing_entities for insert to authenticated with check (public.can_edit(agency_id));
drop policy if exists bil_upd on public.billing_entities;
create policy bil_upd on public.billing_entities for update to authenticated using (public.can_edit(agency_id)) with check (public.can_edit(agency_id));
drop policy if exists bil_del on public.billing_entities;
create policy bil_del on public.billing_entities for delete to authenticated using (public.can_edit(agency_id));

grant select, insert, update, delete on public.people, public.formations, public.formation_members, public.billing_entities to authenticated;
revoke all on public.people, public.formations, public.formation_members, public.billing_entities from anon;
grant execute on function public.my_formation_ids(uuid), public.can_see_show_row(uuid,uuid,uuid),
  public.people_status(uuid), public.resend_invite(uuid) to authenticated;
revoke execute on function public.show_view(public.shows, text[]) from public, anon;
grant execute on function public.show_view(public.shows, text[]) to authenticated;

-- ---------- Migração dos dados existentes (idempotente) ---------------------
do $mig$
declare b record; r record; el record; pid uuid; fid uuid; dn text; created boolean;
        newcrew jsonb; newmus jsonb; k text; eid uuid; bl jsonb;
begin
  for b in select * from public.bands loop
    dn := coalesce(nullif(trim(coalesce(b.lineup,'')),''), case when b.kind = 'show' then 'Companhia' else 'Banda completa' end);

    -- 1) equipa base (jsonb) → pessoas
    if not exists(select 1 from public.people where band_id = b.id)
       and (jsonb_array_length(b.crew) > 0 or jsonb_array_length(b.musicians) > 0) then
      newcrew := '[]'::jsonb; newmus := '[]'::jsonb;
      for el in select e as j, o from jsonb_array_elements(b.crew) with ordinality as t(e, o) loop
        insert into public.people(band_id, agency_id, kind, role, name, phone, email, sort)
        values (b.id, b.agency_id, 'tech', el.j->>'role', el.j->>'name', el.j->>'phone', el.j->>'email', el.o)
        returning id into pid;
        newcrew := newcrew || jsonb_build_array((el.j - 'id') || jsonb_build_object('id', pid));
      end loop;
      for el in select e as j, o from jsonb_array_elements(b.musicians) with ordinality as t(e, o) loop
        insert into public.people(band_id, agency_id, kind, role, name, phone, email, sort)
        values (b.id, b.agency_id, case when b.kind = 'show' then 'cast' else 'musician' end,
                el.j->>'role', el.j->>'name', el.j->>'phone', el.j->>'email', el.o)
        returning id into pid;
        newmus := newmus || jsonb_build_array((el.j - 'id') || jsonb_build_object('id', pid));
      end loop;
      update public.bands set crew = newcrew, musicians = newmus where id = b.id;
    end if;

    -- 2) formações a partir do texto "formação" das datas (ou a da banda)
    created := false;
    if not exists(select 1 from public.formations where band_id = b.id) then
      created := true;
      for r in
        select distinct on (lower(n)) n from (
          select coalesce(nullif(trim(coalesce(data->>'lineup','')),''), dn) as n
          from public.shows where band_id = b.id) x
      loop
        insert into public.formations(band_id, agency_id, name) values (b.id, b.agency_id, r.n);
      end loop;
      if not exists(select 1 from public.formations where band_id = b.id) then
        insert into public.formations(band_id, agency_id, name) values (b.id, b.agency_id, dn);
      end if;
    end if;
    -- toda a equipa base fica em todas as formações (ninguém perde acesso; ajusta-se depois)
    if created then
      insert into public.formation_members(formation_id, person_id, agency_id)
      select f.id, p.id, b.agency_id from public.formations f cross join public.people p
      where f.band_id = b.id and p.band_id = b.id
      on conflict do nothing;
    end if;
    -- 3) cada data fica com a sua formação
    update public.shows s set formation_id = coalesce(
        (select f.id from public.formations f where f.band_id = b.id
           and lower(f.name) = lower(coalesce(nullif(trim(coalesce(s.data->>'lineup','')),''), dn)) limit 1),
        (select f.id from public.formations f where f.band_id = b.id order by f.sort, f.name limit 1))
    where s.band_id = b.id and s.formation_id is null;
  end loop;

  -- 4) PALCO/SFX → Necessidades técnicas (o estado de cada item passa de "checks" para "needs")
  update public.shows set data = (data - 'checks') || jsonb_build_object('needs', data->'checks')
  where data ? 'checks' and not (data ? 'needs');

  -- 5) faturação das datas → entidades do artista (sem duplicar iguais)
  for r in select s.id, s.band_id, s.agency_id, s.data->'billing' as bl from public.shows s
           where s.billing_entity_id is null and jsonb_typeof(s.data->'billing') = 'object'
             and exists(select 1 from jsonb_each_text(s.data->'billing') x(k, v) where trim(coalesce(v,'')) <> '')
  loop
    bl := r.bl;
    k := coalesce(nullif(regexp_replace(coalesce(bl->>'nif',''), '\D', '', 'g'), ''),
                  lower(trim(coalesce(bl->>'company','') || '|' || coalesce(bl->>'address',''))));
    select id into eid from public.billing_entities where band_id = r.band_id and key = k limit 1;
    if eid is null then
      insert into public.billing_entities(band_id, agency_id, company, address, email, nif, code)
      values (r.band_id, r.agency_id, bl->>'company', bl->>'address', bl->>'email', bl->>'nif', bl->>'code')
      returning id into eid;
    end if;
    update public.shows set billing_entity_id = eid where id = r.id;
  end loop;

  if not exists(select 1 from public.shows where formation_id is null) then
    alter table public.shows alter column formation_id set not null;
  end if;
end $mig$;

-- Pedido mínimo à base de dados (usado pelo agendamento diário que a mantém acordada)
create or replace function public.ping() returns int language sql stable as $$ select 1 $$;
grant execute on function public.ping() to anon, authenticated;
-- ===== Roadcase · Merch (só admins e gestores) =====
-- Seguro de correr mais do que uma vez. Não mexe em nada do que já existe.

create table if not exists public.merch_items (
  id         uuid primary key default gen_random_uuid(),
  band_id    uuid not null references public.bands(id) on delete cascade,
  agency_id  uuid not null references public.agencies(id) on delete cascade,
  name       text not null check (length(trim(name)) > 0),
  price      numeric(10,2) not null default 0 check (price >= 0),
  cost       numeric(10,2) not null default 0 check (cost >= 0),
  variants   text[] not null default '{}',
  active     boolean not null default true,
  sort       int not null default 0,
  created_at timestamptz not null default now()
);
-- Entradas de stock (quantidade positiva) e ajustes/perdas (negativa)
create table if not exists public.merch_moves (
  id         uuid primary key default gen_random_uuid(),
  item_id    uuid not null references public.merch_items(id) on delete cascade,
  band_id    uuid not null references public.bands(id) on delete cascade,
  agency_id  uuid not null references public.agencies(id) on delete cascade,
  variant    text not null default '',
  qty        int not null check (qty <> 0),
  note       text,
  day        date not null default current_date,
  created_at timestamptz not null default now()
);
-- Vendas por data (um registo por artigo e variante)
create table if not exists public.merch_sales (
  id         uuid primary key default gen_random_uuid(),
  show_id    uuid not null references public.shows(id) on delete cascade,
  item_id    uuid not null references public.merch_items(id) on delete cascade,
  band_id    uuid not null references public.bands(id) on delete cascade,
  agency_id  uuid not null references public.agencies(id) on delete cascade,
  variant    text not null default '',
  qty        int not null check (qty >= 0),
  unit_price numeric(10,2) not null default 0,
  unit_cost  numeric(10,2) not null default 0,
  created_at timestamptz not null default now(),
  unique (show_id, item_id, variant)
);
create index if not exists merch_items_band_idx on public.merch_items(band_id);
create index if not exists merch_moves_band_idx on public.merch_moves(band_id);
create index if not exists merch_moves_item_idx on public.merch_moves(item_id);
create index if not exists merch_sales_band_idx on public.merch_sales(band_id);
create index if not exists merch_sales_show_idx on public.merch_sales(show_id);

-- agency_id/band_id vêm sempre do pai (não se pode "mudar" merch de agência)
create or replace function public._merch_fill() returns trigger
language plpgsql security definer set search_path = public as $$
declare it public.merch_items; sb uuid;
begin
  if tg_table_name = 'merch_items' then
    select agency_id into new.agency_id from public.bands where id = new.band_id;
    if new.agency_id is null then raise exception 'Artista inválido' using errcode = '23514'; end if;
  else
    select * into it from public.merch_items where id = new.item_id;
    if not found then raise exception 'Artigo inválido' using errcode = '23514'; end if;
    new.band_id := it.band_id; new.agency_id := it.agency_id;
    if tg_table_name = 'merch_sales' then
      select band_id into sb from public.shows where id = new.show_id;
      if sb is distinct from it.band_id then
        raise exception 'A data e o artigo têm de ser do mesmo artista' using errcode = '23514';
      end if;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists merch_items_fill on public.merch_items;
create trigger merch_items_fill before insert or update on public.merch_items for each row execute function public._merch_fill();
drop trigger if exists merch_moves_fill on public.merch_moves;
create trigger merch_moves_fill before insert or update on public.merch_moves for each row execute function public._merch_fill();
drop trigger if exists merch_sales_fill on public.merch_sales;
create trigger merch_sales_fill before insert or update on public.merch_sales for each row execute function public._merch_fill();

alter table public.merch_items enable row level security;
alter table public.merch_moves enable row level security;
alter table public.merch_sales enable row level security;
do $p$ declare t text; begin
  foreach t in array array['merch_items','merch_moves','merch_sales'] loop
    execute format('drop policy if exists %I on public.%I', t||'_sel', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.can_edit(agency_id))', t||'_sel', t);
    execute format('drop policy if exists %I on public.%I', t||'_ins', t);
    execute format('create policy %I on public.%I for insert to authenticated with check (public.can_edit(agency_id))', t||'_ins', t);
    execute format('drop policy if exists %I on public.%I', t||'_upd', t);
    execute format('create policy %I on public.%I for update to authenticated using (public.can_edit(agency_id)) with check (public.can_edit(agency_id))', t||'_upd', t);
    execute format('drop policy if exists %I on public.%I', t||'_del', t);
    execute format('create policy %I on public.%I for delete to authenticated using (public.can_edit(agency_id))', t||'_del', t);
  end loop;
end $p$;
grant select, insert, update, delete on public.merch_items, public.merch_moves, public.merch_sales to authenticated;
revoke all on public.merch_items, public.merch_moves, public.merch_sales from anon;
-- ===== Roadcase · Notificações push =====
-- Seguro de correr mais do que uma vez.

create table if not exists public.push_subscriptions (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references auth.users(id) on delete cascade,
  endpoint   text not null unique,
  p256dh     text not null,
  auth       text not null,
  ua         text,
  created_at timestamptz not null default now()
);
create index if not exists push_subs_user_idx on public.push_subscriptions(user_id);
alter table public.push_subscriptions enable row level security;
-- ninguém lê nem escreve diretamente; só pelas funções abaixo
revoke all on public.push_subscriptions from anon, authenticated;

-- Guardar / remover a subscrição deste dispositivo (a do utilizador com sessão iniciada)
create or replace function public.save_push_subscription(p_endpoint text, p_p256dh text, p_auth text, p_ua text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Sem sessão' using errcode = '42501'; end if;
  if coalesce(length(p_endpoint),0) < 10 or p_endpoint !~ '^https://' then raise exception 'Endereço inválido' using errcode = '22023'; end if;
  insert into public.push_subscriptions(user_id, endpoint, p256dh, auth, ua)
  values (auth.uid(), p_endpoint, p_p256dh, p_auth, left(p_ua, 200))
  on conflict (endpoint) do update set user_id = auth.uid(), p256dh = excluded.p256dh, auth = excluded.auth, ua = excluded.ua;
end $$;
create or replace function public.remove_push_subscription(p_endpoint text)
returns void language sql security definer set search_path = public as $$
  delete from public.push_subscriptions where endpoint = p_endpoint and user_id = auth.uid()
$$;
revoke all on function public.save_push_subscription(text,text,text,text) from public, anon;
revoke all on function public.remove_push_subscription(text) from public, anon;
grant execute on function public.save_push_subscription(text,text,text,text) to authenticated;
grant execute on function public.remove_push_subscription(text) to authenticated;

-- Destinatários: pessoas da formação, com conta na agência e dispositivo registado (só a função de envio usa isto)
create or replace function public.push_targets(p_formation uuid, p_exclude uuid)
returns table(user_id uuid, endpoint text, p256dh text, auth text)
language sql stable security definer set search_path = public as $$
  select s.user_id, s.endpoint, s.p256dh, s.auth
  from public.push_subscriptions s
  join auth.users u on u.id = s.user_id and u.email_confirmed_at is not null
  join public.formations f on f.id = p_formation
  where s.user_id is distinct from p_exclude
    and exists (select 1 from public.members m
                where m.agency_id = f.agency_id and m.user_id = s.user_id
                  and (m.band_ids is null or f.band_id = any(m.band_ids)))
    and exists (select 1 from public.formation_members fm join public.people p on p.id = fm.person_id
                where fm.formation_id = f.id and lower(trim(p.email)) = lower(u.email))
$$;
revoke all on function public.push_targets(uuid, uuid) from public, anon, authenticated;
grant execute on function public.push_targets(uuid, uuid) to service_role;

-- ---------- Endurecimento: quem pode executar o quê -----------------------
-- Funções de gatilho: ninguém as chama diretamente (os gatilhos funcionam na mesma).
revoke all on function public._agency_creator_admin(), public._band_default_formation(), public._fill_parent_ids(),
  public._fm_fill(), public._keep_one_admin(), public._keep_one_formation(), public._merch_fill(), public._person_invite()
  from public, anon, authenticated;
-- Funções de apoio e RPCs: só com sessão iniciada (ping fica aberta para o "manter ativo").
revoke all on function public.allowed_sections(uuid,uuid), public.can_create_agency(), public.can_edit(uuid),
  public.can_see_band(uuid,uuid), public.can_see_show(uuid), public.can_see_show_row(uuid,uuid,uuid), public.claim_invites(),
  public.create_agency(text), public.is_admin(uuid), public.is_member(uuid), public.my_formation_ids(uuid), public.my_role(uuid),
  public.people_status(uuid), public.resend_invite(uuid), public.tour_shows(uuid), public.upcoming_shows(int)
  from public, anon;
grant execute on function public.allowed_sections(uuid,uuid), public.can_create_agency(), public.can_edit(uuid),
  public.can_see_band(uuid,uuid), public.can_see_show(uuid), public.can_see_show_row(uuid,uuid,uuid), public.claim_invites(),
  public.create_agency(text), public.is_admin(uuid), public.is_member(uuid), public.my_formation_ids(uuid), public.my_role(uuid),
  public.people_status(uuid), public.resend_invite(uuid), public.tour_shows(uuid), public.upcoming_shows(int)
  to authenticated;
alter function public._touch() set search_path = public;
alter function public.default_access(text) set search_path = public;
alter function public.filter_show(jsonb, text[]) set search_path = public;
alter function public.ping() set search_path = public;
-- ============================================================================
-- Aprovação de novas agências + visão geral para o dono da plataforma
-- Só o dono (platform_admins) cria agências ou aprova pedidos. Tudo o resto pede.
-- ============================================================================

-- Donos da plataforma: só se escreve pelo SQL Editor / Supabase (ninguém pela app).
create table if not exists public.platform_admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.platform_admins enable row level security;
revoke all on public.platform_admins from anon, authenticated;

create or replace function public.is_platform_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and exists(select 1 from public.platform_admins where user_id = auth.uid())
$$;

-- Pedidos de agência
create table if not exists public.agency_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  email text not null,
  name text not null check (length(trim(name)) between 1 and 80),
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  agency_id uuid references public.agencies(id) on delete set null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decided_by uuid
);
create unique index if not exists agency_requests_one_pending on public.agency_requests(user_id) where status = 'pending';
alter table public.agency_requests enable row level security;
revoke all on public.agency_requests from anon, authenticated;
grant select on public.agency_requests to authenticated;
drop policy if exists areq_own on public.agency_requests;
create policy areq_own on public.agency_requests for select to authenticated using (user_id = auth.uid());

-- Criar agência diretamente: só o dono da plataforma.
create or replace function public.can_create_agency() returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_platform_admin()
$$;

create or replace function public.create_agency(p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare nid uuid;
begin
  if auth.uid() is null then raise exception 'Sem sessão'; end if;
  if not public.is_platform_admin() then
    raise exception 'A criação de agências precisa de aprovação' using errcode = '42501';
  end if;
  if length(trim(coalesce(p_name,''))) = 0 then raise exception 'Falta o nome'; end if;
  insert into public.agencies(name, created_by) values (trim(p_name), auth.uid()) returning id into nid;
  return nid;
end $$;

-- Pedir uma agência (conta com email confirmado; um pedido pendente de cada vez)
create or replace function public.request_agency(p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare em text; nid uuid;
begin
  if auth.uid() is null then raise exception 'Sem sessão'; end if;
  select lower(email) into em from auth.users where id = auth.uid() and email_confirmed_at is not null;
  if em is null then raise exception 'Confirma primeiro o email' using errcode = '42501'; end if;
  if length(trim(coalesce(p_name,''))) = 0 or length(trim(p_name)) > 80 then raise exception 'Nome inválido'; end if;
  if exists(select 1 from public.agency_requests where user_id = auth.uid() and status = 'pending') then
    raise exception 'Já tens um pedido pendente' using errcode = '23505';
  end if;
  if (select count(*) from public.agency_requests where user_id = auth.uid()) >= 5 then
    raise exception 'Demasiados pedidos. Contacta a Roadcase.' using errcode = '42501';
  end if;
  insert into public.agency_requests(user_id, email, name) values (auth.uid(), em, trim(p_name)) returning id into nid;
  return nid;
end $$;

-- Aprovar ou recusar (só dono). Aprovar cria a agência e torna quem pediu admin dela.
create or replace function public.decide_agency_request(p_id uuid, p_approve boolean) returns uuid
language plpgsql security definer set search_path = public as $$
declare r public.agency_requests; nid uuid;
begin
  if not public.is_platform_admin() then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into r from public.agency_requests where id = p_id for update;
  if not found then raise exception 'Pedido não encontrado'; end if;
  if r.status <> 'pending' then raise exception 'Este pedido já foi decidido' using errcode = '23505'; end if;
  if p_approve then
    insert into public.agencies(name, created_by) values (r.name, r.user_id) returning id into nid;
    update public.agency_requests set status='approved', agency_id=nid, decided_at=now(), decided_by=auth.uid() where id = p_id;
  else
    update public.agency_requests set status='rejected', decided_at=now(), decided_by=auth.uid() where id = p_id;
  end if;
  return nid;
end $$;

-- Quem tem acesso à app (só dono): pedidos, agências com a sua equipa, contas sem agência
create or replace function public.platform_overview() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare out jsonb;
begin
  if not public.is_platform_admin() then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select jsonb_build_object(
    'requests', coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'email',r.email,'created_at',r.created_at) order by r.created_at)
                from public.agency_requests r where r.status='pending'),'[]'::jsonb),
    'agencies', coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'name',a.name,'created_at',a.created_at,
                  'members', coalesce((select jsonb_agg(jsonb_build_object('email',m.email,'name',m.name,'role',m.role) order by m.role, m.email)
                              from public.members m where m.agency_id=a.id),'[]'::jsonb)) order by a.created_at) from public.agencies a),'[]'::jsonb),
    'loose', coalesce((select jsonb_agg(jsonb_build_object('email',u.email,'created_at',u.created_at,'confirmed',u.email_confirmed_at is not null) order by u.created_at)
                from auth.users u
                where not exists(select 1 from public.members m where m.user_id=u.id)
                  and not exists(select 1 from public.agency_requests r where r.user_id=u.id and r.status='pending')),'[]'::jsonb)
  ) into out;
  return out;
end $$;

revoke all on function public.is_platform_admin(), public.request_agency(text), public.decide_agency_request(uuid,boolean),
  public.platform_overview(), public.can_create_agency(), public.create_agency(text) from public, anon;
grant execute on function public.is_platform_admin(), public.request_agency(text), public.decide_agency_request(uuid,boolean),
  public.platform_overview(), public.can_create_agency(), public.create_agency(text) to authenticated;

-- Visão geral com ids (para retirar acesso) e convites pendentes de cada agência
create or replace function public.platform_overview() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare out jsonb;
begin
  if not public.is_platform_admin() then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select jsonb_build_object(
    'requests', coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'email',r.email,'created_at',r.created_at) order by r.created_at)
                from public.agency_requests r where r.status='pending'),'[]'::jsonb),
    'agencies', coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'name',a.name,'created_at',a.created_at,
                  'members', coalesce((select jsonb_agg(jsonb_build_object('user_id',m.user_id,'email',m.email,'name',m.name,'role',m.role) order by m.role, m.email)
                              from public.members m where m.agency_id=a.id),'[]'::jsonb),
                  'invites', coalesce((select jsonb_agg(jsonb_build_object('id',i.id,'email',i.email,'role',i.role) order by i.email)
                              from public.invites i where i.agency_id=a.id),'[]'::jsonb)) order by a.created_at) from public.agencies a),'[]'::jsonb),
    'loose', coalesce((select jsonb_agg(jsonb_build_object('email',u.email,'created_at',u.created_at,'confirmed',u.email_confirmed_at is not null) order by u.created_at)
                from auth.users u
                where not exists(select 1 from public.members m where m.user_id=u.id)
                  and not exists(select 1 from public.agency_requests r where r.user_id=u.id and r.status='pending')),'[]'::jsonb)
  ) into out;
  return out;
end $$;

-- Retirar o acesso de uma pessoa a uma agência (só dono). Não apaga a conta nem a agência.
create or replace function public.platform_remove_member(p_agency uuid, p_user uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_platform_admin() then raise exception 'Sem permissão' using errcode = '42501'; end if;
  delete from public.members where agency_id = p_agency and user_id = p_user;
  if not found then raise exception 'Essa pessoa já não tem acesso'; end if;
end $$;

-- Cancelar um convite pendente (só dono)
create or replace function public.platform_remove_invite(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_platform_admin() then raise exception 'Sem permissão' using errcode = '42501'; end if;
  delete from public.invites where id = p_id;
end $$;

revoke all on function public.platform_remove_member(uuid,uuid), public.platform_remove_invite(uuid) from public, anon;
grant execute on function public.platform_remove_member(uuid,uuid), public.platform_remove_invite(uuid) to authenticated;
-- ============================================================================
-- Contas de teste: 5 dias, dados limpos a cada 24 h, limites, email bloqueado depois
-- ============================================================================
alter table public.agencies add column if not exists is_test boolean not null default false;

create table if not exists public.test_accounts (
  email text primary key,                 -- em minúsculas; fica para sempre (bloqueia novo teste)
  user_id uuid,                           -- sem FK de propósito: o bloqueio sobrevive se a conta for apagada
  agency_id uuid references public.agencies(id) on delete set null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  last_reset_at timestamptz not null default now(),
  status text not null default 'active' check (status in ('active','expired'))
);
create unique index if not exists test_accounts_user on public.test_accounts(user_id) where user_id is not null;
alter table public.test_accounts enable row level security;
revoke all on public.test_accounts from anon, authenticated;
grant select on public.test_accounts to authenticated;
drop policy if exists tacc_own on public.test_accounts;
create policy tacc_own on public.test_accounts for select to authenticated using (user_id = auth.uid());

-- Criar a conta de teste (email confirmado, sem agência, uma vez por email)
create or replace function public.start_test_account() returns uuid
language plpgsql security definer set search_path = public as $$
declare em text; nid uuid;
begin
  if auth.uid() is null then raise exception 'Sem sessão'; end if;
  select lower(email) into em from auth.users where id = auth.uid() and email_confirmed_at is not null;
  if em is null then raise exception 'Confirma primeiro o email' using errcode = '42501'; end if;
  if public.is_platform_admin() then raise exception 'A conta dona não precisa de teste' using errcode = '42501'; end if;
  if exists(select 1 from public.members where user_id = auth.uid()) then
    raise exception 'Esta conta já tem uma agência' using errcode = '42501'; end if;
  if exists(select 1 from public.test_accounts where email = em or user_id = auth.uid()) then
    raise exception 'Este email já usou a conta de teste' using errcode = '23505'; end if;
  if (select count(*) from public.test_accounts where status = 'active') >= 100 then
    raise exception 'Limite de contas de teste atingido. Tenta mais tarde.' using errcode = '42501'; end if;
  insert into public.agencies(name, created_by, is_test) values (left('Teste · ' || split_part(em,'@',1), 60), auth.uid(), true) returning id into nid;
  insert into public.test_accounts(email, user_id, agency_id, expires_at) values (em, auth.uid(), nid, now() + interval '5 days');
  return nid;
end $$;

-- Limites das agências de teste
create or replace function public._test_limit() returns trigger
language plpgsql security definer set search_path = public as $$
declare n int; mx int := tg_argv[0]::int;
begin
  if exists(select 1 from public.agencies where id = new.agency_id and is_test) then
    execute format('select count(*) from public.%I where agency_id = $1', tg_table_name) into n using new.agency_id;
    if n >= mx then raise exception 'Limite da conta de teste: máximo de % %', mx, tg_argv[1] using errcode = '54000'; end if;
  end if;
  return new;
end $$;
drop trigger if exists zz_test_limit on public.bands;
create trigger zz_test_limit before insert on public.bands for each row execute function public._test_limit(3, 'artistas');
drop trigger if exists zz_test_limit on public.tours;
create trigger zz_test_limit before insert on public.tours for each row execute function public._test_limit(5, 'tours');
drop trigger if exists zz_test_limit on public.shows;
create trigger zz_test_limit before insert on public.shows for each row execute function public._test_limit(30, 'datas');
drop trigger if exists zz_test_limit on public.people;
create trigger zz_test_limit before insert on public.people for each row execute function public._test_limit(30, 'pessoas');

-- Contas de teste não convidam equipa (convites ignorados) nem acrescentam membros
create or replace function public._test_no_invites() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists(select 1 from public.agencies where id = new.agency_id and is_test) then return null; end if;
  return new;
end $$;
drop trigger if exists zz_test_no_invites on public.invites;
create trigger zz_test_no_invites before insert on public.invites for each row execute function public._test_no_invites();

create or replace function public._test_no_members() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists(select 1 from public.agencies a where a.id = new.agency_id and a.is_test and a.created_by is distinct from new.user_id) then
    raise exception 'Contas de teste não têm equipa' using errcode = '54000';
  end if;
  return new;
end $$;
drop trigger if exists zz_test_no_members on public.members;
create trigger zz_test_no_members before insert on public.members for each row execute function public._test_no_members();

-- Sem ficheiros nas agências de teste
create or replace function public.can_write_file(p text) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare x record;
begin
  select * into x from public._file_parts(p);
  if x.a is null then return false; end if;
  if exists(select 1 from public.agencies where id = x.a and is_test) then return false; end if;
  return public.can_edit(x.a) and exists(select 1 from public.bands where id = x.b and agency_id = x.a);
end $$;

-- Limpar os dados de uma agência de teste (mantém a agência e quem a criou)
create or replace function public._wipe_agency_data(a uuid) returns void
language plpgsql security definer set search_path = public as $$
declare t text;
begin
  delete from public.bands where agency_id = a;
  for t in select c.table_name from information_schema.columns c join information_schema.tables tb
             on tb.table_schema = c.table_schema and tb.table_name = c.table_name and tb.table_type = 'BASE TABLE'
           where c.table_schema = 'public' and c.column_name = 'agency_id'
             and c.table_name not in ('agencies','members','test_accounts','agency_requests') loop
    execute format('delete from public.%I where agency_id = $1', t) using a;
  end loop;
end $$;

-- Manutenção (corre de hora a hora): acaba contas com mais de 5 dias e limpa as de mais de 24 h
create or replace function public.maintain_test_accounts() returns void
language plpgsql security definer set search_path = public as $$
declare r public.test_accounts;
begin
  for r in select * from public.test_accounts where status = 'active' and expires_at <= now() loop
    if r.agency_id is not null then delete from public.agencies where id = r.agency_id and is_test; end if;
    update public.test_accounts set status = 'expired', agency_id = null where email = r.email;
  end loop;
  for r in select * from public.test_accounts where status = 'active' and agency_id is not null
           and last_reset_at <= now() - interval '24 hours' loop
    perform public._wipe_agency_data(r.agency_id);
    update public.test_accounts set last_reset_at = now() where email = r.email;
  end loop;
end $$;

-- Dono: terminar já uma conta de teste (o email fica bloqueado para novos testes)
create or replace function public.platform_end_test(p_email text) returns void
language plpgsql security definer set search_path = public as $$
declare r public.test_accounts;
begin
  if not public.is_platform_admin() then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into r from public.test_accounts where email = lower(trim(p_email)) and status = 'active' for update;
  if not found then raise exception 'Conta de teste não encontrada'; end if;
  if r.agency_id is not null then delete from public.agencies where id = r.agency_id and is_test; end if;
  update public.test_accounts set status = 'expired', agency_id = null where email = r.email;
end $$;

-- Visão geral do dono: sem agências de teste na lista normal; contas de teste à parte
create or replace function public.platform_overview() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare out jsonb;
begin
  if not public.is_platform_admin() then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select jsonb_build_object(
    'requests', coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'email',r.email,'created_at',r.created_at) order by r.created_at)
                from public.agency_requests r where r.status='pending'),'[]'::jsonb),
    'agencies', coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'name',a.name,'created_at',a.created_at,
                  'members', coalesce((select jsonb_agg(jsonb_build_object('user_id',m.user_id,'email',m.email,'name',m.name,'role',m.role) order by m.role, m.email)
                              from public.members m where m.agency_id=a.id),'[]'::jsonb),
                  'invites', coalesce((select jsonb_agg(jsonb_build_object('id',i.id,'email',i.email,'role',i.role) order by i.email)
                              from public.invites i where i.agency_id=a.id),'[]'::jsonb)) order by a.created_at)
                from public.agencies a where not a.is_test),'[]'::jsonb),
    'tests', coalesce((select jsonb_agg(jsonb_build_object('email',t.email,'status',t.status,'created_at',t.created_at,'expires_at',t.expires_at,'last_reset_at',t.last_reset_at) order by t.status, t.created_at desc)
                from public.test_accounts t),'[]'::jsonb),
    'loose', coalesce((select jsonb_agg(jsonb_build_object('email',u.email,'created_at',u.created_at,'confirmed',u.email_confirmed_at is not null) order by u.created_at)
                from auth.users u
                where not exists(select 1 from public.members m where m.user_id=u.id)
                  and not exists(select 1 from public.agency_requests r where r.user_id=u.id and r.status='pending')),'[]'::jsonb)
  ) into out;
  return out;
end $$;

revoke all on function public._test_limit(), public._test_no_invites(), public._test_no_members(), public._wipe_agency_data(uuid),
  public.maintain_test_accounts() from public, anon, authenticated;
revoke all on function public.start_test_account(), public.platform_end_test(text) from public, anon;
grant execute on function public.start_test_account(), public.platform_end_test(text) to authenticated;

-- Agendar a manutenção de hora a hora (só onde o pg_cron existe)
do $$ begin
  if exists(select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'roadcase-test-accounts';
    perform cron.schedule('roadcase-test-accounts', '5 * * * *', 'select public.maintain_test_accounts()');
  end if;
end $$;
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
-- Resumo das datas de cada tour de um artista (só as datas que a pessoa pode ver)
create or replace function public.band_tour_summary(p_band uuid)
returns table(tour_id uuid, n int, first_date date, last_date date, next_date date)
language plpgsql stable security definer set search_path = public as $$
declare b public.bands; fids uuid[]; ed boolean;
begin
  select * into b from public.bands where id = p_band;
  if not found or not public.can_see_band(b.agency_id, b.id) then return; end if;
  ed := public.can_edit(b.agency_id);
  fids := public.my_formation_ids(b.id);
  return query
    select s.tour_id, count(*)::int, min(s.date), max(s.date), min(s.date) filter (where s.date >= current_date)
    from public.shows s
    where s.band_id = p_band and (ed or s.formation_id = any(fids))
    group by s.tour_id;
end $$;
revoke all on function public.band_tour_summary(uuid) from public, anon;
grant execute on function public.band_tour_summary(uuid) to authenticated;

-- Datas num intervalo (calendário e exportação), só as que a pessoa pode ver
create or replace function public.shows_between(p_from date, p_to date)
returns table(id uuid, tour_id uuid, band_id uuid, agency_id uuid, date date, data jsonb,
              band_name text, band_color text, tour_name text, agency_name text, band_kind text)
language sql stable security definer set search_path = public as $$
  select s.id, s.tour_id, s.band_id, s.agency_id, s.date,
         public.show_view(s, public.allowed_sections(s.agency_id, s.band_id)),
         b.name, b.color, t.name, a.name, b.kind
  from public.shows s
  join public.bands b on b.id = s.band_id
  join public.tours t on t.id = s.tour_id
  join public.agencies a on a.id = s.agency_id
  where s.date >= p_from and s.date <= least(p_to, p_from + 400) and public.can_see_show_row(s.agency_id, s.band_id, s.formation_id)
  order by s.date, s.data->>'showTime'
  limit 600
$$;
revoke all on function public.shows_between(date,date) from public, anon;
grant execute on function public.shows_between(date,date) to authenticated;
