begin;

alter table public.store_admins
    add column role text not null default 'staff'
    check (role in ('owner', 'staff'));

create or replace function public.is_store_owner()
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
          and role = 'owner'
    );
$$;

revoke all on function public.is_store_owner() from public, anon;
grant execute on function public.is_store_owner() to authenticated;

drop policy if exists "Admins can remove products" on public.products;
create policy "Owners can remove products"
on public.products for delete
to authenticated
using ((select public.is_store_owner()));

revoke insert (is_active) on public.products from authenticated;
revoke update (is_active) on public.products from authenticated;

create or replace function public.set_product_active(
    p_product_id uuid,
    p_is_active boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not (select public.is_store_owner()) then
        raise exception 'Only store owners can archive or activate products';
    end if;

    update public.products
    set is_active = p_is_active
    where id = p_product_id;

    if not found then
        raise exception 'Product not found';
    end if;
end;
$$;

revoke all on function public.set_product_active(uuid, boolean) from public, anon, authenticated;
grant execute on function public.set_product_active(uuid, boolean) to authenticated;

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
    if not (select public.is_store_admin()) then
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

revoke all on function public.cancel_order(uuid) from public, anon, authenticated;
grant execute on function public.cancel_order(uuid) to service_role, authenticated;

commit;
