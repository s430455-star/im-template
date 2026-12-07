-- =====================================================================
-- 思路智慧家教：國中全科平台 資料庫設計稿 v0.2（設計用，尚未建立任何資料庫）
-- 取代 v0.1（僅國一數學）。不含任何外部 AI API 相關資料表。
-- 層級：年級 → 科目 → 學期 → 單元 → 知識點 → 題目
-- =====================================================================

create extension if not exists pgcrypto;

create type user_role      as enum ('student', 'parent', 'editor', 'admin');
create type mastery_level  as enum ('尚無紀錄', '尚未理解', '學習中', '已掌握');
create type content_status as enum ('draft', 'review', 'published', 'archived');
create type answer_kind    as enum (
  'number',        -- 整數、小數、分數（數學、理化計算）
  'number_unit',   -- 數值＋單位（自然科）
  'expression',    -- 代數式（國二、國三數學）
  'choice',        -- 單選
  'multi_choice',  -- 多選
  'text',          -- 短答（英文拼字、國文字形）
  'ordering',      -- 排序（歷史時序、解題步驟）
  'matching');     -- 配對（地理、生物構造）
create type session_kind   as enum ('practice', 'lesson', 'review', 'task', 'diagnostic');
create type link_status    as enum ('pending', 'active', 'revoked');
create type task_status    as enum ('todo', 'done', 'cancelled');

-- =====================================================================
-- 1. 課程骨架（年級、科目、版本、單元、知識點）
-- =====================================================================

create table grades (
  id     smallint primary key check (id between 7 and 9),   -- 7 國一、8 國二、9 國三
  name   text not null
);

-- 科目可分層：自然 → 生物／理化／地球科學；社會 → 歷史／地理／公民
create table subjects (
  id         text primary key,          -- 'math'、'english'、'science.bio' …
  name       text not null,
  parent_id  text references subjects(id),
  sort_order smallint not null default 0,
  is_active  boolean not null default false   -- 上架後才對學生顯示
);

-- 哪個年級開哪些科目（例如生物通常在七年級）
create table grade_subjects (
  grade_id   smallint references grades(id),
  subject_id text references subjects(id),
  primary key (grade_id, subject_id)
);

-- 教科書版本（各版本單元順序不同；generic 為平台標準順序）
create table editions (
  id   text primary key,                -- 'generic'、'hanlin'、'nani'、'kangxuan'
  name text not null
);

create table units (
  id          uuid primary key default gen_random_uuid(),
  grade_id    smallint not null references grades(id),
  subject_id  text not null references subjects(id),
  term        smallint not null check (term in (1, 2)),   -- 1 上學期、2 下學期
  edition_id  text not null default 'generic' references editions(id),
  chapter_no  smallint not null,
  name        text not null,
  unique (grade_id, subject_id, term, edition_id, chapter_no)
);

-- 知識點：與版本無關的「標準知識點」，可對應課綱學習內容代碼
create table knowledge_points (
  id              text primary key,     -- 'math.7.frac.add'
  subject_id      text not null references subjects(id),
  grade_id        smallint not null references grades(id),
  name            text not null,        -- 「分數加法」
  description     text,
  curriculum_code text,                 -- 課綱代碼，例如 'N-7-3'（以官方文件為準）
  sort_order      smallint not null default 0
);

-- 單元包含哪些知識點（每個版本各自對應）
create table unit_knowledge_points (
  unit_id    uuid not null references units(id) on delete cascade,
  kp_id      text not null references knowledge_points(id),
  sort_order smallint not null default 0,
  primary key (unit_id, kp_id)
);

-- 先備知識（可跨年級，例如國二「一元二次方程式」需要國一「分配律」）
create table kp_prerequisites (
  kp_id          text not null references knowledge_points(id) on delete cascade,
  requires_kp_id text not null references knowledge_points(id),
  primary key (kp_id, requires_kp_id),
  check (kp_id <> requires_kp_id)
);

-- 錯誤類型：可屬於單一科目，也可是跨科通用（subject_id 為空）
create table error_types (
  id           text primary key,        -- 'math.E1'、'eng.TENSE'、'any.E0'
  subject_id   text references subjects(id),
  code         text not null,           -- 畫面顯示用：E1、E2…
  name         text not null,
  student_hint text not null,
  parent_tip   text,
  unique nulls not distinct (subject_id, code)
);

-- =====================================================================
-- 2. 題目（題目本體學生可讀；答案與錯誤答案表只有伺服器與編輯可讀）
-- =====================================================================

