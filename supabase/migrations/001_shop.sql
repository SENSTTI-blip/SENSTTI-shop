-- SENSTTI online shop. Run this entire script in Supabase SQL Editor.
create extension if not exists pgcrypto;

create table if not exists public.admin_users (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create or replace function public.is_shop_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.admin_users a where a.user_id = (select auth.uid()));
$$;
revoke all on function public.is_shop_admin() from public;
grant execute on function public.is_shop_admin() to anon, authenticated;

create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 80),
  description text not null default '',
  icon text not null default '💎',
  price bigint not null check (price >= 0),
  stock integer not null default 0 check (stock >= 0),
  category text not null default 'basic' check (category in ('basic','rare','special')),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  minecraft_name text not null check (minecraft_name ~ '^[A-Za-z0-9_]{3,16}$'),
  contact text not null default '',
  memo text not null default '',
  total bigint not null check (total >= 0),
  order_status text not null default 'pending_payment' check (order_status in ('pending_payment','paid','processing','completed','cancelled')),
  payment_status text not null default 'pending' check (payment_status in ('pending','paid')),
  payment_method text not null default 'game_money' check (payment_method = 'game_money'),
  game_transaction_id text unique,
  game_player_uuid text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete restrict,
  product_id uuid references public.products(id) on delete set null,
  product_name text not null,
  unit_price bigint not null check (unit_price >= 0),
  quantity integer not null check (quantity > 0),
  line_total bigint not null check (line_total >= 0)
);
create index if not exists orders_created_at_idx on public.orders(created_at desc);
create index if not exists orders_status_idx on public.orders(order_status);
create index if not exists order_items_order_id_idx on public.order_items(order_id);

alter table public.admin_users enable row level security;
alter table public.products enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
revoke all on public.admin_users, public.products, public.orders, public.order_items from anon, authenticated;
grant select on public.products to anon, authenticated;
grant select, insert, update on public.products to authenticated;
grant select on public.orders, public.order_items to authenticated;

drop policy if exists "public can read active products" on public.products;
create policy "public can read active products" on public.products for select to anon, authenticated
using (is_active = true or (select public.is_shop_admin()));
drop policy if exists "admins manage products" on public.products;
create policy "admins manage products" on public.products for all to authenticated
using ((select public.is_shop_admin())) with check ((select public.is_shop_admin()));
drop policy if exists "admins read orders" on public.orders;
create policy "admins read orders" on public.orders for select to authenticated using ((select public.is_shop_admin()));
drop policy if exists "admins read order items" on public.order_items;
create policy "admins read order items" on public.order_items for select to authenticated using ((select public.is_shop_admin()));

