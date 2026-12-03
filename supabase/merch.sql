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
