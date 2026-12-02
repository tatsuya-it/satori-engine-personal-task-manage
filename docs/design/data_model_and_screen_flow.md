# データモデル・画面遷移 設計書(v0.1)

- 元資料: `docs/requirements/manage_app_req.md`(v1.0 確定)
- 対象: MVP(Phase 1)を主とし、Phase 2/3 の要素は明示的に区別する
- 前提: Next.js + Prisma + PostgreSQL、認証は Auth.js + Google Workspace(OIDC)

---

## 1. データモデル

### 1.1 ER図(MVP + 後続フェーズ)

```mermaid
erDiagram
    User ||--o{ Account : "Google連携"
    User ||--o{ Session : "ログインセッション"
    User ||--o{ Habit : "所有"
    User ||--o{ Task : "所有"
    User ||--o{ RecurrenceRule : "所有"
    Habit ||--o{ HabitLog : "日次記録"
    RecurrenceRule ||--o{ Task : "生成元"
    Habit ||--o| ReminderSetting : "Phase2"
    User ||--o{ PushSubscription : "Phase2"
    User ||--o{ Tag : "Phase3"
    Task ||--o{ TaskTag : "Phase3"
    Tag ||--o{ TaskTag : "Phase3"

    User {
        uuid id PK
        string email "表示・連絡用。識別には使わない"
        string display_name
        string timezone "IANA TZ 例 Asia/Tokyo"
        string theme "light | dark | system"
        timestamptz created_at
        timestamptz updated_at
    }

    Account {
        uuid id PK
        uuid user_id FK
        string provider "google"
        string provider_account_id "Google の sub"
        timestamptz created_at
    }

    Session {
        uuid id PK
        uuid user_id FK
        string session_token UK "HttpOnly Cookie の値"
        timestamptz expires_at "スライディング期限(活動で延長)"
        timestamptz created_at "絶対期限の判定用。延長しない"
    }

    Habit {
        uuid id PK
        uuid user_id FK
        string name
        string type "check | count"
        int target_value "check型は1。count型は目標量"
        string unit "回 / ml / 分 など。check型はnull可"
        string frequency "daily | weekdays | weekly_n"
        int weekdays_mask "frequency=weekdays 時のビットマスク"
        int weekly_n "frequency=weekly_n 時の週あたり回数"
        int sort_order
        timestamptz archived_at "null=有効"
        timestamptz created_at
        timestamptz updated_at
    }

    HabitLog {
        uuid id PK
        uuid habit_id FK
        date log_date "ユーザーTZでの日付"
        int value "check型は0/1。count型は累計量"
        string note "U9(Could) 気分・体調メモ"
        timestamptz created_at
        timestamptz updated_at
    }

    RecurrenceRule {
        uuid id PK
        uuid user_id FK
        string freq "daily | weekly | monthly"
        int interval_n "n日/週/月ごと。既定1"
        int weekdays_mask "freq=weekly 時"
        int day_of_month "freq=monthly 時"
        timestamptz created_at
    }

    Task {
        uuid id PK
        uuid user_id FK
        uuid recurrence_rule_id FK "null=単発タスク"
        string title
        date due_date "null可"
        string status "todo | done"
        timestamptz completed_at
        string priority "U10b(Could) low | mid | high"
        timestamptz created_at
        timestamptz updated_at
    }

    ReminderSetting {
        uuid id PK
        uuid habit_id FK "UK"
        time remind_at "ユーザーTZのローカル時刻"
        boolean enabled
    }

    PushSubscription {
        uuid id PK
        uuid user_id FK
        string endpoint UK
        string p256dh
        string auth
        timestamptz created_at
    }

    Tag {
        uuid id PK
        uuid user_id FK
        string name
    }

    TaskTag {
        uuid task_id FK
        uuid tag_id FK
    }

    DeletionLog {
        uuid id PK
        timestamptz executed_at
        string requested_by "依頼元(情シス担当の識別子)"
        string executed_by "実行した開発者"
        string target_hash "対象 sub のハッシュ。個人情報・記録内容は残さない"
        string note
    }
```

