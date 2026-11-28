-- =====================================================================
-- ACH PARFUM — نظام بطاقة الولاء
-- شغّل هذا الملف من Supabase → SQL Editor بعد schema.sql (مرة واحدة، وإعادة تشغيله آمنة).
--
-- القواعد (كما في وثيقة النظام):
--   • لكل زبون مسجّل بطاقة نشطة واحدة بـ 10 خانات.
--   • عملية شراء بقيمة 150 أو أكثر = خانة واحدة فقط (مهما كان المبلغ).
--   • العمليات الأقل من 150 تُحفظ لكنها لا تُحتسب.
--   • عند اكتمال 10 خانات: المكافأة = مجموع المشتريات العشر ÷ 10، وتبدأ بطاقة جديدة.
--   • الزبون لا يرى المبالغ أبداً، ولا يستطيع الكتابة في أي جدول.
--   • سجل العمليات لا يُعدَّل ولا يُحذف.
--
-- لتغيير عدد الخانات أو الحد الأدنى: عدّل الدالتين loyalty_slots و loyalty_min_amount أدناه
-- وأعد تشغيل الملف (البطاقات الحالية تتبع القيم الجديدة).
-- =====================================================================

create or replace function public.loyalty_slots()
returns int language sql immutable as $$ select 10 $$;

create or replace function public.loyalty_min_amount()
returns numeric language sql immutable as $$ select 150::numeric $$;

-- ---------- الجداول ----------

create table if not exists public.loyalty_cards (
  id           bigint generated always as identity primary key,
  user_id      uuid not null references public.profiles(id) on delete restrict,
  filled       int  not null default 0 check (filled >= 0),
  status       text not null default 'active' check (status in ('active','completed')),
  created_at   timestamptz not null default now(),
  completed_at timestamptz
);

-- بطاقة نشطة واحدة فقط لكل زبون
create unique index if not exists uq_loyalty_active_card
  on public.loyalty_cards(user_id) where status = 'active';

create table if not exists public.loyalty_transactions (
  id          bigint generated always as identity primary key,
  card_id     bigint not null references public.loyalty_cards(id) on delete restrict,
  user_id     uuid   not null references public.profiles(id) on delete restrict,
  amount      numeric(12,2) not null check (amount > 0),
  counted     boolean not null,                 -- هل مُنحت بها خانة؟
  note        text not null default '',
  created_by  uuid,                             -- المدير الذي سجّلها
  created_at  timestamptz not null default now()
);

create table if not exists public.loyalty_rewards (
  id         bigint generated always as identity primary key,
  user_id    uuid   not null references public.profiles(id) on delete restrict,
  card_id    bigint not null unique references public.loyalty_cards(id) on delete restrict,
  value      numeric(12,2) not null check (value >= 0),
  status     text not null default 'available' check (status in ('pending','available','used')),
  created_at timestamptz not null default now(),
  used_at    timestamptz,
  used_mode  text check (used_mode in ('free','discount')),
  used_note  text not null default '',
  used_by    uuid
);

create index if not exists idx_loyalty_tx_user    on public.loyalty_transactions(user_id, created_at desc);
create index if not exists idx_loyalty_tx_card    on public.loyalty_transactions(card_id);
create index if not exists idx_loyalty_cards_user on public.loyalty_cards(user_id);
create index if not exists idx_loyalty_rw_user    on public.loyalty_rewards(user_id);
create index if not exists idx_loyalty_rw_status  on public.loyalty_rewards(status);

-- حماية سجل العمليات: ممنوع التعديل والحذف نهائياً
create or replace function public.loyalty_tx_immutable()
returns trigger language plpgsql as $$
begin
  raise exception 'سجل عمليات الشراء لا يُعدَّل ولا يُحذف';
end $$;

drop trigger if exists trg_loyalty_tx_immutable on public.loyalty_transactions;
create trigger trg_loyalty_tx_immutable
before update or delete on public.loyalty_transactions
for each row execute function public.loyalty_tx_immutable();

-- ---------- الأمان: لا كتابة من المتصفح إطلاقاً ----------

alter table public.loyalty_cards        enable row level security;
alter table public.loyalty_transactions enable row level security;
alter table public.loyalty_rewards      enable row level security;

revoke all on public.loyalty_cards        from anon, authenticated;
revoke all on public.loyalty_transactions from anon, authenticated;
revoke all on public.loyalty_rewards      from anon, authenticated;
-- المدير فقط يقرأ (والقراءة نفسها مقيّدة بسياسة is_admin). الكتابة عبر الدوال فقط.
grant select on public.loyalty_cards, public.loyalty_transactions, public.loyalty_rewards to authenticated;

drop policy if exists loyalty_cards_admin_read on public.loyalty_cards;
drop policy if exists loyalty_tx_admin_read    on public.loyalty_transactions;
drop policy if exists loyalty_rw_admin_read    on public.loyalty_rewards;
create policy loyalty_cards_admin_read on public.loyalty_cards        for select using (public.is_admin());
create policy loyalty_tx_admin_read    on public.loyalty_transactions for select using (public.is_admin());
create policy loyalty_rw_admin_read    on public.loyalty_rewards      for select using (public.is_admin());

-- ---------- دالة داخلية: بطاقة الزبون النشطة (تُنشأ عند الحاجة) ----------

create or replace function public.loyalty_ensure_card(p_user uuid)
returns public.loyalty_cards
language plpgsql security definer
set search_path = public
as $$
declare
  c public.loyalty_cards;
begin
  select * into c from public.loyalty_cards
   where user_id = p_user and status = 'active' for update;
  if not found then
    insert into public.loyalty_cards (user_id) values (p_user) on conflict do nothing;
    select * into c from public.loyalty_cards
     where user_id = p_user and status = 'active' for update;
  end if;
  return c;
