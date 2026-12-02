# ADR-0001: 初期技術選定とディレクトリ構成

- 日付: 2026-12-02
- ステータス: 承認(実装は未着手)
- 関連: `docs/requirements/manage_app_req.md` §3 / `docs/design/data_model_and_screen_flow.md`

## コンテキスト

要件定義書 v1.0 の技術スタックでゼロから構築するにあたり、2026年12月時点の最新状況を調査した。
その結果、要件書の候補をそのまま採用すると問題になる点が見つかった。

- 現行 Dockerfile は `node:20-slim`。Node 20 は EOL(2026/4)。Next.js 16 の最低要件は 20.9。
- Auth.js は Better Auth の傘下に入った。v5 は `next-auth@beta` のままで、安定版の扱いが情報源で割れている。
- Prisma 7 は破壊的変更が多い(`prisma.config.ts`、generator `prisma-client` + `output` 必須、driver adapter 必須)。
  Auth.js の Prisma adapter との相性問題も報告されている。
- `compose.yaml` は 5173(Vite 既定)を公開しているが、Next.js は 3000。

## 決定

1. **Node.js は 24 LTS** を使う。Dockerfile を `node:24-slim` に更新する。
2. **認証は Auth.js v5**(`next-auth@beta` + `@auth/prisma-adapter`)。
   - 設計書の User / Account / Session が Auth.js 標準スキーマ前提のため。
   - `hd` と `email_verified` の検証は `signIn` コールバック(`features/auth`)に集約する。
     後で Better Auth へ差し替える場合の影響範囲を小さくするため。
   - **撤退条件**: Phase 0 の疎通確認で Prisma 7 との組み合わせが解決できない場合、Prisma 6 に固定する。
3. **Prisma 7** を採用する。ただし Phase 0 で認証と DB の疎通を最初に検証する(上記撤退条件)。
4. **パッケージマネージャは pnpm**(corepack 経由)。
5. **compose.yaml** は公開ポートを 3000 にし、`postgres` サービスを追加する(Phase 0 で実施)。
   DB の TZ は UTC のままとする(日付は `date` 型で保持する方針のため)。

## ディレクトリ構成

利用者は約 50 名のため、フル 4 層のクリーンアーキテクチャは採用しない。
**feature 単位で切り、各 feature 内を domain / application / infrastructure に分ける軽量版**とする。

依存ルール(唯一の原則):

- 依存の向きは `app/ → features/*/application → domain`。
- `domain` は React / Prisma / Next を import しない。
- 上記は `eslint-plugin-boundaries` または `dependency-cruiser` で機械的に強制する。

```
src/
├─ app/                  # ルーティングと薄い RSC のみ。ロジックは書かない
│  ├─ (auth)/login/
│  ├─ (main)/            # 下部タブ共通レイアウト: home / habits / tasks / review / settings
│  └─ api/auth/[...nextauth]/
├─ proxy.ts              # Next 16 の旧 middleware。Cookie の有無だけ見る楽観チェック
├─ features/
│  ├─ habits/            # domain / application / infrastructure / actions.ts / schemas.ts / ui
│  ├─ tasks/             # 同構成。domain に繰り返しルールの次回日付算出
│  ├─ home/              # 習慣+タスクの合成ビュー(クエリのみ)
│  ├─ settings/
│  └─ auth/              # allowedDomain 検証(純関数)、signIn コールバック
├─ shared/
│  ├─ date/              # ユーザーTZの「今日」。日付処理(R4)の唯一の入口
│  ├─ ui/                # shadcn/ui 生成物
│  └─ lib/               # cn(), env.ts(Zod で環境変数検証)
├─ server/
│  ├─ db.ts              # PrismaClient シングルトン + adapter-pg
│  ├─ auth.ts            # Auth.js 設定
│  └─ session.ts         # requireUser(): 全 Action/クエリの入口
└─ generated/prisma/     # Prisma 出力(.gitignore)
prisma/ (schema.prisma, migrations/)   prisma.config.ts
scripts/delete-user.ts                 # 退職者削除。DeletionLog に sub のソルト付きハッシュを記録
tests/{unit,e2e}/
docs/adr/
.github/workflows/ci.yml
```

### この構成で守ること

- **所有者チェックを構造で強制する**: リポジトリ関数は `userId` を必須引数にする。
  HabitLog は `where: { habit: { userId } }` で Habit を JOIN する。
  `requireUser()` を通らない Server Action はレビューで弾く。
- **日付は `shared/date` に集約する**: feature 側での `new Date()` 直接使用は ESLint で禁止する。
- **Phase 境界**: `review/`、PWA(serwist)、リマインド(web-push)、Sentry、
  および ReminderSetting / PushSubscription / Tag / TaskTag は、該当フェーズまで作らない・入れない。

## 初期セットアップ手順(実行時の参照用)

Node 24 のコンテナ内で `/workspace` に対して行う。

```bash
corepack enable
# 既存の docs/ と CLAUDE.md を壊さないよう、一時ディレクトリで生成して移す
pnpm create next-app@latest ../_scaffold --ts --tailwind --eslint --app --src-dir \
  --import-alias "@/*" --use-pnpm --turbopack

pnpm add zod @tanstack/react-query next-auth@beta @auth/prisma-adapter \
  @prisma/client @prisma/adapter-pg pg
pnpm add -D prisma @types/pg tsx

pnpm dlx shadcn@latest init
pnpm dlx shadcn@latest add button sheet dialog tabs checkbox progress

pnpm add -D vitest @vitejs/plugin-react jsdom @testing-library/react \
  @testing-library/jest-dom @testing-library/user-event vite-tsconfig-paths
pnpm add -D prettier eslint-config-prettier eslint-plugin-boundaries
pnpm create playwright

pnpm prisma init --datasource-provider postgresql --output ../src/generated/prisma
# schema は設計書 §1 の Phase 1 モデル + DeletionLog のみ
pnpm prisma migrate dev --name init
```

- `tsconfig`: `strict: true` + `noUncheckedIndexedAccess`。
- `package.json` scripts: `typecheck`、`test`、`test:e2e`、`db:migrate`、`db:studio`。

## 進め方

1. Phase 0-a: Dockerfile / compose 更新、スキャフォールド、CI。
2. Phase 0-b: Google OIDC 疎通。`hd` / `email_verified` 拒否テストを先に書く。
3. Phase 0-c: Prisma スキーマ、`requireUser()`、所有者チェックのテスト。
4. Phase 1: `habits/domain` の純関数とテストから実装。

## 結果・トレードオフ

- Auth.js v5 が beta である点は許容する。撤退条件(Prisma 6 固定)と、検証ロジックの集約で影響を抑える。
- feature 内の 3 層分割により、小規模でも多少のボイラープレートが増える。
  代わりに、日付・ストリーク・繰り返しなどの重要ロジックを純関数としてテストしやすくする。

## 参考

- Next.js 16 upgrade guide: https://nextjs.org/docs/app/guides/upgrading/version-16
- Auth.js upgrade to v5: https://authjs.dev/guides/upgrade-to-v5
- Auth.js is now part of Better Auth: https://github.com/nextauthjs/next-auth/discussions/13252
- Upgrading to Prisma 7: https://www.prisma.io/docs/guides/upgrade-prisma-orm/v7
