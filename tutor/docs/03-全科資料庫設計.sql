-- =====================================================================
-- 思路智慧家教：國中全科平台 資料庫設計  v0.3（安全修正版）
-- 檔名：03-全科資料庫設計.sql
--
-- 範圍：國一～國三（7～9 年級）；數學、英文、國文、自然（生物、理化、地科）、社會（歷史、地理、公民）。
-- 層級：年級 → 科目 → 學期 → 單元 → 知識點 → 題目。不含任何外部 AI API 相關資料表。
-- 共 35 張資料表：
--   第 0～14 部分：第一版 MVP 的 26 張表（與 04-MVP國一數學建表.sql 逐字相同）
--   第 15 部分　 ：第二階段與未來擴充的 9 張表，以及「負責科目的編輯」權限
-- v0.2 原稿備份於 backup/03-全科資料庫設計_v0.2_安全修正前備份.sql
--
-- 執行環境：Supabase（PostgreSQL 15 以上），以專案擁有者（postgres）在 SQL Editor 執行。
-- 狀態：只在一次性暫存資料庫測試過，尚未在任何 Supabase 專案建立。
-- =====================================================================

-- =====================================================================
-- 第 0 部分：結構與型別
-- =====================================================================

-- 權限輔助函式放在 private 結構：Supabase 的 API 只公開 public，外部無法直接呼叫（B10）
create schema if not exists private;
revoke all on schema private from public;

-- gen_random_uuid() 為 PostgreSQL 13 起內建，不需要另外安裝擴充套件

create type public.user_role      as enum ('student', 'parent', 'editor', 'admin');
create type public.mastery_level  as enum ('尚無紀錄', '尚未理解', '學習中', '已掌握');
create type public.content_status as enum ('draft', 'review', 'published', 'archived');
create type public.answer_kind    as enum (
  'number',        -- 整數、小數、分數（數學、理化計算）
  'number_unit',   -- 數值＋單位（自然科）
  'expression',    -- 代數式（國二、國三數學）
  'choice',        -- 單選
  'multi_choice',  -- 多選
  'text',          -- 短答（英文拼字、國文字形）
  'ordering',      -- 排序（歷史時序、解題步驟）
  'matching');     -- 配對（地理、生物構造）
-- 學習活動種類（同時是作答紀錄的「來源」，家長可依來源篩選，A9）
create type public.session_kind   as enum (
  'bank',          -- 題庫練習（原型「題庫」：清單、自動推薦、家長任務）
  'practice',      -- 一般練習（原型「練習」頁）
  'lesson',        -- 家教教學（原型「家教」頁，規則型引擎）
  'review',        -- 複習
  'diagnostic');   -- 診斷測驗（第二階段）
create type public.session_status as enum ('進行中', '已完成', '中途結束');   -- 與原型相同（A10）
create type public.link_status    as enum ('pending', 'active', 'revoked');
create type public.task_status    as enum ('todo', 'done', 'cancelled');
create type public.hint_audience  as enum ('student', 'parent', 'teacher');

-- =====================================================================
-- 第 1 部分：課程骨架（年級、科目、版本、單元、知識點、錯誤類型）
-- =====================================================================

create table public.grades (
  id   smallint primary key check (id between 7 and 9),   -- 7 國一、8 國二、9 國三
  name text not null unique
);

-- 科目可分兩層：自然 → 生物／理化／地球科學；社會 → 歷史／地理／公民
create table public.subjects (
  id         text primary key check (id ~ '^[a-z]+(\.[a-z]+)?$'),  -- 'math'、'science.bio'（永久不改名，C7）
  name       text not null,
  parent_id  text references public.subjects(id),
  sort_order smallint not null default 0,
  is_active  boolean not null default false,          -- 上架後才對學生顯示
  check (parent_id is null or parent_id <> id)
);

-- 教科書版本；generic 為平台標準順序（題目一律掛在 generic 單元上）
create table public.editions (
  id   text primary key check (id ~ '^[a-z]+$'),
  name text not null
);

create table public.units (
  id         uuid primary key default gen_random_uuid(),
  grade_id   smallint not null references public.grades(id),
  subject_id text not null references public.subjects(id),
  term       smallint not null check (term in (1, 2)),     -- 1 上學期、2 下學期
  edition_id text not null default 'generic' references public.editions(id),
  chapter_no smallint not null check (chapter_no > 0),
  name       text not null check (char_length(name) between 1 and 60),
  unique (grade_id, subject_id, term, edition_id, chapter_no)
);

-- 標準知識點（與版本無關）
create table public.knowledge_points (
  id              text primary key check (id ~ '^[a-z]+(\.[a-z0-9_]+)+$'),  -- 'math.7.frac.add'（永久不改名）
  subject_id      text not null references public.subjects(id),
  grade_id        smallint not null references public.grades(id),
  name            text not null check (char_length(name) between 1 and 40),
  description     text,
  curriculum_code text,                    -- 課綱學習內容代碼（以官方文件為準）
  next_kp_id      text references public.knowledge_points(id),  -- 掌握後建議的下一步（原型 SK_NEXT，C6）
  sort_order      smallint not null default 0,
  unique (subject_id, grade_id, name),
  check (next_kp_id is null or next_kp_id <> id)
);

create table public.unit_knowledge_points (
  unit_id    uuid not null references public.units(id) on delete cascade,
  kp_id      text not null references public.knowledge_points(id),
  sort_order smallint not null default 0,
  primary key (unit_id, kp_id)
);

-- 錯誤類型：屬於單一科目，或跨科通用（subject_id 為空，例如 any.E0 尚待確認）
create table public.error_types (
  id           text primary key check (id ~ '^[a-z]+(\.[a-z]+)?\.[A-Z][A-Z0-9_]*$'),
  subject_id   text references public.subjects(id),
  code         text not null check (code ~ '^[A-Z][A-Z0-9_]*$'),   -- 畫面顯示：E1、E2…
  name         text not null,
  student_hint text not null,      -- 給學生的觀念提醒（原型 QB_ERR.hint）
  parent_tip   text,               -- 給家長的陪伴建議（原型 ERR_PARENT）
  unique nulls not distinct (subject_id, code)
);

-- =====================================================================
-- 第 2 部分：題目（學生只讀得到已發布題目的題幹；答案、錯誤答案、提示全部讀不到）
-- =====================================================================

create table public.questions (
  id           uuid primary key default gen_random_uuid(),
  code         text not null unique check (code ~ '^[A-Z0-9][A-Z0-9-]{2,39}$'),  -- 'M7-1-02-B01'
  unit_id      uuid not null references public.units(id),      -- 必須是 generic 單元（觸發器檢查，B4）
  difficulty   smallint not null check (difficulty between 1 and 3),  -- 難度調整依據（原型 d:1～3）
  answer_kind  public.answer_kind not null,
  stem         text not null check (char_length(stem) between 1 and 2000),
  media        jsonb not null default '[]' check (jsonb_typeof(media) = 'array'),
  choices      jsonb check (choices is null or jsonb_typeof(choices) = 'array'),  -- 選項，不標示正解
  status       public.content_status not null default 'draft',
  source       text not null default 'original' check (source in ('original', 'licensed')),
  license_note text,
  version      int not null default 1 check (version >= 1),
  author_id    uuid,      -- 外鍵在 profiles 建立後補上（B15）
  reviewer_id  uuid,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  published_at timestamptz,
  check (source = 'original' or license_note is not null),
  check (answer_kind not in ('choice', 'multi_choice') or choices is not null)
);
-- 註：原型「教學提示」（老師版說明）放在 hints（audience = 'teacher'），不放在題目表，避免學生讀到。

create table public.question_kps (
  question_id uuid not null references public.questions(id) on delete cascade,
  kp_id       text not null references public.knowledge_points(id),
  is_primary  boolean not null default false,
  primary key (question_id, kp_id)
);
create unique index question_kps_one_primary on public.question_kps (question_id) where is_primary;  -- B5

-- 答案鑰匙（學生讀不到；伺服器比對答案，作答後才回傳解題步驟）
create table public.question_keys (
  question_id    uuid primary key references public.questions(id) on delete cascade,
  answer         jsonb not null,                       -- {"value":"3/4"}
  accept         jsonb not null default '[]' check (jsonb_typeof(accept) = 'array'),          -- 其他可接受寫法
  solution_steps jsonb not null default '[]' check (jsonb_typeof(solution_steps) = 'array'),  -- 逐步解題
  options        jsonb not null default '{}' check (jsonb_typeof(options) = 'object')         -- 例：{"tolerance":0.01}
);

-- 常見錯誤答案 → 錯誤類型（錯誤分析依據）
create table public.question_wrong_answers (
  id            uuid primary key default gen_random_uuid(),
  question_id   uuid not null references public.questions(id) on delete cascade,
  answer        jsonb not null,
  error_type_id text not null references public.error_types(id),
  explanation   text not null,
  unique (question_id, answer)                                   -- B5
);

