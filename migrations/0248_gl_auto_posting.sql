-- ============================================================================
-- 0248_gl_auto_posting.sql — ترحيل آليّ صحيح للمبيعات والمشتريات والسندات
-- ============================================================================
-- سؤال المالك (01/11/2026): «لماذا لا تُرحَّل المشتريات والمصروفات إلى قيود
-- اليومية والدفتر والميزانية تلقائيًّا؟» ثمّ: «عدّله واعمل الرجعيّ».
--
-- ما كان (0027):
--   • القيد الآليّ يُنشأ «مسوّدة» لحظة الإدراج — والدفتر والميزان والقوائم
--     تقرأ المرحَّل وحده (v_gl_lines) — فلا يظهر شيء ما لم يُرحَّل يدويًّا.
--   • فاتورة الشراء والمبيعات تُدرَج بصافٍ صفر ثمّ تُكتب مجاميعها ⇒ يُتجاهل
--     القيد أصلًا. والإلغاء والتعديل لا يعكسان شيئًا.
--   • سداد المورد يُقيَّد «مصروفًا متنوّعًا» (فيتضاعف مع الفاتورة)، والدفع من
--     البنك يُخصم من النقدية، والرواتب والمكافآت في المتنوّعة، والضريبة لا
--     تُفصل، والقبض لا يُقيَّد.
--
-- الآن — مستندٌ واحد ⇐ قيدٌ واحد مرحَّل يطابق حالته الحاليّة دائمًا:
--   `app_gl_sync(نوع، معرّف)` تحسب القيد المطلوب للمستند كما هو الآن، وتقارنه
--   بما رُحِّل له؛ إن اختلف عكست المرحَّل (قيد مضادّ مرحَّل) ورحّلت الصحيح.
--   تُستدعى بمحفّزٍ مؤجَّل إلى نهاية المعاملة (فيرى المستند بمجاميعه النهائية)
--   عند الإدراج وعند تغيّر ما يمسّ القيد. وخطؤها لا يُفشل حفظ الفاتورة أو
--   السند أبدًا — يُسجَّل في سجلّ التدقيق «تعذّر الترحيل الآلي».
--
-- خريطة الحسابات:
--   فاتورة مبيعات صادرة   : مدين 1200 الصافي / دائن 4100 قبل الضريبة + 2200 الضريبة
--   إشعار دائن (مرتجع)    : العكس
--   سند قبض              : مدين حساب طريقة الدفع / دائن 1200 (المورد ⇐ 2100)
--   استرداد للمريض        : مدين 1200 / دائن حساب طريقة الدفع
--   فاتورة مشتريات         : مدين 1300 + 1410 (ضريبة مدخلات برقم ضريبيّ) / دائن 2100
--   سداد مورد             : مدين 2100 / دائن حساب طريقة الدفع
--   مصروف                 : مدين 5100 (راتب/مكافأة/حافز/بدل…) أو 5200 (إيجار) أو
--                           5300 + 1410 الضريبة / دائن حساب طريقة الدفع
--   سند راتب              : مدين 5100 / دائن حساب طريقة الدفع
--   إيداع بنكيّ / سحب      : بين 1110 و1120
--   حساب طريقة الدفع: نقد (يدخل الدرج) أو بلا طريقة ⇐ 1110 الصندوق؛ تأمين ⇐ 1210؛
--   تقسيط (تمارا/تابي) ⇐ 1250؛ آجل ⇐ 1200؛ غيرها (مدى، فيزا، تحويل، شيك، بنك) ⇐ 1120.
--
-- الرجعيّ: كلّ مستندٍ قائم يُرحَّل الآن (مسوّدات 0027 الآلية تُحذف — المسوّدة
-- تُحذف، والمرحَّل لا يُمسّ إلّا بقيدٍ مضادّ). الفترة المقفلة: يُرحَّل في أوّل
-- فترةٍ مفتوحة بعدها.
--
-- لا يمسّ فواتير المبيعات ولا ZATCA ولا الرواتب (مسيرات الرواتب تبقى كما هي).
-- آمنة للتكرار.
-- ============================================================================

begin;
set local lock_timeout = '8s';

-- ── ١) الحسابات اللازمة لكلّ منشأة لها مستندات ─────────────────────────────
do $$
declare
  r   record;
  a   record;
  v_n int := 0;