> `DeletionLog` は **User に FK を張らない独立テーブル**。退職者削除(§3.3)で User を即時削除しても実施ログが残り、かつ記録内容や個人情報を含まないため。

### 1.2 制約・インデックス

| テーブル | 制約 / インデックス | 目的 |
|---|---|---|
| Account | UNIQUE(`provider`, `provider_account_id`) | Google の `sub` で本人を一意識別(メール変更・再利用対策) |
| Session | UNIQUE(`session_token`)、INDEX(`expires_at`) | セッション検証、期限切れ掃除。`created_at` から一定期間(例: 14日)を超えたセッションは、`expires_at` が残っていても無効とし再ログインを求める(Google アカウント停止の検知漏れ対策) |
| Habit | INDEX(`user_id`, `archived_at`) | 習慣一覧(有効/アーカイブ) |
| HabitLog | **UNIQUE(`habit_id`, `log_date`)** | 重複記録防止・冪等 upsert(§4.2) |
| HabitLog | INDEX(`log_date`) | 期間集計(`habit_id` 経由で Habit.user_id に絞る) |
| Task | INDEX(`user_id`, `status`, `due_date`) | タスク一覧・期限切れ判定 |
| ReminderSetting | UNIQUE(`habit_id`) | 習慣あたり1リマインド(MVP後) |

- 件数上限(§4.1): 習慣 100件/ユーザー、タスク 1,000件/ユーザー(アプリ層で検証)。
- 削除ポリシー: User 削除時は **全子テーブルを ON DELETE CASCADE**(本人退会・退職者即時削除の両方)。Habit 削除時は HabitLog も CASCADE。通常運用はアーカイブ(`archived_at`)で履歴を保持。
- 全クエリで `user_id` の所有者チェック必須。Habit / Task / RecurrenceRule は `user_id` を持つ。HabitLog は `habit_id` 経由で Habit.user_id を JOIN して所有者チェックする(確定)。
- `date` 型(`due_date`, `log_date`)は **ユーザーTZ基準の日付** をそのまま保存し、UTC 変換しない(R4)。`created_at` 等のタイムスタンプのみ UTC。

### 1.3 保存せず導出する値

| 値 | 導出元 | 備考 |
|---|---|---|
| ストリーク | HabitLog + Habit.frequency | 「予定日」のみを数える。責めないUX: 途切れ表示は控えめにし、再開を促す |
| 週/月の達成率 | HabitLog / 予定日数 | 習慣のみ。タスクにはストリーク・達成率を出さない(§6) |
| 期限切れ | Task.due_date < ユーザーTZの今日 かつ status=todo | |
| ホームの進捗リング | 今日の予定習慣の達成数 + 今日期限のタスク | |

### 1.4 状態遷移

**Task.status と繰り返しタスクの次回生成**

```mermaid
stateDiagram-v2
    [*] --> todo : 作成
    todo --> done : 完了
    done --> todo : 完了取り消し
    todo --> [*] : 削除
    done --> [*] : 削除

    note right of done
        recurrence_rule_id あり:
        完了時に次回分の Task を
        同一トランザクションで生成
        (due_date = ルールから算出)
        取り消し時は未着手のまま残る
        次回分の重複を防ぐ
    end note
```

**習慣の記録(HabitLog)の更新**

```mermaid
flowchart LR
    A[タップ / +加算] --> B{習慣タイプ}
    B -- check --> C["upsert value = 1 - value(トグル)"]
    B -- count --> D["upsert value += 増分<br/>(0未満は不可)"]
    C --> E[(HabitLog<br/>UNIQUE habit_id, log_date)]
    D --> E
    E --> F[楽観的更新で即時反映<br/>失敗時は再試行]
```

---

## 2. 画面一覧

