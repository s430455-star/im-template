# 第一版 MVP 必要資料表清單

依據：`tutor/docs/03-全科資料庫設計.sql`（35 張資料表）。本文件只做分類，**沒有建立任何資料庫**。

第一版 MVP 的目標：國一數學（原型全部功能）＋真正的帳號＋資料存在雲端＋家長中心，供 10～20 個家庭封閉測試。

| 分類 | 數量 |
|---|---|
| 第一版必須建立 | 26 張 |
| 第二階段再建立 | 6 張 |
| 未來擴充才建立 | 3 張 |
| 合計 | 35 張 |

---

## 一、第一版必須建立（26 張）

### A. 課程與題目（12 張）

| # | 資料表 | 用途 | 關聯（指向） |
|---|---|---|---|
| 1 | `grades` | 年級 7／8／9。第一版只用到 7，但三筆一次建好 | 無 |
| 2 | `subjects` | 科目。第一版只上架「數學」，其他科目先建好但不顯示 | 自己（上層科目） |
| 3 | `editions` | 教科書版本。第一版只有一筆「平台標準順序」，因為單元表需要它 | 無 |
| 4 | `units` | 單元：國一上數學第 1～3 章 | grades、subjects、editions |
| 5 | `knowledge_points` | 標準知識點（約分、通分、分數加法…），掌握程度與家長報告都以它為單位 | grades、subjects |
| 6 | `unit_knowledge_points` | 單元包含哪些知識點，家長看「各單元掌握程度」需要它 | units、knowledge_points |
| 7 | `error_types` | 錯誤類型 E1–E7、E0 尚待確認 | subjects |
| 8 | `questions` | 題目本體（原型 35 題） | units |
| 9 | `question_kps` | 題目對應哪些知識點 | questions、knowledge_points |
| 10 | `question_keys` | 答案鑰匙：正確答案、可接受寫法、解題步驟；學生讀不到 | questions（一對一） |
| 11 | `question_wrong_answers` | 常見錯誤答案對應的錯誤類型，錯題分析的依據 | questions、error_types |
| 12 | `hints` | 提示（原型的題目提示與錯誤類型提醒） | questions、knowledge_points、error_types |

### B. 帳號與未成年人保護（5 張）

| # | 資料表 | 用途 | 關聯（指向） |
|---|---|---|---|
| 13 | `profiles` | 每個登入帳號與角色（學生、家長、管理員） | 登入系統的使用者 |
| 14 | `students` | 學生的年級與頭像文字，只存最少資料 | profiles、grades |
| 15 | `parent_student_links` | 家長與孩子的綁定，決定家長能看誰的資料 | profiles、students |
| 16 | `guardian_consents` | 法定代理人同意紀錄（未成年人個資必備） | profiles、students |
| 17 | `link_codes` | 家長產生的綁定碼，孩子用它登入 | profiles、students |

### C. 學習紀錄與家長中心（8 張）

| # | 資料表 | 用途 | 關聯（指向） |
|---|---|---|---|
| 18 | `attempts` | **唯一的作答紀錄來源**：首頁、學習成果、家長報告的數字全部由它計算 | students、subjects、grades、questions、learning_sessions、error_types |
| 19 | `attempt_kp_results` | 每筆作答對各知識點算對或算錯（原型的「錯誤只影響相關知識點」規則） | attempts、knowledge_points |
| 20 | `kp_mastery` | 各知識點掌握程度的計算結果，讓家長中心開得快；算錯時可由 attempts 重算 | students、knowledge_points |
| 21 | `learning_sessions` | 一次練習、題庫練習、教學或家長指派練習 | students、subjects、knowledge_points、tasks |
| 22 | `lesson_steps` | 教學過程每一步（保留原型的教學紀錄：回答、錯誤觀念、提示） | learning_sessions、students、error_types |
| 23 | `study_minutes` | 每天、每科的學習時間 | students、subjects |
| 24 | `tasks` | 家長指派的練習（原型已有的功能） | students、subjects、knowledge_points、profiles |
| 25 | `notification_prefs` | 家長通知設定（原型已有開關；第一版先存設定，寄信在第二階段） | profiles |