begin
  for r in
    select o.id from organizations o
     where exists (select 1 from sales_invoices x where x.organization_id = o.id)
        or exists (select 1 from financial_vouchers x where x.organization_id = o.id)
        or exists (select 1 from purchase_invoices x where x.organization_id = o.id)
  loop
    for a in select * from (values
      ('1000', 'الأصول',                           'asset',     null),
      ('1100', 'النقدية والبنوك',                   'asset',     '1000'),
      ('1110', 'الصندوق (النقدية)',                 'asset',     '1100'),
      ('1120', 'البنوك والشبكة',                    'asset',     '1100'),
      ('1200', 'الذمم المدينة (المرضى)',            'asset',     '1000'),
      ('1210', 'ذمم شركات التأمين',                 'asset',     '1200'),
      ('1250', 'ذمم شركات التقسيط (تمارا/تابي)',    'asset',     '1200'),
      ('1300', 'المخزون',                           'asset',     '1000'),
      ('1410', 'ضريبة القيمة المضافة — مدخلات',     'asset',     '1000'),
      ('2000', 'الخصوم',                            'liability', null),
      ('2100', 'الذمم الدائنة (الموردون)',          'liability', '2000'),
      ('2200', 'ضريبة القيمة المضافة المستحقة',     'liability', '2000'),
      ('4000', 'الإيرادات',                         'revenue',   null),
      ('4100', 'إيرادات الخدمات الطبية',            'revenue',   '4000'),
      ('5000', 'المصروفات',                         'expense',   null),
      ('5100', 'الرواتب والأجور',                   'expense',   '5000'),
      ('5200', 'مصروفات إيجار',                     'expense',   '5000'),
      ('5300', 'مصروفات تشغيلية متنوعة',            'expense',   '5000')
    ) as t(code, name_ar, kind, parent)
    loop
      if not exists (select 1 from chart_of_accounts
                      where organization_id = r.id and code = a.code) then
        insert into chart_of_accounts (organization_id, code, name_ar, account_type, parent_account_id)
        values (r.id, a.code, a.name_ar, a.kind,
                (select p.id from chart_of_accounts p
                  where p.organization_id = r.id and p.code = a.parent));
        v_n := v_n + 1;
      end if;
    end loop;
  end loop;
  raise notice '0248: حسابات أُضيفت إلى الدليل: %', v_n;
end $$;

-- ── ٢) أدوات ────────────────────────────────────────────────────────────────
create or replace function public.app_gl_account(p_org uuid, p_code text)
returns uuid
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select id from chart_of_accounts where organization_id = p_org and code = p_code limit 1;
$$;

-- حساب طريقة الدفع (انظر الرأس)
create or replace function public.app_gl_method_code(p_method uuid)
returns text
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v record;
begin
  if p_method is null then return '1110'; end if;
  select code, coalesce(extra, '{}'::jsonb) as extra, coalesce(name_ar, '') as name_ar
    into v from lookup_values where id = p_method;
  if not found then return '1110'; end if;
  if coalesce((v.extra->>'affects_drawer')::boolean, false) or v.code = 'cash' then return '1110'; end if;
  if v.code = 'insurance' then return '1210'; end if;
  if coalesce((v.extra->>'is_installment')::boolean, false) or v.code = 'bnpl'
     or v.name_ar ~ 'تمارا|تابي|تقسيط' then return '1250'; end if;
  if v.code = 'credit_account' then return '1200'; end if;
  return '1120';
end $$;