| ID | 画面 | 種別 | 主な機能 | 要件 |
|---|---|---|---|---|
| S01 | ログイン | 全画面 | 「Googleでログイン」。ドメイン外は拒否メッセージ | U1 |
| S02 | ホーム(今日) | タブ | 習慣+タスクの統合表示、進捗リング、チェック/加算 | U3, U5 |
| S03 | 習慣一覧 | タブ | 有効/アーカイブ切替、並べ替え | U2 |
| S04 | 習慣 詳細・編集 | 全画面 | 編集、アーカイブ、記録カレンダー、過去分の補完 | U2, U3 |
| S05 | タスク一覧 | タブ | 状態/期限でのフィルタ、期限切れ強調 | U4 |
| S06 | タスク 詳細・編集 | 全画面 | 編集、完了、削除、繰り返し設定 | U4, U10 |
| S07 | 振り返り | タブ | 週/月切替、ストリーク、達成率、ヒートマップ | U6 |
| S08 | 設定 | タブ | TZ、テーマ、(通知)、ログアウト、データ削除 | §2.3 |
| M01 | 追加シート(FAB) | ボトムシート | 「習慣」「タスク」を選び素早く登録 | U2, U4 |
| M02 | 日付別記録の編集 | ボトムシート | 指定日の値を修正(過去分の補完) | §2.3 |
| M03 | データ削除確認 | ダイアログ | 全データ削除(退会)の最終確認 | §3.3 |

---

## 3. 画面遷移図

### 3.1 全体遷移

```mermaid
flowchart TD
    START([アプリ起動]) --> AUTH{セッション有効?}
    AUTH -- なし --> S01[S01 ログイン]
    AUTH -- あり --> S02

    S01 -- Googleでログイン --> GOOGLE[[Google OIDC 認証]]
    GOOGLE -- "hd・email_verified 検証OK" --> S02
    GOOGLE -- "自社ドメイン外 / 検証NG" --> S01E[S01 エラー表示<br/>社内アカウントでログインしてください]
    S01E --> S01

    subgraph TAB["下部タブバー(認証後の共通ナビ)"]
        S02[S02 ホーム 今日]
        S03[S03 習慣一覧]
        S05[S05 タスク一覧]
        S07[S07 振り返り]
        S08[S08 設定]
    end

    S02 <--> S03
    S02 <--> S05
    S02 <--> S07
    S02 <--> S08
    S03 <--> S05
    S05 <--> S07
    S07 <--> S08

    %% FAB
    TAB -. "FAB(+)" .-> M01[M01 追加シート]
    M01 -- 習慣を追加 --> S04N[S04 習慣 新規作成]
    M01 -- タスクを追加 --> S06N[S06 タスク 新規作成]
    M01 -- 閉じる --> TAB

    %% ホーム
    S02 -- 習慣をタップ --> S02C[その場でチェック/加算]
    S02 -- タスクをタップ --> S02T[その場で完了/取り消し]
    S02 -- 習慣名を長押し --> S04
    S02 -- タスク名を長押し --> S06

    %% 習慣
    S03 -- 習慣を選択 --> S04[S04 習慣 詳細・編集]
    S04 -- カレンダーの日付 --> M02[M02 日付別記録の編集]
    M02 -- 保存 --> S04
    S04 -- 保存 / アーカイブ / 戻る --> S03
    S04N -- 保存 / キャンセル --> S03

    %% タスク
    S05 -- タスクを選択 --> S06[S06 タスク 詳細・編集]
    S06 -- 保存 / 削除 / 戻る --> S05
    S06N -- 保存 / キャンセル --> S05

    %% 振り返り
    S07 -- 習慣を選択 --> S04

    %% 設定
    S08 -- ログアウト --> S01
    S08 -- データを削除 --> M03[M03 削除確認]
    M03 -- 確定 --> S01
    M03 -- キャンセル --> S08
```

### 3.2 ログイン〜ホーム(認証シーケンス)

