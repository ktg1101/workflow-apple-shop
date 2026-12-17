import { NextResponse, type NextRequest } from "next/server";
import { supabaseServer } from "@/lib/supabase";
import { isAllowed } from "@/lib/auth";

export async function GET(req: NextRequest) {
  const code = req.nextUrl.searchParams.get("code");
  const origin = req.nextUrl.origin;
  if (code) {
    const sb = await supabaseServer();
    const { data, error } = await sb.auth.exchangeCodeForSession(code);
    if (!error && isAllowed(data.user?.email)) return NextResponse.redirect(`${origin}/`);
    await sb.auth.signOut();
  }
  return NextResponse.redirect(`${origin}/login?err=1`);
}