-- القيد المطلوب لمستندٍ كما هو الآن: المنشأة، الفرع، التاريخ، البيان، والبنود
-- (مصفوفة {code, dr, cr}). مصفوفةٌ فارغة = لا قيد (مسوّدة، ملغى، مؤقّت…).
create or replace function public.app_gl_desired(
  p_ref_type text,
  p_ref_id   uuid,
  out org        uuid,
  out branch     uuid,
  out entry_date date,
  out descr      text,
  out lines      jsonb
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  si   record;
  pi   record;
  v    record;
  j    jsonb;
  pay  text;
  net  numeric;
  vat  numeric;
  cat  text;
  exp  text;
  no   text;
begin
  lines := '[]'::jsonb;

  if p_ref_type = 'sales_invoice' then
    select * into si from sales_invoices where id = p_ref_id;
    if not found then return; end if;
    j := to_jsonb(si);
    org := si.organization_id;
    branch := si.branch_id;
    entry_date := (coalesce(si.issued_at, si.created_at) at time zone 'Asia/Riyadh')::date;
    no := coalesce(nullif(concat(j->>'document_prefix', j->>'document_number'), ''), j->>'invoice_number', '');
    if si.issued_at is null
       or coalesce(si.status, '') in ('draft', 'void')
       or coalesce((j->>'is_temporary')::boolean, false) then
      descr := 'فاتورة مبيعات ' || no;
      return;
    end if;
    net := abs(coalesce(si.net_amount, 0));
    vat := abs(coalesce(si.vat_amount, 0));
    if coalesce(j->>'document_type', '') = 'credit_note' or coalesce(j->>'invoice_type', '') = 'return' then
      descr := 'إشعار دائن ' || no;
      lines := jsonb_build_array(
        jsonb_build_object('code', '4100', 'dr', net - vat, 'cr', 0),
        jsonb_build_object('code', '2200', 'dr', vat, 'cr', 0),
        jsonb_build_object('code', '1200', 'dr', 0, 'cr', net));
    else
      descr := case when coalesce(j->>'document_type', '') = 'debit_note' then 'إشعار مدين ' else 'فاتورة مبيعات ' end || no;
      lines := jsonb_build_array(
        jsonb_build_object('code', '1200', 'dr', net, 'cr', 0),
        jsonb_build_object('code', '4100', 'dr', 0, 'cr', net - vat),
        jsonb_build_object('code', '2200', 'dr', 0, 'cr', vat));
    end if;
    return;
  end if;

  if p_ref_type = 'purchase_invoice' then
    select p.*, d.name_ar as supplier_name into pi
      from purchase_invoices p left join distributors d on d.id = p.distributor_id
     where p.id = p_ref_id;
    if not found then return; end if;
    org := pi.organization_id;
    branch := pi.branch_id;
    entry_date := pi.invoice_date;
    descr := format('فاتورة مشتريات %s — %s', coalesce(pi.invoice_number, ''), coalesce(pi.supplier_name, ''));
    if coalesce(pi.status, 'unpaid') = 'cancelled' then return; end if;
    net := coalesce(pi.net_amount, 0);
    vat := coalesce(pi.vat_amount, 0);
    -- ضريبةٌ بلا رقمٍ ضريبيّ للمورد لا تُخصم: تدخل تكلفة المخزون
    if coalesce(btrim(pi.supplier_tax_number), '') = '' then vat := 0; end if;
    lines := jsonb_build_array(
      jsonb_build_object('code', '1300', 'dr', net - vat, 'cr', 0),
      jsonb_build_object('code', '1410', 'dr', vat, 'cr', 0),
      jsonb_build_object('code', '2100', 'dr', 0, 'cr', net));
    return;
  end if;

  if p_ref_type = 'financial_voucher' then
    select * into v from financial_vouchers where id = p_ref_id;
    if not found then return; end if;
    j := to_jsonb(v);
    org := v.organization_id;
    branch := (j->>'branch_id')::uuid;
    entry_date := v.voucher_date;
    net := abs(coalesce(v.amount, 0));
    pay := app_gl_method_code(v.payment_method_value_id);
    select coalesce(lv.name_ar, '') into cat from lookup_values lv where lv.id = v.expense_category_value_id;
    cat := coalesce(cat, '');
    descr := format('%s #%s%s',
      case v.voucher_type when 'receipt' then 'سند قبض' when 'salary' then 'سند راتب'
                          when 'bank_deposit' then 'إيداع بنكي' when 'bank_withdrawal' then 'سحب بنكي'
                          when 'bank_transfer' then 'تحويل بنكي' else 'سند صرف' end,
      v.voucher_number,
      case when coalesce(v.payee_name, '') <> '' then ' — ' || v.payee_name
           when coalesce(v.description, '') <> '' then ' — ' || left(v.description, 80) else '' end);
    if coalesce((j->>'is_void')::boolean, false) or net = 0 then return; end if;

    if v.voucher_type = 'receipt' then
      lines := jsonb_build_array(
        jsonb_build_object('code', pay, 'dr', net, 'cr', 0),
        jsonb_build_object('code',
          case when v.distributor_id is not null and v.patient_id is null
                    and v.related_sales_invoice_id is null then '2100' else '1200' end,
          'dr', 0, 'cr', net));

    elsif v.voucher_type = 'expense' then
      if v.related_sales_invoice_id is not null or (j->>'refund_of_voucher_id') is not null then
        -- استرداد للمريض
        lines := jsonb_build_array(
          jsonb_build_object('code', '1200', 'dr', net, 'cr', 0),
          jsonb_build_object('code', pay, 'dr', 0, 'cr', net));
      elsif (j->>'related_purchase_invoice_id') is not null
            or (v.distributor_id is not null and v.expense_category_value_id is null
                and (j->>'dental_lab_order_id') is null) then
        -- سداد مورد: ينقص ذمّته، لا مصروف جديد
        lines := jsonb_build_array(
          jsonb_build_object('code', '2100', 'dr', net, 'cr', 0),
          jsonb_build_object('code', pay, 'dr', 0, 'cr', net));
      else
        exp := case
          when cat ~ 'راتب|رواتب|مكاف[أاآ]|حافز|حوافز|أجر|اجور|أجور|بدل|عمولة|سلف' then '5100'
          when cat ~ 'إيجار|ايجار' then '5200'
          else '5300' end;
        vat := case when coalesce(v.vat_amount, 0) > 0 and coalesce(btrim(v.supplier_tax_number), '') <> ''
                    then least(v.vat_amount, net) else 0 end;
        lines := jsonb_build_array(
          jsonb_build_object('code', exp, 'dr', net - vat, 'cr', 0),
          jsonb_build_object('code', '1410', 'dr', vat, 'cr', 0),
          jsonb_build_object('code', pay, 'dr', 0, 'cr', net));
      end if;

    elsif v.voucher_type = 'salary' then
      lines := jsonb_build_array(
        jsonb_build_object('code', '5100', 'dr', net, 'cr', 0),
        jsonb_build_object('code', pay, 'dr', 0, 'cr', net));

    elsif v.voucher_type = 'bank_deposit' then
      lines := jsonb_build_array(
        jsonb_build_object('code', '1120', 'dr', net, 'cr', 0),
        jsonb_build_object('code', '1110', 'dr', 0, 'cr', net));

    elsif v.voucher_type = 'bank_withdrawal' then
      lines := jsonb_build_array(
        jsonb_build_object('code', '1110', 'dr', net, 'cr', 0),
        jsonb_build_object('code', '1120', 'dr', 0, 'cr', net));
    end if;
    -- bank_transfer: من بنكٍ إلى بنك داخل 1120 — لا أثر على الحسابات
    return;
  end if;

  raise exception 'نوع مستند غير معروف للترحيل: %', p_ref_type;
end $$;

-- قيدٌ مرحَّل من بنودٍ جاهزة — في أوّل فترةٍ مفتوحة إن كانت فترته مقفلة
create or replace function public.app_gl_post_lines(
  p_org        uuid,
  p_branch     uuid,
  p_date       date,
  p_descr      text,
  p_ref_type   text,
  p_ref_id     uuid,
  p_reversal_of uuid,
  p_lines      jsonb   -- [{account_id, dr, cr}]
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_id   uuid;
  v_date date := p_date;
  v_p    fiscal_periods%rowtype;
  v_l    jsonb;
  v_n    int := 0;
begin
  select * into v_p from app_period_for_date(p_org, v_date);
  if v_p.id is not null and v_p.status in ('closed', 'locked') then
    select p.start_date into v_date
      from fiscal_periods p
     where p.organization_id = p_org and p.status = 'open' and p.start_date > v_p.end_date
     order by p.start_date limit 1;
    if v_date is null then
      raise exception 'فترة % مقفلة ولا فترة مفتوحة بعدها للترحيل', p_date;
    end if;
  end if;

  insert into journal_entries (organization_id, branch_id, entry_date, description, status,
                               reference_type, reference_id, reversal_of_id, is_manual,
                               manual_reason, created_by)
  values (p_org, (select b.id from branches b where b.id = p_branch), v_date, p_descr, 'draft',
          p_ref_type, p_ref_id, p_reversal_of, false,
          case when p_reversal_of is not null then 'تغيّر المستند أو أُلغي — عكسٌ آليّ (0248)' end,
          auth.uid())
  returning id into v_id;

  for v_l in select * from jsonb_array_elements(p_lines) loop
    v_n := v_n + 1;
    insert into journal_entry_lines (journal_entry_id, organization_id, account_id, debit, credit,
                                     branch_id, line_number)
    values (v_id, p_org, (v_l->>'account_id')::uuid,
            round((v_l->>'dr')::numeric, 2), round((v_l->>'cr')::numeric, 2),
            (select b.id from branches b where b.id = p_branch), v_n);
  end loop;

  update journal_entries
     set status = 'posted', posted_at = now(), posted_by = auth.uid()
   where id = v_id;
  return v_id;
end $$;

-- المزامنة: قيد المستند المرحَّل = قيده المطلوب الآن
create or replace function public.app_gl_sync(p_ref_type text, p_ref_id uuid)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  d       record;
  v_want  jsonb;
  v_same  boolean;
  e       record;
  v_rev   uuid;
  v_new   uuid;
  v_miss  text;
begin
  perform pg_advisory_xact_lock(hashtextextended('gl-sync:' || p_ref_type || ':' || p_ref_id::text, 0));

  select * into d from app_gl_desired(p_ref_type, p_ref_id);
  if d.org is null then return 'missing'; end if;

  -- مسوّدات 0027 الآلية لهذا المستند تُحذف (المسوّدة لا أثر لها؛ المرحَّل لا يُمسّ)
  delete from journal_entry_lines l
   using journal_entries je
   where l.journal_entry_id = je.id
     and je.reference_type = p_ref_type and je.reference_id = p_ref_id
     and je.status = 'draft' and not coalesce(je.is_manual, false);
  delete from journal_entries
   where reference_type = p_ref_type and reference_id = p_ref_id
     and status = 'draft' and not coalesce(is_manual, false);

  -- البنود المطلوبة بمعرّفات الحسابات، مجمّعةً بالحساب (الأصفار تسقط)
  select string_agg(x.code, ', ') into v_miss
    from jsonb_to_recordset(d.lines) as x(code text, dr numeric, cr numeric)
   where app_gl_account(d.org, x.code) is null;
  if v_miss is not null then
    raise exception 'حسابات غير موجودة في دليل الحسابات: %', v_miss;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'account_id', acc,
           'dr', case when amt > 0 then amt else 0 end,
           'cr', case when amt < 0 then -amt else 0 end) order by ord), '[]'::jsonb)
    into v_want
    from (select app_gl_account(d.org, x.el->>'code') as acc,
                 round(sum(coalesce((x.el->>'dr')::numeric, 0) - coalesce((x.el->>'cr')::numeric, 0)), 2) as amt,
                 min(x.ord) as ord
            from jsonb_array_elements(d.lines) with ordinality as x(el, ord)
           group by 1) w
   where amt <> 0;

  -- المرحَّل حاليًّا لهذا المستند (أصلٌ وعكوسه) — إلّا أصلًا عكسه المحاسب يدويًّا خارجه
  with cur as (
    select l.account_id as acc, round(sum(l.debit - l.credit), 2) as amt
      from journal_entries je
      join journal_entry_lines l on l.journal_entry_id = je.id
     where je.reference_type = p_ref_type and je.reference_id = p_ref_id
       and je.status = 'posted'
       and not exists (select 1 from journal_entries r
                        where r.id = je.reversed_by_id
                          and (r.reference_type, r.reference_id) is distinct from (p_ref_type, p_ref_id))
     group by 1
    having round(sum(l.debit - l.credit), 2) <> 0
  ),
  want as (
    select (w->>'account_id')::uuid as acc,
           round((w->>'dr')::numeric - (w->>'cr')::numeric, 2) as amt
      from jsonb_array_elements(v_want) w
  )
  select not exists (
    select 1 from want full join cur using (acc)
     where coalesce(want.amt, 0) <> coalesce(cur.amt, 0))
    into v_same;

  if v_same then return 'unchanged'; end if;

  -- عكس كلّ أصلٍ مرحَّل لم يُعكس، بقيدٍ مضادّ مرحَّل في تاريخه
  for e in
    select je.* from journal_entries je
     where je.reference_type = p_ref_type and je.reference_id = p_ref_id
       and je.status = 'posted' and je.reversal_of_id is null and je.reversed_by_id is null
     order by je.created_at
  loop
    v_rev := app_gl_post_lines(
      e.organization_id, e.branch_id, e.entry_date,
      'عكس: ' || coalesce(e.description, ''), p_ref_type, p_ref_id, e.id,
      (select coalesce(jsonb_agg(jsonb_build_object('account_id', l.account_id,
                                                     'dr', l.credit, 'cr', l.debit)
                                 order by coalesce(l.line_number, 0)), '[]'::jsonb)
         from journal_entry_lines l where l.journal_entry_id = e.id));
    update journal_entries set reversed_by_id = v_rev where id = e.id;
  end loop;

  if jsonb_array_length(v_want) > 0 then
    v_new := app_gl_post_lines(d.org, d.branch, d.entry_date, d.descr,
                               p_ref_type, p_ref_id, null, v_want);
    return 'posted';
  end if;
  return 'reversed';
