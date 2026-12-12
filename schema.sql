-- お買い物カウンター (okai-memo) database setup
-- Run once in the Supabase SQL Editor of your own project.
--
-- Access model: the items table cannot be touched directly with the
-- publishable (anon) key. The app goes through the functions below,
-- which only ever read/write the room whose key (long random token in
-- the invite URL) is presented. Caps keep abuse pointless:
-- at most 256 rooms, 64 items per room, names truncated to 12 characters,
-- at most 30 additions per room per minute. Items older than 30 days
-- are deleted when their room is opened (and across rooms on addition);
-- when all 256 rooms are in use, the longest-unused room is emptied
-- to make way for a new one. room_count() returns the occupancy.

create table if not exists public.items (
  id uuid primary key default gen_random_uuid(),
  room_code text not null,
  name text default '',
  price_excl integer not null check (price_excl >= 0),
  tax_rate integer not null default 8 check (tax_rate in (8, 10)),
  qty integer not null default 1 check (qty >= 1),
  created_at timestamptz not null default now()
);

create index if not exists items_room_code_idx on public.items (room_code, created_at);

alter table public.items enable row level security;
revoke all on table public.items from anon;
revoke all on table public.items from authenticated;

-- Addition log for the rate limit (counting current items would let a
-- clear-and-re-add loop bypass it). Only the functions below touch it.
create table if not exists public.add_log (
  room_code text not null,
  created_at timestamptz not null default now()
);
create index if not exists add_log_room_time_idx
  on public.add_log (room_code, created_at);
alter table public.add_log enable row level security;
revoke all on table public.add_log from anon;
revoke all on table public.add_log from authenticated;

create or replace function public.list_items(p_room text)
returns setof public.items
language plpgsql
security definer
set search_path = public
as $$
begin
  -- Retention: drop this room's items older than 30 days when it is opened.
  delete from public.items
   where room_code = p_room
     and created_at < now() - interval '30 days';
  return query
    select * from public.items
     where room_code = p_room
     order by created_at;
end;
$$;

create or replace function public.add_item(
  p_room text, p_name text, p_price_excl integer,
  p_tax_rate integer, p_qty integer)
returns public.items
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row public.items;
begin
  if p_room is null or length(p_room) = 0 or length(p_room) > 64 then
    raise exception 'invalid room';
  end if;
  -- Serialise additions so the caps below cannot be raced past.
  -- Traffic is tiny, so one global lock is fine.
  perform pg_advisory_xact_lock(727272);
  -- Retention across all rooms, so abandoned rooms free their slot.
  delete from public.items where created_at < now() - interval '30 days';
  -- Room cap: at most 256 rooms with items. When full, the
  -- longest-unused room is emptied to make way for the new one.
  if not exists (select 1 from public.items where room_code = p_room)
     and (select count(distinct room_code) from public.items) >= 256 then
    delete from public.items
     where room_code = (
       select room_code from public.items
        group by room_code
        order by max(created_at) asc
        limit 1);
  end if;
  -- Item cap: at most 64 items per room.
  if (select count(*) from public.items where room_code = p_room) >= 64 then
    raise exception 'item limit reached';
  end if;
  -- Rate limit: at most 30 additions per room per minute.
  delete from public.add_log where created_at < now() - interval '1 hour';
  if (select count(*) from public.add_log
       where room_code = p_room
         and created_at > now() - interval '60 seconds') >= 30 then
    raise exception 'too many additions';
  end if;
  insert into public.add_log (room_code) values (p_room);
  insert into public.items (room_code, name, price_excl, tax_rate, qty)
  values (p_room, left(coalesce(p_name, ''), 12), p_price_excl, p_tax_rate,
          greatest(1, coalesce(p_qty, 1)))
  returning * into v_row;
  return v_row;
end;
$$;

create or replace function public.set_qty(p_room text, p_id uuid, p_qty integer)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.items
     set qty = greatest(1, p_qty)
   where id = p_id and room_code = p_room;
end;
$$;

create or replace function public.delete_item(p_room text, p_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  delete from public.items where id = p_id and room_code = p_room;
end;
$$;

create or replace function public.clear_room(p_room text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  delete from public.items where room_code = p_room;
end;
$$;

revoke all on function public.list_items(text) from public;
revoke all on function public.add_item(text, text, integer, integer, integer) from public;
revoke all on function public.set_qty(text, uuid, integer) from public;
revoke all on function public.delete_item(text, uuid) from public;
revoke all on function public.clear_room(text) from public;

grant execute on function public.list_items(text) to anon;
grant execute on function public.add_item(text, text, integer, integer, integer) to anon;
grant execute on function public.set_qty(text, uuid, integer) to anon;
grant execute on function public.delete_item(text, uuid) to anon;
grant execute on function public.clear_room(text) to anon;

-- Room count only (no contents), for the owner's occupancy check.
create or replace function public.room_count()
returns integer
language sql
security definer
set search_path = public
as $$
  select count(distinct room_code)::integer from public.items;
$$;

revoke all on function public.room_count() from public;
grant execute on function public.room_count() to anon;
