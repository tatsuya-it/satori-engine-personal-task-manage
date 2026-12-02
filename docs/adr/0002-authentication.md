# ADR-0002: 認証方式・制限事項・リスク

- 日付: 2026-12-02
- ステータス: 承認(実装は未着手。Phase 0 で下記の検証項目を先に確認する)
- 関連: ADR-0001 / `docs/requirements/manage_app_req.md` §3.3, §4.3 / `docs/design/data_model_and_screen_flow.md` §1, §3.2

## コンテキスト

要件 §3.3 は、Google Workspace OIDC のみ・ドメイン制限・`sub` による識別・Cookie セッション・退職者の即時削除を確定している。
これを Auth.js v5(ADR-0001)で実現するにあたり、API 仕様、制限事項、技術リスクを整理した。
一部は一次情報で確認できていない。未検証の項目は明記し、Phase 0 で確認する。

## 決定

### 認証方式

**Google Workspace OIDC(認可コードフロー + PKCE + state)+ データベースセッション**。

| 項目 | 決定 | 理由 |
|---|---|---|
| ドメイン制限 | ①Google Cloud 側で同意画面を「内部」にする。②`signIn` コールバックで `hd === ALLOWED_DOMAIN` かつ `email_verified === true` を検証する。 | 二重防御。`hd` パラメータは UI ヒントにすぎない。メール末尾の一致だけでは Workspace 所属の証明にならない。 |
| セッション | `session.strategy = "database"`(Cookie には ID のみ) | User の CASCADE 削除で Session も消え、退職者削除時に即時失効できる。JWT では失効できない。 |
| ユーザー識別 | `Account(provider, providerAccountId = sub)` | `allowDangerousEmailAccountLinking` は有効にしない。 |
| スコープ | `openid email profile` のみ。`offline_access` は要求しない。 | 最小権限。refresh token を持たない。 |
| Cookie | HttpOnly / Secure / SameSite=Lax(Auth.js 既定) | 要件 §3.3 |

### API 仕様

**Auth.js 標準エンドポイント**(作成者の知識に基づく。Phase 0 で実挙動を確認する)

| メソッド・パス | 用途 |
|---|---|
| `GET /api/auth/signin`、`POST /api/auth/signin/google` | ログイン開始。S01 のボタンは Server Action(`signIn("google")`)から呼ぶ。 |
| `GET /api/auth/callback/google` | Google からのコールバック。`signIn` コールバックが走る。 |
| `POST /api/auth/signout` | ログアウト(CSRF トークン必須) |
| `GET /api/auth/session` | セッション取得。ホームでは使わず、RSC 側で `auth()` を呼ぶ。 |
| `GET /api/auth/csrf`、`/providers`、`/error` | 補助 |

**アプリ側で定義するもの**

| 名前 | 種別 | 仕様 |
|---|---|---|
| `requireUser()` | サーバー関数 | 全 Server Action とクエリの入口で呼ぶ。未認証なら例外。`userId` を返す。絶対期限(後述)もここで検証する。 |
| `deleteMyAccount` | Server Action(M03) | 再確認を検証し、User を削除(CASCADE)してセッションを破棄する。 |
| `scripts/delete-user.ts` | CLI | 退職者削除。`sub` のソルト付きハッシュを `DeletionLog` に記録する。 |

**`signIn` コールバックの判定**

- 次のいずれかなら `false` を返し、S01 にエラーを表示する。セッションは作らない。
  - `profile.hd` が許可ドメインと一致しない。
  - `hd` が無い。
  - `email_verified !== true`。
- 許可ドメインは環境変数にする。拒否ケースは自動テストにする(要件 §4.3)。
- `profile.hd` を `signIn` で読めることは、Auth.js の資料では裏付けが取れていない。Phase 0 で実トークンにより確認する。

### セッション寿命

- スライディング期限(`expires_at`)は短め(7〜14日)にする。
- 絶対期限は `Session.created_at` から14日(仮)とし、超過したセッションは `expires_at` が残っていても無効にして再ログインを求める。
  設計書 §1.1 の Session に `created_at` を追加済み。日数と実装箇所(`session` コールバックまたは `requireUser()`)は Phase 0 で確定する。
- 退職者の運用順序は「**Google アカウント停止 → アプリ側データ削除**」とする。逆順だと削除直後に再ログインされ、新しい User が作られる。

### 制限事項・レートリミット

| 領域 | 内容 |
|---|---|
| Google 側 | OAuth のクォータは未確認。ログインあたり数回の呼び出しで、ID トークン署名は JWKS でローカル検証するため、約50名では問題にならない見込み。 |
| Google 側(テストモード) | 外部アプリのテストモードは、テストユーザー100名上限・7日で失効。「内部」では対象外。 |
| Vercel WAF | レートリミットは全プランで利用可。**Hobby は1プロジェクト1ルール**、固定ウィンドウのみ、カウンターはリージョン単位。IP やパスで制限でき、ユーザー ID では制限できない。 |
| **採用ルール** | WAF の1ルールを `/api/auth/*` の IP 単位制限(10〜20 回/分)に使う。ユーザー単位の制限は MVP では入れない。同意画面が「内部」で攻撃面が小さく、規模も約50名のため。書き込み量は Zod の件数上限(習慣100件、タスク1,000件)で制御する。 |