end $$;

revoke all on function public.app_gl_account(uuid, text) from public, anon, authenticated;
revoke all on function public.app_gl_method_code(uuid) from public, anon, authenticated;
revoke all on function public.app_gl_desired(text, uuid) from public, anon, authenticated;
revoke all on function public.app_gl_post_lines(uuid, uuid, date, text, text, uuid, uuid, jsonb) from public, anon, authenticated;
revoke all on function public.app_gl_sync(text, uuid) from public, anon, authenticated;

-- ── ٣) المحفّزات: مؤجَّلة إلى نهاية المعاملة، ولا تُفشل الحفظ أبدًا ────────
create or replace function public.app_gl_sync_trigger()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  begin
    perform app_gl_sync(tg_argv[0], new.id);
  exception when others then
    begin
      insert into audit_log (organization_id, user_id, module, action_type, entity_id, entity_title, details)
      values (new.organization_id, auth.uid(), 'accounting', 'update', new.id,
              'تعذّر الترحيل الآلي', format('%s: %s', tg_argv[0], sqlerrm));
    exception when others then
      null;
    end;
  end;
  return null;
end $$;

-- قيود 0027 المسوّدة عند الإدراج تنتهي
drop trigger if exists trg_post_sales_invoice_to_gl on public.sales_invoices;
drop trigger if exists trg_post_purchase_invoice_to_gl on public.purchase_invoices;
drop trigger if exists trg_post_voucher_to_gl on public.financial_vouchers;

