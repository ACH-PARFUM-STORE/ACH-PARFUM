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
--   • سجل العمليات لا يُحذف: الخطأ يُصحَّح بـ «إلغاء العملية» (تُشطب وتبقى في السجل).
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
  status       text not null default 'active',
  created_at   timestamptz not null default now(),
  completed_at timestamptz
);
-- 'voided' = بطاقة فارغة أُلغيت عند التراجع عن خانة أخيرة (تبقى في السجل)
alter table public.loyalty_cards drop constraint if exists loyalty_cards_status_check;
alter table public.loyalty_cards add constraint loyalty_cards_status_check
  check (status in ('active','completed','voided'));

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
-- الإلغاء: العملية لا تُحذف، بل تُشطب مع السبب (voided_at غير فارغ = مُلغاة)
alter table public.loyalty_transactions add column if not exists voided_at  timestamptz;
alter table public.loyalty_transactions add column if not exists voided_by  uuid;
alter table public.loyalty_transactions add column if not exists void_reason text not null default '';

create table if not exists public.loyalty_rewards (
  id         bigint generated always as identity primary key,
  user_id    uuid   not null references public.profiles(id) on delete restrict,
  card_id    bigint not null references public.loyalty_cards(id) on delete restrict,
  value      numeric(12,2) not null check (value >= 0),
  status     text not null default 'available',
  created_at timestamptz not null default now(),
  used_at    timestamptz,
  used_mode  text check (used_mode in ('free','discount')),
  used_note  text not null default '',
  used_by    uuid
);

alter table public.loyalty_rewards drop constraint if exists loyalty_rewards_status_check;
alter table public.loyalty_rewards add constraint loyalty_rewards_status_check
  check (status in ('pending','available','used','cancelled'));
alter table public.loyalty_rewards drop constraint if exists loyalty_rewards_card_id_key;
-- مكافأة واحدة فعّالة لكل بطاقة (المُلغاة لا تُحتسب)
create unique index if not exists uq_loyalty_reward_card
  on public.loyalty_rewards(card_id) where status <> 'cancelled';

create index if not exists idx_loyalty_tx_user    on public.loyalty_transactions(user_id, created_at desc);
create index if not exists idx_loyalty_tx_card    on public.loyalty_transactions(card_id);
create index if not exists idx_loyalty_cards_user on public.loyalty_cards(user_id);
create index if not exists idx_loyalty_rw_user    on public.loyalty_rewards(user_id);
create index if not exists idx_loyalty_rw_status  on public.loyalty_rewards(status);

-- حماية سجل العمليات: ممنوع التعديل والحذف نهائياً
create or replace function public.loyalty_tx_immutable()
returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'سجل عمليات الشراء لا يُحذف';
  end if;
  if old.voided_at is not null then
    raise exception 'العملية المُلغاة لا تُعدَّل';
  end if;
  -- المسموح الوحيد: وسم العملية بأنها مُلغاة، دون تغيير أي حقل آخر
  if new.card_id    is distinct from old.card_id    or new.user_id    is distinct from old.user_id
     or new.amount  is distinct from old.amount     or new.counted    is distinct from old.counted
     or new.note    is distinct from old.note       or new.created_by is distinct from old.created_by
     or new.created_at is distinct from old.created_at or new.voided_at is null then
    raise exception 'سجل عمليات الشراء لا يُعدَّل؛ يمكن إلغاء العملية فقط';
  end if;
  return new;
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
        from public.loyalty_transactions
       where card_id = c.id and counted and voided_at is null;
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

-- ---------- المدير: إلغاء عملية شراء (حذف الخانة التي سُجّلت بالخطأ) ----------
-- • تُسحب الخانة، وتبقى العملية في السجل مشطوبة مع السبب والتاريخ.
-- • إن كانت العملية من بطاقة مكتملة ومكافأتها غير مستعملة: تُلغى المكافأة وتعود البطاقة نشطة.
-- • إن كانت المكافأة قد استُعملت، أو بدأ الزبون بطاقة جديدة وسجّل فيها خانات: يُرفض الإلغاء.

create or replace function public.admin_void_transaction(
  p_tx_id  bigint,
  p_reason text default ''
) returns jsonb
language plpgsql security definer
set search_path = public
as $$
declare
  t          public.loyalty_transactions;
  c          public.loyalty_cards;
  c2         public.loyalty_cards;
  r          public.loyalty_rewards;
  v_reason   text := left(btrim(coalesce(p_reason, '')), 300);
  v_has_rw   boolean := false;
  v_reopened boolean := false;
  v_count    int;
begin
  if not public.is_admin() then
    raise exception 'غير مصرّح';
  end if;
  if char_length(v_reason) < 2 then
    raise exception 'اكتب سبب الحذف';
  end if;

  select * into t from public.loyalty_transactions where id = p_tx_id;
  if not found then
    raise exception 'العملية غير موجودة';
  end if;

  -- نقفل بطاقة العملية ثم نعيد قراءة العملية (حتى لا تُلغى مرتين عند نقرتين متزامنتين)
  select * into c from public.loyalty_cards where id = t.card_id for update;
  select * into t from public.loyalty_transactions where id = p_tx_id for update;
  if t.voided_at is not null then
    raise exception 'هذه العملية مُلغاة مسبقاً';
  end if;

  if t.counted then
    if c.status = 'active' then
      update public.loyalty_cards set filled = greatest(filled - 1, 0) where id = c.id;

    elsif c.status = 'completed' then
      select * into r from public.loyalty_rewards
       where card_id = c.id and status <> 'cancelled' for update;
      v_has_rw := found;
      if v_has_rw and r.status = 'used' then
        raise exception 'لا يمكن حذف هذه الخانة: مكافأة هذه البطاقة استُعملت بالفعل';
      end if;

      -- البطاقة الجديدة التي بدأت بعد الاكتمال: يجب أن تكون فارغة حتى نعيد القديمة
      select * into c2 from public.loyalty_cards
       where user_id = c.user_id and status = 'active' for update;
      if found then
        if c2.filled > 0 then
          raise exception 'لا يمكن حذف هذه الخانة: الزبون بدأ بطاقة جديدة وسجّل فيها خانات';
        end if;
        update public.loyalty_cards set status = 'voided' where id = c2.id;
      end if;

      if v_has_rw then
        update public.loyalty_rewards set status = 'cancelled' where id = r.id;
      end if;

      select count(*) into v_count from public.loyalty_transactions
       where card_id = c.id and counted and voided_at is null and id <> t.id;
      update public.loyalty_cards
         set status = 'active', completed_at = null, filled = v_count
       where id = c.id;
      v_reopened := true;
    end if;
  end if;

  update public.loyalty_transactions
     set voided_at = now(), voided_by = auth.uid(), void_reason = v_reason
   where id = t.id;

  return jsonb_build_object(
    'voided', true,
    'was_counted', t.counted,
    'card_reopened', v_reopened,
    'reward_cancelled', v_has_rw
  );
end $$;

revoke all on function public.admin_void_transaction(bigint, text) from public, anon;
grant execute on function public.admin_void_transaction(bigint, text) to authenticated;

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
    from public.loyalty_rewards r where r.user_id = v_uid and r.status <> 'cancelled';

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

-- ---------- المدير: يقرأ مفضلات الزبائن (ليعرف ما يحبونه من الروائح) ----------
-- الزبون يبقى يرى مفضلته فقط (سياسة favorites_own)، والمدير يُضاف له حق القراءة.
drop policy if exists favorites_admin_read on public.favorites;
create policy favorites_admin_read on public.favorites for select using (public.is_admin());
