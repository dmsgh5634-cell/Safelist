-- ============================================================
--  소화전 블록 밸브 개폐 관리 시스템 · Supabase 스키마
--  Supabase 대시보드 → SQL Editor 에 이 파일 전체를 붙여넣고 실행하세요.
--  (한 번 실행으로 테이블·인덱스·트리거·RLS·권한·기본 데이터가 모두 생성됩니다)
-- ============================================================

create extension if not exists pgcrypto;   -- gen_random_uuid()

-- ------------------------------------------------------------
-- 0. 공통: updated_at 자동 갱신 트리거 함수
-- ------------------------------------------------------------
create or replace function public.valve_set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

-- ------------------------------------------------------------
-- 1. 작업자 (사번 / 이름)
--    · 사번(emp_no)은 선택 입력: 없으면 빈 문자열('')로 저장한다.
--      (NOT NULL + DEFAULT '' 이므로 빈 문자열 그대로 들어가고,
--       부분 유니크 인덱스가 ''는 중복 검사에서 제외한다)
-- ------------------------------------------------------------
create table if not exists public.valve_workers (
  id          uuid primary key default gen_random_uuid(),
  emp_no      text not null default '',          -- 사번 (없으면 직접 입력 이름만 사용)
  name        text not null,                     -- 이름
  active      boolean not null default true,     -- 사용 여부
  memo        text not null default '',
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create unique index if not exists uq_valve_workers_emp_no
  on public.valve_workers (lower(emp_no)) where emp_no <> '';
create unique index if not exists uq_valve_workers_name
  on public.valve_workers (lower(name));

-- 이미 만들어진 테이블에도 '사번 없이 이름만' 등록이 그대로 통과하도록 보정
-- (emp_no 는 NOT NULL 이지만 DEFAULT '' 이므로 빈 문자열 저장이 허용된다)
alter table public.valve_workers alter column emp_no set default '';

drop trigger if exists trg_valve_workers_updated on public.valve_workers;
create trigger trg_valve_workers_updated before update on public.valve_workers
  for each row execute function public.valve_set_updated_at();

-- ------------------------------------------------------------
-- 2. 블록 (구역) 마스터
-- ------------------------------------------------------------
create table if not exists public.valve_blocks (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,                     -- '1블록', '2블록' ...
  sort_order  int  not null default 0,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create unique index if not exists uq_valve_blocks_name
  on public.valve_blocks (lower(name));

drop trigger if exists trg_valve_blocks_updated on public.valve_blocks;
create trigger trg_valve_blocks_updated before update on public.valve_blocks
  for each row execute function public.valve_set_updated_at();

-- ------------------------------------------------------------
-- 3. 밸브 마스터 (블록별 밸브 목록)
-- ------------------------------------------------------------
create table if not exists public.valve_valves (
  id          uuid primary key default gen_random_uuid(),
  block_id    uuid not null references public.valve_blocks(id) on delete cascade,
  name        text not null,                     -- '101호 메인', '지하 1층 인입' ...
  sort_order  int  not null default 0,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create index if not exists idx_valve_valves_block on public.valve_valves (block_id);
create unique index if not exists uq_valve_valves_block_name
  on public.valve_valves (block_id, lower(name));

drop trigger if exists trg_valve_valves_updated on public.valve_valves;
create trigger trg_valve_valves_updated before update on public.valve_valves
  for each row execute function public.valve_set_updated_at();

-- ------------------------------------------------------------
-- 4. 차단(Close) 건 — 한 건에 여러 밸브를 동시에 등록
-- ------------------------------------------------------------
create table if not exists public.valve_shutdowns (
  id                 uuid primary key default gen_random_uuid(),
  block_id           uuid references public.valve_blocks(id) on delete set null,
  block_name         text not null,              -- 삭제된 블록도 남도록 이름 스냅샷 저장
  reason             text not null default '',   -- 차단 사유
  shutdown_at        timestamptz not null default now(),  -- 차단 일시 (기본 오늘)
  note               text not null default '',
  created_by_emp_no  text not null default '',
  created_by_name    text not null default '',
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);

create index if not exists idx_valve_shutdowns_at      on public.valve_shutdowns (shutdown_at desc);
create index if not exists idx_valve_shutdowns_block   on public.valve_shutdowns (block_name);

drop trigger if exists trg_valve_shutdowns_updated on public.valve_shutdowns;
create trigger trg_valve_shutdowns_updated before update on public.valve_shutdowns
  for each row execute function public.valve_set_updated_at();

-- ------------------------------------------------------------
-- 5. 차단 건별 밸브 항목 — 개별 재개방(Open) 상태 관리 (부분 개방)
-- ------------------------------------------------------------
create table if not exists public.valve_shutdown_items (
  id                   uuid primary key default gen_random_uuid(),
  shutdown_id          uuid not null references public.valve_shutdowns(id) on delete cascade,
  valve_name           text not null,
  reopened             boolean not null default false,   -- 재개방 완료 여부
  reopened_at          timestamptz,
  reopened_by_emp_no   text not null default '',
  reopened_by_name     text not null default '',
  sort_order           int not null default 0,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now()
);

create index if not exists idx_valve_shutdown_items_shutdown on public.valve_shutdown_items (shutdown_id);

drop trigger if exists trg_valve_shutdown_items_updated on public.valve_shutdown_items;
create trigger trg_valve_shutdown_items_updated before update on public.valve_shutdown_items
  for each row execute function public.valve_set_updated_at();

-- ------------------------------------------------------------
-- 6. 수정 내역(이력) 로그 — 등록·개방·수정·삭제 모두 자동 기록
-- ------------------------------------------------------------
create table if not exists public.valve_logs (
  id           uuid primary key default gen_random_uuid(),
  shutdown_id  uuid references public.valve_shutdowns(id) on delete set null,
  action       text not null check (action in ('create','reopen','unreopen','edit','delete')),
  block_name   text not null default '',
  valve_name   text not null default '',
  detail       text not null default '',
  actor_emp_no text not null default '',
  actor_name   text not null default '',
  created_at   timestamptz not null default now()
);

create index if not exists idx_valve_logs_created on public.valve_logs (created_at desc);
create index if not exists idx_valve_logs_actor   on public.valve_logs (actor_name);
create index if not exists idx_valve_logs_shutdown on public.valve_logs (shutdown_id);

-- ------------------------------------------------------------
-- 7. 현황 조회용 뷰 (건별 전체/개방 밸브 수)
-- ------------------------------------------------------------
create or replace view public.valve_shutdown_status as
select
  s.id,
  s.block_id,
  s.block_name,
  s.reason,
  s.shutdown_at,
  s.note,
  s.created_by_emp_no,
  s.created_by_name,
  s.created_at,
  s.updated_at,
  count(i.id)                                              as valve_total,
  count(i.id) filter (where i.reopened)                    as valve_reopened,
  case
    when count(i.id) = 0 then 'closed'
    when count(i.id) filter (where i.reopened) = 0 then 'closed'
    when count(i.id) filter (where i.reopened) = count(i.id) then 'all_open'
    else 'partial'
  end                                                      as status
from public.valve_shutdowns s
left join public.valve_shutdown_items i on i.shutdown_id = s.id
group by s.id;

-- ------------------------------------------------------------
-- 8. RLS 활성화 + 현장 QR(무로그인 anon) 사용 정책
--    · 앱 자체의 작업자 인증(사번/이름)이 1차 게이트이며,
--      DB 정책은 현장에서 바로 읽고 쓸 수 있도록 공개로 둔다.
--    · 내부 규정상 DB 수준 인증이 필요하면 9번의 GRANT/정책을
--      authenticated 전용으로 바꾸고 앱에서 Supabase Auth 를 붙이면 된다.
-- ------------------------------------------------------------
alter table public.valve_workers        enable row level security;
alter table public.valve_blocks         enable row level security;
alter table public.valve_valves         enable row level security;
alter table public.valve_shutdowns      enable row level security;
alter table public.valve_shutdown_items enable row level security;
alter table public.valve_logs           enable row level security;

drop policy if exists "valve_workers_all"        on public.valve_workers;
drop policy if exists "valve_blocks_all"         on public.valve_blocks;
drop policy if exists "valve_valves_all"         on public.valve_valves;
drop policy if exists "valve_shutdowns_all"      on public.valve_shutdowns;
drop policy if exists "valve_shutdown_items_all" on public.valve_shutdown_items;
drop policy if exists "valve_logs_all"           on public.valve_logs;

create policy "valve_workers_all" on public.valve_workers
  for all to anon, authenticated using (true) with check (true);
create policy "valve_blocks_all" on public.valve_blocks
  for all to anon, authenticated using (true) with check (true);
create policy "valve_valves_all" on public.valve_valves
  for all to anon, authenticated using (true) with check (true);
create policy "valve_shutdowns_all" on public.valve_shutdowns
  for all to anon, authenticated using (true) with check (true);
create policy "valve_shutdown_items_all" on public.valve_shutdown_items
  for all to anon, authenticated using (true) with check (true);
create policy "valve_logs_all" on public.valve_logs
  for all to anon, authenticated using (true) with check (true);

-- ------------------------------------------------------------
-- 9. GRANT (RLS 정책만으로는 테이블 권한이 없어 401/403 이 난다)
-- ------------------------------------------------------------
grant usage on schema public to anon, authenticated;

grant select, insert, update, delete on public.valve_workers        to anon, authenticated;
grant select, insert, update, delete on public.valve_blocks         to anon, authenticated;
grant select, insert, update, delete on public.valve_valves         to anon, authenticated;
grant select, insert, update, delete on public.valve_shutdowns      to anon, authenticated;
grant select, insert, update, delete on public.valve_shutdown_items to anon, authenticated;
grant select, insert, update, delete on public.valve_logs           to anon, authenticated;

grant select on public.valve_shutdown_status to anon, authenticated;

-- ------------------------------------------------------------
-- 10. 기본 데이터 (작업자 / 블록 / 블록별 밸브)
-- ------------------------------------------------------------
insert into public.valve_workers (emp_no, name, active)
select v.emp_no, v.name, true
from (values
  ('1001', '김소방'),
  ('1002', '이안전'),
  ('1003', '박점검')
) as v(emp_no, name)
where not exists (
  select 1 from public.valve_workers w
  where lower(w.emp_no) = lower(v.emp_no) or lower(w.name) = lower(v.name)
);

insert into public.valve_blocks (name, sort_order)
select v.name, v.sort_order
from (values
  ('1블록', 1),
  ('2블록', 2),
  ('3블록', 3),
  ('4블록', 4)
) as v(name, sort_order)
where not exists (
  select 1 from public.valve_blocks b where lower(b.name) = lower(v.name)
);

-- 블록별 기본 밸브 (블록명 기준 매칭, 이미 있으면 건너뜀)
insert into public.valve_valves (block_id, name, sort_order)
select b.id, v.valve_name, v.sort_order
from (values
  ('1블록', '1블록 인입 밸브',   1),
  ('1블록', '101호 메인',        2),
  ('1블록', '102호 메인',        3),
  ('1블록', '옥상 1번 소화전',    4),
  ('2블록', '2블록 인입 밸브',   1),
  ('2블록', '201호 메인',        2),
  ('2블록', '202호 메인',        3),
  ('2블록', '옥상 2번 소화전',    4),
  ('3블록', '3블록 인입 밸브',   1),
  ('3블록', '301호 메인',        2),
  ('3블록', '302호 메인',        3),
  ('4블록', '4블록 인입 밸브',   1),
  ('4블록', '401호 메인',        2),
  ('4블록', '지하 기계실 메인',   3)
) as v(block_name, valve_name, sort_order)
join public.valve_blocks b on lower(b.name) = lower(v.block_name)
where not exists (
  select 1 from public.valve_valves vv
  where vv.block_id = b.id and lower(vv.name) = lower(v.valve_name)
);

-- ------------------------------------------------------------
-- 11. 확인용 (실행 후 결과 확인)
-- ------------------------------------------------------------
-- select * from public.valve_blocks order by sort_order;
-- select b.name as block, v.name as valve from public.valve_valves v join public.valve_blocks b on b.id=v.block_id order by b.sort_order, v.sort_order;
-- select * from public.valve_shutdown_status order by shutdown_at desc;