drop trigger if exists trg_zz_gl_sync_ins on public.sales_invoices;
create constraint trigger trg_zz_gl_sync_ins
  after insert on public.sales_invoices
  deferrable initially deferred
  for each row execute function public.app_gl_sync_trigger('sales_invoice');
drop trigger if exists trg_zz_gl_sync_upd on public.sales_invoices;
create constraint trigger trg_zz_gl_sync_upd
  after update on public.sales_invoices
  deferrable initially deferred
  for each row
  when (old.status is distinct from new.status
        or old.net_amount is distinct from new.net_amount
        or old.vat_amount is distinct from new.vat_amount
        or old.issued_at is distinct from new.issued_at
        or old.is_temporary is distinct from new.is_temporary
        or old.branch_id is distinct from new.branch_id)
  execute function public.app_gl_sync_trigger('sales_invoice');

drop trigger if exists trg_zz_gl_sync_ins on public.purchase_invoices;
create constraint trigger trg_zz_gl_sync_ins
  after insert on public.purchase_invoices
  deferrable initially deferred
  for each row execute function public.app_gl_sync_trigger('purchase_invoice');
drop trigger if exists trg_zz_gl_sync_upd on public.purchase_invoices;
create constraint trigger trg_zz_gl_sync_upd
  after update on public.purchase_invoices
  deferrable initially deferred
  for each row
  when (old.status is distinct from new.status
        or old.net_amount is distinct from new.net_amount
        or old.vat_amount is distinct from new.vat_amount
        or old.invoice_date is distinct from new.invoice_date
        or old.supplier_tax_number is distinct from new.supplier_tax_number
        or old.distributor_id is distinct from new.distributor_id
        or old.invoice_number is distinct from new.invoice_number)
  execute function public.app_gl_sync_trigger('purchase_invoice');

