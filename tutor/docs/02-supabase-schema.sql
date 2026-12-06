-- =====================================================================
-- 思路 AI 數學家教：Supabase PostgreSQL 資料庫結構（草稿 v0.1）
-- ---------------------------------------------------------------------
-- 用途：商業化規劃用的「設計稿」，尚未在任何正式資料庫執行。
-- 使用方式：之後在 Supabase 後台 → SQL Editor 貼上執行（或交給開發者用
--           Supabase CLI migration 管理）。
-- 原則：
--   1. 一份作答紀錄（attempts）是所有統計的唯一來源，與原型一致。
--   2. 每一張含學生資料的表都開啟 RLS（列層級權限）。
--   3. 學生資料最小化：不存真實姓名、生日、學校、照片。
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- 列舉型別 ----------
create type user_role        as enum ('student', 'parent', 'admin');
create type mastery_level    as enum ('尚無紀錄', '尚未理解', '學習中', '已掌握');
create type question_type    as enum ('input', 'choice');
create type content_status   as enum ('draft', 'published', 'archived');
create type attempt_source   as enum ('bank', 'practice', 'tutor');
create type tutor_status     as enum ('進行中', '已完成', '中途結束');
create type msg_role         as enum ('student', 'ai', 'system');
create type link_status      as enum ('pending', 'active', 'revoked');
create type task_status      as enum ('todo', 'done', 'cancelled');

-- =====================================================================
-- 1. 使用者與角色
-- =====================================================================

-- 每個登入帳號一筆（id 與 Supabase Auth 的 auth.users.id 相同）
create table profiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  role          user_role   not null,
  display_name  text        not null check (char_length(display_name) between 1 and 20), -- 暱稱，不要求真名
  created_at    timestamptz not null default now(),
  deleted_at    timestamptz                                   -- 申請刪除後先標記，排程於 30 天內實際刪除
);

-- 學生延伸資料（只放學習需要的最少欄位）
create table students (
  id            uuid primary key references profiles(id) on delete cascade,
  grade         smallint    not null check (grade between 7 and 9),   -- 7 = 國一
  avatar_char   text        check (char_length(avatar_char) <= 2),    -- 頭像文字，例如「安」
  daily_ai_limit smallint   not null default 30,                       -- 每日 AI 訊息上限
  created_by    uuid        references profiles(id),                   -- 建立此學生帳號的家長
  created_at    timestamptz not null default now()
);

-- 家長與學生的關係（一位家長可有多位孩子，一位孩子可有兩位家長）
create table parent_student_links (
  parent_id     uuid not null references profiles(id) on delete cascade,
  student_id    uuid not null references students(id) on delete cascade,
  relation      text not null default '家長',
  status        link_status not null default 'pending',
  created_at    timestamptz not null default now(),
  primary key (parent_id, student_id)
);

-- 法定代理人同意紀錄（未成年人個資蒐集需留存同意證明）
create table guardian_consents (
  id            uuid primary key default gen_random_uuid(),
  parent_id     uuid not null references profiles(id) on delete cascade,
  student_id    uuid not null references students(id) on delete cascade,
  policy_version text not null,              -- 同意的隱私權政策版本，例如 '2027-01'
  scope         jsonb not null,              -- 同意項目，例如 {"ai_tutor":true,"weekly_email":true}
  agreed_at     timestamptz not null default now(),
  withdrawn_at  timestamptz
);

-- 家長邀請／綁定碼（家長產生，給孩子在自己的裝置上登入用）
create table link_codes (
  code          text primary key,            -- 例如 8 碼英數
  student_id    uuid not null references students(id) on delete cascade,
  created_by    uuid not null references profiles(id) on delete cascade,
  expires_at    timestamptz not null,
  used_at       timestamptz
);

-- =====================================================================
-- 2. 課程與題庫（公開教材，所有登入者可讀；只有管理員可寫）
-- =====================================================================

create table units (
  id            smallserial primary key,
  grade         smallint not null,
  chapter_no    smallint not null,
  name          text not null,               -- 例如「分數的運算」
  unique (grade, chapter_no)
);

