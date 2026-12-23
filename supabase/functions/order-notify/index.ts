// Called by a Supabase Database Webhook after an orders INSERT.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("Method not allowed", { status: 405 });
  const expected = Deno.env.get("ORDER_WEBHOOK_SECRET") ?? "";
  const supplied = req.headers.get("x-webhook-secret") ?? "";
  if (!expected || supplied.length !== expected.length || supplied !== expected) return new Response("Unauthorized", { status: 401 });
  const payload = await req.json();
  const orderId = payload?.record?.id;
  if (!orderId) return new Response("Missing order id", { status: 400 });
  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
  const { data: order, error } = await db.from("orders").select("id,minecraft_name,total,created_at,order_items(product_name,quantity,unit_price)").eq("id", orderId).single();
  if (error || !order) return new Response("Order not found", { status: 404 });
  const discord = Deno.env.get("DISCORD_WEBHOOK_URL");
  if (discord) {
    const lines = (order.order_items ?? []).map((i: any) => `• ${i.product_name} × ${i.quantity} (${Number(i.unit_price * i.quantity).toLocaleString("ko-KR")})`).join("\n");
    const response = await fetch(discord, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ embeds: [{ title: "🛒 SENSTTI 새 주문", color: 10125567, fields: [
      { name: "주문번호", value: order.id }, { name: "마인크래프트 닉네임", value: order.minecraft_name, inline: true },
      { name: "합계", value: `${Number(order.total).toLocaleString("ko-KR")} 게임머니`, inline: true }, { name: "상품", value: lines.slice(0, 1000) || "상품 정보 없음" }
    ], timestamp: order.created_at }] }) });
    if (!response.ok) return new Response("Discord notification failed", { status: 502 });
  }
  return Response.json({ ok: true });
});
