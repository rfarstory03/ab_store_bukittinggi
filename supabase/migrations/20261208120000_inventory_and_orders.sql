begin;

create table public.products (
    id uuid primary key default gen_random_uuid(),
    sku text unique,
    name text not null check (length(trim(name)) > 0),
    condition text not null check (condition in ('Baru', 'Second')),
    specs text not null default '',
    price bigint not null check (price >= 0),
    photo_path text,
    stock integer not null default 0 check (stock >= 0),
    is_active boolean not null default true,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create table public.store_admins (
    user_id uuid primary key references auth.users (id) on delete cascade,
    created_at timestamptz not null default now()
);

create table public.orders (
    id uuid primary key default gen_random_uuid(),
    channel text not null check (channel in ('whatsapp', 'online')),
    status text not null check (
        status in ('pending_confirmation', 'pending_payment', 'confirmed', 'paid', 'cancelled')
    ),
    customer_name text not null check (length(trim(customer_name)) > 0),
    phone text not null check (length(trim(phone)) > 0),
    total_amount bigint not null default 0 check (total_amount >= 0),
    payment_reference text unique,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create table public.order_items (
    order_id uuid not null references public.orders (id) on delete restrict,
    product_id uuid not null references public.products (id) on delete restrict,
    product_name text not null,
    unit_price bigint not null check (unit_price >= 0),
    quantity integer not null check (quantity > 0),
    primary key (order_id, product_id)
);

create table public.stock_movements (
    id bigint generated always as identity primary key,
    product_id uuid not null references public.products (id) on delete restrict,
    order_id uuid references public.orders (id) on delete restrict,
    quantity_delta integer not null check (quantity_delta <> 0),
    reason text not null check (
        reason in ('manual_adjustment', 'whatsapp_sale', 'online_reservation', 'reservation_cancelled')
    ),
    created_by uuid references auth.users (id) on delete set null,
    created_at timestamptz not null default now()
);

create index products_active_condition_idx on public.products (is_active, condition);
create index orders_status_created_at_idx on public.orders (status, created_at);
create index stock_movements_product_created_at_idx on public.stock_movements (product_id, created_at desc);

create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    new.updated_at = now();
    return new;
end;
$$;

create trigger products_set_updated_at
before update on public.products
for each row execute function public.set_updated_at();

create trigger orders_set_updated_at
before update on public.orders
for each row execute function public.set_updated_at();

create or replace function public.is_store_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.store_admins
        where user_id = (select auth.uid())
    );
$$;

revoke all on function public.is_store_admin() from public, anon;
grant execute on function public.is_store_admin() to authenticated;

alter table public.products enable row level security;
alter table public.store_admins enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.stock_movements enable row level security;

grant select on public.products to anon, authenticated;
grant insert (sku, name, condition, specs, price, photo_path, is_active)
    on public.products to authenticated;
grant update (sku, name, condition, specs, price, photo_path, is_active)
    on public.products to authenticated;
grant delete on public.products to authenticated;

grant select on public.store_admins to authenticated;
grant select on public.orders, public.order_items, public.stock_movements to authenticated;

create policy "Anyone can view active products"
on public.products for select
to anon, authenticated
using (is_active);

create policy "Admins can view all products"
on public.products for select
to authenticated
using ((select public.is_store_admin()));

create policy "Admins can add products"
on public.products for insert
to authenticated
with check ((select public.is_store_admin()));

create policy "Admins can edit products"
on public.products for update
to authenticated
using ((select public.is_store_admin()))
with check ((select public.is_store_admin()));

create policy "Admins can remove products"
on public.products for delete
to authenticated
using ((select public.is_store_admin()));

create policy "Admins can view their admin membership"
on public.store_admins for select
to authenticated
using (user_id = (select auth.uid()));

create policy "Admins can view orders"
on public.orders for select
to authenticated
using ((select public.is_store_admin()));

create policy "Admins can view order items"
on public.order_items for select
to authenticated
using ((select public.is_store_admin()));

create policy "Admins can view stock movements"
on public.stock_movements for select
to authenticated
using ((select public.is_store_admin()));

create or replace function public.place_order(
    p_channel text,
    p_customer_name text,
    p_phone text,
    p_items jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_order_id uuid;
    v_item record;
    v_product public.products%rowtype;
    v_total bigint := 0;
    v_status text;
begin
    if (select auth.role()) <> 'service_role' then
        raise exception 'Not authorized';
    end if;

    if p_channel is null or p_channel not in ('whatsapp', 'online') then
        raise exception 'Invalid order channel';
    end if;
    if p_customer_name is null or length(trim(p_customer_name)) = 0 then
        raise exception 'Customer name is required';
    end if;
    if p_phone is null or length(trim(p_phone)) = 0 then
        raise exception 'Customer phone is required';
    end if;
    if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
        raise exception 'At least one order item is required';
    end if;
    if exists (
        select 1
        from jsonb_to_recordset(p_items) as item(product_id uuid, quantity integer)
        where item.product_id is null
           or item.quantity is null
           or item.quantity <= 0
           or item.quantity > 99
    ) then
        raise exception 'Invalid order item';
    end if;

    v_status := case
        when p_channel = 'whatsapp' then 'pending_confirmation'
        else 'pending_payment'
    end;

    insert into public.orders (channel, status, customer_name, phone)
    values (p_channel, v_status, trim(p_customer_name), trim(p_phone))
    returning id into v_order_id;

    for v_item in
        select item.product_id, sum(item.quantity)::integer as quantity
        from jsonb_to_recordset(p_items) as item(product_id uuid, quantity integer)
        group by item.product_id
        order by item.product_id
    loop
        select *
        into v_product
        from public.products
        where id = v_item.product_id
          and is_active
        for update;

        if not found then
            raise exception 'Product is unavailable';
        end if;
        if v_product.stock < v_item.quantity then
            raise exception 'Insufficient stock for product %', v_product.name;
        end if;

        if p_channel = 'online' then
            update public.products
            set stock = stock - v_item.quantity
            where id = v_product.id;

            insert into public.stock_movements (
                product_id, order_id, quantity_delta, reason
            )
            values (
                v_product.id, v_order_id, -v_item.quantity, 'online_reservation'
            );
        end if;

        insert into public.order_items (
            order_id, product_id, product_name, unit_price, quantity
        )
        values (
            v_order_id, v_product.id, v_product.name, v_product.price, v_item.quantity
        );

        v_total := v_total + (v_product.price * v_item.quantity);
    end loop;

    update public.orders
    set total_amount = v_total
    where id = v_order_id;

    return v_order_id;
end;
$$;

create or replace function public.confirm_whatsapp_order(p_order_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_order public.orders%rowtype;
    v_item record;
begin
    if (select auth.role()) <> 'service_role' then
        raise exception 'Not authorized';
    end if;

    select *
    into v_order
    from public.orders
    where id = p_order_id
    for update;

    if not found or v_order.channel <> 'whatsapp' then
        raise exception 'Order cannot be confirmed';
    end if;
    if v_order.status = 'confirmed' then
        return;
    end if;
    if v_order.status <> 'pending_confirmation' then
        raise exception 'Order cannot be confirmed';
    end if;

    for v_item in
        select product_id, quantity
        from public.order_items
        where order_id = p_order_id
        order by product_id
    loop
        update public.products
        set stock = stock - v_item.quantity
        where id = v_item.product_id
          and is_active
          and stock >= v_item.quantity;

        if not found then
            raise exception 'Insufficient stock to confirm order';
        end if;

        insert into public.stock_movements (
            product_id, order_id, quantity_delta, reason
        )
        values (
            v_item.product_id, p_order_id, -v_item.quantity, 'whatsapp_sale'
        );
    end loop;

    update public.orders
    set status = 'confirmed'
    where id = p_order_id;
end;
$$;

create or replace function public.complete_online_payment(
    p_order_id uuid,
    p_payment_reference text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_order public.orders%rowtype;
begin
    if (select auth.role()) <> 'service_role' then
        raise exception 'Not authorized';
    end if;
    if p_payment_reference is null or length(trim(p_payment_reference)) = 0 then
        raise exception 'Payment reference is required';
    end if;

    select *
    into v_order
    from public.orders
    where id = p_order_id
    for update;

    if not found or v_order.channel <> 'online' then
        raise exception 'Order cannot be marked paid';
    end if;
    if v_order.status = 'paid' and v_order.payment_reference = trim(p_payment_reference) then
        return;
    end if;
    if v_order.status <> 'pending_payment' then
        raise exception 'Order cannot be marked paid';
    end if;

    update public.orders
    set status = 'paid',
        payment_reference = trim(p_payment_reference)
    where id = p_order_id;
end;
$$;

create or replace function public.cancel_order(p_order_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_order public.orders%rowtype;
    v_item record;
begin
    if (select auth.role()) <> 'service_role' then
        raise exception 'Not authorized';
    end if;

    select *
    into v_order
    from public.orders
    where id = p_order_id
    for update;

    if not found then
        raise exception 'Order cannot be cancelled';
    end if;
    if v_order.status = 'cancelled' then
        return;
    end if;
    if v_order.status not in ('pending_confirmation', 'pending_payment') then
        raise exception 'Order cannot be cancelled';
    end if;

    if v_order.channel = 'online' then
        for v_item in
            select product_id, quantity
            from public.order_items
            where order_id = p_order_id
            order by product_id
        loop
            update public.products
            set stock = stock + v_item.quantity
            where id = v_item.product_id;

            insert into public.stock_movements (
                product_id, order_id, quantity_delta, reason
            )
            values (
                v_item.product_id, p_order_id, v_item.quantity, 'reservation_cancelled'
            );
        end loop;
    end if;

    update public.orders
    set status = 'cancelled'
    where id = p_order_id;
end;
$$;

create or replace function public.adjust_product_stock(
    p_product_id uuid,
    p_new_stock integer
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_old_stock integer;
begin
    if not (select public.is_store_admin()) then
        raise exception 'Not authorized';
    end if;
    if p_new_stock < 0 then
        raise exception 'Stock cannot be negative';
    end if;
    select stock
    into v_old_stock
    from public.products
    where id = p_product_id
    for update;

    if not found then
        raise exception 'Product not found';
    end if;

    update public.products
    set stock = p_new_stock
    where id = p_product_id;

    if p_new_stock <> v_old_stock then
        insert into public.stock_movements (
            product_id, quantity_delta, reason, created_by
        )
        values (
            p_product_id, p_new_stock - v_old_stock, 'manual_adjustment', (select auth.uid())
        );
    end if;
end;
$$;

revoke all on function public.place_order(text, text, text, jsonb) from public, anon, authenticated;
revoke all on function public.confirm_whatsapp_order(uuid) from public, anon, authenticated;
revoke all on function public.complete_online_payment(uuid, text) from public, anon, authenticated;
revoke all on function public.cancel_order(uuid) from public, anon, authenticated;
revoke all on function public.adjust_product_stock(uuid, integer) from public, anon, authenticated;

grant execute on function public.place_order(text, text, text, jsonb) to service_role;
grant execute on function public.confirm_whatsapp_order(uuid) to service_role;
grant execute on function public.complete_online_payment(uuid, text) to service_role;
grant execute on function public.cancel_order(uuid) to service_role;
grant execute on function public.adjust_product_stock(uuid, integer) to authenticated;

commit;