drop trigger if exists trg_zz_gl_sync_ins on public.financial_vouchers;
create constraint trigger trg_zz_gl_sync_ins
  after insert on public.financial_vouchers
  deferrable initially deferred
  for each row execute function public.app_gl_sync_trigger('financial_voucher');
drop trigger if exists trg_zz_gl_sync_upd on public.financial_vouchers;
create constraint trigger trg_zz_gl_sync_upd
  after update on public.financial_vouchers
  deferrable initially deferred
  for each row
  when (old.is_void is distinct from new.is_void
        or old.amount is distinct from new.amount
        or old.voucher_type is distinct from new.voucher_type
        or old.voucher_date is distinct from new.voucher_date
        or old.payment_method_value_id is distinct from new.payment_method_value_id
        or old.cash_register_id is distinct from new.cash_register_id
        or old.distributor_id is distinct from new.distributor_id
        or old.expense_category_value_id is distinct from new.expense_category_value_id
        or old.vat_amount is distinct from new.vat_amount
        or old.supplier_tax_number is distinct from new.supplier_tax_number
        or old.related_purchase_invoice_id is distinct from new.related_purchase_invoice_id
        or old.related_sales_invoice_id is distinct from new.related_sales_invoice_id)
  execute function public.app_gl_sync_trigger('financial_voucher');