create table questions (
  id           uuid primary key default gen_random_uuid(),
  code         text unique,             -- 'M7-1-02-B01'（年級-學期-單元-題序）
  unit_id      uuid not null references units(id),   -- generic 版本的單元 → 年級、科目、學期
  difficulty   smallint not null check (difficulty between 1 and 3),
  answer_kind  answer_kind not null,
  stem         text not null,
  media        jsonb not null default '[]',  -- 圖片、表格、音檔（英文聽力）
  choices      jsonb,                         -- 選項（不標示正解）
  status       content_status not null default 'draft',
  source       text not null default 'original', -- original / licensed
  license_note text,                          -- 授權來源（非原創題必填）
  version      int not null default 1,
  author_id    uuid,
  reviewer_id  uuid,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  check (source = 'original' or license_note is not null)
);

create table question_kps (
  question_id uuid not null references questions(id) on delete cascade,
  kp_id       text not null references knowledge_points(id),
  is_primary  boolean not null default false,
  primary key (question_id, kp_id)
);

-- 答案鑰匙：正確答案、可接受的寫法、解題步驟（作答後才由伺服器回傳步驟）
create table question_keys (
  question_id    uuid primary key references questions(id) on delete cascade,
  answer         jsonb not null,   -- 例：{"value":"3/4"}、{"value":12.5,"unit":"cm","tolerance":0.01}
  accept         jsonb not null default '[]', -- 其他可接受寫法：["0.75"]、["isn't","is not"]
  solution_steps jsonb not null default '[]'
);

-- 常見錯誤答案 → 錯誤類型
create table question_wrong_answers (
  id            uuid primary key default gen_random_uuid(),
  question_id   uuid not null references questions(id) on delete cascade,
  answer        jsonb not null,
  error_type_id text not null references error_types(id),
  explanation   text not null
);

-- 提示：可掛在題目、知識點或錯誤類型上，分 3 級（由淺到深）
create table hints (
  id            uuid primary key default gen_random_uuid(),
  question_id   uuid references questions(id) on delete cascade,
  kp_id         text references knowledge_points(id),
  error_type_id text references error_types(id),
  level         smallint not null check (level between 1 and 3),
  content       text not null,
  check (question_id is not null or kp_id is not null or error_type_id is not null)
);

-- 補強關聯：某題答錯（可指定錯誤類型）時，要接著做哪一題或回到哪個知識點
create table question_remedials (
  id                   uuid primary key default gen_random_uuid(),
  question_id          uuid not null references questions(id) on delete cascade,
  error_type_id        text references error_types(id),   -- 空值＝任何錯誤
  remedial_question_id uuid references questions(id),
  remedial_kp_id       text references knowledge_points(id),
  priority             smallint not null default 1,
  check (remedial_question_id is not null or remedial_kp_id is not null)
);

-- 規則型教學腳本（每個知識點一份，內容是資料不是程式）
create table lesson_scripts (
  id         uuid primary key default gen_random_uuid(),
  kp_id      text not null references knowledge_points(id),
  version    int not null default 1,
  script     jsonb not null,            -- 步驟、檢查方式、錯誤規則、提示、簡單例子、類似題產生方式
  status     content_status not null default 'draft',
  unique (kp_id, version)
);

-- 引擎參數（門檻寫成資料，不寫死在程式；可依科目調整）
create table engine_rules (
  id         text primary key,          -- 'mastery'、'recommend'、'review_interval'
  subject_id text references subjects(id),
  params     jsonb not null,            -- 例：{"last_n":3,"distinct":3,"min_accuracy":0.6}
  version    int not null default 1,
  is_active  boolean not null default true
);

-- =====================================================================
-- 3. 帳號
-- =====================================================================

create table profiles (
  id           uuid primary key references auth.users(id) on delete cascade,
  role         user_role not null,
  display_name text not null check (char_length(display_name) between 1 and 20),
  created_at   timestamptz not null default now(),
  deleted_at   timestamptz
);

create table students (
  id             uuid primary key references profiles(id) on delete cascade,
  grade_id       smallint not null references grades(id),  -- 目前年級，每年 8 月升級
  avatar_char    text check (char_length(avatar_char) <= 2),
  created_by     uuid references profiles(id),
  created_at     timestamptz not null default now()
);

-- 學生選修科目與使用的教科書版本
create table student_subjects (
  student_id uuid not null references students(id) on delete cascade,
  subject_id text not null references subjects(id),
  edition_id text not null default 'generic' references editions(id),
  is_active  boolean not null default true,
  primary key (student_id, subject_id)
);

