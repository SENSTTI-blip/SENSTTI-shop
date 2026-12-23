# SENSTTI 실제 온라인 각인석 상점

이 프로젝트는 여러 사람이 접속하는 Supabase 기반 상점의 시작 버전입니다.

- 구매자: 상품 조회, 장바구니, 마인크래프트 닉네임으로 주문 접수
- 관리자: Supabase Auth 로그인, 상품 추가/수정/판매중지, 가격 및 재고 수정, 주문 상태 관리
- 데이터베이스: PostgreSQL + Row Level Security
- 재고 동시성: 주문 RPC가 상품 행을 `FOR UPDATE`로 잠근 뒤 서버에서 가격/재고를 확인하고 차감
- 알림: Database Webhook → Edge Function → Discord
- 관리자 실시간 주문 목록: Supabase Realtime
- 게임머니: 주문 접수/결제 상태 저장. 자동 차감에는 실제 Minecraft 서버 경제 플러그인 연결이 필요

## 1. Supabase 프로젝트 및 DB 설치
1. https://supabase.com 에서 새 프로젝트를 생성합니다.
2. 프로젝트의 SQL Editor → New query로 이동합니다.
3. `supabase/migrations/001_shop.sql` 전체를 붙여넣고 Run을 누릅니다.
4. Table Editor에서 `products`에 샘플 상품이 생겼는지 확인합니다.

## 2. 관리자 계정 생성 및 권한 부여
1. Supabase → Authentication → Users에서 운영자 이메일 계정을 생성/초대합니다.
2. 해당 사용자의 UUID를 복사합니다.
3. SQL Editor에서 다음을 실행합니다(UUID 교체):

```sql
insert into public.admin_users(user_id)
values ('관리자-사용자-UUID')
on conflict do nothing;
```

관리자 권한은 `admin_users`에 등록된 사용자만 가집니다. 관리자 UI 로그인만으로 권한이 생기지 않으며, DB RLS가 실제 권한을 검사합니다.

## 3. 웹사이트에 Supabase 연결
1. Supabase → Project Settings → API에서 Project URL과 publishable key(또는 legacy anon key)를 복사합니다.
2. `index.html` 상단 스크립트에서 아래 두 값을 교체합니다.
   - `YOUR_SUPABASE_PROJECT_URL`
   - `YOUR_SUPABASE_PUBLISHABLE_OR_ANON_KEY`
3. 브라우저에는 publishable/anon key만 둡니다. `service_role`/secret key는 HTML, JavaScript, GitHub에 절대 넣지 마세요.

## 4. Discord 주문 알림
Supabase CLI가 설치된 컴퓨터에서 프로젝트 폴더로 이동해 실행합니다.

```bash
supabase login
supabase link --project-ref YOUR_PROJECT_REF
supabase functions deploy order-notify --no-verify-jwt
supabase secrets set DISCORD_WEBHOOK_URL="YOUR_DISCORD_WEBHOOK_URL" ORDER_WEBHOOK_SECRET="USE_A_LONG_RANDOM_SECRET"
```

그다음 Supabase Dashboard → Database → Webhooks에서 새 webhook을 만듭니다.
- Table: `public.orders`
- Event: `INSERT`
- Type: Supabase Edge Function
- Function: `order-notify`
- HTTP Header: `x-webhook-secret` = 위 `ORDER_WEBHOOK_SECRET` 값

Webhook secret은 Dashboard에만 입력하고 공개 저장소에 올리지 마세요.

## 5. 관리자 실시간 주문
관리자 화면은 로그인 후 `orders` 변경을 Realtime으로 구독합니다. Supabase Dashboard → Database → Publications에서 `orders` 테이블이 `supabase_realtime` publication에 포함되어 있는지 확인하세요.

## 6. 게임머니 결제
현재 주문은 `pending_payment`로 생성되고 재고가 예약됩니다. 운영자가 게임 내 결제를 확인한 뒤 관리자 화면에서 상태를 `paid`로 변경하면 됩니다.

자동 결제를 원한다면 마인크래프트 서버 플러그인이 경제 플러그인 API로 잔액 확인/차감을 수행해야 합니다. 차감 성공 후에만 다음 콜백을 호출하도록 연동합니다.

```bash
supabase functions deploy game-payment-callback
supabase secrets set GAME_SERVER_SECRET="ANOTHER_LONG_RANDOM_SECRET"
```

POST 주소: `https://YOUR_PROJECT_REF.supabase.co/functions/v1/game-payment-callback`

Headers:
- `Content-Type: application/json`
- `x-game-server-secret: YOUR_SECRET`

Body 예시:

```json
{
  "order_id": "주문 UUID",
  "transaction_id": "서버 경제 플러그인의 고유 거래 ID",
  "player_uuid": "마인크래프트 플레이어 UUID"
}
```

중요: 콜백 API는 실제 게임머니를 차감하지 않습니다. 서버 플러그인이 먼저 차감하고, 성공한 경우에만 콜백해야 합니다. 서버 종류(Paper/Spigot 등)와 경제 플러그인(EssentialsX 등)에 맞춘 플러그인 코드가 별도로 필요합니다.

## 7. GitHub Pages 배포
1. GitHub에서 새 Public repository를 생성합니다.
2. `index.html`을 저장소 최상위에 올립니다.
3. Settings → Pages → Deploy from a branch → `main` / `/ (root)` → Save를 선택합니다.
4. 표시된 Pages 주소로 접속해 확인합니다.

## 운영 전 확인
- 마지막 재고를 여러 브라우저에서 동시에 주문해도 초과 판매되지 않는지 확인
- 비관리자 계정은 주문/관리자 데이터를 읽지 못하고 상품을 변경하지 못하는지 확인
- 주문 취소 시 미결제 예약 재고가 복구되는지 확인
- Discord 알림이 주문 1건당 정상적으로 오는지 확인
- secret/service role key를 브라우저나 공개 저장소에 올리지 않았는지 확인
- 실제 경제 플러그인 연결 전에는 게임 내 결제를 수동 확인

## 파일 구조
- `index.html`: 상점 + 관리자 UI
- `supabase/migrations/001_shop.sql`: DB, RLS, 주문 RPC, 동시성 재고 차감
- `supabase/functions/order-notify/index.ts`: Discord 알림
- `supabase/functions/game-payment-callback/index.ts`: 서버 경제 플러그인 결제 확인 콜백
- `supabase/config.toml`: Edge Function 설정