-- Public customers can create orders only through this function. It locks inventory rows,
-- computes prices on the server, reserves stock, and commits all order lines atomically.
create or replace function public.place_order(p_minecraft_name text,p_contact text,p_memo text,p_items jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_order_id uuid := gen_random_uuid(); v_item record; v_product public.products%rowtype;
  v_total bigint := 0; v_line bigint; v_count integer := 0;
begin
  if p_minecraft_name is null or p_minecraft_name !~ '^[A-Za-z0-9_]{3,16}$' then raise exception 'INVALID_MINECRAFT_NAME'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>30 then raise exception 'INVALID_ITEMS'; end if;
  for v_item in
    select x.product_id,sum(x.quantity)::integer as quantity
    from jsonb_to_recordset(p_items) as x(product_id uuid,quantity integer)
    group by x.product_id order by x.product_id
  loop
    if v_item.quantity is null or v_item.quantity<1 or v_item.quantity>20 then raise exception 'INVALID_QUANTITY'; end if;
    select * into v_product from public.products where id=v_item.product_id and is_active=true for update;
    if not found then raise exception 'PRODUCT_NOT_AVAILABLE'; end if;
    if v_product.stock<v_item.quantity then raise exception 'INSUFFICIENT_STOCK'; end if;
    v_line:=v_product.price*v_item.quantity;
    if v_line>9000000000000000 then raise exception 'ORDER_TOO_LARGE'; end if;
    v_total:=v_total+v_line; v_count:=v_count+1;
  end loop;
  if v_count=0 then raise exception 'INVALID_ITEMS'; end if;
  insert into public.orders(id,minecraft_name,contact,memo,total)
  values(v_order_id,p_minecraft_name,coalesce(left(p_contact,100),''),coalesce(left(p_memo,500),''),v_total);
  for v_item in
    select x.product_id,sum(x.quantity)::integer as quantity
    from jsonb_to_recordset(p_items) as x(product_id uuid,quantity integer)
    group by x.product_id order by x.product_id
  loop
    select * into v_product from public.products where id=v_item.product_id for update;
    update public.products set stock=stock-v_item.quantity,updated_at=now() where id=v_item.product_id;
    insert into public.order_items(order_id,product_id,product_name,unit_price,quantity,line_total)
    values(v_order_id,v_product.id,v_product.name,v_product.price,v_item.quantity,v_product.price*v_item.quantity);
  end loop;
  return v_order_id;
end; $$;
revoke all on function public.place_order(text,text,text,jsonb) from public;
grant execute on function public.place_order(text,text,text,jsonb) to anon, authenticated;

create or replace function public.admin_set_order_status(p_order_id uuid,p_status text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_item record;
begin
  if not public.is_shop_admin() then raise exception 'NOT_AUTHORIZED'; end if;
  if p_status not in ('pending_payment','paid','processing','completed','cancelled') then raise exception 'INVALID_STATUS'; end if;
  select * into v_order from public.orders where id=p_order_id for update;
  if not found then raise exception 'ORDER_NOT_FOUND'; end if;
  if v_order.order_status='cancelled' and p_status<>'cancelled' then raise exception 'CANCELLED_ORDER_LOCKED'; end if;
  if p_status='completed' and v_order.payment_status<>'paid' then raise exception 'PAYMENT_NOT_CONFIRMED'; end if;
  if p_status='cancelled' and v_order.order_status<>'cancelled' and v_order.payment_status<>'paid' then
    for v_item in select product_id,quantity from public.order_items where order_id=p_order_id and product_id is not null loop
      update public.products set stock=stock+v_item.quantity,updated_at=now() where id=v_item.product_id;
    end loop;
  end if;
  update public.orders set order_status=p_status,
    payment_status=case when p_status in ('paid','processing','completed') then 'paid' when p_status='cancelled' then payment_status else 'pending' end,
    updated_at=now() where id=p_order_id;
end; $$;
revoke all on function public.admin_set_order_status(uuid,text) from public;
grant execute on function public.admin_set_order_status(uuid,text) to authenticated;

-- Only the trusted game-server callback (service_role) may call this after the economy plugin debits funds.
create or replace function public.confirm_game_payment(p_order_id uuid,p_transaction_id text,p_player_uuid text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype;
begin
  if p_transaction_id is null or length(p_transaction_id)<4 or length(p_transaction_id)>120 then raise exception 'INVALID_TRANSACTION_ID'; end if;
  select * into v_order from public.orders where id=p_order_id for update;
  if not found then raise exception 'ORDER_NOT_FOUND'; end if;
  if v_order.order_status<>'pending_payment' then raise exception 'ORDER_NOT_PAYABLE'; end if;
  update public.orders set order_status='paid',payment_status='paid',game_transaction_id=p_transaction_id,
    game_player_uuid=left(p_player_uuid,80),updated_at=now() where id=p_order_id;
end; $$;
revoke all on function public.confirm_game_payment(uuid,text,text) from public;
grant execute on function public.confirm_game_payment(uuid,text,text) to service_role;

insert into public.products(name,description,icon,price,stock,category,is_active)
select v.name,v.description,v.icon,v.price,v.stock,v.category,true
from (values
 ('각인석 조각','각인의 기초가 되는 신비로운 조각.','🔹',1000,50,'basic'),
 ('빛나는 각인석','은은한 빛을 머금은 각인석.','💠',2500,30,'basic'),
 ('마력 각인석','마력이 깃든 희귀한 각인석.','🔮',5000,15,'rare'),
 ('고대 각인석','오래된 힘이 잠들어 있는 각인석.','🪬',9000,8,'rare'),
 ('SENSTTI 스페셜','상점의 특별 컬렉션 아이템.','💎',15000,5,'special')
) as v(name,description,icon,price,stock,category)
where not exists(select 1 from public.products);

-- Enable Realtime for admin order updates if the publication exists and the table is not already included.
do $$ begin
  if exists (select 1 from pg_publication where pubname='supabase_realtime')
     and not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='orders') then
    alter publication supabase_realtime add table public.orders;
  end if;
end $$;