create table parent_student_links (
  parent_id  uuid not null references profiles(id) on delete cascade,
  student_id uuid not null references students(id) on delete cascade,
  status     link_status not null default 'pending',
  created_at timestamptz not null default now(),
  primary key (parent_id, student_id)
);

create table guardian_consents (
  id             uuid primary key default gen_random_uuid(),
  parent_id      uuid not null references profiles(id) on delete cascade,
  student_id     uuid not null references students(id) on delete cascade,
  policy_version text not null,
  scope          jsonb not null,
  agreed_at      timestamptz not null default now(),
  withdrawn_at   timestamptz
);

create table link_codes (
  code       text primary key,
  student_id uuid not null references students(id) on delete cascade,
  created_by uuid not null references profiles(id) on delete cascade,
  expires_at timestamptz not null,
  used_at    timestamptz
);

-- 編輯可以負責哪些科目
create table editor_subjects (
  editor_id  uuid not null references profiles(id) on delete cascade,
  subject_id text not null references subjects(id),
  primary key (editor_id, subject_id)
);

-- =====================================================================
-- 4. 學習紀錄（每一筆都帶 student_id 與 subject_id）
-- =====================================================================

create table tasks (
  id             uuid primary key default gen_random_uuid(),
  student_id     uuid not null references students(id) on delete cascade,
  subject_id     text not null references subjects(id),
  kp_id          text references knowledge_points(id),
  assigned_by    uuid references profiles(id) on delete set null,
  title          text not null,
  question_count smallint not null default 5,
  due_date       date,
  status         task_status not null default 'todo',
  created_at     timestamptz not null default now(),
  completed_at   timestamptz
);

create table learning_sessions (
  id         uuid primary key default gen_random_uuid(),
  student_id uuid not null references students(id) on delete cascade,
  subject_id text not null references subjects(id),
  kind       session_kind not null,
  kp_id      text references knowledge_points(id),
  task_id    uuid references tasks(id) on delete set null,
  final_level mastery_level,            -- 教學（lesson）結束時的理解程度
  started_at timestamptz not null default now(),
  ended_at   timestamptz
);

-- 教學過程每一步（取代原型的 AI 家教對話紀錄）
create table lesson_steps (
  id            bigint generated always as identity primary key,
  session_id    uuid not null references learning_sessions(id) on delete cascade,
  student_id    uuid not null references students(id) on delete cascade,
  step_no       smallint not null,
  step_label    text,
  engine_said   text not null,          -- 引擎給的引導文字
  student_said  text,
  is_correct    boolean,
  error_type_id text references error_types(id),
  hint_level    smallint,
  created_at    timestamptz not null default now()
);

-- ★ 唯一的作答紀錄來源
create table attempts (
  id              bigint generated always as identity primary key,
  student_id      uuid not null references students(id) on delete cascade,
  subject_id      text not null references subjects(id),
  grade_at_time   smallint not null references grades(id),  -- 作答當時的年級（升級後報告仍正確）
  question_id     uuid references questions(id),
  session_id      uuid references learning_sessions(id) on delete set null,
  answer          jsonb not null,
  is_correct      boolean not null,
  error_type_id   text references error_types(id),
  try_no          smallint not null default 1,
  hint_level_used smallint not null default 0,
  duration_sec    int,
  engine_version  text not null,        -- 判斷規則版本，日後可追查
  is_demo         boolean not null default false,
  created_at      timestamptz not null default now()
);
create index attempts_student_subject_time on attempts (student_id, subject_id, created_at desc);

create table attempt_kp_results (
  attempt_id bigint not null references attempts(id) on delete cascade,
  kp_id      text not null references knowledge_points(id),
  is_correct boolean not null,
  primary key (attempt_id, kp_id)
);

create table kp_mastery (
  student_id       uuid not null references students(id) on delete cascade,
  kp_id            text not null references knowledge_points(id),
  level            mastery_level not null default '尚無紀錄',
  attempts_n       int not null default 0,
  correct_n        int not null default 0,
  distinct_correct int not null default 0,
  streak           int not null default 0,
  last_attempt_at  timestamptz,
  review_due_at    timestamptz,          -- 已掌握後的複習日期（間隔複習）
  updated_at       timestamptz not null default now(),
  primary key (student_id, kp_id)
);

