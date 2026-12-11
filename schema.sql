-- Shared shopping list for Nishitetsu Store Gotcha!mall coupon hurdle
-- Run in Supabase SQL Editor for project: nishitetsu-shopping
-- Access model: anon key + room_code acts as the shared family code.
-- Anyone who knows a room_code can read/write that room's items.
-- This is a shopping list only (no personal data) - accepted trade-off.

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

drop policy if exists "anon room access" on public.items;
create policy "anon room access" on public.items
  for all
  to anon
  using (true)
  with check (true);

-- Realtime: add items to the realtime publication
alter publication supabase_realtime add table public.items;