-- 知識點：統一原型裡三套分類（題庫 K1–K5、家長報告 6 項、練習 13 個觀念）
create table skills (
  id            text primary key,            -- 例如 'frac-add'、'reduce'
  unit_id       smallint not null references units(id),
  name          text not null,               -- 例如「分數加法」
  description   text,
  sort_order    smallint not null default 0,
  next_skill_id text references skills(id)   -- 掌握後建議的下一步（原型 SK_NEXT）
);

-- 錯誤類型（原型 E1–E7、E0 尚待確認）
create table error_types (
  code          text primary key,            -- 'E1' … 'E7'、'E0'
  name          text not null,               -- 例如「分子與分母直接相加」
  student_hint  text not null,               -- 給學生的提醒
  parent_tip    text                          -- 給家長的協助建議
);

create table questions (
  id            uuid primary key default gen_random_uuid(),
  code          text unique,                 -- 原型題號，例如 'F-B01'
  unit_id       smallint not null references units(id),
  difficulty    smallint not null check (difficulty between 1 and 3), -- 1 基礎 2 進階 3 生活應用
  qtype         question_type not null,
  stem          text not null,               -- 題目文字
  choices       jsonb,                       -- 選擇題選項 ["5","13",...]
  answer        text not null,               -- 標準答案，例如 '3/4'
  solution_steps jsonb not null default '[]',-- 完整解法步驟
  teacher_tip   text,                        -- 教學提示
  tutor_prompt  text,                        -- 可交給 AI 家教的題目文字
  source        text not null default 'original', -- original / generated
  status        content_status not null default 'draft',
  version       int not null default 1,
  created_by    uuid references profiles(id),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

-- 題目 ↔ 知識點（多對多）
create table question_skills (
  question_id   uuid not null references questions(id) on delete cascade,
  skill_id      text not null references skills(id),
  is_primary    boolean not null default false,
  primary key (question_id, skill_id)
);

-- 題目的常見錯誤答案 → 對應錯誤類型（原型 wrong / miss 欄位）
create table question_wrong_answers (
  id            uuid primary key default gen_random_uuid(),
  question_id   uuid not null references questions(id) on delete cascade,
  answer_text   text not null,               -- 例如 '3/7'
  error_code    text not null references error_types(code),
  explanation   text not null
);

-- =====================================================================
-- 3. 學習紀錄（全部以 student_id 歸屬，RLS 依此判斷）
-- =====================================================================

-- 一次練習（題庫清單練習、系統推薦、數學練習一組、家長指派）
create table practice_sessions (
  id            uuid primary key default gen_random_uuid(),
  student_id    uuid not null references students(id) on delete cascade,
  source        attempt_source not null,
  mode          text,                        -- list / auto / task
  task_id       uuid,                        -- 由家長指派時填入（外鍵於 tasks 建立後補上）
  started_at    timestamptz not null default now(),
  ended_at      timestamptz
);

-- AI 家教：一次教學
create table tutor_sessions (
  id            uuid primary key default gen_random_uuid(),
  student_id    uuid not null references students(id) on delete cascade,
  question_id   uuid references questions(id),   -- 從題庫進入時有值；學生自行輸入時為空
  question_text text not null,
  problem_kind  text,                        -- 原型 parse() 的 frac / lin / int / gcd
  status        tutor_status not null default '進行中',
  final_level   mastery_level not null default '尚未理解',
  hint_count    smallint not null default 0,
  started_at    timestamptz not null default now(),
  ended_at      timestamptz
);

-- AI 家教：每一則對話（含每一步的對錯與錯誤觀念）
create table tutor_messages (
  id            bigint generated always as identity primary key,
  session_id    uuid not null references tutor_sessions(id) on delete cascade,
  student_id    uuid not null references students(id) on delete cascade, -- 冗餘欄位，方便 RLS
  role          msg_role not null,
  content       text not null,
  step_label    text,                        -- 例如「通分」「類似題確認」
  is_correct    boolean,                     -- 學生回答這一步是否正確
  error_code    text references error_types(code),
  misconception text,                        -- 原型 miss 文字
  is_hint       boolean not null default false,
  ai_model      text,                        -- 由哪個模型產生（規則式為 'rule'）
  created_at    timestamptz not null default now()
);

-- ★ 唯一的作答紀錄來源：題庫、數學練習、AI 家教完成時各寫一筆
create table attempts (
  id            bigint generated always as identity primary key,
  student_id    uuid not null references students(id) on delete cascade,
  source        attempt_source not null,
  question_id   uuid references questions(id),
  practice_session_id uuid references practice_sessions(id) on delete set null,
  tutor_session_id    uuid references tutor_sessions(id) on delete set null,
  answer_text   text not null,
  is_correct    boolean not null,
  error_code    text references error_types(code),     -- 答錯時的診斷，無法判斷為 'E0'
  try_no        smallint not null default 1,           -- 同一題第幾次作答（訂正）
  hint_used     boolean not null default false,
  duration_sec  int,
  is_demo       boolean not null default false,        -- 示範資料標記
  created_at    timestamptz not null default now(),
  check (question_id is not null or tutor_session_id is not null)
);
create index attempts_student_time on attempts (student_id, created_at desc);

-- 每筆作答對各知識點的影響（原型 attr() 的結果，由伺服器寫入）
create table attempt_skill_results (
  attempt_id    bigint not null references attempts(id) on delete cascade,
  skill_id      text not null references skills(id),
  is_correct    boolean not null,
  primary key (attempt_id, skill_id)
);

-- 知識點掌握程度（由作答紀錄計算後存起來，加快報告速度）
create table skill_mastery (
  student_id    uuid not null references students(id) on delete cascade,
  skill_id      text not null references skills(id),
  level         mastery_level not null default '尚無紀錄',
  attempts_n    int not null default 0,
  correct_n     int not null default 0,
  distinct_correct int not null default 0,   -- 答對過幾道不同題目
  streak        int not null default 0,      -- 目前連續答對
  last_attempt_at timestamptz,
  updated_at    timestamptz not null default now(),
  primary key (student_id, skill_id)
);

-- 每日學習時間
create table study_minutes (
  student_id    uuid not null references students(id) on delete cascade,
  day           date not null,
  minutes       numeric(6,1) not null default 0,
  primary key (student_id, day)
);

-- 家長指派的練習
create table tasks (
  id            uuid primary key default gen_random_uuid(),
  student_id    uuid not null references students(id) on delete cascade,
  assigned_by   uuid references profiles(id) on delete set null,
  title         text not null,
  skill_id      text references skills(id),
  difficulty    smallint,
  question_count smallint not null default 5,
  due_date      date,
  status        task_status not null default 'todo',
  created_at    timestamptz not null default now(),
  completed_at  timestamptz
);
alter table practice_sessions
  add constraint practice_sessions_task_fk foreign key (task_id) references tasks(id) on delete set null;

-- 每週報告快照（每週一由排程產生，之後不再變動，方便比較不同週期）
create table weekly_reports (
  id            uuid primary key default gen_random_uuid(),
  student_id    uuid not null references students(id) on delete cascade,
  week_start    date not null,
  stats         jsonb not null,              -- 學習時間、題數、正確率、每日分鐘
  mastered_new  text[] not null default '{}',-- 新增掌握的知識點
  open_errors   jsonb not null default '[]', -- 尚未改善的錯誤觀念
  advice        jsonb,                       -- 已學會／需要加強／家長如何協助（附依據）
  data_sufficient boolean not null,          -- 沒有前一週資料時為 false → 畫面顯示「資料不足」
  generated_by  text not null default 'rule',-- rule / ai
  generated_at  timestamptz not null default now(),
  unique (student_id, week_start)
);

create table notification_prefs (
  parent_id     uuid primary key references profiles(id) on delete cascade,
  weekly_report boolean not null default true,
  new_weakness  boolean not null default true,
  idle_3days    boolean not null default false
);

-- =====================================================================
-- 4. AI 用量與稽核
-- =====================================================================

create table ai_usage (
  id            bigint generated always as identity primary key,
  student_id    uuid references students(id) on delete set null,
  feature       text not null,               -- tutor_hint / weekly_advice …
  provider      text not null,               -- openai / anthropic
  model         text not null,
  input_tokens  int not null default 0,
  output_tokens int not null default 0,
  cost_usd      numeric(10,6) not null default 0,
  created_at    timestamptz not null default now()
);
create index ai_usage_student_day on ai_usage (student_id, created_at);

-- 管理員查看學生資料、匯出、刪除都要留紀錄
create table audit_log (
  id            bigint generated always as identity primary key,
  actor_id      uuid references profiles(id) on delete set null,
  action        text not null,
  target_table  text,
  target_id     text,
  detail        jsonb,
  created_at    timestamptz not null default now()
);

-- =====================================================================
-- 5. 權限輔助函式
-- =====================================================================

create or replace function is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and role = 'admin' and deleted_at is null);
$$;