-- 提示：掛在題目、知識點或錯誤類型上；分 3 級；對象可為學生、家長或老師
create table public.hints (
  id            uuid primary key default gen_random_uuid(),
  question_id   uuid references public.questions(id) on delete cascade,
  kp_id         text references public.knowledge_points(id),
  error_type_id text references public.error_types(id),
  audience      public.hint_audience not null default 'student',
  level         smallint not null check (level between 1 and 3),
  content       text not null check (char_length(content) between 1 and 1000),
  check (question_id is not null or kp_id is not null or error_type_id is not null),
  unique nulls not distinct (question_id, kp_id, error_type_id, audience, level)   -- B5
);

-- =====================================================================
-- 第 3 部分：帳號與未成年人保護
-- =====================================================================

create table public.profiles (
  id           uuid primary key references auth.users(id) on delete cascade,
  role         public.user_role not null,     -- 只能由伺服器端安全流程變更（A1，見 profiles_guard）
  display_name text not null check (char_length(display_name) between 1 and 20),
  created_at   timestamptz not null default now(),
  deleted_at   timestamptz                    -- 申請刪除中：家長立即失去查看權（B7）
);

alter table public.questions
  add constraint questions_author_fk   foreign key (author_id)   references public.profiles(id) on delete set null,
  add constraint questions_reviewer_fk foreign key (reviewer_id) references public.profiles(id) on delete set null;

create table public.students (
  id          uuid primary key references public.profiles(id) on delete cascade,
  grade_id    smallint not null references public.grades(id),   -- 目前年級，每年 8 月升級
  avatar_char text check (char_length(avatar_char) between 1 and 2),
  created_by  uuid references public.profiles(id) on delete set null,   -- A7：家長刪除帳號不再被擋
  created_at  timestamptz not null default now()
);

create table public.parent_student_links (
  parent_id    uuid not null references public.profiles(id) on delete cascade,
  student_id   uuid not null references public.students(id) on delete cascade,
  status       public.link_status not null default 'pending',
  created_at   timestamptz not null default now(),
  activated_at timestamptz,
  primary key (parent_id, student_id),
  check (status <> 'active' or activated_at is not null)
);

-- 法定代理人同意紀錄：刪除帳號後仍保留（B8；保存期限請律師確認）
create table public.guardian_consents (
  id             uuid primary key default gen_random_uuid(),
  parent_id      uuid references public.profiles(id) on delete set null,
  student_id     uuid references public.students(id) on delete set null,
  policy_version text not null,
  scope          jsonb not null check (jsonb_typeof(scope) = 'object'),
  agreed_at      timestamptz not null default now(),
  withdrawn_at   timestamptz,
  check (withdrawn_at is null or withdrawn_at >= agreed_at)
);

-- 綁定碼：只存 SHA-256 雜湊（B17）；嘗試次數由伺服器累計
create table public.link_codes (
  code_hash       text primary key check (code_hash ~ '^[0-9a-f]{64}$'),
  student_id      uuid not null references public.students(id) on delete cascade,
  created_by      uuid not null references public.profiles(id) on delete cascade,
  created_at      timestamptz not null default now(),
  expires_at      timestamptz not null,
  used_at         timestamptz,
  failed_attempts smallint not null default 0 check (failed_attempts between 0 and 10),
  check (expires_at > created_at and expires_at <= created_at + interval '7 days')
);
create unique index link_codes_one_open_per_student on public.link_codes (student_id) where used_at is null;  -- B5

-- =====================================================================
-- 第 4 部分：學習紀錄（每一筆都帶 student_id 與 subject_id）
-- =====================================================================

-- 家長指派的練習（原型：知識點＋難度＋題數）
create table public.tasks (
  id             uuid primary key default gen_random_uuid(),
  student_id     uuid not null references public.students(id) on delete cascade,
  subject_id     text not null references public.subjects(id),
  kp_id          text references public.knowledge_points(id),
  difficulty     smallint check (difficulty between 1 and 3),
  assigned_by    uuid references public.profiles(id) on delete set null,
  title          text not null check (char_length(title) between 1 and 60),
  question_count smallint not null default 5 check (question_count between 1 and 50),  -- B6
  due_date       date,
  status         public.task_status not null default 'todo',
  created_at     timestamptz not null default now(),
  completed_at   timestamptz,
  check ((status = 'done') = (completed_at is not null))
);

-- 一次學習活動：題庫練習、練習、家教教學、複習
create table public.learning_sessions (
  id            uuid primary key default gen_random_uuid(),
  student_id    uuid not null references public.students(id) on delete cascade,
  subject_id    text not null references public.subjects(id),
  grade_at_time smallint not null references public.grades(id),          -- A12
  kind          public.session_kind not null,
  mode          text check (mode in ('list', 'auto', 'single', 'task')), -- 題庫模式（原型 list／auto／task）
  status        public.session_status not null default '進行中',          -- A10
  kp_id         text references public.knowledge_points(id),
  question_id   uuid references public.questions(id) on delete set null, -- 家教從題庫題開始時（A10）
  prompt_text   text check (char_length(prompt_text) between 1 and 500),  -- 家教的題目文字（A10）
  problem_kind  text check (problem_kind ~ '^[a-z_]{1,20}$'),             -- 原型題型：frac／lin／int／gcd
  task_id       uuid references public.tasks(id) on delete set null,
  hint_count    smallint not null default 0 check (hint_count between 0 and 100),   -- A10
  final_level   public.mastery_level,       -- 教學結束時的理解程度
  is_demo       boolean not null default false,
  started_at    timestamptz not null default now(),
  ended_at      timestamptz,
  unique (id, student_id),                  -- 供複合外鍵使用（B1）
  check (ended_at is null or ended_at >= started_at),
  check (status = '進行中' or ended_at is not null),
  check (kind <> 'lesson' or prompt_text is not null or question_id is not null),
  check (final_level is null or kind = 'lesson'),
  check (mode is null or kind = 'bank'),
  check (task_id is null or mode = 'task')
);

-- 家教教學的每一步（保留原型的教學紀錄：引導、回答、錯誤觀念、提示）
create table public.lesson_steps (
  id            bigint generated always as identity primary key,
  session_id    uuid not null,
  student_id    uuid not null references public.students(id) on delete cascade,
  step_no       smallint not null check (step_no between 1 and 200),
  step_label    text,
  engine_said   text not null,
  student_said  text,
  is_correct    boolean,
  error_type_id text references public.error_types(id),
  misconception text check (char_length(misconception) <= 200),   -- B16
  is_hint       boolean not null default false,
  hint_level    smallint not null default 0 check (hint_level between 0 and 3),  -- B6
  created_at    timestamptz not null default now(),
  foreign key (session_id, student_id)
    references public.learning_sessions (id, student_id) on delete cascade,      -- B1
  unique (session_id, step_no),
  check (is_correct is distinct from true or error_type_id is null)              -- B3
);

-- ★ 唯一的作答紀錄來源
create table public.attempts (
  id              bigint generated always as identity primary key,
  student_id      uuid not null references public.students(id) on delete cascade,
  subject_id      text not null references public.subjects(id),
  grade_at_time   smallint not null references public.grades(id),
  source          public.session_kind not null,                   -- A9：題庫／練習／家教
  question_id     uuid references public.questions(id) on delete set null,
  session_id      uuid,
  item_snapshot   jsonb check (item_snapshot is null or jsonb_typeof(item_snapshot) = 'object'),  -- A8：自動產生的變化題
  answer          jsonb not null,
  is_correct      boolean not null,
  error_type_id   text references public.error_types(id),
  feedback        text check (char_length(feedback) <= 500),     -- B16：當下給學生的回饋
  try_no          smallint not null default 1 check (try_no between 1 and 20),          -- B6
  hint_level_used smallint not null default 0 check (hint_level_used between 0 and 3), -- B6
  duration_sec    int check (duration_sec between 0 and 86400),                         -- B6
  engine_version  text not null,
  is_demo         boolean not null default false,
  created_at      timestamptz not null default now(),
  foreign key (session_id, student_id)
    references public.learning_sessions (id, student_id) on delete set null (session_id),  -- B1
  check (question_id is not null or item_snapshot is not null),                            -- A8
  check ((is_correct and error_type_id is null) or (not is_correct and error_type_id is not null))  -- B3
);

create table public.attempt_kp_results (
  attempt_id bigint not null references public.attempts(id) on delete cascade,
  kp_id      text not null references public.knowledge_points(id),
  is_correct boolean not null,
  primary key (attempt_id, kp_id)
);

create table public.kp_mastery (
  student_id       uuid not null references public.students(id) on delete cascade,
  kp_id            text not null references public.knowledge_points(id),
  level            public.mastery_level not null default '尚無紀錄',
  attempts_n       int not null default 0 check (attempts_n >= 0),
  correct_n        int not null default 0 check (correct_n between 0 and attempts_n),
  distinct_correct int not null default 0 check (distinct_correct between 0 and correct_n),
  streak           int not null default 0 check (streak between 0 and attempts_n),
  last_attempt_at  timestamptz,
  review_due_at    timestamptz,
  updated_at       timestamptz not null default now(),
  primary key (student_id, kp_id)
);

