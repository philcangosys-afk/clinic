-- ============================================================================
-- 0249_business_day_history_doctor.sql — اليوميات السابقة بحسب الطبيب
-- ============================================================================
-- طلب المالك (01/11/2026): «أضف فلترًا لأعرض دخل وفواتير أيّ طبيب حسب المدّة،
-- سواء على مستوى اليومية الواحدة أو مجمل اليوميات بالتاريخ».
--
-- `app_business_day_history` تقبل الآن الطبيب (`p_doctor_id`) مع المستخدم
-- (0236) أو وحده: كلّ يوميةٍ في المدّة فيها فاتورةٌ لذلك الطبيب، وأرقامها
-- لفواتيره هو وحده — عددها، صافيها، المحصَّل عليها في اليومية نفسها (القبض
-- ناقص الاسترداد)، والباقي منها — ومن أصدرها. ومع المستخدم معًا: فواتير ذلك
-- المستخدم لذلك الطبيب.
--
-- بلا طبيبٍ ولا مستخدم: كما في 0246 تمامًا. الصلاحية كما هي
-- (`billing.day_history`). تُستبدل الدالّة بتوقيعٍ جديد (معامل خامس اختياريّ)
-- ويُحذف القديم كي لا يلتبس الاستدعاء على PostgREST. آمنة للتكرار.
-- ============================================================================

begin;
set local lock_timeout = '8s';

drop function if exists public.app_business_day_history(uuid, date, date, uuid);

create or replace function public.app_business_day_history(
  p_organization_id uuid,
  p_from            date default null,
  p_to              date default null,
  p_user_id         uuid default null,
  p_doctor_id       uuid default null
)
returns table (
  business_day_id      uuid,
  day_number           bigint,
  business_date        date,
  opened_at            timestamptz,
  closed_at            timestamptz,
  is_open              boolean,
  auto_closed          boolean,
  opened_by_name       text,
  closed_by_name       text,
  issuers              text,
  invoices_count       bigint,
  net_amount           numeric,
  net_collected_amount numeric,
  outstanding_amount   numeric
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
begin
  if not app_has_permission(p_organization_id, 'billing.day_history') then
    raise exception 'صلاحيتك لا تسمح بعرض اليوميات السابقة (billing.day_history)';
  end if;
  if p_from is not null and p_to is not null and p_to < p_from then
    raise exception 'تاريخ «إلى» قبل تاريخ «من»';
  end if;

  -- بلا مستخدمٍ ولا طبيب: اليومية كاملة (0191/0246)
  if p_user_id is null and p_doctor_id is null then
    return query
    select s.business_day_id,
           s.day_number::bigint,
           s.business_date,
           s.opened_at,
           s.closed_at,
           s.is_open,
           coalesce(s.auto_closed, false),
           case when d.opened_by is null then null else app_member_user_name(d.organization_id, d.opened_by) end,
           case when d.closed_by is null then null else app_member_user_name(d.organization_id, d.closed_by) end,
           (select string_agg(n, '، ' order by n)
              from (select distinct app_member_user_name(d.organization_id, i.created_by) as n
                      from sales_invoices i
                     where i.business_day_id = d.id
                       and i.created_by is not null) x
             where n is not null),
           s.invoices_count::bigint,
           s.net_amount::numeric,
           s.net_collected_amount::numeric,
           s.outstanding_amount::numeric
      from v_business_day_summary s
      join business_days d on d.id = s.business_day_id
     where d.organization_id = p_organization_id
       and (p_from is null or d.business_date >= p_from)
       and (p_to   is null or d.business_date <= p_to)
     order by d.business_date desc, d.day_number desc
     limit 500;
    return;
  end if;

  -- بمستخدمٍ و/أو طبيب: أرقام الفواتير المطابقة وحدها
  return query
  select d.id,
         d.day_number::bigint,
         d.business_date,
         d.opened_at,
         d.closed_at,
         (d.closed_at is null),
         coalesce(d.auto_closed, false),
         case when d.opened_by is null then null else app_member_user_name(d.organization_id, d.opened_by) end,
         case when d.closed_by is null then null else app_member_user_name(d.organization_id, d.closed_by) end,
         (select string_agg(n, '، ' order by n)
            from (select distinct app_member_user_name(d.organization_id, i.created_by) as n
                    from sales_invoices i
                   where i.business_day_id = d.id
                     and i.created_by is not null
                     and (p_user_id   is null or i.created_by = p_user_id)
                     and (p_doctor_id is null or i.doctor_id  = p_doctor_id)) x
           where n is not null),
         coalesce(inv.cnt, 0)::bigint,
         coalesce(inv.net, 0)::numeric,
         coalesce(vch.collected, 0)::numeric,
         coalesce(inv.remaining, 0)::numeric
    from business_days d
    left join lateral (
      select count(*) as cnt, sum(i.net_amount) as net,
             sum(case when i.invoice_type = 'return' then 0
                      else greatest(coalesce(i.remaining_amount, 0), 0) end) as remaining
        from sales_invoices i
       where i.business_day_id = d.id
         and (p_user_id   is null or i.created_by = p_user_id)
         and (p_doctor_id is null or i.doctor_id  = p_doctor_id)
         and i.status <> 'void'
         and not coalesce(i.is_temporary, false)
    ) inv on true
    left join lateral (
      select sum(case when v.voucher_type = 'receipt' then v.amount else -v.amount end) as collected
        from financial_vouchers v
        join sales_invoices i on i.id = v.related_sales_invoice_id
       where v.business_day_id = d.id
         and not coalesce(v.is_void, false)
         and (p_user_id   is null or i.created_by = p_user_id)
         and (p_doctor_id is null or i.doctor_id  = p_doctor_id)
         and i.status <> 'void'
         and not coalesce(i.is_temporary, false)
    ) vch on true
   where d.organization_id = p_organization_id
     and (p_from is null or d.business_date >= p_from)
     and (p_to   is null or d.business_date <= p_to)
     and (
           -- المستخدم وحده: يومياته التي فتحها أو أقفلها أيضًا (0236)
           (p_doctor_id is null and (d.opened_by = p_user_id or d.closed_by = p_user_id))
           or exists (select 1 from sales_invoices i
                       where i.business_day_id = d.id
                         and (p_user_id   is null or i.created_by = p_user_id)
                         and (p_doctor_id is null or i.doctor_id  = p_doctor_id))
         )
   order by d.business_date desc, d.day_number desc
   limit 500;
end $$;

revoke all on function public.app_business_day_history(uuid, date, date, uuid, uuid) from public, anon;
grant execute on function public.app_business_day_history(uuid, date, date, uuid, uuid) to authenticated;

comment on function public.app_business_day_history(uuid, date, date, uuid, uuid) is
  'اليوميات في مدّة، كاملةً أو لمستخدمٍ و/أو طبيب: عدد الفواتير والصافي والمحصَّل والباقي. 0249.';

commit;

notify pgrst, 'reload schema';

select 'اليوميات بحسب الطبيب' as "البند",
       case when to_regprocedure('public.app_business_day_history(uuid,date,date,uuid,uuid)') is not null
             and to_regprocedure('public.app_business_day_history(uuid,date,date,uuid)') is null
            then 'جاهزة' else 'تحقّق' end as "الحالة";