-- 目前登入者能否看這位學生：本人，或已啟用綁定的家長
create or replace function can_view_student(sid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select sid = auth.uid()
      or exists (select 1 from parent_student_links
                 where parent_id = auth.uid() and student_id = sid and status = 'active');
$$;

create or replace function is_parent_of(sid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from parent_student_links
                 where parent_id = auth.uid() and student_id = sid and status = 'active');
$$;

-- =====================================================================
-- 6. 列層級權限（RLS）
--    沒有寫 policy 的動作一律拒絕。
--    作答、掌握程度、週報、AI 用量由伺服器（service role）寫入，前端不能直接寫，
--    避免學生自己竄改分數。
-- =====================================================================

alter table profiles              enable row level security;
alter table students              enable row level security;
alter table parent_student_links  enable row level security;
alter table guardian_consents     enable row level security;
alter table link_codes            enable row level security;
alter table units                 enable row level security;
alter table skills                enable row level security;
alter table error_types           enable row level security;
alter table questions             enable row level security;
alter table question_skills       enable row level security;
alter table question_wrong_answers enable row level security;
alter table practice_sessions     enable row level security;
alter table tutor_sessions        enable row level security;
alter table tutor_messages        enable row level security;
alter table attempts              enable row level security;
alter table attempt_skill_results enable row level security;
alter table skill_mastery         enable row level security;
alter table study_minutes         enable row level security;
alter table tasks                 enable row level security;
alter table weekly_reports        enable row level security;
alter table notification_prefs    enable row level security;
alter table ai_usage              enable row level security;
alter table audit_log             enable row level security;

-- profiles：看自己；家長看得到孩子的暱稱；管理員可看全部
create policy profiles_self   on profiles for select using (id = auth.uid() or is_parent_of(id) or is_admin());
create policy profiles_update on profiles for update using (id = auth.uid()) with check (id = auth.uid());

create policy students_read   on students for select using (can_view_student(id) or is_admin());
create policy students_parent_update on students for update using (is_parent_of(id)) with check (is_parent_of(id));

create policy links_read      on parent_student_links for select using (parent_id = auth.uid() or student_id = auth.uid() or is_admin());
create policy consents_read   on guardian_consents for select using (parent_id = auth.uid() or is_admin());
create policy consents_insert on guardian_consents for insert with check (parent_id = auth.uid() and is_parent_of(student_id));
create policy codes_parent    on link_codes for select using (created_by = auth.uid());

-- 教材：登入者只能讀「已發布」的；管理員可讀寫全部
create policy units_read   on units       for select using (auth.uid() is not null);
create policy skills_read  on skills      for select using (auth.uid() is not null);
create policy errors_read  on error_types for select using (auth.uid() is not null);
create policy q_read       on questions   for select using (status = 'published' or is_admin());
create policy q_admin      on questions   for all    using (is_admin()) with check (is_admin());
create policy qs_read      on question_skills for select using (auth.uid() is not null);
create policy qs_admin     on question_skills for all using (is_admin()) with check (is_admin());
create policy units_admin  on units       for all using (is_admin()) with check (is_admin());
create policy skills_admin on skills      for all using (is_admin()) with check (is_admin());
create policy errors_admin on error_types for all using (is_admin()) with check (is_admin());
-- 常見錯誤答案含解答線索：只給管理員，學生端由伺服器診斷後回傳說明
create policy qwa_admin    on question_wrong_answers for all using (is_admin()) with check (is_admin());

-- 學習紀錄：本人與已綁定家長可讀；管理員不直接讀明細（需透過有稽核的後台功能）
create policy ps_read   on practice_sessions     for select using (can_view_student(student_id));
create policy ts_read   on tutor_sessions        for select using (can_view_student(student_id));
create policy tm_read   on tutor_messages        for select using (can_view_student(student_id));
create policy att_read  on attempts              for select using (can_view_student(student_id));
create policy asr_read  on attempt_skill_results for select using (
  exists (select 1 from attempts a where a.id = attempt_id and can_view_student(a.student_id)));
create policy sm_read   on skill_mastery         for select using (can_view_student(student_id));
create policy min_read  on study_minutes         for select using (can_view_student(student_id));
create policy wr_read   on weekly_reports        for select using (can_view_student(student_id));

-- 指派：學生與家長都看得到；只有家長能新增、取消
create policy tasks_read   on tasks for select using (can_view_student(student_id));
create policy tasks_insert on tasks for insert with check (is_parent_of(student_id) and assigned_by = auth.uid());
create policy tasks_update on tasks for update using (is_parent_of(student_id)) with check (is_parent_of(student_id));

create policy notif_self on notification_prefs for all using (parent_id = auth.uid()) with check (parent_id = auth.uid());

-- AI 用量：家長看得到孩子的用量；管理員看全部（成本監控）
create policy ai_read    on ai_usage  for select using ((student_id is not null and is_parent_of(student_id)) or is_admin());
create policy audit_read on audit_log for select using (is_admin());

-- =====================================================================
-- 7. 種子資料示例（正式匯入時由程式把原型的題庫轉成這個格式）
-- =====================================================================

insert into units (grade, chapter_no, name) values
  (7, 1, '整數的運算'), (7, 2, '分數的運算'), (7, 3, '一元一次方程式');

insert into skills (id, unit_id, name, description, sort_order) values
  ('frac-reduce', 2, '約分',         '化成最簡分數',             1),
  ('frac-common', 2, '通分',         '找最小公分母、擴分',       2),
  ('frac-add',    2, '分數加法',     '異分母、正負分數的加法',   3),
  ('frac-sub',    2, '分數減法',     '異分母、正負分數的減法',   4),
  ('frac-mixed',  2, '分數混合運算', '先乘除後加減、括號優先',   5),
  ('frac-word',   2, '生活應用題',   '把文字情境轉成算式',       6);
update skills set next_skill_id = 'frac-mixed' where id in ('frac-reduce', 'frac-add', 'frac-sub');
update skills set next_skill_id = 'frac-add'   where id = 'frac-common';

insert into error_types (code, name, student_hint) values
  ('E1', '分子與分母直接相加', '分母不同時不能直接相加，先通分，只有分子相加。'),
  ('E2', '找錯公分母',         '公分母必須同時是兩個分母的倍數。'),
  ('E3', '通分計算錯誤',       '擴分時分子和分母要乘同一個數。'),
  ('E4', '約分錯誤',           '約分要除以同一個數，並約到最簡。'),
  ('E5', '正負號錯誤',         '先判斷正負號再算數值。'),
  ('E6', '計算順序錯誤',       '先括號、再乘除、後加減。'),
  ('E7', '生活應用題理解錯誤', '先圈出題目真正要問的量。'),
  ('E0', '尚待確認',           '無法對應到已知錯誤類型，系統不猜測原因。');