create table public.study_minutes (
  student_id    uuid not null references public.students(id) on delete cascade,
  subject_id    text not null references public.subjects(id),
  day           date not null,
  is_demo       boolean not null default false,
  grade_at_time smallint not null references public.grades(id),   -- A12
  minutes       numeric(6,1) not null default 0 check (minutes between 0 and 1440),  -- B6
  primary key (student_id, subject_id, day, is_demo)
);

create table public.notification_prefs (
  parent_id     uuid primary key references public.profiles(id) on delete cascade,
  weekly_report boolean not null default true,
  new_weakness  boolean not null default true,
  idle_3days    boolean not null default false,
  updated_at    timestamptz not null default now()
);

-- =====================================================================
-- 第 5 部分：稽核紀錄（不可修改、不可刪除）
-- =====================================================================

create table public.audit_log (
  id           bigint generated always as identity primary key,
  actor_id     uuid,                -- 不設外鍵：操作者刪除帳號後紀錄仍保留（B9）
  actor_role   text not null,       -- 當時的角色快照：admin／editor／parent／student，或 service_role／owner
  db_role      text not null,       -- 資料庫連線角色：authenticated／service_role／postgres
  action       text not null check (action in (
                 'insert', 'update', 'delete',                     -- 資料異動（觸發器自動寫入）
                 'view', 'export', 'list_users',                   -- 管理員查看、匯出、列出帳號
                 'role_change', 'bootstrap_admin', 'delete_account')),
  target_table text,
  target_id    text,
  student_id   uuid,                -- 與哪位學生有關（方便日後依學生查詢）
  reason       text,                -- 管理員操作的理由
  detail       jsonb,
  created_at   timestamptz not null default now()
);

-- 報表用檢視（呼叫者權限，學生只看得到已發布題目）
create view public.question_catalog with (security_invoker = true) as
select q.id, q.code, u.grade_id, u.subject_id, u.term, u.chapter_no, u.name as unit_name,
       q.difficulty, q.answer_kind, q.status
from public.questions q join public.units u on u.id = q.unit_id;

-- =====================================================================
-- 第 6 部分：索引（A13：外鍵與 RLS 常用欄位）
-- =====================================================================

create index subjects_parent_idx           on public.subjects (parent_id);
create index units_subject_idx             on public.units (subject_id, grade_id, term);
create index units_edition_idx             on public.units (edition_id);
create index kp_subject_grade_idx          on public.knowledge_points (subject_id, grade_id);
create index kp_grade_idx                  on public.knowledge_points (grade_id);
create index kp_next_idx                   on public.knowledge_points (next_kp_id);
create index ukp_kp_idx                    on public.unit_knowledge_points (kp_id);
create index error_types_subject_idx       on public.error_types (subject_id);
create index questions_unit_status_idx     on public.questions (unit_id, status);
create index questions_author_idx          on public.questions (author_id);
create index questions_reviewer_idx        on public.questions (reviewer_id);
create index question_kps_kp_idx           on public.question_kps (kp_id);
create index qwa_question_idx              on public.question_wrong_answers (question_id);
create index qwa_error_idx                 on public.question_wrong_answers (error_type_id);
create index hints_question_idx            on public.hints (question_id);
create index hints_kp_idx                  on public.hints (kp_id);
create index hints_error_idx               on public.hints (error_type_id);
create index students_grade_idx            on public.students (grade_id);
create index students_created_by_idx       on public.students (created_by);
create index psl_student_idx               on public.parent_student_links (student_id);
create index consents_parent_idx           on public.guardian_consents (parent_id);
create index consents_student_idx          on public.guardian_consents (student_id);
create index link_codes_student_idx        on public.link_codes (student_id);
create index link_codes_created_by_idx     on public.link_codes (created_by);
create index tasks_student_status_idx      on public.tasks (student_id, status);
create index tasks_subject_idx             on public.tasks (subject_id);
create index tasks_kp_idx                  on public.tasks (kp_id);
create index tasks_assigned_by_idx         on public.tasks (assigned_by);
create index sessions_student_time_idx     on public.learning_sessions (student_id, subject_id, started_at desc);
create index sessions_subject_idx          on public.learning_sessions (subject_id);
create index sessions_grade_idx            on public.learning_sessions (grade_at_time);
create index sessions_kp_idx               on public.learning_sessions (kp_id);
create index sessions_question_idx         on public.learning_sessions (question_id);
create index sessions_task_idx             on public.learning_sessions (task_id);
create index lesson_steps_session_idx      on public.lesson_steps (session_id, student_id);
create index lesson_steps_student_idx      on public.lesson_steps (student_id);
create index lesson_steps_error_idx        on public.lesson_steps (error_type_id);
create index attempts_student_subject_time on public.attempts (student_id, subject_id, created_at desc);
create index attempts_subject_idx          on public.attempts (subject_id);
create index attempts_grade_idx            on public.attempts (grade_at_time);
create index attempts_question_idx         on public.attempts (question_id);
create index attempts_session_idx          on public.attempts (session_id, student_id);
create index attempts_error_idx            on public.attempts (error_type_id);
create index akr_kp_idx                    on public.attempt_kp_results (kp_id);
create index kp_mastery_kp_idx             on public.kp_mastery (kp_id);
create index study_minutes_subject_idx     on public.study_minutes (subject_id);
create index study_minutes_grade_idx       on public.study_minutes (grade_at_time);
create index audit_created_idx             on public.audit_log (created_at);
create index audit_target_idx              on public.audit_log (target_table, target_id);
create index audit_student_idx             on public.audit_log (student_id);
create index audit_actor_idx               on public.audit_log (actor_id);

-- =====================================================================
-- 第 7 部分：權限輔助函式（private，search_path 為空、全部寫完整名稱，B11）
-- =====================================================================

create or replace function private.my_role() returns public.user_role
language sql stable security definer set search_path = '' as $$
  select p.role from public.profiles p
  where p.id = (select auth.uid()) and p.deleted_at is null;
$$;

create or replace function private.is_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(private.my_role() = 'admin', false);
$$;

-- 已啟用綁定、且家長帳號不在刪除中（B7）
create or replace function private.is_parent_of(sid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.parent_student_links l
    join public.profiles p on p.id = l.parent_id
    where l.parent_id = (select auth.uid()) and l.student_id = sid
      and l.status = 'active' and p.role = 'parent' and p.deleted_at is null);
$$;

