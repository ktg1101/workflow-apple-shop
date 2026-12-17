import { redirect } from "next/navigation";
import { headers } from "next/headers";
import { supabaseServer } from "@/lib/supabase";
import { isAllowed } from "@/lib/auth";

async function sendLink(formData: FormData) {
  "use server";
  const email = String(formData.get("email") ?? "").trim().toLowerCase();
  if (!isAllowed(email)) redirect("/login?sent=1"); // không tiết lộ email nào được phép
  const h = await headers();
  const origin = h.get("origin") ?? `https://${h.get("host")}`;
  const sb = await supabaseServer();
  await sb.auth.signInWithOtp({ email, options: { emailRedirectTo: `${origin}/auth/callback` } });
  redirect("/login?sent=1");
}

export default async function Login({ searchParams }: { searchParams: Promise<{ sent?: string; err?: string }> }) {
  const sp = await searchParams;
  return (
    <form className="login" action={sendLink}>
      <h1>Northern heatmap</h1>
      {sp.sent ? <p>Nếu email được phép, một liên kết đăng nhập đã được gửi. Kiểm tra hộp thư.</p> : <p className="sub">Đăng nhập bằng email được cấp quyền.</p>}
      {sp.err && <p>Đăng nhập không thành công. Thử lại.</p>}
      <input name="email" type="email" required placeholder="email@example.com" autoComplete="email" />
      <button type="submit">Gửi liên kết đăng nhập</button>
    </form>
  );
}