create table study_minutes (
  student_id uuid not null references students(id) on delete cascade,
  subject_id text not null references subjects(id),
  day        date not null,
  minutes    numeric(6,1) not null default 0,
  primary key (student_id, subject_id, day)
);

-- 引擎每次推薦都留理由，家長看得到「為什麼出這題」
create table recommendations (
  id                 bigint generated always as identity primary key,
  student_id         uuid not null references students(id) on delete cascade,
  subject_id         text not null references subjects(id),
  rule_id            text not null,      -- 'wrong_to_basic'、'prereq_remedial'…
  reason             text not null,
  target_question_id uuid references questions(id),
  target_kp_id       text references knowledge_points(id),
  created_at         timestamptz not null default now()
);

-- 每週報告快照：一份報告內含各科區塊
create table weekly_reports (
  id              uuid primary key default gen_random_uuid(),
  student_id      uuid not null references students(id) on delete cascade,
  week_start      date not null,
  by_subject      jsonb not null,   -- {"math":{"minutes":..,"accuracy":..,"mastered_new":[..],"weak":[..],"advice":[..]}, ...}
  data_sufficient boolean not null,
  rules_version   text not null,
  generated_at    timestamptz not null default now(),
  unique (student_id, week_start)
);

create table notification_prefs (
  parent_id     uuid primary key references profiles(id) on delete cascade,
  weekly_report boolean not null default true,
  new_weakness  boolean not null default true,
  idle_3days    boolean not null default false
);

create table audit_log (
  id           bigint generated always as identity primary key,
  actor_id     uuid references profiles(id) on delete set null,
  action       text not null,
  target_table text,
  target_id    text,
  detail       jsonb,
  created_at   timestamptz not null default now()
);

-- 報表用檢視：題目完整分類（年級、科目、學期、單元）
create view question_catalog with (security_invoker = true) as
select q.id, q.code, u.grade_id, u.subject_id, u.term, u.chapter_no, u.name as unit_name,
       q.difficulty, q.answer_kind, q.status
from questions q join units u on u.id = q.unit_id;

-- =====================================================================
-- 5. 權限
-- =====================================================================

create or replace function my_role() returns user_role
language sql stable security definer set search_path = public as $$
  select role from profiles where id = auth.uid() and deleted_at is null;
$$;

create or replace function is_parent_of(sid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from parent_student_links
                 where parent_id = auth.uid() and student_id = sid and status = 'active');
$$;