create or replace function private.can_view_student(sid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select (sid = (select auth.uid()) and private.my_role() = 'student')
      or private.is_parent_of(sid);
$$;

-- 第一版：只有管理員可以編題（A3～A5）。完整版（第二階段）會換成「管理員或負責該科的編輯」。
create or replace function private.can_edit_subject(sub text) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_admin();
$$;

create or replace function private.unit_subject(uid uuid) returns text
language sql stable security definer set search_path = '' as $$
  select u.subject_id from public.units u where u.id = uid;
$$;

create or replace function private.kp_subject(k text) returns text
language sql stable security definer set search_path = '' as $$
  select k2.subject_id from public.knowledge_points k2 where k2.id = k;
$$;

create or replace function private.question_subject(qid uuid) returns text
language sql stable security definer set search_path = '' as $$
  select u.subject_id from public.questions q join public.units u on u.id = q.unit_id where q.id = qid;
$$;

-- 題目的附屬資料（答案、錯誤答案、提示、知識點）可否修改：
-- 管理員可以；其他人只有在題目仍是草稿／審核中、且負責該科時可以（已發布的題目只有管理員能動）
create or replace function private.question_editable(qid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_admin() or exists (
    select 1 from public.questions q join public.units u on u.id = q.unit_id
    where q.id = qid and q.status in ('draft', 'review') and private.can_edit_subject(u.subject_id));
$$;

-- 題目是否看得到（已發布，或可編輯）
create or replace function private.question_visible(qid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.questions q where q.id = qid and q.status = 'published')
      or private.question_editable(qid);
$$;

create or replace function private.hint_editable(qid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select case when qid is null then private.is_admin() else private.question_editable(qid) end;
$$;

-- =====================================================================
-- 第 8 部分：稽核（A6）
-- =====================================================================

create or replace function private.actor_role_label() returns text
language sql stable security definer set search_path = '' as $$
  select coalesce(private.my_role()::text,
                  nullif(current_setting('role', true), 'none'),
                  'owner');
$$;

create or replace function private.write_audit(
  p_action text, p_table text, p_target text, p_student uuid, p_reason text, p_detail jsonb)
returns void
language sql volatile security definer set search_path = '' as $$
  insert into public.audit_log (actor_id, actor_role, db_role, action, target_table, target_id,
                                student_id, reason, detail)
  values ((select auth.uid()), private.actor_role_label(),
          coalesce(nullif(current_setting('role', true), 'none'), session_user::text),
          p_action, p_table, p_target, p_student, p_reason, p_detail);
$$;

-- 資料異動稽核觸發器
--   full：記錄異動前後內容（去除姓名、頭像文字）
--   meta：只記錄「誰、何時、改了哪些欄位」，不記錄作答內容
--   刪除學生帳號時連帶刪除的學習紀錄不逐筆記錄（上層已記錄）
create or replace function private.audit_row() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  mode  text := coalesce(tg_argv[0], 'full');
  r_old jsonb := case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end;
  r_new jsonb := case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end;
  r     jsonb := coalesce(r_new, r_old);
  sid   uuid;
  tid   text;
  det   jsonb;
begin
  sid := case when tg_table_name in ('students') then (r->>'id')::uuid
              when r ? 'student_id' then (r->>'student_id')::uuid end;
  -- 刪除學生帳號時連帶刪除的紀錄：上層 profiles 的刪除與 delete_account 已經記錄，不逐筆記錄
  if tg_op = 'DELETE' and sid is not null and (
       (tg_table_name = 'students' and not exists (select 1 from public.profiles p where p.id = sid))
    or (tg_table_name <> 'students' and not exists (select 1 from public.students s where s.id = sid))) then
    return null;
  end if;
  tid := coalesce(r->>'id', r->>'question_id', r->>'attempt_id', r->>'unit_id',
                  r->>'parent_id', r->>'editor_id', r->>'kp_id', r->>'student_id', r->>'grade_id');
  if mode = 'meta' then
    if tg_op = 'UPDATE' then
      select jsonb_build_object('changed_columns', coalesce(jsonb_agg(n.key order by n.key), '[]'))
        into det
        from jsonb_each(r_new) n
       where n.value is distinct from r_old->n.key;
    else
      det := jsonb_build_object('deleted', true);
    end if;
  else
    det := jsonb_strip_nulls(jsonb_build_object(
             'old', r_old - 'display_name' - 'avatar_char',
             'new', r_new - 'display_name' - 'avatar_char'));
  end if;
  perform private.write_audit(lower(tg_op), tg_table_name, tid, sid, null, det);
  return null;
end $$;

-- 稽核紀錄不可修改、不可刪除、不可清空（連資料表擁有者的一般操作也會被擋）
create or replace function private.audit_log_immutable() returns trigger
language plpgsql set search_path = '' as $$
begin
  raise exception '稽核紀錄不可修改或刪除' using errcode = '42501';
end $$;

create trigger audit_log_no_update_delete before update or delete on public.audit_log
  for each row execute function private.audit_log_immutable();
create trigger audit_log_no_truncate before truncate on public.audit_log
  for each statement execute function private.audit_log_immutable();

-- =====================================================================
-- 第 9 部分：角色保護與新帳號（A1）
-- =====================================================================

-- 角色只能由資料表擁有者（也就是下方 admin_* 安全函式，或在 Supabase SQL Editor 手動執行）變更。
-- 一般使用者、家長、學生，甚至持有 service_role 的伺服器程式，都不能直接改角色或建立管理員。
create or replace function private.profiles_guard() returns trigger
language plpgsql set search_path = '' as $$
declare
  is_owner boolean := current_user = (select pg_catalog.pg_get_userbyid(c.relowner)
                                        from pg_catalog.pg_class c where c.oid = tg_relid);
begin
  if tg_op = 'INSERT' then
    if new.role in ('admin', 'editor') and not is_owner then
      raise exception '不可直接建立管理員或編輯帳號' using errcode = '42501';
    end if;
    if new.deleted_at is not null then
      raise exception '新帳號不可帶刪除標記' using errcode = '22023';
    end if;
  elsif tg_op = 'UPDATE' then
    if new.id <> old.id then
      raise exception '帳號編號不可變更' using errcode = '42501';
    end if;
    if new.role <> old.role and not is_owner then
      raise exception '角色只能由管理員透過安全流程變更' using errcode = '42501';
    end if;
  end if;
  return new;
end $$;

create trigger profiles_guard before insert or update on public.profiles
  for each row execute function private.profiles_guard();

-- 註冊時自動建立 profile。
-- 角色絕不採用使用者自己填寫的 raw_user_meta_data；
-- 只有伺服器用 service_role 建立孩子帳號時，才會在 raw_app_meta_data 設定 silu_role = 'student'。
create or replace function private.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  r    public.user_role := case when new.raw_app_meta_data->>'silu_role' = 'student'
                                then 'student' else 'parent' end;
  name text := left(coalesce(nullif(btrim(new.raw_user_meta_data->>'display_name'), ''), '新使用者'), 20);
begin
  insert into public.profiles (id, role, display_name) values (new.id, r, name);
  return new;
end $$;

create trigger on_auth_user_created after insert on auth.users
  for each row execute function private.handle_new_user();

-- =====================================================================
-- 第 10 部分：資料一致性觸發器（B2、B4 等）
-- =====================================================================

create or replace function private.check_consistency() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  s text; k text; st public.session_kind;
begin
  case tg_table_name
  when 'unit_knowledge_points' then
    if private.kp_subject(new.kp_id) <> private.unit_subject(new.unit_id) then
      raise exception '知識點與單元的科目不同' using errcode = '23514';
    end if;
  when 'questions' then
    if (select u.edition_id from public.units u where u.id = new.unit_id) <> 'generic' then
      raise exception '題目必須掛在平台標準版本（generic）的單元上' using errcode = '23514';
    end if;
  when 'question_kps' then
    if private.kp_subject(new.kp_id) <> private.question_subject(new.question_id) then
      raise exception '知識點與題目的科目不同' using errcode = '23514';
    end if;
  when 'question_wrong_answers' then
    s := (select e.subject_id from public.error_types e where e.id = new.error_type_id);
    if s is not null and s <> private.question_subject(new.question_id) then
      raise exception '錯誤類型與題目的科目不同' using errcode = '23514';
    end if;
  when 'students' then
    if (select p.role from public.profiles p where p.id = new.id) <> 'student' then
      raise exception '學生資料只能建立在學生帳號上' using errcode = '23514';
    end if;
  when 'parent_student_links' then
    if (select p.role from public.profiles p where p.id = new.parent_id) <> 'parent' then
      raise exception '只有家長帳號可以綁定孩子' using errcode = '23514';
    end if;
  when 'tasks' then
    if new.kp_id is not null and private.kp_subject(new.kp_id) <> new.subject_id then
      raise exception '指派的知識點與科目不同' using errcode = '23514';
    end if;
  when 'learning_sessions' then
    if new.kp_id is not null and private.kp_subject(new.kp_id) <> new.subject_id then
      raise exception '知識點與活動科目不同' using errcode = '23514';
    end if;
    if new.question_id is not null and private.question_subject(new.question_id) <> new.subject_id then
      raise exception '題目與活動科目不同' using errcode = '23514';
    end if;
    if new.task_id is not null and
       (select t.student_id from public.tasks t where t.id = new.task_id) <> new.student_id then
      raise exception '任務不屬於這位學生' using errcode = '23514';
    end if;
  when 'attempts' then
    if new.question_id is not null and private.question_subject(new.question_id) <> new.subject_id then
      raise exception '作答科目與題目科目不同' using errcode = '23514';
    end if;
    if new.session_id is not null then
      select ls.subject_id, ls.kind into s, st from public.learning_sessions ls where ls.id = new.session_id;
      if s <> new.subject_id then
        raise exception '作答科目與學習活動科目不同' using errcode = '23514';
      end if;
      if st <> new.source then
        raise exception '作答來源與學習活動種類不同' using errcode = '23514';
      end if;
    end if;
    s := (select e.subject_id from public.error_types e where e.id = new.error_type_id);
    if s is not null and s <> new.subject_id then
      raise exception '錯誤類型與作答科目不同' using errcode = '23514';
    end if;
  when 'attempt_kp_results' then
    if private.kp_subject(new.kp_id) <> (select a.subject_id from public.attempts a where a.id = new.attempt_id) then
      raise exception '知識點與作答科目不同' using errcode = '23514';
    end if;
  when 'kp_mastery', 'study_minutes' then
    null;
  else
    null;
  end case;
  return new;
end $$;

do $$
declare t text;
begin
  foreach t in array array['unit_knowledge_points','questions','question_kps','question_wrong_answers',
    'students','parent_student_links','tasks','learning_sessions','attempts','attempt_kp_results']
  loop
    execute format('create trigger %I before insert or update on public.%I
                    for each row execute function private.check_consistency()', t || '_consistency', t);
  end loop;
end $$;

-- updated_at 自動更新（B14）；題目發布時間與版本號
create or replace function private.touch_updated_at() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;

create or replace function private.questions_versioning() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.status = 'published' and (tg_op = 'INSERT' or old.status <> 'published') then
    new.published_at := now();
  end if;
  if tg_op = 'UPDATE' and (new.stem, new.choices, new.difficulty, new.answer_kind, new.media)
                          is distinct from (old.stem, old.choices, old.difficulty, old.answer_kind, old.media) then
    new.version := old.version + 1;
  end if;
  return new;
end $$;

create trigger questions_touch before update on public.questions
  for each row execute function private.touch_updated_at();
create trigger questions_versioning before insert or update on public.questions
  for each row execute function private.questions_versioning();
create trigger kp_mastery_touch before update on public.kp_mastery
  for each row execute function private.touch_updated_at();
create trigger notification_prefs_touch before update on public.notification_prefs
  for each row execute function private.touch_updated_at();

-- 掛上稽核觸發器
do $$
declare t text;
begin
  -- 課程、題目、答案、帳號、綁定、同意：完整記錄新增／修改／刪除
  foreach t in array array['grades','subjects','editions','units','knowledge_points','unit_knowledge_points',
    'error_types','questions','question_kps','question_keys','question_wrong_answers','hints',
    'profiles','students','parent_student_links','guardian_consents']
  loop
    execute format('create trigger %I after insert or update or delete on public.%I
                    for each row execute function private.audit_row(''full'')', t || '_audit', t);
  end loop;
  -- 作答與教學紀錄：任何「修改、刪除」都記錄（正常流程只會新增）
  foreach t in array array['attempts','lesson_steps']
  loop
    execute format('create trigger %I after update or delete on public.%I
                    for each row execute function private.audit_row(''meta'')', t || '_audit', t);
  end loop;
  -- 掌握程度、學習時間、活動、任務、知識點結果：記錄刪除（正常會頻繁更新，不逐筆記錄）
  foreach t in array array['learning_sessions','kp_mastery','study_minutes','tasks','attempt_kp_results']
  loop
    execute format('create trigger %I after delete on public.%I
                    for each row execute function private.audit_row(''meta'')', t || '_audit', t);
  end loop;
end $$;

-- =====================================================================
-- 第 11 部分：管理員安全函式（唯一能看、匯出、刪除學生資料與變更角色的路徑，全部寫入稽核）
-- =====================================================================

create or replace function private.require_admin(p_reason text) returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_admin() then
    raise exception '需要管理員權限' using errcode = '42501';
  end if;
  if p_reason is null or char_length(btrim(p_reason)) < 5 then
    raise exception '請填寫操作理由（至少 5 個字）' using errcode = '22023';
  end if;
end $$;

-- 初次建立管理員：只能在「系統內還沒有任何管理員」時，由資料庫擁有者在 Supabase SQL Editor 執行一次。
-- 對外 API（anon、authenticated、service_role）都不能呼叫。
--   select public.admin_bootstrap('<註冊後的使用者 UUID>', '平台初始管理員');
create or replace function public.admin_bootstrap(p_target uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare old_role public.user_role;
begin
  if exists (select 1 from public.profiles where role = 'admin' and deleted_at is null) then
    raise exception '已有管理員，請改由管理員使用 admin_set_role' using errcode = '42501';
  end if;
  if p_reason is null or char_length(btrim(p_reason)) < 5 then
    raise exception '請填寫理由（至少 5 個字）' using errcode = '22023';
  end if;
  select role into old_role from public.profiles where id = p_target and deleted_at is null;
  if old_role is null then
    raise exception '找不到這個帳號' using errcode = 'P0002';
  end if;
  if old_role = 'student' then
    raise exception '學生帳號不可成為管理員' using errcode = '42501';
  end if;
  update public.profiles set role = 'admin' where id = p_target;
  perform private.write_audit('bootstrap_admin', 'profiles', p_target::text, null, p_reason,
                              jsonb_build_object('from', old_role, 'to', 'admin'));
end $$;

-- 管理員變更他人角色（家長 ↔ 編輯 ↔ 管理員）。不能改自己、不能改學生、不能把人改成學生。
create or replace function public.admin_set_role(p_target uuid, p_role public.user_role, p_reason text)
returns void
language plpgsql security definer set search_path = '' as $$
declare old_role public.user_role;
begin
  perform private.require_admin(p_reason);
  if p_target = (select auth.uid()) then
    raise exception '不能變更自己的角色' using errcode = '42501';
  end if;
  select role into old_role from public.profiles where id = p_target and deleted_at is null;
  if old_role is null then
    raise exception '找不到這個帳號' using errcode = 'P0002';
  end if;
  if old_role = 'student' or p_role = 'student' then
    raise exception '學生帳號的角色不可變更，也不可把其他帳號改成學生' using errcode = '42501';
  end if;
  update public.profiles set role = p_role where id = p_target;
  perform private.write_audit('role_change', 'profiles', p_target::text, null, p_reason,
                              jsonb_build_object('from', old_role, 'to', p_role));
end $$;

create or replace function public.admin_list_users(p_reason text)
returns table (id uuid, role public.user_role, display_name text, created_at timestamptz, deleted_at timestamptz)
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_admin(p_reason);
  perform private.write_audit('list_users', 'profiles', null, null, p_reason, null);
  return query select p.id, p.role, p.display_name, p.created_at, p.deleted_at
                 from public.profiles p order by p.created_at;
end $$;

-- 查看學生摘要（不含作答內容）
create or replace function public.admin_view_student(p_student uuid, p_reason text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare res jsonb;
begin
  perform private.require_admin(p_reason);
  if not exists (select 1 from public.students where id = p_student) then
    raise exception '找不到這位學生' using errcode = 'P0002';
  end if;
  perform private.write_audit('view', 'students', p_student::text, p_student, p_reason, null);
  select jsonb_build_object(
    'student', (select jsonb_build_object('id', s.id, 'display_name', p.display_name, 'grade_id', s.grade_id,
                                          'created_at', s.created_at)
                  from public.students s join public.profiles p on p.id = s.id where s.id = p_student),
    'mastery', (select coalesce(jsonb_agg(to_jsonb(m) order by m.kp_id), '[]')
                  from public.kp_mastery m where m.student_id = p_student),
    'recent_attempts', (select coalesce(jsonb_agg(to_jsonb(a) - 'answer' - 'item_snapshot' order by a.created_at desc), '[]')
                          from (select * from public.attempts where student_id = p_student
                                order by created_at desc limit 50) a))
    into res;
  return res;
end $$;

-- 匯出學生完整資料（家長行使資料可攜權時使用）
create or replace function public.admin_export_student(p_student uuid, p_reason text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare res jsonb;
begin
  perform private.require_admin(p_reason);
  if not exists (select 1 from public.students where id = p_student) then
    raise exception '找不到這位學生' using errcode = 'P0002';
  end if;
  perform private.write_audit('export', 'students', p_student::text, p_student, p_reason, null);
  select jsonb_build_object(
    'student',  (select to_jsonb(s) from public.students s where s.id = p_student),
    'profile',  (select to_jsonb(p) from public.profiles p where p.id = p_student),
    'sessions', (select coalesce(jsonb_agg(to_jsonb(x)), '[]') from public.learning_sessions x where x.student_id = p_student),
    'steps',    (select coalesce(jsonb_agg(to_jsonb(x)), '[]') from public.lesson_steps x where x.student_id = p_student),
    'attempts', (select coalesce(jsonb_agg(to_jsonb(x)), '[]') from public.attempts x where x.student_id = p_student),
    'mastery',  (select coalesce(jsonb_agg(to_jsonb(x)), '[]') from public.kp_mastery x where x.student_id = p_student),
    'minutes',  (select coalesce(jsonb_agg(to_jsonb(x)), '[]') from public.study_minutes x where x.student_id = p_student),
    'tasks',    (select coalesce(jsonb_agg(to_jsonb(x)), '[]') from public.tasks x where x.student_id = p_student))
    into res;
  return res;
end $$;

-- 刪除學生帳號資料（先寫稽核，再刪除；登入帳號本身由伺服器以 Admin API 刪除）
create or replace function public.admin_delete_student(p_student uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_admin(p_reason);
  if not exists (select 1 from public.students where id = p_student) then
    raise exception '找不到這位學生' using errcode = 'P0002';
  end if;
  perform private.write_audit('delete_account', 'students', p_student::text, p_student, p_reason,
    jsonb_build_object('attempts', (select count(*) from public.attempts where student_id = p_student)));
  delete from public.profiles where id = p_student;
end $$;

-- =====================================================================
-- 第 12 部分：資料列層級安全（RLS）政策（B13：名稱可讀）
-- =====================================================================

do $$
declare t text;
begin
  foreach t in array array['grades','subjects','editions','units','knowledge_points','unit_knowledge_points',
    'error_types','questions','question_kps','question_keys','question_wrong_answers','hints',
    'profiles','students','parent_student_links','guardian_consents','link_codes',
    'tasks','learning_sessions','lesson_steps','attempts','attempt_kp_results','kp_mastery',
    'study_minutes','notification_prefs','audit_log']
  loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

-- 課程骨架：登入者可讀；只有管理員可寫
do $$
declare t text;
begin
  foreach t in array array['grades','subjects','editions','units','knowledge_points','unit_knowledge_points','error_types']
  loop
    execute format('create policy %I on public.%I for select to authenticated using (true)', t || '_select_signed_in', t);
    execute format('create policy %I on public.%I for all to authenticated
                    using ((select private.is_admin())) with check ((select private.is_admin()))', t || '_write_admin', t);
  end loop;
end $$;

-- 題目：學生只讀已發布；只有管理員能發布、能修改已發布題目（A3）
create policy questions_select_published_or_editor on public.questions for select to authenticated
  using (status = 'published' or private.can_edit_subject(private.unit_subject(unit_id)));
create policy questions_insert_editor on public.questions for insert to authenticated
  with check (private.can_edit_subject(private.unit_subject(unit_id))
              and (status in ('draft', 'review') or (select private.is_admin())));
create policy questions_update_draft_or_admin on public.questions for update to authenticated
  using ((select private.is_admin())
         or (status in ('draft', 'review') and private.can_edit_subject(private.unit_subject(unit_id))))
  with check (private.can_edit_subject(private.unit_subject(unit_id))
              and (status in ('draft', 'review') or (select private.is_admin())));
create policy questions_delete_draft_or_admin on public.questions for delete to authenticated
  using ((select private.is_admin())
         or (status in ('draft', 'review') and private.can_edit_subject(private.unit_subject(unit_id))));

-- 題目知識點：看得到題目就看得到；可編輯題目才可改
create policy question_kps_select_visible on public.question_kps for select to authenticated
  using (private.question_visible(question_id));
create policy question_kps_write_editable on public.question_kps for all to authenticated
  using (private.question_editable(question_id)) with check (private.question_editable(question_id));

-- 答案、錯誤答案、提示：學生與家長完全讀不到（A4），由伺服器取用
create policy question_keys_all_editable on public.question_keys for all to authenticated
  using (private.question_editable(question_id)) with check (private.question_editable(question_id));
create policy qwa_all_editable on public.question_wrong_answers for all to authenticated
  using (private.question_editable(question_id)) with check (private.question_editable(question_id));
create policy hints_all_editable on public.hints for all to authenticated
  using (private.hint_editable(question_id)) with check (private.hint_editable(question_id));

-- 帳號：本人與已綁定家長可讀；本人只能改顯示名稱（欄位權限見第 13 部分）
create policy profiles_select_self_or_parent on public.profiles for select to authenticated
  using (id = (select auth.uid()) or private.is_parent_of(id));
create policy profiles_update_self on public.profiles for update to authenticated
  using (id = (select auth.uid()) and deleted_at is null) with check (id = (select auth.uid()));

create policy students_select_self_or_parent on public.students for select to authenticated
  using (private.can_view_student(id));
create policy students_update_parent on public.students for update to authenticated
  using (private.is_parent_of(id)) with check (private.is_parent_of(id));

create policy psl_select_own on public.parent_student_links for select to authenticated
  using (parent_id = (select auth.uid()) or student_id = (select auth.uid()));
-- 綁定、同意、綁定碼的建立與啟用：只由伺服器在同一個交易中完成（B18），使用者沒有寫入政策
create policy consents_select_parent on public.guardian_consents for select to authenticated
  using (parent_id = (select auth.uid()));
-- link_codes：沒有任何政策 → 使用者完全無法存取

-- 學習紀錄：本人與已綁定家長只能讀；寫入一律經伺服器（學生、家長都不能改成績）
create policy sessions_select_self_or_parent on public.learning_sessions for select to authenticated
  using (private.can_view_student(student_id));
create policy lesson_steps_select_self_or_parent on public.lesson_steps for select to authenticated
  using (private.can_view_student(student_id));
create policy attempts_select_self_or_parent on public.attempts for select to authenticated
  using (private.can_view_student(student_id));
create policy akr_select_self_or_parent on public.attempt_kp_results for select to authenticated
  using (exists (select 1 from public.attempts a
                 where a.id = attempt_id and private.can_view_student(a.student_id)));
create policy kp_mastery_select_self_or_parent on public.kp_mastery for select to authenticated
  using (private.can_view_student(student_id));
create policy study_minutes_select_self_or_parent on public.study_minutes for select to authenticated
  using (private.can_view_student(student_id));

-- 家長指派練習：家長可新增、修改、取消；完成狀態由伺服器寫入
create policy tasks_select_self_or_parent on public.tasks for select to authenticated
  using (private.can_view_student(student_id));
create policy tasks_insert_parent on public.tasks for insert to authenticated
  with check (private.is_parent_of(student_id) and assigned_by = (select auth.uid())
              and status = 'todo' and completed_at is null);
create policy tasks_update_parent on public.tasks for update to authenticated
  using (private.is_parent_of(student_id) and status = 'todo')
  with check (private.is_parent_of(student_id) and status in ('todo', 'cancelled'));

create policy notification_prefs_own_parent on public.notification_prefs for all to authenticated
  using (parent_id = (select auth.uid()))
  with check (parent_id = (select auth.uid()) and private.my_role() = 'parent');

-- 稽核紀錄：只有管理員可讀；沒有任何寫入政策
create policy audit_log_select_admin on public.audit_log for select to authenticated
  using ((select private.is_admin()));

-- =====================================================================
-- 第 13 部分：資料表與函式權限（Supabase 預設對 anon、authenticated 全開，這裡全部收回再逐項開放）
-- =====================================================================

revoke all on all tables    in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;
revoke all on all functions in schema public from public, anon, authenticated;
revoke all on all functions in schema private from public, anon, authenticated, service_role;
alter default privileges in schema public revoke all on tables    from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;
alter default privileges in schema private revoke execute on functions from public;

-- RLS 政策會用到的輔助函式：只開放給登入者（anon 不能用）
grant usage on schema private to authenticated;
grant execute on function
  private.my_role(), private.is_admin(), private.is_parent_of(uuid), private.can_view_student(uuid),
  private.can_edit_subject(text), private.unit_subject(uuid), private.kp_subject(text),
  private.question_subject(uuid), private.question_editable(uuid), private.question_visible(uuid),
  private.hint_editable(uuid)
  to authenticated;

-- 登入者：讀取（RLS 再逐列過濾）
grant select on public.grades, public.subjects, public.editions, public.units, public.knowledge_points,
  public.unit_knowledge_points, public.error_types, public.questions, public.question_kps,
  public.question_keys, public.question_wrong_answers, public.hints, public.profiles, public.students,
  public.parent_student_links, public.guardian_consents, public.tasks, public.learning_sessions,
  public.lesson_steps, public.attempts, public.attempt_kp_results, public.kp_mastery,
  public.study_minutes, public.notification_prefs, public.audit_log, public.question_catalog
  to authenticated;

-- 內容管理（RLS 限定管理員；完整版另含負責該科的編輯）
grant insert, update, delete on public.grades, public.subjects, public.editions, public.units,
  public.knowledge_points, public.unit_knowledge_points, public.error_types, public.questions,
  public.question_kps, public.question_keys, public.question_wrong_answers, public.hints
  to authenticated;

-- 帳號：只能改顯示名稱（A1）；家長只能改孩子的年級與頭像文字（A2）
grant update (display_name) on public.profiles to authenticated;
grant update (avatar_char, grade_id) on public.students to authenticated;

-- 家長指派練習
grant insert (student_id, subject_id, kp_id, difficulty, assigned_by, title, question_count, due_date)
  on public.tasks to authenticated;
grant update (title, question_count, due_date, status) on public.tasks to authenticated;

grant insert (parent_id, weekly_report, new_weakness, idle_3days),
      update (weekly_report, new_weakness, idle_3days)
  on public.notification_prefs to authenticated;

-- 管理員安全函式（函式內部再檢查是否為管理員）；admin_bootstrap 不開放給任何 API 角色
grant execute on function public.admin_set_role(uuid, public.user_role, text),
  public.admin_list_users(text), public.admin_view_student(uuid, text),
  public.admin_export_student(uuid, text), public.admin_delete_student(uuid, text)
  to authenticated;
revoke execute on function public.admin_bootstrap(uuid, text) from public, anon, authenticated, service_role;

-- 伺服器（service_role，只放在伺服器環境變數，絕不放前端）：可寫學習紀錄；但不能改寫或刪除稽核紀錄
grant all on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to service_role;
revoke insert, update, delete, truncate on public.audit_log from service_role;
revoke execute on function public.admin_bootstrap(uuid, text) from service_role;

-- =====================================================================
-- 第 14 部分：基本資料（國一數學）
-- =====================================================================

insert into public.grades values (7, '國一'), (8, '國二'), (9, '國三');
insert into public.editions values ('generic', '平台標準順序'), ('hanlin', '翰林'), ('nani', '南一'), ('kangxuan', '康軒');
insert into public.subjects (id, name, parent_id, sort_order, is_active) values
  ('math', '數學', null, 1, true),
  ('english', '英文', null, 2, false),
  ('chinese', '國文', null, 3, false),
  ('science', '自然', null, 4, false),
  ('social', '社會', null, 5, false);
insert into public.subjects (id, name, parent_id, sort_order, is_active) values
  ('science.bio', '生物', 'science', 1, false),
  ('science.phy', '理化', 'science', 2, false),
  ('science.earth', '地球科學', 'science', 3, false),
  ('social.history', '歷史', 'social', 1, false),
  ('social.geo', '地理', 'social', 2, false),
  ('social.civics', '公民', 'social', 3, false);

-- 錯誤類型：文字取自國一數學原型（QB_ERR 與 ERR_PARENT）
insert into public.error_types (id, subject_id, code, name, student_hint, parent_tip) values
  ('any.E0', null, 'E0', '尚待確認',
   '這個答案無法對應到已知的錯誤類型，系統不猜測原因。請把算式寫出來，或請老師一起看。', null),
  ('math.E1', 'math', 'E1', '分子與分母直接相加',
   '分母代表「切成幾等份」，份的大小不同就不能直接相加。先通分，只有分子相加，分母不變。',
   '請孩子用「披薩切片」說明為什麼 1/2 + 1/3 不等於 2/5。'),
  ('math.E2', 'math', 'E2', '找錯公分母',
   '公分母必須同時是兩個分母的倍數。先列出兩個分母的倍數，找出最小的共同倍數。',
   '請孩子先說出兩個分母的倍數，再找出共同的最小倍數。'),
  ('math.E3', 'math', 'E3', '通分計算錯誤',
   '擴分時，分子和分母要「乘」同一個數；分母乘了幾倍，分子也要乘幾倍。',
   '提醒孩子擴分時「分母乘幾，分子也乘幾」，可以請他把乘數寫在旁邊。'),
  ('math.E4', 'math', 'E4', '約分錯誤',
   '約分時分子、分母要「除以同一個數」，而且要除到兩者沒有 1 以外的公因數為止。',
   '寫完答案後，請孩子養成問自己「還能不能再約分？」的習慣。'),
  ('math.E5', 'math', 'E5', '正負號錯誤',
   '先判斷結果的正負號再算數值：減去負數等於加上正數，異號相加看誰的絕對值大。',
   '請孩子先判斷答案是正還是負，再計算數字。'),
  ('math.E6', 'math', 'E6', '計算順序錯誤',
   '四則運算要「先括號、再乘除、後加減」，同一級運算由左往右算。',
   '請孩子在算式上圈出「要先算的部分」再動筆。'),
  ('math.E7', 'math', 'E7', '生活應用題理解錯誤',
   '先圈出題目真正要問的量（剩下？共？每份？），寫出「要算的是＿＿」，再決定用加、減、乘還是除。',
   '請孩子用一句話說出題目在問什麼，再決定用加、減、乘或除。');

-- 國一上學期數學單元（原型的 3 個單元）
insert into public.units (grade_id, subject_id, term, edition_id, chapter_no, name) values
  (7, 'math', 1, 'generic', 1, '整數的運算'),
  (7, 'math', 1, 'generic', 2, '分數的運算'),
  (7, 'math', 1, 'generic', 3, '一元一次方程式');

-- 知識點：原型的 13 個觀念＋家長中心 6 項技能
insert into public.knowledge_points (id, subject_id, grade_id, name, sort_order) values
  ('math.7.int.addsub',     'math', 7, '整數加減', 1),
  ('math.7.int.abs',        'math', 7, '絕對值', 2),
  ('math.7.int.numline',    'math', 7, '數線與距離', 3),
  ('math.7.int.power',      'math', 7, '乘方運算', 4),
  ('math.7.int.sci',        'math', 7, '科學記號', 5),
  ('math.7.factor.prime',   'math', 7, '質數與因數', 11),
  ('math.7.factor.pf',      'math', 7, '質因數分解', 12),
  ('math.7.factor.gcdlcm',  'math', 7, '公因數與公倍數', 13),
  ('math.7.frac.word',      'math', 7, '生活應用題', 20),
  ('math.7.frac.mixed',     'math', 7, '分數混合運算', 19),
  ('math.7.frac.reduce',    'math', 7, '約分', 14),
  ('math.7.frac.common',    'math', 7, '通分', 15),
  ('math.7.frac.add',       'math', 7, '分數加法', 16),
  ('math.7.frac.sub',       'math', 7, '分數減法', 17),
  ('math.7.frac.addsub',    'math', 7, '分數加減', 16),
  ('math.7.frac.muldiv',    'math', 7, '分數乘除', 18),
  ('math.7.eq.linear',      'math', 7, '一元一次方程式', 21),
  ('math.7.eq.distrib',     'math', 7, '分配律', 22),
  ('math.7.eq.model',       'math', 7, '列式與應用', 23);

-- 掌握後的下一步（原型 SK_NEXT）
update public.knowledge_points set next_kp_id = v.nxt
from (values ('math.7.frac.reduce', 'math.7.frac.mixed'),
             ('math.7.frac.common', 'math.7.frac.add'),
             ('math.7.frac.add',    'math.7.frac.mixed'),
             ('math.7.frac.sub',    'math.7.frac.mixed'),
             ('math.7.frac.mixed',  'math.7.frac.word')) v(kp, nxt)
where id = v.kp;

insert into public.unit_knowledge_points (unit_id, kp_id, sort_order)
select u.id, k.id, k.sort_order
from public.knowledge_points k
join public.units u on u.grade_id = 7 and u.subject_id = 'math' and u.term = 1 and u.edition_id = 'generic'
 and u.chapter_no = case split_part(k.id, '.', 3) when 'int' then 1 when 'eq' then 3 else 2 end
where k.grade_id = 7 and k.subject_id = 'math';
-- =====================================================================
-- 第 15 部分（第二階段／未來擴充）：其餘 9 張資料表
-- 第一版 MVP 不建立以下內容；建立時直接在 MVP 資料庫上執行本部分即可。
-- =====================================================================

-- 哪個年級開哪些科目（未來）
create table public.grade_subjects (
  grade_id   smallint not null references public.grades(id),
  subject_id text not null references public.subjects(id),
  primary key (grade_id, subject_id)
);

-- 知識點先備關係，可跨年級（第二階段）；觸發器防止循環（C3）
create table public.kp_prerequisites (
  kp_id          text not null references public.knowledge_points(id) on delete cascade,
  requires_kp_id text not null references public.knowledge_points(id),
  primary key (kp_id, requires_kp_id),
  check (kp_id <> requires_kp_id)
);

-- 補強關聯（第二階段）
create table public.question_remedials (
  id                   uuid primary key default gen_random_uuid(),
  question_id          uuid not null references public.questions(id) on delete cascade,
  error_type_id        text references public.error_types(id),     -- 空值＝任何錯誤
  remedial_question_id uuid references public.questions(id) on delete cascade,
  remedial_kp_id       text references public.knowledge_points(id),
  priority             smallint not null default 1 check (priority between 1 and 9),
  check (remedial_question_id is not null or remedial_kp_id is not null),
  check (remedial_question_id is distinct from question_id),
  unique nulls not distinct (question_id, error_type_id, remedial_question_id, remedial_kp_id)
);

-- 規則型教學腳本（第二階段）：每個知識點只能有一份已發布（C2）；只有管理員能發布（A5）
create table public.lesson_scripts (
  id         uuid primary key default gen_random_uuid(),
  kp_id      text not null references public.knowledge_points(id),
  version    int not null default 1 check (version >= 1),
  script     jsonb not null check (jsonb_typeof(script) = 'object'),
  status     public.content_status not null default 'draft',
  author_id  uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  unique (kp_id, version)
);
create unique index lesson_scripts_one_published on public.lesson_scripts (kp_id) where status = 'published';

-- 引擎參數（第二階段）：可依科目各存一份（C1）
create table public.engine_rules (
  id         uuid primary key default gen_random_uuid(),
  rule_key   text not null check (rule_key ~ '^[a-z_]{1,40}$'),   -- 'mastery'、'recommend'
  subject_id text references public.subjects(id),
  params     jsonb not null check (jsonb_typeof(params) = 'object'),
  version    int not null default 1 check (version >= 1),
  is_active  boolean not null default true,
  unique nulls not distinct (rule_key, subject_id, version)
);
create unique index engine_rules_one_active on public.engine_rules (rule_key, coalesce(subject_id, '')) where is_active;

-- 學生選修科目與教科書版本（未來）
create table public.student_subjects (
  student_id uuid not null references public.students(id) on delete cascade,
  subject_id text not null references public.subjects(id),
  edition_id text not null default 'generic' references public.editions(id),
  is_active  boolean not null default true,
  primary key (student_id, subject_id)
);

-- 編輯負責的科目（未來）
create table public.editor_subjects (
  editor_id  uuid not null references public.profiles(id) on delete cascade,
  subject_id text not null references public.subjects(id),
  primary key (editor_id, subject_id)
);

-- 推薦理由紀錄（第二階段）
create table public.recommendations (
  id                 bigint generated always as identity primary key,
  student_id         uuid not null references public.students(id) on delete cascade,
  subject_id         text not null references public.subjects(id),
  session_id         uuid,
  rule_id            text not null,
  reason             text not null check (char_length(reason) between 1 and 300),
  target_question_id uuid references public.questions(id) on delete set null,
  target_kp_id       text references public.knowledge_points(id),
  created_at         timestamptz not null default now(),
  foreign key (session_id, student_id)
    references public.learning_sessions (id, student_id) on delete set null (session_id)
);

-- 每週報告快照（第二階段）
create table public.weekly_reports (
  id              uuid primary key default gen_random_uuid(),
  student_id      uuid not null references public.students(id) on delete cascade,
  grade_at_time   smallint not null references public.grades(id),
  week_start      date not null check (extract(isodow from week_start) = 1),   -- 週一
  by_subject      jsonb not null check (jsonb_typeof(by_subject) = 'object'),
  data_sufficient boolean not null,
  rules_version   text not null,
  generated_at    timestamptz not null default now(),
  unique (student_id, week_start)
);

create index grade_subjects_subject_idx   on public.grade_subjects (subject_id);
create index kp_prereq_requires_idx       on public.kp_prerequisites (requires_kp_id);
create index remedials_question_idx       on public.question_remedials (question_id);
create index remedials_error_idx          on public.question_remedials (error_type_id);
create index remedials_rq_idx             on public.question_remedials (remedial_question_id);
create index remedials_kp_idx             on public.question_remedials (remedial_kp_id);
create index lesson_scripts_author_idx    on public.lesson_scripts (author_id);
create index engine_rules_subject_idx     on public.engine_rules (subject_id);
create index student_subjects_subject_idx on public.student_subjects (subject_id);
create index student_subjects_edition_idx on public.student_subjects (edition_id);
create index editor_subjects_subject_idx  on public.editor_subjects (subject_id);
create index recommendations_student_idx  on public.recommendations (student_id, created_at desc);
create index recommendations_subject_idx  on public.recommendations (subject_id);
create index recommendations_session_idx  on public.recommendations (session_id, student_id);
create index recommendations_q_idx        on public.recommendations (target_question_id);
create index recommendations_kp_idx       on public.recommendations (target_kp_id);
create index weekly_reports_grade_idx     on public.weekly_reports (grade_at_time);

-- ---------------------------------------------------------------------
-- 一致性與防循環
-- ---------------------------------------------------------------------

create or replace function private.check_consistency_ext() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  case tg_table_name
  when 'kp_prerequisites' then
    if exists (
      with recursive chain(k) as (
        select new.requires_kp_id
        union
        select p.requires_kp_id from public.kp_prerequisites p join chain c on p.kp_id = c.k)
      select 1 from chain where k = new.kp_id) then
      raise exception '先備關係形成循環' using errcode = '23514';
    end if;
  when 'editor_subjects' then
    if (select p.role from public.profiles p where p.id = new.editor_id) <> 'editor' then
      raise exception '只有編輯帳號可以負責科目' using errcode = '23514';
    end if;
  when 'question_remedials' then
    if new.remedial_question_id is not null
       and private.question_subject(new.remedial_question_id) <> private.question_subject(new.question_id) then
      raise exception '補強題目與原題科目不同' using errcode = '23514';
    end if;
  when 'recommendations' then
    if new.target_kp_id is not null and private.kp_subject(new.target_kp_id) <> new.subject_id then
      raise exception '推薦知識點與科目不同' using errcode = '23514';
    end if;
  else
    null;
  end case;
  return new;
end $$;

do $$
declare t text;
begin
  foreach t in array array['kp_prerequisites','editor_subjects','question_remedials','recommendations']
  loop
    execute format('create trigger %I before insert or update on public.%I
                    for each row execute function private.check_consistency_ext()', t || '_consistency', t);
  end loop;
end $$;

create trigger lesson_scripts_touch before update on public.lesson_scripts
  for each row execute function private.touch_updated_at();

-- ---------------------------------------------------------------------
-- 編輯權限：管理員，或負責該科（含上層科目）的編輯。取代第一版「只有管理員」的版本。
-- 編輯仍然只能新增、修改「草稿／審核中」的題目與教學腳本；發布與修改已發布內容只有管理員能做。
-- ---------------------------------------------------------------------
create or replace function private.can_edit_subject(sub text) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_admin()
      or (private.my_role() = 'editor' and exists (
            select 1 from public.editor_subjects e join public.subjects s on s.id = sub
            where e.editor_id = (select auth.uid())
              and (e.subject_id = s.id or e.subject_id = s.parent_id)));
$$;

-- ---------------------------------------------------------------------
-- 稽核
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['grade_subjects','kp_prerequisites','question_remedials','lesson_scripts',
    'engine_rules','student_subjects','editor_subjects']
  loop
    execute format('create trigger %I after insert or update or delete on public.%I
                    for each row execute function private.audit_row(''full'')', t || '_audit', t);
  end loop;
  foreach t in array array['recommendations','weekly_reports']
  loop
    execute format('create trigger %I after delete on public.%I
                    for each row execute function private.audit_row(''meta'')', t || '_audit', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- RLS
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['grade_subjects','kp_prerequisites','question_remedials','lesson_scripts',
    'engine_rules','student_subjects','editor_subjects','recommendations','weekly_reports']
  loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

create policy grade_subjects_select_signed_in on public.grade_subjects for select to authenticated using (true);
create policy grade_subjects_write_admin on public.grade_subjects for all to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
create policy kp_prerequisites_select_signed_in on public.kp_prerequisites for select to authenticated using (true);
create policy kp_prerequisites_write_admin on public.kp_prerequisites for all to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));

create policy remedials_all_editable on public.question_remedials for all to authenticated
  using (private.question_editable(question_id)) with check (private.question_editable(question_id));

create policy lesson_scripts_select_editor on public.lesson_scripts for select to authenticated
  using (private.can_edit_subject(private.kp_subject(kp_id)));
create policy lesson_scripts_insert_editor on public.lesson_scripts for insert to authenticated
  with check (private.can_edit_subject(private.kp_subject(kp_id))
              and (status in ('draft', 'review') or (select private.is_admin())));
create policy lesson_scripts_update_draft_or_admin on public.lesson_scripts for update to authenticated
  using ((select private.is_admin())
         or (status in ('draft', 'review') and private.can_edit_subject(private.kp_subject(kp_id))))
  with check (private.can_edit_subject(private.kp_subject(kp_id))
              and (status in ('draft', 'review') or (select private.is_admin())));
create policy lesson_scripts_delete_draft_or_admin on public.lesson_scripts for delete to authenticated
  using ((select private.is_admin())
         or (status in ('draft', 'review') and private.can_edit_subject(private.kp_subject(kp_id))));

create policy engine_rules_all_admin on public.engine_rules for all to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));

create policy student_subjects_select_self_or_parent on public.student_subjects for select to authenticated
  using (private.can_view_student(student_id));
create policy student_subjects_write_parent on public.student_subjects for all to authenticated
  using (private.is_parent_of(student_id)) with check (private.is_parent_of(student_id));

create policy editor_subjects_select_self_or_admin on public.editor_subjects for select to authenticated
  using (editor_id = (select auth.uid()) or (select private.is_admin()));
create policy editor_subjects_write_admin on public.editor_subjects for all to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));

create policy recommendations_select_self_or_parent on public.recommendations for select to authenticated
  using (private.can_view_student(student_id));
create policy weekly_reports_select_self_or_parent on public.weekly_reports for select to authenticated
  using (private.can_view_student(student_id));

-- ---------------------------------------------------------------------
-- 權限
-- ---------------------------------------------------------------------
revoke all on public.grade_subjects, public.kp_prerequisites, public.question_remedials, public.lesson_scripts,
  public.engine_rules, public.student_subjects, public.editor_subjects, public.recommendations,
  public.weekly_reports from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;
revoke all on function private.check_consistency_ext() from public, anon, authenticated, service_role;
revoke all on function private.can_edit_subject(text) from public, anon, service_role;
grant execute on function private.can_edit_subject(text) to authenticated;

grant select on public.grade_subjects, public.kp_prerequisites, public.question_remedials, public.lesson_scripts,
  public.engine_rules, public.student_subjects, public.editor_subjects, public.recommendations,
  public.weekly_reports to authenticated;
grant insert, update, delete on public.grade_subjects, public.kp_prerequisites, public.question_remedials,
  public.lesson_scripts, public.engine_rules, public.editor_subjects to authenticated;
grant insert (student_id, subject_id, edition_id, is_active), update (edition_id, is_active), delete
  on public.student_subjects to authenticated;

grant all on public.grade_subjects, public.kp_prerequisites, public.question_remedials, public.lesson_scripts,
  public.engine_rules, public.student_subjects, public.editor_subjects, public.recommendations,
  public.weekly_reports to service_role;
grant usage, select on all sequences in schema public to service_role;
