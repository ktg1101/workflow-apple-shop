export function isAllowed(email: string | undefined | null): boolean {
  if (!email) return false;
  const list = (process.env.ALLOWED_EMAILS ?? "").split(",").map((s) => s.trim().toLowerCase()).filter(Boolean);
  return list.includes(email.toLowerCase());
}