## リスクと対応

| # | リスク | 重大度 | 対応 |
|---|---|---|---|
| 1 | **プレビュー環境で Google ログインが通らない。** OAuth のリダイレクト URI にワイルドカードは使えない(作成者の理解。未検証)。PR ごとに URL が変わる。 | 高 | 固定のプレビュー用ドメイン、プレビュー時のテスト用認証への切替、Auth.js のリダイレクトプロキシのいずれかを Phase 0 で決める。 |
| 2 | **「内部」の同意画面には Organization に紐付いたプロジェクトが必要。** | 高 | Workspace 管理者に、Organization 所属と設定権限を早期に確認する。 |
| 3 | **iOS の PWA 内でログインできない可能性。** 情報源が割れている。「ログイン済みでホーム画面に追加すると Cookie が引き継がれる」という説もある(未検証)。 | 高 | 実機の iOS で、Safari とホーム画面追加後の両方を検証する。 |
| 4 | **Google アカウント停止後もセッションが残る。** 退職者検知が手動(R6)で、refresh token も持たない。 | 中〜高 | 短い寿命 + 絶対期限(`created_at`)。運用順序の固定。 |
| 5 | **Auth.js v5 beta + Prisma 7 + Next.js 16 の相性。** | 中 | Phase 0 で疎通確認。ダメなら Prisma 6 に固定(ADR-0001 の撤退条件)。 |
| 6 | **`proxy.ts` ではデータベースセッションを検証できない。** エッジでは adapter を使えない。Next.js 16 では Node 実行という記述もあり、ドキュメント間で食い違う。 | 中 | `proxy.ts` は Cookie の有無による振り分けのみ。認可の境界にしない。実検証は `requireUser()`。ミドルウェアバイパス脆弱性(CVE-2025-29927)が理由。 |
| 7 | **Slack/Teams のアプリ内ブラウザで Google が `disallowed_useragent` を返すことがある。**(未検証) | 中 | S01 に「ブラウザで開いてください」の案内を入れ、実機で確認する。 |
| 8 | **`hd` の挙動の未確認点。** Workspace 専用クレーム。サブドメインやエイリアスでの値は未確認。 | 中 | Phase 0 で複数アカウントにより確認する。 |
| 9 | **HabitLog に `user_id` が無い。** 認可の穴(IDOR)になりやすい。 | 中 | リポジトリ層で Habit との JOIN を強制する。他ユーザーの ID を指定して拒否されるテストを必須にする。 |
| 10 | **Vercel Hobby の利用条件。** 非商用向けである可能性がある(未検証)。社内業務アプリが対象外なら Pro が必要になり、コスト上限(要件 §4.9)に影響する。 | 要確認 | Phase 0 で最新規約を確認する。Hobby 前提の WAF 設計(1ルール)は上記のとおり。 |

## Phase 0 の検証項目(優先順)

1. Google Cloud の Organization 所属と、「内部」同意画面の設定可否(リスク2)
2. 実機の iOS で、Safari とホーム画面追加後のログイン(リスク3)
3. プレビュー環境の認証方針(リスク1)
4. 実トークンで `profile.hd` と `email_verified` の拒否テスト(リスク8)
5. Auth.js v5 と Prisma 7 の疎通。ダメなら Prisma 6 固定(リスク5)
6. 絶対期限の日数と実装箇所の確定(リスク4)
7. Vercel 規約の確認(リスク10)

## 結果・トレードオフ

- データベースセッションは、リクエストごとに DB 参照が発生する。約50名の規模では許容する。
- `proxy.ts` で認可しないため、保護の漏れを防ぐには `requireUser()` の徹底が前提になる。
  `requireUser()` を通らない Server Action はレビューで弾く。
- WAF が1ルールのため、認証系以外のレートリミットは持たない。必要になれば Pro への変更か、アプリ側での実装を検討する。

## 参考

- Auth.js Google プロバイダ: https://authjs.dev/reference/core/providers/google
- Auth.js Edge 互換ガイド: https://authjs.dev/guides/edge-compatibility
- Auth.js Prisma adapter: https://authjs.dev/reference/adapter/prisma/
- Google Cloud ヘルプ(OAuth 同意画面): https://support.google.com/cloud/answer/10311615
- Vercel WAF Rate Limiting: https://vercel.com/docs/vercel-firewall/vercel-waf/rate-limiting
- LogRocket(Next.js 向け認証ライブラリ 2026): https://blog.logrocket.com/best-auth-library-nextjs-2026/
- Auth0 コミュニティ(iOS PWA のソーシャルログイン): https://community.auth0.com/t/login-to-pwa-on-ios-using-social-identity-provider/18109
- Progressier(iOS PWA の Google OAuth): https://intercom.help/progressier/en/articles/9519381-google-oauth2-is-not-working-in-my-pwa-on-ios-why
- Clerk(Next.js セッション管理、CVE-2025-29927 への言及): https://clerk.com/articles/nextjs-session-management-solving-nextauth-persistence-issues
