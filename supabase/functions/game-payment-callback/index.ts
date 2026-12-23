// Trusted callback for a Minecraft server economy plugin.
// The server plugin must debit game currency successfully BEFORE calling this endpoint.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("Method not allowed", { status: 405 });
  const expected = Deno.env.get("GAME_SERVER_SECRET") ?? "";
  const supplied = req.headers.get("x-game-server-secret") ?? "";
  if (!expected || supplied.length !== expected.length || supplied !== expected) return new Response("Unauthorized", { status: 401 });
  const body = await req.json();
  if (!body.order_id || !body.transaction_id || !body.player_uuid) return new Response("Missing fields", { status: 400 });
  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
  const { error } = await db.rpc("confirm_game_payment", { p_order_id: body.order_id, p_transaction_id: body.transaction_id, p_player_uuid: body.player_uuid });
  if (error) return Response.json({ error: error.message }, { status: 400 });
  return Response.json({ ok: true, order_id: body.order_id });
});