end $$;

revoke all on function public.loyalty_ensure_card(uuid) from public, anon, authenticated;

-- ---------- المدير: تسجيل عملية شراء ----------

create or replace function public.admin_record_purchase(
  p_email  text,
  p_amount numeric,
  p_note   text default ''
) returns jsonb
language plpgsql security definer
set search_path = public
as $$
declare
  v_user      uuid;
  v_amount    numeric(12,2);
  c           public.loyalty_cards;
  v_counted   boolean;
  v_filled    int;
  v_total     numeric;
  v_reward    numeric(12,2);
  v_completed boolean := false;
begin
  if not public.is_admin() then
    raise exception 'غير مصرّح';
  end if;
  if p_amount is null or p_amount <= 0 or p_amount > 10000000 then
    raise exception 'مبلغ غير صالح';
  end if;
  v_amount := round(p_amount, 2);
  if v_amount <= 0 then
    raise exception 'مبلغ غير صالح';
  end if;

  select id into v_user from public.profiles
   where lower(btrim(email)) = lower(btrim(coalesce(p_email, '')))
   limit 1;
  if v_user is null then
    raise exception 'لا يوجد زبون مسجّل بهذا البريد الإلكتروني';
  end if;

  c := public.loyalty_ensure_card(v_user);          -- يقفل صف البطاقة حتى نهاية العملية
  v_counted := v_amount >= public.loyalty_min_amount();

  insert into public.loyalty_transactions (card_id, user_id, amount, counted, note, created_by)
  values (c.id, v_user, v_amount, v_counted, left(coalesce(p_note, ''), 300), auth.uid());

  v_filled := c.filled;
  if v_counted then
    v_filled := c.filled + 1;
    if v_filled >= public.loyalty_slots() then
      -- اكتملت البطاقة: المكافأة = مجموع المشتريات المحتسبة ÷ عدد الخانات
      select coalesce(sum(amount), 0) into v_total
        from public.loyalty_transactions where card_id = c.id and counted;
      v_reward := round(v_total / public.loyalty_slots(), 2);

      update public.loyalty_cards
         set filled = v_filled, status = 'completed', completed_at = now()
       where id = c.id;
      insert into public.loyalty_rewards (user_id, card_id, value, status)
      values (v_user, c.id, v_reward, 'available');
      insert into public.loyalty_cards (user_id) values (v_user);   -- بطاقة جديدة فارغة
      v_completed := true;
      v_filled := 0;
    else
      update public.loyalty_cards set filled = v_filled where id = c.id;
    end if;
  end if;

  return jsonb_build_object(
    'user_id', v_user,
    'counted', v_counted,
    'filled', v_filled,
    'slots', public.loyalty_slots(),
    'completed', v_completed,
    'reward_value', v_reward
  );
end $$;

revoke all on function public.admin_record_purchase(text, numeric, text) from public, anon;
grant execute on function public.admin_record_purchase(text, numeric, text) to authenticated;

-- ---------- المدير: تأكيد استعمال مكافأة (مرة واحدة فقط) ----------

create or replace function public.admin_redeem_reward(
  p_reward_id bigint,
  p_mode      text,
  p_note      text default ''
) returns void
language plpgsql security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    raise exception 'غير مصرّح';
  end if;
  if p_mode is null or p_mode not in ('free', 'discount') then
    raise exception 'اختر طريقة الاستعمال: عطر مجاني أو خصم';
  end if;

  -- الشرط status = 'available' داخل نفس الأمر يمنع الاستعمال مرتين حتى مع نقرتين متزامنتين
  update public.loyalty_rewards
     set status = 'used', used_at = now(), used_mode = p_mode,
         used_note = left(coalesce(p_note, ''), 300), used_by = auth.uid()
   where id = p_reward_id and status = 'available';

  if not found then
    raise exception 'هذه المكافأة غير متاحة (ربما استُعملت من قبل)';
  end if;
end $$;

revoke all on function public.admin_redeem_reward(bigint, text, text) from public, anon;
grant execute on function public.admin_redeem_reward(bigint, text, text) to authenticated;

-- ---------- الزبون: بطاقتي (بدون أي مبالغ مشتريات) ----------

create or replace function public.my_loyalty()
returns jsonb
language plpgsql security definer
set search_path = public
as $$
declare
  v_uid     uuid := auth.uid();
  c         public.loyalty_cards;
  v_done    int;
  v_rewards jsonb;
begin
  if v_uid is null then
    raise exception 'يجب تسجيل الدخول';
  end if;
  if not exists (select 1 from public.profiles where id = v_uid) then
    raise exception 'لا يوجد ملف شخصي لهذا الحساب';
  end if;

  c := public.loyalty_ensure_card(v_uid);

  select count(*) into v_done
    from public.loyalty_cards where user_id = v_uid and status = 'completed';

  select coalesce(jsonb_agg(jsonb_build_object(
           'id', r.id, 'value', r.value, 'status', r.status,
           'created_at', r.created_at, 'used_at', r.used_at, 'used_mode', r.used_mode
         ) order by r.created_at desc), '[]'::jsonb)
    into v_rewards
    from public.loyalty_rewards r where r.user_id = v_uid;

  return jsonb_build_object(
    'filled', c.filled,
    'slots', public.loyalty_slots(),
    'min_amount', public.loyalty_min_amount(),
    'completed_cards', v_done,
    'rewards', v_rewards
  );
end $$;

revoke all on function public.my_loyalty() from public, anon;
grant execute on function public.my_loyalty() to authenticated;