### D. 安全（1 張）

| # | 資料表 | 用途 | 關聯（指向） |
|---|---|---|---|
| 26 | `audit_log` | 管理員查看、匯出、刪除學生資料的紀錄。牽涉未成年人資料，第一版就要有 | profiles |

> 已檢查：這 26 張表的外鍵都只指向這 26 張表之內（以及登入系統），不需要先建立後兩類的資料表。

### 第一版關聯圖

```
grades ──┐
subjects ┼──< units ──< unit_knowledge_points >── knowledge_points
editions ┘      │                                        │
                └──< questions ──< question_kps >─────────┤
                       ├── question_keys（一對一，學生讀不到）
                       ├──< question_wrong_answers >── error_types
                       └──< hints

profiles ── students ──┬──< attempts ──< attempt_kp_results
   │                   │       └── questions、learning_sessions、error_types
   │                   ├──< kp_mastery
   │                   ├──< learning_sessions ──< lesson_steps
   │                   ├──< study_minutes
   │                   └──< tasks
   ├──< parent_student_links >── students
   ├──< guardian_consents
   ├──< link_codes
   ├── notification_prefs
   └──< audit_log
（──< 一對多；>── 多對一）
```

### 第一版的資料流（學生答一題時）

1. 學生送出答案到伺服器。
2. 伺服器從 `question_keys` 取答案比對，從 `question_wrong_answers` 找錯誤類型。
3. 寫入一筆 `attempts`，再依 `question_kps` 寫入 `attempt_kp_results`。
4. 更新 `kp_mastery`，累加 `study_minutes`。
5. 家長中心讀 `attempts`、`kp_mastery`、`study_minutes`，即時算出每週數字，與原型相同。

---

## 二、第二階段再建立（6 張）

| 資料表 | 用途 | 為什麼可以晚一點 |
|---|---|---|
| `weekly_reports` | 每週報告快照 | 原型的週報是即時計算的，第一版照做即可；要寄 Email 週報時才需要固定的快照 |
| `recommendations` | 每次推薦下一題的理由紀錄 | 第一版畫面上即時顯示理由即可；第二階段再存起來給家長查歷史 |
| `kp_prerequisites` | 知識點先備關係（可跨年級） | 加入國二內容、需要跨年級補強時才用得到 |
| `question_remedials` | 補強題目關聯 | 原型的補強依知識點與難度挑題就能運作；個別題目的補強設定是加分功能 |
| `lesson_scripts` | 教學腳本（資料化） | 原型 4 種題型的教學流程第一版先維持在程式裡；要讓編輯不寫程式新增教學時再建立 |
| `engine_rules` | 引擎參數（掌握門檻等） | 第一版只有數學一科，門檻先寫在設定檔；多科目各自調整時再改存資料庫 |

## 三、未來擴充才建立（3 張）

| 資料表 | 用途 | 什麼時候需要 |
|---|---|---|
| `grade_subjects` | 哪個年級開哪些科目 | 開放第二個科目時 |
| `student_subjects` | 學生上哪些科目、用哪個版本 | 開放多科目或多版本時 |
| `editor_subjects` | 編輯負責哪些科目 | 有外部編題老師加入時；第一版由管理員自己管理題目 |

---

## 四、將來實際建表時要注意（目前不執行）

1. 設計稿中的權限函式 `can_edit_subject` 會用到 `editor_subjects`。第一版沒有這張表，函式要先簡化成「只有管理員可以修改題目」。
2. 第一版只建立 26 張表與它們的權限規則；另外 9 張表的權限規則等到建表時再一起加入。
3. 先在**測試用**的 Supabase 專案建立，確認無誤後，正式上線時再另開正式專案。