-- ── ٤) الرجعيّ: كلّ مستندٍ قائم ────────────────────────────────────────────
do $$
declare
  r     record;
  v_res text;
  v_ok  int := 0;
  v_un  int := 0;
  v_rv  int := 0;
  v_err int := 0;
  v_msg text;
begin
  for r in
    select 'sales_invoice' as t, id, created_at from sales_invoices
    union all select 'purchase_invoice', id, created_at from purchase_invoices
    union all select 'financial_voucher', id, created_at from financial_vouchers
    order by created_at
  loop
    begin
      v_res := app_gl_sync(r.t, r.id);
      if v_res = 'posted' then v_ok := v_ok + 1;
      elsif v_res = 'reversed' then v_rv := v_rv + 1;
      else v_un := v_un + 1; end if;
    exception when others then
      v_err := v_err + 1;
      v_msg := sqlerrm;
      insert into audit_log (organization_id, user_id, module, action_type, entity_id, entity_title, details)
      select x.organization_id, auth.uid(), 'accounting', 'update', r.id, 'تعذّر الترحيل الآلي',
             format('%s (الرجعيّ 0248): %s', r.t, v_msg)
        from (select organization_id from sales_invoices where id = r.id
              union all select organization_id from purchase_invoices where id = r.id
              union all select organization_id from financial_vouchers where id = r.id) x
       limit 1;
    end;
  end loop;
  raise notice '0248 ✓ الرجعيّ: رُحّل % مستندًا، وعُكس %، وبلا قيد/بلا تغيير %، وتعذّر %',
    v_ok, v_rv, v_un, v_err;
end $$;

commit;

notify pgrst, 'reload schema';

-- ── تحقّق ──────────────────────────────────────────────────────────────────
select 'قيود آلية مرحَّلة' as "البند", count(*)::text as "القيمة"
  from journal_entries
 where status = 'posted' and not coalesce(is_manual, false)
   and reference_type in ('sales_invoice', 'purchase_invoice', 'financial_voucher')
union all
select 'مجموع المدين = مجموع الدائن',
       case when sum(l.debit) = sum(l.credit) then 'نعم (' || sum(l.debit)::text || ')'
            else 'لا: ' || sum(l.debit)::text || ' / ' || sum(l.credit)::text end
  from journal_entry_lines l join journal_entries e on e.id = l.journal_entry_id
 where e.status = 'posted'
union all
select 'مسوّدات آلية متبقّية',
       count(*)::text
  from journal_entries
 where status = 'draft' and not coalesce(is_manual, false)
   and reference_type in ('sales_invoice', 'purchase_invoice', 'financial_voucher')
union all
select 'تعذّر ترحيله (سجلّ التدقيق)',
       count(*)::text
  from audit_log
 where entity_title = 'تعذّر الترحيل الآلي' and occurred_at > now() - interval '10 minutes';