create or replace function can_view_student(sid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select sid = auth.uid() or is_parent_of(sid);
$$;

create or replace function can_edit_subject(sub text) returns boolean
language sql stable security definer set search_path = public as $$
  select my_role() = 'admin'
      or (my_role() = 'editor' and exists (
            select 1 from editor_subjects e join subjects s on s.id = sub
            where e.editor_id = auth.uid() and (e.subject_id = s.id or e.subject_id = s.parent_id)));
$$;

do $$
declare t text;
begin
  foreach t in array array['grades','subjects','grade_subjects','editions','units','knowledge_points',
    'unit_knowledge_points','kp_prerequisites','error_types','questions','question_kps','question_keys',
    'question_wrong_answers','hints','question_remedials','lesson_scripts','engine_rules','profiles',
    'students','student_subjects','parent_student_links','guardian_consents','link_codes','editor_subjects',
    'tasks','learning_sessions','lesson_steps','attempts','attempt_kp_results','kp_mastery',
    'study_minutes','recommendations','weekly_reports','notification_prefs','audit_log']
  loop execute format('alter table %I enable row level security', t); end loop;
end $$;

-- 課程骨架：登入者可讀；管理員可寫
create policy r on grades           for select using (auth.uid() is not null);
create policy r on subjects         for select using (auth.uid() is not null);
create policy r on grade_subjects   for select using (auth.uid() is not null);
create policy r on editions         for select using (auth.uid() is not null);
create policy r on units            for select using (auth.uid() is not null);
create policy r on knowledge_points for select using (auth.uid() is not null);
create policy r on unit_knowledge_points for select using (auth.uid() is not null);
create policy r on kp_prerequisites for select using (auth.uid() is not null);
create policy r on error_types      for select using (auth.uid() is not null);
create policy w on units            for all using (can_edit_subject(subject_id)) with check (can_edit_subject(subject_id));
create policy w on knowledge_points for all using (can_edit_subject(subject_id)) with check (can_edit_subject(subject_id));
create policy w on subjects         for all using (my_role() = 'admin') with check (my_role() = 'admin');

-- 題目：學生只讀已發布；編輯讀寫自己負責的科目；答案鑰匙學生完全讀不到
create policy r on questions for select using (
  status = 'published'
  or can_edit_subject((select subject_id from units where id = unit_id)));
create policy w on questions for all
  using (can_edit_subject((select subject_id from units where id = unit_id)))
  with check (can_edit_subject((select subject_id from units where id = unit_id))
              and (status <> 'published' or my_role() = 'admin'));   -- 只有管理員能發布
create policy r on question_kps for select using (auth.uid() is not null);
create policy e on question_keys for all using (my_role() in ('editor','admin')) with check (my_role() in ('editor','admin'));
create policy e on question_wrong_answers for all using (my_role() in ('editor','admin')) with check (my_role() in ('editor','admin'));
create policy e on hints for all using (my_role() in ('editor','admin')) with check (my_role() in ('editor','admin'));
create policy e on question_remedials for all using (my_role() in ('editor','admin')) with check (my_role() in ('editor','admin'));
create policy e on lesson_scripts for all using (my_role() in ('editor','admin')) with check (my_role() in ('editor','admin'));
create policy a on engine_rules for all using (my_role() = 'admin') with check (my_role() = 'admin');

-- 帳號
create policy r on profiles for select using (id = auth.uid() or is_parent_of(id) or my_role() = 'admin');
create policy u on profiles for update using (id = auth.uid()) with check (id = auth.uid());
create policy r on students for select using (can_view_student(id));
create policy u on students for update using (is_parent_of(id)) with check (is_parent_of(id));
create policy r on student_subjects for select using (can_view_student(student_id));
create policy w on student_subjects for all using (is_parent_of(student_id)) with check (is_parent_of(student_id));
create policy r on parent_student_links for select using (parent_id = auth.uid() or student_id = auth.uid());
create policy r on guardian_consents for select using (parent_id = auth.uid());
create policy i on guardian_consents for insert with check (parent_id = auth.uid() and is_parent_of(student_id));
create policy r on link_codes for select using (created_by = auth.uid());
create policy r on editor_subjects for select using (editor_id = auth.uid() or my_role() = 'admin');

-- 學習紀錄：本人與已綁定家長只能讀；寫入一律經伺服器（避免竄改分數）
create policy r on learning_sessions  for select using (can_view_student(student_id));
create policy r on lesson_steps       for select using (can_view_student(student_id));
create policy r on attempts           for select using (can_view_student(student_id));
create policy r on attempt_kp_results for select using (
  exists (select 1 from attempts a where a.id = attempt_id and can_view_student(a.student_id)));
create policy r on kp_mastery         for select using (can_view_student(student_id));
create policy r on study_minutes      for select using (can_view_student(student_id));
create policy r on recommendations    for select using (can_view_student(student_id));
create policy r on weekly_reports     for select using (can_view_student(student_id));
create policy r on tasks for select using (can_view_student(student_id));
create policy i on tasks for insert with check (is_parent_of(student_id) and assigned_by = auth.uid());
create policy u on tasks for update using (is_parent_of(student_id)) with check (is_parent_of(student_id));
create policy w on notification_prefs for all using (parent_id = auth.uid()) with check (parent_id = auth.uid());
create policy r on audit_log for select using (my_role() = 'admin');

-- =====================================================================
-- 6. 基本資料示例
-- =====================================================================
insert into grades values (7, '國一'), (8, '國二'), (9, '國三');
insert into editions values ('generic', '平台標準順序'), ('hanlin', '翰林'), ('nani', '南一'), ('kangxuan', '康軒');
insert into subjects (id, name, parent_id, sort_order, is_active) values
  ('math', '數學', null, 1, true),
  ('english', '英文', null, 2, false),
  ('chinese', '國文', null, 3, false),
  ('science', '自然', null, 4, false),
  ('science.bio', '生物', 'science', 1, false),
  ('science.phy', '理化', 'science', 2, false),
  ('science.earth', '地球科學', 'science', 3, false),
  ('social', '社會', null, 5, false),
  ('social.history', '歷史', 'social', 1, false),
  ('social.geo', '地理', 'social', 2, false),
  ('social.civics', '公民', 'social', 3, false);
insert into error_types (id, subject_id, code, name, student_hint) values
  ('any.E0', null, 'E0', '尚待確認', '無法對應到已知錯誤類型，系統不猜測原因。'),
  ('math.E1', 'math', 'E1', '分子與分母直接相加', '分母不同時不能直接相加，先通分。');
