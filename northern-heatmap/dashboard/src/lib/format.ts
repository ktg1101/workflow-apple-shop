export const nf = new Intl.NumberFormat("vi-VN");
export const fmtNum = (v: unknown) => nf.format(Number(v ?? 0));
export const fmtTime = (v: unknown) =>
  v ? new Intl.DateTimeFormat("vi-VN", { timeZone: "Asia/Ho_Chi_Minh", dateStyle: "short", timeStyle: "medium" }).format(new Date(v as string)) : "—";
export const pct = (a: number, b: number) => (b > 0 ? `${((a / b) * 100).toFixed(1).replace(".", ",")}%` : "—");