```mermaid
sequenceDiagram
    actor U as ユーザー
    participant App as Next.js (Auth.js)
    participant G as Google OIDC
    participant DB as PostgreSQL

    U->>App: S01 で「Googleでログイン」
    App->>G: 認可リクエスト (state, PKCE, hd=自社ドメイン はヒント)
    G-->>U: 同意画面 (Internal: 組織外は Google 側で拒否)
    G-->>App: 認可コード
    App->>G: トークン交換
    G-->>App: ID トークン (sub, email, email_verified, hd)
    App->>App: サーバー側検証: hd == 許可ドメイン かつ email_verified
    alt 検証NG
        App-->>U: S01 にエラー表示 (セッション作らない)
    else 検証OK
        App->>DB: Account(provider, sub) で User を検索/なければ作成
        App->>DB: Session 作成
        App-->>U: Set-Cookie (HttpOnly/Secure/SameSite=Lax) → S02 ホーム
    end
```

### 3.3 「3タップ以内」の記録導線(設計原則 §2.1)

| 操作 | 導線 | タップ数 |
|---|---|---|
| チェック型の習慣を完了 | S02 で該当行をタップ | **1** |
| 水分補給など回数型を加算 | S02 で「+」をタップ(量はステップ設定) | **1** |
| タスクを完了 | S02 で該当行のチェックをタップ | **1** |
| タスクを素早く追加 | FAB → 「タスク」→ タイトル入力 → 保存 | 3 |
| 昨日の習慣を補完 | 習慣タブ → 習慣 → 日付 → 値を保存 | 4(補完は頻度が低いため許容。振り返りのカレンダーから直接 M02 へ出す案もあり) |

### 3.4 ホーム(S02)の画面構成

```mermaid
flowchart TB
    subgraph S02["S02 ホーム(今日)"]
        direction TB
        H1["ヘッダー: 日付(ユーザーTZ) / 進捗リング"]
        H2["セクション: 今日の習慣<br/>(予定日の習慣のみ。check=チェック、count=現在値/目標 + ボタン)"]
        H3["セクション: 今日のタスク<br/>(期限切れ → 今日期限 → 期限なし の順)"]
        H4["下部: タブバー + FAB"]
        H1 --> H2 --> H3 --> H4
    end
```

---

## 4. 設計上の判断・確認したい点

1. **User.id を内部UUID、Google `sub` は Account に保持**: Auth.js 標準スキーマ(User / Account / Session)に合わせ、Prisma Adapter でそのまま使える構成にした。「`sub` を主キーに紐付け」は `Account(provider, provider_account_id)` の一意制約で満たしている。
2. **HabitLog に user_id を持たせない(確定)**: 正規化を優先し、所有者チェックは Habit 経由の JOIN で行う。HabitLog を扱うクエリは必ず Habit との結合(または `EXISTS`)で `user_id` を検証する。RLS を採用する場合も Habit 経由のポリシーとなる。
3. **習慣の頻度の持たせ方**: MVPでは `frequency` + `weekdays_mask` + `weekly_n` の列で表現し、JSON は使わない(集計SQLとZod検証を単純にするため)。
4. **習慣の変更履歴(確定)**: 目標値や頻度を途中で変えた場合、過去の達成率は **現在の設定で再計算される**。履歴管理(`HabitRevision` 等)は持たない。
5. **繰り返しタスクの生成方式**: 要件どおり「完了時に次回分を生成」(確定)。期限切れのまま放置された場合は次回が生成されない(未完了が溜まらない利点とのトレードオフ)。
6. **DeletionLog の識別子**: `sub` のハッシュ化(ソルト付き)を想定。依頼時に `sub` からハッシュを計算して突合する(確定。メールアドレスは残さない)。
7. **Phase 2/3 のテーブル**(ReminderSetting / PushSubscription / Tag / TaskTag)は図に含めたが、Phase 1 のマイグレーションには含めない。
8. **チーム機能の将来対応(§4.8)**: 組織IDは後付けで `User.org_id` を追加する方針。MVP では持たない。
